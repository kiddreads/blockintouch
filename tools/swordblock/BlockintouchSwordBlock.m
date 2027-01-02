// Blockintouch's sword-block button for Minecraft 1.8.9 and older, built into both Java cores
// (Classic Java and Geode). The agent (tools/swordblock/java) says when the held item blocks; the
// button appears by the attack button and holds the right mouse button, as a mouse would.
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

#import "BITTouch.h"
#import "LauncherPreferences.h"
#import "SurfaceViewController.h"
#import "UIKit+hook.h"
#import "customcontrols/ControlButton.h"
#import "customcontrols/ControlLayout.h"
#include "environ.h"
#include "glfw_keycodes.h"
#include "utils.h"

static void BlockintouchSwordRefresh(void);

@interface BlockintouchSwordButton : UIButton
@property(nonatomic) BOOL holding, forwarding, passesThrough;
@property(nonatomic, strong) UIColor *restingColor;
@end

static BlockintouchSwordButton *swordButton;
static CADisplayLink *swordWatch;
static NSArray *swordPlacedFor;
static int swordSlot = -1;

static SurfaceViewController *BlockintouchGame(void) {
    UIViewController *root = UIWindow.mainWindow.rootViewController;
    return [root isKindOfClass:SurfaceViewController.class] ? (SurfaceViewController *)root : nil;
}

// properties the game's view controller keeps to itself
static BOOL BlockintouchFlag(id object, NSString *name) {
    return [object respondsToSelector:NSSelectorFromString(name)] && [[object valueForKey:name] boolValue];
}

@implementation BlockintouchSwordButton

+ (void)watch:(CADisplayLink *)link {
    BlockintouchSwordRefresh();
}

// the only way the right mouse button is pressed or let go here, so neither is ever sent twice
- (void)setHolding:(BOOL)holding {
    if (_holding == holding) return;
    _holding = holding;
    CallbackBridge_nativeSendMouseButton(GLFW_MOUSE_BUTTON_RIGHT, holding ? 1 : 0, 0);
    self.backgroundColor = holding ? [UIColor colorWithWhite:1 alpha:0.4] : self.restingColor;
}

// raw touches, like the layout's own buttons: a finger that slides off still holds, and can look around
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesBegan:touches withEvent:event];
    SurfaceViewController *game = BlockintouchGame();
    if (BlockintouchFlag(game, @"shouldTriggerHaptic")) {
        [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight] impactOccurred];
    }
    self.holding = YES;
    self.forwarding = self.passesThrough;
    if (self.forwarding) [game touchesBegan:touches withEvent:event];
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesMoved:touches withEvent:event];
    if (self.forwarding) [BlockintouchGame() touchesMoved:touches withEvent:event];
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesEnded:touches withEvent:event];
    self.holding = NO;
    if (self.forwarding) [BlockintouchGame() touchesEnded:touches withEvent:event];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesCancelled:touches withEvent:event];
    self.holding = NO;
    if (self.forwarding) [BlockintouchGame() touchesCancelled:touches withEvent:event];
}

@end

static BlockintouchSwordButton *BlockintouchMakeButton(void) {
    BlockintouchSwordButton *button = [BlockintouchSwordButton buttonWithType:UIButtonTypeSystem];
    button.tintColor = UIColor.whiteColor;
    button.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    button.titleLabel.adjustsFontSizeToFitWidth = YES;
    [button setTitle:@"Block" forState:UIControlStateNormal];
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationWillResignActiveNotification
        object:nil queue:nil usingBlock:^(NSNotification *note) {
            swordButton.holding = NO;
            swordButton.hidden = YES;
        }];
    return button;
}

// The layout's primary mouse button (the largest, if it has several)
static ControlButton *BlockintouchAttackButton(UIView *layout) {
    ControlButton *found = nil;
    for (UIView *view in layout.subviews) {
        if (![view isKindOfClass:ControlButton.class] || view.hidden) continue;
        ControlButton *control = (ControlButton *)view;
        if (![control.properties[@"keycodes"] containsObject:@(SPECIALBTN_MOUSEPRI)]) continue;
        if (!found || control.frame.size.width * control.frame.size.height > found.frame.size.width * found.frame.size.height) {
            found = control;
        }
    }
    return found;
}

static BOOL BlockintouchFree(CGRect spot, CGRect bounds, NSArray<NSValue *> *taken) {
    if (!CGRectContainsRect(bounds, spot)) return NO;
    for (NSValue *other in taken) {
        if (CGRectIntersectsRect(spot, other.CGRectValue)) return NO;
    }
    return YES;
}

// Beside the attack button if there is room, else the nearest spot that covers nothing
static CGRect BlockintouchSpot(CGRect anchor, BOOL hasAnchor, CGRect bounds, NSArray<NSValue *> *taken) {
    CGFloat width = anchor.size.width, height = anchor.size.height, gap = 8;
    CGRect first[] = {
        hasAnchor ? CGRectOffset(anchor, -width - gap, 0) : anchor,
        CGRectOffset(anchor, 0, -height - gap),
        CGRectOffset(anchor, width + gap, 0),
        CGRectOffset(anchor, 0, height + gap),
    };
    for (int i = 0; i < 4; i++) {
        if (BlockintouchFree(first[i], bounds, taken)) return first[i];
    }
    CGRect best = first[0];
    CGFloat nearest = CGFLOAT_MAX;
    for (CGFloat y = CGRectGetMinY(bounds); y + height <= CGRectGetMaxY(bounds); y += 8) {
        for (CGFloat x = CGRectGetMinX(bounds); x + width <= CGRectGetMaxX(bounds); x += 8) {
            CGRect spot = CGRectMake(x, y, width, height);
            CGFloat distance = hypot(CGRectGetMidX(spot) - CGRectGetMidX(anchor), CGRectGetMidY(spot) - CGRectGetMidY(anchor));
            if (distance < nearest && BlockintouchFree(spot, bounds, taken)) {
                best = spot;
                nearest = distance;
            }
        }
    }
    // a layout with no room at all: stay on screen
    best.origin.x = MAX(CGRectGetMinX(bounds), MIN(best.origin.x, CGRectGetMaxX(bounds) - width));
    best.origin.y = MAX(CGRectGetMinY(bounds), MIN(best.origin.y, CGRectGetMaxY(bounds) - height));
    return best;
}

// Places and dresses the button after the attack button, when the layout has changed
static void BlockintouchPlace(SurfaceViewController *game) {
    ControlLayout *layout = game.ctrlView;
    ControlButton *anchor = BlockintouchAttackButton(layout);
    CGRect bounds = layout.bounds;

    NSMutableArray<NSValue *> *taken = [NSMutableArray array];
    for (UIView *view in layout.subviews) {
        // controls only: iOS adds its own large views in here too
        if ([view isKindOfClass:ControlButton.class] && !view.hidden) [taken addObject:[NSValue valueWithCGRect:view.frame]];
    }
    // the game's hotbar: 182 by 22 GUI pixels at the bottom centre
    if (resolutionScale > 0) {
        CGFloat unit = guiScale / resolutionScale / UIScreen.mainScreen.scale;
        CGSize screen = game.view.bounds.size;
        CGRect hotbar = CGRectMake((screen.width - 182 * unit) / 2, screen.height - 22 * unit, 182 * unit, 22 * unit);
        [taken addObject:[NSValue valueWithCGRect:[layout convertRect:hotbar fromView:game.view]]];
    }

    NSArray *placing = @[[NSValue valueWithCGRect:bounds], [NSValue valueWithCGRect:anchor ? anchor.frame : CGRectZero],
                         @(anchor ? anchor.alpha : 0), taken];
    if ([placing isEqual:swordPlacedFor]) return;
    swordPlacedFor = placing;

    CGRect beside = anchor ? anchor.frame
        : CGRectMake(CGRectGetMaxX(bounds) - 88, CGRectGetMinY(bounds) + bounds.size.height * 0.5, 64, 64);
    CGRect spot = BlockintouchSpot(beside, anchor != nil, bounds, taken);
    swordButton.frame = [layout convertRect:spot toView:game.rootView];

    swordButton.restingColor = anchor ? (anchor.savedBackgroundColor ?: anchor.backgroundColor)
        : [UIColor colorWithWhite:0 alpha:0.5];
    swordButton.backgroundColor = swordButton.restingColor;
    swordButton.alpha = anchor ? MAX(anchor.alpha, 0.2) : 1;
    swordButton.layer.cornerRadius = anchor ? anchor.layer.cornerRadius : 12;
    swordButton.layer.borderWidth = anchor ? anchor.layer.borderWidth : 1;
    swordButton.layer.borderColor = anchor ? anchor.layer.borderColor : [UIColor colorWithWhite:1 alpha:0.5].CGColor;
    swordButton.passesThrough = !anchor || [anchor.properties[@"passThruEnabled"] boolValue];
    // left out of screen recordings when the layout is
    if ([swordButton.layer respondsToSelector:NSSelectorFromString(@"disableUpdateMask")]) {
        [swordButton.layer setValue:[layout.layer valueForKey:@"disableUpdateMask"] forKey:@"disableUpdateMask"];
    }
}

static void BlockintouchSwordRefresh(void) {
    SurfaceViewController *game = BlockintouchGame();
    ControlLayout *layout = game.ctrlView;
    // not in a menu, not while the layout is hidden (keyboard, mouse, controller, the hide button) or edited
    BOOL show = swordSlot >= 0 && layout != nil && isGrabbing && !isControlModifiable && !layout.hidden
        && !BlockintouchFlag(game, @"toggleHidden")
        && UIApplication.sharedApplication.applicationState == UIApplicationStateActive;
    // Blockintouch's own touch controls have a Block button in their style
    if (BITTouchShowBlock(show)) {
        swordButton.holding = NO;
        swordButton.hidden = YES;
        return;
    }
    if (!show) {
        swordButton.holding = NO;
        swordButton.hidden = YES;
        return;
    }
    if (!swordButton) swordButton = BlockintouchMakeButton();
    if (swordButton.superview != game.rootView) {
        // above the layout, not in it: the layout treats everything inside it as its own buttons
        [game.rootView insertSubview:swordButton aboveSubview:layout];
        swordPlacedFor = nil;
    }
    // never moved from under a finger
    if (!swordButton.holding) BlockintouchPlace(game);
    swordButton.hidden = NO;
}

static void BlockintouchSwordHeld(int slot) {
    // another slot: whatever was being blocked with is no longer in hand
    if (slot != swordSlot) swordButton.holding = NO;
    swordSlot = slot;
    if (slot >= 0 && !swordWatch) {
        swordWatch = [CADisplayLink displayLinkWithTarget:BlockintouchSwordButton.class selector:@selector(watch:)];
        swordWatch.preferredFramesPerSecond = 30;
        [swordWatch addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    } else if (slot < 0) {
        [swordWatch invalidate];
        swordWatch = nil;
    }
    BlockintouchSwordRefresh();
}

JNIEXPORT jboolean JNICALL Java_com_blockintouch_sword_SwordAgent_grabbing(JNIEnv *env, jclass agent) {
    return isGrabbing;
}

JNIEXPORT void JNICALL Java_com_blockintouch_sword_SwordAgent_held(JNIEnv *env, jclass agent, jint slot) {
    dispatch_async(dispatch_get_main_queue(), ^{
        BlockintouchSwordHeld(slot);
    });
}
