// Checks Blockintouch's guest path on macOS (arm64): LiveContainer's executable patch (vendored,
// Engines/Bedrock/InApp/Vendor), then dlopen of the patched program and a jump to its LC_MAIN
// entry point with HOME set first, as LiveContainer's LCBootstrap.m does on the iPad.
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#import "LCMachOUtils.h"

static int failures = 0;
#define CHECK(cond, ...) do { if (cond) { printf("ok   "); } else { printf("FAIL "); failures++; } printf(__VA_ARGS__); printf("\n"); } while (0)

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc < 2) { fprintf(stderr, "usage: harness <guest executable copy>\n"); return 2; }
        const char *path = argv[1];

        BOOL load = argc > 2 && !strcmp(argv[2], "--load");
        if (!load) {
        __block uint32_t filetypeBefore = 0, filetypeAfter = 0;
        __block BOOL hasIDDylib = NO, pagezeroShrunk = NO, encrypted = YES;
        __block int result = -1;
        NSString *error = LCParseMachO(path, false, ^(const char *p, struct mach_header_64 *header, int fd, void *map) {
            if (header->cputype != CPU_TYPE_ARM64) return;
            filetypeBefore = header->filetype;
            // without the TweakLoader load command: there's no Documents/Tweaks next to it here
            result = LCPatchExecSlice(p, header, false);
            filetypeAfter = header->filetype;
            encrypted = LCIsMachOEncrypted(header);
            struct load_command *command = (struct load_command *)(header + 1);
            for (uint32_t i = 0; i < header->ncmds; i++) {
                if (command->cmd == LC_ID_DYLIB) hasIDDylib = YES;
                if (command->cmd == LC_SEGMENT_64) {
                    struct segment_command_64 *seg = (struct segment_command_64 *)command;
                    if (!strcmp(seg->segname, "__PAGEZERO") && seg->vmsize == 0x4000) pagezeroShrunk = YES;
                }
                command = (struct load_command *)((char *)command + command->cmdsize);
            }
        });
        CHECK(error == nil, "parse and patch (%s)", error.UTF8String ?: "no error");
        CHECK(filetypeBefore == MH_EXECUTE, "was MH_EXECUTE (%u)", filetypeBefore);
        CHECK(filetypeAfter == MH_DYLIB, "is MH_DYLIB after the patch (%u)", filetypeAfter);
        CHECK(hasIDDylib, "has LC_ID_DYLIB");
        CHECK(pagezeroShrunk, "__PAGEZERO shrunk to one page");
        CHECK(!encrypted, "not encrypted");
        // Only matters for LiveContainer's TweakLoader command (not injected in this check).
        printf("info no room for an extra load command: %s\n", (result & PATCH_EXEC_RESULT_NO_SPACE_FOR_TWEAKLOADER) ? "yes" : "no");
        printf("info segment count mismatch (iOS 27 bypass): %s\n", (result & PATCH_EXEC_RESULT_SEG_COUNT_MISMATCH) ? "yes" : "no");
        }

        // Patched, then signed (ad-hoc here, with the certificate on the iPad), then loaded.
        if (load) {
            setenv("HOME", "/tmp/blockintouch-guest-home", 1);
            uint32_t before = _dyld_image_count();
            void *handle = dlopen(path, RTLD_LAZY | RTLD_GLOBAL | RTLD_FIRST);
            CHECK(handle != NULL, "dlopen the patched program (%s)", handle ? "loaded" : dlerror());
            if (!handle) return 1;
            const struct mach_header_64 *header = NULL;
            for (uint32_t i = before; i < _dyld_image_count(); i++) {
                if (!strcmp(_dyld_get_image_name(i), path) || strstr(_dyld_get_image_name(i), "guest")) {
                    header = (const struct mach_header_64 *)_dyld_get_image_header(i);
                }
            }
            CHECK(header != NULL, "found its image");
            uint64_t entryoff = 0;
            const struct load_command *command = (const struct load_command *)(header + 1);
            for (uint32_t i = 0; header && i < header->ncmds; i++) {
                if (command->cmd == LC_MAIN) entryoff = ((const struct entry_point_command *)command)->entryoff;
                command = (const struct load_command *)((const char *)command + command->cmdsize);
            }
            CHECK(entryoff > 0, "LC_MAIN entry point at +0x%llx", entryoff);
            int (*guestMain)(int, char **, char **) = (void *)((const char *)header + entryoff);
            char *guestArgv[] = {(char *)path, "--from-host", NULL};
            extern char **environ;
            CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
            int code = guestMain(2, guestArgv, environ);
            CHECK(code == 42, "guest main returned %d (initializer ran, argv passed) in %.3f ms", code,
                  (CFAbsoluteTimeGetCurrent() - start) * 1000);
        }
        printf(failures ? "%d check(s) failed\n" : "all checks passed\n", failures);
        return failures ? 1 : 0;
    }
}
