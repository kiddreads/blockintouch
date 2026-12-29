// Blockintouch: what Minecraft for iOS needs to run as Blockintouch's guest. AGPL-3.0.
//
// Minecraft expects things only the App Store copy has: a Game Center entitlement and working
// in-app purchases. Running inside Blockintouch it has neither, so they are turned off quietly,
// the way the game already behaves for a player who is signed out of Game Center.

#import <Foundation/Foundation.h>
#import <objc/runtime.h>

void BTMinecraftHooksInit(void);

/// Game Center: answer "not signed in" at once instead of showing its sign-in sheet, which fails
/// without the entitlement. Minecraft keeps working; achievements come from Xbox Live anyway.
static void (*origSetAuthenticateHandler)(id, SEL, id);
static void btSetAuthenticateHandler(id self, SEL _cmd, void (^handler)(id viewController, NSError *error)) {
    if (!handler) return;
    NSError *error = [NSError errorWithDomain:@"GKErrorDomain" code:15 /* GKErrorNotSupported */
                                     userInfo:@{NSLocalizedDescriptionKey: @"Game Center isn't available inside Blockintouch."}];
    dispatch_async(dispatch_get_main_queue(), ^{ handler(nil, error); });
}

/// In-app purchases can't complete for a copy Blockintouch signed: say so up front, as when
/// purchases are turned off in Screen Time, so the store doesn't start one that fails half-way.
static BOOL btCanMakePayments(id self, SEL _cmd) { return NO; }

static void replaceInstance(Class cls, SEL selector, IMP replacement, IMP *original) {
    Method method = cls ? class_getInstanceMethod(cls, selector) : NULL;
    if (!method) return;
    IMP previous = method_setImplementation(method, replacement);
    if (original) *original = previous;
}

void BTMinecraftHooksInit(void) {
    Class localPlayer = NSClassFromString(@"GKLocalPlayer");
    replaceInstance(localPlayer, NSSelectorFromString(@"setAuthenticateHandler:"),
                    (IMP)btSetAuthenticateHandler, (IMP *)&origSetAuthenticateHandler);

    Class paymentQueue = NSClassFromString(@"SKPaymentQueue");
    if (paymentQueue) {
        Method method = class_getClassMethod(paymentQueue, NSSelectorFromString(@"canMakePayments"));
        if (method) method_setImplementation(method, (IMP)btCanMakePayments);
    }
}
