// Mouse and keyboard: prefer pointer lock while a mouse is connected. AGPL-3.0.
// No GCKeyboard / GCMouse / GCController handlers are set and no events are intercepted, so all
// input reaches Minecraft as before; connections are only logged. Pointer lock is an iPad feature.
//
// "pointerLock": "auto" (default) leaves a game that decides for itself alone, else locks while a
// mouse is connected; "always" locks regardless; "off" never touches it.
#import <GameController/GameController.h>
#import "BTCommon.h"

static BOOL alwaysLock;

static void applyToWindow(UIWindow *window) {
    static const void *done = &done;
    UIViewController *root = window.rootViewController;
    if (!root || window.windowLevel != UIWindowLevelNormal) return;
    Class cls = [root class];
    if (objc_getAssociatedObject(cls, done)) return;
    objc_setAssociatedObject(cls, done, @YES, OBJC_ASSOCIATION_RETAIN);

    SEL sel = @selector(prefersPointerLocked);
    BOOL gameDecides = class_getMethodImplementation(cls, sel) != class_getMethodImplementation(UIViewController.class, sel);
    if (gameDecides && !alwaysLock) {
        BTTLog(@"Input: %@ manages pointer lock itself; left alone", NSStringFromClass(cls));
        return;
    }
    BTTLog(@"Input: applying pointer lock to %@", NSStringFromClass(cls));
    BTTHook(cls, sel, ^id(IMP original) { return ^BOOL(id me) { return alwaysLock || GCMouse.mice.count > 0; }; });
    BTTHook(cls, @selector(childViewControllerForPointerLock), ^id(IMP original) {
        return ^UIViewController *(id me) { return nil; };
    });
    [root setNeedsUpdateOfPrefersPointerLocked];
    BTTLog(@"Input: pointer lock preferred on %@", NSStringFromClass(cls));
}

static void watch(NSNotificationName name, NSString *what) {
    [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:NSOperationQueue.mainQueue
                                                usingBlock:^(NSNotification *note) {
        BTTLog(@"Input: %@", what);
        for (UIWindow *window in BTTWindows()) [window.rootViewController setNeedsUpdateOfPrefersPointerLocked];
    }];
}

void BTTInstallInput(void) {
    if (!BTTBool(@"input", YES) || !BTTClaim("input")) return;
    NSString *mode = BTTString(@"pointerLock", @"auto");
    watch(GCMouseDidConnectNotification, @"mouse connected");
    watch(GCMouseDidDisconnectNotification, @"mouse disconnected");
    watch(GCKeyboardDidConnectNotification, @"keyboard connected");
    watch(GCControllerDidConnectNotification, @"controller connected");
    if (![mode isEqualToString:@"off"]) {
        alwaysLock = [mode isEqualToString:@"always"];
        BTTOnWindows(^(UIWindow *window) { applyToWindow(window); });
    }
    BTTLog(@"Input: on (pointerLock %@)", mode);
}
