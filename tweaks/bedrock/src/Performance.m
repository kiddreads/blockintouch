// Performance: a lower render scale, for large frame-rate gains on a warm iPad. AGPL-3.0.
// "renderScale": percent of native resolution, 50…100 (presets 100, 85, 75, 60). The game's Metal view
// and layer are held to that scale, so the game renders fewer pixels and iOS scales them up.
// If taps land in the wrong place or the picture is cut off, set it back to 100.
#import <QuartzCore/QuartzCore.h>
#import "BTCommon.h"

static CGFloat ratio = 1;

static CGFloat scaleLimit(void) { return UIScreen.mainScreen.nativeScale * ratio; }

static BOOL isMetalView(UIView *view) { return [view.layer isKindOfClass:CAMetalLayer.class]; }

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
    SEL factor = @selector(setContentScaleFactor:);
    __block IMP origFactor = NULL;
    origFactor = BTTReplace(UIView.class, factor, ^(UIView *view, CGFloat scale) {
        if (isMetalView(view)) scale = MIN(scale, scaleLimit());
        ((void (*)(id, SEL, CGFloat))origFactor)(view, factor, scale);
    });
    SEL contents = @selector(setContentsScale:);
    __block IMP origContents = NULL;
    origContents = BTTReplace(CAMetalLayer.class, contents, ^(CAMetalLayer *layer, CGFloat scale) {
        ((void (*)(id, SEL, CGFloat))origContents)(layer, contents, MIN(scale, scaleLimit()));
    });
    SEL drawable = @selector(setDrawableSize:);
    __block IMP origDrawable = NULL;
    origDrawable = BTTReplace(CAMetalLayer.class, drawable, ^(CAMetalLayer *layer, CGSize size) {
        CGSize bounds = layer.bounds.size;
        CGFloat width = bounds.width * scaleLimit(), height = bounds.height * scaleLimit();
        if (width > 0 && height > 0 && (size.width > width + 1 || size.height > height + 1)) {
            CGFloat shrink = MIN(width / size.width, height / size.height);
            size = CGSizeMake(round(size.width * shrink), round(size.height * shrink));
        }
        ((void (*)(id, SEL, CGSize))origDrawable)(layer, drawable, size);
    });

    BTTOnWindows(^(UIWindow *window) {
        static const void *done = &done;
        if (objc_getAssociatedObject(window, done) || !window.rootViewController) return;
        objc_setAssociatedObject(window, done, @YES, OBJC_ASSOCIATION_RETAIN);
        // after the game has built its view
        dispatch_async(dispatch_get_main_queue(), ^{ applyToViews(window); });
    });
}

void BTTInstallPerformance(NSInteger defaultScale) {
    NSInteger percent = BTTInteger(@"renderScale", defaultScale);
    if (percent >= 100 || percent <= 0 || !BTTClaim("renderscale")) return;
    BTTInstallRenderScale(percent);
}
