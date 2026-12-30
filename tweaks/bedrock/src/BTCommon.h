// Blockintouch Bedrock tweaks: shared helpers. AGPL-3.0.
// Every dylib compiles its own copy, so nothing here is exported (-fvisibility=hidden) and the few
// Objective-C classes are renamed per dylib with BT_CLASS().
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

#define BT_PASTE_(a, b) a##_##b
#define BT_PASTE(a, b) BT_PASTE_(a, b)
#define BT_CLASS(name) BT_PASTE(name, BT_SUFFIX)

/// True in Minecraft for iOS only, so a global tweak folder can't change other apps.
BOOL BTTIsMinecraft(void);

/// Settings: Documents/BedrockTweaks.plist, then NSUserDefaults "BTTweaks.<key>", then `fallback`.
BOOL BTTBool(NSString *key, BOOL fallback);
double BTTDouble(NSString *key, double fallback);
/// Saves a setting to the plist; this dylib sees it at once, the rest at the next launch.
void BTTSetSetting(NSString *key, id value);
NSInteger BTTInteger(NSString *key, NSInteger fallback);
NSString *BTTString(NSString *key, NSString *fallback);

/// NSLog, plus Documents/BedrockTweaks.log (started fresh every launch, synchronous so it survives a crash).
void BTTLog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);

/// True the first time per process: keeps Essentials and a single tweak from both hooking.
BOOL BTTClaim(const char *feature);

/// Dylibs that share an overlay say what they want; the one that claimed it draws all of it.
void BTTWant(const char *feature);
BOOL BTTWanted(const char *feature);

/// Replaces (or adds, when inherited) `sel` on `cls` with the block that `make` returns. `make` gets
/// the previous implementation *before* the swap, so a call on another thread can't find it missing.
/// Returns NO, and doesn't call `make`, when the class has no such method.
BOOL BTTHook(Class cls, SEL sel, id (^make)(IMP original));

/// The launch guard: the first dylib starts the log and, if the last launch died within 15 seconds,
/// sets BTTWanted("safe") so that nothing is installed, and says so once.
void BTTGuardBegin(void);
/// Runs `block` once on the main thread, when the app has finished launching.
void BTTAtLaunch(dispatch_block_t block);
/// Logs one install step around `block`, and keeps an Objective-C exception in it from ending the game.
void BTTStep(NSString *name, dispatch_block_t block);

/// Runs `block` on the main thread now if the app is active, and each time it becomes active.
void BTTWhenActive(void (^block)(void));
/// Runs `block` for each normal-level window when it becomes key and when the app becomes active.
void BTTOnWindows(void (^block)(UIWindow *window));
NSArray<UIWindow *> *BTTWindows(void);
UIWindow *BTTGameWindow(void);

/// Makes `setter` wrap whatever block the game installs, then re-installs the current one.
/// `key` tells one caller's wrappers from another's.
void BTTWrapHandler(id object, SEL getter, SEL setter, const void *key, id (^wrap)(id handler));

/// BatterySaver's frame limit, shared by every dylib so that it wins over Hz120; 0 is none.
void BTTSetFrameCap(NSInteger fps);
NSInteger BTTFrameCap(void);

void BTTInstallHz120(void);
void BTTInstallNoDimming(void);
void BTTInstallFullScreen(void);
void BTTInstallInput(void);
void BTTInstallAudio(void);
void BTTInstallThermal(void);
void BTTInstallPerformance(NSInteger defaultScale);
/// Holds the game's Metal views to `percent` of native resolution (the lowest asked for wins).
void BTTInstallRenderScale(NSInteger percent);
/// Frame pacing and render scale swaps, early; BTTStartBatterySaver does the rest once the app has launched.
void BTTInstallBatterySaver(NSString *defaultMode);
void BTTStartBatterySaver(void);
void BTTInstallShareWorlds(void);
void BTTInstallHUD(BOOL onByDefault);
void BTTInstallPvP(BOOL onByDefault);
void BTTInstallTouchTuning(void);
void BTTInstallLowLatency(void);
void BTTInstallControls(BOOL buttonsByDefault, BOOL autoTapByDefault, BOOL featuresMenu);

/// A real touch at `point` (window coordinates) on `view`, sent through the app's event path; nil when
/// this iOS can't make one. BTTTouchEnd lifts it, and returns NO for a touch it didn't make.
UITouch *BTTTouchBegin(UIWindow *window, CGPoint point, UIView *view);
BOOL BTTTouchEnd(UITouch *touch);

// Marks the tweaks' own events, so no tweak takes them for the player's. A selector is the same address
// in every dylib, which makes it a key they all share.
static inline void BTTMarkSynthetic(UIEvent *event) {
    objc_setAssociatedObject(event, sel_registerName("btt_synthetic"), @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static inline BOOL BTTIsSynthetic(UIEvent *event) {
    return objc_getAssociatedObject(event, sel_registerName("btt_synthetic")) != nil;
}
