// Touch delivery test on an arm64 Mac (Mac Catalyst): a real UIApplication standing in for the game, so
// the taps go the way they do on a device. The "game" reads touches in its view controller, has a tap
// recognizer, and its window counts events. Built as "minecraftpe" inside an .app; the tweaks to load
// are the arguments. Shows a small window for a few seconds.
#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#import "../src/BTCommon.h"

void BTTLog(NSString *format, ...) { // for Touch.m, which the test also uses to play the player's finger
}

static int failures;
#define CHECK(condition, ...) do { BOOL ok = (condition); if (!ok) failures++; \
    printf("%s %s\n", ok ? "  ok " : "FAIL ", [NSString stringWithFormat:__VA_ARGS__].UTF8String); } while (0)

static NSMutableArray<NSNumber *> *began, *ended;
static CGPoint lastPoint;
static NSUInteger recognized, windowSaw;
static NSMutableSet<NSValue *> *down;
static NSMutableArray<NSValue *> *points;

@interface Game : UIViewController
@end
@implementation Game
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    for (UITouch *touch in touches) {
        [began addObject:@(CACurrentMediaTime())];
        [down addObject:[NSValue valueWithNonretainedObject:touch]];
        lastPoint = [touch locationInView:self.view];
        [points addObject:[NSValue valueWithCGPoint:lastPoint]];
    }
}
- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    for (UITouch *touch in touches) {
        [ended addObject:@(CACurrentMediaTime())];
        [down removeObject:[NSValue valueWithNonretainedObject:touch]];
    }
}
- (void)tapped:(UITapGestureRecognizer *)tap { recognized++; }
@end

@interface GameWindow : UIWindow
@end
@implementation GameWindow
- (void)sendEvent:(UIEvent *)event {
    if (event.type == UIEventTypeTouches) windowSaw++;
    [super sendEvent:event];
}
@end

/// The dylib reads its settings file once; drive its own menu action instead.
static void BTTSetSetting_test(UIView *overlay, NSString *target) {
    ((void (*)(id, SEL, NSString *))objc_msgSend)(overlay, NSSelectorFromString(@"setAutoTarget:"), target);
}

static void after(double seconds, dispatch_block_t block) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), block);
}

@interface Delegate : UIResponder <UIApplicationDelegate>
@end
@implementation Delegate {
    GameWindow *_window;
}

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)options {
    _window = [[GameWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    Game *game = [Game new];
    _window.rootViewController = game;
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:game action:@selector(tapped:)];
    tap.cancelsTouchesInView = NO;
    tap.delaysTouchesEnded = NO;
    [game.view addGestureRecognizer:tap];
    [_window makeKeyAndVisible];
    after(1.5, ^{ [self run]; });
    return YES;
}

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wundeclared-selector"
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
- (void)run {
    UIWindow *window = _window;
    UIView *overlay = nil;
    for (UIView *view in window.subviews) {
        if ([NSStringFromClass(view.class) hasPrefix:@"BTTOverlay"]) overlay = view;
    }
    CHECK(overlay != nil, @"the overlay attached by itself (app state %ld)", (long)UIApplication.sharedApplication.applicationState);
    UIButton *afk = nil, *sprint = nil;
    for (UIView *view in overlay.subviews) {
        if (![view isKindOfClass:UIButton.class]) continue;
        NSString *title = [(UIButton *)view titleForState:UIControlStateNormal];
        if ([title isEqualToString:@"AFK"]) afk = (UIButton *)view;
        if ([title isEqualToString:@"Sprint"]) sprint = (UIButton *)view;
    }
    if (!afk || !sprint) {
        CHECK(NO, @"the AFK and Sprint buttons exist");
        exit(1);
    }
    CGSize size = window.bounds.size;
    [overlay performSelector:@selector(toggleAuto:) withObject:afk];
    after(3, ^{
        [overlay performSelector:@selector(toggleAuto:) withObject:afk];
        after(0.3, ^{
            NSUInteger count = began.count;
            double shortest = 10, shortestHold = 10, longestHold = 0;
            for (NSUInteger i = 0; i < count; i++) {
                if (i) shortest = MIN(shortest, began[i].doubleValue - began[i - 1].doubleValue);
                if (i < ended.count) {
                    double held = ended[i].doubleValue - began[i].doubleValue;
                    shortestHold = MIN(shortestHold, held);
                    longestHold = MAX(longestHold, held);
                }
            }
            CHECK(count >= 12 && count <= 18, @"asked for 50 a second: %lu taps in 3 s", (unsigned long)count);
            CHECK(ended.count == count && !down.count, @"every touch was lifted (%lu of %lu)", (unsigned long)ended.count, (unsigned long)count);
            CHECK(shortest > 0.15, @"never closer than 1/6 s (shortest %.3f)", shortest);
            CHECK(shortestHold > 0.025 && longestHold < 0.12, @"held %.0f to %.0f ms", shortestHold * 1000, longestHold * 1000);
            CHECK(fabs(lastPoint.x - size.width / 2) < 1 && fabs(lastPoint.y - size.height / 2) < 1, @"at the screen centre");
            CHECK(windowSaw >= count * 2, @"each went through UIApplication to the window (%lu events)", (unsigned long)windowSaw);
            CHECK(recognized >= count / 2, @"gesture recognizers see them (%lu recognized)", (unsigned long)recognized);
            [self holdAndPick:overlay sprint:sprint afk:afk];
        });
    });
}

- (void)holdAndPick:(UIView *)overlay sprint:(UIButton *)sprint afk:(UIButton *)afk {
    UIWindow *window = _window;
    [began removeAllObjects];
    [ended removeAllObjects];
    [overlay performSelector:@selector(press:) withObject:sprint]; // a lock: stays down
    after(0.2, ^{
        CHECK(began.count == 1 && ended.count == 0, @"a locked button holds its touch");
        [overlay performSelector:@selector(toggleAuto:) withObject:afk];
        after(1.1, ^{
            [overlay performSelector:@selector(toggleAuto:) withObject:afk];
            after(0.3, ^{
                CHECK(down.count == 1 && began.count == ended.count + 1, @"tapping doesn't disturb the held one (%lu down, %lu up)",
                      (unsigned long)began.count, (unsigned long)ended.count);
                [overlay performSelector:@selector(press:) withObject:sprint];
                CHECK(down.count == 0, @"and it lifts on the next press");
                [self pick:overlay afk:afk window:window];
            });
        });
    });
}

- (void)pick:(UIView *)overlay afk:(UIButton *)afk window:(UIWindow *)window {
    NSArray *buttons = object_getIvar(overlay, class_getInstanceVariable(overlay.class, "buttons"));
    NSDictionary *item = nil;
    for (NSDictionary *each in buttons) if ([each[@"kind"] isEqualToString:@"autotap"]) item = each;
    [overlay performSelector:@selector(pickTapPointFor:) withObject:item];
    CGPoint point = CGPointMake(window.bounds.size.width * 0.25, window.bounds.size.height * 0.75);
    UIView *hit = [window hitTest:point withEvent:nil];
    CHECK(hit == overlay, @"while choosing, the next tap goes to the chooser");
    [began removeAllObjects];
    UITouch *finger = BTTTouchBegin(window, point, hit);
    after(0.05, ^{
        BTTTouchEnd(finger);
        after(0.2, ^{
            CHECK(fabs([item[@"tx"] doubleValue] - 0.25) < 0.01 && fabs([item[@"ty"] doubleValue] - 0.75) < 0.01,
                  @"the tap point is saved (%@, %@)", item[@"tx"], item[@"ty"]);
            CHECK(began.count == 0 && [window hitTest:point withEvent:nil] != overlay, @"the game didn't get the choosing tap");
            [overlay performSelector:@selector(toggleAuto:) withObject:afk];
            after(0.7, ^{
                [overlay performSelector:@selector(toggleAuto:) withObject:afk];
                after(0.2, ^{
                    CHECK(began.count && fabs(lastPoint.x - point.x) < 1 && fabs(lastPoint.y - point.y) < 1,
                          @"taps land at the chosen point (%g, %g)", lastPoint.x, lastPoint.y);
                    NSString *log = [NSString stringWithContentsOfFile:[NSHomeDirectory()
                        stringByAppendingPathComponent:@"Documents/BedrockTweaks.log"] encoding:NSUTF8StringEncoding error:nil];
                    CHECK([log containsString:@"sent as a system event"], @"the log says how taps are sent");
                    [self follow:overlay afk:afk];
                });
            });
        });
    });
}
// MARK: Follow finger (the default target). The player's fingers are made here.

static UITouch *finger(UIWindow *window, CGPoint point) {
    return BTTTouchBegin(window, point, [window hitTest:point withEvent:nil]);
}

static NSUInteger tapsNear(CGPoint point, NSUInteger from) {
    NSUInteger count = 0;
    for (NSUInteger i = from; i < points.count; i++) {
        CGPoint each = points[i].CGPointValue;
        if (fabs(each.x - point.x) < 1 && fabs(each.y - point.y) < 1) count++;
    }
    return count;
}

- (void)follow:(UIView *)overlay afk:(UIButton *)afk {
    UIWindow *window = _window;
    CGSize size = window.bounds.size;
    CGPoint one = CGPointMake(size.width * 0.7, size.height * 0.3), two = CGPointMake(size.width * 0.8, size.height * 0.8);
    CGPoint walk = CGPointMake(size.width * 0.15, size.height * 0.8);
    BTTSetSetting_test(overlay, @"follow");
    // pass-through (the default): the held finger still reaches the game, so the view keeps turning
    [overlay performSelector:NSSelectorFromString(@"setPassThrough:") withObject:@YES];
    [overlay performSelector:@selector(toggleAuto:) withObject:afk];
    CHECK([window hitTest:one withEvent:nil] != overlay, @"pass-through: the held finger still reaches the game");
    [overlay performSelector:@selector(toggleAuto:) withObject:afk];
    // the rest checks the clicks with the overlay taking the fingers (the test's fingers are its own events)
    [overlay performSelector:NSSelectorFromString(@"setPassThrough:") withObject:@NO];
    [began removeAllObjects];
    [ended removeAllObjects];
    [points removeAllObjects];
    CHECK([window hitTest:one withEvent:nil] != overlay, @"off: touches reach the game");
    [overlay performSelector:@selector(toggleAuto:) withObject:afk];
    CHECK([window hitTest:one withEvent:nil] == overlay, @"on: a finger is taken for the target");
    CHECK([window hitTest:walk withEvent:nil] != overlay, @"the joystick corner still walks");
    CHECK(overlay.multipleTouchEnabled, @"several fingers at once reach it");
    CHECK([window hitTest:CGPointMake(size.width * 0.32, size.height * 0.95) withEvent:nil] == overlay
          && [window hitTest:CGPointMake(size.width * 0.9, size.height * 0.9) withEvent:nil] == overlay,
          @"the hotbar and Minecraft's buttons count too");
    CHECK([window hitTest:afk.center withEvent:nil] == afk, @"the AFK button still works");
    after(1, ^{
        CHECK(began.count == 0, @"no finger, no clicks (%lu)", (unsigned long)began.count);
        NSTimeInterval touched = CACurrentMediaTime();
        UITouch *first = finger(window, one);
        after(1.2, ^{
            NSUInteger count = began.count;
            CHECK(count >= 5 && count <= 8 && tapsNear(one, 0) == count, @"held: %lu clicks, all under the finger", (unsigned long)count);
            CHECK(count && began[0].doubleValue - touched < 0.1, @"the first at once");
            UITouch *second = finger(window, two);
            after(0.8, ^{
                NSUInteger atSecond = points.count;
                CHECK(tapsNear(two, count) >= 3 && tapsNear(one, count + 1) == 0, @"the newest finger wins (%lu)",
                      (unsigned long)tapsNear(two, count));
                BTTTouchEnd(second);
                after(0.6, ^{
                    CHECK(tapsNear(one, atSecond) >= 2, @"and lifting it returns to the older one");
                    BTTTouchEnd(first);
                    after(0.2, ^{
                        NSUInteger lifted = began.count;
                        after(0.6, ^{
                            CHECK(began.count == lifted && !down.count, @"all fingers up: clicks stop, nothing stays down");
                            [self quick:overlay afk:afk at:one];
                        });
                    });
                });
            });
        });
    });
}

/// Quick taps of the player's, far faster than allowed, each become at most one click.
- (void)quick:(UIView *)overlay afk:(UIButton *)afk at:(CGPoint)point {
    UIWindow *window = _window;
    NSUInteger before = began.count;
    UITouch *once = finger(window, point);
    after(0.02, ^{ BTTTouchEnd(once); });
    after(0.5, ^{
        CHECK(began.count == before + 1, @"one quick tap is one click (%lu)", (unsigned long)(began.count - before));
        for (int i = 0; i < 20; i++) {
            after(0.05 * i, ^{
                UITouch *each = finger(window, point);
                after(0.02, ^{ BTTTouchEnd(each); });
            });
        }
        after(1.4, ^{
            double shortest = 10;
            for (NSUInteger i = 1; i < began.count; i++) shortest = MIN(shortest, began[i].doubleValue - began[i - 1].doubleValue);
            NSUInteger burst = began.count - before - 1;
            CHECK(burst >= 4 && burst <= 7 && shortest > 0.15, @"20 quick taps in 1 s: %lu clicks, never closer than %.3f s",
                  (unsigned long)burst, shortest);
            [overlay performSelector:@selector(toggleAuto:) withObject:afk];
            CHECK([window hitTest:point withEvent:nil] != overlay, @"off again: fingers reach the game");
            printf(failures ? "%d FAILED\n" : "all passed\n", failures);
            exit(failures ? 1 : 0);
        });
    });
}
#pragma clang diagnostic pop

@end

int main(int argc, char **argv) {
    setvbuf(stdout, NULL, _IONBF, 0);
    @autoreleasepool {
        began = [NSMutableArray array];
        ended = [NSMutableArray array];
        down = [NSMutableSet set];
        points = [NSMutableArray array];
        for (int i = 1; i < argc; i++) {
            if (!dlopen(argv[i], RTLD_NOW | RTLD_GLOBAL)) printf("FAIL  loads %s: %s\n", argv[i], dlerror()), exit(1);
        }
        printf("started\n");
        after(30, ^{ printf("FAIL  timed out\n"); exit(1); });
        return UIApplicationMain(1, argv, nil, NSStringFromClass(Delegate.class));
    }
}
