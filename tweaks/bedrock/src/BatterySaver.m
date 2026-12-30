// Battery saver: at most 60 frames a second, 30 when nothing is being done. AGPL-3.0.
//
// "batterySaver": "on", "off", or "auto" (only while iOS Low Power Mode is on or the device is hot).
// "batterySaverIdleSeconds": 30 fps after this long without touches, keys, mouse or controller
// (0 = never). "batterySaverScale": 90 also renders 90 % of native resolution (100 = off).
//
// While saving, this wins over Hz120: every display link is held to the limit, and a game that draws
// on its own thread is paced where it asks Metal for the next frame. Sound and networking are not
// touched, and nothing runs per frame while the saver isn't limiting anything.
#import <GameController/GameController.h>
#import <QuartzCore/QuartzCore.h>
#include <pthread.h>
#include <stdatomic.h>
#import "BTCommon.h"

static BOOL onlyWhenNeeded; // "auto"
static BOOL unset;          // no "batterySaver" setting: BatterySaver.dylib's own "on" applies
static double idleSeconds;
static BOOL engaged, idle, inactive, background, touchesDown;
static CFTimeInterval lastInput;
static _Atomic NSInteger limit; // what is in force, for the render thread
static NSInteger screenMaximum = 60;
static NSTimer *timer;
static NSHashTable<CADisplayLink *> *links; // weak
static __thread BOOL applying, reapplying;
static IMP origSetRange;
static BOOL installed;
static const void *requestedKey = &requestedKey;

// MARK: - Display links

static CAFrameRateRange capped(CAFrameRateRange range) {
    NSInteger cap = atomic_load_explicit(&limit, memory_order_relaxed);
    if (cap <= 0) return range;
    float top = cap;
    if (range.preferred > 0) top = MIN(top, range.preferred);
    if (range.maximum > 0) top = MIN(top, range.maximum);
    float low = range.minimum > 0 ? MIN(range.minimum, top) : MIN(30, top);
    return CAFrameRateRangeMake(low, top, top);
}

static void remember(CADisplayLink *link, CAFrameRateRange range) {
    objc_setAssociatedObject(link, requestedKey, [NSValue valueWithBytes:&range objCType:@encode(CAFrameRateRange)],
                             OBJC_ASSOCIATION_RETAIN);
}

static CAFrameRateRange requested(CADisplayLink *link) {
    CAFrameRateRange range = CAFrameRateRangeMake(0, 0, 0); // iOS's default
    [(NSValue *)objc_getAssociatedObject(link, requestedKey) getValue:&range size:sizeof(range)];
    return range;
}

/// Sets each link again, to the game's own wish under the current limit. Through the public setter,
/// so Hz120 takes over again once the limit is gone.
static void reapply(void) {
    NSArray<CADisplayLink *> *all;
    @synchronized (links) { all = links.allObjects; }
    reapplying = YES;
    for (CADisplayLink *link in all) link.preferredFrameRateRange = requested(link);
    reapplying = NO;
}

static void track(CADisplayLink *link) {
    if (!link) return;
    @synchronized (links) { [links addObject:link]; }
    if (atomic_load(&limit) <= 0) return;
    BOOL was = applying;
    applying = YES;
    ((void (*)(id, SEL, CAFrameRateRange))origSetRange)(link, @selector(setPreferredFrameRateRange:), capped(requested(link)));
    applying = was;
}

// MARK: - The limit

static void update(void) {
    NSInteger cap = 0;
    if (engaged) {
        BOOL critical = NSProcessInfo.processInfo.thermalState >= NSProcessInfoThermalStateCritical;
        cap = background ? 10 : (inactive || idle || critical) ? 30 : 60;
    }
    if (cap == atomic_load(&limit)) return;
    atomic_store(&limit, cap);
    BTTSetFrameCap(cap); // Hz120 steps aside while this is set
    reapply();
}

/// Held buttons, keys and sticks send nothing new, but someone is playing.
static BOOL held(void) {
    if (touchesDown || GCKeyboard.coalescedKeyboard.keyboardInput.isAnyKeyPressed) return YES;
    GCMouseInput *mouse = GCMouse.current.mouseInput;
    if (mouse.leftButton.pressed || mouse.rightButton.pressed) return YES;
    for (GCController *controller in GCController.controllers) {
        GCExtendedGamepad *pad = controller.extendedGamepad;
        if (!pad) continue;
        for (GCControllerButtonInput *button in @[pad.buttonA, pad.buttonB, pad.buttonX, pad.buttonY, pad.leftShoulder,
                                                  pad.rightShoulder, pad.leftTrigger, pad.rightTrigger]) {
            if (button.pressed) return YES;
        }
        for (GCControllerDirectionPad *stick in @[pad.dpad, pad.leftThumbstick, pad.rightThumbstick]) {
            if (fabsf(stick.xAxis.value) > 0.2f || fabsf(stick.yAxis.value) > 0.2f) return YES;
        }
    }
    return NO;
}

static void check(void) {
    if (held()) lastInput = CACurrentMediaTime();
    BOOL now = idleSeconds > 0 && CACurrentMediaTime() - lastInput >= idleSeconds;
    if (now == idle) return;
    idle = now;
    update();
}

static void input(void) {
    lastInput = CACurrentMediaTime();
    if (!idle) return;
    idle = NO;
    update(); // at once, before the game sees the input
}

static void inputFromAnyThread(void) {
    if (pthread_main_np()) input();
    else dispatch_async(dispatch_get_main_queue(), ^{ input(); });
}

/// The 1 s idle check runs only while there is something to limit and the game is in front.
static void retime(void) {
    BOOL wanted = engaged && !inactive && !background && idleSeconds > 0;
    if (!wanted) {
        [timer invalidate];
        timer = nil;
    } else if (!timer) {
        timer = [NSTimer timerWithTimeInterval:1 repeats:YES block:^(NSTimer *t) { check(); }];
        timer.tolerance = 0.2;
        [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
    }
}

static void refresh(void) {
    NSProcessInfo *info = NSProcessInfo.processInfo;
    BOOL now = !onlyWhenNeeded || (unset && BTTWanted("saveron")) || info.isLowPowerModeEnabled
        || info.thermalState >= NSProcessInfoThermalStateSerious;
    if (now != engaged) {
        engaged = now;
        idle = NO;
        lastInput = CACurrentMediaTime();
        BTTLog(@"Battery saver: %@", now ? @"saving" : @"standing by");
    }
    update();
    retime();
}

// MARK: - A render thread of the game's own

/// Sleeps a render thread that asks for frames faster than the limit. A game drawing on the main
/// thread follows its display link, which is limited already.
static void pace(const void *layer) {
    NSInteger cap = atomic_load_explicit(&limit, memory_order_relaxed);
    if (cap <= 0 || cap >= screenMaximum || pthread_main_np()) return;
    static __thread const void *lastLayer;
    static __thread CFTimeInterval last;
    CFTimeInterval now = CACurrentMediaTime(), period = 1.0 / cap;
    if (layer == lastLayer) {
        CFTimeInterval wait = last + period - now;
        if (wait > period * 0.15 && wait <= period) [NSThread sleepForTimeInterval:wait];
    }
    lastLayer = layer;
    last = CACurrentMediaTime();
}

// MARK: - Installing

// Called from the constructor, like Hz120's: the game makes its display link while it launches. Only
// runtime calls here; UIKit isn't touched until a hook runs, which is after UIApplication exists.
static void hookLinks(void) {
    Class link = objc_getClass("CADisplayLink");
    SEL range = @selector(setPreferredFrameRateRange:);
    BOOL hooked = BTTHook(link, range, ^id(IMP original) {
        origSetRange = original;
        return ^(CADisplayLink *me, CAFrameRateRange wish) {
            if (!applying && !reapplying) remember(me, wish);
            ((void (*)(id, SEL, CAFrameRateRange))original)(me, range, applying ? wish : capped(wish));
        };
    });
    if (!hooked) return;
    SEL rate = @selector(setPreferredFramesPerSecond:);
    BTTHook(link, rate, ^id(IMP original) {
        return ^(CADisplayLink *me, NSInteger fps) {
            BOOL was = applying;
            if (!was) remember(me, CAFrameRateRangeMake(fps, fps, fps));
            applying = YES; // the system's setter may go through the range setter
            if (!was && atomic_load(&limit) > 0) {
                ((void (*)(id, SEL, CAFrameRateRange))origSetRange)(me, range, capped(CAFrameRateRangeMake(fps, fps, fps)));
            } else {
                ((void (*)(id, SEL, NSInteger))original)(me, rate, fps);
            }
            applying = was;
        };
    });

    SEL factory = @selector(displayLinkWithTarget:selector:);
    id (^made)(IMP) = ^id(IMP original) {
        return ^CADisplayLink *(id me, id target, SEL action) {
            CADisplayLink *each = ((id (*)(id, SEL, id, SEL))original)(me, factory, target, action);
            track(each);
            return each;
        };
    };
    BTTHook(object_getClass(link), factory, made);
    BTTHook(objc_getClass("UIScreen"), factory, made);

    SEL next = @selector(nextDrawable);
    BTTHook(objc_getClass("CAMetalLayer"), next, ^id(IMP original) {
        return ^id(id layer) {
            pace((__bridge const void *)layer);
            return ((id (*)(id, SEL))original)(layer, next);
        };
    });
}

/// The controller, keyboard and mouse don't come through sendEvent: see them by their handlers.
static void watchDevices(void) {
    static const void *ours = &ours;
    BTTWrapHandler(GCKeyboard.coalescedKeyboard.keyboardInput, @selector(keyChangedHandler), @selector(setKeyChangedHandler:),
                   ours, ^id(id handler) {
        GCKeyboardValueChangedHandler next = handler;
        return ^(GCKeyboardInput *keyboard, GCControllerButtonInput *key, GCKeyCode code, BOOL pressed) {
            inputFromAnyThread();
            if (next) next(keyboard, key, code, pressed);
        };
    });
    GCMouseInput *mouse = GCMouse.current.mouseInput;
    BTTWrapHandler(mouse, @selector(mouseMovedHandler), @selector(setMouseMovedHandler:), ours, ^id(id handler) {
        GCMouseMoved next = handler;
        return ^(GCMouseInput *moved, float x, float y) {
            inputFromAnyThread();
            if (next) next(moved, x, y);
        };
    });
    for (GCController *controller in GCController.controllers) {
        BTTWrapHandler(controller.extendedGamepad, @selector(valueChangedHandler), @selector(setValueChangedHandler:),
                       ours, ^id(id handler) {
            GCExtendedGamepadValueChangedHandler next = handler;
            return ^(GCExtendedGamepad *pad, GCControllerElement *element) {
                // a resting stick reports noise: only a real push counts
                if (![element isKindOfClass:GCControllerDirectionPad.class]
                    || fabsf(((GCControllerDirectionPad *)element).xAxis.value) > 0.2f
                    || fabsf(((GCControllerDirectionPad *)element).yAxis.value) > 0.2f) {
                    inputFromAnyThread();
                }
                if (next) next(pad, element);
            };
        });
    }
}

static void observe(NSNotificationName name, void (^block)(void)) {
    [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:NSOperationQueue.mainQueue
                                                usingBlock:^(NSNotification *note) { block(); }];
}

void BTTInstallBatterySaver(NSString *defaultMode) {
    NSString *chosen = BTTString(@"batterySaver", nil);
    // said even when Essentials claimed the feature first, so BatterySaver.dylib beside it switches it on
    if (!chosen && [defaultMode isEqualToString:@"on"]) BTTWant("saveron");
    NSString *mode = chosen ?: defaultMode;
    if ([@[@"off", @"0", @"false", @"no"] containsObject:mode] || !BTTClaim("batterysaver")) return;
    onlyWhenNeeded = [mode isEqualToString:@"auto"];
    unset = !chosen;
    idleSeconds = MAX(0, BTTDouble(@"batterySaverIdleSeconds", 20));
    links = [NSHashTable weakObjectsHashTable];
    lastInput = CACurrentMediaTime();
    BTTInstallRenderScale(BTTInteger(@"batterySaverScale", 100));
    hookLinks();
    installed = YES;
    BTTLog(@"Battery saver: on (%@, idle after %g s)", mode, idleSeconds);
}

/// Input, app state, heat and Low Power Mode: everything that needs the app to have launched.
void BTTStartBatterySaver(void) {
    if (!installed) return;
    screenMaximum = UIScreen.mainScreen.maximumFramesPerSecond ?: 60;

    SEL send = @selector(sendEvent:);
    BTTHook(UIApplication.class, send, ^id(IMP original) {
        return ^(UIApplication *app, UIEvent *event) {
            if (event.type == UIEventTypeTouches && !BTTIsSynthetic(event)) { // AutoTap isn't the player
                BOOL down = NO;
                for (UITouch *touch in event.allTouches) {
                    if (touch.phase != UITouchPhaseEnded && touch.phase != UITouchPhaseCancelled) down = YES;
                }
                touchesDown = down;
            }
            if (event.type != UIEventTypeMotion && event.type != UIEventTypeRemoteControl) input();
            ((void (*)(id, SEL, id))original)(app, send, event);
        };
    });
    // the on-screen keyboard's touches never reach this app: its text does
    observe(UITextFieldTextDidChangeNotification, ^{ input(); });
    observe(UITextViewTextDidChangeNotification, ^{ input(); });

    observe(UIApplicationWillResignActiveNotification, ^{
        inactive = YES;
        touchesDown = NO;
        update();
        retime();
    });
    observe(UIApplicationDidEnterBackgroundNotification, ^{
        background = YES;
        update();
    });
    observe(UIApplicationWillEnterForegroundNotification, ^{
        background = NO;
        update();
    });
    BTTWhenActive(^{
        inactive = background = idle = NO;
        lastInput = CACurrentMediaTime();
        screenMaximum = UIScreen.mainScreen.maximumFramesPerSecond ?: 60;
        watchDevices();
        refresh();
    });
    for (NSNotificationName name in @[GCKeyboardDidConnectNotification, GCMouseDidConnectNotification,
                                      GCMouseDidBecomeCurrentNotification, GCControllerDidConnectNotification]) {
        // after the game's own connect handler has run
        observe(name, ^{ dispatch_async(dispatch_get_main_queue(), ^{ watchDevices(); }); });
    }
    observe(NSProcessInfoThermalStateDidChangeNotification, ^{ refresh(); });
    observe(NSProcessInfoPowerStateDidChangeNotification, ^{ refresh(); });
    refresh(); // also reads thermalState once, which starts its notifications
}
