// Runs tools/touch-native/BITTouch.m on a Mac (Mac Catalyst, no window): made-up fingers on the
// controls, and what reaches the game. argv[1] is the folder main.swift wrote the touch files to.

#import <UIKit/UIKit.h>
#import "BITTouch.h"
#import "SurfaceViewController.h"
#import "utils.h"

int isGrabbing = 1;
static NSMutableArray<NSString *> *sent;
static CGSize screen = {1180, 820};
static int failures;

void CallbackBridge_nativeSendKey(int key, int scancode, int action, int mods) {
    [sent addObject:[NSString stringWithFormat:@"k%d%@", key, action ? @"+" : @"-"]];
}
void CallbackBridge_nativeSendMouseButton(int button, int action, int mods) {
    [sent addObject:[NSString stringWithFormat:@"m%d%@", button, action ? @"+" : @"-"]];
}
void CallbackBridge_nativeSendCursorPos(char event, CGFloat x, CGFloat y) { [sent addObject:@"look"]; }
void CallbackBridge_nativeSendScroll(CGFloat x, CGFloat y) { [sent addObject:[NSString stringWithFormat:@"scroll%g", y]]; }
// The game's hotbar: nine 40 point slots at the bottom, in the middle.
int callback_SurfaceViewController_touchHotbar(CGFloat x, CGFloat y) {
    x /= UIScreen.mainScreen.scale;
    y /= UIScreen.mainScreen.scale;
    CGFloat left = screen.width / 2 - 180;
    if (y < screen.height - 40 || x < left || x >= left + 360) return -1;
    return '1' + (int)((x - left) / 40);
}

@implementation ControlLayout
- (void)removeAllButtons {}
@end
@implementation SurfaceViewController
@end

@interface FakeField : NSObject
@property(nonatomic) BOOL isFirstResponder;
@property(nonatomic, copy) NSString *text;
@end
@implementation FakeField
- (BOOL)becomeFirstResponder { self.isFirstResponder = YES; return YES; }
- (BOOL)resignFirstResponder { self.isFirstResponder = NO; return YES; }
@end

@interface Game : SurfaceViewController
@property(nonatomic) FakeField *inputTextField;
@end
@implementation Game
- (void)loadView { self.view = [[UIView alloc] initWithFrame:(CGRect){CGPointZero, screen}]; }
@end

@interface Finger : UITouch
@property(nonatomic) CGPoint point;
@end
@implementation Finger
- (CGPoint)locationInView:(UIView *)view { return self.point; }
- (UITouchType)type { return UITouchTypeDirect; }
@end

static Game *game;
static UIView *controls;
static NSDictionary *file;

static void Wait(double seconds) {
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
    [controls performSelector:@selector(tick)];
}
static Finger *Down(CGPoint at) {
    Finger *finger = [Finger new];
    finger.point = at;
    [controls touchesBegan:[NSSet setWithObject:finger] withEvent:nil];
    return finger;
}
static void Move(Finger *finger, CGFloat x, CGFloat y) {
    finger.point = CGPointMake(x, y);
    [controls touchesMoved:[NSSet setWithObject:finger] withEvent:nil];
}
static void Up(Finger *finger) { [controls touchesEnded:[NSSet setWithObject:finger] withEvent:nil]; }

// Everything sent since the last look is exactly `wanted`, in order.
static void Expect(NSString *what, NSString *wanted) {
    NSString *got = [sent componentsJoinedByString:@" "];
    if (![got isEqualToString:wanted]) {
        failures++;
        printf("FAIL %s: wanted \"%s\", got \"%s\"\n", what.UTF8String, wanted.UTF8String, got.UTF8String);
    }
    [sent removeAllObjects];
}

static NSDictionary *Button(NSString *name) {
    for (NSDictionary *button in file[@"buttons"]) {
        if ([button[@"name"] isEqualToString:name]) return button;
    }
    failures++;
    printf("FAIL no button %s\n", name.UTF8String);
    return nil;
}
static CGPoint Centre(NSDictionary *control) {
    CGFloat side = [control[@"size"] doubleValue] * screen.height;
    return CGPointMake(MIN(MAX([control[@"x"] doubleValue] * screen.width, side / 2), screen.width - side / 2),
                       MIN(MAX([control[@"y"] doubleValue] * screen.height, side / 2), screen.height - side / 2));
}
static void Tap(NSString *name) { Up(Down(Centre(Button(name)))); }

static void Load(NSString *folder, NSString *name) {
    [controls removeFromSuperview];
    NSString *path = [folder stringByAppendingPathComponent:[name stringByAppendingString:@".json"]];
    file = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:path] options:0 error:nil];
    setenv("BLOCKINTOUCH_TOUCH", path.UTF8String, 1);
    game = [Game new];
    [game loadViewIfNeeded];
    game.inputTextField = [FakeField new];
    game.rootView = [[UIView alloc] initWithFrame:game.view.bounds];
    game.surfaceView = [[UIView alloc] initWithFrame:game.view.bounds];
    game.ctrlView = [[ControlLayout alloc] initWithFrame:game.view.bounds];
    [game.rootView addSubview:game.ctrlView];
    isGrabbing = 1;
    if (!BITTouchTakesOver(game)) { printf("FAIL %s did not load\n", name.UTF8String); exit(1); }
    controls = game.rootView.subviews.lastObject;
    [controls layoutIfNeeded];
    [controls performSelector:@selector(tick)];
    [sent removeAllObjects];
}

static void Picture(NSString *to) {
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat new];
    format.scale = 1;
    UIImage *image = [[[UIGraphicsImageRenderer alloc] initWithSize:screen format:format]
        imageWithActions:^(UIGraphicsImageRendererContext *context) {
            [[UIColor colorWithRed:0.35 green:0.5 blue:0.3 alpha:1] setFill];
            [context fillRect:(CGRect){CGPointZero, screen}];
            for (UIView *view in controls.subviews) {
                if (view.hidden) continue;
                CGContextSaveGState(context.CGContext);
                CGContextTranslateCTM(context.CGContext, view.frame.origin.x, view.frame.origin.y);
                [view drawRect:view.bounds];
                CGContextRestoreGState(context.CGContext);
            }
        }];
    [UIImagePNGRepresentation(image) writeToFile:to atomically:YES];
}

int main(int argc, char **argv) {
    @autoreleasepool {
        NSString *folder = @(argv[1]);
        sent = [NSMutableArray new];

        // Classic: floating joystick, tap the world to use, hold to mine.
        Load(folder, @"joystick");
        Picture([folder stringByAppendingPathComponent:@"joystick.png"]);
        CGFloat r = [file[@"pad"][@"size"] doubleValue] * screen.height / 2;
        Finger *stick = Down(CGPointMake(200, 600));
        Expect(@"resting thumb", @"");
        Move(stick, 200, 600 - r * 0.6);
        Expect(@"a small push walks", @"k87+");
        Move(stick, 200, 600 - r * 0.9);
        Expect(@"dragged far sprints", @"k341+");
        Move(stick, 200, 600 - r * 0.4);
        Expect(@"sprint stays until the lift", @"");
        Move(stick, 200 + r * 0.5, 600 - r * 0.5);
        Expect(@"diagonal", @"k68+");
        Up(stick);
        Expect(@"lift", @"k87- k68- k341-");

        Tap(@"key.jump");
        Expect(@"jump", @"k32+ k32-");

        Tap(@"key.sneak");
        Expect(@"sneak is held", @"k340+ k340-");
        Wait(0.4);
        Tap(@"key.sneak");
        Tap(@"key.sneak");
        Expect(@"double tap latches sneak", @"k340+ k340- k340+");
        Wait(0.4);
        Tap(@"key.sneak");
        Tap(@"key.sneak");
        Expect(@"and unlatches it", @"k340-");

        Up(Down(CGPointMake(700, 300)));
        Wait(0.1);
        Expect(@"world tap uses", @"m1+ m1-");
        Finger *look = Down(CGPointMake(700, 300));
        Wait(0.4);
        Expect(@"a still finger mines", @"m0+");
        Move(look, 760, 300);
        Expect(@"and turns while mining", @"look");
        Up(look);
        Expect(@"mining ends", @"m0-");

        Finger *slot = Down(CGPointMake(screen.width / 2 - 180 + 2 * 40 + 20, screen.height - 20));
        Wait(0.1);
        Expect(@"hotbar slot 3", @"k51+ k51-");
        Wait(0.5);
        Expect(@"held slot drops", @"k81+");
        Move(slot, screen.width / 2 - 180 + 3 * 40 + 20, screen.height - 20);
        Wait(0.1);
        Expect(@"sliding selects the next", @"k81- k52+ k52-");
        Up(slot);
        Expect(@"hotbar lift", @"");

        // A menu opens under two held controls.
        Finger *jump = Down(Centre(Button(@"key.jump")));
        stick = Down(CGPointMake(200, 600));
        Move(stick, 200, 600 - r);
        [sent removeAllObjects];
        isGrabbing = 0;
        Wait(0.02);
        NSString *released = [[sent sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "];
        [sent removeAllObjects];
        if (![released isEqualToString:@"k32- k341- k87-"]) { failures++; printf("FAIL menu release: %s\n", released.UTF8String); }
        Up(jump);
        Up(stick);
        Expect(@"nothing left to let go", @"");
        if ([controls hitTest:CGPointMake(600, 400) withEvent:nil] != nil) { failures++; printf("FAIL menu touches are the engine's\n"); }
        CGFloat radius = screen.height * 0.055;
        Up(Down(CGPointMake(screen.width - radius * 1.5, radius * 1.5)));
        Wait(0.1);
        Expect(@"X closes", @"k256+ k256-");
        isGrabbing = 1;
        Wait(0.02);

        Tap(@"key.chat");
        Wait(0.1);
        [sent removeAllObjects];
        isGrabbing = 0;
        Wait(0.02);
        if (!game.inputTextField.isFirstResponder) { failures++; printf("FAIL chat brings the keyboard\n"); }
        isGrabbing = 1;
        Wait(0.02);
        if (game.inputTextField.isFirstResponder) { failures++; printf("FAIL the keyboard goes with the chat\n"); }
        [sent removeAllObjects];

        Tap(@"more");
        Tap(@"key.pickItem");
        Wait(0.1);
        Expect(@"a tray button", @"m2+ m2-");
        Tap(@"key.pickItem");
        Wait(0.1);
        Expect(@"the tray closes behind it", @"m1+ m1-"); // its place is the world again

        // Crosshair: only the buttons act, and dragging them turns the view.
        Load(folder, @"crosshair");
        Picture([folder stringByAppendingPathComponent:@"crosshair.png"]);
        Up(Down(CGPointMake(700, 300)));
        Wait(0.1);
        look = Down(CGPointMake(700, 300));
        Wait(0.4);
        Up(look);
        Expect(@"the world only looks", @"");
        Finger *attack = Down(Centre(Button(@"key.attack")));
        Move(attack, attack.point.x + 30, attack.point.y);
        Up(attack);
        Expect(@"attack turns as it is dragged", @"m0+ look m0-");

        // D-pad: fixed, diagonals once forward, a double tap forward sprints.
        Load(folder, @"bedrock-dpad");
        Picture([folder stringByAppendingPathComponent:@"dpad.png"]);
        CGPoint pad = Centre(file[@"pad"]);
        CGFloat cell = [file[@"pad"][@"size"] doubleValue] * screen.height / 3;
        stick = Down(CGPointMake(pad.x - cell, pad.y - cell));
        Expect(@"no diagonal before forward", @"");
        Move(stick, pad.x, pad.y - cell);
        Expect(@"forward", @"k87+");
        Move(stick, pad.x - cell, pad.y - cell);
        Expect(@"then the diagonal", @"k65+");
        Up(stick);
        Expect(@"pad lift", @"k87- k65-");
        Wait(0.4);
        Up(Down(CGPointMake(pad.x, pad.y - cell)));
        stick = Down(CGPointMake(pad.x, pad.y - cell));
        Expect(@"double tap sprints", @"k87+ k87- k87+ k341+");
        Up(stick);
        Expect(@"sprint ends", @"k87- k341-");

        Finger *held;

        // A touch pack's pictures load.
        Load(folder, @"pack");
        Picture([folder stringByAppendingPathComponent:@"pack.png"]);

        // The sword-block button: beside Attack, on nothing else, holding Use.
        Load(folder, @"crosshair");
        if (!BITTouchShowBlock(YES)) { failures++; printf("FAIL no Block button\n"); }
        UIView *block = controls.subviews.lastObject;
        for (UIView *other in controls.subviews) {
            if (other != block && !other.hidden && CGRectIntersectsRect(other.frame, block.frame)) {
                failures++;
                printf("FAIL Block covers a control\n");
            }
        }
        Picture([folder stringByAppendingPathComponent:@"block.png"]);
        held = Down(CGPointMake(CGRectGetMidX(block.frame), CGRectGetMidY(block.frame)));
        Expect(@"Block holds Use", @"m1+");
        BITTouchShowBlock(NO);
        Expect(@"and lets go when the sword does", @"m1-");
        Up(held);
        Expect(@"once", @"");

        // Another button over the game, under these, keeps its touches.
        UIButton *guest = [[UIButton alloc] initWithFrame:CGRectMake(500, 300, 80, 80)];
        [game.rootView insertSubview:guest aboveSubview:game.ctrlView];
        if ([controls hitTest:CGPointMake(540, 340) withEvent:nil] != nil) { failures++; printf("FAIL a guest button is covered\n"); }
        [guest removeFromSuperview];

        // The engine's controls editor reloads the layout: the screen is the engine's from then on.
        Load(folder, @"pack");
        held = Down(Centre(Button(@"key.jump")));
        [sent removeAllObjects];
        if (BITTouchTakesOver(game) || controls.superview != nil) { failures++; printf("FAIL the editor takes the screen back\n"); }
        Expect(@"handing back releases", @"k32-");
        Up(held);
        if (BITTouchTakesOver(game)) { failures++; printf("FAIL and keeps it\n"); }

        // No file: the engine's own layout.
        unsetenv("BLOCKINTOUCH_TOUCH");
        if (BITTouchTakesOver([Game new])) { failures++; printf("FAIL without a file the engine keeps its layout\n"); }

        printf(failures ? "controls: %d failures\n" : "controls: ok\n", failures);
    }
    return failures != 0;
}
