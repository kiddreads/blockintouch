// Blockintouch Bedrock tweaks: shared helpers. AGPL-3.0.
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

static id setting(NSString *key) {
    static NSDictionary *file;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        file = [NSDictionary dictionaryWithContentsOfFile:documentsFile(@"BedrockTweaks.plist")];
    });
    id value = file[key] ?: [NSUserDefaults.standardUserDefaults objectForKey:[@"BTTweaks." stringByAppendingString:key]];
    return ([value isKindOfClass:NSNumber.class] || [value isKindOfClass:NSString.class]) ? value : nil;
}

BOOL BTTBool(NSString *key, BOOL fallback) {
    id value = setting(key);
    return value ? [value boolValue] : fallback;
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

BOOL BTTClaim(const char *feature) {
    char name[64];
    snprintf(name, sizeof(name), "BT_BEDROCK_%s", feature);
    // the process id guards against a value inherited from a parent process
    char pid[16];
    snprintf(pid, sizeof(pid), "%d", getpid());
    const char *current = getenv(name);
    if (current && strcmp(current, pid) == 0) return NO;
    setenv(name, pid, 1);
    return YES;
}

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
