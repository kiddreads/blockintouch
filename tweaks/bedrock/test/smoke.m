// Smoke test for the tweaks, on an arm64 Mac (Mac Catalyst). Built as a program named "minecraftpe" so
// the dylibs' app check passes, with a throwaway home folder for their settings. It loads the dylib(s)
// given as arguments and checks what can be checked without the game: hooks, settings, the
// synthetic touches, the auto tap's speed limit. It can't show how Minecraft itself responds.
#import <AVFoundation/AVFoundation.h>
#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIKit.h>
#include <dlfcn.h>
#include <execinfo.h>
#include <signal.h>
#include <unistd.h>
#import <objc/runtime.h>

static int failures;

/// A crash prints where it happened, so a CI log is enough to find it.
static void crashed(int number) {
    void *frames[24];
    int count = backtrace(frames, 24);
    printf("FAIL  crashed with signal %d\n", number);
    backtrace_symbols_fd(frames, count, STDOUT_FILENO);
    _exit(2);
}

static void catchCrashes(void) {
    static char memory[1 << 16]; // its own stack, so a stack overflow can still report
    stack_t stack = {.ss_sp = memory, .ss_size = sizeof(memory)};
    sigaltstack(&stack, NULL);
    struct sigaction action = {.sa_handler = crashed, .sa_flags = SA_ONSTACK};
    for (int number = 0; number < 3; number++) {
        sigaction((int[]){SIGSEGV, SIGBUS, SIGABRT}[number], &action, NULL);
    }
}
#define CHECK(condition, ...) do { BOOL ok = (condition); if (!ok) failures++; \
    printf("%s %s\n", ok ? "  ok " : "FAIL ", [NSString stringWithFormat:__VA_ARGS__].UTF8String); } while (0)

/// Stands in for the game's view: records the touches it gets.
@interface GameView : UIView
@property (nonatomic) NSMutableArray<NSNumber *> *began, *ended;
@property (nonatomic) CGPoint lastPoint;
@end
@implementation GameView
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [self.began addObject:@(CACurrentMediaTime())];
    self.lastPoint = [touches.anyObject locationInView:self];
}
- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [self.ended addObject:@(CACurrentMediaTime())];
}
@end

@interface Link : NSObject
@end
@implementation Link
- (void)tick:(CADisplayLink *)link {}
@end

static void spin(NSTimeInterval seconds) {
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while (until.timeIntervalSinceNow > 0) {
        [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
}

static UIView *viewOfClass(UIView *root, NSString *prefix) {
    for (UIView *view in root.subviews) {
        if ([NSStringFromClass(view.class) hasPrefix:prefix]) return view;
    }
    return nil;
}

static void post(NSNotificationName name) {
    [NSNotificationCenter.defaultCenter postNotificationName:name object:nil];
    spin(0.1);
}

/// Seconds a render thread takes to ask for `count` drawables.
static double drawables(int count) {
    __block double took = 0;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [NSThread detachNewThreadWithBlock:^{
        CAMetalLayer *layer = [CAMetalLayer layer];
        CFTimeInterval start = CACurrentMediaTime();
        for (int i = 0; i < count; i++) {
            @autoreleasepool { (void)[layer nextDrawable]; }
        }
        took = CACurrentMediaTime() - start;
        dispatch_semaphore_signal(done);
    }];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    return took;
}

/// The battery saver beside Hz120, with a 2 s idle time.
static void batterySaver(void) {
    Link *target = [Link new];
    post(UIApplicationDidBecomeActiveNotification);
    CADisplayLink *link = [CADisplayLink displayLinkWithTarget:target selector:@selector(tick:)];
    CHECK(link.preferredFrameRateRange.preferred == 60, @"a new link is held to 60 (%g)", link.preferredFrameRateRange.preferred);
    link.preferredFramesPerSecond = 120;
    CHECK(link.preferredFrameRateRange.preferred == 60, @"the game can't raise it past Hz120 or itself (%g)",
          link.preferredFrameRateRange.preferred);
    spin(3.5);
    CHECK(link.preferredFrameRateRange.preferred == 30, @"30 after 2 s without input (%g)", link.preferredFrameRateRange.preferred);
    post(UITextFieldTextDidChangeNotification);
    CHECK(link.preferredFrameRateRange.preferred == 60, @"input restores 60 at once (%g)", link.preferredFrameRateRange.preferred);
    post(UIApplicationWillResignActiveNotification);
    CHECK(link.preferredFrameRateRange.preferred == 30, @"30 when not in front (%g)", link.preferredFrameRateRange.preferred);
    double slow = drawables(16);
    CHECK(slow > 0.4, @"a render thread is paced to 30 (15 frames in %.2f s)", slow);
    post(UIApplicationDidEnterBackgroundNotification);
    CHECK(link.preferredFrameRateRange.preferred == 10, @"10 in the background (%g)", link.preferredFrameRateRange.preferred);
    post(UIApplicationWillEnterForegroundNotification);
    post(UIApplicationDidBecomeActiveNotification);
    CHECK(link.preferredFrameRateRange.preferred == 60, @"and 60 again in front (%g)", link.preferredFrameRateRange.preferred);
    [link invalidate];
}

int main(int argc, char **argv) {
    setvbuf(stdout, NULL, _IONBF, 0);
    catchCrashes();
    @autoreleasepool {
        BOOL saverOnly = getenv("BT_SMOKE_SAVER") != NULL;
        for (int i = 1; i < argc; i++) {
            void *handle = dlopen(argv[i], RTLD_NOW | RTLD_GLOBAL);
            CHECK(handle != NULL, @"loads %s %s", strrchr(argv[i], '/') + 1, handle ? "" : dlerror());
        }
        if (saverOnly) {
            batterySaver();
            printf(failures ? "%d FAILED\n" : "all passed\n", failures);
            return failures ? 1 : 0;
        }
        NSString *log = [NSString stringWithContentsOfFile:
            [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/BedrockTweaks.log"]
                                                  encoding:NSUTF8StringEncoding error:nil] ?: @"";
        for (NSString *expected in @[@"120 Hz: on", @"No dimming: on", @"Full screen: on", @"Input: on",
                                     @"Audio: on", @"Thermal: on", @"Share worlds: on", @"Performance: render scale 75%",
                                     @"Controls: on", @"HUD: on", @"PvP widgets: on", @"Touch: low latency on",
                                     @"Battery saver: on"]) {
            CHECK([log containsString:expected], @"log says \"%@\"", expected);
        }

        // frame pacing (the plist asks for stable30, below any screen)
        CADisplayLink *link = [CADisplayLink displayLinkWithTarget:[Link new] selector:@selector(tick:)];
        CAFrameRateRange range = link.preferredFrameRateRange;
        CHECK(range.preferred == 30 && range.minimum == 30, @"new display link is locked at 30 (%g..%g, %g)",
              range.minimum, range.maximum, range.preferred);
        link.preferredFramesPerSecond = 120;
        CHECK(link.preferredFrameRateRange.preferred == 30, @"the game can't raise it");
        [link invalidate];

        // audio: a category that stops music becomes one that mixes
        NSError *error = nil;
        [AVAudioSession.sharedInstance setCategory:AVAudioSessionCategorySoloAmbient error:&error];
        CHECK([AVAudioSession.sharedInstance.category isEqualToString:AVAudioSessionCategoryAmbient],
              @"solo ambient becomes ambient (%@)", AVAudioSession.sharedInstance.category);
        [AVAudioSession.sharedInstance setCategory:AVAudioSessionCategoryPlayback error:&error];
        CHECK(AVAudioSession.sharedInstance.categoryOptions & AVAudioSessionCategoryOptionMixWithOthers,
              @"playback mixes with others");

        // a window like the game's
        UIWindow *window = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 800, 600)];
        UIViewController *root = [UIViewController new];
        GameView *game = [[GameView alloc] initWithFrame:window.bounds];
        game.began = [NSMutableArray array];
        game.ended = [NSMutableArray array];
        root.view = game;
        window.rootViewController = root;
        window.hidden = NO;
        if (game.superview != window) [window addSubview:game];

        CHECK(root.prefersStatusBarHidden && root.prefersHomeIndicatorAutoHidden
              && root.preferredScreenEdgesDeferringSystemGestures == UIRectEdgeAll, @"full screen overrides apply");

        // render scale
        CAMetalLayer *metal = [CAMetalLayer layer];
        metal.bounds = CGRectMake(0, 0, 400, 300);
        CGFloat limit = UIScreen.mainScreen.nativeScale * 0.75;
        metal.drawableSize = CGSizeMake(4000, 3000);
        CHECK(fabs(metal.drawableSize.width - 400 * limit) <= 1, @"drawable is held to 75%% (%g, limit %g)",
              metal.drawableSize.width, 400 * limit);
        metal.drawableSize = metal.drawableSize;
        CHECK(fabs(metal.drawableSize.width - 400 * limit) <= 1, @"and setting it again doesn't shrink it further");

        // the overlay
        [NSNotificationCenter.defaultCenter postNotificationName:UIWindowDidBecomeKeyNotification object:window];
        spin(0.3);
        UIView *overlay = viewOfClass(window, @"BTTOverlay");
        CHECK(overlay != nil, @"the controls overlay is on the window");
        // the game window becoming key again after another one must not add a second edit gesture
        NSUInteger gestures = window.gestureRecognizers.count;
        [overlay removeFromSuperview];
        [NSNotificationCenter.defaultCenter postNotificationName:UIWindowDidBecomeKeyNotification object:window];
        spin(0.3);
        CHECK(overlay.superview == window && window.gestureRecognizers.count == gestures,
              @"reattaching adds no second gesture (%lu)", (unsigned long)window.gestureRecognizers.count);
        CHECK([window hitTest:CGPointMake(400, 300) withEvent:nil] == game, @"touches that miss a button reach the game");
        NSMutableDictionary<NSString *, UIButton *> *buttons = [NSMutableDictionary dictionary];
        for (UIView *view in overlay.subviews) {
            if ([view isKindOfClass:UIButton.class]) buttons[[(UIButton *)view titleForState:UIControlStateNormal] ?: @"?"] = (UIButton *)view;
        }
        CHECK(buttons[@"Sneak"] && buttons[@"Inv"] && buttons[@"AFK"], @"buttons: %@",
              [buttons.allKeys componentsJoinedByString:@" "]);

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wundeclared-selector"
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
        // a tap button: began then ended at its target (Inv: 0.66, 0.94)
        [overlay performSelector:@selector(press:) withObject:buttons[@"Inv"]];
        spin(0.2);
        CHECK(game.began.count == 1 && game.ended.count == 1, @"tap button: one touch down and up (%lu, %lu)",
              (unsigned long)game.began.count, (unsigned long)game.ended.count);
        CHECK(fabs(game.lastPoint.x - 528) < 1 && fabs(game.lastPoint.y - 564) < 1, @"at the target (%g, %g)",
              game.lastPoint.x, game.lastPoint.y);
        // a toggle: down on the first press, up on the second
        [overlay performSelector:@selector(press:) withObject:buttons[@"Sneak"]];
        spin(0.2);
        CHECK(game.began.count == 2 && game.ended.count == 1, @"toggle holds");
        [overlay performSelector:@selector(press:) withObject:buttons[@"Sneak"]];
        CHECK(game.ended.count == 2, @"and lets go on the second press");

        // auto tap: asked for 50 a second, gets at most 6
        [game.began removeAllObjects];
        [game.ended removeAllObjects];
        [overlay performSelector:@selector(toggleAuto:) withObject:buttons[@"AFK"]];
        spin(3);
        NSUInteger count = game.began.count;
        double shortest = 10;
        for (NSUInteger i = 1; i < count; i++) {
            shortest = MIN(shortest, game.began[i].doubleValue - game.began[i - 1].doubleValue);
        }
        CHECK(count >= 12 && count <= 18, @"auto tap made %lu taps in 3 s", (unsigned long)count);
        CHECK(shortest > 0.15, @"never closer than 1/6 s (shortest %.3f)", shortest);
        CHECK(fabs(game.lastPoint.x - 400) < 1 && fabs(game.lastPoint.y - 300) < 1, @"at the screen centre");
        [NSNotificationCenter.defaultCenter postNotificationName:UIApplicationWillResignActiveNotification object:nil];
        spin(0.2);
        NSUInteger after = game.began.count;
        spin(1);
        CHECK(game.began.count == after, @"stops when the app leaves the foreground");
        CHECK(game.ended.count == game.began.count, @"every touch was released (%lu of %lu)",
              (unsigned long)game.ended.count, (unsigned long)game.began.count);
#pragma clang diagnostic pop

        printf(failures ? "%d FAILED\n" : "all passed\n", failures);
        return failures ? 1 : 0;
    }
}
