// A finger made in software, delivered the way a real one is: a UITouch in a UITouchesEvent, with the
// digitizer event UIKit expects, sent through -[UIApplication sendEvent:]. So it passes the window,
// gesture recognizers and the responder chain like any touch, whichever of those the game reads. AGPL-3.0.
//
// The calls are private UIKit and IOKit ones, used inside this app only (the approach the KIF testing
// framework takes). If any is missing, BTTTouchBegin returns nil and the caller falls back.
#include <dlfcn.h>
#include <mach/mach_time.h>
#import "BTCommon.h"

typedef const void *HIDEvent;

static struct {
    // the time is an AbsoluteTime, which is passed like a 64-bit integer
    HIDEvent (*hand)(CFAllocatorRef, uint64_t, uint32_t type, uint32_t index, uint32_t identity, uint32_t mask,
                     uint32_t buttons, double x, double y, double z, double pressure, double barrel,
                     Boolean range, Boolean touch, uint32_t options);
    HIDEvent (*finger)(CFAllocatorRef, uint64_t, uint32_t index, uint32_t identity, uint32_t mask, double x,
                       double y, double z, double pressure, double twist, double minorRadius, double majorRadius,
                       double quality, double density, double irregularity, Boolean range, Boolean touch,
                       uint32_t options);
    void (*setInteger)(HIDEvent, uint32_t field, int value);
    void (*append)(HIDEvent, HIDEvent child);
} hid;

enum {
    HandTransducer = 3,
    RangeMask = 1,
    TouchMask = 2,
    DisplayIntegratedField = (11 << 16) + 25, // the digitizer event type's 26th field
};

static const void *eventKey = &eventKey;

static BOOL has(Class cls, NSString *selector) {
    return cls && [cls instancesRespondToSelector:NSSelectorFromString(selector)];
}

static BOOL available(void) {
    static BOOL ok;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *kit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY);
        if (!kit) return;
        hid.hand = dlsym(kit, "IOHIDEventCreateDigitizerEvent");
        hid.finger = dlsym(kit, "IOHIDEventCreateDigitizerFingerEventWithQuality");
        hid.setInteger = dlsym(kit, "IOHIDEventSetIntegerValue");
        hid.append = dlsym(kit, "IOHIDEventAppendEvent");
        Class events = NSClassFromString(@"UITouchesEvent");
        ok = hid.hand && hid.finger && hid.setInteger && hid.append
            && has(UITouch.class, @"setWindow:") && has(UITouch.class, @"setView:")
            && has(UITouch.class, @"setTapCount:") && has(UITouch.class, @"_setLocationInWindow:resetPrevious:")
            && has(UITouch.class, @"setPhase:") && has(UITouch.class, @"setTimestamp:")
            && has(UITouch.class, @"_setHidEvent:") && has(events, @"_init") && has(events, @"_clearTouches")
            && has(events, @"_addTouch:forDelayedDelivery:") && has(events, @"_setHIDEvent:");
        if (!ok) BTTLog(@"Touch: this iOS lacks what a real touch needs; using direct delivery");
    });
    return ok;
}

/// An event of our own: the app's shared one holds the player's fingers, which must be left alone.
static UIEvent *newEvent(void) {
    id allocated = [NSClassFromString(@"UITouchesEvent") alloc];
    void *made = ((void *(*)(void *, SEL))objc_msgSend)((__bridge_retained void *)allocated, NSSelectorFromString(@"_init"));
    return (__bridge_transfer UIEvent *)made;
}

static void deliver(UITouch *touch, UIEvent *event, CGPoint point, BOOL down) {
    uint64_t now = mach_absolute_time();
    HIDEvent hand = hid.hand(kCFAllocatorDefault, now, HandTransducer, 0, 0, TouchMask, 0, 0, 0, 0, 0, 0, false, true, 0);
    HIDEvent finger = hid.finger(kCFAllocatorDefault, now, 1, 2, RangeMask | TouchMask, point.x, point.y, 0, 0, 0,
                                 5, 5, 1, 1, 1, down, down, 0);
    hid.setInteger(hand, DisplayIntegratedField, 1);
    hid.setInteger(finger, DisplayIntegratedField, 1);
    hid.append(hand, finger);
    ((void (*)(id, SEL, HIDEvent))objc_msgSend)(touch, NSSelectorFromString(@"_setHidEvent:"), hand);
    ((void (*)(id, SEL))objc_msgSend)(event, NSSelectorFromString(@"_clearTouches"));
    ((void (*)(id, SEL, id, BOOL))objc_msgSend)(event, NSSelectorFromString(@"_addTouch:forDelayedDelivery:"), touch, NO);
    ((void (*)(id, SEL, HIDEvent))objc_msgSend)(event, NSSelectorFromString(@"_setHIDEvent:"), hand);
    CFRelease(finger);
    CFRelease(hand);
    [UIApplication.sharedApplication sendEvent:event];
}

static void set(UITouch *touch, NSString *setter, NSInteger value) {
    ((void (*)(id, SEL, NSInteger))objc_msgSend)(touch, NSSelectorFromString(setter), value);
}

static void stamp(UITouch *touch, CGPoint point, UITouchPhase phase, BOOL first) {
    ((void (*)(id, SEL, CGPoint, BOOL))objc_msgSend)(touch, NSSelectorFromString(@"_setLocationInWindow:resetPrevious:"),
                                                     point, first);
    set(touch, @"setPhase:", phase);
    ((void (*)(id, SEL, NSTimeInterval))objc_msgSend)(touch, NSSelectorFromString(@"setTimestamp:"),
                                                      NSProcessInfo.processInfo.systemUptime);
}

UITouch *BTTTouchBegin(UIWindow *window, CGPoint point, UIView *view) {
    if (!UIApplication.sharedApplication || !available()) return nil;
    @try {
        UIEvent *event = newEvent();
        if (!event) return nil;
        BTTMarkSynthetic(event);
        UITouch *touch = [UITouch new];
        // the window first: setting it resets other fields
        ((void (*)(id, SEL, id))objc_msgSend)(touch, NSSelectorFromString(@"setWindow:"), window);
        set(touch, @"setTapCount:", 1);
        stamp(touch, point, UITouchPhaseBegan, YES);
        ((void (*)(id, SEL, id))objc_msgSend)(touch, NSSelectorFromString(@"setView:"), view);
        SEL gestureView = NSSelectorFromString(@"setGestureView:");
        if ([touch respondsToSelector:gestureView]) ((void (*)(id, SEL, id))objc_msgSend)(touch, gestureView, view);
        SEL firstForView = NSSelectorFromString(@"_setIsFirstTouchForView:");
        if ([touch respondsToSelector:firstForView]) ((void (*)(id, SEL, BOOL))objc_msgSend)(touch, firstForView, YES);
        objc_setAssociatedObject(touch, eventKey, event, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        deliver(touch, event, point, YES);
        return touch;
    } @catch (NSException *exception) {
        BTTLog(@"Touch: system delivery failed, %@: %@", exception.name, exception.reason);
        return nil;
    }
}

BOOL BTTTouchEnd(UITouch *touch) {
    UIEvent *event = objc_getAssociatedObject(touch, eventKey);
    if (!event) return NO; // not one of these
    objc_setAssociatedObject(touch, eventKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    @try {
        CGPoint point = [touch locationInView:nil];
        stamp(touch, point, UITouchPhaseEnded, NO);
        deliver(touch, event, point, NO);
    } @catch (NSException *exception) {
        BTTLog(@"Touch: couldn't lift, %@: %@", exception.name, exception.reason);
    }
    return YES;
}
