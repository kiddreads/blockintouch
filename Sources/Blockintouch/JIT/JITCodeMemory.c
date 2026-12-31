// Does JIT actually work? AGPL-3.0.
//
// The test maps code memory the way the bundled Java does on iOS 26 and later
// (-XX:+MirrorMappedCodeCache): a read/execute mapping, and a second, writable view of the same
// pages made with vm_remap. It then writes a two-instruction function and calls it.
// Asking for one page that is writable and executable (mmap with MAP_JIT) says nothing here:
// iOS keeps that for apps with Apple's dynamic-codesigning entitlement.

#include <libkern/OSCacheControl.h>
#include <mach/mach.h>
#include <pthread.h>
#include <setjmp.h>
#include <signal.h>
#include <stddef.h>
#include <stdint.h>
#include <sys/mman.h>
#include <unistd.h>

static sigjmp_buf recover;
static pthread_t tester;
static const int caught[] = { SIGSEGV, SIGBUS, SIGILL, SIGTRAP };
static struct sigaction previous[4];

static void fault(int signal) {
    if (pthread_equal(pthread_self(), tester)) siglongjmp(recover, signal);
    // another thread's fault: put its handler back, and the instruction faults again into it
    for (int i = 0; i < 4; i++) {
        if (caught[i] == signal) sigaction(signal, &previous[i], NULL);
    }
}

/// 0 works; 1 no executable mapping; 2 no second view; 3 the view can't be made writable;
/// 4 writing or running the code faulted; 5 it ran but answered wrong.
/// Only call it while the process is marked debugged and no debugger is attached (a fault would
/// stop in the debugger), and not on TXM devices (they end the app). One thread at a time.
__attribute__((used, visibility("default")))
int bit_jit_code_memory(void) {
    size_t size = (size_t)getpagesize();
    void *code = mmap(NULL, size, PROT_READ | PROT_EXEC, MAP_PRIVATE | MAP_ANON, -1, 0);
    if (code == MAP_FAILED) return 1;

    int result = 0;
    vm_address_t writable = 0;
    vm_prot_t current, maximum;
    if (vm_remap(mach_task_self(), &writable, size, 0, VM_FLAGS_ANYWHERE, mach_task_self(), (vm_address_t)code,
                 FALSE, &current, &maximum, VM_INHERIT_NONE) != KERN_SUCCESS) {
        result = 2;
    } else if (vm_protect(mach_task_self(), writable, size, FALSE, VM_PROT_READ | VM_PROT_WRITE) != KERN_SUCCESS) {
        result = 3;
    } else {
        struct sigaction action = { 0 };
        action.sa_handler = fault;
        sigemptyset(&action.sa_mask);
        tester = pthread_self();
        for (int i = 0; i < 4; i++) sigaction(caught[i], &action, &previous[i]);
        if (sigsetjmp(recover, 1) == 0) {
            uint32_t *out = (uint32_t *)writable;
            out[0] = 0x528266E0; // mov w0, #0x1337
            out[1] = 0xD65F03C0; // ret
            sys_icache_invalidate(code, 8);
            int (*run)(void) = (int (*)(void))code;
            result = run() == 0x1337 ? 0 : 5;
        } else {
            result = 4;
        }
        for (int i = 0; i < 4; i++) sigaction(caught[i], &previous[i], NULL);
    }
    if (writable) vm_deallocate(mach_task_self(), writable, size);
    munmap(code, size);
    return result;
}
