// Blockintouch replacement for LiveContainer's LCSharedUtils.h (AGPL-3.0).
// Only what the vendored hooks call; implemented in GuestBoot/BTGuestBoot.m.
@import Foundation;

@interface LCSharedUtils : NSObject
/// The team the host app is signed with (com.apple.developer.team-identifier).
+ (NSString *)teamIdentifier;
/// Blockintouch has no store app group: an identifier no guest asks for.
+ (NSString *)appGroupID;
@end
