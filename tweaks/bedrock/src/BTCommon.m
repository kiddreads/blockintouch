// Blockintouch Bedrock tweaks: shared helpers. AGPL-3.0.
#import <QuartzCore/QuartzCore.h>
#import "BTCommon.h"
#include <fcntl.h>
#include <unistd.h>

BOOL BTTIsMinecraft(void) {
    NSBundle *bundle = NSBundle.mainBundle;
    // the executable name covers hosts that run the game under their own bundle identifier
    return [bundle.bundleIdentifier isEqualToString:@"com.mojang.minecraftpe"]
        || [bundle.executablePath.lastPathComponent isEqualToString:@"minecraftpe"];
}

static NSString *documentsFile(NSString *name) {
    return [[NSHomeDirectory() stringByAppendingPathComponent:@"Documents"] stringByAppendingPathComponent:name];
}

static NSMutableDictionary *fileSettings(void) {
    static NSMutableDictionary *file;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        file = [NSMutableDictionary dictionaryWithContentsOfFile:documentsFile(@"BedrockTweaks.plist")]
            ?: [NSMutableDictionary dictionary];
    });
    return file;
}

static id setting(NSString *key) {
    id value = fileSettings()[key] ?: [NSUserDefaults.standardUserDefaults objectForKey:[@"BTTweaks." stringByAppendingString:key]];
    return ([value isKindOfClass:NSNumber.class] || [value isKindOfClass:NSString.class]) ? value : nil;
}

BOOL BTTBool(NSString *key, BOOL fallback) {
    id value = setting(key);
    return value ? [value boolValue] : fallback;
}

double BTTDouble(NSString *key, double fallback) {
    id value = setting(key);
    return value ? [value doubleValue] : fallback;
}

void BTTSetSetting(NSString *key, id value) {
    NSMutableDictionary *file = fileSettings();
    file[key] = value;
    [NSFileManager.defaultManager createDirectoryAtPath:documentsFile(@"").stringByStandardizingPath
                            withIntermediateDirectories:YES attributes:nil error:nil];
    if (![file writeToFile:documentsFile(@"BedrockTweaks.plist") atomically:YES]) BTTLog(@"Couldn't save %@", key);
}

NSInteger BTTInteger(NSString *key, NSInteger fallback) {
    id value = setting(key);
    return value ? [value integerValue] : fallback;
}

NSString *BTTString(NSString *key, NSString *fallback) {
    id value = setting(key);
    if ([value isKindOfClass:NSNumber.class]) value = [value stringValue];
    return value ? [value lowercaseString] : fallback;
}

static BOOL logToFile;

void BTTStartLog(void) {
    logToFile = BTTBool(@"log", YES);
    if (logToFile && BTTClaim("log")) {
        [NSFileManager.defaultManager removeItemAtPath:documentsFile(@"BedrockTweaks.log") error:nil];
    }
}

void BTTLog(NSString *format, ...) {
    va_list arguments;
    va_start(arguments, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:arguments];
    va_end(arguments);
    NSLog(@"[BedrockTweaks] %@", message);
    if (!logToFile) return;
    int fd = open(documentsFile(@"BedrockTweaks.log").fileSystemRepresentation, O_WRONLY | O_APPEND | O_CREAT, 0644);
    if (fd < 0) return;
    NSData *line = [[NSString stringWithFormat:@"%@ %@\n", NSDate.date, message] dataUsingEncoding:NSUTF8StringEncoding];
    (void)write(fd, line.bytes, line.length);
    close(fd);
}

// Process-wide flags shared by the dylibs, kept in the environment. The process id is the value, so
// one inherited from another process doesn't count.
static BOOL flagged(const char *prefix, const char *feature, BOOL set) {
    char name[64], pid[16];
    snprintf(name, sizeof(name), "BT_BEDROCK_%s%s", prefix, feature);
    snprintf(pid, sizeof(pid), "%d", getpid());
    const char *current = getenv(name);
    BOOL had = current && strcmp(current, pid) == 0;
    if (set && !had) setenv(name, pid, 1);
    return had;
}

BOOL BTTClaim(const char *feature) { return !flagged("", feature, YES); }
void BTTWant(const char *feature) { flagged("WANT_", feature, YES); }
BOOL BTTWanted(const char *feature) { return flagged("WANT_", feature, NO); }

IMP BTTReplace(Class cls, SEL sel, id block) {
    Method method = cls ? class_getInstanceMethod(cls, sel) : NULL;
    if (!method) return NULL;
    IMP previous = method_getImplementation(method);
    IMP replacement = imp_implementationWithBlock(block);
    if (!class_addMethod(cls, sel, replacement, method_getTypeEncoding(method))) {
        method_setImplementation(class_getInstanceMethod(cls, sel), replacement);
    }
    return previous;
}

void BTTWhenActive(void (^block)(void)) {
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification object:nil
                                                     queue:NSOperationQueue.mainQueue
                                                usingBlock:^(NSNotification *note) { block(); }];
    dispatch_async(dispatch_get_main_queue(), ^{
        if (UIApplication.sharedApplication && UIApplication.sharedApplication.applicationState == UIApplicationStateActive) block();
    });
}

NSArray<UIWindow *> *BTTWindows(void) {
    NSMutableArray<UIWindow *> *windows = [NSMutableArray array];
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:UIWindowScene.class]) [windows addObjectsFromArray:((UIWindowScene *)scene).windows];
    }
    if (!windows.count) {
        id delegate = UIApplication.sharedApplication.delegate;
        UIWindow *window = [delegate respondsToSelector:@selector(window)] ? [delegate window] : nil;
        if (window) [windows addObject:window];
    }
    return windows;
}

UIWindow *BTTGameWindow(void) {
    UIWindow *fallback = nil;
    for (UIWindow *window in BTTWindows()) {
        if (window.windowLevel != UIWindowLevelNormal || window.hidden) continue;
        if (window.isKeyWindow) return window;
        fallback = fallback ?: window;
    }
    return fallback;
}

void BTTOnWindows(void (^block)(UIWindow *window)) {
    [NSNotificationCenter.defaultCenter addObserverForName:UIWindowDidBecomeKeyNotification object:nil
                                                     queue:nil usingBlock:^(NSNotification *note) {
        UIWindow *window = note.object;
        if ([window isKindOfClass:UIWindow.class] && window.windowLevel == UIWindowLevelNormal) block(window);
    }];
    BTTWhenActive(^{
        for (UIWindow *window in BTTWindows()) {
            if (window.windowLevel == UIWindowLevelNormal) block(window);
        }
    });
}

// A wrapper remembers every caller already inside it, so two callers never wrap each other again.
static id marked(id handler, id inner, const void *key) {
    const void *slot = sel_registerName("btt_wrappedBy"); // the same pointer in every dylib
    NSSet *marks = (inner ? objc_getAssociatedObject(inner, slot) : nil) ?: [NSSet set];
    objc_setAssociatedObject(handler, slot, [marks setByAddingObject:[NSValue valueWithPointer:key]],
                             OBJC_ASSOCIATION_RETAIN);
    return handler;
}

static BOOL wrappedBy(id handler, const void *key) {
    return [objc_getAssociatedObject(handler, sel_registerName("btt_wrappedBy"))
        containsObject:[NSValue valueWithPointer:key]];
}

void BTTWrapHandler(id object, SEL getter, SEL setter, const void *key, id (^wrap)(id handler)) {
    static NSMutableSet *hooked;
    if (!hooked) hooked = [NSMutableSet set];
    if (!object) return;
    Class cls = object_getClass(object);
    NSString *name = [NSString stringWithFormat:@"%@ %@ %p", NSStringFromClass(cls), NSStringFromSelector(setter), key];
    if (![hooked containsObject:name]) {
        [hooked addObject:name];
        __block IMP original = NULL;
        original = BTTReplace(cls, setter, ^(id me, id handler) {
            if (handler && !wrappedBy(handler, key)) handler = marked([wrap(handler) copy], handler, key);
            ((void (*)(id, SEL, id))original)(me, setter, handler);
        });
    }
    id current = ((id (*)(id, SEL))objc_msgSend)(object, getter);
    if (current && wrappedBy(current, key)) return;
    ((void (*)(id, SEL, id))objc_msgSend)(object, setter, marked([wrap(current) copy], current, key));
}

// An object every dylib can reach: a selector's address and a system class are the same in all.
void BTTSetFrameCap(NSInteger fps) {
    objc_setAssociatedObject(CADisplayLink.class, sel_registerName("btt_frameCap"), @(fps), OBJC_ASSOCIATION_RETAIN);
}

NSInteger BTTFrameCap(void) {
    return [objc_getAssociatedObject(CADisplayLink.class, sel_registerName("btt_frameCap")) integerValue];
}
