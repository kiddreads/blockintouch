// Vendored from LiveContainer (AGPL-3.0), modified for Blockintouch where marked.
@import Foundation;
#import "../utils.h"
#import "../LCSharedUtils.h"
#import "Tweaks.h"
#include "../../litehook/litehook.h"
#include "../LCMachOUtils.h"
#include <dlfcn.h>

BOOL isolateAppGroup = NO;
static NSString *extensionParentContainerPath;
void* webKitHeader = 0;
void NSFMGuestExtensionHooksInit(NSString *parentContainerPath) {
    extensionParentContainerPath = parentContainerPath;
    isolateAppGroup = [NSUserDefaults.guestContainerInfo[@"isolateAppGroup"] boolValue];
    swizzle(NSFileManager.class, @selector(containerURLForSecurityApplicationGroupIdentifier:), @selector(hook_containerURLForSecurityApplicationGroupIdentifier:));
}

void NSFMGuestHooksInit(void) {
    NSDictionary* infoDict = [NSUserDefaults guestContainerInfo];
    isolateAppGroup = [infoDict[@"isolateAppGroup"] boolValue];
    swizzle(NSFileManager.class, @selector(containerURLForSecurityApplicationGroupIdentifier:), @selector(hook_containerURLForSecurityApplicationGroupIdentifier:));
    // Blockintouch change: no -createDirectoryAtPath:… hook (LiveContainer's WebKit cookie fix).
    // It sits on a file I/O path, and Minecraft signs in through ASWebAuthenticationSession, which
    // keeps its cookies in Safari's process.
}

// NSFileManager simulate app group
@implementation NSFileManager(LiveContainerHooks)

- (nullable NSURL *)hook_containerURLForSecurityApplicationGroupIdentifier:(NSString *)groupIdentifier {
    // Blockintouch change: every app group lives inside the guest's own container.
    NSURL *result = [NSURL fileURLWithPath:[NSString stringWithFormat:@"%s/AppGroup/%@", getenv("HOME"), groupIdentifier]];
    [NSFileManager.defaultManager createDirectoryAtURL:[result URLByAppendingPathComponent:@"Library/Caches"] withIntermediateDirectories:YES attributes:nil error:nil];
    return result;
}

@end
