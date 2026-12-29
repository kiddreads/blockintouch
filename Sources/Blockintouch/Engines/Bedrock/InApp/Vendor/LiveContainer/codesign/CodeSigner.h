// Blockintouch: on-device signing of guest binaries, from LiveContainer's codesign (AGPL-3.0).
#import <Foundation/Foundation.h>
#import <Security/Security.h>

NS_ASSUME_NONNULL_BEGIN

@interface BTCodeSigner : NSObject
/// Signs every arm64 Mach-O in the bundle, deepest first, with the identity (Security's SecCodeSigner).
+ (BOOL)signBundleAtURL:(NSURL *)bundleURL identity:(SecIdentityRef)identity identifier:(NSString *)identifier error:(NSError **)error
    NS_SWIFT_NAME(signBundle(at:identity:identifier:));
/// Signs one Mach-O file (a tweak .dylib).
+ (BOOL)signFileAtURL:(NSURL *)fileURL identity:(SecIdentityRef)identity identifier:(NSString *)identifier error:(NSError **)error
    NS_SWIFT_NAME(signFile(at:identity:identifier:));
/// The certificate's organisational unit: the Apple team id.
+ (nullable NSString *)teamOfIdentity:(SecIdentityRef)identity NS_SWIFT_NAME(team(of:));
+ (nullable NSDate *)expiryOfIdentity:(SecIdentityRef)identity NS_SWIFT_NAME(expiry(of:));
@end

NS_ASSUME_NONNULL_END
