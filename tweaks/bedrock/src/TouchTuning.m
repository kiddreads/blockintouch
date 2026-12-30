// Touch feel: low-latency touches, and an optional sensitivity curve and dead zone. AGPL-3.0.
//
// "lowLatencyTouch": the window's gesture recognizers no longer hold touches back, and edge swipes
// wait for a second swipe, so the game gets each touch at once.
// "touchSensitivity" (1 = as is, 0.2…3), "touchCurve" (1 = linear; above 1 slows small drags and
// speeds up fast ones, 0.5…2), "touchDeadZone" (points a finger must move before it counts, 0…40),
// "touchCurveArea" ("right" half, the usual look area; "left"; "all"). Where a touch starts is never
// changed, so taps land where you put them. It costs a little per touch event and nothing per frame,
// and is only installed when one of these differs from its default.
#import "BTCommon.h"

#define TouchState BT_CLASS(BTTTouchState)

@interface TouchState : NSObject {
@public
    CGPoint start, last, shown, previous; // window coordinates
    BOOL moving;
}
@end
@implementation TouchState
@end

static double gain = 1, curve = 1, deadZone = 0;
static NSString *area;
static const void *stateKey = &stateKey;

static IMP rawLocation; // -[UITouch locationInView:] before the hook

static TouchState *stateOf(UITouch *touch) { return objc_getAssociatedObject(touch, stateKey); }

static void update(UITouch *touch) {
    if (touch.type != UITouchTypeDirect) return;
    UIWindow *window = touch.window;
    CGPoint now = ((CGPoint (*)(id, SEL, id))rawLocation)(touch, @selector(locationInView:), nil);
    if (touch.phase == UITouchPhaseBegan) {
        UIView *game = window.rootViewController.view;
        BOOL inGame = game && touch.view && [touch.view isDescendantOfView:game]
            && ![touch.view isKindOfClass:UIControl.class] && !window.rootViewController.presentedViewController;
        CGFloat half = window.bounds.size.width / 2;
        BOOL inArea = [area isEqualToString:@"all"] || ([area isEqualToString:@"left"] ? now.x < half : now.x >= half);
        TouchState *state = nil;
        if (inGame && inArea) {
            state = [TouchState new];
            state->start = state->last = state->shown = state->previous = now;
        }
        objc_setAssociatedObject(touch, stateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    TouchState *state = stateOf(touch);
    if (!state) return;
    state->previous = state->shown;
    if (!state->moving && hypot(now.x - state->start.x, now.y - state->start.y) >= deadZone) {
        state->moving = YES;
        state->last = deadZone > 0 ? now : state->last; // no jump when leaving the dead zone
    }
    if (!state->moving) return;
    double dx = now.x - state->last.x, dy = now.y - state->last.y;
    double length = hypot(dx, dy);
    // 8 points per event is where the curve leaves a drag unchanged
    double factor = length > 0 ? gain * pow(length / 8.0, curve - 1) : 0;
    factor = MIN(factor, 4);
    state->shown = CGPointMake(state->shown.x + dx * factor, state->shown.y + dy * factor);
    state->last = now;
}

static void hookLocation(SEL sel, BOOL previous) {
    BTTHook(UITouch.class, sel, ^id(IMP original) {
        return ^CGPoint(UITouch *touch, UIView *view) {
            TouchState *state = stateOf(touch);
            if (!state) return ((CGPoint (*)(id, SEL, id))original)(touch, sel, view);
            CGPoint point = previous ? state->previous : state->shown;
            return view ? [view convertPoint:point fromView:nil] : point;
        };
    });
}

static void installCurve(void) {
    rawLocation = class_getMethodImplementation(UITouch.class, @selector(locationInView:));
    SEL send = @selector(sendEvent:);
    BTTHook(UIApplication.class, send, ^id(IMP original) {
        return ^(UIApplication *app, UIEvent *event) {
            if (event.type == UIEventTypeTouches && !BTTIsSynthetic(event)) {
                for (UITouch *touch in event.allTouches) update(touch);
            }
            ((void (*)(id, SEL, id))original)(app, send, event);
        };
    });
    hookLocation(@selector(locationInView:), NO);
    hookLocation(@selector(preciseLocationInView:), NO);
    hookLocation(@selector(previousLocationInView:), YES);
    hookLocation(@selector(precisePreviousLocationInView:), YES);
    // coalesced samples are separate objects that would bypass the curve
    SEL coalesced = @selector(coalescedTouchesForTouch:);
    id (^single)(IMP) = ^id(IMP original) {
        return ^NSArray *(UIEvent *event, UITouch *touch) {
            if (stateOf(touch)) return @[touch];
            return ((id (*)(id, SEL, id))original)(event, coalesced, touch);
        };
    };
    Class touches = NSClassFromString(@"UITouchesEvent"); // overrides the method itself
    BOOL overrides = touches && class_getMethodImplementation(touches, coalesced)
        != class_getMethodImplementation(UIEvent.class, coalesced);
    BTTHook(UIEvent.class, coalesced, single);
    if (overrides) BTTHook(touches, coalesced, single);
}

static void lowerLatency(UIWindow *window) {
    for (UIGestureRecognizer *gesture in window.gestureRecognizers) {
        gesture.delaysTouchesBegan = NO;
        gesture.delaysTouchesEnded = NO;
    }
    UIViewController *root = window.rootViewController;
    if (!root) return;
    static const void *done = &done;
    Class cls = [root class];
    if (!objc_getAssociatedObject(cls, done)) {
        objc_setAssociatedObject(cls, done, @YES, OBJC_ASSOCIATION_RETAIN);
        BTTLog(@"Touch: applying edge deferral to %@", NSStringFromClass(cls));
        BTTHook(cls, @selector(preferredScreenEdgesDeferringSystemGestures), ^id(IMP original) {
            return ^UIRectEdge(id me) { return UIRectEdgeAll; };
        });
        BTTHook(cls, @selector(childViewControllerForScreenEdgesDeferringSystemGestures), ^id(IMP original) {
            return ^UIViewController *(id me) { return nil; };
        });
        [root setNeedsUpdateOfScreenEdgesDeferringSystemGestures];
    }
}

/// Its own tweak (LowLatency.dylib), and a switch in Minecraft Essentials.
void BTTInstallLowLatency(void) {
    if (!BTTClaim("lowlatency")) return;
    if (!BTTBool(@"lowLatencyTouch", YES)) return;
    BTTOnWindows(^(UIWindow *window) { lowerLatency(window); });
    BTTLog(@"Touch: low latency on");
}

void BTTInstallTouchTuning(void) {
    if (!BTTClaim("touchtuning")) return;
    gain = MIN(3, MAX(0.2, BTTDouble(@"touchSensitivity", 1)));
    curve = MIN(2, MAX(0.5, BTTDouble(@"touchCurve", 1)));
    deadZone = MIN(40, MAX(0, BTTDouble(@"touchDeadZone", 0)));
    area = BTTString(@"touchCurveArea", @"right");
    if (gain == 1 && curve == 1 && deadZone == 0) return;
    installCurve();
    BTTLog(@"Touch: sensitivity %g, curve %g, dead zone %g (%@)", gain, curve, deadZone, area);
}
