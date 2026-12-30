// Performance: a lower render scale, for large frame-rate gains on a warm iPad. AGPL-3.0.
// "renderScale": percent of native resolution, 50…100 (presets 100, 85, 75, 60). The game's Metal view
// and layer are held to that scale, so the game renders fewer pixels and iOS scales them up.
// If taps land in the wrong place or the picture is cut off, set it back to 100.
#import <QuartzCore/QuartzCore.h>
#import "BTCommon.h"

static CGFloat ratio = 1;

// The screen's scale is read on the main thread only; until then nothing is clamped.
static CGFloat scaleLimit(void) {
    static CGFloat native;
    if (native <= 0 && NSThread.isMainThread) native = UIScreen.mainScreen.nativeScale;
    return native > 0 ? native * ratio : CGFLOAT_MAX;
}

// Asks the class, not the view: -setContentScaleFactor: can run while a view is still being set up.
static BOOL isMetalView(UIView *view) { return [[view.class layerClass] isSubclassOfClass:CAMetalLayer.class]; }

static void applyToViews(UIView *view) {
    if (isMetalView(view)) {
        CAMetalLayer *layer = (CAMetalLayer *)view.layer;
        view.contentScaleFactor = scaleLimit();
        // A size the layer derives from its scale has already followed. One the game set itself hasn't:
        // setting it again lets the hook clamp it. (Setting a derived one would stop it following.)
        CGSize size = layer.drawableSize;
        if (size.width > layer.bounds.size.width * scaleLimit() + 1) layer.drawableSize = size;
        BTTLog(@"Performance: %@ renders %.0f x %.0f", NSStringFromClass(view.class), layer.drawableSize.width, layer.drawableSize.height);
    }
    for (UIView *child in view.subviews) applyToViews(child);
}

void BTTInstallRenderScale(NSInteger percent) {
    if (percent >= 100 || percent <= 0) return;
    CGFloat wanted = MAX(50, percent) / 100.0;
    BOOL installed = ratio < 1;
    ratio = MIN(ratio, wanted);
    BTTLog(@"Performance: render scale %.0f%%", ratio * 100);
    if (installed) return; // the hooks read `ratio` each time

    // Clamping (not multiplying) keeps it stable when the game reads a value back and sets it again.
    // Called from the constructor, before the game makes its view, so classes aren't messaged here.
    SEL factor = @selector(setContentScaleFactor:);
    BTTHook(objc_getClass("UIView"), factor, ^id(IMP original) {
        return ^(UIView *view, CGFloat scale) {
            if (isMetalView(view)) scale = MIN(scale, scaleLimit());
            ((void (*)(id, SEL, CGFloat))original)(view, factor, scale);
        };
    });
    SEL contents = @selector(setContentsScale:);
    BTTHook(objc_getClass("CAMetalLayer"), contents, ^id(IMP original) {
        return ^(CAMetalLayer *layer, CGFloat scale) {
            ((void (*)(id, SEL, CGFloat))original)(layer, contents, MIN(scale, scaleLimit()));
        };
    });
    SEL drawable = @selector(setDrawableSize:);
    BTTHook(objc_getClass("CAMetalLayer"), drawable, ^id(IMP original) {
        return ^(CAMetalLayer *layer, CGSize size) {
            CGSize bounds = layer.bounds.size;
            CGFloat limit = scaleLimit(), width = bounds.width * limit, height = bounds.height * limit;
            if (width > 0 && height > 0 && (size.width > width + 1 || size.height > height + 1)) {
                CGFloat shrink = MIN(width / size.width, height / size.height);
                size = CGSizeMake(round(size.width * shrink), round(size.height * shrink));
            }
            ((void (*)(id, SEL, CGSize))original)(layer, drawable, size);
        };
    });

    BTTOnWindows(^(UIWindow *window) {
        static const void *done = &done;
        if (objc_getAssociatedObject(window, done) || !window.rootViewController) return;
        objc_setAssociatedObject(window, done, @YES, OBJC_ASSOCIATION_RETAIN);
        // after the game has built its view
        dispatch_async(dispatch_get_main_queue(), ^{
            BTTLog(@"Performance: applying to the game's views");
            applyToViews(window);
        });
    });
}

void BTTInstallPerformance(NSInteger defaultScale) {
    NSInteger percent = BTTInteger(@"renderScale", defaultScale);
    if (percent >= 100 || percent <= 0 || !BTTClaim("renderscale")) return;
    BTTInstallRenderScale(percent);
}
