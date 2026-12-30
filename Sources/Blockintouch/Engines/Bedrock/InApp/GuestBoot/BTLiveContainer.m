// Blockintouch: the few things Blockintouch's Swift code asks of LiveContainer's code
// (Vendor/LiveContainer), and the Xbox sign-in log. AGPL-3.0.
//
// The sign-in log only records: which keychain calls failed and with which status, when the game
// starts a web sign-in and how it ended, and which links it opens or receives (scheme and host
// only, never tokens or account names). It is written to Documents/Logs/bedrock-signin.log in
// Blockintouch's own home, and folded into Blockintouch's log the next time the launcher opens.

#import <Foundation/Foundation.h>
#import <Security/Security.h>
#import <UIKit/UIKit.h>
#import <AuthenticationServices/AuthenticationServices.h>
#import <objc/runtime.h>
#include <fcntl.h>
#include <unistd.h>

#import "BTLiveContainer.h"
#import "../Vendor/LiveContainer/LiveContainer/LCSharedUtils.h"
#import "../Vendor/LiveContainer/LiveContainer/LCMachOUtils.h"
#import "../Vendor/LiveContainer/LiveContainer/utils.h"
#import "../Vendor/LiveContainer/LiveContainer/FoundationPrivate.h" // SecTask (private on iOS)
// LCUtils.h declares LiveContainer's NSUserDefaults category again, as upstream does
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wobjc-duplicate-category-definition"
#import "../Vendor/LiveContainer/LiveContainerSwiftUI/Utilities/LCUtils.h"
#import "../Vendor/LiveContainer/LiveContainerSwiftUI/Models/LCAppInfo.h"
#pragma clang diagnostic pop

NSString *const BTSignInLogPath = @"Documents/Logs/bedrock-signin.log";

// MARK: - Facts about this copy of Blockintouch

NSString *BTGuestTeamIdentifier(void) {
#if TARGET_OS_SIMULATOR
    return nil;
#else
    return [LCSharedUtils teamIdentifier];
#endif
}

BOOL BTGuestHasEntitlement(NSString *name) {
#if TARGET_OS_SIMULATOR
    return NO;
#else
    void *task = SecTaskCreateFromSelf(NULL);
    if (!task) return NO;
    CFTypeRef value = SecTaskCopyValueForEntitlement(task, (__bridge CFStringRef)name, NULL);
    CFRelease(task);
    BOOL granted = value && CFGetTypeID(value) == CFBooleanGetTypeID() && CFBooleanGetValue(value);
    if (value) CFRelease(value);
    return granted;
#endif
}

BOOL BTGuestJITEnabled(void) {
#if TARGET_OS_SIMULATOR
    return YES;
#else
    if (access("/var/mobile", R_OK) == 0) return YES;
    int flags = 0;
    csops(getpid(), 0, &flags, sizeof(flags));
    return (flags & CS_DEBUGGED) != 0;
#endif
}

BOOL BTGuestMachOEncrypted(NSString *path) {
    __block BOOL encrypted = NO;
    LCParseMachO(path.fileSystemRepresentation, true, ^(const char *p, struct mach_header_64 *header, int fd, void *map) {
        if (LCIsMachOEncrypted(header)) encrypted = YES;
    });
    return encrypted;
}

BOOL BTGuestSignatureValid(NSString *path) {
    return checkCodeSignature(path.fileSystemRepresentation);
}

NSString *BTGuestMinecraftKeychainGroup(NSInteger slot) {
    NSString *team = BTGuestTeamIdentifier();
    if (!team.length) return nil;
    // As SecItem.m names them (LiveContainer's com.kdt.livecontainer.shared[.N]).
    return slot <= 0 ? [team stringByAppendingString:@".com.blockintouch.minecraft"]
                     : [NSString stringWithFormat:@"%@.com.blockintouch.minecraft.%ld", team, (long)slot];
}

BOOL BTGuestKeychainGroupAvailable(NSString *group) {
    if (!group.length) return NO;
    NSDictionary *query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrAccount: @"NonExistentKey",
        (__bridge id)kSecAttrService: @"NonExistentService",
        (__bridge id)kSecAttrAccessGroup: group,
        (__bridge id)kSecReturnData: @NO,
    };
    return SecItemCopyMatching((__bridge CFDictionaryRef)query, NULL) != errSecMissingEntitlement;
}

NSString *BTDefaultKeychainAccessGroup(void) {
    static NSString *group;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // the way LCSharedUtils finds the team when the entitlement can't be read
        NSDictionary *query = @{
            (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
            (__bridge id)kSecAttrAccount: @"blockintouch.default-group",
            (__bridge id)kSecAttrService: @"",
            (__bridge id)kSecReturnAttributes: @YES,
        };
        CFDictionaryRef result = NULL;
        OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, (CFTypeRef *)&result);
        if (status == errSecItemNotFound) status = SecItemAdd((__bridge CFDictionaryRef)query, (CFTypeRef *)&result);
        if (status != errSecSuccess || !result) return;
        SecItemDelete((__bridge CFDictionaryRef)query);
        NSDictionary *attributes = (__bridge_transfer NSDictionary *)result;
        group = attributes[(__bridge id)kSecAttrAccessGroup];
    });
    return group;
}

// MARK: - LiveContainer's patching and signing

void BTPatchAndSign(NSString *bundlePath, BOOL forceSign, void (^completion)(BOOL, NSString *)) {
    LCAppInfo *info = [[LCAppInfo alloc] initWithBundlePath:bundlePath];
    [info patchExecAndSignIfNeedWithCompletionHandler:^(bool success, NSString *errorInfo) {
        completion(success, errorInfo);
    } progressHandler:^(NSProgress *progress) {} forceSign:forceSign];
}

void BTEnableSDKVersionSpoof(NSString *bundlePath) {
    LCAppInfo *info = [[LCAppInfo alloc] initWithBundlePath:bundlePath];
    info.spoofSDKVersion = true;
}

void BTSignFiles(NSArray<NSString *> *paths, void (^completion)(BOOL, NSString *)) {
    NSMutableArray<NSURL *> *urls = [NSMutableArray array];
    for (NSString *path in paths) [urls addObject:[NSURL fileURLWithPath:path]];
    NSProgress *progress = [LCUtils signFilesWithZSignWithURLs:urls completionHandler:^(BOOL success, NSError *error) {
        completion(success, error.localizedDescription);
    }];
    (void)progress;
}

NSString *BTCertificateTeam(NSData *data, NSString *password) {
    return [LCUtils getCertTeamIdWithKeyData:data password:password];
}

void BTCertificateCheck(void (^completion)(int, NSDate *, NSString *)) {
    [LCUtils validateCertificateWithCompletionHandler:^(int status, NSDate *expirationDate, NSString *organizationalUnitName, NSString *error) {
        completion(status, expirationDate, error);
    }];
}

void BTValidateJITLess(void (^completion)(BOOL, NSString *)) {
    [LCUtils validateJITLessSetupWithCompletionHandler:^(BOOL success, NSError *error) {
        completion(success, error.localizedDescription);
    }];
}

// MARK: - Sign-in log

static int logFD = -1;

void BTSignInLog(NSString *format, ...) {
    if (logFD < 0) return;
    va_list args;
    va_start(args, format);
    NSString *text = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    static NSDateFormatter *stamp;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        stamp = [NSDateFormatter new];
        stamp.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        stamp.dateFormat = @"HH:mm:ss.SSS";
    });
    NSString *line = [NSString stringWithFormat:@"%@ %@\n", [stamp stringFromDate:NSDate.date], text];
    NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
    write(logFD, data.bytes, data.length);
}

static NSString *describeURL(NSURL *url) {
    if (!url) return @"(none)";
    return [NSString stringWithFormat:@"%@://%@%@", url.scheme ?: @"?", url.host ?: @"", url.path.length ? url.path : @""];
}

void BTSignInLogKeychain(const char *function, CFDictionaryRef query, OSStatus status) {
    if (status == errSecSuccess || status == errSecItemNotFound || logFD < 0) return;
    NSDictionary *q = (__bridge NSDictionary *)query;
    id cls = q[(__bridge id)kSecClass];
    id service = q[(__bridge id)kSecAttrService];
    id label = q[(__bridge id)kSecAttrLabel];
    BTSignInLog(@"keychain: %s failed with %d (class %@, service %@, label %@)", function, (int)status,
                [cls isKindOfClass:NSString.class] ? cls : @"-",
                [service isKindOfClass:NSString.class] ? service : @"-",
                [label isKindOfClass:NSString.class] ? label : @"-");
}

// Observers only: each calls straight through to what it replaced.

static id (*origAuthInit)(id, SEL, NSURL *, NSString *, id);
static id btAuthInit(id self, SEL _cmd, NSURL *url, NSString *scheme, void (^completion)(NSURL *, NSError *)) {
    BTSignInLog(@"web sign-in: starts at %@, answers on %@://", describeURL(url), scheme ?: @"?");
    void (^wrapped)(NSURL *, NSError *) = completion ? ^(NSURL *callback, NSError *error) {
        if (error) BTSignInLog(@"web sign-in: ended with error %@ %ld", error.domain, (long)error.code);
        else BTSignInLog(@"web sign-in: answered %@", describeURL(callback));
        completion(callback, error);
    } : nil;
    return origAuthInit(self, _cmd, url, scheme, wrapped);
}

// iOS 17.4's form, with an ASWebAuthenticationSessionCallback instead of a scheme
static id (*origAuthInitCallback)(id, SEL, NSURL *, id, id);
static id btAuthInitCallback(id self, SEL _cmd, NSURL *url, id callback, void (^completion)(NSURL *, NSError *)) {
    BTSignInLog(@"web sign-in: starts at %@ (callback %@)", describeURL(url), callback ? NSStringFromClass([callback class]) : @"-");
    void (^wrapped)(NSURL *, NSError *) = completion ? ^(NSURL *answer, NSError *error) {
        if (error) BTSignInLog(@"web sign-in: ended with error %@ %ld", error.domain, (long)error.code);
        else BTSignInLog(@"web sign-in: answered %@", describeURL(answer));
        completion(answer, error);
    } : nil;
    return origAuthInitCallback(self, _cmd, url, callback, wrapped);
}

static BOOL (*origAuthStart)(id, SEL);
static BOOL btAuthStart(id self, SEL _cmd) {
    BOOL started = origAuthStart(self, _cmd);
    BTSignInLog(@"web sign-in: %@", started ? @"shown" : @"couldn't be shown");
    return started;
}

static void (*origOpenURL)(id, SEL, NSURL *, NSDictionary *, id);
static void btOpenURL(id self, SEL _cmd, NSURL *url, NSDictionary *options, void (^completion)(BOOL)) {
    BTSignInLog(@"game opens %@", describeURL(url));
    origOpenURL(self, _cmd, url, options, completion);
}

static void replace(Class cls, SEL selector, IMP replacement, IMP *original) {
    Method method = cls ? class_getInstanceMethod(cls, selector) : NULL;
    if (!method) return;
    *original = method_setImplementation(method, replacement);
}

void BTSignInLogInit(void) {
    const char *home = getenv("LC_HOME_PATH");
    if (!home) return;
    NSString *path = [@(home) stringByAppendingPathComponent:BTSignInLogPath];
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent
                            withIntermediateDirectories:YES attributes:nil error:nil];
    logFD = open(path.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC | O_APPEND, 0644);
    BTSignInLog(@"Minecraft starts (bundle %@, team %@)", NSBundle.mainBundle.bundleIdentifier ?: @"?", BTGuestTeamIdentifier() ?: @"?");

    replace(NSClassFromString(@"ASWebAuthenticationSession"), @selector(initWithURL:callbackURLScheme:completionHandler:),
            (IMP)btAuthInit, (IMP *)&origAuthInit);
    replace(NSClassFromString(@"ASWebAuthenticationSession"), NSSelectorFromString(@"initWithURL:callback:completionHandler:"),
            (IMP)btAuthInitCallback, (IMP *)&origAuthInitCallback);
    replace(NSClassFromString(@"ASWebAuthenticationSession"), @selector(start), (IMP)btAuthStart, (IMP *)&origAuthStart);
    replace(UIApplication.class, @selector(openURL:options:completionHandler:), (IMP)btOpenURL, (IMP *)&origOpenURL);
}
