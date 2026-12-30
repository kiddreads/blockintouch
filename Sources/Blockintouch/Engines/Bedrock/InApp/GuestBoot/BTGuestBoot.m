// Blockintouch: the guest boot, adapted from LiveContainer's LCBootstrap.m (AGPL-3.0,
// github.com/LiveContainer/LiveContainer). Blockintouch is the host: when it is relaunched with a
// launch request waiting, main() hands the process to the guest (your own Minecraft for iOS) instead
// of starting the launcher. The guest's bundle, home, preferences, keychain and app groups are
// redirected to its container in Blockintouch's Application Support. Licensed AGPL-3.0.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <Security/Security.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#include <mach/mach.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <signal.h>
#include <sys/mman.h>
#include <stdlib.h>
#include <os/proc.h>

#import "BTGuest.h"
#import "../Vendor/LiveContainer/FoundationPrivate.h"
#import "../Vendor/LiveContainer/LCMachOUtils.h"
#import "../Vendor/LiveContainer/LCSharedUtils.h"
#import "../Vendor/LiveContainer/utils.h"
#import "../Vendor/LiveContainer/dyld_bypass_validation.h"
#import "../Vendor/LiveContainer/Tweaks/Tweaks.h"
#import "../Vendor/litehook/litehook.h"

NSString *const BTGuestRequestPath = @"Library/Application Support/Blockintouch/state/guest-launch.plist";
NSString *const BTGuestErrorPath = @"Library/Application Support/Blockintouch/state/guest-error.txt";
NSString *const BTGuestTimingPath = @"Library/Application Support/Blockintouch/state/guest-timing.plist";
NSString *const BTMinecraftBundleID = @"com.mojang.minecraftpe";

void BTMinecraftHooksInit(void);

extern char **environ;

// MARK: - What the vendored hooks read (LiveContainer's NSUserDefaults(LiveContainer) category)

static NSUserDefaults *hostDefaults;
static NSBundle *hostBundle;
static NSString *hostHome;
static NSString *hostBundleID;
static NSString *guestAppID;
static NSDictionary *guestInfo;
static NSDictionary *containerInfo;
static NSString *keychainGroup;
static NSInteger keychainSlot;
static NSString *keychainNote;
static BOOL verbose;

#define BTLog(...) do { if (verbose) NSLog(__VA_ARGS__); } while (0)

@implementation NSUserDefaults (LiveContainer)
+ (instancetype)lcUserDefaults { return hostDefaults ?: NSUserDefaults.standardUserDefaults; }
+ (instancetype)lcSharedDefaults { return [self lcUserDefaults]; }
+ (NSString *)lcAppGroupPath { return nil; }
+ (NSString *)lcAppUrlScheme { return @"blockintouch"; }
+ (NSBundle *)lcMainBundle { return hostBundle ?: NSBundle.mainBundle; }
+ (NSDictionary *)guestAppInfo { return guestInfo; }
+ (NSDictionary *)guestContainerInfo { return containerInfo; }
+ (bool)isLiveProcess { return false; }
+ (bool)isSharedApp { return false; }
+ (NSString *)lcGuestAppId { return guestAppID; }
+ (bool)isSideStore { return false; }
+ (bool)sideStoreExist { return false; }
+ (NSString *)lcLaunchURL { return nil; }
@end

@implementation LCSharedUtils
+ (NSString *)teamIdentifier { return BTGuestTeamIdentifier(); }
+ (NSString *)appGroupID { return @"com.blockintouch.no-app-group"; }
@end

NSString *BTGuestKeychainAccessGroup(void) { return keychainGroup; }


BOOL BTGuestHasEntitlement(NSString *name) {
#if TARGET_OS_SIMULATOR
    return NO;
#else
    void *task = SecTaskCreateFromSelf(NULL);
    if (!task) return NO;
    CFTypeRef value = SecTaskCopyValueForEntitlement(task, (__bridge CFStringRef)name, NULL);
    CFRelease(task);
    BOOL granted = value && CFGetTypeID(value) == CFBooleanGetTypeID() && CFBooleanGetValue(value);
    if (value) CFRelease(value);
    return granted;
#endif
}

// MARK: - Facts about the host

/// The default keychain access group (the first one granted), found with a throwaway item, as
/// LiveContainer finds its team id when the entitlement can't be read.
static NSString *defaultKeychainGroup(void) {
    NSDictionary *query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrAccount: @"blockintouch.keychain-probe",
        (__bridge id)kSecAttrService: @"",
        (__bridge id)kSecReturnAttributes: @YES,
    };
    CFDictionaryRef result = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, (CFTypeRef *)&result);
    if (status == errSecItemNotFound) status = SecItemAdd((__bridge CFDictionaryRef)query, (CFTypeRef *)&result);
    if (status != errSecSuccess || !result) return nil;
    SecItemDelete((__bridge CFDictionaryRef)query);
    NSDictionary *attributes = (__bridge_transfer NSDictionary *)result;
    return attributes[(__bridge id)kSecAttrAccessGroup];
}

NSString *BTGuestMinecraftKeychainGroup(NSInteger slot) {
    NSString *team = BTGuestTeamIdentifier();
    if (!team.length) return nil;
    // Declared in Blockintouch.entitlements with a placeholder team; the signer (SideStore) puts the
    // real one in. Slot 0: the sign-in every version shares; 1…15: one per version.
    return slot <= 0 ? [team stringByAppendingString:@".com.blockintouch.minecraft"]
                     : [NSString stringWithFormat:@"%@.com.blockintouch.minecraft.%ld", team, (long)slot];
}

BOOL BTGuestKeychainGroupAvailable(NSString *group) {
    if (!group.length) return NO;
    NSDictionary *query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrAccount: @"blockintouch.keychain-group-probe",
        (__bridge id)kSecAttrService: @"",
        (__bridge id)kSecAttrAccessGroup: group,
    };
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, NULL);
    if (status == errSecItemNotFound) {
        status = SecItemAdd((__bridge CFDictionaryRef)query, NULL);
        if (status == errSecSuccess) SecItemDelete((__bridge CFDictionaryRef)query);
    }
    // errSecMissingEntitlement (-34018): the group wasn't granted
    return status == errSecSuccess || status == errSecDuplicateItem;
}

NSString *BTGuestTeamIdentifier(void) {
    static NSString *team;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
#if !TARGET_OS_SIMULATOR
        void *task = SecTaskCreateFromSelf(NULL);
        if (task) {
            CFTypeRef value = SecTaskCopyValueForEntitlement(task, CFSTR("com.apple.developer.team-identifier"), NULL);
            if (value && CFGetTypeID(value) == CFStringGetTypeID()) team = (__bridge_transfer NSString *)value;
            else if (value) CFRelease(value);
            CFRelease(task);
        }
#endif
        if (!team) {
            NSString *group = defaultKeychainGroup();
            NSString *prefix = [group componentsSeparatedByString:@"."].firstObject;
            if (prefix.length) team = prefix;
        }
    });
    return team;
}

BOOL BTGuestJITEnabled(void) {
#if TARGET_OS_SIMULATOR
    return YES;
#else
    int flags = 0;
    csops(getpid(), 0, &flags, sizeof(flags));
    return (flags & CS_DEBUGGED) != 0;
#endif
}

// MARK: - Preparing a guest (called from Swift while importing)

NSString *BTGuestPatchExecutable(NSString *executablePath, BOOL *segCountMismatch) {
    __block BOOL hasARM64 = NO;
    __block BOOL encrypted = NO;
    __block BOOL mismatch = NO;
    NSString *error = LCParseMachO(executablePath.fileSystemRepresentation, false,
                                   ^(const char *path, struct mach_header_64 *header, int fd, void *filePtr, uint64_t size) {
        if (header->cputype == CPU_TYPE_ARM64) {
            hasARM64 = YES;
            // no TweakLoader: Blockintouch doesn't inject tweaks
            int result = LCPatchExecSlice(path, header, size, false);
            if (result & (PATCH_EXEC_RESULT_SEG_COUNT_MISMATCH | PATCH_EXEC_RESULT_MISALIGNED_LINKEDIT_STRING_POOL)) mismatch = YES;
        } else {
            // Security's signer wants every slice to be a dylib (LiveContainer #1803)
            header->filetype = MH_DYLIB;
        }
        encrypted |= LCIsMachOEncrypted(header);
    });
    if (error) return error;
    if (!hasARM64) return @"This build has no arm64 program.";
    if (encrypted) return @"This build is still encrypted by the App Store. Import a decrypted copy of your own.";
    if (segCountMismatch) *segCountMismatch = mismatch;
    return nil;
}

void BTGuestFixupARM64e(NSURL *bundleURL) {
    LCPatchAppBundleFixupARM64eSlice(bundleURL);
}

BOOL BTGuestMachOEncrypted(NSString *path) {
    __block BOOL encrypted = NO;
    LCParseMachO(path.fileSystemRepresentation, true, ^(const char *p, struct mach_header_64 *header, int fd, void *map, uint64_t size) {
        if (LCIsMachOEncrypted(header)) encrypted = YES;
    });
    return encrypted;
}

BOOL BTGuestSignatureValid(NSString *path) {
    return checkCodeSignature(path.fileSystemRepresentation);
}

// MARK: - Relaunching

static void killSelf(void) {
    // As LiveContainer does: refuse a debugger first (PT_DENY_ATTACH), so iOS treats it as a quit.
    __asm__ __volatile__("mov x0, #31\n"
                         "mov x16, #26\n"
                         "svc #0x80");
    raise(SIGKILL);
}

@interface _LSOpenConfiguration : NSObject
@property (nonatomic, copy) NSDictionary *frontBoardOptions;
@end

@interface LSApplicationWorkspace : NSObject
+ (instancetype)defaultWorkspace;
- (void)openApplicationWithBundleIdentifier:(NSString *)bundleID
                              configuration:(_LSOpenConfiguration *)configuration
                          completionHandler:(void (^)(BOOL, NSError *))completion;
@end

void BTGuestRelaunch(void) {
    NSString *bundleID = hostBundleID ?: NSBundle.mainBundle.bundleIdentifier;
    _LSOpenConfiguration *configuration = [[PrivClass(_LSOpenConfiguration) alloc] init];
    LSApplicationWorkspace *workspace = [PrivClass(LSApplicationWorkspace) defaultWorkspace];
    if (!workspace || !bundleID) {
        exit(0);
    }
    // Asked twice, as LiveContainer does: the first request can be dropped while the app is in front.
    for (int i = 0; i < 2; i++) {
        [workspace openApplicationWithBundleIdentifier:bundleID configuration:configuration
                                     completionHandler:^(BOOL success, NSError *error) { killSelf(); }];
    }
    // If iOS never answers, quit anyway: opening Blockintouch again shows the launcher.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)),
                   dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ killSelf(); });
}

// MARK: - Errors for the launcher

static void reportError(NSString *message) {
    NSLog(@"[Blockintouch] guest: %@", message);
    NSString *home = hostHome ?: NSHomeDirectory();
    NSString *path = [home stringByAppendingPathComponent:BTGuestErrorPath];
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent
                            withIntermediateDirectories:YES attributes:nil error:nil];
    [message writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

static void uncaughtException(NSException *exception) {
    BTGuestCrashWriteException(exception);
    NSArray *stack = exception.callStackSymbols;
    if (stack.count > 12) stack = [stack subarrayWithRange:NSMakeRange(0, 12)];
    reportError([NSString stringWithFormat:@"Minecraft stopped: %@\n%@", exception.reason ?: exception.name,
                 [stack componentsJoinedByString:@"\n"]]);
}

// MARK: - In game: one-time window setup, timing, and the way back
//
// Nothing here runs per frame or per touch event in a way Minecraft would feel: the observers
// below remove themselves after they fire once, and the display link stops after one frame.

static CFAbsoluteTime tappedAt;     // Play pressed in the launcher
static CFAbsoluteTime mainAt;       // jumped into Minecraft's main()
static NSString *launchBuildID;
static NSArray<NSString *> *activeHooks;
static NSArray<NSString *> *tweakNotes;
static BOOL backGestureEnabled = YES;
static BOOL safeLaunch;
/// A minecraft:// (or Xbox sign-in) link Blockintouch received while it was the launcher.
static NSURL *pendingURL;

static void writeTiming(NSDictionary *extra) {
    NSMutableDictionary *timing = [NSMutableDictionary dictionary];
    timing[@"date"] = NSDate.date;
    timing[@"buildID"] = launchBuildID ?: @"";
    timing[@"toMain"] = @(mainAt - tappedAt);
    timing[@"hooks"] = activeHooks ?: @[];
    timing[@"tweaks"] = tweakNotes ?: @[];
    timing[@"availableMemory"] = @((double)os_proc_available_memory());
    timing[@"physicalMemory"] = @((double)NSProcessInfo.processInfo.physicalMemory);
    timing[@"increasedMemoryLimit"] = @(BTGuestHasEntitlement(@"com.apple.developer.kernel.increased-memory-limit"));
    timing[@"extendedVirtualAddressing"] = @(BTGuestHasEntitlement(@"com.apple.developer.kernel.extended-virtual-addressing"));
    timing[@"jit"] = @(BTGuestJITEnabled());
    timing[@"thermalState"] = @(NSProcessInfo.processInfo.thermalState);
    [timing addEntriesFromDictionary:extra];
    NSString *path = [hostHome stringByAppendingPathComponent:BTGuestTimingPath];
    [timing writeToFile:path atomically:YES];
}

@interface BTInGame : NSObject <UIGestureRecognizerDelegate>
@property (nonatomic, strong) id becameKey;
@property (nonatomic, strong) id becameActive;
@property (nonatomic, strong) CADisplayLink *firstFrame;
@end

static void BTDeliverURL(NSURL *url);

@implementation BTInGame

+ (instancetype)shared {
    static BTInGame *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [BTInGame new]; });
    return shared;
}

- (void)start {
    __weak BTInGame *weakSelf = self;
    self.becameKey = [NSNotificationCenter.defaultCenter addObserverForName:UIWindowDidBecomeKeyNotification object:nil
                                                                      queue:nil usingBlock:^(NSNotification *note) {
        [weakSelf setUpWindow:note.object];
    }];
    self.becameActive = [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification object:nil
                                                                         queue:nil usingBlock:^(NSNotification *note) {
        [weakSelf becameActiveOnce];
    }];
}

/// Minecraft's first window: the way back, and the home indicator / edge gestures out of the game's way.
- (void)setUpWindow:(UIWindow *)window {
    if (![window isKindOfClass:UIWindow.class]) return;
    [NSNotificationCenter.defaultCenter removeObserver:self.becameKey];
    self.becameKey = nil;
    BTGuestStep("first window");
    if (safeLaunch) return;

    UIViewController *root = window.rootViewController;
    if (root) {
        Class cls = root.class;
        class_replaceMethod(cls, @selector(prefersHomeIndicatorAutoHidden), imp_implementationWithBlock(^BOOL(id me) { return YES; }), "B@:");
        class_replaceMethod(cls, @selector(preferredScreenEdgesDeferringSystemGestures),
                            imp_implementationWithBlock(^UIRectEdge(id me) { return UIRectEdgeAll; }), "Q@:");
        [root setNeedsUpdateOfHomeIndicatorAutoHidden];
        [root setNeedsUpdateOfScreenEdgesDeferringSystemGestures];
    }
    if (backGestureEnabled) {
        // UIKit only consults it when three fingers are down; Minecraft's own touches pass straight through.
        UILongPressGestureRecognizer *press = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(pressed:)];
        press.numberOfTouchesRequired = 3;
        press.minimumPressDuration = 2.0;
        press.allowableMovement = 40;
        press.cancelsTouchesInView = NO;
        press.delaysTouchesBegan = NO;
        press.delaysTouchesEnded = NO;
        press.delegate = self;
        [window addGestureRecognizer:press];
    }
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    return YES;
}

- (void)pressed:(UILongPressGestureRecognizer *)press {
    if (press.state != UIGestureRecognizerStateBegan) return;
    UIViewController *top = press.view.window.rootViewController;
    while (top.presentedViewController) top = top.presentedViewController;
    if (!top || [top isKindOfClass:UIAlertController.class]) return;
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:@"Back to Blockintouch?"
                         message:@"Minecraft closes. Pause the game first so it saves your world."
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Keep Playing" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Back to Blockintouch" style:UIAlertActionStyleDestructive
                                            handler:^(UIAlertAction *action) {
        // let Minecraft save as it does when it goes to the background
        [NSNotificationCenter.defaultCenter postNotificationName:UIApplicationWillResignActiveNotification object:UIApplication.sharedApplication];
        [NSNotificationCenter.defaultCenter postNotificationName:UIApplicationDidEnterBackgroundNotification object:UIApplication.sharedApplication];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            BTGuestRelaunch();
        });
    }]];
    [top presentViewController:alert animated:YES completion:nil];
}

- (void)becameActiveOnce {
    BTGuestStep("active");
    [NSNotificationCenter.defaultCenter removeObserver:self.becameActive];
    self.becameActive = nil;
    self.firstFrame = [CADisplayLink displayLinkWithTarget:self selector:@selector(frame:)];
    [self.firstFrame addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    if (pendingURL) {
        NSURL *url = pendingURL;
        pendingURL = nil;
        dispatch_async(dispatch_get_main_queue(), ^{ BTDeliverURL(url); });
    }
}

/// Hands a link to Minecraft the way iOS would have: the app delegate's openURL, or the active
/// scene delegate's openURLContexts.
static void BTDeliverURL(NSURL *url) {
    UIApplication *app = UIApplication.sharedApplication;
    id<UIApplicationDelegate> delegate = app.delegate;
    if ([delegate respondsToSelector:@selector(application:openURL:options:)]) {
        [delegate application:app openURL:url options:@{}];
        return;
    }
    for (UIScene *scene in app.connectedScenes) {
        id<UISceneDelegate> sceneDelegate = scene.delegate;
        if (![sceneDelegate respondsToSelector:@selector(scene:openURLContexts:)]) continue;
        @try {
            // UIOpenURLContext has no public initializer; its URL is set the way UIKit sets it.
            UIOpenURLContext *context = [[NSClassFromString(@"UIOpenURLContext") alloc] init];
            [context setValue:url forKey:@"URL"];
            [(id<UIWindowSceneDelegate>)sceneDelegate scene:scene openURLContexts:[NSSet setWithObject:context]];
        } @catch (NSException *exception) {
            BTLog(@"couldn't hand %@ to the game: %@", url, exception);
        }
        return;
    }
}

- (void)frame:(CADisplayLink *)link {
    [link invalidate];
    BTGuestStep("first frame");
    self.firstFrame = nil;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    UIScreen *screen = UIScreen.mainScreen;
    // timing and diagnostics go to the launcher off the main thread
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        writeTiming(@{@"toFirstFrame": @(now - tappedAt),
                      @"maximumFramesPerSecond": @(screen.maximumFramesPerSecond)});
    });
}

@end

// MARK: - Taking over the process (LCBootstrap.m)

static void overwriteMainCFBundle(void) {
    // Overwrite CFBundleGetMainBundle's cached bundle
    uint32_t *pc = (uint32_t *)CFBundleGetMainBundle;
    void **mainBundleAddr = 0;
#if !TARGET_OS_SIMULATOR
    if (@available(iOS 27.0, *)) {
        // in iOS 27 the logic is inverted and __mainBundle is right after the first tbz instruction
        while (true) {
            bool isTbz = ((*pc) & 0x7F000000) == 0x36000000;
            if (isTbz) {
                mainBundleAddr = (void **)aarch64_emulate_adrp_ldr(*(pc - 1), *(uint32_t *)(pc + 1), (uint64_t)(pc - 1));
                break;
            }
            ++pc;
        }
    } else {
#endif
        while (true) {
            uint64_t addr = aarch64_get_tbnz_jump_address(*pc, (uint64_t)pc);
            if (addr) {
                mainBundleAddr = (void **)aarch64_emulate_adrp_ldr(*(pc - 1), *(uint32_t *)addr, (uint64_t)(pc - 1));
                break;
            }
            ++pc;
        }
#if !TARGET_OS_SIMULATOR
    }
#endif
    assert(mainBundleAddr != NULL);
    *mainBundleAddr = (__bridge void *)NSBundle.mainBundle._cfBundle;
}

static void overwriteMainNSBundle(NSBundle *newBundle) {
    // iOS 16: x19 is _MergedGlobals; iOS 17: x19 is _MergedGlobals+4
    NSString *oldPath = NSBundle.mainBundle.executablePath;
    uint32_t *mainBundleImpl = (uint32_t *)method_getImplementation(class_getClassMethod(NSBundle.class, @selector(mainBundle)));
    for (int i = 0; i < 20; i++) {
        void **mergedGlobals = (void **)aarch64_emulate_adrp_add(mainBundleImpl[i], mainBundleImpl[i + 1], (uint64_t)&mainBundleImpl[i]);
        if (!mergedGlobals) continue;
        // in iOS 17 adrp+add gives _MergedGlobals+4, so it uses ldur instead of ldr
        if ((mainBundleImpl[i + 4] & 0xFF000000) == 0xF8000000) {
            uint64_t ptr = (uint64_t)mergedGlobals - 4;
            mergedGlobals = (void **)ptr;
        }
        for (int index = 0; index < 20; index++) {
            if (mergedGlobals[index] == (__bridge void *)NSBundle.mainBundle) {
                mergedGlobals[index] = (__bridge void *)newBundle;
                break;
            }
        }
    }
    assert(![NSBundle.mainBundle.executablePath isEqualToString:oldPath]);
}

typedef struct {
    void *gap_0x0[2];                  // 0x00, 0x08
    char *mainExecutablePath_old;      // 0x10
    void *gap_0x18;                    // 0x18
    char *mainExecutablePath_18_4;     // 0x20
    size_t mainExecutablePathLen_27_0; // 0x28
} DyldConfig;
typedef struct {
    void *gap_0x0;
    DyldConfig *dyldConfig;
} DyldAPI;

static int hookOverwriteExecPath(DyldAPI *dyldApi, char *newPath, uint32_t *bufsize) {
    assert(dyldApi != 0);
    DyldConfig *dyldConfig = dyldApi->dyldConfig;
    assert(dyldConfig != 0);
    char **mainExecutablePathPtr = 0;
    // mainExecutablePath is at 0x10 for iOS 15~18.3.2, 0x20 for iOS 18.4+
    if (dyldConfig->mainExecutablePath_old != 0 && dyldConfig->mainExecutablePath_old[0] == '/') {
        mainExecutablePathPtr = &(dyldConfig->mainExecutablePath_old);
    } else if (dyldConfig->mainExecutablePath_18_4 != 0 && dyldConfig->mainExecutablePath_18_4[0] == '/') {
        mainExecutablePathPtr = &(dyldConfig->mainExecutablePath_18_4);
    } else {
        assert(mainExecutablePathPtr != 0);
    }
    kern_return_t ret = builtin_vm_protect(mach_task_self(), (mach_vm_address_t)dyldConfig, sizeof(dyldConfig), false, PROT_READ | PROT_WRITE);
    if (ret != KERN_SUCCESS) {
        assert(os_tpro_is_supported());
        os_thread_self_restrict_tpro_to_rw();
    }
    *mainExecutablePathPtr = newPath;
    if (@available(iOS 27.0, *)) {
        dyldConfig->mainExecutablePathLen_27_0 = strlen(newPath);
    }
    if (ret != KERN_SUCCESS) {
        os_thread_self_restrict_tpro_to_ro();
    }
    return 0;
}

static void overwriteExecPath(const char *newExecPath) {
    // dyld4 keeps the executable path in its config (iOS 15+)
    int (*origGetExecutablePath)(void *dyldPtr, char *buf, uint32_t *bufsize);
    performHookDyldApi("_NSGetExecutablePath", 2, (void **)&origGetExecutablePath, hookOverwriteExecPath);
    _NSGetExecutablePath((char *)newExecPath, NULL);
    performHookDyldApi("_NSGetExecutablePath", 2, (void **)&origGetExecutablePath, origGetExecutablePath);
}

static void *guestEntryPoint(void) {
    uint32_t entryoff = 0;
    const struct mach_header_64 *header = (struct mach_header_64 *)getGuestAppHeader();
    uint8_t *commandPtr = (uint8_t *)header + sizeof(struct mach_header_64);
    struct load_command *command = (struct load_command *)commandPtr;
    for (int i = 0; i < header->ncmds; ++i) {
        if (command->cmd == LC_MAIN) {
            entryoff = ((struct entry_point_command *)commandPtr)->entryoff;
            break;
        }
        commandPtr += command->cmdsize;
        command = (struct load_command *)commandPtr;
    }
    return entryoff ? (void *)header + entryoff : NULL;
}

static NSArray *stringsIn(id value) {
    if (![value isKindOfClass:NSArray.class]) return @[];
    NSMutableArray *out = [NSMutableArray array];
    for (id item in value) if ([item isKindOfClass:NSString.class]) [out addObject:item];
    return out;
}

/// Everything up to "Go!". Returns an error; `committed` says whether the process was already changed.
extern uint32_t dyld_get_sdk_version(const struct mach_header *mh);
extern uint32_t dyld_get_program_sdk_version(void);

/// Every binary Minecraft brings (its program, its frameworks and dylibs) must be accepted by the
/// kernel before anything loads: a refused one would end the process with no message.
static NSString *checkSignatures(NSString *bundlePath, NSString *executable) {
    NSString *program = [bundlePath stringByAppendingPathComponent:executable];
    if (BTGuestMachOEncrypted(program)) return @"This Minecraft IPA is still encrypted. Use a decrypted IPA.";
    if (!BTGuestSignatureValid(program)) {
        return [NSString stringWithFormat:@"iOS doesn’t accept Minecraft’s signature for this copy of Blockintouch (team %@). "
                "Import the certificate again from the store that installed Blockintouch, then set Minecraft up again in Builds.",
                BTGuestTeamIdentifier() ?: @"?"];
    }
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *frameworks = [bundlePath stringByAppendingPathComponent:@"Frameworks"];
    for (NSString *name in [fm contentsOfDirectoryAtPath:frameworks error:nil]) {
        NSString *path = [frameworks stringByAppendingPathComponent:name];
        if ([name.pathExtension isEqualToString:@"framework"]) {
            NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:[path stringByAppendingPathComponent:@"Info.plist"]];
            path = [path stringByAppendingPathComponent:info[@"CFBundleExecutable"] ?: name.stringByDeletingPathExtension];
        } else if (![name.pathExtension isEqualToString:@"dylib"]) {
            continue;
        }
        if ([fm fileExistsAtPath:path] && BTGuestMachOEncrypted(path)) {
            return [NSString stringWithFormat:@"This Minecraft IPA is still encrypted (%@). Use a decrypted IPA.", name];
        }
        if ([fm fileExistsAtPath:path] && !BTGuestSignatureValid(path)) {
            return [NSString stringWithFormat:@"Minecraft’s %@ isn’t signed for this iPad, so it can’t load. Set Minecraft up again in Builds "
                    "(Advanced: try Blockintouch’s signer).", name];
        }
    }
    return nil;
}

static NSString *runGuest(NSDictionary *request, int argc, char **argv, BOOL *committed) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *bundlePath = [hostHome stringByAppendingPathComponent:request[@"bundle"] ?: @""];
    NSString *containerPath = [hostHome stringByAppendingPathComponent:request[@"container"] ?: @""];
    BOOL signedForTeam = [request[@"signed"] boolValue];
    BOOL segCountMismatch = [request[@"segCountMismatch"] boolValue];
    BOOL hide = [request[@"hide"] boolValue];
    NSString *language = [request[@"language"] isKindOfClass:NSString.class] ? request[@"language"] : @"";
    NSArray<NSString *> *extraArguments = stringsIn(request[@"arguments"]);
    NSArray<NSString *> *tweaks = stringsIn(request[@"tweaks"]);
    NSDictionary *environment = [request[@"environment"] isKindOfClass:NSDictionary.class] ? request[@"environment"] : @{};
    // Safe launch: no tweaks and only the essential redirections, loaded the way LiveContainer does.
    BOOL safe = [request[@"safe"] boolValue];
    if (safe) { hide = NO; tweaks = @[]; }
    safeLaunch = safe;
    keychainSlot = [request[@"keychainSlot"] integerValue];
    pendingURL = [request[@"openURL"] isKindOfClass:NSString.class] ? [NSURL URLWithString:request[@"openURL"]] : nil;
    backGestureEnabled = !safe && (request[@"backGesture"] ? [request[@"backGesture"] boolValue] : YES);
    launchBuildID = request[@"buildID"];
    NSDate *tapped = request[@"tapped"];
    tappedAt = [tapped isKindOfClass:NSDate.class] ? tapped.timeIntervalSinceReferenceDate : CFAbsoluteTimeGetCurrent();

    BTGuestStep("check bundle");
    NSDictionary *plist = [NSDictionary dictionaryWithContentsOfFile:[bundlePath stringByAppendingPathComponent:@"Info.plist"]];
    if (!plist) {
        return @"Minecraft isn’t set up in Blockintouch any more. Set the build up again in Builds.";
    }
    // Minecraft for iOS only. (With "Blockintouch's bundle ID" on, its Info.plist carries ours.)
    NSString *identifier = plist[@"CFBundleIdentifier"];
    if (![identifier isEqualToString:BTMinecraftBundleID] && ![identifier isEqualToString:hostBundleID]) {
        return @"Blockintouch only runs Minecraft for iOS (com.mojang.minecraftpe).";
    }
    if (!signedForTeam) {
#if !TARGET_OS_SIMULATOR
        if (@available(iOS 26.0, *)) {
            return @"JIT can’t run Minecraft on iOS 26 or later. Choose Certificate in its Minecraft settings.";
        }
#endif
        if (!BTGuestJITEnabled()) {
            return @"JIT is off. Enable JIT for Blockintouch, or choose Certificate in Minecraft settings.";
        }
        init_bypassDyldLibValidation();
    } else {
        BTGuestStep("verify signatures");
        NSString *problem = checkSignatures(bundlePath, plist[@"CFBundleExecutable"] ?: @"");
        if (problem) return problem;
    }

    NSBundle *appBundle = [[NSBundle alloc] initWithPathForMainBundle:bundlePath];
    if (!appBundle || !appBundle.executablePath) {
        return @"Minecraft’s app folder couldn’t be read. Set the build up again in Builds.";
    }
    // Preferences stay under Minecraft's own identifier whichever bundle ID it runs with.
    guestAppID = BTMinecraftBundleID;
    guestInfo = language.length ? @{@"LCSelectedLanguage": language} : @{};
    // Xbox sign-in: a keychain group of Minecraft's own (per version, or one shared), when the
    // signer granted them. Otherwise Minecraft uses Blockintouch's keychain unchanged (no hooks):
    // sign-in still works and is shared by every version.
    keychainGroup = safe ? nil : BTGuestMinecraftKeychainGroup(keychainSlot);
    if (safe) {
        keychainNote = @"keychain: Blockintouch’s (safe launch)";
    } else if (!BTGuestKeychainGroupAvailable(keychainGroup)) {
        keychainNote = [NSString stringWithFormat:@"keychain: Blockintouch’s (group %@ not granted)", keychainGroup ?: @"?"];
        keychainGroup = nil;
    } else {
        keychainNote = [@"keychain: " stringByAppendingString:keychainGroup];
    }

    // Home: the container, set before anything loads, so Minecraft's paths need no hooks.
    for (NSString *dir in @[@"Library/Caches", @"Library/Preferences", @"Documents/games/com.mojang", @"SystemData"]) {
        [fm createDirectoryAtPath:[containerPath stringByAppendingPathComponent:dir] withIntermediateDirectories:YES attributes:nil error:nil];
    }
    containerInfo = @{};

    BTGuestCrashFact(@"Keychain", keychainNote);
    // UIKit decides behaviour (the scene lifecycle iPadOS 27 requires of new apps, among others)
    // from the program's SDK. Blockintouch is built with a newer SDK than Minecraft, so UIKit is told
    // Minecraft's, as when it runs on its own.
    __block uint32_t guestSDK = 0;
    LCParseMachO(appBundle.executablePath.fileSystemRepresentation, true,
                 ^(const char *path, struct mach_header_64 *header, int fd, void *map, uint64_t size) {
        if (header->cputype == CPU_TYPE_ARM64 && !guestSDK) guestSDK = dyld_get_sdk_version((const struct mach_header *)header);
    });
    uint32_t hostSDK = dyld_get_program_sdk_version();
    uint32_t spoofSDK = (guestSDK && guestSDK < hostSDK) ? guestSDK : 0;
    BTGuestCrashFact(@"SDK", [NSString stringWithFormat:@"Minecraft %u.%u, Blockintouch %u.%u%@", guestSDK >> 16, (guestSDK >> 8) & 0xff,
                              hostSDK >> 16, (hostSDK >> 8) & 0xff, spoofSDK ? @" (UIKit told Minecraft's)" : @""]);

    // From here on the process belongs to Minecraft.
    BTGuestStep("set home");
    *committed = YES;
    NSString *tmpLink = [containerPath stringByAppendingPathComponent:@"tmp"];
    remove(tmpLink.fileSystemRepresentation);
    symlink(getenv("TMPDIR"), tmpLink.fileSystemRepresentation);

    const char *appExecPath = strdup(appBundle.executablePath.fileSystemRepresentation);
    *_CFGetProcessPath() = appExecPath;
    overwriteExecPath(appExecPath);

    setenv("LC_HOME_PATH", hostHome.fileSystemRepresentation, 1);
    setenv("CFFIXED_USER_HOME", containerPath.fileSystemRepresentation, 1);
    setenv("HOME", containerPath.fileSystemRepresentation, 1);
    for (id key in environment) {
        id value = environment[key];
        if ([key isKindOfClass:NSString.class] && [value isKindOfClass:NSString.class]) {
            setenv([key UTF8String], [value UTF8String], 1);
        }
    }

    BTGuestStep("swap bundle");
    overwriteMainNSBundle(appBundle);
    overwriteMainCFBundle();
    // Minecraft reads its own Info.plist and resources through these; a failed swap would hand it
    // Blockintouch's and crash it later in a confusing place.
    NSString *swapped = (__bridge NSString *)CFBundleGetIdentifier(CFBundleGetMainBundle());
    if (![NSBundle.mainBundle.bundlePath isEqualToString:appBundle.bundlePath] ||
        ![NSBundle.mainBundle.bundleIdentifier isEqualToString:identifier] || ![swapped isEqualToString:identifier] ||
        ![NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleExecutable"]) {
        return [NSString stringWithFormat:@"Blockintouch couldn’t hand its app bundle to Minecraft on this iOS version "
                "(main bundle %@, CF bundle %@). Please send the crash report from Diagnostics.",
                NSBundle.mainBundle.bundleIdentifier ?: @"?", swapped ?: @"?"];
    }

    NSMutableArray<NSString *> *arguments = NSProcessInfo.processInfo.arguments.mutableCopy;
    arguments[0] = appBundle.executablePath;
    [arguments addObjectsFromArray:extraArguments];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wundeclared-selector"
    [NSProcessInfo.processInfo performSelector:@selector(setArguments:) withObject:arguments];
#pragma clang diagnostic pop
    NSProcessInfo.processInfo.processName = appBundle.infoDictionary[@"CFBundleExecutable"];
    *_CFGetProgname() = NSProcessInfo.processInfo.processName.UTF8String;
    Class swiftProcessInfo = NSClassFromString(@"_NSSwiftProcessInfo");
    if (swiftProcessInfo) {
        SEL selector = @selector(arguments);
        method_setImplementation(class_getInstanceMethod(swiftProcessInfo, selector),
                                 class_getMethodImplementation(NSProcessInfo.class, selector));
    }

    // One-time redirections, all before Minecraft's own initializers run. None of them is on a
    // file, render, input or audio path: preferences sources are made once per domain, the keychain
    // and app-group lookups happen at sign-in and start-up, dlsym at library lookups.
    BTGuestStep("hooks");
    NSMutableArray *hooks = [NSMutableArray arrayWithObjects:@"NSBundle.mainBundle (set once)", @"executable path (set once)", nil];
    NUDGuestHooksInit();
    [hooks addObject:@"preferences: CFPrefsPlistSource init"];
    if (keychainGroup.length) {
        SecItemGuestHooksInit();
        [hooks addObject:@"keychain: SecItem*, SecKey* (sign-in only)"];
    }
    [hooks addObject:keychainNote];
    NSFMGuestHooksInit();
    [hooks addObject:@"app groups: containerURLForSecurityApplicationGroupIdentifier"];
    // the guest's own crash handler would hide ours
    NSSetUncaughtExceptionHandler(&uncaughtException);
    litehook_rebind_symbol(LITEHOOK_REBIND_GLOBAL, NSSetUncaughtExceptionHandler, hook_do_nothing, nil);
    DyldHooksInit(hide, false, spoofSDK);
    [hooks addObject:hide ? @"dyld: dlsym, image list (hidden)" : @"dyld: dlsym"];
    if (spoofSDK) [hooks addObject:@"dyld: program SDK version (Minecraft's)"];

    BTGuestStep("dlopen Minecraft");
    appMainImageIndex = _dyld_image_count();
    __block void *handle = NULL;
    void (^load)(void) = ^{ handle = dlopen_nolock(appExecPath, RTLD_LAZY | RTLD_GLOBAL | RTLD_FIRST); };
    BOOL ios27 = NO;
    if (@available(iOS 27.0, *)) ios27 = YES;
    if (ios27 && segCountMismatch) bypass_linkedit_checks(load);
    else load();
    appExecutableHandle = handle;
    if (!handle || (uint64_t)handle > 0xf00000000000) {
        const char *error = dlerror();
        NSString *text = error ? @(error) : @"unknown error";
        if ([text containsString:@"signature"] || [text containsString:@"not valid for use in process"] ||
            [text containsString:@"Team ID"]) {
            return [NSString stringWithFormat:@"Minecraft is signed for a different team than this copy of Blockintouch (%@). "
                    "Import the certificate from the store that installed Blockintouch, then set Minecraft up again. (%@)",
                    BTGuestTeamIdentifier() ?: @"?", text];
        }
        return [@"Minecraft couldn’t be loaded: " stringByAppendingString:text];
    }
    BTGuestStep("loaded Minecraft");

    BTMinecraftHooksInit();
    [hooks addObject:@"Game Center sign-in sheet, purchases (off)"];
    activeHooks = hooks;

    // Tweaks, in the order chosen; none at all in safe mode or when none are on.
    NSMutableArray *notes = [NSMutableArray array];
    for (NSString *relative in tweaks) {
        NSString *path = [hostHome stringByAppendingPathComponent:relative];
        if ([path.pathExtension.lowercaseString isEqualToString:@"framework"]) {
            NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:[path stringByAppendingPathComponent:@"Info.plist"]];
            path = [path stringByAppendingPathComponent:info[@"CFBundleExecutable"] ?: path.lastPathComponent.stringByDeletingPathExtension];
        }
        void *tweak = dlopen(path.fileSystemRepresentation, RTLD_LAZY | RTLD_GLOBAL);
        const char *error = tweak ? NULL : dlerror();
        [notes addObject:tweak ? [@"loaded " stringByAppendingString:relative.lastPathComponent]
                               : [NSString stringWithFormat:@"failed %@: %s", relative.lastPathComponent, error ?: "?"]];
    }
    tweakNotes = notes;
    BTGuestCrashFact(@"Hooks", [hooks componentsJoinedByString:@"; "]);
    BTGuestCrashFact(@"Tweaks", notes.count ? [notes componentsJoinedByString:@"; "] : @"none");

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wundeclared-selector"
    [NSUserDefaults performSelector:@selector(initialize)];
#pragma clang diagnostic pop
    BTGuestStep("load bundle");
    NSError *bundleError;
    if (![appBundle loadAndReturnError:&bundleError]) {
        return [NSString stringWithFormat:@"Minecraft’s bundle didn’t load: %@", bundleError.localizedDescription];
    }

    int (*appMain)(int, char **, char **) = guestEntryPoint();
    if (!appMain) return @"Minecraft’s start function wasn’t found.";

    [BTInGame.shared start];

    // argv: Minecraft's path, the launcher's own arguments, then the ones from Minecraft settings
    int count = argc + (int)extraArguments.count;
    char **guestArgv = calloc(count + 1, sizeof(char *));
    guestArgv[0] = (char *)appExecPath;
    for (int i = 1; i < argc; i++) guestArgv[i] = argv[i];
    for (NSUInteger i = 0; i < extraArguments.count; i++) guestArgv[argc + i] = strdup(extraArguments[i].UTF8String);

    BTLog(@"[Blockintouch] jumping to Minecraft's main %p", appMain);
    BTGuestStep("main start");
    mainAt = CFAbsoluteTimeGetCurrent();
    int code = appMain(count, guestArgv, environ);
    return [NSString stringWithFormat:@"Minecraft ended (code %d).", code];
}

void BTGuestRunPendingIfNeeded(int argc, char **argv) {
    @autoreleasepool {
        NSString *home = NSHomeDirectory();
        NSString *requestPath = [home stringByAppendingPathComponent:BTGuestRequestPath];
        NSDictionary *request = [NSDictionary dictionaryWithContentsOfFile:requestPath];
        if (!request) return;
        // One request, one launch: if the game crashes, opening Blockintouch again shows the launcher.
        [NSFileManager.defaultManager removeItemAtPath:requestPath error:nil];
        NSDate *created = request[@"created"];
        if (![created isKindOfClass:NSDate.class] || fabs(created.timeIntervalSinceNow) > 120) return;

        hostHome = home;
        hostBundle = NSBundle.mainBundle;
        hostBundleID = hostBundle.bundleIdentifier;
        hostDefaults = NSUserDefaults.standardUserDefaults;
        verbose = [request[@"verbose"] boolValue];
        NSString *version = [request[@"version"] isKindOfClass:NSString.class] ? request[@"version"] : @"?";
        BTGuestStepsBegin([NSString stringWithFormat:@"launch %@ (%@)", version, request[@"buildID"] ?: @"?"]);
        BTGuestCrashInstall(home);
        BTGuestCrashFact(@"Minecraft", [NSString stringWithFormat:@"%@ (%@)", version, request[@"buildID"] ?: @"?"]);
        BTGuestCrashFact(@"Signing", [request[@"signed"] boolValue] ? @"certificate (JIT-less)" : @"JIT");
        BTGuestCrashFact(@"Signer", [request[@"signer"] isKindOfClass:NSString.class] ? request[@"signer"] : @"?");
        BTGuestCrashFact(@"Safe launch", [request[@"safe"] boolValue] ? @"yes" : @"no");
        [NSFileManager.defaultManager removeItemAtPath:[home stringByAppendingPathComponent:BTGuestErrorPath] error:nil];

        BOOL committed = NO;
        NSString *error = runGuest(request, argc, argv, &committed);
        if (!error) return;
        BTGuestStep([@"stopped: " stringByAppendingString:error].UTF8String);
        reportError(error);
        if (!committed) return;
        // The process was half taken over: start clean.
        BTGuestRelaunch();
        CFRunLoopRun();
        exit(1);
    }
}
