// Full screen: no status bar, home indicator auto-hidden, and edge swipes need a second swipe. AGPL-3.0.
// The overrides go on the game window's root view controller class, which is what iOS asks.
#import "BTCommon.h"

static void applyToWindow(UIWindow *window) {
    static const void *done = &done;
    UIViewController *root = window.rootViewController;
    if (!root || window.windowLevel != UIWindowLevelNormal) return;
    Class cls = [root class];
    if (!objc_getAssociatedObject(cls, done)) {
        objc_setAssociatedObject(cls, done, @YES, OBJC_ASSOCIATION_RETAIN);
        BTTReplace(cls, @selector(prefersStatusBarHidden), ^BOOL(id me) { return YES; });
        BTTReplace(cls, @selector(prefersHomeIndicatorAutoHidden), ^BOOL(id me) { return YES; });
        BTTReplace(cls, @selector(preferredScreenEdgesDeferringSystemGestures), ^UIRectEdge(id me) { return UIRectEdgeAll; });
        // don't let a child controller answer instead
        BTTReplace(cls, @selector(childViewControllerForStatusBarHidden), ^UIViewController *(id me) { return nil; });
        BTTReplace(cls, @selector(childViewControllerForHomeIndicatorAutoHidden), ^UIViewController *(id me) { return nil; });
        BTTReplace(cls, @selector(childViewControllerForScreenEdgesDeferringSystemGestures), ^UIViewController *(id me) { return nil; });
        BTTLog(@"Full screen: applied to %@", NSStringFromClass(cls));
    }
    [root setNeedsStatusBarAppearanceUpdate];
    [root setNeedsUpdateOfHomeIndicatorAutoHidden];
    [root setNeedsUpdateOfScreenEdgesDeferringSystemGestures];
}

void BTTInstallFullScreen(void) {
    if (!BTTBool(@"fullScreen", YES) || !BTTClaim("fullscreen")) return;
    SEL setRoot = @selector(setRootViewController:);
    __block IMP original = NULL;
    original = BTTReplace(UIWindow.class, setRoot, ^(UIWindow *window, UIViewController *root) {
        ((void (*)(id, SEL, id))original)(window, setRoot, root);
        applyToWindow(window);
    });
    BTTOnWindows(^(UIWindow *window) { applyToWindow(window); });

    // only for a game that manages the status bar app-wide instead of per view controller
    id perController = [NSBundle.mainBundle objectForInfoDictionaryKey:@"UIViewControllerBasedStatusBarAppearance"];
    if (perController && ![perController boolValue]) {
        BTTWhenActive(^{
            SEL hide = NSSelectorFromString(@"setStatusBarHidden:withAnimation:");
            if ([UIApplication.sharedApplication respondsToSelector:hide]) {
                ((void (*)(id, SEL, BOOL, NSInteger))objc_msgSend)(UIApplication.sharedApplication, hide, YES, 0);
            }
        });
    }
    BTTLog(@"Full screen: on");
}
