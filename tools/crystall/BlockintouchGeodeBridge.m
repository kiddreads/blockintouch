// Blockintouch's entry points into Crystall (github.com/Nichtpio1/crystall-ios, GPL-3.0), which
// Blockintouch calls Geode. GPL-3.0 code is combined with Blockintouch (AGPL-3.0) under AGPL-3.0
// section 13; Crystall's notices ship in Geode/.
//
// tools/crystall/build.sh copies this file into Crystall's Natives/ folder and builds its code as
// Blockintouch.app/Geode/Crystall.dylib.
//
// It stays thin on purpose. Crystall's own code downloads and checks the game, picks Java, the
// renderer, LWJGL/SDL and the memory, shows the game and runs its installers and settings pages.
// This file only replaces main() and the app delegate, hands over the account, the installation
// and the settings, and tells Blockintouch what happened.

#import "BlockintouchGeode.h"
#include <stdlib.h>

// The real ones in here
#undef mainBundle
#undef bundleIdentifier
#undef imageNamed

#import "authenticator/BaseAuthenticator.h"
#import "CrystallJavaDownloader.h"
#import "CustomControlsViewController.h"
#import "JavaGUIViewController.h"
#import "JavaLauncher.h"
#import "LauncherNavigationController.h"
#import "LauncherPrefContCfgViewController.h"
#import "LauncherPreferences.h"
#import "LauncherPreferencesViewController.h"
#import "LauncherSplitViewController.h"
#import "MinecraftResourceDownloadTask.h"
#import "PLProfiles.h"
#import "SurfaceViewController.h"
#import "ios_uikit_bridge.h"
#import "utils.h"

// main.m (its main() is renamed, see CMakeLists.txt)
bool init_checkForJailbreak();
void init_redirectStdio();
void init_logDeviceAndVer(char *argument);
void init_setupResolvConf();
void init_setupAccounts();
void init_setupCustomControls();
int crystall_app_main(int argc, char *argv[]);
// JavaLauncher.m (patches/0006)
NSArray<NSString *> *BITGeodeChooseRenderer(NSDictionary *launchTarget);
// UIKit+hook.m
extern __weak UIWindow *mainWindow;

@interface BaseAuthenticator (BITGeode)
- (id)initWithData:(NSMutableDictionary *)data; // BaseAuthenticator.m
@end

#define BIT_API __attribute__((visibility("default"))) __attribute__((used))

typedef void (*bit_progress_fn)(void *context, double fraction, const char *text);
typedef void (*bit_done_fn)(void *context, int ok, const char *message);
typedef void (*bit_return_fn)(const char *message);

static BOOL started;
static NSDictionary *pendingMetadata;
static MinecraftResourceDownloadTask *currentTask;
static NSString *downloadError;
static bit_return_fn onReturn;

#pragma mark - Bundle

@implementation NSBundle (BITGeode)
+ (NSBundle *)bit_geodeBundle {
    static NSBundle *geode;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        geode = [NSBundle bundleWithPath:[NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"Geode"]] ?: NSBundle.mainBundle;
    });
    return geode;
}
- (NSString *)bit_bundleIdentifier {
    return (self == NSBundle.bit_geodeBundle ? NSBundle.mainBundle : self).bundleIdentifier;
}
@end

@implementation UIImage (BITGeode)
+ (UIImage *)bit_imageNamed:(NSString *)name {
    return [UIImage imageNamed:name inBundle:NSBundle.bit_geodeBundle compatibleWithTraitCollection:nil] ?: [UIImage imageNamed:name];
}
@end

NSString *BITAppPath(void) { return NSBundle.mainBundle.bundlePath; }

#pragma mark - Helpers

static UIWindow *frontWindow(void) {
    UIWindow *any = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (window.isKeyWindow) return window;
            if (!any) any = window;
        }
    }
    return any;
}

static UIWindow *gameWindow(void) {
    UIWindow *window = mainWindow ?: frontWindow();
    mainWindow = window;
    return window;
}

static UIViewController *front(void) {
    UIViewController *screen = gameWindow().rootViewController;
    while (screen.presentedViewController && !screen.presentedViewController.isBeingDismissed) screen = screen.presentedViewController;
    return screen;
}

static NSDictionary *dictionary(const char *json) {
    if (!json) return nil;
    id object = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:json length:strlen(json)]
                                                options:NSJSONReadingMutableContainers error:nil];
    return [object isKindOfClass:NSDictionary.class] ? object : nil;
}

BOOL BITGeodeTookDialog(NSString *title, NSString *message) {
    if (!currentTask) return NO;
    NSLog(@"[Blockintouch] %@: %@", title, message);
    downloadError = message;
    return YES;
}

BOOL BITGeodeReturned(UIWindow *window) {
    if (onReturn) onReturn("");
    UIViewController *root = window.rootViewController;
    if ([root isKindOfClass:LauncherSplitViewController.class] || [root isKindOfClass:SurfaceViewController.class]) return NO;
    if ([root.presentedViewController isKindOfClass:JavaGUIViewController.class]) [root dismissViewControllerAnimated:YES completion:nil];
    return YES;
}

#pragma mark - Start

/// Crystall's main() without UIApplicationMain and without what goes online by itself (its crash
/// reports, update check, PC link). `home` is AME_HOME. Idempotent. Main thread only.
BIT_API int bit_cry_start(const char *home) {
    if (started) return 0;
    if (!home) return 1;
    [NSFileManager.defaultManager createDirectoryAtPath:@(home) withIntermediateDirectories:YES attributes:nil error:nil];
    char *real = realpath(home, NULL);
    if (!real) return 2;
    setenv("AME_HOME", real, 1);
    free(real);
    setenv("GIGACAGE_ENABLED", "0", 1); // as in Crystall's main()
    setenv("BUNDLE_PATH", NSBundle.bit_geodeBundle.bundlePath.UTF8String, 1);

    isJailbroken = init_checkForJailbreak();
    init_redirectStdio();
    init_logDeviceAndVer((char *)NSBundle.mainBundle.executablePath.UTF8String);
    loadPreferences(NO);
    init_hookFunctions();
    init_hookUIKitConstructor();
    debugLogEnabled = getPrefBool(@"general.debug_logging");
    init_setupResolvConf();
    init_setupMultiDir();
    toggleIsolatedPref(NO);
    [PLProfiles updateCurrent];
    init_setupAccounts();
    init_setupCustomControls();
    gameWindow();

    // Crystall's scene and app delegate
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        CallbackBridge_pauseGameIfNeed();
    }];
    [center addObserverForName:UIApplicationWillTerminateNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        if (fatalExitGroup == nil) return;
        dispatch_group_leave(fatalExitGroup);
        fatalExitGroup = nil;
    }];
    started = YES;
    NSLog(@"[Blockintouch] Geode core (based on Crystall) started, AME_HOME=%s", getenv("AME_HOME"));
    return 0;
}

/// Called on the main thread when the game or an installer gave the screen back.
BIT_API int bit_cry_on_return(bit_return_fn callback) {
    onReturn = callback;
    return 0;
}

/// Java's launcher calls the app's main() again on a new thread (OpenJDK's MacOSXStartup);
/// Blockintouch's main() passes that call here. Crystall's main() sees pJLI_Launch and goes on.
BIT_API int bit_cry_java_main(int argc, char *argv[]) {
    if (!pJLI_Launch) return 1;
    return crystall_app_main(argc, argv);
}

BIT_API int bit_cry_jit_enabled(void) { return isJITEnabled(false) ? 1 : 0; }

#pragma mark - Settings, account, installation

/// Changes one of Crystall's settings ("video.resolution") to a JSON value ({"value": 80}).
BIT_API int bit_cry_set_pref(const char *key, const char *json) {
    id value = dictionary(json)[@"value"];
    if (!started || !key || !value) return 1;
    setPrefObject(@(key), value);
    return 0;
}

/// The Microsoft account Blockintouch is signed in with, in Crystall's own form: username,
/// profileId (dashed), xboxGamertag, xuid, expiresAt, accessToken, profilePicURL. Crystall plays only with
/// an account from Microsoft that owns Minecraft (BaseAuthenticator.mayPlay), and that check runs
/// unchanged: an account without a gamertag is refused. The token goes into the Keychain, not a file.
BIT_API int bit_cry_set_account(const char *json) {
    NSMutableDictionary *auth = (NSMutableDictionary *)dictionary(json);
    NSString *name = auth[@"username"];
    if (!started || ![name isKindOfClass:NSString.class] || name.length == 0 || [name containsString:@"/"]) return 2;
    for (NSString *key in @[@"xboxGamertag", @"xuid", @"profileId", @"accessToken"]) {
        if (![auth[key] isKindOfClass:NSString.class] || [auth[key] length] == 0) return 3;
    }
    auth[@"msaRefreshToken"] = @""; // Blockintouch renews the sign-in
    if (![[[MicrosoftAuthenticator alloc] initWithData:auth] saveChanges]) return 4;
    setPrefObject(@"internal.selected_account", name);
    BaseAuthenticator.current = [BaseAuthenticator loadSavedName:name];
    return BaseAuthenticator.mayPlay ? 0 : 3;
}

/// Creates or updates a Crystall profile (JSON, its own keys: name, lastVersionId, gameDir, renderer,
/// javaArgs, javaVersion, crystallShader, crystallMod, defaultTouchCtrl) and selects it. An empty
/// value means Crystall's default.
BIT_API int bit_cry_select_profile(const char *json) {
    NSDictionary *wanted = dictionary(json);
    NSString *name = wanted[@"name"];
    if (!started || ![name isKindOfClass:NSString.class] || name.length == 0) return 1;
    PLProfiles *profiles = PLProfiles.current;
    NSMutableDictionary *all = [profiles.profiles mutableCopy] ?: [NSMutableDictionary new];
    NSMutableDictionary *profile = [(NSDictionary *)all[name] mutableCopy] ?: [NSMutableDictionary new];
    [wanted enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSString *value, BOOL *stop) {
        if ([value isKindOfClass:NSString.class] && value.length) profile[key] = value; else [profile removeObjectForKey:key];
    }];
    all[name] = profile;
    profiles.profileDict[@"profiles"] = all;
    profiles.selectedProfileName = name; // saves
    return 0;
}

/// Chooses the renderer where only one can draw the version, and returns the mods Crystall will set
/// aside for it (mods/crystall-metal-off; they come back with another renderer) as a JSON array the
/// caller frees. After bit_cry_select_profile; `loader` is "fabric", another one or empty.
BIT_API char *bit_cry_choose_renderer(const char *minecraft, const char *loader) {
    if (!started || !minecraft) return NULL;
    BOOL fabric = loader && strcmp(loader, "fabric") == 0;
    NSArray *files = BITGeodeChooseRenderer(@{@"id": @(minecraft), @"mainClass": fabric ? @"net.fabricmc.loader" : @""});
    NSData *json = [NSJSONSerialization dataWithJSONObject:files options:0 error:nil];
    return strdup([[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding].UTF8String);
}

#pragma mark - Download

@interface BITGeodeProgress : NSObject
@property(nonatomic) MinecraftResourceDownloadTask *task;
@property(nonatomic) bit_progress_fn progress;
@property(nonatomic) bit_done_fn done;
@property(nonatomic) void *context;
@property(nonatomic) BOOL finished, observing;
@end

@implementation BITGeodeProgress
// Main thread. Once.
- (void)finish:(NSString *)error {
    if (self.finished) return;
    self.finished = YES;
    if (self.observing) [self.task.progress removeObserver:self forKeyPath:@"fractionCompleted"];
    self.observing = NO;
    pendingMetadata = error ? nil : self.task.metadata;
    if (!error && !pendingMetadata) error = @"The version's files couldn't be read.";
    currentTask = nil;
    self.done(self.context, error == nil, error.UTF8String);
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    NSProgress *progress = self.task.progress;
    if (self.finished || progress.cancelled) return; // handleError reports a cancelled one
    NSProgress *text = self.task.textProgress;
    text.completedUnitCount = progress.totalUnitCount * progress.fractionCompleted;
    if (self.progress) self.progress(self.context, progress.fractionCompleted, (text.localizedAdditionalDescription ?: @"").UTF8String);
    if (progress.finished) dispatch_async(dispatch_get_main_queue(), ^{ [self finish:nil]; });
}
@end

/// Crystall's downloader for the selected profile's version: fetches what is missing, checks it and
/// reads the version for bit_cry_launch. `manifest` is Mojang's version_manifest_v2.json. Calls
/// `done` once on the main thread.
BIT_API int bit_cry_download(const char *versionId, const char *manifest, bit_progress_fn progress, bit_done_fn done, void *context) {
    if (!started || !versionId || !done) return 1;
    if (currentTask) return 2;
    pendingMetadata = nil;
    downloadError = nil;
    NSMutableArray *list = [NSMutableArray new];
    NSDictionary *mojang = dictionary(manifest);
    if ([mojang[@"versions"] isKindOfClass:NSArray.class]) [list addObjectsFromArray:mojang[@"versions"]];
    if ([mojang[@"latest"] isKindOfClass:NSDictionary.class]) setPrefObject(@"internal.latest_version", mojang[@"latest"]);
    remoteVersionList = list;
    NSString *version = @(versionId);
    NSDictionary *entry = [list filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"id == %@", version]].firstObject
        ?: @{@"id": version, @"type": @"custom"};

    MinecraftResourceDownloadTask *task = currentTask = [MinecraftResourceDownloadTask new];
    BITGeodeProgress *observer = [BITGeodeProgress new];
    observer.task = task;
    observer.progress = progress;
    observer.done = done;
    observer.context = context;
    task.handleError = ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            [observer finish:downloadError ?: @"Downloading the game failed (see Geode/latestlog.txt)."];
        });
    };
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        [task downloadVersion:entry];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (observer.finished) return;
            observer.observing = YES;
            [task.progress addObserver:observer forKeyPath:@"fractionCompleted" options:NSKeyValueObservingOptionInitial context:NULL];
        });
    });
    return 0;
}

#pragma mark - Play

/// Starts what bit_cry_download read, the way Crystall's Play button does: its Java check, then
/// its game screen, which starts Java. Main thread only.
BIT_API int bit_cry_launch(void) {
    if (!started) return 1;
    if (pJLI_Launch) return 5; // Java has run in this process
    if (!pendingMetadata) return 2;
    if (!BaseAuthenticator.mayPlay) return 3;
    UIWindow *window = gameWindow();
    if (!window) return 4;
    NSDictionary *metadata = pendingMetadata;
    localVersionList = remoteVersionList = nil;
    [CrystallJavaDownloader ensureJavaForMetadata:metadata from:front() ready:^{
        UIKit_launchMinecraftSurfaceVC(window, metadata);
    }];
    return 0;
}

/// Runs an installer (Forge, NeoForge) in Crystall's Java window, on Java `java` at least: the
/// installer itself is old Java, but what it runs to patch the game needs what the game needs.
/// Minecraft's Java can start once per app run, so Blockintouch has to be opened again before
/// playing. Main thread only.
BIT_API int bit_cry_run_installer(const char *path, int java) {
    if (!started || !path) return 1;
    if (pJLI_Launch) return 5;
    UIViewController *screen = front();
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

#pragma mark - Crystall's own screens

/// Crystall's settings page without its sidebar: the account button next to the help button comes
/// from there.
@interface BITGeodeSettings : LauncherPreferencesViewController
@end

@implementation BITGeodeSettings
- (void)viewWillAppear:(BOOL)animated {
    BOOL detail = self.hasDetail;
    self.hasDetail = NO;
    [super viewWillAppear:animated];
    self.hasDetail = detail;
    self.navigationItem.rightBarButtonItem = [self drawHelpButton];
}
@end

/// Shows one of Crystall's pages over Blockintouch: "settings", "controls" (its touch layout
/// editor) or "controller" (button mapping).
BIT_API int bit_cry_open_page(const char *name) {
    if (!started || !name) return 1;
    UIViewController *screen = front();
    if (!screen) return 4;
    NSString *page = @(name);
    if ([page isEqualToString:@"controls"]) {
        CustomControlsViewController *editor = [CustomControlsViewController new];
        editor.modalPresentationStyle = UIModalPresentationOverFullScreen;
        editor.setDefaultCtrl = ^(NSString *file) { setPrefObject(@"control.default_ctrl", file); };
        editor.getDefaultCtrl = ^{ return (NSString *)getPrefObject(@"control.default_ctrl"); };
        [screen presentViewController:editor animated:YES completion:nil];
        return 0;
    }
    UIViewController *content;
    if ([page isEqualToString:@"settings"]) {
        content = [[BITGeodeSettings alloc] initWithStyle:UITableViewStyleInsetGrouped];
        content.title = @"Geode settings";
        __weak UIViewController *weakScreen = screen;
        content.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
            primaryAction:[UIAction actionWithHandler:^(UIAction *action) { [weakScreen dismissViewControllerAnimated:YES completion:nil]; }]];
    } else if ([page isEqualToString:@"controller"]) {
        content = [[LauncherPrefContCfgViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    } else {
        return 2;
    }
    UINavigationController *frame = [[UINavigationController alloc] initWithRootViewController:content];
    frame.modalPresentationStyle = UIModalPresentationFormSheet;
    frame.modalInPresentation = YES;
    [screen presentViewController:frame animated:YES completion:nil];
    return 0;
}

/// Shows Crystall's whole launcher in Blockintouch's window, with a button in its sidebar that
/// brings Blockintouch back.
BIT_API int bit_cry_open_launcher(void) {
    if (!started) return 1;
    UIWindow *window = gameWindow();
    if (!window) return 4;
    UIViewController *ours = window.rootViewController;
    if ([ours isKindOfClass:LauncherSplitViewController.class]) return 0;
    launchInitialViewController(window);
    UISplitViewController *split = (UISplitViewController *)window.rootViewController;
    [split loadViewIfNeeded];
    UINavigationController *sidebar = (UINavigationController *)split.viewControllers.firstObject;
    if ([sidebar isKindOfClass:UINavigationController.class]) {
        __weak UIWindow *weakWindow = window;
        UIAction *back = [UIAction actionWithTitle:@"Blockintouch" image:[UIImage systemImageNamed:@"chevron.backward"] identifier:nil
            handler:^(UIAction *action) { weakWindow.rootViewController = ours; }];
        sidebar.viewControllers.firstObject.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithPrimaryAction:back];
    }
    [window makeKeyAndVisible];
    return 0;
}
