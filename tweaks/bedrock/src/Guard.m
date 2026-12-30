// Launch guard: deferred installs, per-step logging and safe mode. AGPL-3.0.
//
// Documents/BedrockTweaks.launching exists from the moment the first tweak loads until the game has run
// for 15 seconds (or goes to the background, or quits). Finding it at launch means the last one died, so
// nothing is installed this time, the log of the dead launch is kept as BedrockTweaks.crash.log, and
// the player is told. The launch after a safe one tries the tweaks again. "safeMode": false turns it off.
#import <mach-o/dyld.h>
#import "BTCommon.h"

static const NSTimeInterval survival = 15;

static NSString *documentsPath(NSString *name) {
    return [NSHomeDirectory() stringByAppendingPathComponent:[@"Documents/" stringByAppendingString:name]];
}

void BTTStep(NSString *name, dispatch_block_t block) {
    BTTLog(@"%@: installing", name);
    @try {
        block();
        BTTLog(@"%@: step finished", name);
    } @catch (NSException *exception) {
        BTTLog(@"%@: FAILED, %@: %@", name, exception.name, exception.reason);
    }
}

// UIKit isn't ready while dylib constructors run, so anything that touches it waits for this.
void BTTAtLaunch(dispatch_block_t block) {
    __block BOOL ran = NO;
    void (^once)(void) = ^{
        if (ran) return;
        ran = YES;
        block();
    };
    for (NSNotificationName name in @[UIApplicationDidFinishLaunchingNotification, UIApplicationDidBecomeActiveNotification,
                                      UISceneDidActivateNotification]) {
        [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:NSOperationQueue.mainQueue
                                                    usingBlock:^(NSNotification *note) { once(); }];
    }
    // loaded into an app that is already running
    dispatch_async(dispatch_get_main_queue(), ^{
        if (UIApplication.sharedApplication && UIApplication.sharedApplication.applicationState == UIApplicationStateActive) once();
    });
}

/// Which tweaks are in the process, so a crash log shows leftovers from older releases.
static void logLoadedTweaks(void) {
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        const char *path = _dyld_get_image_name(i);
        if (!path || !strstr(path, "/Tweaks/")) continue;
        NSString *image = @(path);
        BTTLog(@"Loaded tweak: %@/%@", image.stringByDeletingLastPathComponent.lastPathComponent, image.lastPathComponent);
    }
}

static void tellAboutSafeMode(int attempts) {
    UIWindow *window = BTTGameWindow();
    UIViewController *top = window.rootViewController;
    while (top.presentedViewController) top = top.presentedViewController;
    if (!top) {
        if (attempts > 0) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
                tellAboutSafeMode(attempts - 1);
            });
        }
        return;
    }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Tweaks are off this time"
        message:@"Minecraft closed within 15 seconds last time, so no tweak is running now. They are tried again at the next launch.\n\n"
                @"If it keeps happening, send BedrockTweaks.crash.log from Minecraft's Documents folder."
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
    [top presentViewController:alert animated:YES completion:nil];
}

void BTTGuardBegin(void) {
    if (!BTTClaim("guard")) return;
    NSFileManager *files = NSFileManager.defaultManager;
    NSString *marker = documentsPath(@"BedrockTweaks.launching"), *log = documentsPath(@"BedrockTweaks.log");
    [files createDirectoryAtPath:marker.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];

    BOOL died = BTTBool(@"safeMode", YES) && [files fileExistsAtPath:marker];
    if (died) {
        NSString *kept = documentsPath(@"BedrockTweaks.crash.log");
        [files removeItemAtPath:kept error:nil];
        [files moveItemAtPath:log toPath:kept error:nil];
        BTTWant("safe");
    }
    BTTClaim("log"); // releases before 3 delete the log unless this is taken
    [files removeItemAtPath:log error:nil];
    [NSData.data writeToFile:marker atomically:NO];

    BTTLog(@"%s on iOS %@%@", BT_VERSION, NSProcessInfo.processInfo.operatingSystemVersionString,
           getenv("LC_HOME_PATH") ? @", in LiveContainer" : @"");
    if (died) BTTLog(@"Safe mode: the last launch ended within 15 s, so nothing is installed this time");

    void (^survived)(NSString *) = ^(NSString *how) {
        if (![files fileExistsAtPath:marker]) return;
        [files removeItemAtPath:marker error:nil];
        BTTLog(@"Launch OK (%@)", how);
    };
    for (NSNotificationName name in @[UIApplicationDidEnterBackgroundNotification, UIApplicationWillTerminateNotification]) {
        [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:nil
                                                    usingBlock:^(NSNotification *note) { survived(@"closed normally"); }];
    }
    BTTAtLaunch(^{
        BTTLog(@"App launched");
        logLoadedTweaks();
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(survival * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            survived(@"ran 15 s");
        });
        if (died) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
                tellAboutSafeMode(10);
            });
        }
    });
}
