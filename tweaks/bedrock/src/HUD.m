// Diagnostics HUD: FPS, memory and thermal state, refreshed once a second. AGPL-3.0.
// iOS has no way to ask for another view's frame rate, so while the HUD is on (and only then) each
// presented frame adds one to a counter. Everything else happens on the 1 s timer.
#import <QuartzCore/QuartzCore.h>
#import <mach/mach.h>
#import <os/proc.h>
#include <stdatomic.h>
#import "BTCommon.h"

static _Atomic uint32_t frames;
static UILabel *label;
static NSTimer *timer;
static CFTimeInterval lastSample;

static double footprintMB(void) {
    task_vm_info_data_t info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) != KERN_SUCCESS) return 0;
    return info.phys_footprint / 1048576.0;
}

static void sample(void) {
    CFTimeInterval now = CACurrentMediaTime();
    uint32_t count = atomic_exchange_explicit(&frames, 0, memory_order_relaxed);
    CFTimeInterval elapsed = now - lastSample;
    lastSample = now;
    UIWindow *window = BTTGameWindow();
    if (!window) return;
    if (!label) {
        label = [UILabel new];
        label.userInteractionEnabled = NO;
        label.font = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightMedium];
        label.textColor = UIColor.whiteColor;
        label.backgroundColor = [UIColor colorWithWhite:0 alpha:0.55];
        label.textAlignment = NSTextAlignmentCenter;
        label.layer.cornerRadius = 6;
        label.layer.masksToBounds = YES;
    }
    if (label.superview != window) [window addSubview:label];
    else if (window.subviews.lastObject != label) [window bringSubviewToFront:label];
    static const char *const heat[] = {"nominal", "fair", "serious", "critical"};
    NSInteger thermal = NSProcessInfo.processInfo.thermalState;
    NSString *memory = [NSString stringWithFormat:@"%.0f MB", footprintMB()];
#if !TARGET_OS_MACCATALYST
    memory = [memory stringByAppendingFormat:@" (%.0f free)", os_proc_available_memory() / 1048576.0];
#endif
    label.text = [NSString stringWithFormat:@"%.0f FPS · %@ · %s", elapsed > 0 ? count / elapsed : 0, memory,
                  thermal >= 0 && thermal < 4 ? heat[thermal] : "?"];
    CGSize size = [label sizeThatFits:CGSizeMake(400, 40)];
    UIEdgeInsets safe = window.safeAreaInsets;
    label.frame = CGRectMake(safe.left + 8, safe.top + 4, size.width + 12, size.height + 4);
}

static void start(void) {
    if (timer) return;
    atomic_store(&frames, 0);
    lastSample = CACurrentMediaTime();
    timer = [NSTimer timerWithTimeInterval:1 repeats:YES block:^(NSTimer *t) { sample(); }];
    timer.tolerance = 0.2;
    [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
}

void BTTInstallHUD(BOOL onByDefault) {
    if (!BTTBool(@"hud", onByDefault) || !BTTClaim("hud")) return;
    Class metal = CAMetalLayer.class;
    SEL next = @selector(nextDrawable);
    __block IMP origNext = NULL;
    origNext = BTTReplace(metal, next, ^id(id layer) {
        atomic_fetch_add_explicit(&frames, 1, memory_order_relaxed);
        return ((id (*)(id, SEL))origNext)(layer, next);
    });
    Class gl = NSClassFromString(@"EAGLContext"); // old builds that still draw with OpenGL ES
    SEL present = NSSelectorFromString(@"presentRenderbuffer:");
    __block IMP origPresent = NULL;
    if (gl) {
        origPresent = BTTReplace(gl, present, ^BOOL(id context, NSUInteger target) {
            atomic_fetch_add_explicit(&frames, 1, memory_order_relaxed);
            return ((BOOL (*)(id, SEL, NSUInteger))origPresent)(context, present, target);
        });
    }
    BTTWhenActive(^{ start(); });
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil
                                                     queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
        [timer invalidate];
        timer = nil;
    }];
    BTTLog(@"HUD: on");
}
