// The layout chosen in Blockintouch, played inside the Java game: drawn and handled here from the
// JSON the app writes at launch (Sources/Blockintouch/Engines/JavaTouch). Built into both JVM
// engines (tools/amethyst and tools/crystall build.sh). It follows Horizon's touch controls
// (horizon-patch/touch-*.patch and zz*.patch): same places, drawing, sprint lock, sneak latch,
// hotbar gestures and More tray, sent to the game as the keys and mouse buttons it listens to.
//
// The engine's own layout files are never read or written while this is on. Opening the engine's
// "Custom controls" in the game hands the screen back to them until the game is closed.

#import <UIKit/UIKit.h>
#import <GameController/GameController.h>
#import <objc/runtime.h>

#import "BITTouch.h"
#import "SurfaceViewController.h"
#import "utils.h"

static const CFTimeInterval kHold = 0.35;      // a still finger this long mines; a shorter one taps
static const CFTimeInterval kDoubleTap = 0.35; // sneak's latch, the sprint lock
static const CFTimeInterval kHotbarHold = 0.5; // a held slot drops its item
static const CGFloat kStill = 0.025;           // how far a "still" finger may drift, of the height
static const CGFloat kForward = 0.7;           // how much of a push must point forward to sprint
static const CGFloat kSprintFar = 0.85, kSprintRing = 1.2; // in joystick radii
static const CGFloat kStickArea = 0.4;         // a floating joystick starts this far from its edge

static const int kEscape = 256;

#pragma mark - Reading the file

static NSString *Text(id value) { return [value isKindOfClass:NSString.class] ? value : nil; }
static CGFloat Number(id value) { return [value isKindOfClass:NSNumber.class] ? [value doubleValue] : 0; }
static NSDictionary *Table(id value) { return [value isKindOfClass:NSDictionary.class] ? value : nil; }
static NSArray *List(id value) { return [value isKindOfClass:NSArray.class] ? value : nil; }

static UIColor *Ink(uint32_t rgb, CGFloat alpha) {
    return [UIColor colorWithRed:((rgb >> 16) & 255) / 255.0 green:((rgb >> 8) & 255) / 255.0
                            blue:(rgb & 255) / 255.0 alpha:MIN(MAX(alpha, 0), 1)];
}

// A touch pack's picture: "w", "h" and 16 hex digits a rectangle (x, y, w, h, then ARGB), which
// TouchPackLibrary made from the player's own textures. `tint` multiplies red and blue.
static UIImage *PackImage(NSDictionary *picture, CGFloat tint) {
    size_t width = (size_t)Number(picture[@"w"]), height = (size_t)Number(picture[@"h"]);
    NSData *text = [Text(picture[@"rects"]) dataUsingEncoding:NSASCIIStringEncoding];
    if (width == 0 || height == 0 || width > 256 || height > 256 || text == nil) return nil;
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(NULL, width, height, 8, width * 4, space,
        (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    if (context == NULL) return nil;
    const char *bytes = text.bytes;
    for (size_t at = 0; at + 16 <= text.length; at += 16) {
        uint32_t values[5] = {0};
        const int digits[5] = {2, 2, 2, 2, 8};
        const char *c = bytes + at;
        for (int i = 0; i < 5; i++) {
            for (int d = 0; d < digits[i]; d++, c++) {
                int v = *c >= 'a' ? *c - 'a' + 10 : *c >= 'A' ? *c - 'A' + 10 : *c - '0';
                values[i] = (values[i] << 4) | (v & 15);
            }
        }
        uint32_t argb = values[4];
        CGContextSetRGBFillColor(context, ((argb >> 16) & 255) / 255.0 * tint, ((argb >> 8) & 255) / 255.0,
                                 (argb & 255) / 255.0 * tint, (argb >> 24) / 255.0);
        // the context counts rows from the bottom
        CGContextFillRect(context, CGRectMake(values[0], (CGFloat)height - values[1] - values[3], values[2], values[3]));
    }
    CGImageRef image = CGBitmapContextCreateImage(context);
    CGContextRelease(context);
    if (image == NULL) return nil;
    UIImage *result = [UIImage imageWithCGImage:image];
    CGImageRelease(image);
    return result;
}

#pragma mark - Drawing

typedef NS_ENUM(NSInteger, BITShape) { BITShapeButton, BITShapePad, BITShapeThumb, BITShapeRound };

// One drawn thing: a button, the movement pad or its thumb. Never takes touches.
@interface BITPlate : UIView
@property(nonatomic) BITShape shape;
@property(nonatomic, copy) NSString *look;      // dark, clean, clear, classic; nil for round buttons
@property(nonatomic, copy) NSString *label;
@property(nonatomic, copy) NSArray *icon;       // rows of "#" and "."
@property(nonatomic) UIImage *picture, *pressed; // the touch pack's
@property(nonatomic) CGFloat alphaSetting;      // the layout's opacity, 0...1
@property(nonatomic) BOOL top, lit;
@end

@implementation BITPlate

- (instancetype)initWithShape:(BITShape)shape {
    self = [super initWithFrame:CGRectZero];
    _shape = shape;
    self.opaque = NO;
    self.backgroundColor = UIColor.clearColor;
    self.contentMode = UIViewContentModeRedraw;
    self.userInteractionEnabled = NO;
    return self;
}

- (void)setLit:(BOOL)lit {
    if (_lit == lit) return;
    _lit = lit;
    [self setNeedsDisplay];
}

- (CGFloat)snap:(CGFloat)v {
    CGFloat scale = self.contentScaleFactor > 0 ? self.contentScaleFactor : 2;
    return round(v * scale) / scale;
}

- (void)fill:(CGRect)rect with:(UIColor *)color {
    if (rect.size.width <= 0 || rect.size.height <= 0) return;
    [color setFill];
    UIRectFillUsingBlendMode(rect, kCGBlendModeNormal);
}

// The launcher's default opacity (0.85) is the style as designed; the top bar is more solid.
- (CGFloat)styled:(CGFloat)alpha {
    return alpha * MIN(self.alphaSetting / 0.85, 1.18) * (self.top ? 1.35 : 1);
}

- (CGFloat)line {
    CGFloat pixel = 1 / (self.contentScaleFactor > 0 ? self.contentScaleFactor : 2);
    return MAX([self snap:MIN(self.bounds.size.width, self.bounds.size.height) * 0.04], pixel);
}

// The border, corners left out; returns the inside.
- (CGRect)frameWith:(UIColor *)border {
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height, b = [self line];
    [self fill:CGRectMake(b, 0, w - 2 * b, b) with:border];
    [self fill:CGRectMake(b, h - b, w - 2 * b, b) with:border];
    [self fill:CGRectMake(0, b, b, h - 2 * b) with:border];
    [self fill:CGRectMake(w - b, b, b, h - 2 * b) with:border];
    return CGRectMake(b, b, w - 2 * b, h - 2 * b);
}

- (void)drawLabel:(CGFloat)size {
    if (self.label.length == 0) return;
    NSShadow *shadow = [NSShadow new];
    shadow.shadowOffset = CGSizeMake(1, 1);
    shadow.shadowColor = [UIColor colorWithWhite:0 alpha:0.8];
    UIFont *font = [UIFont systemFontOfSize:size weight:UIFontWeightSemibold];
    CGSize needed = [self.label sizeWithAttributes:@{NSFontAttributeName: font}];
    CGFloat room = self.bounds.size.width * 0.86;
    if (needed.width > room) {
        font = [font fontWithSize:size * room / needed.width];
        needed = [self.label sizeWithAttributes:@{NSFontAttributeName: font}];
    }
    [self.label drawAtPoint:CGPointMake((self.bounds.size.width - needed.width) / 2,
                                        (self.bounds.size.height - needed.height) / 2)
             withAttributes:@{NSFontAttributeName: font, NSShadowAttributeName: shadow,
                              NSForegroundColorAttributeName: [UIColor colorWithWhite:1 alpha:0.9]}];
}

- (void)drawIcon:(UIColor *)color offset:(CGFloat)offset cell:(CGFloat)cell at:(CGPoint)at {
    CGFloat y = at.y + offset;
    for (id row in self.icon) {
        NSString *text = Text(row);
        for (NSUInteger x = 0; x < MIN(text.length, 32); x++) {
            if ([text characterAtIndex:x] == '#') {
                [self fill:CGRectMake(at.x + x * cell + offset, y, cell, cell) with:color];
            }
        }
        y += cell;
    }
}

- (void)drawRect:(CGRect)rect {
    CGContextRef context = UIGraphicsGetCurrentContext();
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height;

    UIImage *picture = self.lit && self.pressed ? self.pressed : self.picture;
    if (picture != nil) {
        CGFloat scale = MIN(w / picture.size.width, h / picture.size.height);
        CGSize size = CGSizeMake(picture.size.width * scale, picture.size.height * scale);
        CGContextSetInterpolationQuality(context, kCGInterpolationNone);
        [picture drawInRect:CGRectMake((w - size.width) / 2, (h - size.height) / 2, size.width, size.height)
                  blendMode:kCGBlendModeNormal alpha:MIN(self.alphaSetting / 0.85, 1)];
        return;
    }

    if (self.look == nil) { // the layouts without pixel art: discs
        CGFloat a = self.alphaSetting;
        UIColor *fill;
        if (self.shape == BITShapePad) {
            fill = self.lit ? Ink(0x207030, 0.38) : Ink(0x202020, 0.31);
        } else if (self.shape == BITShapeThumb) {
            fill = self.lit ? Ink(0x70E070, 0.75) : Ink(0xC0C0C0, 0.63);
        } else {
            fill = self.lit ? Ink(0x606060, a) : Ink(0x202020, a * 150 / 255);
        }
        [fill setFill];
        CGContextFillEllipseInRect(context, self.bounds);
        if (self.shape == BITShapeButton || self.shape == BITShapeRound) [self drawLabel:h * 0.2];
        return;
    }

    BOOL clear = [self.look isEqualToString:@"clear"];
    BOOL clean = [self.look isEqualToString:@"clean"];
    BOOL dark = [self.look isEqualToString:@"dark"];
    if (clear) return;

    if (self.shape == BITShapePad) {
        CGRect inside = [self frameWith:Ink(0x303030, [self styled:0.45])];
        if (!clean) [self fill:inside with:Ink(0xD0D0D0, [self styled:0.14])];
        return;
    }
    if (self.shape == BITShapeThumb) {
        CGRect inside = [self frameWith:Ink(0x202020, [self styled:0.6])];
        [self fill:inside with:Ink(self.lit ? 0x60D060 : 0x808080, [self styled:0.4])];
        return;
    }

    CGFloat b = [self line];
    UIColor *front, *shadow = nil;
    if (clean) {
        front = Ink(self.lit ? 0xFFFFFF : 0x000000, [self styled:0.9]);
        shadow = Ink(self.lit ? 0x000000 : 0xFFFFFF, [self styled:0.35]);
    } else {
        CGRect in = [self frameWith:Ink(0x101010, [self styled:dark ? 0.8 : 0.65])];
        UIColor *face, *light, *shade;
        if (dark && !self.lit) {
            face = Ink(0x727272, [self styled:0.55]); light = Ink(0x9A9A9A, [self styled:0.6]); shade = Ink(0x383838, [self styled:0.7]);
        } else if (dark) {
            face = Ink(0x343434, [self styled:0.75]); light = Ink(0x505050, [self styled:0.75]); shade = Ink(0x202020, [self styled:0.8]);
        } else if (!self.lit) {
            face = Ink(0xA8A8A8, [self styled:0.55]); light = Ink(0xE0E0E0, [self styled:0.65]); shade = Ink(0x585858, [self styled:0.65]);
        } else {
            face = Ink(0xD8D8D8, [self styled:0.75]); light = Ink(0x707070, [self styled:0.7]); shade = Ink(0xF0F0F0, [self styled:0.7]);
        }
        // A thick bottom lip on the dark plates, an even bevel on the classic ones.
        CGFloat lip = dark ? 2 * b : b;
        CGFloat x = in.origin.x, y = in.origin.y, iw = in.size.width, ih = in.size.height;
        [self fill:CGRectMake(x, y, iw, b) with:light];
        [self fill:CGRectMake(x, y + b, b, ih - b - lip) with:light];
        [self fill:CGRectMake(x + iw - b, y + b, b, ih - b - lip) with:dark ? light : shade];
        [self fill:CGRectMake(x + b, y + b, iw - 2 * b, ih - b - lip) with:face];
        [self fill:CGRectMake(x, y + ih - lip, iw, lip) with:shade];
        front = Ink(dark && self.lit ? 0xFFFFFF : 0x080808, [self styled:0.88]);
    }

    if (self.icon.count == 0) {
        [self drawLabel:h * 0.24];
        return;
    }
    CGFloat pixel = 1 / (self.contentScaleFactor > 0 ? self.contentScaleFactor : 2);
    CGFloat cells = self.icon.count;
    CGFloat cell = MAX(floor(MIN(w, h) * 0.62 / cells / pixel) * pixel, pixel);
    CGPoint at = CGPointMake([self snap:(w - cell * cells) / 2], [self snap:(h - cell * cells) / 2 - b / 2]);
    if (shadow != nil) [self drawIcon:shadow offset:cell * 0.6 cell:cell at:at];
    [self drawIcon:front offset:0 cell:cell at:at];
}

@end

#pragma mark - Controls and fingers

@interface BITButton : NSObject
@property(nonatomic, copy) NSString *role, *name;
@property(nonatomic, copy) NSDictionary *press;
@property(nonatomic) BOOL tray, off; // off: not there at the moment
@property(nonatomic) CGFloat x, y, size;
@property(nonatomic) BITPlate *view;
@end
@implementation BITButton
@end

typedef NS_ENUM(NSInteger, BITRole) {
    BITRoleIgnored, BITRoleButton, BITRoleStick, BITRoleHotbar, BITRoleLook, BITRoleClose, BITRoleKeyboard,
};

@interface BITFinger : NSObject
@property(nonatomic) BITRole role;
@property(nonatomic) BITButton *button;
@property(nonatomic) CGPoint start, origin, at;
@property(nonatomic) CFTimeInterval since;
@property(nonatomic) CGFloat drift;
@property(nonatomic) BOOL holding;  // look: attack held; hotbar: dropping
@property(nonatomic) BOOL forward;  // stick: it has been pushed forward
@property(nonatomic) int slot;
@end
@implementation BITFinger
@end

#pragma mark - The controls

@interface BITTouchView : UIView
@property(nonatomic, weak) SurfaceViewController *game;
- (instancetype)initWithGame:(SurfaceViewController *)game file:(NSDictionary *)file;
- (void)releaseAll;
- (void)showBlock:(BOOL)show;
@end

@implementation BITTouchView {
    NSMutableArray<BITButton *> *_buttons;
    NSMapTable<UITouch *, BITFinger *> *_fingers;
    NSCountedSet<NSString *> *_held;
    NSDictionary *_keys, *_pad;
    NSArray *_hotbar;
    NSString *_sneakMode, *_sprintMode, *_sprintDrag, *_look;
    BOOL _aimOnly, _tapAim, _invertY, _haptics, _hideWithHardware;
    CGFloat _speed;

    BITPlate *_padView, *_thumbView, *_close, *_keyboard;
    NSMutableDictionary<NSString *, BITPlate *> *_arms;
    NSMutableDictionary<NSString *, NSDictionary *> *_movement; // what the stick holds
    BOOL _trayOpen, _sneakLatched, _sprintLatched, _sprintLocked, _wasGrabbing, _typing, _keyboardOpened;
    CFTimeInterval _sneakTapped, _forwardTapped, _typeAsked;
    CADisplayLink *_link;
    UIImpactFeedbackGenerator *_feedback;
    NSDictionary *_icons;
    BITButton *_block;
}

- (instancetype)initWithGame:(SurfaceViewController *)game file:(NSDictionary *)file {
    self = [super initWithFrame:game.view.bounds];
    self.game = game;
    self.multipleTouchEnabled = YES;
    self.backgroundColor = UIColor.clearColor;
    self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;

    _fingers = [NSMapTable strongToStrongObjectsMapTable];
    _held = [NSCountedSet new];
    _movement = [NSMutableDictionary new];
    _arms = [NSMutableDictionary new];
    _buttons = [NSMutableArray new];
    _keys = Table(file[@"keys"]) ?: @{};
    _hotbar = List(_keys[@"hotbar"]) ?: @[];
    _sneakMode = Text(file[@"sneak"]) ?: @"latch";
    _sprintMode = Text(file[@"sprint"]) ?: @"hold";
    _sprintDrag = Text(file[@"sprintDrag"]) ?: @"far";
    _look = Text(file[@"look"]);
    _aimOnly = Number(file[@"aimOnly"]) != 0;
    _tapAim = Number(file[@"tapAim"]) != 0;
    _invertY = Number(file[@"invertY"]) != 0;
    _haptics = Number(file[@"haptics"]) != 0;
    _hideWithHardware = Number(file[@"hideWithHardware"]) != 0;
    _speed = Number(file[@"speed"]) ?: 1;
    if (_haptics) _feedback = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];

    NSDictionary *icons = Table(file[@"icons"]), *pack = Table(file[@"pack"]);
    _icons = icons;
    NSMutableDictionary *images = [NSMutableDictionary new];
    UIImage *(^image)(NSString *) = ^UIImage *(NSString *name) {
        UIImage *made = images[name];
        if (made == nil && Table(pack[name]) != nil) {
            made = PackImage(Table(pack[name]), 1);
            if (made != nil) images[name] = made;
        }
        return made;
    };

    _pad = Table(file[@"pad"]);
    if (_pad != nil) {
        CGFloat alpha = Number(_pad[@"alpha"]);
        if ([Text(_pad[@"kind"]) isEqualToString:@"dpad"]) {
            for (NSString *arm in @[@"up", @"left", @"right", @"down", @"up_left", @"up_right"]) {
                BITPlate *view = [self plate:BITShapeButton alpha:alpha];
                view.icon = List(icons[arm]);
                view.picture = image(arm);
                view.pressed = image([arm stringByAppendingString:@":pressed"]);
                view.label = @{@"up": @"▲", @"left": @"◀", @"right": @"▶", @"down": @"▼",
                               @"up_left": @"◤", @"up_right": @"◥"}[arm];
                _arms[arm] = view;
            }
        } else {
            _padView = [self plate:BITShapePad alpha:alpha];
            _padView.picture = image(@"stick.frame");
            _thumbView = [self plate:BITShapeThumb alpha:alpha];
            _thumbView.picture = image(@"stick.knob");
            // green while sprint is held on, as the built-in thumb is
            _thumbView.pressed = PackImage(Table(pack[@"stick.knob"]), 0.6);
        }
    }

    for (id item in List(file[@"buttons"])) {
        NSDictionary *entry = Table(item);
        if (entry == nil || _buttons.count >= 64) continue;
        BITButton *button = [BITButton new];
        button.role = Text(entry[@"role"]) ?: @"hold";
        button.name = Text(entry[@"name"]) ?: @"";
        button.press = Table(entry[@"press"]);
        button.tray = Number(entry[@"tray"]) != 0;
        button.x = Number(entry[@"x"]);
        button.y = Number(entry[@"y"]);
        button.size = Number(entry[@"size"]);
        button.view = [self plate:BITShapeButton alpha:Number(entry[@"alpha"])];
        button.view.top = button.y < 0.12;
        button.view.label = Text(entry[@"label"]);
        button.view.icon = List(icons[button.name]);
        button.view.picture = image(button.name);
        button.view.pressed = image([button.name stringByAppendingString:@":pressed"]);
        button.view.hidden = button.tray;
        [_buttons addObject:button];
    }

    _close = [self menuButton:@"✕"];
    _keyboard = [self menuButton:@"⌨"];

    // the engine's menu, as its own right edge swipe (the game's view is under this one)
    UIScreenEdgePanGestureRecognizer *edge = [[UIScreenEdgePanGestureRecognizer alloc]
        initWithTarget:game action:NSSelectorFromString(@"handleRightEdge:")];
    edge.edges = UIRectEdgeRight;
    [self addGestureRecognizer:edge];
    return self;
}

- (BITPlate *)plate:(BITShape)shape alpha:(CGFloat)alpha {
    BITPlate *view = [[BITPlate alloc] initWithShape:shape];
    view.look = _look;
    view.alphaSetting = alpha;
    [self addSubview:view];
    return view;
}

- (BITPlate *)menuButton:(NSString *)label {
    BITPlate *view = [self plate:BITShapeRound alpha:0.85];
    view.look = nil;
    view.label = label;
    view.hidden = YES;
    return view;
}

#pragma mark Places

// A square `size` of the screen's short side, centred at a fraction of the screen, kept on it.
- (CGRect)squareAt:(CGFloat)x y:(CGFloat)y size:(CGFloat)size {
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
    CGFloat side = size * MIN(w, h);
    CGFloat cx = MIN(MAX(x * w, side / 2), w - side / 2);
    CGFloat cy = MIN(MAX(y * h, side / 2), h - side / 2);
    return CGRectMake(cx - side / 2, cy - side / 2, side, side);
}

- (CGRect)padRect {
    return [self squareAt:Number(_pad[@"x"]) y:Number(_pad[@"y"]) size:Number(_pad[@"size"])];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat scale = self.window.screen.scale ?: UIScreen.mainScreen.scale;
    for (UIView *view in self.subviews) view.contentScaleFactor = scale;
    if (_block != nil) [self placeBlock];
    for (BITButton *button in _buttons) button.view.frame = [self squareAt:button.x y:button.y size:button.size];
    CGFloat radius = MIN(self.bounds.size.width, self.bounds.size.height) * 0.055;
    CGFloat gap = radius / 2, right = self.bounds.size.width - gap;
    _close.frame = CGRectMake(right - 2 * radius, gap, 2 * radius, 2 * radius);
    _keyboard.frame = CGRectMake(right - 4 * radius - gap, gap, 2 * radius, 2 * radius);
    [self placeStick];
}

// The pad and its thumb, where the finger on it started (or where the layout rests it).
- (void)placeStick {
    if (_pad == nil) return;
    CGRect rect = [self padRect];
    CGPoint centre = CGPointMake(CGRectGetMidX(rect), CGRectGetMidY(rect));
    CGFloat radius = rect.size.width / 2;
    BITFinger *finger = [self stickFinger];
    CGPoint base = finger ? finger.origin : centre;
    CGPoint knob = finger ? finger.at : centre;
    if (_padView != nil) {
        CGFloat side = radius * 2, nub = side * 0.48;
        CGFloat dx = (knob.x - base.x) / radius, dy = (knob.y - base.y) / radius;
        CGFloat length = hypot(dx, dy);
        if (length > 1) { dx /= length; dy /= length; }
        CGFloat reach = (side - nub) / 2;
        _padView.frame = CGRectMake(base.x - radius, base.y - radius, side, side);
        _thumbView.frame = CGRectMake(base.x + dx * reach - nub / 2, base.y + dy * reach - nub / 2, nub, nub);
        _thumbView.lit = _sprintLocked || _sprintLatched;
        _padView.lit = _sprintLocked && _look == nil;
    } else {
        CGFloat cell = radius * 2 / 3;
        NSDictionary *places = @{@"up": @[@1, @0], @"left": @[@0, @1], @"right": @[@2, @1],
                                 @"down": @[@1, @2], @"up_left": @[@0, @0], @"up_right": @[@2, @0]};
        int x = 0, y = 0;
        if (finger) [self dpad:[self push:finger] forward:finger.forward x:&x y:&y];
        for (NSString *arm in _arms) {
            int column = [places[arm][0] intValue], row = [places[arm][1] intValue];
            BITPlate *view = _arms[arm];
            view.frame = CGRectMake(base.x - radius + column * cell, base.y - radius + row * cell, cell, cell);
            view.lit = x == column - 1 && y == 1 - row;
            // the diagonals show only once the thumb has gone forward
            view.hidden = !isGrabbing || (column != 1 && row != 1 && !(finger && finger.forward));
        }
    }
}

#pragma mark The Block button

// Beside Attack (or Use) if there is room, else the nearest spot that covers nothing.
- (void)placeBlock {
    BITButton *anchor = nil;
    for (NSString *name in @[@"key.attack", @"key.use"]) {
        for (BITButton *button in _buttons) {
            if (anchor == nil && !button.tray && [button.name isEqualToString:name]) anchor = button;
        }
    }
    CGRect screen = self.bounds;
    CGFloat minSide = MIN(screen.size.width, screen.size.height);
    if (minSide <= 0) return;
    CGRect beside = anchor ? [self squareAt:anchor.x y:anchor.y size:anchor.size] : [self squareAt:0.78 y:0.69 size:0.12];
    CGFloat side = beside.size.width, step = side + 8;

    NSMutableArray<NSValue *> *taken = [NSMutableArray new];
    for (BITButton *button in _buttons) {
        if (button != _block && !button.tray) [taken addObject:[NSValue valueWithCGRect:[self squareAt:button.x y:button.y size:button.size]]];
    }
    if (_pad != nil) [taken addObject:[NSValue valueWithCGRect:[self padRect]]];
    // the game's hotbar
    [taken addObject:[NSValue valueWithCGRect:CGRectMake(screen.size.width / 2 - minSide * 0.3, screen.size.height - 44, minSide * 0.6, 44)]];
    BOOL (^free)(CGRect) = ^BOOL(CGRect spot) {
        if (!CGRectContainsRect(screen, spot)) return NO;
        for (NSValue *other in taken) {
            if (CGRectIntersectsRect(spot, other.CGRectValue)) return NO;
        }
        return YES;
    };

    CGRect best = CGRectOffset(beside, -step, 0);
    if (!free(best)) best = CGRectOffset(beside, 0, -step);
    if (!free(best)) {
        CGFloat nearest = CGFLOAT_MAX;
        for (CGFloat y = 0; y + side <= screen.size.height; y += 8) {
            for (CGFloat x = 0; x + side <= screen.size.width; x += 8) {
                CGRect spot = CGRectMake(x, y, side, side);
                CGFloat distance = hypot(x - beside.origin.x, y - beside.origin.y);
                if (distance < nearest && free(spot)) {
                    best = spot;
                    nearest = distance;
                }
            }
        }
    }
    _block.x = CGRectGetMidX(best) / screen.size.width;
    _block.y = CGRectGetMidY(best) / screen.size.height;
    _block.size = side / minSide;
}

- (void)showBlock:(BOOL)show {
    if (show && _block == nil) {
        if (Table(_keys[@"use"]) == nil) return;
        _block = [BITButton new];
        _block.role = @"act";
        _block.name = @"block";
        _block.press = _keys[@"use"];
        CGFloat alpha = 0.85;
        for (BITButton *button in _buttons) {
            if ([button.name isEqualToString:@"key.attack"]) alpha = button.view.alphaSetting;
        }
        _block.view = [self plate:BITShapeButton alpha:alpha];
        _block.view.label = @"Block";
        _block.view.icon = List(_icons[@"block"]);
        _block.view.contentScaleFactor = self.window.screen.scale ?: UIScreen.mainScreen.scale;
        _block.off = YES;
        [_buttons addObject:_block];
    }
    if (_block == nil || _block.off == !show) return;
    _block.off = !show;
    if (show) {
        [self placeBlock];
        _block.view.frame = [self squareAt:_block.x y:_block.y size:_block.size];
    } else {
        for (BITFinger *finger in _fingers.objectEnumerator) {
            if (finger.role == BITRoleButton && finger.button == _block) {
                [self letGo:_block.press];
                finger.role = BITRoleIgnored;
            }
        }
    }
    [self refresh];
}

#pragma mark Keys

- (void)send:(NSDictionary *)press down:(BOOL)down {
    NSNumber *key = press[@"key"], *mouse = press[@"mouse"];
    if ([key isKindOfClass:NSNumber.class]) {
        CallbackBridge_nativeSendKey(key.intValue, 0, down ? 1 : 0, 0);
    } else if ([mouse isKindOfClass:NSNumber.class]) {
        CallbackBridge_nativeSendMouseButton(mouse.intValue, down ? 1 : 0, 0);
    }
}

// Holds are counted, so two controls on one key can't let go of each other's.
- (NSString *)idOf:(NSDictionary *)press {
    if (press[@"key"]) return [NSString stringWithFormat:@"k%@", press[@"key"]];
    if (press[@"mouse"]) return [NSString stringWithFormat:@"m%@", press[@"mouse"]];
    return nil;
}

- (void)hold:(NSDictionary *)press {
    NSString *key = [self idOf:press];
    if (key == nil) return;
    [_held addObject:key];
    if ([_held countForObject:key] == 1) [self send:press down:YES];
}

- (void)letGo:(NSDictionary *)press {
    NSString *key = [self idOf:press];
    if (key == nil || [_held countForObject:key] == 0) return;
    [_held removeObject:key];
    if ([_held countForObject:key] == 0) [self send:press down:NO];
}

// A press and, a moment later, its release: the game needs to see both.
- (void)tap:(NSDictionary *)press {
    if ([self idOf:press] == nil || [_held countForObject:[self idOf:press]] > 0) return;
    [self send:press down:YES];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 40 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        if ([self->_held countForObject:[self idOf:press]] == 0) [self send:press down:NO];
    });
}

- (void)releaseAll {
    for (NSString *key in _held.allObjects) {
        int code = [[key substringFromIndex:1] intValue];
        [self send:@{[key hasPrefix:@"k"] ? @"key" : @"mouse": @(code)} down:NO];
    }
    [_held removeAllObjects];
    [_movement removeAllObjects];
    for (BITFinger *finger in _fingers.objectEnumerator) {
        finger.role = BITRoleIgnored;
        finger.holding = NO;
    }
    // With the game's own Toggle Sprint, a second press takes the lock's back.
    if (_sprintLocked && [_sprintMode isEqualToString:@"game"]) [self tap:_keys[@"sprint"]];
    _trayOpen = _sneakLatched = _sprintLatched = _sprintLocked = NO;
    [self refresh];
}

// What is lit or shown, after any change.
- (void)refresh {
    BOOL playing = isGrabbing;
    BOOL tray = NO;
    for (BITButton *button in _buttons) {
        BOOL lit = NO;
        for (BITFinger *finger in _fingers.objectEnumerator) {
            lit |= finger.role == BITRoleButton && finger.button == button;
        }
        if ([button.role isEqualToString:@"sneak"]) lit |= _sneakLatched;
        if ([button.role isEqualToString:@"sprint"]) lit |= _sprintLatched || _sprintLocked;
        if ([button.role isEqualToString:@"more"]) lit = _trayOpen;
        button.view.lit = lit;
        button.view.hidden = !playing || button.off || (button.tray && !_trayOpen);
        tray |= button.tray && _trayOpen;
    }
    if (tray) { // the tray's buttons over the rest
        for (BITButton *button in _buttons) if (button.tray) [self bringSubviewToFront:button.view];
    }
    _padView.hidden = _thumbView.hidden = !playing;
    _close.hidden = _keyboard.hidden = playing;
    [self placeStick];
}

#pragma mark Each frame

- (void)willMoveToWindow:(UIWindow *)window {
    [super willMoveToWindow:window];
    [_link invalidate];
    _link = nil;
    if (window == nil) return;
    _link = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick)];
    [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    [self refresh];
}

- (void)tick {
    SurfaceViewController *game = self.game;
    // Hidden with the engine's own controls (a controller or mouse), and under its screens.
    BOOL hidden = game.ctrlView.hidden || game.presentedViewController != nil
        || (_hideWithHardware && (GCController.controllers.count > 0 || GCMouse.mice.count > 0));
    if (hidden != self.hidden) {
        if (hidden) [self releaseAll];
        self.hidden = hidden;
    }

    BOOL playing = isGrabbing;
    if (playing != _wasGrabbing) {
        _wasGrabbing = playing;
        [self releaseAll];
        UITextField *field = [game valueForKey:@"inputTextField"];
        if (playing && _keyboardOpened) {
            [field resignFirstResponder];
            _keyboardOpened = NO;
        } else if (!playing && CACurrentMediaTime() - _typeAsked < 2) {
            [self showKeyboard:YES];
        }
        _typeAsked = 0;
    }
    if (!playing) return;

    CFTimeInterval now = CACurrentMediaTime();
    for (BITFinger *finger in _fingers.objectEnumerator) {
        if (finger.role == BITRoleHotbar && !finger.holding && now - finger.since >= kHotbarHold) {
            finger.holding = YES;
            [self hold:_keys[@"drop"]];
        } else if (finger.role == BITRoleLook && !finger.holding && !_aimOnly && now - finger.since >= kHold
                   && finger.drift < kStill * self.bounds.size.height) {
            finger.holding = YES;
            [self hold:_keys[@"attack"]];
        }
    }
}

- (void)showKeyboard:(BOOL)show {
    UITextField *field = [self.game valueForKey:@"inputTextField"];
    if (show) {
        [field becomeFirstResponder];
        field.text = @" "; // the engine keeps a space that can't be deleted
    } else {
        [field resignFirstResponder];
    }
    _keyboardOpened = show;
}

#pragma mark Touches

- (BITButton *)buttonAt:(CGPoint)at {
    for (int pass = _trayOpen ? 0 : 1; pass < 2; pass++) {
        for (BITButton *button in _buttons) {
            if (!button.off && button.tray == (pass == 0) && CGRectContainsPoint([self squareAt:button.x y:button.y size:button.size], at)) {
                return button;
            }
        }
    }
    return nil;
}

// In menus only the two menu buttons take touches: the rest is the engine's, as without these.
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (self.hidden || !self.userInteractionEnabled || ![self pointInside:point withEvent:event]) return nil;
    // A button something else put over the game, under these, keeps its touches.
    for (UIView *other in self.superview.subviews) {
        if (other == self) break;
        if ([other isKindOfClass:UIControl.class] && !other.hidden
            && CGRectContainsPoint(other.frame, [self convertPoint:point toView:self.superview])) return nil;
    }
    if (isGrabbing) return self;
    return CGRectContainsPoint(_close.frame, point) || CGRectContainsPoint(_keyboard.frame, point) ? self : nil;
}

- (int)hotbarSlotAt:(UITouch *)touch {
    UIView *surface = self.game.surfaceView;
    if (surface.window != self.window) return -1;
    CGPoint at = [touch locationInView:surface];
    CGFloat scale = self.window.screen.scale ?: UIScreen.mainScreen.scale;
    int key = callback_SurfaceViewController_touchHotbar(at.x * scale, at.y * scale);
    return key >= '1' && key <= '9' ? key - '1' : -1;
}

- (void)selectSlot:(int)slot {
    if (slot >= 0 && slot < (int)_hotbar.count) [self tap:Table(_hotbar[slot])];
}

- (BITFinger *)stickFinger {
    for (BITFinger *finger in _fingers.objectEnumerator) {
        if (finger.role == BITRoleStick) return finger;
    }
    return nil;
}

- (BOOL)startsStick:(CGPoint)at {
    if (_pad == nil || [self stickFinger] != nil) return NO;
    CGRect rect = [self padRect];
    if (Number(_pad[@"fixed"]) != 0) {
        return CGRectContainsPoint(CGRectInset(rect, -rect.size.width * 0.05, -rect.size.height * 0.05), at);
    }
    CGFloat x = at.x / self.bounds.size.width;
    BOOL side = Number(_pad[@"x"]) < 0.5 ? x < kStickArea : x > 1 - kStickArea;
    return side || CGRectContainsPoint(rect, at);
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    for (UITouch *touch in touches) {
        if (touch.type == UITouchTypeIndirectPointer) continue; // the engine reads the mouse itself
        CGPoint at = [touch locationInView:self];
        BITFinger *finger = [BITFinger new];
        finger.start = finger.origin = finger.at = at;
        finger.since = CACurrentMediaTime();
        [_fingers setObject:finger forKey:touch];

        if (!isGrabbing) {
            if (CGRectContainsPoint(_close.frame, at)) {
                finger.role = BITRoleClose;
                [self tap:@{@"key": @(kEscape)}];
            } else if (CGRectContainsPoint(_keyboard.frame, at)) {
                finger.role = BITRoleKeyboard;
                UITextField *field = [self.game valueForKey:@"inputTextField"];
                [self showKeyboard:!field.isFirstResponder];
            }
            continue;
        }

        BITButton *button = [self buttonAt:at];
        int slot = button ? -1 : [self hotbarSlotAt:touch];
        if (button != nil) {
            finger.role = BITRoleButton;
            finger.button = button;
            [_feedback impactOccurred];
            [self down:button];
        } else if (slot >= 0) {
            finger.role = BITRoleHotbar;
            finger.slot = slot;
            [self selectSlot:slot];
        } else if ([self startsStick:at]) {
            if (Number(_pad[@"fixed"]) != 0) {
                CGRect rect = [self padRect];
                finger.origin = CGPointMake(CGRectGetMidX(rect), CGRectGetMidY(rect));
            }
            finger.role = BITRoleStick;
            [self stick:finger];
        } else {
            finger.role = BITRoleLook;
        }
    }
    [self refresh];
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    for (UITouch *touch in touches) {
        BITFinger *finger = [_fingers objectForKey:touch];
        if (finger == nil) continue;
        CGPoint was = finger.at, at = [touch locationInView:self];
        finger.at = at;
        finger.drift = MAX(finger.drift, hypot(at.x - finger.start.x, at.y - finger.start.y));
        if (!isGrabbing) continue;

        switch (finger.role) {
            case BITRoleLook:
                [self turn:CGPointMake(at.x - was.x, at.y - was.y)];
                break;
            case BITRoleButton:
                // Aiming with the crosshair, Attack and Use turn the view as they are dragged.
                if (_aimOnly && [finger.button.role isEqualToString:@"act"]) {
                    [self turn:CGPointMake(at.x - was.x, at.y - was.y)];
                }
                break;
            case BITRoleStick:
                [self stick:finger];
                break;
            case BITRoleHotbar: {
                int slot = [self hotbarSlotAt:touch];
                if (slot >= 0 && slot != finger.slot) {
                    if (finger.holding) [self letGo:_keys[@"drop"]];
                    finger.holding = NO;
                    finger.slot = slot;
                    finger.since = CACurrentMediaTime();
                    [self selectSlot:slot];
                }
                break;
            }
            default:
                break;
        }
    }
    [self placeStick];
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [self lift:touches cancelled:NO];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [self lift:touches cancelled:YES];
}

- (void)lift:(NSSet<UITouch *> *)touches cancelled:(BOOL)cancelled {
    for (UITouch *touch in touches) {
        BITFinger *finger = [_fingers objectForKey:touch];
        if (finger == nil) continue;
        [_fingers removeObjectForKey:touch];
        BOOL tap = !cancelled && CACurrentMediaTime() - finger.since < kHold
            && finger.drift < kStill * self.bounds.size.height;

        switch (finger.role) {
            case BITRoleButton:
                [self up:finger.button];
                break;
            case BITRoleLook:
                if (finger.holding) {
                    [self letGo:_keys[@"attack"]];
                } else if (tap && !_aimOnly && isGrabbing) {
                    [self tap:_keys[@"use"]];
                }
                break;
            case BITRoleHotbar:
                if (finger.holding) [self letGo:_keys[@"drop"]];
                break;
            case BITRoleStick:
                [self liftStick:finger];
                // a floating joystick under a thumb that never moved was a tap on the world
                if (tap && !finger.forward && _tapAim && !_aimOnly && Number(_pad[@"fixed"]) == 0) {
                    [self tap:_keys[@"use"]];
                }
                break;
            default:
                break;
        }
    }
    [self refresh];
}

- (void)turn:(CGPoint)delta {
    CGFloat scale = (self.window.screen.scale ?: UIScreen.mainScreen.scale) * _speed;
    CallbackBridge_nativeSendCursorPos(ACTION_MOVE_MOTION, delta.x * scale, delta.y * scale * (_invertY ? -1 : 1));
}

#pragma mark Buttons

- (void)down:(BITButton *)button {
    NSString *role = button.role;
    if ([role isEqualToString:@"more"]) {
        _trayOpen = !_trayOpen;
    } else if ([role isEqualToString:@"previous"]) {
        CallbackBridge_nativeSendScroll(0, 1);
    } else if ([role isEqualToString:@"next"]) {
        CallbackBridge_nativeSendScroll(0, -1);
    } else if ([role isEqualToString:@"pause"]) {
        [self tap:button.press];
    } else if ([role isEqualToString:@"type"]) {
        [self tap:button.press];
        _typeAsked = CACurrentMediaTime(); // the keyboard comes up with the box
    } else if ([role isEqualToString:@"sneak"]) {
        [self sneakDown:button];
    } else if ([role isEqualToString:@"sprint"] && [_sprintMode isEqualToString:@"toggle"]) {
        _sprintLatched = !_sprintLatched;
        if (_sprintLatched) [self hold:button.press]; else [self letGo:button.press];
    } else {
        [self hold:button.press];
    }
}

- (void)sneakDown:(BITButton *)button {
    if ([_sneakMode isEqualToString:@"game"]) { // vanilla's Toggle Crouch: a press flips it
        _sneakLatched = !_sneakLatched;
        [self tap:button.press];
        return;
    }
    BOOL latches = [_sneakMode isEqualToString:@"toggle"];
    if (!latches) { // held, and a double tap latches it
        CFTimeInterval now = CACurrentMediaTime();
        latches = now - _sneakTapped < kDoubleTap;
        _sneakTapped = latches ? 0 : now;
    }
    if (latches) _sneakLatched = !_sneakLatched;
    // Down exactly once: a latch already holds it.
    if ([_held countForObject:[self idOf:button.press] ?: @""] == 0) [self hold:button.press];
}

- (void)up:(BITButton *)button {
    NSString *role = button.role;
    if ([role isEqualToString:@"sneak"]) {
        if (![_sneakMode isEqualToString:@"game"] && !_sneakLatched) [self letGo:button.press];
    } else if ([role isEqualToString:@"sprint"] && [_sprintMode isEqualToString:@"toggle"]) {
        // stays until the next press
    } else if ([role isEqualToString:@"hold"] || [role isEqualToString:@"act"] || [role isEqualToString:@"sprint"]) {
        [self letGo:button.press];
    }
    // one control at a time from the tray: it closes behind it
    if (button.tray) _trayOpen = NO;
}

#pragma mark Movement

// The thumb's push: right and forward positive, the pad's edge 1.
- (CGPoint)push:(BITFinger *)finger {
    CGFloat radius = [self padRect].size.width / 2;
    if (radius <= 0) return CGPointZero;
    return CGPointMake((finger.at.x - finger.origin.x) / radius, (finger.origin.y - finger.at.y) / radius);
}

// The D-pad's cell under the thumb: the forward diagonals only for a thumb that has been forward,
// the back corners not at all.
- (void)dpad:(CGPoint)v forward:(BOOL)forward x:(int *)x y:(int *)y {
    *x = (v.x > 1.0 / 3) - (v.x < -1.0 / 3);
    *y = (v.y > 1.0 / 3) - (v.y < -1.0 / 3);
    if (*x != 0 && *y != 0 && (*y < 0 || !forward)) *x = *y = 0;
}

- (void)move:(NSString *)direction on:(BOOL)on {
    NSDictionary *press = Table(_keys[direction]);
    if (on == (_movement[direction] != nil) || press == nil) return;
    if (on) {
        _movement[direction] = press;
        [self hold:press];
    } else {
        [self letGo:_movement[direction]];
        [_movement removeObjectForKey:direction];
    }
}

- (void)stick:(BITFinger *)finger {
    CGPoint v = [self push:finger];
    CGFloat length = hypot(v.x, v.y);
    BOOL dpad = _padView == nil;
    int x = 0, y = 0;
    BOOL ahead, far = NO;
    if (dpad) {
        [self dpad:v forward:finger.forward x:&x y:&y];
        ahead = x == 0 && y == 1;
    } else {
        if (length > 0.3) { // eight ways
            x = (v.x > 0.38 * length) - (v.x < -0.38 * length);
            y = (v.y > 0.38 * length) - (v.y < -0.38 * length);
        }
        ahead = length > 0.5 && v.y > kForward * length;
        far = length > ([_sprintDrag isEqualToString:@"far"] ? kSprintFar : kSprintRing);
    }
    // A quick push forward before this one makes a double tap.
    BOOL twice = _forwardTapped > 0 && finger.since - _forwardTapped < kDoubleTap;
    if (ahead) finger.forward = YES;

    [self move:@"forward" on:y > 0];
    [self move:@"back" on:y < 0];
    [self move:@"left" on:x < 0];
    [self move:@"right" on:x > 0];

    BOOL lock = !_sprintLocked && ahead
        && (dpad ? twice : ![_sprintDrag isEqualToString:@"off"] && (far || twice));
    if (lock) {
        _sprintLocked = YES;
        _forwardTapped = 0;
        if ([_sprintMode isEqualToString:@"game"]) [self tap:_keys[@"sprint"]];
        else [self hold:_keys[@"sprint"]];
        [self refresh];
    }
}

- (void)liftStick:(BITFinger *)finger {
    for (NSString *direction in _movement.allKeys) [self move:direction on:NO];
    BOOL locked = _sprintLocked;
    _forwardTapped = finger.forward && !locked && CACurrentMediaTime() - finger.since < kDoubleTap
        ? CACurrentMediaTime() : 0;
    if (locked) {
        _sprintLocked = NO;
        if ([_sprintMode isEqualToString:@"game"]) [self tap:_keys[@"sprint"]];
        else [self letGo:_keys[@"sprint"]];
    }
}

@end

#pragma mark - The hook

static const char kControls;
static __weak BITTouchView *current;

BOOL BITTouchShowBlock(BOOL show) {
    BITTouchView *controls = current;
    if (controls.superview == nil) return NO;
    [controls showBlock:show];
    return YES;
}

BOOL BITTouchTakesOver(UIViewController *controller) {
    SurfaceViewController *game = (SurfaceViewController *)controller;
    id state = objc_getAssociatedObject(game, &kControls);
    if (state != nil) {
        // Loaded again: the player opened the engine's controls editor. Theirs from here on.
        if ([state isKindOfClass:BITTouchView.class]) {
            [(BITTouchView *)state releaseAll];
            [(BITTouchView *)state removeFromSuperview];
            objc_setAssociatedObject(game, &kControls, NSNull.null, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        return NO;
    }
    const char *path = getenv("BLOCKINTOUCH_TOUCH");
    if (path == NULL) return NO;
    NSData *data = [NSData dataWithContentsOfFile:@(path)];
    NSDictionary *file = data ? Table([NSJSONSerialization JSONObjectWithData:data options:0 error:nil]) : nil;
    if (Number(file[@"version"]) != 1 || List(file[@"buttons"]) == nil) {
        NSLog(@"[Blockintouch] Can't read the touch controls at %s; using the engine's own", path);
        return NO;
    }

    [game.ctrlView removeAllButtons];
    game.edgeGesture.enabled = YES;
    BITTouchView *controls = [[BITTouchView alloc] initWithGame:game file:file];
    // over the engine's (empty) control layer, under its log, menu swipe and keyboard field
    [game.rootView insertSubview:controls aboveSubview:game.ctrlView];
    objc_setAssociatedObject(game, &kControls, controls, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    current = controls;
    NSLog(@"[Blockintouch] Touch controls: %@", file[@"layout"]);
    return YES;
}
