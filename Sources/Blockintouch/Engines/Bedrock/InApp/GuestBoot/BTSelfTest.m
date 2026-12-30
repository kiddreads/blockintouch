// Blockintouch: the on-device self-test's load step. Loads a tiny stand-in program that was patched
// and signed exactly as Minecraft is (tools/bedrock-guest-test/guest.c, built into the app) and runs
// its main(), in the launcher's own process. Only called after the signature checked as valid, so a
// bad signature fails here with a message rather than ending the app.

#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#import "BTGuest.h"

int BTGuestSelfTestRun(NSString *path, NSString *_Nullable *_Nullable error) {
    const char *cpath = path.fileSystemRepresentation;
    uint32_t before = _dyld_image_count();
    void *handle = dlopen(cpath, RTLD_LAZY | RTLD_LOCAL | RTLD_FIRST);
    if (!handle) {
        const char *message = dlerror();
        if (error) *error = [NSString stringWithFormat:@"dlopen: %s", message ?: "failed"];
        return -1;
    }
    const struct mach_header_64 *header = NULL;
    NSString *resolved = path.stringByResolvingSymlinksInPath;
    for (uint32_t i = before; i < _dyld_image_count() && !header; i++) {
        NSString *name = @(_dyld_get_image_name(i));
        if ([name isEqualToString:path] || [name.stringByResolvingSymlinksInPath isEqualToString:resolved]) {
            header = (const struct mach_header_64 *)_dyld_get_image_header(i);
        }
    }
    if (!header) {
        if (error) *error = @"loaded, but its image wasn't found";
        return -1;
    }
    uint64_t entryoff = 0;
    const struct load_command *command = (const struct load_command *)(header + 1);
    for (uint32_t i = 0; i < header->ncmds; i++) {
        if (command->cmd == LC_MAIN) entryoff = ((const struct entry_point_command *)command)->entryoff;
        command = (const struct load_command *)((const char *)command + command->cmdsize);
    }
    if (!entryoff) {
        if (error) *error = @"no LC_MAIN entry point";
        return -1;
    }
    int (*entry)(int, char **, char **) = (void *)((const char *)header + entryoff);
    char *argv[] = {(char *)cpath, "--from-host", NULL};
    extern char **environ;
    return entry(2, argv, environ);
}
