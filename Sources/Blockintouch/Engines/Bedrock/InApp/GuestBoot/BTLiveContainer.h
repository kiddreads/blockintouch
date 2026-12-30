// Blockintouch: the few things Blockintouch's Swift code asks of LiveContainer's code
// (Vendor/LiveContainer), and the Xbox sign-in log. AGPL-3.0.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// LiveContainer's entry point (Vendor/LiveContainer/LiveContainer/LCBootstrap.m): runs the selected
/// guest, or starts Blockintouch's launcher (BlockintouchLauncherMain).
int LiveContainerMain(int argc, char *_Nullable argv[_Nonnull]);

/// The team this copy of Blockintouch is signed with (LCSharedUtils.teamIdentifier), or nil.
NSString *_Nullable BTGuestTeamIdentifier(void);
/// True when this process was signed with the boolean entitlement (increased-memory-limit, …).
BOOL BTGuestHasEntitlement(NSString *name);
/// True while a debugger has enabled JIT for this process (LiveContainer's checkJITEnabled).
BOOL BTGuestJITEnabled(void);
/// True when any slice still has FairPlay encryption (cryptid 1).
BOOL BTGuestMachOEncrypted(NSString *path);
/// True when the kernel accepts the file's code signature (LiveContainer's checkCodeSignature).
BOOL BTGuestSignatureValid(NSString *path);
/// Minecraft's keychain group for a slot (0: shared by all versions, 1…15: one per version), and
/// whether this install was granted it.
NSString *_Nullable BTGuestMinecraftKeychainGroup(NSInteger slot);
BOOL BTGuestKeychainGroupAvailable(NSString *_Nullable group);
/// The keychain access group items go to when none is given (this app's first granted group).
NSString *_Nullable BTDefaultKeychainAccessGroup(void);

/// LiveContainer's LCAppInfo patchExecAndSignIfNeed (patch the program, then sign with ZSign when
/// a certificate is imported), for a Minecraft bundle. Calls back on any thread.
void BTPatchAndSign(NSString *bundlePath, BOOL forceSign, void (^completion)(BOOL success, NSString *_Nullable error));
/// LCAppInfo setSpoofSDKVersion:YES, which LiveContainer turns on for every newly installed app.
void BTEnableSDKVersionSpoof(NSString *bundlePath);
/// LiveContainer's signFilesWithZSign (tweaks). Calls back on any thread.
void BTSignFiles(NSArray<NSString *> *paths, void (^completion)(BOOL success, NSString *_Nullable error));
/// The certificate's team (ZSigner getTeamIdWithCert), or nil when it can't be opened.
NSString *_Nullable BTCertificateTeam(NSData *data, NSString *password);
/// LiveContainer's validateCertificate: status 0 valid, 1 revoked, 2 problem; expiry when known.
void BTCertificateCheck(void (^completion)(int status, NSDate *_Nullable expires, NSString *_Nullable error));
/// LiveContainer's validateJITLessSetup (signs TestJITLess.dylib and checks iOS accepts it).
void BTValidateJITLess(void (^completion)(BOOL success, NSString *_Nullable error));

/// Where the game's process notes what Xbox sign-in does, relative to Blockintouch's home.
extern NSString *const BTSignInLogPath;
/// Starts the sign-in notes (called by LCBootstrap before the guest's code loads).
void BTSignInLogInit(void);
void BTSignInLog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
/// One keychain call's outcome (from LiveContainer's SecItem hooks); success and "not found" aren't noted.
void BTSignInLogKeychain(const char *function, CFDictionaryRef _Nullable query, OSStatus status);

NS_ASSUME_NONNULL_END
