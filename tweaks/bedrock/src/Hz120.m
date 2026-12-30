// 120 Hz and frame pacing: every display link (and MTKView / GLKViewController) asks for the chosen
// rate. AGPL-3.0.
//
// "frameRate": "max" (default, the screen's maximum: iOS can't go past it), "120", "90", "60", or
// "stable90" / "stable60", which lock the rate so a warm ProMotion screen stops hopping between rates.
// ProMotion has no 90 Hz step, so iOS rounds 90 to a rate it has (usually 80).
// "hotFrameRate": rate to drop to while the thermal state is serious or critical (0 = don't).
// iPhone also needs CADisableMinimumFrameDurationOnPhone in the *host's* Info.plist; LiveContainer and
// Blockintouch both have it. Low Power Mode and thermal limits still apply: iOS enforces those.
#import <QuartzCore/QuartzCore.h>
#import "BTCommon.h"

static NSInteger pace, hotPace; // 0: the screen's maximum / no drop when hot
static BOOL stable;
static __thread BOOL applying;
static IMP origSetRange;
static NSHashTable<CADisplayLink *> *links; // weak, to re-pace when the iPad heats up or cools down

static BOOL isHot(void) {
    return hotPace > 0 && NSProcessInfo.processInfo.thermalState >= NSProcessInfoThermalStateSerious;
}

/// The rate to ask for, or 0 to leave the game's own choice (a 60 Hz screen with no cap).
static NSInteger targetFPS(void) {
    NSInteger screen = UIScreen.mainScreen.maximumFramesPerSecond;
    NSInteger cap = pace;
    if (isHot() && (cap <= 0 || hotPace < cap)) cap = hotPace;
    // BatterySaver wins: unless the rate here is lower still, the game's own requests pass through to it.
    NSInteger saver = BTTFrameCap();
    if (saver > 0 && (cap <= 0 || cap >= saver)) return 0;
    if (cap > 0 && (screen <= 0 || cap < screen)) return cap;
    return screen > 60 ? screen : 0;
}

static CAFrameRateRange rangeFor(NSInteger fps) {
    NSInteger low = (stable || isHot()) ? fps : MIN(fps >= 80 ? 80 : 30, fps);
    return CAFrameRateRangeMake(low, fps, fps);
}

static void setRange(CADisplayLink *link, CAFrameRateRange range) {
    BOOL was = applying;
    applying = YES;
    ((void (*)(id, SEL, CAFrameRateRange))origSetRange)(link, @selector(setPreferredFrameRateRange:), range);
    applying = was;
}

static void applyToLink(CADisplayLink *link) {
    NSInteger fps = targetFPS();
    if (link && fps) setRange(link, rangeFor(fps));
}

static void track(CADisplayLink *link) {
    if (!link) return;
    @synchronized (links) { [links addObject:link]; }
    applyToLink(link);
}

static void forceFramesPerSecond(const char *className) {
    SEL sel = NSSelectorFromString(@"setPreferredFramesPerSecond:");
    BTTHook(objc_getClass(className), sel, ^id(IMP original) {
        return ^(id view, NSInteger fps) { ((void (*)(id, SEL, NSInteger))original)(view, sel, targetFPS() ?: fps); };
    });
}

// Called from the constructor: the game makes its display link while it launches. Only runtime calls
// here; UIKit isn't touched until a hook runs, which is after UIApplication exists.
void BTTInstallHz120(void) {
    if (!BTTBool(@"hz120", YES) || !BTTClaim("hz120")) return;
    NSString *rate = BTTString(@"frameRate", @"max");
    stable = [rate hasPrefix:@"stable"];
    pace = MAX(0, [stable ? [rate substringFromIndex:6] : rate integerValue]); // "max" reads as 0
    hotPace = MAX(0, BTTInteger(@"hotFrameRate", 0));
    links = [NSHashTable weakObjectsHashTable];
    Class link = objc_getClass("CADisplayLink");

    BOOL hooked = BTTHook(link, @selector(setPreferredFrameRateRange:), ^id(IMP original) {
        origSetRange = original;
        return ^(CADisplayLink *me, CAFrameRateRange range) {
            NSInteger fps = applying ? 0 : targetFPS();
            setRange(me, fps ? rangeFor(fps) : range);
        };
    });
    if (!hooked) return;
    BTTHook(link, @selector(setPreferredFramesPerSecond:), ^id(IMP original) {
        return ^(CADisplayLink *me, NSInteger fps) {
            if (!applying && targetFPS()) applyToLink(me);
            else ((void (*)(id, SEL, NSInteger))original)(me, @selector(setPreferredFramesPerSecond:), fps);
        };
    });
    SEL interval = NSSelectorFromString(@"setFrameInterval:"); // what old builds used
    BTTHook(link, interval, ^id(IMP original) {
        return ^(CADisplayLink *me, NSInteger value) {
            BOOL force = !applying && targetFPS();
            ((void (*)(id, SEL, NSInteger))original)(me, interval, force ? 1 : value);
            if (force) applyToLink(me);
        };
    });

    // new links start at the maximum even if the game never sets a rate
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

    forceFramesPerSecond("MTKView");
    forceFramesPerSecond("GLKViewController");
    if (hotPace > 0) {
        [NSNotificationCenter.defaultCenter addObserverForName:NSProcessInfoThermalStateDidChangeNotification object:nil
                                                         queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
            NSInteger fps = targetFPS() ?: UIScreen.mainScreen.maximumFramesPerSecond;
            if (fps <= 0 || (BTTFrameCap() > 0 && !targetFPS())) return;
            NSArray<CADisplayLink *> *all;
            @synchronized (links) { all = links.allObjects; }
            for (CADisplayLink *each in all) setRange(each, rangeFor(fps));
        }];
        (void)NSProcessInfo.processInfo.thermalState; // starts the notifications
    }
    BTTLog(@"120 Hz: on (frameRate %@, hotFrameRate %ld)", rate, (long)hotPace);
}
