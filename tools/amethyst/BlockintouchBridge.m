// Blockintouch's entry points into Amethyst (github.com/AngelAuraMC/Amethyst-iOS, GPL-3.0).
//
// CI copies this file into Amethyst's Natives/ folder and builds Amethyst's code as a dylib
// (`AngelAuraAmethyst`, at the root of Blockintouch.app, where Amethyst's Java side loads it
// from with System.load). Blockintouch is AGPL-3.0; GPL-3.0 code is combined with it under
// AGPL-3.0 section 13. Amethyst's own notices ship in the IPA (Amethyst-LICENSE.txt,
// Amethyst-NOTICE.txt).
//
// What this replaces: Amethyst's main() (its env and folder setup) and the launch half of its
// LauncherNavigationController (version download, then SurfaceViewController). Blockintouch's
// SwiftUI app stays the UIApplication; Amethyst takes over its window when the game starts.

#import <UIKit/UIKit.h>
#include <dlfcn.h>
#include <stdlib.h>
#include <sys/stat.h>

#import "authenticator/BaseAuthenticator.h"
#import "JavaGUIViewController.h"
#import "JavaLauncher.h"
#import "LauncherNavigationController.h"
#import "LauncherPreferences.h"
#import "LauncherSplitViewController.h"
#import "MinecraftResourceDownloadTask.h"
#import "PLProfiles.h"
#import "SurfaceViewController.h"
#import "ios_uikit_bridge.h"
#import "utils.h"

// main.m (built with main renamed, see tools/amethyst/build.sh)
bool init_checkForJailbreak();
void init_redirectStdio();
void init_logDeviceAndVer(char *argument);
void init_setupResolvConf();
void init_setupAccounts();
void init_setupCustomControls();
// UIKit+hook.m
extern __weak UIWindow *mainWindow;
// main.m's main(), renamed by build.sh
int amethyst_app_main(int argc, char *argv[]);

#define BIT_API __attribute__((visibility("default"))) __attribute__((used))

typedef void (*bit_progress_fn)(void *context, double fraction, const char *text);
typedef void (*bit_done_fn)(void *context, int ok, const char *message);

static BOOL started;
static NSDictionary *pendingMetadata;
static MinecraftResourceDownloadTask *currentTask;

static UIWindow *keyWindow(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (window.isKeyWindow) return window;
        }
        UIWindow *first = ((UIWindowScene *)scene).windows.firstObject;
        if (first) return first;
    }
    return nil;
}

/// Bundled runtimes (java_runtimes/java-N-openjdk) become Amethyst's "internal" Java N.
static void registerBundledRuntimes(void) {
    NSString *dir = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"java_runtimes"];
    NSMutableDictionary *homes = [getPrefObject(@"java.java_homes") mutableCopy] ?: [NSMutableDictionary new];
    NSMutableArray<NSNumber *> *bundled = [NSMutableArray new];
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil]) {
        if (![name hasPrefix:@"java-"] || ![name hasSuffix:@"-openjdk"]) continue;
        NSString *major = [[name stringByReplacingOccurrencesOfString:@"java-" withString:@""]
            stringByReplacingOccurrencesOfString:@"-openjdk" withString:@""];
        if (major.intValue > 0) [bundled addObject:@(major.intValue)];
    }
    [bundled sortUsingSelector:@selector(compare:)];
    // "internal" entries this build doesn't carry go; the bundled ones come in.
    for (NSString *key in homes.allKeys) {
        if (key.intValue > 0 && [homes[key] isEqual:@"internal"] && ![bundled containsObject:@(key.intValue)]) {
            [homes removeObjectForKey:key];
        }
    }
    for (NSNumber *major in bundled) homes[major.stringValue] = @"internal";
    // Defaults per game era ("1_16_5_older": 8, "1_17_newer": 17...) that point at a missing
    // runtime move to the nearest newer one this build has, else the newest.
    NSMutableDictionary *defaults = [homes[@"0"] mutableCopy] ?: [NSMutableDictionary new];
    for (NSString *tag in defaults.allKeys) {
        NSString *wanted = defaults[tag];
        if (homes[wanted] != nil || bundled.count == 0) continue;
        NSNumber *pick = bundled.lastObject;
        for (NSNumber *major in bundled) {
            if (major.intValue >= wanted.intValue) { pick = major; break; }
        }
        defaults[tag] = pick.stringValue;
    }
    homes[@"0"] = defaults;
    setPrefObject(@"java.java_homes", homes);
}

/// Amethyst's main() minus UIApplicationMain. `home` is AME_HOME (the Java folder in Documents).
/// Idempotent: the second call does nothing. Main thread only.
BIT_API int bit_ame_start(const char *home) {
    if (started) return 0;
    if (!home) return 1;
    NSString *homePath = @(home);
    [NSFileManager.defaultManager createDirectoryAtPath:homePath withIntermediateDirectories:YES attributes:nil error:nil];
    char *real = realpath(home, NULL);
    if (!real) return 2;
    setenv("AME_HOME", real, 1);
    free(real);
    setenv("BUNDLE_PATH", NSBundle.mainBundle.bundlePath.UTF8String, 1);

    isJailbroken = init_checkForJailbreak();
    init_redirectStdio();
    init_logDeviceAndVer((char *)NSBundle.mainBundle.executablePath.UTF8String);
    loadPreferences(NO);
    init_hookFunctions();
    init_hookUIKitConstructor();
    debugLogEnabled = getPrefBool(@"general.debug_logging");
    // Amethyst had this on, and saved it: it sends OptiFine's cape address to a third party's server.
    // Off once; Amethyst's settings can turn it on again.
    if (![NSUserDefaults.standardUserDefaults boolForKey:@"BITCosmeticaOff"]) {
        setPrefBool(@"general.cosmetica", NO);
        [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"BITCosmeticaOff"];
    }
    init_setupResolvConf();
    init_setupMultiDir();
    toggleIsolatedPref(NO);
    [PLProfiles updateCurrent];
    init_setupAccounts();
    init_setupCustomControls();
    registerBundledRuntimes();
    mainWindow = keyWindow();
    started = YES;
    NSLog(@"[Blockintouch] Amethyst core started, AME_HOME=%s", getenv("AME_HOME"));
    return 0;
}

/// GAME_DIR: versions/, libraries/, assets/ (after bit_ame_start).
BIT_API const char *bit_ame_game_dir(void) {
    return getenv("GAME_DIR");
}

/// Java's launcher calls the app's main() again on a new thread once JLI_Launch runs
/// (OpenJDK's MacOSXStartup). Blockintouch's main() passes that call here; Amethyst's main()
/// sees pJLI_Launch and continues the launch. Never returns in practice.
BIT_API int bit_ame_java_main(int argc, char *argv[]) {
    if (!pJLI_Launch) return 1;
    return amethyst_app_main(argc, argv);
}

BIT_API int bit_ame_jit_enabled(void) {
    return isJITEnabled(false) ? 1 : 0;
}

/// 1 when this device needs StikDebug's Universal JIT script (iOS 26+ with TXM).
BIT_API int bit_ame_needs_jit_script(void) {
    DeviceGetJITFlags(YES);
    return DeviceHasJITFlags(JIT_FLAG_FORCE_MIRRORED | JIT_FLAG_HAS_TXM) ? 1 : 0;
}

/// Writes the account Amethyst launches with and selects it. JSON keys as Amethyst's
/// accounts/<username>.json: username, profileId (dashed UUID), accessToken, xboxGamertag
/// (online accounts only: Amethyst only downloads the game for them), expiresAt 0.
BIT_API int bit_ame_set_account(const char *json) {
    if (!json) return 1;
    NSData *data = [NSData dataWithBytes:json length:strlen(json)];
    NSMutableDictionary *auth = [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:nil];
    NSString *name = auth[@"username"];
    if (![auth isKindOfClass:NSDictionary.class] || name.length == 0 || [name containsString:@"/"]) return 2;
    NSString *path = [NSString stringWithFormat:@"%s/accounts/%@.json", getenv("AME_HOME"), name];
    if (saveJSONToFile(auth, path) != nil) return 3;
    setPrefObject(@"internal.selected_account", name);
    BaseAuthenticator.current = [BaseAuthenticator loadSavedName:name];
    return BaseAuthenticator.current ? 0 : 4;
}

/// Creates or updates the Amethyst profile `name` and selects it. `gameDir` is relative to
/// AME_HOME/instances/default (Blockintouch points it at its own instance folder). `renderer`
/// nil or "" keeps Amethyst's default (auto).
BIT_API int bit_ame_select_profile(const char *name, const char *versionId, const char *gameDir, const char *renderer, const char *javaArgs) {
    if (!name || !versionId) return 1;
    PLProfiles *profiles = PLProfiles.current;
    NSMutableDictionary *profile = [NSMutableDictionary new];
    profile[@"name"] = @(name);
    profile[@"lastVersionId"] = @(versionId);
    if (gameDir && *gameDir) profile[@"gameDir"] = @(gameDir);
    if (renderer && *renderer) profile[@"renderer"] = @(renderer);
    if (javaArgs && *javaArgs) profile[@"javaArgs"] = @(javaArgs);
    NSMutableDictionary *all = [profiles.profiles mutableCopy] ?: [NSMutableDictionary new];
    all[@(name)] = profile;
    profiles.profileDict[@"profiles"] = all;
    profiles.selectedProfileName = @(name); // saves
    return 0;
}

@interface BITProgressObserver : NSObject
@property(nonatomic) MinecraftResourceDownloadTask *task;
@property(nonatomic) bit_progress_fn progress;
@property(nonatomic) bit_done_fn done;
@property(nonatomic) void *context;
@property(nonatomic) BOOL finished;
@end

@implementation BITProgressObserver
- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    NSProgress *progress = self.task.progress;
    if (self.finished) return;
    if (progress.cancelled) return; // handleError reports it
    NSProgress *text = self.task.textProgress;
    text.completedUnitCount = progress.totalUnitCount * progress.fractionCompleted;
    NSString *line = text.localizedAdditionalDescription ?: @"";
    if (self.progress) self.progress(self.context, progress.fractionCompleted, line.UTF8String);
    if (progress.finished) {
        self.finished = YES;
        pendingMetadata = self.task.metadata;
        dispatch_async(dispatch_get_main_queue(), ^{
            [progress removeObserver:self forKeyPath:@"fractionCompleted"];
            currentTask = nil;
            [NSUserDefaults.standardUserDefaults setBool:NO forKey:@"BITHostedDownload"];
            if (pendingMetadata) {
                self.done(self.context, 1, NULL);
            } else {
                NSString *error = [NSUserDefaults.standardUserDefaults stringForKey:@"BITDownloadError"]
                    ?: @"The version's files couldn't be read (no version JSON was loaded).";
                NSLog(@"[Blockintouch] Download finished without the version: %@", error);
                self.done(self.context, 0, error.UTF8String);
            }
        });
    }
}
@end

static BITProgressObserver *currentObserver;

/// Downloads the selected profile's version (Mojang's version JSON, libraries, natives, assets;
/// a Fabric/Quilt profile JSON already in versions/ is resolved through its inheritsFrom) with
/// Amethyst's downloader. `manifest` is Mojang's version_manifest_v2.json. Calls `done` once on
/// the main thread, with Amethyst's error message when it failed.
BIT_API int bit_ame_download(const char *versionId, const char *manifest, bit_progress_fn progress, bit_done_fn done, void *context) {
    if (!started || !versionId || !done) return 1;
    if (currentTask) return 2;
    pendingMetadata = nil;
    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"BITDownloadError"];
    [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"BITHostedDownload"];
    NSMutableArray *list = @[
        @{@"id": @"latest-release", @"type": @"release"},
        @{@"id": @"latest-snapshot", @"type": @"snapshot"}
    ].mutableCopy;
    if (manifest) {
        NSDictionary *object = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:manifest length:strlen(manifest)] options:0 error:nil];
        if ([object isKindOfClass:NSDictionary.class]) {
            [list addObjectsFromArray:object[@"versions"] ?: @[]];
            if (object[@"latest"]) setPrefObject(@"internal.latest_version", object[@"latest"]);
        }
    }
    remoteVersionList = list;
    NSString *version = @(versionId);
    NSDictionary *entry = [list filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"(id == %@)", version]].firstObject
        ?: @{@"id": version, @"type": @"custom"};

    MinecraftResourceDownloadTask *task = [MinecraftResourceDownloadTask new];
    currentTask = task;
    BITProgressObserver *observer = [BITProgressObserver new];
    observer.task = task;
    observer.progress = progress;
    observer.done = done;
    observer.context = context;
    currentObserver = observer;
    task.handleError = ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            if (observer.finished) return;
            observer.finished = YES;
            @try { [task.progress removeObserver:observer forKeyPath:@"fractionCompleted"]; } @catch (id ignored) {}
            currentTask = nil;
            [NSUserDefaults.standardUserDefaults setBool:NO forKey:@"BITHostedDownload"];
            NSString *error = [NSUserDefaults.standardUserDefaults stringForKey:@"BITDownloadError"]
                ?: @"Downloading the game failed, and Amethyst gave no reason (see Java/latestlog.txt).";
            done(context, 0, error.UTF8String);
        });
    };
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        [task downloadVersion:entry];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (observer.finished) return;
            [task.progress addObserver:observer forKeyPath:@"fractionCompleted"
                               options:NSKeyValueObservingOptionInitial context:NULL];
        });
    });
    return 0;
}

/// Starts the game downloaded by bit_ame_download: Amethyst's SurfaceViewController takes the
/// window and starts the JVM (JIT must be on). Main thread only.
BIT_API int bit_ame_launch(void) {
    if (!started) return 1;
    if (!pendingMetadata) return 2;
    if (!BaseAuthenticator.current) return 3;
    UIWindow *window = mainWindow ?: keyWindow();
    if (!window) return 4;
    mainWindow = window;
    UIKit_launchMinecraftSurfaceVC(window, pendingMetadata);
    return 0;
}

/// Runs a Forge or NeoForge installer in Amethyst's Java window (what its Forge screen does), on
/// Java `java` at least: the installer itself is old Java, but what it runs to patch the game needs
/// what the game needs. Java starts once per app run, so Blockintouch has to be opened again before
/// playing. Main thread only.
BIT_API int bit_ame_run_installer(const char *path, int java) {
    if (!started || !path) return 1;
    if (pJLI_Launch) return 5;
    UIWindow *window = mainWindow ?: keyWindow();
    if (!window) return 4;
    mainWindow = window;
    UIViewController *screen = window.rootViewController;
    while (screen.presentedViewController && !screen.presentedViewController.isBeingDismissed) screen = screen.presentedViewController;
    if (!screen) return 4;
    JavaGUIViewController *installer = [JavaGUIViewController new];
    installer.filepath = @(path);
    installer.hitEnterAfterWindowShown = YES;
    if (!installer.requiredJavaVersion) return 6; // it has said why
    // read-only, but this is what it hands to launchJVM
    if (java > installer.requiredJavaVersion) [installer setValue:@(java) forKey:@"requiredJavaVersion"];
    installer.modalPresentationStyle = UIModalPresentationFullScreen;
    [screen presentViewController:installer animated:YES completion:nil];
    return 0;
}

/// Shows Amethyst's own launcher (versions, Fabric/Quilt/Forge installers, Modrinth modpacks,
/// controls editor, settings) in Blockintouch's window. Blockintouch's UI doesn't come back
/// until the app is opened again.
BIT_API int bit_ame_open_launcher(void) {
    if (!started) return 1;
    UIWindow *window = mainWindow ?: keyWindow();
    if (!window) return 4;
    mainWindow = window;
    launchInitialViewController(window);
    [window makeKeyAndVisible];
    return 0;
}
