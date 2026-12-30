// On-screen info: the diagnostics HUD and the PvP widgets (crosshair, FPS, CPS, keystrokes, touches).
// AGPL-3.0. Display only: nothing here presses anything or reads game memory.
//
// Text refreshes once a second and on input events, never per frame. iOS has no way to ask for another
// view's frame rate, so while an FPS readout is on (and only then) each presented frame adds one to a
// counter. Keys and buttons are seen by wrapping GameController handlers, so the game's own still run.
// Hit feedback isn't offered: nothing outside the game's memory says that a hit landed.
#import <GameController/GameController.h>
#import <QuartzCore/QuartzCore.h>
#import <mach/mach.h>
#import <os/proc.h>
#include <stdatomic.h>
#import "BTCommon.h"

static _Atomic uint32_t frames;
static double fps;
static UILabel *info, *keys;
static UIView *crosshair;
static NSTimer *timer;
static CFTimeInterval lastSample;
static NSMutableArray<NSNumber *> *leftClicks, *rightClicks;
static NSMutableOrderedSet<NSString *> *pressedKeys, *pressedPad;
static NSMapTable<UITouch *, UIView *> *dots;
static BOOL wantDiag, wantFPS, wantCPS, wantKeys, wantTouches, wantCrosshair; // set in start()

// MARK: - Text

static double footprintMB(void) {
    task_vm_info_data_t data;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&data, &count) != KERN_SUCCESS) return 0;
    return data.phys_footprint / 1048576.0;
}

static NSUInteger recent(NSMutableArray<NSNumber *> *clicks) {
    CFTimeInterval limit = CACurrentMediaTime() - 1;
    while (clicks.count && clicks.firstObject.doubleValue < limit) [clicks removeObjectAtIndex:0];
    return clicks.count;
}

static UILabel *panel(CGFloat size) {
    UILabel *label = [UILabel new];
    label.userInteractionEnabled = NO;
    label.numberOfLines = 0;
    label.font = [UIFont monospacedSystemFontOfSize:size weight:UIFontWeightSemibold];
    label.textColor = UIColor.whiteColor;
    label.backgroundColor = [UIColor colorWithWhite:0 alpha:0.5];
    label.textAlignment = NSTextAlignmentCenter;
    label.layer.cornerRadius = 6;
    label.layer.masksToBounds = YES;
    return label;
}

static void updateInfo(void) {
    if (!info.superview) return;
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (wantDiag || wantFPS) [parts addObject:[NSString stringWithFormat:@"%.0f FPS", fps]];
    if (wantCPS) {
        [parts addObject:[NSString stringWithFormat:@"CPS %lu | %lu", (unsigned long)recent(leftClicks),
                          (unsigned long)recent(rightClicks)]];
    }
    if (wantDiag) {
        NSString *memory = [NSString stringWithFormat:@"%.0f MB", footprintMB()];
#if !TARGET_OS_MACCATALYST
        memory = [memory stringByAppendingFormat:@" (%.0f free)", os_proc_available_memory() / 1048576.0];
#endif
        static const char *const heat[] = {"nominal", "fair", "serious", "critical"};
        NSInteger thermal = NSProcessInfo.processInfo.thermalState;
        [parts addObject:memory];
        [parts addObject:@(thermal >= 0 && thermal < 4 ? heat[thermal] : "?")];
    }
    info.text = [parts componentsJoinedByString:@" · "];
    CGSize size = [info sizeThatFits:CGSizeMake(600, 40)];
    UIEdgeInsets safe = info.superview.safeAreaInsets;
    info.frame = CGRectMake(safe.left + 8, safe.top + 4, size.width + 12, size.height + 4);
}

static void updateKeys(void) {
    if (!keys.superview) return;
    BOOL (^down)(NSString *) = ^BOOL(NSString *name) { return [pressedKeys containsObject:name]; };
    NSString *(^cap)(NSString *) = ^NSString *(NSString *name) {
        return down(name) ? [NSString stringWithFormat:@"[%@]", name] : [NSString stringWithFormat:@" %@ ", name];
    };
    NSMutableString *text = [NSMutableString stringWithFormat:@"   %@   \n%@%@%@\n%@%@\n%@%@",
                             cap(@"W"), cap(@"A"), cap(@"S"), cap(@"D"), cap(@"SPC"), cap(@"SHF"), cap(@"LMB"), cap(@"RMB")];
    if (pressedPad.count) [text appendFormat:@"\n%@", [pressedPad.array componentsJoinedByString:@" "]];
    keys.text = text;
    CGSize size = [keys sizeThatFits:CGSizeMake(240, 200)];
    UIView *window = keys.superview;
    UIEdgeInsets safe = window.safeAreaInsets;
    keys.frame = CGRectMake(window.bounds.size.width - safe.right - size.width - 20, safe.top + 60,
                            size.width + 12, size.height + 8);
}

// MARK: - Crosshair

static UIColor *colorFrom(NSString *hex) {
    unsigned value = 0;
    NSString *digits = [hex hasPrefix:@"#"] ? [hex substringFromIndex:1] : hex;
    if (digits.length != 6 || ![[NSScanner scannerWithString:digits] scanHexInt:&value]) return UIColor.whiteColor;
    return [UIColor colorWithRed:((value >> 16) & 0xff) / 255.0 green:((value >> 8) & 0xff) / 255.0
                            blue:(value & 0xff) / 255.0 alpha:1];
}

static UIView *makeCrosshair(void) {
    CGFloat size = MIN(80, MAX(6, BTTDouble(@"crosshairSize", 18)));
    CGFloat thick = MIN(8, MAX(1, BTTDouble(@"crosshairThickness", 2)));
    NSString *style = BTTString(@"crosshairStyle", @"cross"); // cross, dot, circle, crossdot
    UIView *view = [[UIView alloc] initWithFrame:CGRectMake(0, 0, size, size)];
    view.userInteractionEnabled = NO;
    UIBezierPath *path = [UIBezierPath bezierPath];
    CGFloat mid = size / 2;
    if ([style hasPrefix:@"cross"]) {
        [path appendPath:[UIBezierPath bezierPathWithRect:CGRectMake(mid - thick / 2, 0, thick, size)]];
        [path appendPath:[UIBezierPath bezierPathWithRect:CGRectMake(0, mid - thick / 2, size, thick)]];
    }
    if ([style isEqualToString:@"dot"] || [style isEqualToString:@"crossdot"]) {
        CGFloat radius = thick * 1.5;
        [path appendPath:[UIBezierPath bezierPathWithOvalInRect:CGRectMake(mid - radius, mid - radius, radius * 2, radius * 2)]];
    }
    CAShapeLayer *shape = [CAShapeLayer layer];
    UIColor *color = colorFrom(BTTString(@"crosshairColor", @"ffffff"));
    if ([style isEqualToString:@"circle"]) {
        path = [UIBezierPath bezierPathWithOvalInRect:CGRectInset(view.bounds, thick / 2, thick / 2)];
        shape.fillColor = UIColor.clearColor.CGColor;
        shape.strokeColor = color.CGColor;
        shape.lineWidth = thick;
    } else {
        shape.fillColor = color.CGColor;
    }
    shape.path = path.CGPath;
    [view.layer addSublayer:shape];
    view.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin
        | UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin;
    return view;
}

// MARK: - Input

static void click(NSMutableArray<NSNumber *> *clicks) {
    [clicks addObject:@(CACurrentMediaTime())];
    updateInfo();
}

static void setDown(NSMutableOrderedSet<NSString *> *set, NSString *name, BOOL down) {
    if (down) [set addObject:name];
    else [set removeObject:name];
}

/// Makes `setter` wrap whatever block the game installs, then re-installs the current one.
static void wrapHandler(id object, SEL getter, SEL setter, id (^wrap)(id handler)) {
    static const void *ours = &ours;
    static NSMutableSet *hooked;
    if (!hooked) hooked = [NSMutableSet set];
    if (!object) return;
    Class cls = object_getClass(object);
    NSString *name = [NSString stringWithFormat:@"%@ %@", NSStringFromClass(cls), NSStringFromSelector(setter)];
    if (![hooked containsObject:name]) {
        [hooked addObject:name];
        BTTHook(cls, setter, ^id(IMP original) {
            return ^(id me, id handler) {
                if (handler && !objc_getAssociatedObject(handler, ours)) {
                    handler = [wrap(handler) copy];
                    objc_setAssociatedObject(handler, ours, @YES, OBJC_ASSOCIATION_RETAIN);
                }
                ((void (*)(id, SEL, id))original)(me, setter, handler);
            };
        });
    }
    id current = ((id (*)(id, SEL))objc_msgSend)(object, getter);
    if (current && objc_getAssociatedObject(current, ours)) return;
    id handler = [wrap(current) copy];
    objc_setAssociatedObject(handler, ours, @YES, OBJC_ASSOCIATION_RETAIN);
    ((void (*)(id, SEL, id))objc_msgSend)(object, setter, handler);
}

static void onMain(dispatch_block_t block) {
    if (NSThread.isMainThread) block();
    else dispatch_async(dispatch_get_main_queue(), block);
}

static void watchKeyboard(void) {
    GCKeyboardInput *input = GCKeyboard.coalescedKeyboard.keyboardInput;
    wrapHandler(input, @selector(keyChangedHandler), @selector(setKeyChangedHandler:), ^id(id handler) {
        GCKeyboardValueChangedHandler next = handler;
        return ^(GCKeyboardInput *keyboard, GCControllerButtonInput *key, GCKeyCode code, BOOL pressed) {
            if (next) next(keyboard, key, code, pressed);
            NSString *name = code == GCKeyCodeKeyW ? @"W" : code == GCKeyCodeKeyA ? @"A" : code == GCKeyCodeKeyS ? @"S"
                : code == GCKeyCodeKeyD ? @"D" : code == GCKeyCodeSpacebar ? @"SPC"
                : (code == GCKeyCodeLeftShift || code == GCKeyCodeRightShift) ? @"SHF" : nil;
            if (name) onMain(^{ setDown(pressedKeys, name, pressed); updateKeys(); });
        };
    });
}

static void watchButton(GCControllerButtonInput *button) {
    wrapHandler(button, @selector(pressedChangedHandler), @selector(setPressedChangedHandler:), ^id(id handler) {
        GCControllerButtonValueChangedHandler next = handler;
        return ^(GCControllerButtonInput *changed, float value, BOOL pressed) {
            if (next) next(changed, value, pressed);
            // the setter is shared with other buttons: only the mouse's two count here
            GCMouseInput *mouse = GCMouse.current.mouseInput;
            BOOL left = changed == mouse.leftButton, right = changed == mouse.rightButton;
            if (!left && !right) return;
            onMain(^{
                setDown(pressedKeys, left ? @"LMB" : @"RMB", pressed);
                if (pressed) click(left ? leftClicks : rightClicks);
                updateKeys();
            });
        };
    });
}

static void watchPad(GCController *controller) {
    wrapHandler(controller.extendedGamepad, @selector(valueChangedHandler), @selector(setValueChangedHandler:), ^id(id handler) {
        GCExtendedGamepadValueChangedHandler next = handler;
        return ^(GCExtendedGamepad *pad, GCControllerElement *element) {
            if (next) next(pad, element);
            NSDictionary<NSString *, NSNumber *> *state = @{
                @"A": @(pad.buttonA.pressed), @"B": @(pad.buttonB.pressed), @"X": @(pad.buttonX.pressed),
                @"Y": @(pad.buttonY.pressed), @"LB": @(pad.leftShoulder.pressed), @"RB": @(pad.rightShoulder.pressed),
                @"LT": @(pad.leftTrigger.pressed), @"RT": @(pad.rightTrigger.pressed),
            };
            onMain(^{
                BOOL changed = NO;
                for (NSString *name in @[@"A", @"B", @"X", @"Y", @"LB", @"RB", @"LT", @"RT"]) {
                    BOOL down = state[name].boolValue;
                    if (down == [pressedPad containsObject:name]) continue;
                    setDown(pressedPad, name, down);
                    if (down && [name isEqualToString:@"RT"]) click(leftClicks);
                    if (down && [name isEqualToString:@"LT"]) click(rightClicks);
                    changed = YES;
                }
                if (changed) updateKeys();
            });
        };
    });
}

static void watchControllers(void) {
    watchKeyboard();
    watchButton(GCMouse.current.mouseInput.leftButton);
    watchButton(GCMouse.current.mouseInput.rightButton);
    for (GCController *controller in GCController.controllers) watchPad(controller);
}

static void seeTouches(UIEvent *event) {
    for (UITouch *touch in event.allTouches) {
        if (touch.type != UITouchTypeDirect) continue;
        if (wantCPS && touch.phase == UITouchPhaseBegan) click(leftClicks);
        if (!wantTouches || !touch.window) continue;
        UIView *dot = [dots objectForKey:touch];
        if (touch.phase == UITouchPhaseEnded || touch.phase == UITouchPhaseCancelled) {
            [dot removeFromSuperview];
            [dots removeObjectForKey:touch];
            continue;
        }
        if (!dot) {
            dot = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 44, 44)];
            dot.userInteractionEnabled = NO;
            dot.layer.cornerRadius = 22;
            dot.backgroundColor = [UIColor colorWithWhite:1 alpha:0.3];
            [dots setObject:dot forKey:touch];
            [touch.window addSubview:dot];
        }
        dot.center = [touch locationInView:touch.window];
    }
}

// MARK: - Life cycle

static void place(UIView *view, UIWindow *window) {
    if (view.superview != window) [window addSubview:view];
    else [window bringSubviewToFront:view];
}

static void show(void) {
    UIWindow *window = BTTGameWindow();
    if (!window) return;
    if (wantDiag || wantFPS || wantCPS) {
        if (!info) info = panel(11);
        place(info, window);
        updateInfo();
    }
    if (wantKeys) {
        if (!keys) keys = panel(13);
        place(keys, window);
        updateKeys();
    }
    if (wantCrosshair) {
        if (!crosshair) crosshair = makeCrosshair();
        if (crosshair.superview != window) {
            crosshair.center = CGPointMake(CGRectGetMidX(window.bounds), CGRectGetMidY(window.bounds));
        }
        place(crosshair, window);
    }
}

static void sample(void) {
    CFTimeInterval now = CACurrentMediaTime();
    uint32_t count = atomic_exchange_explicit(&frames, 0, memory_order_relaxed);
    CFTimeInterval elapsed = now - lastSample;
    lastSample = now;
    fps = elapsed > 0 ? count / elapsed : 0;
    show();
}

// nextDrawable runs on the render thread all the time, which is why BTTHook saves the original first.
static void countFrames(void) {
    SEL next = @selector(nextDrawable);
    BTTHook(CAMetalLayer.class, next, ^id(IMP original) {
        return ^id(id layer) {
            atomic_fetch_add_explicit(&frames, 1, memory_order_relaxed);
            return ((id (*)(id, SEL))original)(layer, next);
        };
    });
    // old builds that still draw with OpenGL ES
    SEL present = NSSelectorFromString(@"presentRenderbuffer:");
    BTTHook(NSClassFromString(@"EAGLContext"), present, ^id(IMP original) {
        return ^BOOL(id context, NSUInteger target) {
            atomic_fetch_add_explicit(&frames, 1, memory_order_relaxed);
            return ((BOOL (*)(id, SEL, NSUInteger))original)(context, present, target);
        };
    });
}

/// Runs once, when the game is first active: by then every dylib has said what it wants.
static void start(void) {
    BTTLog(@"Screen: starting the on-screen widgets");
    wantDiag = BTTWanted("diag");
    wantFPS = BTTWanted("fps");
    wantCPS = BTTWanted("cps");
    wantKeys = BTTWanted("keys");
    wantTouches = BTTWanted("touches");
    wantCrosshair = BTTWanted("crosshair");
    leftClicks = [NSMutableArray array];
    rightClicks = [NSMutableArray array];
    pressedKeys = [NSMutableOrderedSet orderedSet];
    pressedPad = [NSMutableOrderedSet orderedSet];
    dots = [NSMapTable strongToStrongObjectsMapTable];
    if (wantDiag || wantFPS) countFrames();
    if (wantCPS || wantTouches) {
        SEL send = @selector(sendEvent:);
        BTTHook(UIApplication.class, send, ^id(IMP original) {
            return ^(UIApplication *app, UIEvent *event) {
                if (event.type == UIEventTypeTouches) seeTouches(event);
                ((void (*)(id, SEL, id))original)(app, send, event);
            };
        });
    }
    if (wantKeys || wantCPS) {
        for (NSNotificationName name in @[GCKeyboardDidConnectNotification, GCMouseDidConnectNotification,
                                          GCMouseDidBecomeCurrentNotification, GCControllerDidConnectNotification]) {
            [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:NSOperationQueue.mainQueue
                                                        usingBlock:^(NSNotification *note) {
                // after the game's own connect handler has run
                dispatch_async(dispatch_get_main_queue(), ^{ watchControllers(); });
            }];
        }
        watchControllers();
    }
}

static void run(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{ start(); });
    if (timer) return;
    atomic_store(&frames, 0);
    lastSample = CACurrentMediaTime();
    timer = [NSTimer timerWithTimeInterval:1 repeats:YES block:^(NSTimer *t) { sample(); }];
    timer.tolerance = 0.2;
    [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
}

/// The first dylib that wants anything on screen draws all of it.
static void claimScreen(void) {
    if (!BTTClaim("screen")) return;
    BTTWhenActive(^{ run(); });
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil
                                                     queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
        [timer invalidate];
        timer = nil;
    }];
}

void BTTInstallHUD(BOOL onByDefault) {
    if (!BTTBool(@"hud", onByDefault)) return;
    BTTWant("diag");
    claimScreen();
    BTTLog(@"HUD: on");
}

void BTTInstallPvP(BOOL onByDefault) {
    BOOL any = NO;
    struct { NSString *key; const char *want; BOOL fallback; } widgets[] = {
        {@"crosshair", "crosshair", onByDefault}, {@"fpsCounter", "fps", onByDefault}, {@"cps", "cps", onByDefault},
        {@"keystrokes", "keys", onByDefault}, {@"showTouches", "touches", NO},
    };
    for (size_t i = 0; i < sizeof(widgets) / sizeof(widgets[0]); i++) {
        if (!BTTBool(widgets[i].key, widgets[i].fallback)) continue;
        BTTWant(widgets[i].want);
        any = YES;
    }
    if (!any) return;
    claimScreen();
    BTTLog(@"PvP widgets: on");
}
