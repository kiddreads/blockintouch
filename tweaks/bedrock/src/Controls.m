// Touch controls: buttons you place over the game, and a slow auto tap for AFK farms. AGPL-3.0.
//
// A button sends a touch to a point you choose (put it on the game's own sneak, jump, … button).
// Touches are UITouch objects made here and handed to the game view under that point, inside this
// app only: no private input APIs and no game memory is read or changed.
//
// Four-finger tap: edit mode (move, resize, fade, add, delete, presets; features in Essentials).
// Less-used buttons sit in the More tray. Movement stays with the game's own joystick or d-pad, which
// can't be seen from here, so sprint is a button that locks.
// Auto tap: at most 6 taps a second (3 by default) with ±10% jitter, never running in the background.
// "autoTapTarget": "follow" (default) clicks where the player's finger is held, "crosshair" the screen
// centre, "point" a chosen spot.
// Many servers forbid automated clicking at any speed: use it where that's allowed.
#import <QuartzCore/QuartzCore.h>
#import "BTCommon.h"

#define SyntheticTouch BT_CLASS(BTTTouch)
#define SyntheticEvent BT_CLASS(BTTEvent)
#define Overlay BT_CLASS(BTTOverlay)

static const double maxTapsPerSecond = 6, minTapsPerSecond = 0.1;
static const NSTimeInterval doubleTap = 0.35;
static const NSInteger layoutVersion = 2; // 2: the full control set and the More tray

// MARK: - Synthetic touches

@interface SyntheticTouch : UITouch {
@public
    CGPoint point;
    UITouchPhase state;
    UIView *target;
    UIWindow *host;
    NSTimeInterval time;
}
@end

@implementation SyntheticTouch
- (UITouchPhase)phase { return state; }
- (UIView *)view { return target; }
- (UIWindow *)window { return host; }
- (NSTimeInterval)timestamp { return time; }
- (NSUInteger)tapCount { return 1; }
- (UITouchType)type { return UITouchTypeDirect; }
- (CGFloat)force { return 0; }
- (CGFloat)maximumPossibleForce { return 0; }
- (CGFloat)majorRadius { return 20; }
- (CGFloat)majorRadiusTolerance { return 5; }
- (NSArray<UIGestureRecognizer *> *)gestureRecognizers { return @[]; }
- (CGPoint)locationInView:(UIView *)view { return view ? [view convertPoint:point fromView:nil] : point; }
- (CGPoint)previousLocationInView:(UIView *)view { return [self locationInView:view]; }
- (CGPoint)preciseLocationInView:(UIView *)view { return [self locationInView:view]; }
- (CGPoint)precisePreviousLocationInView:(UIView *)view { return [self locationInView:view]; }
@end

@interface SyntheticEvent : UIEvent {
@public
    SyntheticTouch *touch;
}
@end

@implementation SyntheticEvent
- (UIEventType)type { return UIEventTypeTouches; }
- (UIEventSubtype)subtype { return UIEventSubtypeNone; }
- (NSTimeInterval)timestamp { return touch->time; }
- (NSSet<UITouch *> *)allTouches { return [NSSet setWithObject:touch]; }
- (NSSet<UITouch *> *)touchesForView:(UIView *)view { return view == touch->target ? self.allTouches : nil; }
- (NSSet<UITouch *> *)touchesForWindow:(UIWindow *)window { return window == touch->host ? self.allTouches : nil; }
- (NSArray<UITouch *> *)coalescedTouchesForTouch:(UITouch *)other { return other == touch ? @[touch] : nil; }
- (NSArray<UITouch *> *)predictedTouchesForTouch:(UITouch *)other { return @[]; }
- (UIKeyModifierFlags)modifierFlags { return 0; }
@end

// MARK: - The overlay

@interface Overlay : UIView <UIGestureRecognizerDelegate> {
@public
    BOOL editing;
    NSMutableArray<NSMutableDictionary *> *buttons;
    NSMutableArray<UIButton *> *views;
    NSInteger selected;
    BOOL trayOpen;
}
- (void)updateShown;
- (void)pickTapPointFor:(NSDictionary *)item;
- (BOOL)isMovement:(CGPoint)point;
- (UIView *)hitTestOwn:(CGPoint)point;
- (void)setAutoTarget:(NSString *)target;
- (void)setPassThrough:(NSNumber *)on;
@end

static Overlay *overlay;

static void fingerDown(void);
static BOOL dialogUp(UIWindow *window);

/// The view a finger at `point` would reach if the overlay weren't there.
static UIView *viewUnder(UIWindow *window, CGPoint point) {
    BOOL was = overlay.userInteractionEnabled;
    overlay.userInteractionEnabled = NO;
    UIView *view = [window hitTest:point withEvent:nil];
    overlay.userInteractionEnabled = was;
    return view;
}

// "touchDelivery": "system" (default) sends a real UITouch through UIApplication, as a finger does.
// "direct" calls the view's touch methods, which also is the fallback where "system" can't be done.
static UITouch *touchDown(UIWindow *window, CGPoint point) {
    UIView *view = window ? viewUnder(window, point) : nil;
    if (!view) return nil;
    if (![BTTString(@"touchDelivery", @"system") isEqualToString:@"direct"]) {
        UITouch *real = BTTTouchBegin(window, point, view);
        if (real) return real;
    }
    SyntheticTouch *touch = [SyntheticTouch new];
    touch->point = point;
    touch->state = UITouchPhaseBegan;
    touch->target = view;
    touch->host = window;
    touch->time = NSProcessInfo.processInfo.systemUptime;
    SyntheticEvent *event = [SyntheticEvent new];
    event->touch = touch;
    [view touchesBegan:[NSSet setWithObject:touch] withEvent:event];
    return touch;
}

static void touchUp(UITouch *held) {
    if (!held || BTTTouchEnd(held) || ![held isKindOfClass:SyntheticTouch.class]) return;
    SyntheticTouch *touch = (SyntheticTouch *)held;
    if (touch->state == UITouchPhaseEnded) return;
    touch->state = UITouchPhaseEnded;
    touch->time = NSProcessInfo.processInfo.systemUptime;
    SyntheticEvent *event = [SyntheticEvent new];
    event->touch = touch;
    [touch->target touchesEnded:[NSSet setWithObject:touch] withEvent:event];
}

/// Down, held for `hold` seconds so the game sees it for a frame or two, up.
static UITouch *tapAt(UIWindow *window, CGPoint point, NSTimeInterval hold) {
    UITouch *touch = touchDown(window, point);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(hold * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        touchUp(touch);
    });
    return touch;
}

static void haptic(UIImpactFeedbackStyle style) {
    if (!BTTBool(@"haptics", YES)) return; // iPads have no Taptic Engine: nothing happens there
    static UIImpactFeedbackGenerator *generators[3];
    NSInteger index = MIN(2, MAX(0, (NSInteger)style));
    if (!generators[index]) generators[index] = [[UIImpactFeedbackGenerator alloc] initWithStyle:style];
    [generators[index] impactOccurred];
}

/// A button's target in window points; the keys hold fractions of the window.
static CGPoint pointFor(NSDictionary *button, NSString *x, NSString *y) {
    CGSize size = overlay.bounds.size;
    return CGPointMake([button[x] doubleValue] * size.width, [button[y] doubleValue] * size.height);
}

// MARK: - Auto tap

static BOOL autoRunning;
static NSUInteger autoRun;            // bumps on every start and stop, so stale timers do nothing
static UITouch *autoHeld;
static NSUInteger autoTaps;
static NSDictionary *autoButton;
static UILabel *autoBanner;
static double autoRate = 3;

static double clampedRate(double rate) {
    return rate > 0 ? MIN(maxTapsPerSecond, MAX(minTapsPerSecond, rate)) : 3;
}

typedef NS_ENUM(NSInteger, AutoTarget) { AutoFollow, AutoCrosshair, AutoPoint };

static AutoTarget autoTarget(void) {
    NSString *name = BTTString(@"autoTapTarget", @"follow");
    return [name isEqualToString:@"crosshair"] ? AutoCrosshair : [name isEqualToString:@"point"] ? AutoPoint : AutoFollow;
}

static AutoTarget autoRunningTarget; // fixed while running: the menu that changes it stops the tapping
static NSMutableArray<UITouch *> *fingers; // held fingers the overlay took, oldest first
static CFTimeInterval lastTap;
static NSUInteger tapLoop; // bumps when the timing restarts

/// Where the next click goes; NO when there is nothing to click (no finger held).
static BOOL autoPointNow(CGPoint *point) {
    if (autoRunningTarget == AutoFollow) {
        if (!fingers.count) return NO;
        *point = [fingers.lastObject locationInView:nil]; // the newest finger
    } else if (autoRunningTarget == AutoCrosshair) {
        *point = CGPointMake(overlay.bounds.size.width / 2, overlay.bounds.size.height / 2);
    } else {
        BOOL use = [BTTString(@"autoTapMode", @"attack") isEqualToString:@"use"];
        *point = pointFor(autoButton, use ? @"ux" : @"tx", use ? @"uy" : @"ty");
    }
    return YES;
}

static void markAutoButtons(void);

static NSNumber *passThroughOverride; // for the smoke test, which makes the player's fingers itself
static BOOL passThrough(void) {
    return passThroughOverride ? passThroughOverride.boolValue : BTTBool(@"autoTapPassThrough", YES);
}

/// Pass-through follow: the player's own fingers are seen on their way to the game, never taken.
static void watchFingers(UIEvent *event) {
    if (!autoRunning || autoRunningTarget != AutoFollow || !passThrough() || BTTIsSynthetic(event)) return;
    BOOL landed = NO;
    for (UITouch *touch in event.allTouches) {
        if (touch.type != UITouchTypeDirect) continue;
        switch (touch.phase) {
        case UITouchPhaseBegan: {
            CGPoint at = [touch locationInView:overlay];
            UIView *hit = [overlay hitTestOwn:at];
            if (hit || dialogUp(overlay.window) || [overlay isMovement:at] || [fingers containsObject:touch]) break;
            [fingers addObject:touch];
            landed = YES;
            break;
        }
        case UITouchPhaseEnded:
        case UITouchPhaseCancelled:
            [fingers removeObject:touch];
            break;
        default:
            break;
        }
    }
    if (landed) fingerDown();
}

static void installFingerWatch(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        SEL send = @selector(sendEvent:);
        BTTHook(UIApplication.class, send, ^id(IMP original) {
            return ^(UIApplication *app, UIEvent *event) {
                ((void (*)(id, SEL, id))original)(app, send, event);
                if (event.type == UIEventTypeTouches && overlay) watchFingers(event);
            };
        });
    });
}

static void stopAutoTap(NSString *why) {
    if (!autoRunning) return;
    autoRunning = NO;
    autoRun++;
    tapLoop++;
    [fingers removeAllObjects];
    touchUp(autoHeld);
    autoHeld = nil;
    [autoBanner removeFromSuperview];
    markAutoButtons();
    BTTLog(@"Auto tap: stopped (%@)", why);
}

/// An alert or a share sheet is up: nothing is tapped into those. (The game itself may be presented.)
static BOOL dialogUp(UIWindow *window) {
    for (UIViewController *top = window.rootViewController.presentedViewController; top; top = top.presentedViewController) {
        if ([top isKindOfClass:UIAlertController.class] || [top isKindOfClass:UIActivityViewController.class]) return YES;
    }
    return NO;
}

/// Who would hear a touch on `view`, for the log: classes with their own touch handling, and recognizers.
static NSString *listeners(UIView *view) {
    NSMutableArray<NSString *> *found = [NSMutableArray array];
    SEL began = @selector(touchesBegan:withEvent:);
    for (UIResponder *each = view; each; each = each.nextResponder) {
        if (class_getMethodImplementation(each.class, began) != class_getMethodImplementation(UIResponder.class, began)) {
            [found addObject:NSStringFromClass(each.class)];
        }
        if (![each isKindOfClass:UIView.class]) continue;
        for (UIGestureRecognizer *gesture in ((UIView *)each).gestureRecognizers) [found addObject:NSStringFromClass(gesture.class)];
    }
    return [found componentsJoinedByString:@", "];
}

static void autoTapNow(UIWindow *window) {
    CGPoint point;
    if (!window || dialogUp(window) || !autoPointNow(&point)) return;
    // held long enough to span a frame or two, always well inside the 1/6 s between taps
    NSTimeInterval hold = MIN(100, MAX(20, BTTDouble(@"autoTapHoldMs", 35))) / 1000;
    lastTap = CACurrentMediaTime();
    UITouch *touch = tapAt(window, point, hold);
    if (++autoTaps > 3) return; // the first few say where the taps go
    if (!touch) {
        BTTLog(@"Auto tap: nothing to tap at (%.0f, %.0f)", point.x, point.y);
        return;
    }
    BTTLog(@"Auto tap: tap %lu at (%.0f, %.0f) on %@ in %@, sent %@, held %.0f ms; heard by: %@", (unsigned long)autoTaps,
           point.x, point.y, NSStringFromClass(touch.view.class), NSStringFromClass(window.class),
           [touch isKindOfClass:SyntheticTouch.class] ? @"directly" : @"as a system event", hold * 1000, listeners(touch.view));
}

static void scheduleTap(NSUInteger loop) {
    // ±10% so the timing isn't machine-perfect, never faster than the hard maximum
    double jitter = 0.9 + arc4random_uniform(2001) / 10000.0;
    double interval = MAX(1.0 / maxTapsPerSecond, jitter / autoRate);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(interval * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (!autoRunning || loop != tapLoop) return;
        if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
            stopAutoTap(@"app left the foreground");
            return;
        }
        autoTapNow(overlay.window);
        scheduleTap(loop);
    });
}

/// A finger just landed: click at once if the rate allows (a quick tap of the player's stays one
/// click), and time the next ones from here.
static void fingerDown(void) {
    if (CACurrentMediaTime() - lastTap < MAX(1.0 / maxTapsPerSecond, 0.9 / autoRate)) return;
    autoTapNow(overlay.window);
    scheduleTap(++tapLoop);
}

static void startAutoTap(NSDictionary *button) {
    if (autoRunning || !overlay.window || overlay->editing) return;
    autoRunning = YES;
    autoRun++;
    autoTaps = 0;
    autoButton = button;
    autoRate = clampedRate(BTTDouble(@"autoTapCPS", 3));
    autoRunningTarget = autoTarget();
    // following a finger is always tapping
    BOOL hold = autoRunningTarget != AutoFollow && [BTTString(@"autoTapAction", @"tap") isEqualToString:@"hold"];
    if (!fingers) fingers = [NSMutableArray array];
    [fingers removeAllObjects];
    [overlay.window bringSubviewToFront:overlay]; // to take the fingers

    if (!autoBanner) {
        autoBanner = [UILabel new];
        autoBanner.userInteractionEnabled = NO;
        autoBanner.font = [UIFont systemFontOfSize:13 weight:UIFontWeightBold];
        autoBanner.textColor = UIColor.whiteColor;
        autoBanner.backgroundColor = [UIColor colorWithRed:0.85 green:0.1 blue:0.1 alpha:0.9];
        autoBanner.textAlignment = NSTextAlignmentCenter;
        autoBanner.layer.cornerRadius = 8;
        autoBanner.layer.masksToBounds = YES;
    }
    autoBanner.text = hold ? @"● AUTO HOLD ON" : [NSString stringWithFormat:@"● AUTO TAP ON · %g/s%@", autoRate,
        autoRunningTarget == AutoFollow ? @" · hold where to click" : @""];
    CGSize size = [autoBanner sizeThatFits:CGSizeMake(400, 40)];
    autoBanner.frame = CGRectMake((overlay.bounds.size.width - size.width - 20) / 2,
                                  overlay.safeAreaInsets.top + 6, size.width + 20, size.height + 8);
    [overlay addSubview:autoBanner];
    markAutoButtons();

    CGPoint point;
    if (hold && autoPointNow(&point)) autoHeld = touchDown(overlay.window, point);
    else if (!hold) scheduleTap(++tapLoop);

    NSInteger minutes = BTTInteger(@"autoTapStopMinutes", 0);
    if (minutes > 0) {
        NSUInteger run = autoRun;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(minutes * 60 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (run != autoRun) return;
            stopAutoTap(@"auto-stop timer");
            haptic(UIImpactFeedbackStyleHeavy);
        });
    }
    BTTLog(@"Auto tap: started (%@, %g/s, target %@)", hold ? @"hold" : @"tap", autoRate,
           @[@"finger", @"crosshair", @"point"][autoRunningTarget]);
}

// MARK: - Layout storage

static NSString *layoutPath(void) {
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/BedrockControls.plist"];
}

static NSMutableDictionary *button(NSString *title, NSString *kind, double x, double y, double tx, double ty) {
    return [@{@"title": title, @"kind": kind, @"x": @(x), @"y": @(y), @"tx": @(tx), @"ty": @(ty),
              @"ux": @(tx), @"uy": @(ty), @"size": @52, @"alpha": @0.6} mutableCopy];
}

/// Where the n-th button of the More tray starts: rows beside the More button, clear of the others.
static NSMutableDictionary *trayed(NSMutableDictionary *item, NSUInteger slot) {
    item[@"tray"] = @YES;
    item[@"size"] = @46;
    item[@"x"] = @(0.23 + 0.08 * (slot % 7));
    item[@"y"] = @(0.15 + 0.15 * (slot / 7));
    return item;
}

/// Every control Bedrock's touch screen has. The targets are only starting guesses: drag each one onto
/// the game's own button in edit mode. Drop is Bedrock's own way: holding the item's hotbar slot.
static NSArray<NSMutableDictionary *> *defaultButtons(void) {
    return @[
        button(@"Sneak", @"toggle", 0.07, 0.28, 0.12, 0.80),
        button(@"Sprint", @"toggle", 0.07, 0.42, 0.12, 0.68),
        button(@"Jump", @"toggle", 0.93, 0.42, 0.88, 0.78),
        button(@"Attack", @"hold", 0.84, 0.42, 0.5, 0.5),
        button(@"Use", @"hold", 0.84, 0.56, 0.5, 0.5),
        // on screen rather than in the tray: flying needs them again and again
        button(@"Up", @"hold", 0.75, 0.42, 0.88, 0.66),
        button(@"Down", @"hold", 0.75, 0.56, 0.88, 0.90),
        button(@"Inv", @"tap", 0.93, 0.28, 0.66, 0.94),
        button(@"AFK", @"autotap", 0.07, 0.14, 0.5, 0.5),
        button(@"More", @"more", 0.15, 0.14, 0.5, 0.5),
        trayed(button(@"Drop", @"hold", 0, 0, 0.38, 0.94), 0),
        trayed(button(@"Chat", @"tap", 0, 0, 0.47, 0.05), 1),
        trayed(button(@"Pause", @"tap", 0, 0, 0.53, 0.05), 2),
        trayed(button(@"Emote", @"tap", 0, 0, 0.56, 0.05), 3),
        trayed(button(@"View", @"tap", 0, 0, 0.44, 0.05), 4),
    ];
}

static BOOL hasMore(NSArray *list) {
    return [[list valueForKey:@"kind"] containsObject:@"more"];
}

/// For layouts from older versions: what they lack goes into the tray, so nothing they placed moves.
static void completeButtons(NSMutableArray<NSMutableDictionary *> *list) {
    NSArray *titles = [list valueForKey:@"title"];
    BOOL more = hasMore(list);
    NSUInteger slot = 0;
    for (NSMutableDictionary *item in defaultButtons()) {
        if ([item[@"kind"] isEqualToString:@"autotap"]) continue; // added only when auto tap is on
        if ([item[@"kind"] isEqualToString:@"more"]) {
            if (!more) [list addObject:item];
        } else if (![titles containsObject:item[@"title"]]) {
            [list addObject:trayed(item, slot++)];
        }
    }
}

static NSMutableDictionary *savedLayouts(void) {
    NSData *data = [NSData dataWithContentsOfFile:layoutPath()];
    id plist = data ? [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListMutableContainers
                                                                 format:NULL error:nil] : nil;
    return [plist isKindOfClass:NSMutableDictionary.class] ? plist : [NSMutableDictionary dictionary];
}

/// Keeps only well-formed buttons.
static NSMutableArray<NSMutableDictionary *> *buttonsFrom(id value) {
    NSMutableArray *out = [NSMutableArray array];
    if (![value isKindOfClass:NSArray.class]) return out;
    for (id item in value) {
        if ([item isKindOfClass:NSDictionary.class] && [item[@"kind"] isKindOfClass:NSString.class]
            && [item[@"title"] isKindOfClass:NSString.class]) {
            // a hand-edited number that isn't one would crash on -doubleValue
            NSMutableDictionary *copy = [item mutableCopy];
            for (NSString *key in @[@"x", @"y", @"tx", @"ty", @"ux", @"uy", @"size", @"alpha", @"tray"]) {
                if (copy[key] && ![copy[key] respondsToSelector:@selector(doubleValue)]) [copy removeObjectForKey:key];
            }
            [out addObject:copy];
        }
    }
    return out;
}

static void saveLayouts(NSDictionary *layouts) {
    if (![layouts writeToFile:layoutPath() atomically:YES]) BTTLog(@"Controls: couldn't save the layout");
}

static void saveCurrent(void) {
    NSMutableDictionary *layouts = savedLayouts();
    layouts[@"buttons"] = overlay->buttons;
    layouts[@"version"] = @(layoutVersion);
    saveLayouts(layouts);
}

// MARK: - Menus

static UIViewController *topController(void) {
    UIViewController *top = overlay.window.rootViewController;
    while (top.presentedViewController) top = top.presentedViewController;
    return top;
}

typedef void (^Action)(void);

/// Opens a follow-up menu once the alert that asked for it has gone.
static void later(Action action) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), action);
}

static void menu(NSString *title, NSString *message, NSArray<NSString *> *titles, NSArray<Action> *actions) {
    UIViewController *top = topController();
    if (!top || [top isKindOfClass:UIAlertController.class]) return;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    for (NSUInteger i = 0; i < titles.count; i++) {
        Action action = actions[i];
        [alert addAction:[UIAlertAction actionWithTitle:titles[i] style:UIAlertActionStyleDefault
                                               handler:^(UIAlertAction *a) { action(); }]];
    }
    [alert addAction:[UIAlertAction actionWithTitle:@"Close" style:UIAlertActionStyleCancel handler:nil]];
    [top presentViewController:alert animated:YES completion:nil];
}

static void ask(NSString *title, NSString *placeholder, UIKeyboardType keyboard, void (^done)(NSString *text)) {
    UIViewController *top = topController();
    if (!top || [top isKindOfClass:UIAlertController.class]) return;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:nil
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder = placeholder;
        field.keyboardType = keyboard;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *text = [alert.textFields.firstObject.text
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (text.length) done(text);
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [top presentViewController:alert animated:YES completion:nil];
}

static void autoTapMenu(NSDictionary *item) {
    stopAutoTap(@"settings");
    BOOL hold = [BTTString(@"autoTapAction", @"tap") isEqualToString:@"hold"];
    BOOL keepMovement = BTTBool(@"autoTapKeepMovement", YES);
    AutoTarget target = autoTarget();
    NSInteger minutes = BTTInteger(@"autoTapStopMinutes", 0);
    NSInteger next = minutes == 0 ? 10 : minutes < 30 ? 30 : minutes < 60 ? 60 : 0;
    Action (^rate)(double) = ^Action(double value) {
        return ^{ BTTSetSetting(@"autoTapCPS", @(value)); };
    };
    NSString *(^mark)(AutoTarget, NSString *) = ^NSString *(AutoTarget which, NSString *name) {
        return [NSString stringWithFormat:@"%@ %@", target == which ? @"✓" : @"○", name];
    };
    menu(@"Auto tap", [NSString stringWithFormat:@"%g taps a second (at most %g). Many servers forbid auto clickers.",
                       clampedRate(BTTDouble(@"autoTapCPS", 3)), maxTapsPerSecond],
         @[mark(AutoFollow, @"Follow finger"), mark(AutoCrosshair, @"Crosshair (screen centre)"), mark(AutoPoint, @"Fixed point"),
           @"Set tap point…",
           keepMovement ? @"Joystick corner: moves (switch to click)" : @"Joystick corner: clicks (switch to move)",
           @"3 per second", @"4 per second", @"6 per second", @"Custom speed…",
           hold ? @"Action: hold (switch to tap)" : @"Action: tap (switch to hold)",
           [NSString stringWithFormat:@"Auto-stop: %@", minutes ? [NSString stringWithFormat:@"%ld min", (long)minutes] : @"off"]],
         @[^{ [overlay setAutoTarget:@"follow"]; },
           ^{ [overlay setAutoTarget:@"crosshair"]; },
           ^{ [overlay setAutoTarget:@"point"]; },
           ^{ later(^{ [overlay pickTapPointFor:item]; }); },
           ^{ BTTSetSetting(@"autoTapKeepMovement", @(!keepMovement)); },
           rate(3), rate(4), rate(6),
           ^{
               later(^{
                   ask(@"Taps a second (0.1–6)", @"3", UIKeyboardTypeDecimalPad, ^(NSString *text) {
                       double value = [text stringByReplacingOccurrencesOfString:@"," withString:@"."].doubleValue;
                       BTTSetSetting(@"autoTapCPS", @(clampedRate(value)));
                   });
               });
           },
           ^{ BTTSetSetting(@"autoTapAction", hold ? @"tap" : @"hold"); },
           ^{ BTTSetSetting(@"autoTapStopMinutes", @(next)); }]);
}

static void featuresMenu(void) {
    NSArray *keys = @[@"hz120", @"noDimming", @"fullScreen", @"input", @"audio", @"thermal", @"shareWorlds",
                      @"lowLatencyTouch", @"touchControls", @"autoTap", @"crosshair", @"fpsCounter", @"cps",
                      @"keystrokes", @"showTouches", @"hud"];
    NSArray *names = @[@"120 Hz / pacing", @"No dimming", @"Full screen", @"Mouse pointer lock", @"Audio mixing",
                       @"Thermal log", @"Share worlds", @"Low-latency touch", @"Touch buttons", @"Auto tap (AFK)",
                       @"Crosshair", @"FPS counter", @"CPS counter", @"Keystrokes", @"Show touches", @"Diagnostics HUD"];
    NSSet *offByDefault = [NSSet setWithArray:@[@"touchControls", @"autoTap", @"crosshair", @"fpsCounter", @"cps",
                                                 @"keystrokes", @"showTouches", @"hud"]];
    NSMutableArray *titles = [NSMutableArray array];
    NSMutableArray *actions = [NSMutableArray array];
    for (NSUInteger i = 0; i < keys.count; i++) {
        NSString *key = keys[i];
        BOOL on = BTTBool(key, ![offByDefault containsObject:key]);
        [titles addObject:[NSString stringWithFormat:@"%@ %@", on ? @"✓" : @"✗", names[i]]];
        [actions addObject:^{
            BTTSetSetting(key, @(!on));
            later(^{ featuresMenu(); });
        }];
    }
    NSInteger scale = BTTInteger(@"renderScale", 100);
    NSInteger nextScale = scale > 85 ? 85 : scale > 75 ? 75 : scale > 60 ? 60 : 100;
    [titles addObject:[NSString stringWithFormat:@"Render scale: %ld%%", (long)scale]];
    [actions addObject:^{
        BTTSetSetting(@"renderScale", @(nextScale));
        later(^{ featuresMenu(); });
    }];
    NSString *saver = BTTString(@"batterySaver", @"auto");
    NSString *nextSaver = [saver isEqualToString:@"auto"] ? @"on" : [saver isEqualToString:@"on"] ? @"off" : @"auto";
    [titles addObject:[@"Battery saver: " stringByAppendingString:saver]];
    [actions addObject:^{
        BTTSetSetting(@"batterySaver", nextSaver);
        later(^{ featuresMenu(); });
    }];
    NSInteger saverScale = BTTInteger(@"batterySaverScale", 100);
    [titles addObject:[NSString stringWithFormat:@"Saver render scale: %ld%%", (long)saverScale]];
    [actions addObject:^{
        BTTSetSetting(@"batterySaverScale", @(saverScale < 100 ? 100 : 90));
        later(^{ featuresMenu(); });
    }];
    NSArray *rates = @[@"max", @"120", @"90", @"60", @"stable90", @"stable60"];
    NSString *current = BTTString(@"frameRate", @"max");
    NSUInteger index = [rates indexOfObject:current];
    NSString *nextRate = rates[index == NSNotFound ? 0 : (index + 1) % rates.count];
    [titles addObject:[@"Frame rate: " stringByAppendingString:current]];
    [actions addObject:^{
        BTTSetSetting(@"frameRate", nextRate);
        later(^{ featuresMenu(); });
    }];
    menu(@"Features", @"Changes apply the next time Minecraft starts.", titles, actions);
}

// MARK: - The overlay view

static void markAutoButtons(void) {
    for (NSUInteger i = 0; i < overlay->views.count && i < overlay->buttons.count; i++) {
        if (![overlay->buttons[i][@"kind"] isEqualToString:@"autotap"]) continue;
        overlay->views[i].layer.borderColor = (autoRunning ? UIColor.redColor : UIColor.whiteColor).CGColor;
        overlay->views[i].backgroundColor = autoRunning ? [UIColor colorWithRed:0.8 green:0 blue:0 alpha:0.8]
                                                        : [UIColor colorWithWhite:0 alpha:0.6];
    }
    [overlay updateShown]; // a running auto tap stays on screen, tray or not
}

/// Sneak and Sprint are toggle buttons whose behaviour has its own setting.
static BOOL isNamed(NSDictionary *item, NSString *title) {
    return [item[@"kind"] isEqualToString:@"toggle"] && [item[@"title"] isEqualToString:title];
}

static BOOL sneakHolds(void) {
    return ![BTTString(@"sneakMode", @"hold") isEqualToString:@"toggle"];
}

@implementation Overlay {
    NSMutableDictionary *picking;
    UILabel *pickBanner;
    UIStackView *toolbar;
    UIView *marker;
    NSMapTable<UIButton *, UITouch *> *held;
    NSMutableSet<UIButton *> *latched; // sneak buttons a double tap left down
    __weak UIButton *tapped;
    NSTimeInterval tappedAt;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.multipleTouchEnabled = YES;
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        views = [NSMutableArray array];
        held = [NSMapTable strongToStrongObjectsMapTable];
        latched = [NSMutableSet set];
        selected = -1;
    }
    return self;
}

// "Set tap point": the next tap anywhere is where AutoTap clicks. Saved with the button.
- (void)setAutoTarget:(NSString *)target {
    BTTSetSetting(@"autoTapTarget", target);
}

- (void)pickTapPointFor:(NSDictionary *)item {
    if (editing) return;
    [self releaseHeld];
    picking = (NSMutableDictionary *)item;
    if (!pickBanner) {
        pickBanner = [UILabel new];
        pickBanner.text = @"Tap where AutoTap should click";
        pickBanner.font = [UIFont systemFontOfSize:17 weight:UIFontWeightBold];
        pickBanner.textColor = UIColor.blackColor;
        pickBanner.backgroundColor = [UIColor colorWithRed:1 green:0.85 blue:0 alpha:0.95];
        pickBanner.textAlignment = NSTextAlignmentCenter;
        pickBanner.layer.cornerRadius = 10;
        pickBanner.layer.masksToBounds = YES;
    }
    pickBanner.frame = CGRectMake((self.bounds.size.width - 320) / 2, self.safeAreaInsets.top + 40, 320, 36);
    [self addSubview:pickBanner];
    self.backgroundColor = [UIColor colorWithWhite:0 alpha:0.2];
}

- (void)endPicking {
    if (!picking) return;
    picking = nil;
    [pickBanner removeFromSuperview];
    self.backgroundColor = nil;
}

- (void)setTapPoint:(CGPoint)fraction for:(NSDictionary *)item {
    BOOL use = [BTTString(@"autoTapMode", @"attack") isEqualToString:@"use"];
    NSMutableDictionary *button = (NSMutableDictionary *)item;
    button[use ? @"ux" : @"tx"] = @(fraction.x);
    button[use ? @"uy" : @"ty"] = @(fraction.y);
    saveCurrent();
    BTTSetSetting(@"autoTapTarget", @"point");
    BTTLog(@"Auto tap: tap point %.3f, %.3f", fraction.x, fraction.y);
}

// Follow finger takes the player's fingers: the game must not see them too, or a held one would mine
// while the taps attack.
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (picking) return;
    if (autoRunning && autoRunningTarget == AutoFollow) {
        [fingers addObjectsFromArray:touches.allObjects];
        fingerDown();
    }
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [fingers removeObjectsInArray:touches.allObjects];
    CGSize size = self.bounds.size;
    if (!picking || size.width <= 0 || size.height <= 0) return;
    CGPoint point = [touches.anyObject locationInView:self];
    [self setTapPoint:CGPointMake(point.x / size.width, point.y / size.height) for:picking];
    [self endPicking];
    haptic(UIImpactFeedbackStyleMedium);
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [fingers removeObjectsInArray:touches.allObjects];
}

- (void)setPassThrough:(NSNumber *)on { passThroughOverride = on; }

/// One of the overlay's own buttons under `point`, or nil.
- (UIView *)hitTestOwn:(CGPoint)point {
    UIView *view = [super hitTest:point withEvent:nil];
    return view == self ? nil : view;
}

/// Where a walking thumb lands: Minecraft's joystick or d-pad is in the lower left.
- (BOOL)isMovement:(CGPoint)point {
    return point.x < self.bounds.size.width * 0.28 && point.y > self.bounds.size.height * 0.4
        && BTTBool(@"autoTapKeepMovement", YES);
}

// Touches that miss a button go to the game, except while editing or choosing a tap point.
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *view = [super hitTest:point withEvent:event];
    if (picking) return view ? self : nil;
    if (view != self || editing) return view; // a button, or edit mode
    // Follow finger: a finger anywhere else is where to click, unless it walks or answers a dialog
    BOOL follow = autoRunning && autoRunningTarget == AutoFollow && !dialogUp(self.window) && ![self isMovement:point];
    // "autoTapPassThrough" (default on): the held finger still reaches the game, so it keeps turning the
    // view; the clicks are added on top of it. Off: the overlay takes the finger, as before.
    if (follow && passThrough()) return nil;
    return follow ? self : nil;
}

- (void)holdDown:(UIButton *)view at:(CGPoint)point {
    UITouch *touch = touchDown(self.window, point);
    if (!touch) return;
    [held setObject:touch forKey:view];
    view.layer.borderColor = UIColor.greenColor.CGColor;
}

- (void)lift:(UIButton *)view {
    [latched removeObject:view];
    if (![held objectForKey:view]) return;
    touchUp([held objectForKey:view]);
    [held removeObjectForKey:view];
    view.layer.borderColor = UIColor.whiteColor.CGColor;
}

- (void)releaseHeld {
    for (UIButton *view in held.keyEnumerator.allObjects) [self lift:view];
    [latched removeAllObjects];
    [self updateShown];
}

/// Tray buttons show while More is open. One still holding the game's button stays, so it can be let go;
/// without a More button nothing is hidden.
- (void)updateShown {
    BOOL tray = BTTWanted("buttons") && hasMore(buttons);
    for (NSUInteger i = 0; i < views.count && i < buttons.count; i++) {
        NSDictionary *item = buttons[i];
        BOOL isAuto = [item[@"kind"] isEqualToString:@"autotap"];
        BOOL stowed = tray && !editing && !trayOpen && [item[@"tray"] boolValue]
            && ![held objectForKey:views[i]] && !(isAuto && autoRunning);
        views[i].hidden = stowed || !BTTWanted(isAuto ? "autotap" : "buttons");
        if ([item[@"kind"] isEqualToString:@"more"]) {
            views[i].layer.borderColor = (trayOpen ? UIColor.yellowColor : UIColor.whiteColor).CGColor;
        }
    }
}

- (void)closeTray:(NSDictionary *)used {
    if (![used[@"tray"] boolValue]) return;
    trayOpen = NO;
    [self updateShown];
}

- (void)reload {
    stopAutoTap(@"layout changed");
    [self releaseHeld];
    [views makeObjectsPerformSelector:@selector(removeFromSuperview)];
    [views removeAllObjects];
    for (NSDictionary *item in buttons) {
        UIButton *view = [UIButton buttonWithType:UIButtonTypeCustom];
        [view setTitle:item[@"title"] forState:UIControlStateNormal];
        view.titleLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
        view.titleLabel.adjustsFontSizeToFitWidth = YES;
        view.backgroundColor = [UIColor colorWithWhite:0 alpha:0.6];
        view.layer.borderWidth = 2;
        view.layer.borderColor = UIColor.whiteColor.CGColor;
        if ([item[@"kind"] isEqualToString:@"autotap"]) {
            [view addTarget:self action:@selector(toggleAuto:) forControlEvents:UIControlEventTouchUpInside];
            UILongPressGestureRecognizer *press = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(longPress:)];
            press.enabled = !editing; // a finger that rests before dragging must still drag
            [view addGestureRecognizer:press];
        } else {
            [view addTarget:self action:@selector(press:) forControlEvents:UIControlEventTouchDown];
            [view addTarget:self action:@selector(release_:)
                forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
        }
        [view addTarget:self action:@selector(select_:) forControlEvents:UIControlEventTouchDown];
        UIPanGestureRecognizer *drag = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(drag:)];
        drag.enabled = editing;
        [view addGestureRecognizer:drag];
        [views addObject:view];
        [self addSubview:view];
    }
    markAutoButtons();
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGSize size = self.bounds.size;
    for (NSUInteger i = 0; i < views.count; i++) {
        NSDictionary *item = buttons[i];
        CGFloat side = MIN(120, MAX(32, [item[@"size"] doubleValue]));
        views[i].bounds = CGRectMake(0, 0, side, side);
        views[i].center = pointFor(item, @"x", @"y");
        views[i].layer.cornerRadius = side / 2;
        // never fully invisible: it has to be findable again
        views[i].alpha = editing ? 1 : MIN(1, MAX(0.1, [item[@"alpha"] doubleValue]));
    }
    if (toolbar) {
        CGSize fit = [toolbar systemLayoutSizeFittingSize:UILayoutFittingCompressedSize];
        toolbar.transform = CGAffineTransformIdentity;
        toolbar.frame = CGRectMake((size.width - fit.width) / 2, self.safeAreaInsets.top + 6, fit.width, MAX(36, fit.height));
        // a phone can be narrower than every tool side by side
        CGFloat scale = MIN(1, (size.width - 8) / fit.width);
        toolbar.transform = CGAffineTransformMakeScale(scale, scale);
        [self bringSubviewToFront:toolbar];
    }
    [self placeMarker];
}

- (void)placeMarker {
    if (!editing || selected < 0 || selected >= (NSInteger)buttons.count) {
        marker.hidden = YES;
        return;
    }
    if (!marker) {
        UILabel *label = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, 44, 44)];
        label.text = @"⌖";
        label.textAlignment = NSTextAlignmentCenter;
        label.font = [UIFont systemFontOfSize:34];
        label.textColor = UIColor.yellowColor;
        label.backgroundColor = [UIColor colorWithWhite:0 alpha:0.4];
        label.layer.cornerRadius = 22;
        label.layer.masksToBounds = YES;
        label.userInteractionEnabled = YES;
        [label addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(drag:)]];
        marker = label;
    }
    if (marker.superview != self) [self addSubview:marker];
    marker.hidden = NO;
    BOOL use = [self editingUseTarget];
    marker.center = pointFor(buttons[selected], use ? @"ux" : @"tx", use ? @"uy" : @"ty");
    [self bringSubviewToFront:marker];
}

/// The auto tap button keeps one target for attack and one for use.
- (BOOL)editingUseTarget {
    return selected >= 0 && [buttons[selected][@"kind"] isEqualToString:@"autotap"]
        && [BTTString(@"autoTapMode", @"attack") isEqualToString:@"use"];
}

- (void)toggleAuto:(UIButton *)view {
    NSUInteger index = [views indexOfObject:view];
    if (editing || index == NSNotFound) return;
    haptic(UIImpactFeedbackStyleMedium);
    if (autoRunning) stopAutoTap(@"button");
    else startAutoTap(buttons[index]);
    [self closeTray:buttons[index]];
}

- (void)longPress:(UILongPressGestureRecognizer *)press {
    if (!editing && press.state == UIGestureRecognizerStateBegan) {
        haptic(UIImpactFeedbackStyleMedium);
        NSUInteger index = [views indexOfObject:(UIButton *)press.view];
        if (index != NSNotFound) autoTapMenu(buttons[index]);
    }
}

- (void)press:(UIButton *)view {
    NSUInteger index = [views indexOfObject:view];
    if (editing || index == NSNotFound) return;
    NSDictionary *item = buttons[index];
    CGPoint point = pointFor(item, @"tx", @"ty");
    NSString *kind = item[@"kind"];
    haptic(UIImpactFeedbackStyleLight);
    if ([kind isEqualToString:@"more"]) {
        trayOpen = !trayOpen;
        [self updateShown];
    } else if ([kind isEqualToString:@"tap"]) {
        tapAt(self.window, point, 0.05);
    } else if (isNamed(item, @"Sneak") && sneakHolds()) {
        // held while pressed; a double tap latches it, the next double tap lets go
        NSTimeInterval now = CACurrentMediaTime();
        BOOL twice = view == tapped && now - tappedAt < doubleTap;
        tapped = twice ? nil : view;
        tappedAt = now;
        if ([latched containsObject:view]) {
            if (twice) [self lift:view];
            return;
        }
        if (![held objectForKey:view]) [self holdDown:view at:point];
        if (twice && [held objectForKey:view]) [latched addObject:view];
    } else if ([held objectForKey:view]) { // a toggle pressed again
        [self lift:view];
    } else {
        [self holdDown:view at:point];
    }
}

- (void)release_:(UIButton *)view {
    NSUInteger index = [views indexOfObject:view];
    if (editing || index == NSNotFound) return;
    NSDictionary *item = buttons[index];
    if ([item[@"kind"] isEqualToString:@"more"]) return;
    BOOL momentary = [item[@"kind"] isEqualToString:@"hold"]
        || (isNamed(item, @"Sneak") && sneakHolds() && ![latched containsObject:view])
        || (isNamed(item, @"Sprint") && !BTTBool(@"sprintLock", YES));
    if (momentary) [self lift:view];
    [self closeTray:item];
}

- (void)select_:(UIButton *)view {
    if (!editing) return;
    NSUInteger index = [views indexOfObject:view];
    if (index == NSNotFound) return;
    selected = (NSInteger)index;
    [self buildToolbar];
    [self placeMarker];
}

- (void)drag:(UIPanGestureRecognizer *)drag {
    if (!editing) return;
    CGPoint point = [drag locationInView:self];
    CGSize size = self.bounds.size;
    if (size.width <= 0 || size.height <= 0) return;
    double x = MIN(1, MAX(0, point.x / size.width)), y = MIN(1, MAX(0, point.y / size.height));
    if (drag.view == marker) {
        if (selected < 0) return;
        BOOL use = [self editingUseTarget];
        buttons[selected][use ? @"ux" : @"tx"] = @(x);
        buttons[selected][use ? @"uy" : @"ty"] = @(y);
        if ([buttons[selected][@"kind"] isEqualToString:@"autotap"]) BTTSetSetting(@"autoTapTarget", @"point");
    } else {
        NSUInteger index = [views indexOfObject:(UIButton *)drag.view];
        if (index == NSNotFound) return;
        selected = (NSInteger)index;
        buttons[index][@"x"] = @(x);
        buttons[index][@"y"] = @(y);
    }
    [self setNeedsLayout];
    if (drag.state == UIGestureRecognizerStateEnded) {
        saveCurrent();
        [self buildToolbar];
    }
}

- (void)buildToolbar {
    [toolbar removeFromSuperview];
    toolbar = nil;
    if (!editing) return;
    NSMutableArray<NSString *> *titles = [@[@"Done", @"Add", @"Presets"] mutableCopy];
    if (BTTWanted("menu")) [titles addObject:@"Features"];
    if (selected >= 0) {
        [titles addObjectsFromArray:@[@"Size −", @"Size +", @"Fade −", @"Fade +", @"Delete"]];
        NSDictionary *item = buttons[selected];
        if (![item[@"kind"] isEqualToString:@"more"]) {
            [titles addObject:[item[@"tray"] boolValue] ? @"Out of More" : @"To More"];
        }
        if (isNamed(item, @"Sneak")) [titles addObject:sneakHolds() ? @"Sneak: hold" : @"Sneak: toggle"];
        if (isNamed(item, @"Sprint")) [titles addObject:BTTBool(@"sprintLock", YES) ? @"Lock: on" : @"Lock: off"];
    }
    toolbar = [UIStackView new];
    toolbar.spacing = 4;
    for (NSString *title in titles) {
        UIButton *item = [UIButton buttonWithType:UIButtonTypeSystem];
        [item setTitle:[NSString stringWithFormat:@" %@ ", title] forState:UIControlStateNormal];
        [item setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        item.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
        item.backgroundColor = [UIColor colorWithWhite:0.1 alpha:0.9];
        item.layer.cornerRadius = 8;
        item.accessibilityIdentifier = title;
        [item addTarget:self action:@selector(tool:) forControlEvents:UIControlEventTouchUpInside];
        [toolbar addArrangedSubview:item];
    }
    [self addSubview:toolbar];
    [self setNeedsLayout];
}

- (void)tool:(UIButton *)item {
    NSString *title = item.accessibilityIdentifier;
    if ([title isEqualToString:@"Done"]) {
        [self setEditingMode:NO];
    } else if ([title isEqualToString:@"Add"]) {
        [self addMenu];
    } else if ([title isEqualToString:@"Presets"]) {
        [self presetsMenu];
    } else if ([title isEqualToString:@"Features"]) {
        featuresMenu();
    } else if ([title hasPrefix:@"Sneak:"]) {
        BTTSetSetting(@"sneakMode", sneakHolds() ? @"toggle" : @"hold");
        [self buildToolbar];
    } else if ([title hasPrefix:@"Lock:"]) {
        BTTSetSetting(@"sprintLock", @(!BTTBool(@"sprintLock", YES)));
        [self buildToolbar];
    } else if (selected >= 0 && selected < (NSInteger)buttons.count) {
        NSMutableDictionary *current = buttons[selected];
        double size = [current[@"size"] doubleValue], alpha = [current[@"alpha"] doubleValue];
        if ([title isEqualToString:@"Delete"]) {
            [buttons removeObjectAtIndex:selected];
            selected = -1;
            [self reload];
            [self buildToolbar];
        } else if ([title hasSuffix:@"More"]) {
            current[@"tray"] = @(![current[@"tray"] boolValue]);
            if ([current[@"tray"] boolValue] && !hasMore(buttons)) { // something has to open the tray
                [buttons addObject:button(@"More", @"more", 0.15, 0.14, 0.5, 0.5)];
                [self reload];
            }
            [self buildToolbar];
        } else if ([title hasPrefix:@"Size"]) {
            current[@"size"] = @(MIN(120, MAX(32, size + ([title hasSuffix:@"+"] ? 8 : -8))));
        } else {
            current[@"alpha"] = @(MIN(1, MAX(0.1, alpha + ([title hasSuffix:@"+"] ? 0.1 : -0.1))));
            views[selected].alpha = [current[@"alpha"] doubleValue]; // preview while editing
        }
        saveCurrent();
        [self setNeedsLayout];
    }
}

- (void)addMenu {
    NSMutableArray<NSString *> *titles = [NSMutableArray array];
    NSMutableArray<Action> *actions = [NSMutableArray array];
    void (^offer)(NSString *, NSMutableDictionary *) = ^(NSString *label, NSMutableDictionary *item) {
        [titles addObject:label];
        [actions addObject:^{
            [overlay->buttons addObject:[item mutableCopy]];
            overlay->selected = (NSInteger)overlay->buttons.count - 1;
            saveCurrent();
            [overlay reload];
            [overlay buildToolbar];
        }];
    };
    if (BTTWanted("buttons")) {
        for (NSString *kind in @[@"tap", @"hold", @"toggle"]) {
            NSString *title = kind.capitalizedString;
            offer([title stringByAppendingString:@" button"], button(title, kind, 0.5, 0.3, 0.5, 0.5));
        }
        NSDictionary *labels = @{@"Inv": @"Inventory", @"View": @"Perspective", @"Up": @"Fly up",
                                 @"Down": @"Fly down", @"Drop": @"Drop (hold hotbar slot)"};
        for (NSMutableDictionary *item in defaultButtons()) {
            if ([item[@"kind"] isEqualToString:@"autotap"]) continue;
            if ([item[@"kind"] isEqualToString:@"more"] && hasMore(buttons)) continue;
            // on screen, where it can be seen and placed
            [item removeObjectForKey:@"tray"];
            item[@"size"] = @52;
            item[@"x"] = @0.5;
            item[@"y"] = @0.3;
            offer(labels[item[@"title"]] ?: item[@"title"], item);
        }
    }
    if (BTTWanted("autotap")) offer(@"Auto tap (AFK)", button(@"AFK", @"autotap", 0.5, 0.3, 0.5, 0.5));
    menu(@"Add a button", @"Then drag its ⌖ onto the game's own button.", titles, actions);
}

- (void)presetsMenu {
    NSDictionary *presets = savedLayouts()[@"presets"];
    if (![presets isKindOfClass:NSDictionary.class]) presets = @{};
    NSMutableArray<NSString *> *titles = [@[@"Save current as…", @"Reset to defaults"] mutableCopy];
    NSMutableArray<Action> *actions = [NSMutableArray array];
    [actions addObject:^{
        later(^{
            ask(@"Preset name", @"Mining", UIKeyboardTypeDefault, ^(NSString *name) {
                NSMutableDictionary *layouts = savedLayouts();
                NSMutableDictionary *all = [layouts[@"presets"] isKindOfClass:NSDictionary.class]
                    ? [layouts[@"presets"] mutableCopy] : [NSMutableDictionary dictionary];
                all[name] = overlay->buttons;
                layouts[@"presets"] = all;
                saveLayouts(layouts);
            });
        });
    }];
    void (^use)(NSArray *) = ^(NSArray *list) {
        overlay->buttons = buttonsFrom(list);
        if (!hasMore(overlay->buttons)) completeButtons(overlay->buttons); // saved by an older version
        overlay->selected = -1;
        saveCurrent();
        [overlay reload];
        [overlay buildToolbar];
    };
    [actions addObject:^{ use(defaultButtons()); }];
    for (NSString *name in [presets.allKeys sortedArrayUsingSelector:@selector(localizedStandardCompare:)]) {
        [titles addObject:[@"Load " stringByAppendingString:name]];
        [actions addObject:^{ use(presets[name]); }];
    }
    menu(@"Layout presets", nil, titles, actions);
}

- (void)setEditingMode:(BOOL)on {
    stopAutoTap(@"edit mode");
    [self endPicking];
    [self releaseHeld];
    editing = on;
    selected = -1;
    trayOpen = NO;
    self.backgroundColor = on ? [UIColor colorWithWhite:0 alpha:0.25] : nil;
    for (UIButton *view in views) {
        for (UIGestureRecognizer *gesture in view.gestureRecognizers) {
            gesture.enabled = [gesture isKindOfClass:UIPanGestureRecognizer.class] ? on : !on;
        }
    }
    if (!on) saveCurrent();
    [self updateShown];
    [self buildToolbar];
    [self setNeedsLayout];
}

- (void)fourFingers:(UITapGestureRecognizer *)tap {
    if (tap.state == UIGestureRecognizerStateRecognized) [self setEditingMode:!editing];
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    return YES;
}

@end

static void attach(UIWindow *window) {
    if (!window.rootViewController) return;
    if (!overlay) {
        BTTLog(@"Controls: making the overlay");
        overlay = [[Overlay alloc] initWithFrame:window.bounds];
        NSDictionary *layouts = savedLayouts();
        id saved = layouts[@"buttons"];
        overlay->buttons = saved ? buttonsFrom(saved) : [defaultButtons() mutableCopy];
        // once: after that a button you delete stays deleted
        if (saved && [layouts[@"version"] integerValue] < layoutVersion) completeButtons(overlay->buttons);
        // auto tap is useless without its button
        NSPredicate *isAuto = [NSPredicate predicateWithFormat:@"kind == 'autotap'"];
        if (BTTWanted("autotap") && ![overlay->buttons filteredArrayUsingPredicate:isAuto].count) {
            [overlay->buttons addObject:button(@"AFK", @"autotap", 0.07, 0.14, 0.5, 0.5)];
        }
        [overlay reload];
        BTTLog(@"Controls: %lu buttons", (unsigned long)overlay->buttons.count);
    }
    if (overlay.superview == window) {
        [window bringSubviewToFront:overlay];
        return;
    }
    stopAutoTap(@"window changed");
    overlay.frame = window.bounds;
    [window addSubview:overlay];
    // once per window: two recognizers would open edit mode and close it again
    static const void *added = &added;
    if (objc_getAssociatedObject(window, added)) return;
    objc_setAssociatedObject(window, added, @YES, OBJC_ASSOCIATION_RETAIN);
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:overlay action:@selector(fourFingers:)];
    tap.numberOfTouchesRequired = 4;
    tap.cancelsTouchesInView = NO;
    tap.delaysTouchesBegan = NO;
    tap.delaysTouchesEnded = NO;
    tap.delegate = overlay;
    [window addGestureRecognizer:tap];
}

void BTTInstallControls(BOOL buttonsByDefault, BOOL autoTapByDefault, BOOL featuresMenuWanted) {
    BOOL wantsButtons = BTTBool(@"touchControls", buttonsByDefault);
    BOOL wantsAutoTap = BTTBool(@"autoTap", autoTapByDefault);
    if (wantsButtons) BTTWant("buttons");
    if (wantsAutoTap) BTTWant("autotap");
    if (wantsAutoTap) installFingerWatch();
    if (featuresMenuWanted) BTTWant("menu");
    if (!(wantsButtons || wantsAutoTap || featuresMenuWanted) || !BTTClaim("controls")) return;

    BTTOnWindows(^(UIWindow *window) {
        // next turn of the run loop, after the game has added its own views
        dispatch_async(dispatch_get_main_queue(), ^{ attach(window); });
    });
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationWillResignActiveNotification object:nil queue:nil
                                                usingBlock:^(NSNotification *note) {
        stopAutoTap(@"app left the foreground");
        [overlay releaseHeld];
    }];
    BTTLog(@"Controls: on (four-finger tap to edit)");
}
