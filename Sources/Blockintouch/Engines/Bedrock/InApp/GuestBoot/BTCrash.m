// Blockintouch: crash capture and boot-step breadcrumbs for Minecraft running in-app.
//
// Steps go to a small file with fsync after each line, so even a hard kill (jetsam, a code
// signature the kernel refuses) leaves the last step reached. Crash signals and uncaught
// exceptions write a report to Documents/Logs/bedrock-crash-<date>.txt; the launcher shows it next
// time. The signal handler only formats into stack buffers and writes with write(2); everything
// else in the report (device, entitlements, memory, the log's tail) is prepared before the game
// starts. Minecraft's own handlers still run afterwards (they are chained, not replaced).

#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <signal.h>
#include <unistd.h>
#include <mach/mach.h>
#include <os/proc.h>
#include <sys/utsname.h>
#include <sys/time.h>

#import "BTGuest.h"
#import "../Vendor/litehook/litehook.h"

NSString *const BTGuestStepsPath = @"Library/Application Support/Blockintouch/state/bedrock-steps.txt";

#if TARGET_OS_OSX
static size_t availableMemory(void) { return 0; } // the macOS test harness
#else
static size_t availableMemory(void) { return os_proc_available_memory(); }
#endif

static int stepsFD = -1;
static int logFD = -1;            // Blockintouch's own log, so the next launch's log shows the last step
static char lastStep[96] = "none";
static char *crashPath;           // Documents/Logs/bedrock-crash-<date>.txt of the host
static char *crashHeader;         // prepared before the game starts
static size_t crashHeaderLength;
static char *crashTail;           // the launcher log's tail, prepared too
static size_t crashTailLength;
static volatile sig_atomic_t handling;
static BOOL exceptionWritten;
static NSMutableDictionary<NSString *, NSString *> *facts;

static const int crashSignals[] = {SIGSEGV, SIGBUS, SIGILL, SIGABRT, SIGFPE, SIGTRAP, SIGSYS};
#define CRASH_SIGNAL_COUNT (sizeof(crashSignals) / sizeof(crashSignals[0]))
static struct sigaction chained[NSIG];   // what Minecraft installed for itself
static BOOL hasChained[NSIG];

// The real functions, looked up when installing: a static `= sigaction` would itself be rebound
// to the hooks below (litehook rebinds every reference), and the handler would loop.
static int (*orig_sigaction)(int, const struct sigaction *, struct sigaction *);
static void (*(*orig_signal)(int, void (*)(int)))(int);

/// Back to the default action and end, whatever happens.
static void dieWith(int sig) {
    struct sigaction fallback;
    memset(&fallback, 0, sizeof(fallback));
    fallback.sa_handler = SIG_DFL;
    sigemptyset(&fallback.sa_mask);
    if (orig_sigaction) orig_sigaction(sig, &fallback, NULL);
    raise(sig);
    _exit(128 + sig);
}

static BOOL isCrashSignal(int sig) {
    for (size_t i = 0; i < CRASH_SIGNAL_COUNT; i++) if (crashSignals[i] == sig) return YES;
    return NO;
}

// MARK: - Steps

static NSString *stepsPathIn(NSString *home) { return [home stringByAppendingPathComponent:BTGuestStepsPath]; }
#if TARGET_OS_OSX
#define NSHomeDirectory() @(getenv("HOME")) // the macOS test harness runs with a scratch HOME
#endif

void BTGuestStepsBegin(NSString *title) {
    NSString *path = stepsPathIn(NSHomeDirectory());
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent
                            withIntermediateDirectories:YES attributes:nil error:nil];
    if (stepsFD >= 0) close(stepsFD);
    stepsFD = open(path.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC | O_APPEND, 0644);
    if (logFD < 0) {
        NSString *log = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/Logs/blockintouch.log"];
        [NSFileManager.defaultManager createDirectoryAtPath:log.stringByDeletingLastPathComponent
                                withIntermediateDirectories:YES attributes:nil error:nil];
        logFD = open(log.fileSystemRepresentation, O_WRONLY | O_CREAT | O_APPEND, 0644);
    }
    BTGuestStep(title.UTF8String);
}

void BTGuestStep(const char *step) {
    if (!step) return;
    strlcpy(lastStep, step, sizeof(lastStep));
    if (stepsFD < 0) {
        NSString *path = stepsPathIn(NSHomeDirectory());
        stepsFD = open(path.fileSystemRepresentation, O_WRONLY | O_CREAT | O_APPEND, 0644);
        if (stepsFD < 0) return;
    }
    char line[512];
    int length = snprintf(line, sizeof(line), "%.3f %s\n", CFAbsoluteTimeGetCurrent(), step);
    if (length > 0) write(stepsFD, line, MIN((size_t)length, sizeof(line) - 1));
    fsync(stepsFD);
    if (logFD >= 0) {
        // the same line format as Log.swift: "2026-12-29 17:36:32.764 [notice] [engines] …"
        struct timeval now;
        gettimeofday(&now, NULL);
        struct tm local;
        localtime_r(&now.tv_sec, &local);
        char stamp[32];
        strftime(stamp, sizeof(stamp), "%Y-%m-%d %H:%M:%S", &local);
        length = snprintf(line, sizeof(line), "%s.%03d [notice] [engines] Bedrock step: %s\n", stamp, (int)(now.tv_usec / 1000), step);
        if (length > 0) write(logFD, line, MIN((size_t)length, sizeof(line) - 1));
        fsync(logFD);
    }
}

// MARK: - The report's prepared part

static void rebuildHeader(void) {
    NSMutableString *text = [NSMutableString stringWithString:@"Blockintouch: Minecraft crash report\n"];
    for (NSString *key in @[@"Date", @"Minecraft", @"Device", @"System", @"Signing", @"Signer", @"Team",
                            @"Extra memory", @"Extended addressing", @"Memory at start", @"Keychain",
                            @"SDK", @"Safe launch", @"Hooks", @"Tweaks"]) {
        if (facts[key].length) [text appendFormat:@"%@: %@\n", key, facts[key]];
    }
    if (![facts[@"Extra memory"] hasPrefix:@"yes"]) {
        [text appendString:@"Note: your sideloader dropped the extra memory permission "
                           "(increased-memory-limit), so iOS may stop Minecraft for memory.\n"];
    }
    char *old = crashHeader;
    crashHeader = strdup(text.UTF8String);
    crashHeaderLength = strlen(crashHeader);
    free(old);
}

void BTGuestCrashFact(NSString *key, NSString *value) {
    if (!facts) facts = [NSMutableDictionary dictionary];
    facts[key] = value ?: @"";
    if (crashPath) rebuildHeader();
}

static NSString *logTail(NSString *home, NSUInteger lines) {
    NSString *path = [home stringByAppendingPathComponent:@"Documents/Logs/blockintouch.log"];
    NSFileHandle *file = [NSFileHandle fileHandleForReadingAtPath:path];
    if (!file) return @"(no Blockintouch log)";
    unsigned long long size = [file seekToEndOfFile];
    unsigned long long start = size > 48 * 1024 ? size - 48 * 1024 : 0;
    [file seekToFileOffset:start];
    NSString *text = [[NSString alloc] initWithData:[file readDataToEndOfFile] encoding:NSUTF8StringEncoding] ?: @"";
    [file closeFile];
    NSArray *all = [text componentsSeparatedByString:@"\n"];
    if (all.count > lines) all = [all subarrayWithRange:NSMakeRange(all.count - lines, lines)];
    return [all componentsJoinedByString:@"\n"];
}

// MARK: - Writing

static void put(int fd, const char *text) { if (text) write(fd, text, strlen(text)); }

static void putAddress(int fd, int index, uintptr_t address) {
    char line[512];
    Dl_info info;
    if (address && dladdr((void *)address, &info) && info.dli_fname) {
        const char *image = strrchr(info.dli_fname, '/');
        image = image ? image + 1 : info.dli_fname;
        snprintf(line, sizeof(line), "%2d  0x%016lx  %s + 0x%lx  %s\n", index, (unsigned long)address, image,
                 (unsigned long)(address - (uintptr_t)info.dli_fbase), info.dli_sname ?: "");
    } else {
        snprintf(line, sizeof(line), "%2d  0x%016lx  ?\n", index, (unsigned long)address);
    }
    put(fd, line);
}

static int openReport(BOOL append) {
    if (!crashPath) return -1;
    return open(crashPath, O_WRONLY | O_CREAT | (append ? O_APPEND : O_TRUNC), 0644);
}

static void putCommon(int fd) {
    write(fd, crashHeader, crashHeaderLength);
    char line[160];
    snprintf(line, sizeof(line), "Last step: %s\nMemory available at the crash: %lu MB\n", lastStep,
             (unsigned long)(availableMemory() / (1024 * 1024)));
    put(fd, line);
}

static const char *signalName(int sig) {
    switch (sig) {
        case SIGSEGV: return "SIGSEGV (bad memory access)";
        case SIGBUS: return "SIGBUS (bad memory access)";
        case SIGILL: return "SIGILL (illegal instruction)";
        case SIGABRT: return "SIGABRT (abort)";
        case SIGFPE: return "SIGFPE";
        case SIGTRAP: return "SIGTRAP (trap / Swift or C++ runtime error)";
        case SIGSYS: return "SIGSYS";
        default: return "signal";
    }
}

static BOOL readWords(uintptr_t address, uintptr_t out[2]) {
    vm_size_t size = 0;
    return address && (address & 7) == 0 &&
        vm_read_overwrite(mach_task_self(), address, 2 * sizeof(uintptr_t), (vm_address_t)out, &size) == KERN_SUCCESS &&
        size == 2 * sizeof(uintptr_t);
}

static void crashHandler(int sig, siginfo_t *info, void *context) {
    if (handling++) dieWith(sig);
    int fd = openReport(exceptionWritten);
    if (fd >= 0) {
        if (!exceptionWritten) putCommon(fd);
        char line[256];
        snprintf(line, sizeof(line), "\nSignal: %d %s, code %d\nFaulting address: %p\n", sig, signalName(sig),
                 info ? info->si_code : 0, info ? info->si_addr : NULL);
        put(fd, line);
#if defined(__arm64__)
        ucontext_t *uc = (ucontext_t *)context;
        if (uc && uc->uc_mcontext) {
            uintptr_t pc = (uintptr_t)__darwin_arm_thread_state64_get_pc(uc->uc_mcontext->__ss);
            uintptr_t lr = (uintptr_t)__darwin_arm_thread_state64_get_lr(uc->uc_mcontext->__ss);
            uintptr_t fp = (uintptr_t)__darwin_arm_thread_state64_get_fp(uc->uc_mcontext->__ss);
            put(fd, "\nBacktrace (crashed thread):\n");
            putAddress(fd, 0, pc);
            putAddress(fd, 1, lr);
            uintptr_t frame[2];
            for (int i = 2; i < 64 && readWords(fp, frame); i++) {
                uintptr_t ret = frame[1] & 0x0000000fffffffffULL; // strip pointer authentication
                if (!ret) break;
                putAddress(fd, i, ret);
                if (frame[0] <= fp) break;
                fp = frame[0];
            }
        }
#endif
        put(fd, "\nBlockintouch log (last 200 lines, from the launcher):\n");
        if (crashTail) write(fd, crashTail, crashTailLength);
        put(fd, "\n");
        fsync(fd);
        close(fd);
    }
    BTGuestStep("crashed");

    // Minecraft's own handler next (its crash reporter), then the default: the process ends.
    if (hasChained[sig]) {
        struct sigaction next = chained[sig];
        if ((next.sa_flags & SA_SIGINFO) && next.sa_sigaction) {
            next.sa_sigaction(sig, info, context);
        } else if (next.sa_handler != SIG_DFL && next.sa_handler != SIG_IGN && next.sa_handler) {
            next.sa_handler(sig);
        }
    }
    dieWith(sig);
}

void BTGuestCrashWriteException(NSException *exception) {
    int fd = openReport(NO);
    if (fd < 0) return;
    putCommon(fd);
    NSString *text = [NSString stringWithFormat:@"\nUncaught exception: %@\nReason: %@\n\nBacktrace:\n%@\n",
                      exception.name, exception.reason ?: @"", [exception.callStackSymbols componentsJoinedByString:@"\n"]];
    put(fd, text.UTF8String);
    fsync(fd);
    close(fd);
    exceptionWritten = YES; // the SIGABRT that follows adds to this report
}

// MARK: - Keeping our handler first

static int hook_sigaction(int sig, const struct sigaction *act, struct sigaction *oact) {
    if (sig <= 0 || sig >= NSIG || !isCrashSignal(sig) || !crashPath) return orig_sigaction(sig, act, oact);
    if (oact) {
        if (hasChained[sig]) *oact = chained[sig];
        else memset(oact, 0, sizeof(*oact));
    }
    if (act) {
        chained[sig] = *act;
        hasChained[sig] = YES;
    }
    return 0;
}

static void (*hook_signal(int sig, void (*handler)(int)))(int) {
    if (sig <= 0 || sig >= NSIG || !isCrashSignal(sig) || !crashPath) return orig_signal(sig, handler);
    void (*previous)(int) = hasChained[sig] ? chained[sig].sa_handler : SIG_DFL;
    memset(&chained[sig], 0, sizeof(chained[sig]));
    chained[sig].sa_handler = handler;
    hasChained[sig] = YES;
    return previous;
}

void BTGuestCrashInstall(NSString *home) {
    orig_sigaction = dlsym(RTLD_DEFAULT, "sigaction");
    orig_signal = dlsym(RTLD_DEFAULT, "signal");
    if (!orig_sigaction || !orig_signal) return;
    NSDateFormatter *format = [NSDateFormatter new];
    format.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    format.dateFormat = @"yyyy-MM-dd-HHmmss";
    NSString *logs = [home stringByAppendingPathComponent:@"Documents/Logs"];
    [NSFileManager.defaultManager createDirectoryAtPath:logs withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *path = [logs stringByAppendingPathComponent:
                      [NSString stringWithFormat:@"bedrock-crash-%@.txt", [format stringFromDate:NSDate.date]]];
    crashPath = strdup(path.fileSystemRepresentation);

    struct utsname name;
    uname(&name);
    BTGuestCrashFact(@"Date", NSDate.date.description);
    BTGuestCrashFact(@"Device", @(name.machine));
    BTGuestCrashFact(@"System", [NSString stringWithFormat:@"iPadOS/iOS %@", NSProcessInfo.processInfo.operatingSystemVersionString]);
    BTGuestCrashFact(@"Extra memory", BTGuestHasEntitlement(@"com.apple.developer.kernel.increased-memory-limit") ? @"yes" : @"NO");
    BTGuestCrashFact(@"Extended addressing", BTGuestHasEntitlement(@"com.apple.developer.kernel.extended-virtual-addressing") ? @"yes" : @"NO");
    BTGuestCrashFact(@"Memory at start", [NSString stringWithFormat:@"%lu MB available of %llu MB",
                                          (unsigned long)(availableMemory() / (1024 * 1024)),
                                          NSProcessInfo.processInfo.physicalMemory / (1024 * 1024)]);
    BTGuestCrashFact(@"Team", BTGuestTeamIdentifier() ?: @"?");
    crashTail = strdup(logTail(home, 200).UTF8String);
    crashTailLength = strlen(crashTail);

    // Our own stack for the handler, so a stack overflow can still be reported.
    stack_t stack = {.ss_sp = malloc(64 * 1024), .ss_size = 64 * 1024, .ss_flags = 0};
    if (stack.ss_sp) sigaltstack(&stack, NULL);
    struct sigaction action;
    memset(&action, 0, sizeof(action));
    action.sa_sigaction = crashHandler;
    action.sa_flags = SA_SIGINFO | SA_ONSTACK;
    sigemptyset(&action.sa_mask);
    for (size_t i = 0; i < CRASH_SIGNAL_COUNT; i++) orig_sigaction(crashSignals[i], &action, NULL);
    litehook_rebind_symbol(LITEHOOK_REBIND_GLOBAL, sigaction, hook_sigaction, nil);
    litehook_rebind_symbol(LITEHOOK_REBIND_GLOBAL, signal, hook_signal, nil);
}
