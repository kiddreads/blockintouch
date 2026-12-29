// No dimming: the screen stays awake while Minecraft is in front. AGPL-3.0.
#import "BTCommon.h"

void BTTInstallNoDimming(void) {
    if (!BTTBool(@"noDimming", YES) || !BTTClaim("nodim")) return;
    SEL sel = @selector(setIdleTimerDisabled:);
    __block IMP original = NULL;
    original = BTTReplace(UIApplication.class, sel, ^(UIApplication *app, BOOL disabled) {
        ((void (*)(id, SEL, BOOL))original)(app, sel, YES);
    });
    BTTWhenActive(^{ UIApplication.sharedApplication.idleTimerDisabled = YES; });
    BTTLog(@"No dimming: on");
}
