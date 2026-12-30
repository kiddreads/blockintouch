// Blockintouch: runs your own Minecraft for iOS inside Blockintouch, the way LiveContainer runs a guest
// app (LiveContainer, AGPL-3.0: LCBootstrap.m). Visible to Swift through the bridging header.

#import <Foundation/Foundation.h>
#import <Security/Security.h>
#import "../Vendor/LiveContainer/codesign/CodeSigner.h"

NS_ASSUME_NONNULL_BEGIN

/// The launch request Swift writes before relaunching (a plist), relative to the app's home folder.
extern NSString *const BTGuestRequestPath;
/// Why the last guest launch failed or stopped, for the launcher to show. Relative to home.
extern NSString *const BTGuestErrorPath;
/// Play-to-first-frame timing and in-game diagnostics the guest leaves for the launcher. Relative to home.
extern NSString *const BTGuestTimingPath;

/// Called first in main. If Blockintouch was relaunched to run a guest, runs it and never returns.
/// Returns when there is nothing to run, or when the guest couldn't start before anything was changed.
void BTGuestRunPendingIfNeeded(int argc, char *_Nullable *_Nonnull argv);

/// Opens Blockintouch again and ends this process: into the guest when a request is waiting,
/// otherwise back to the launcher.
void BTGuestRelaunch(void);

/// MH_EXECUTE → MH_DYLIB and the other load-command patches LiveContainer applies to the executable.
/// Returns an error message, or nil. `segCountMismatch` asks the boot for iOS 27's linkedit bypass.
NSString *_Nullable BTGuestPatchExecutable(NSString *executablePath, BOOL *segCountMismatch);
/// Marks arm64e slices of the bundle's libraries as LIB64, as LiveContainer does.
void BTGuestFixupARM64e(NSURL *bundleURL);
/// True when any slice still has FairPlay encryption (cryptid 1).
BOOL BTGuestMachOEncrypted(NSString *path);
/// True when the kernel accepts the file's code signature.
BOOL BTGuestSignatureValid(NSString *path);
/// The team this copy of Blockintouch is signed with, or nil (unsigned / simulator).
NSString *_Nullable BTGuestTeamIdentifier(void);
/// True when this process was signed with the boolean entitlement (increased-memory-limit, …).
BOOL BTGuestHasEntitlement(NSString *name);
/// True while a debugger has enabled JIT for this process.
BOOL BTGuestJITEnabled(void);

/// Minecraft's keychain group for a slot (0: shared by all versions, 1…15: one per version), and
/// whether this install was granted it.
NSString *_Nullable BTGuestMinecraftKeychainGroup(NSInteger slot);
BOOL BTGuestKeychainGroupAvailable(NSString *_Nullable group);

/// Self-test: loads a patched, signed stand-in program and returns what its main() returned
/// (42 means it ran with its initializer and arguments), or -1 with `error` set.
int BTGuestSelfTestRun(NSString *path, NSString *_Nullable *_Nullable error);

/// Boot steps, one line each with fsync, so a hard kill still leaves the last one (relative to home).
extern NSString *const BTGuestStepsPath;
/// Starts a new steps file (setting up, or a launch) with its first line.
void BTGuestStepsBegin(NSString *title);
void BTGuestStep(const char *step);
/// Crash capture for the game's process (BTCrash.m): signal and exception reports in Documents/Logs.
void BTGuestCrashInstall(NSString *home);
void BTGuestCrashFact(NSString *key, NSString *_Nullable value);
void BTGuestCrashWriteException(NSException *exception);

/// Security's private identity constructor (used by LiveContainer's PKCS#12 reader).
SecIdentityRef _Nullable SecIdentityCreate(CFAllocatorRef _Nullable allocator, SecCertificateRef certificate,
                                           SecKeyRef privateKey) CF_RETURNS_RETAINED;

NS_ASSUME_NONNULL_END
