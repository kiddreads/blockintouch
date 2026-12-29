// Thermal / performance mode: tell iOS the game is latency-critical user activity, and log heat. AGPL-3.0.
// iOS alone decides throttling for Low Power Mode and temperature; nothing here hides or fakes either,
// so the game and the system can still slow down to protect the device.
#import "BTCommon.h"

static id<NSObject> activity;

static NSString *thermalName(NSProcessInfoThermalState state) {
    switch (state) {
        case NSProcessInfoThermalStateNominal: return @"nominal";
        case NSProcessInfoThermalStateFair: return @"fair";
        case NSProcessInfoThermalStateSerious: return @"serious";
        case NSProcessInfoThermalStateCritical: return @"critical";
    }
    return @"unknown";
}

static void logState(void) {
    NSProcessInfo *info = NSProcessInfo.processInfo;
    BTTLog(@"Thermal: state %@, Low Power Mode %@", thermalName(info.thermalState),
           info.isLowPowerModeEnabled ? @"on" : @"off");
}

void BTTInstallThermal(void) {
    if (!BTTBool(@"thermal", YES) || !BTTClaim("thermal")) return;
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    BTTWhenActive(^{
        if (activity) return;
        activity = [NSProcessInfo.processInfo beginActivityWithOptions:NSActivityUserInitiatedAllowingIdleSystemSleep | NSActivityLatencyCritical
                                                                reason:@"Playing Minecraft"];
    });
    [center addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *note) {
        if (!activity) return;
        [NSProcessInfo.processInfo endActivity:activity];
        activity = nil;
    }];
    for (NSNotificationName name in @[NSProcessInfoThermalStateDidChangeNotification, NSProcessInfoPowerStateDidChangeNotification]) {
        [center addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *note) { logState(); }];
    }
    BTTLog(@"Thermal: on");
    logState(); // reading thermalState once also starts its notifications
}
