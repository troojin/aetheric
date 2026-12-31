#import "crash/CrashReporter.h"
#if __has_include("CrashFallback.h")
#include "CrashFallback.h"
#endif
#ifndef AETH_CRASH_FALLBACK
#define AETH_CRASH_FALLBACK ""
#endif
#import "ui/MenuView.h"
#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <execinfo.h>
#import <exception>
#import <fcntl.h>
#import <mach-o/dyld.h>
#import <mach/mach.h>
#import <pthread.h>
#import <signal.h>
#import <stdint.h>
#import <stdlib.h>
#import <string.h>
#import <sys/ucontext.h>
#import <time.h>
#import <unistd.h>

namespace {

static constexpr int kMaxTrail = 10;
static constexpr int kMaxLogs = 8;

static char gCrashPath[1024] = {0};
static char gStagePath[1024] = {0};
static char gBreadcrumb[160] = "app:init";
static char gLastExec[128] = "none";
static char gTrail[kMaxTrail][112] = {};
static int gTrailHead = 0;
static int gTrailCount = 0;
static char gRecentLogs[kMaxLogs][192] = {};
static int gLogHead = 0;
static int gLogCount = 0;
static uint64_t gStartNs = 0;
static uint64_t gLastStageNs = 0;
static volatile uint32_t gIdlePumpsSinceStage = 0;
static bool gHasExecuted = false;
static volatile sig_atomic_t gCrashHandling = 0;
static volatile sig_atomic_t gInForeground = 1;
static volatile uint64_t gLastMainAckMs = 0;
static volatile uint64_t gLastVmPumpMs = 0;
static volatile uint64_t gStageMs = 0;
static volatile sig_atomic_t gInSession = 0;
static volatile sig_atomic_t gFreezeWritten = 0;
static BOOL gCrashAlertActive = NO;
static NSString *gLastAutoSent = nil;
static NSMutableDictionary<NSString *, NSNumber *> *gExecSeen = nil;
static int gExecSent = 0;

static uintptr_t gModMenuBase = 0;
static uintptr_t gModMenuEnd = 0;
static uintptr_t gRobloxLibBase = 0;
static uintptr_t gRobloxLibEnd = 0;
static uintptr_t gMainExecBase = 0;
static uintptr_t gMainExecEnd = 0;

static mach_port_t gExcPort = MACH_PORT_NULL;
static pthread_t gExcThread = nullptr;

static uint64_t nowNs(void) {
    struct timespec ts = {};
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return static_cast<uint64_t>(ts.tv_sec) * 1000000000ULL + static_cast<uint64_t>(ts.tv_nsec);
}

static uint64_t nowMs(void) {
    return nowNs() / 1000000ULL;
}

static void refreshImageRanges(void) {
    uint32_t cnt = _dyld_image_count();
    for (uint32_t i = 0; i < cnt; i++) {
        const char *name = _dyld_get_image_name(i);
        const struct mach_header_64 *hdr = reinterpret_cast<const struct mach_header_64 *>(_dyld_get_image_header(i));
        if (!name || !hdr) {
            continue;
        }
        uintptr_t base = reinterpret_cast<uintptr_t>(hdr);
        uintptr_t end = base + 0x10000000ULL;
        if (i == 0) {
            gMainExecBase = base;
            gMainExecEnd = end;
        } else if (strstr(name, "troojinfromohio.dylib") != nullptr) {
            gModMenuBase = base;
            gModMenuEnd = base + 0x02000000ULL;
        } else if (strstr(name, "RobloxLib") != nullptr) {
            gRobloxLibBase = base;
            gRobloxLibEnd = base + 0x0A000000ULL;
        }
    }
}

static size_t appendStr(char *dst, size_t pos, size_t cap, const char *s) {
    if (!s) return pos;
    while (*s && pos + 1 < cap) {
        dst[pos++] = *s++;
    }
    dst[pos] = '\0';
    return pos;
}

static size_t appendHex(char *dst, size_t pos, size_t cap, uint64_t val) {
    pos = appendStr(dst, pos, cap, "0x");
    char tmp[16];
    int n = 0;
    if (val == 0) {
        tmp[n++] = '0';
    } else {
        while (val > 0 && n < 16) {
            uint8_t d = static_cast<uint8_t>(val & 0xf);
            tmp[n++] = (d < 10) ? static_cast<char>('0' + d) : static_cast<char>('a' + d - 10);
            val >>= 4;
        }
    }
    while (n > 0 && pos + 1 < cap) {
        dst[pos++] = tmp[--n];
    }
    dst[pos] = '\0';
    return pos;
}

static size_t appendU64(char *dst, size_t pos, size_t cap, uint64_t val) {
    char tmp[24];
    int n = 0;
    if (val == 0) {
        tmp[n++] = '0';
    } else {
        while (val > 0 && n < 24) {
            tmp[n++] = static_cast<char>('0' + (val % 10));
            val /= 10;
        }
    }
    while (n > 0 && pos + 1 < cap) {
        dst[pos++] = tmp[--n];
    }
    dst[pos] = '\0';
    return pos;
}

static size_t appendDec(char *dst, size_t pos, size_t cap, int val) {
    if (val < 0) {
        if (pos + 1 < cap) dst[pos++] = '-';
        val = -val;
    }
    return appendU64(dst, pos, cap, static_cast<uint64_t>(val));
}

static const char *baseFileName(const char *path) {
    if (!path) return "unknown";
    const char *slash = strrchr(path, '/');
    return slash ? (slash + 1) : path;
}

static size_t appendAddrWithImage(char *dst, size_t pos, size_t cap, uintptr_t addr) {
    pos = appendHex(dst, pos, cap, addr);
    if (gModMenuBase && addr >= gModMenuBase && addr < gModMenuEnd) {
        pos = appendStr(dst, pos, cap, " (ModMenu+");
        pos = appendHex(dst, pos, cap, addr - gModMenuBase);
        pos = appendStr(dst, pos, cap, ")");
    } else if (gRobloxLibBase && addr >= gRobloxLibBase && addr < gRobloxLibEnd) {
        pos = appendStr(dst, pos, cap, " (RobloxLib+");
        pos = appendHex(dst, pos, cap, addr - gRobloxLibBase);
        pos = appendStr(dst, pos, cap, ")");
    } else if (gMainExecBase && addr >= gMainExecBase && addr < gMainExecEnd) {
        pos = appendStr(dst, pos, cap, " (App+");
        pos = appendHex(dst, pos, cap, addr - gMainExecBase);
        pos = appendStr(dst, pos, cap, ")");
    } else {
        uintptr_t bestBase = 0;
        const char *bestName = nullptr;
        uint32_t cnt = _dyld_image_count();
        for (uint32_t i = 0; i < cnt; i++) {
            uintptr_t b = reinterpret_cast<uintptr_t>(_dyld_get_image_header(i));
            if (b && b <= addr && b > bestBase && (addr - b) < 0x04000000ULL) {
                bestBase = b;
                bestName = _dyld_get_image_name(i);
            }
        }
        if (bestName && bestBase) {
            pos = appendStr(dst, pos, cap, " (");
            pos = appendStr(dst, pos, cap, baseFileName(bestName));
            pos = appendStr(dst, pos, cap, "+");
            pos = appendHex(dst, pos, cap, addr - bestBase);
            pos = appendStr(dst, pos, cap, ")");
        }
    }
    return pos;
}

static size_t appendMemoryAndUptime(char *dst, size_t pos, size_t cap) {
    uint64_t now = nowNs();
    uint64_t upMs = gStartNs ? (now - gStartNs) / 1000000ULL : 0;
    uint64_t stageAgeMs = gLastStageNs ? (now - gLastStageNs) / 1000000ULL : 0;
    pos = appendStr(dst, pos, cap, "Build: 3.00\n");
    pos = appendStr(dst, pos, cap, "UptimeMs: ");
    pos = appendU64(dst, pos, cap, upMs);
    pos = appendStr(dst, pos, cap, " | StageAgeMs: ");
    pos = appendU64(dst, pos, cap, stageAgeMs);
    pos = appendStr(dst, pos, cap, " | IdlePumps: ");
    pos = appendU64(dst, pos, cap, gIdlePumpsSinceStage);
    pos = appendStr(dst, pos, cap, "\n");

    uint64_t nm = nowMs();
    uint64_t ack = gLastMainAckMs, pump = gLastVmPumpMs;
    pos = appendStr(dst, pos, cap, "Foreground: ");
    pos = appendStr(dst, pos, cap, gInForeground ? "yes" : "no");
    pos = appendStr(dst, pos, cap, " | InSession: ");
    pos = appendStr(dst, pos, cap, gInSession ? "yes" : "no");
    pos = appendStr(dst, pos, cap, " | MainAckAgoMs: ");
    pos = appendU64(dst, pos, cap, (ack && nm >= ack) ? nm - ack : 0);
    pos = appendStr(dst, pos, cap, " | VmPumpAgoMs: ");
    pos = appendU64(dst, pos, cap, (pump && nm >= pump) ? nm - pump : 0);
    pos = appendStr(dst, pos, cap, "\n");

    task_vm_info_data_t vmInfo = {};
    mach_msg_type_number_t vmCount = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, reinterpret_cast<task_info_t>(&vmInfo), &vmCount) == KERN_SUCCESS) {
        pos = appendStr(dst, pos, cap, "Memory: phys=");
        pos = appendU64(dst, pos, cap, vmInfo.phys_footprint / (1024ULL * 1024ULL));
        pos = appendStr(dst, pos, cap, "MB res=");
        pos = appendU64(dst, pos, cap, vmInfo.resident_size / (1024ULL * 1024ULL));
        pos = appendStr(dst, pos, cap, "MB\n");
    }
    return pos;
}

static size_t appendTrailAndLogs(char *dst, size_t pos, size_t cap) {
    if (gTrailCount > 0) {
        pos = appendStr(dst, pos, cap, "Trail:\n");
        int start = (gTrailHead - gTrailCount + kMaxTrail) % kMaxTrail;
        for (int i = 0; i < gTrailCount; i++) {
            int idx = (start + i) % kMaxTrail;
            pos = appendStr(dst, pos, cap, "  ");
            pos = appendStr(dst, pos, cap, gTrail[idx]);
            pos = appendStr(dst, pos, cap, "\n");
        }
    }
    if (gLogCount > 0) {
        pos = appendStr(dst, pos, cap, "RecentLogs:\n");
        int start = (gLogHead - gLogCount + kMaxLogs) % kMaxLogs;
        for (int i = 0; i < gLogCount; i++) {
            int idx = (start + i) % kMaxLogs;
            pos = appendStr(dst, pos, cap, "  ");
            pos = appendStr(dst, pos, cap, gRecentLogs[idx]);
            pos = appendStr(dst, pos, cap, "\n");
        }
    }
    return pos;
}

static size_t appendThreadName(char *dst, size_t pos, size_t cap, pthread_t pt) {
    if (!pt) return pos;
    char tname[64] = {0};
    if (pthread_getname_np(pt, tname, sizeof(tname)) == 0 && tname[0] != '\0') {
        pos = appendStr(dst, pos, cap, "Thread: ");
        pos = appendStr(dst, pos, cap, tname);
        pos = appendStr(dst, pos, cap, "\n");
    }
    return pos;
}

static size_t appendRegisters(char *dst, size_t pos, size_t cap, const arm_thread_state64_t &ts) {
    pos = appendStr(dst, pos, cap, "Regs:\n");
    for (int i = 0; i < 8; i += 2) {
        pos = appendStr(dst, pos, cap, "  x");
        pos = appendDec(dst, pos, cap, i);
        pos = appendStr(dst, pos, cap, "=");
        pos = appendHex(dst, pos, cap, ts.__x[i]);
        pos = appendStr(dst, pos, cap, " x");
        pos = appendDec(dst, pos, cap, i + 1);
        pos = appendStr(dst, pos, cap, "=");
        pos = appendHex(dst, pos, cap, ts.__x[i + 1]);
        pos = appendStr(dst, pos, cap, "\n");
    }
    pos = appendStr(dst, pos, cap, "  fp=");
    pos = appendHex(dst, pos, cap, arm_thread_state64_get_fp(ts));
    pos = appendStr(dst, pos, cap, " cpsr=");
    pos = appendHex(dst, pos, cap, ts.__cpsr);
    pos = appendStr(dst, pos, cap, "\n");
    return pos;
}

static size_t appendBacktraceFrames(char *dst, size_t pos, size_t cap, void *const *frames, int fcnt) {
    if (fcnt <= 0) return pos;
    pos = appendStr(dst, pos, cap, "Frames:\n");
    for (int i = 0; i < fcnt; i++) {
        pos = appendStr(dst, pos, cap, "  #");
        pos = appendDec(dst, pos, cap, i);
        pos = appendStr(dst, pos, cap, " ");
        pos = appendAddrWithImage(dst, pos, cap, reinterpret_cast<uintptr_t>(frames[i]));
        pos = appendStr(dst, pos, cap, "\n");
    }
    return pos;
}

static void writeFileRaw(const char *path, const char *buf, size_t len) {
    if (!path || path[0] == '\0' || !buf || len == 0) {
        return;
    }
    int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd >= 0) {
        write(fd, buf, len);
        close(fd);
    }
}

static void writeStageFile(const char *tag) {
    if (gStagePath[0] == '\0' || !tag) {
        return;
    }
    char buf[3072];
    size_t pos = 0;
    const size_t cap = sizeof(buf);
    pos = appendStr(buf, pos, cap, "Stage: ");
    pos = appendStr(buf, pos, cap, tag);
    pos = appendStr(buf, pos, cap, "\nLastExec: ");
    pos = appendStr(buf, pos, cap, gLastExec);
    pos = appendStr(buf, pos, cap, "\nModMenuBase: ");
    pos = appendHex(buf, pos, cap, gModMenuBase);
    pos = appendStr(buf, pos, cap, "\nRobloxLibBase: ");
    pos = appendHex(buf, pos, cap, gRobloxLibBase);
    pos = appendStr(buf, pos, cap, "\nMainExecBase: ");
    pos = appendHex(buf, pos, cap, gMainExecBase);
    pos = appendStr(buf, pos, cap, "\n");
    pos = appendMemoryAndUptime(buf, pos, cap);
    pos = appendTrailAndLogs(buf, pos, cap);
    writeFileRaw(gStagePath, buf, pos);
}

static void clearStageFile(void) {
    if (gStagePath[0] != '\0') {
        unlink(gStagePath);
    }
}

static void writeFreezeReport(const char *kind, uint64_t hangMs, uint64_t limitMs) {
    if (gCrashPath[0] == '\0' || gCrashHandling) {
        return;
    }
    refreshImageRanges();
    char buf[8192];
    size_t pos = 0;
    const size_t cap = sizeof(buf);
    buf[0] = '\0';
    pos = appendStr(buf, pos, cap, "App Freeze / Hang Detected\nKind: ");
    pos = appendStr(buf, pos, cap, kind ? kind : "Hang");
    pos = appendStr(buf, pos, cap, " (");
    pos = appendU64(buf, pos, cap, hangMs);
    pos = appendStr(buf, pos, cap, "ms, limit ");
    pos = appendU64(buf, pos, cap, limitMs);
    pos = appendStr(buf, pos, cap, "ms)\nBreadcrumb: ");
    pos = appendStr(buf, pos, cap, gBreadcrumb);
    pos = appendStr(buf, pos, cap, "\nStageAgeMs: ");
    pos = appendU64(buf, pos, cap, gStageMs && nowMs() >= gStageMs ? nowMs() - gStageMs : 0);
    pos = appendStr(buf, pos, cap, "\nLastExec: ");
    pos = appendStr(buf, pos, cap, gLastExec);
    pos = appendStr(buf, pos, cap, "\nModMenuBase: ");
    pos = appendHex(buf, pos, cap, gModMenuBase);
    pos = appendStr(buf, pos, cap, "\nRobloxLibBase: ");
    pos = appendHex(buf, pos, cap, gRobloxLibBase);
    pos = appendStr(buf, pos, cap, "\nMainExecBase: ");
    pos = appendHex(buf, pos, cap, gMainExecBase);
    pos = appendStr(buf, pos, cap, "\n");
    pos = appendMemoryAndUptime(buf, pos, cap);
    pos = appendTrailAndLogs(buf, pos, cap);
    writeFileRaw(gCrashPath, buf, pos);
    gFreezeWritten = 1;
}

static void checkFreezeState(uint64_t uiThresholdMs, uint64_t vmExecThresholdMs, uint64_t vmIdleThresholdMs) {
    if (gFreezeWritten || gCrashHandling) {
        return;
    }
    uint64_t cur = nowMs();
    uint64_t mainAck = __atomic_load_n(&gLastMainAckMs, __ATOMIC_RELAXED);
    uint64_t uiHang = (mainAck > 0 && cur > mainAck) ? (cur - mainAck) : 0;
    if (uiHang >= uiThresholdMs) {
        writeFreezeReport("UI Main Thread Hang", uiHang, uiThresholdMs);
        return;
    }
    bool inSess = (__atomic_load_n(&gInSession, __ATOMIC_RELAXED) != 0);
    if (!inSess) {
        return;
    }
    uint64_t vmPump = __atomic_load_n(&gLastVmPumpMs, __ATOMIC_RELAXED);
    uint64_t vmHang = (vmPump > 0 && cur > vmPump) ? (cur - vmPump) : 0;
    bool inExec = (strncmp(gBreadcrumb, "execute:", 8) == 0 && strcmp(gBreadcrumb, "execute:done") != 0);
    uint64_t lim = inExec ? vmExecThresholdMs : vmIdleThresholdMs;
    if (vmHang >= lim) {
        writeFreezeReport(inExec ? "Script Execution Hang" : "Roblox VM Hang", vmHang, lim);
    }
}

static void sendCrashReportToWebhook(NSString *report, void (^done)(BOOL, NSString *));
static BOOL gFreezeSent = NO;

static NSString *freezeLastPath(void) {
    if (gCrashPath[0] == '\0') return nil;
    return [[[NSString stringWithUTF8String:gCrashPath] stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"freeze_last.txt"];
}

static void *freezeWatchdogThread(void *arg) {
    (void)arg;
    __atomic_store_n(&gLastMainAckMs, nowMs(), __ATOMIC_RELAXED);
    while (true) {
        usleep(1000000);
        if (!gInForeground || gCrashHandling) {
            __atomic_store_n(&gLastMainAckMs, nowMs(), __ATOMIC_RELAXED);
            continue;
        }
        checkFreezeState(4500ULL, 9000ULL, 10000ULL);
        if (!gFreezeWritten) gFreezeSent = NO;
        if (gFreezeWritten && !gFreezeSent) {
            gFreezeSent = YES;
            NSString *rep = [NSString stringWithContentsOfFile:[NSString stringWithUTF8String:gCrashPath] encoding:NSUTF8StringEncoding error:nil];
            if (rep.length) {
                unlink(gCrashPath);
                NSString *fp = freezeLastPath();
                if (fp) [rep writeToFile:fp atomically:YES encoding:NSUTF8StringEncoding error:nil];
                sendCrashReportToWebhook(rep, nil);
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            __atomic_store_n(&gLastMainAckMs, nowMs(), __ATOMIC_RELAXED);
        });
    }
    return nullptr;
}

static const char *signalName(int sig) {
    switch (sig) {
        case SIGSEGV: return "SIGSEGV";
        case SIGABRT: return "SIGABRT";
        case SIGBUS:  return "SIGBUS";
        case SIGILL:  return "SIGILL";
        case SIGTRAP: return "SIGTRAP";
        case SIGFPE:  return "SIGFPE";
        case SIGSYS:  return "SIGSYS";
        default:      return "SIGNAL";
    }
}

static const char *machExcName(int exc) {
    switch (exc) {
        case EXC_BAD_ACCESS:      return "EXC_BAD_ACCESS";
        case EXC_BAD_INSTRUCTION: return "EXC_BAD_INSTRUCTION";
        case EXC_ARITHMETIC:      return "EXC_ARITHMETIC";
        case EXC_SOFTWARE:        return "EXC_SOFTWARE";
        case EXC_BREAKPOINT:      return "EXC_BREAKPOINT";
        case EXC_CRASH:           return "EXC_CRASH";
        default:                  return "EXC_UNKNOWN";
    }
}

static const char *kernReturnName(int64_t code) {
    switch (code) {
        case KERN_INVALID_ADDRESS:    return "KERN_INVALID_ADDRESS";
        case KERN_PROTECTION_FAILURE: return "KERN_PROTECTION_FAILURE";
        default:                      return nullptr;
    }
}

static void restoreAndRaise(int sig) {
    struct sigaction sa = {};
    sigemptyset(&sa.sa_mask);
    sa.sa_handler = SIG_DFL;
    sigaction(sig, &sa, nullptr);
    raise(sig);
}

static void crashSignalHandler(int sig, siginfo_t *info, void *uap) {
    if (gCrashHandling) {
        restoreAndRaise(sig);
        return;
    }
    gCrashHandling = 1;
    refreshImageRanges();

    char buf[4096];
    size_t pos = 0;
    const size_t cap = sizeof(buf);
    buf[0] = '\0';

    pos = appendStr(buf, pos, cap, "Signal: ");
    pos = appendStr(buf, pos, cap, signalName(sig));
    pos = appendStr(buf, pos, cap, " (");
    pos = appendDec(buf, pos, cap, sig);
    pos = appendStr(buf, pos, cap, ") code=");
    pos = appendDec(buf, pos, cap, info ? info->si_code : 0);
    pos = appendStr(buf, pos, cap, "\nFaultAddr: ");
    pos = appendHex(buf, pos, cap, info ? reinterpret_cast<uintptr_t>(info->si_addr) : 0);
    pos = appendStr(buf, pos, cap, "\n");
    pos = appendThreadName(buf, pos, cap, pthread_self());
    pos = appendStr(buf, pos, cap, "Breadcrumb: ");
    pos = appendStr(buf, pos, cap, gBreadcrumb);
    pos = appendStr(buf, pos, cap, "\nLastExec: ");
    pos = appendStr(buf, pos, cap, gLastExec);
    pos = appendStr(buf, pos, cap, "\nModMenuBase: ");
    pos = appendHex(buf, pos, cap, gModMenuBase);
    pos = appendStr(buf, pos, cap, "\nRobloxLibBase: ");
    pos = appendHex(buf, pos, cap, gRobloxLibBase);
    pos = appendStr(buf, pos, cap, "\n");
    pos = appendMemoryAndUptime(buf, pos, cap);

    ucontext_t *uc = reinterpret_cast<ucontext_t *>(uap);
    if (uc && uc->uc_mcontext) {
        const arm_thread_state64_t &ss = uc->uc_mcontext->__ss;
        uintptr_t pc = static_cast<uintptr_t>(arm_thread_state64_get_pc(ss));
        uintptr_t lr = static_cast<uintptr_t>(arm_thread_state64_get_lr(ss));
        uintptr_t sp = static_cast<uintptr_t>(arm_thread_state64_get_sp(ss));
        pos = appendStr(buf, pos, cap, "PC: ");
        pos = appendAddrWithImage(buf, pos, cap, pc);
        pos = appendStr(buf, pos, cap, "\nLR: ");
        pos = appendAddrWithImage(buf, pos, cap, lr);
        pos = appendStr(buf, pos, cap, "\nSP: ");
        pos = appendHex(buf, pos, cap, sp);
        pos = appendStr(buf, pos, cap, "\n");
        pos = appendRegisters(buf, pos, cap, ss);
    }

    void *frames[24] = {};
    int fcnt = backtrace(frames, 24);
    pos = appendBacktraceFrames(buf, pos, cap, frames, fcnt);
    pos = appendTrailAndLogs(buf, pos, cap);
    writeFileRaw(gCrashPath, buf, pos);

    restoreAndRaise(sig);
}

#pragma pack(push, 4)
struct MachExcReq {
    mach_msg_header_t Head;
    mach_msg_body_t msgh_body;
    mach_msg_port_descriptor_t thread;
    mach_msg_port_descriptor_t task;
    NDR_record_t NDR;
    exception_type_t exception;
    mach_msg_type_number_t codeCnt;
    int64_t code[2];
    uint8_t pad[512];
};

struct MachExcReply {
    mach_msg_header_t Head;
    NDR_record_t NDR;
    kern_return_t RetCode;
};
#pragma pack(pop)

static void *machExceptionLoop(void *) {
    MachExcReq req = {};
    while (true) {
        memset(&req, 0, sizeof(req));
        req.Head.msgh_local_port = gExcPort;
        req.Head.msgh_size = sizeof(req);
        kern_return_t kr = mach_msg(&req.Head, MACH_RCV_MSG | MACH_RCV_LARGE, 0, sizeof(req), gExcPort, MACH_MSG_TIMEOUT_NONE, MACH_PORT_NULL);
        if (kr != KERN_SUCCESS) {
            continue;
        }

        if (!gCrashHandling) {
            gCrashHandling = 1;
            refreshImageRanges();

            char buf[4096];
            size_t pos = 0;
            const size_t cap = sizeof(buf);
            buf[0] = '\0';

            pos = appendStr(buf, pos, cap, "MachException: ");
            pos = appendStr(buf, pos, cap, machExcName(req.exception));
            pos = appendStr(buf, pos, cap, " (");
            pos = appendDec(buf, pos, cap, req.exception);
            pos = appendStr(buf, pos, cap, ")\nCode0: ");
            pos = appendHex(buf, pos, cap, req.codeCnt > 0 ? static_cast<uint64_t>(req.code[0]) : 0);
            if (req.exception == EXC_BAD_ACCESS && req.codeCnt > 0) {
                const char *kname = kernReturnName(req.code[0]);
                if (kname) {
                    pos = appendStr(buf, pos, cap, " (");
                    pos = appendStr(buf, pos, cap, kname);
                    pos = appendStr(buf, pos, cap, ")");
                }
            }
            pos = appendStr(buf, pos, cap, "\nFaultAddr: ");
            pos = appendHex(buf, pos, cap, req.codeCnt > 1 ? static_cast<uint64_t>(req.code[1]) : 0);
            pos = appendStr(buf, pos, cap, "\n");
            mach_port_t thr = req.thread.name;
            if (thr != MACH_PORT_NULL) {
                pos = appendThreadName(buf, pos, cap, pthread_from_mach_thread_np(thr));
            }
            pos = appendStr(buf, pos, cap, "Breadcrumb: ");
            pos = appendStr(buf, pos, cap, gBreadcrumb);
            pos = appendStr(buf, pos, cap, "\nLastExec: ");
            pos = appendStr(buf, pos, cap, gLastExec);
            pos = appendStr(buf, pos, cap, "\nModMenuBase: ");
            pos = appendHex(buf, pos, cap, gModMenuBase);
            pos = appendStr(buf, pos, cap, "\nRobloxLibBase: ");
            pos = appendHex(buf, pos, cap, gRobloxLibBase);
            pos = appendStr(buf, pos, cap, "\n");
            pos = appendMemoryAndUptime(buf, pos, cap);

            writeFileRaw(gCrashPath, buf, pos);

            if (thr != MACH_PORT_NULL) {
                arm_thread_state64_t ts = {};
                mach_msg_type_number_t stateCnt = ARM_THREAD_STATE64_COUNT;
                if (thread_get_state(thr, ARM_THREAD_STATE64, reinterpret_cast<thread_state_t>(&ts), &stateCnt) == KERN_SUCCESS) {
                    uintptr_t pc = static_cast<uintptr_t>(arm_thread_state64_get_pc(ts));
                    uintptr_t lr = static_cast<uintptr_t>(arm_thread_state64_get_lr(ts));
                    uintptr_t sp = static_cast<uintptr_t>(arm_thread_state64_get_sp(ts));
                    uintptr_t fp = static_cast<uintptr_t>(arm_thread_state64_get_fp(ts));
                    pos = appendStr(buf, pos, cap, "PC: ");
                    pos = appendAddrWithImage(buf, pos, cap, pc);
                    pos = appendStr(buf, pos, cap, "\nLR: ");
                    pos = appendAddrWithImage(buf, pos, cap, lr);
                    pos = appendStr(buf, pos, cap, "\nSP: ");
                    pos = appendHex(buf, pos, cap, sp);
                    pos = appendStr(buf, pos, cap, "\n");
                    pos = appendRegisters(buf, pos, cap, ts);
                    writeFileRaw(gCrashPath, buf, pos);

                    pos = appendStr(buf, pos, cap, "Frames:\n");
                    uintptr_t curFp = fp;
                    for (int fi = 0; fi < 24 && curFp >= 0x100000000ULL && curFp < 0x0000800000000000ULL && (curFp & 0x7ULL) == 0; fi++) {
                        uintptr_t *pair = reinterpret_cast<uintptr_t *>(curFp);
                        uintptr_t nextFp = pair[0];
                        uintptr_t retAddr = pair[1] & 0x0000FFFFFFFFFFFFULL;
                        if (retAddr == 0) break;
                        pos = appendStr(buf, pos, cap, "  #");
                        pos = appendDec(buf, pos, cap, fi);
                        pos = appendStr(buf, pos, cap, " ");
                        pos = appendAddrWithImage(buf, pos, cap, retAddr);
                        pos = appendStr(buf, pos, cap, "\n");
                        if (nextFp <= curFp) break;
                        curFp = nextFp;
                    }
                    pos = appendTrailAndLogs(buf, pos, cap);
                    writeFileRaw(gCrashPath, buf, pos);
                }
            }
        }

        MachExcReply reply = {};
        reply.Head.msgh_bits = MACH_MSGH_BITS(MACH_MSGH_BITS_REMOTE(req.Head.msgh_bits), 0);
        reply.Head.msgh_size = sizeof(reply);
        reply.Head.msgh_remote_port = req.Head.msgh_remote_port;
        reply.Head.msgh_local_port = MACH_PORT_NULL;
        reply.Head.msgh_id = req.Head.msgh_id + 100;
        reply.NDR = NDR_record;
        reply.RetCode = KERN_FAILURE;
        mach_msg(&reply.Head, MACH_SEND_MSG, sizeof(reply), 0, MACH_PORT_NULL, MACH_MSG_TIMEOUT_NONE, MACH_PORT_NULL);
    }
    return nullptr;
}

static void installSignalAndMachHandlers(void) {
    if (gExcPort == MACH_PORT_NULL) {
        mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &gExcPort);
        mach_port_insert_right(mach_task_self(), gExcPort, gExcPort, MACH_MSG_TYPE_MAKE_SEND);
        pthread_create(&gExcThread, nullptr, machExceptionLoop, nullptr);
    }
    if (gExcPort != MACH_PORT_NULL) {
        exception_mask_t mask = EXC_MASK_BAD_ACCESS | EXC_MASK_BAD_INSTRUCTION | EXC_MASK_ARITHMETIC | EXC_MASK_SOFTWARE | EXC_MASK_BREAKPOINT | EXC_MASK_CRASH;
        task_set_exception_ports(mach_task_self(), mask, gExcPort, EXCEPTION_DEFAULT | MACH_EXCEPTION_CODES, ARM_THREAD_STATE64);
    }

    struct sigaction sa = {};
    sigemptyset(&sa.sa_mask);
    sa.sa_sigaction = crashSignalHandler;
    sa.sa_flags = SA_SIGINFO | SA_NODEFER;
    sigaction(SIGSEGV, &sa, nullptr);
    sigaction(SIGABRT, &sa, nullptr);
    sigaction(SIGBUS, &sa, nullptr);
    sigaction(SIGILL, &sa, nullptr);
    sigaction(SIGTRAP, &sa, nullptr);
    sigaction(SIGFPE, &sa, nullptr);
    sigaction(SIGSYS, &sa, nullptr);
}

static void rearmMachIfStolen(void) {
    if (gExcPort == MACH_PORT_NULL) return;
    exception_mask_t masks[EXC_TYPES_COUNT] = {};
    mach_msg_type_number_t cnt = EXC_TYPES_COUNT;
    mach_port_t ports[EXC_TYPES_COUNT] = {};
    exception_behavior_t behaviors[EXC_TYPES_COUNT] = {};
    thread_state_flavor_t flavors[EXC_TYPES_COUNT] = {};
    if (task_get_exception_ports(mach_task_self(), EXC_MASK_BAD_ACCESS, masks, &cnt, ports, behaviors, flavors) == KERN_SUCCESS) {
        bool ours = false;
        for (mach_msg_type_number_t i = 0; i < cnt; i++) {
            if (ports[i] == gExcPort) ours = true;
            if (ports[i] != MACH_PORT_NULL) mach_port_deallocate(mach_task_self(), ports[i]);
        }
        if (!ours) {
            installSignalAndMachHandlers();
        }
    }
}

static void cppTerminateHandler(void) {
    if (!gCrashHandling) {
        gCrashHandling = 1;
        refreshImageRanges();
        char buf[4096];
        size_t pos = 0;
        const size_t cap = sizeof(buf);
        buf[0] = '\0';
        pos = appendStr(buf, pos, cap, "C++ std::terminate\n");
        pos = appendThreadName(buf, pos, cap, pthread_self());
        pos = appendStr(buf, pos, cap, "Breadcrumb: ");
        pos = appendStr(buf, pos, cap, gBreadcrumb);
        pos = appendStr(buf, pos, cap, "\nLastExec: ");
        pos = appendStr(buf, pos, cap, gLastExec);
        pos = appendStr(buf, pos, cap, "\nModMenuBase: ");
        pos = appendHex(buf, pos, cap, gModMenuBase);
        pos = appendStr(buf, pos, cap, "\nRobloxLibBase: ");
        pos = appendHex(buf, pos, cap, gRobloxLibBase);
        pos = appendStr(buf, pos, cap, "\n");
        pos = appendMemoryAndUptime(buf, pos, cap);
        void *frames[24] = {};
        int fcnt = backtrace(frames, 24);
        pos = appendBacktraceFrames(buf, pos, cap, frames, fcnt);
        pos = appendTrailAndLogs(buf, pos, cap);
        writeFileRaw(gCrashPath, buf, pos);
    }
    abort();
}

static void atExitHandler(void) {
    if (!gCrashHandling && gInForeground) {
        refreshImageRanges();
        char buf[3072];
        size_t pos = 0;
        const size_t cap = sizeof(buf);
        pos = appendStr(buf, pos, cap, "Process exit() in foreground\n");
        pos = appendThreadName(buf, pos, cap, pthread_self());
        pos = appendStr(buf, pos, cap, "Breadcrumb: ");
        pos = appendStr(buf, pos, cap, gBreadcrumb);
        pos = appendStr(buf, pos, cap, "\nLastExec: ");
        pos = appendStr(buf, pos, cap, gLastExec);
        pos = appendStr(buf, pos, cap, "\nModMenuBase: ");
        pos = appendHex(buf, pos, cap, gModMenuBase);
        pos = appendStr(buf, pos, cap, "\nRobloxLibBase: ");
        pos = appendHex(buf, pos, cap, gRobloxLibBase);
        pos = appendStr(buf, pos, cap, "\n");
        pos = appendMemoryAndUptime(buf, pos, cap);
        void *frames[24] = {};
        int fcnt = backtrace(frames, 24);
        pos = appendBacktraceFrames(buf, pos, cap, frames, fcnt);
        pos = appendTrailAndLogs(buf, pos, cap);
        writeFileRaw(gCrashPath, buf, pos);
    }
}

static void uncaughtExceptionHandler(NSException *exception) {
    refreshImageRanges();
    char extra[2048];
    size_t pos = 0;
    const size_t cap = sizeof(extra);
    extra[0] = '\0';
    pos = appendMemoryAndUptime(extra, pos, cap);
    pos = appendTrailAndLogs(extra, pos, cap);
    NSString *report = [NSString stringWithFormat:@"ObjC Exception: %@\nReason: %@\nBreadcrumb: %s\nLastExec: %s\nModMenuBase: 0x%llx\nRobloxLibBase: 0x%llx\n%sStack:\n%@",
                        exception.name ?: @"unknown",
                        exception.reason ?: @"none",
                        gBreadcrumb,
                        gLastExec,
                        static_cast<unsigned long long>(gModMenuBase),
                        static_cast<unsigned long long>(gRobloxLibBase),
                        extra,
                        [[exception callStackSymbols] componentsJoinedByString:@"\n"] ?: @""];
    if (gCrashPath[0] != '\0') {
        NSString *path = [NSString stringWithUTF8String:gCrashPath];
        [report writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }
}

static UIViewController *findTopViewController(void) {
    UIWindow *win = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:[UIWindowScene class]]) {
            UIWindowScene *ws = (UIWindowScene *)scene;
            for (UIWindow *candidate in ws.windows) {
                if (candidate.isKeyWindow) {
                    win = candidate;
                    break;
                }
                if (!win && !candidate.isHidden) {
                    win = candidate;
                }
            }
        }
        if (win && win.isKeyWindow) {
            break;
        }
    }
    UIViewController *vc = win.rootViewController;
    while (vc.presentedViewController) {
        vc = vc.presentedViewController;
    }
    return vc;
}

static NSString *resolveDiscordAvatarUrl(NSString *userId, NSString *avatarRaw, NSString *avatarUrl) {
    if ([avatarUrl isKindOfClass:[NSString class]] && [avatarUrl hasPrefix:@"http"]) {
        return avatarUrl;
    }
    if ([avatarRaw isKindOfClass:[NSString class]] && avatarRaw.length > 0) {
        if ([avatarRaw hasPrefix:@"http"]) {
            return avatarRaw;
        }
        if (userId.length > 0) {
            NSString *ext = [avatarRaw hasPrefix:@"a_"] ? @"gif" : @"png";
            return [NSString stringWithFormat:@"https://cdn.discordapp.com/avatars/%@/%@.%@?size=256", userId, avatarRaw, ext];
        }
    }
    if (userId.length > 0 && userId.longLongValue > 0) {
        int64_t idx = (userId.longLongValue >> 22) % 6;
        return [NSString stringWithFormat:@"https://cdn.discordapp.com/embed/avatars/%lld.png", idx];
    }
    return nil;
}

static NSString *unsentCrashPath(void) {
    NSArray<NSString *> *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    return [(docs.firstObject ?: NSTemporaryDirectory()) stringByAppendingPathComponent:@"crash_unsent.txt"];
}

static void postWebhookWithAvatar(NSString *report,
                                  NSString *username,
                                  NSString *displayName,
                                  int64_t userId,
                                  NSString *avatarUrl,
                                  NSString *discordUsername,
                                  NSString *discordDisplayName,
                                  NSString *discordUserId,
                                  NSString *discordAvatarUrl,
                                  void (^done)(BOOL, NSString *)) {
    NSURL *url = [NSURL URLWithString:@"https://api.aethericed.xyz/crash-report"];
    if (!url || report.length == 0) {
        if (done) done(NO, @"empty report");
        return;
    }
    NSString *trimmedEmbed = report.length > 3800 ? [[report substringToIndex:3800] stringByAppendingString:@"\n..."] : report;
    NSString *ver = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"unknown";
    NSString *bid = [NSBundle mainBundle].bundleIdentifier ?: @"unknown";
    NSString *desc = [NSString stringWithFormat:@"```\n%@\n```", trimmedEmbed];
    NSMutableArray *fields = [NSMutableArray arrayWithObjects:
        @{@"name": @"Aetheric", @"value": @"3.00", @"inline": @YES},
        @{@"name": @"Bundle", @"value": bid, @"inline": @YES},
        @{@"name": @"Version", @"value": ver, @"inline": @YES},
        @{@"name": @"Device", @"value": [UIDevice currentDevice].model ?: @"iOS", @"inline": @YES},
        nil];
    NSMutableDictionary *embed = [NSMutableDictionary dictionaryWithDictionary:@{
        @"title": @"Aetheric Crash Report",
        @"description": desc,
        @"color": @(0xEF4444),
        @"fields": fields
    }];
    if (userId > 0 || username.length > 0) {
        NSString *profUrl = userId > 0 ? [NSString stringWithFormat:@"https://www.roblox.com/users/%lld/profile", userId] : nil;
        NSString *label = (displayName.length > 0 && username.length > 0 && ![displayName isEqualToString:username])
            ? [NSString stringWithFormat:@"%@ (@%@)", displayName, username]
            : (username.length > 0 ? [NSString stringWithFormat:@"@%@", username] : [NSString stringWithFormat:@"User %lld", userId]);
        NSMutableDictionary *author = [NSMutableDictionary dictionaryWithObject:label forKey:@"name"];
        if (profUrl.length > 0) {
            author[@"url"] = profUrl;
            [fields insertObject:@{@"name": @"Roblox Account", @"value": [NSString stringWithFormat:@"[%@](%@)", label, profUrl], @"inline": @NO} atIndex:0];
        } else {
            [fields insertObject:@{@"name": @"Roblox Account", @"value": label, @"inline": @NO} atIndex:0];
        }
        if (avatarUrl.length > 0) {
            author[@"icon_url"] = avatarUrl;
            embed[@"thumbnail"] = @{@"url": avatarUrl};
        }
        embed[@"author"] = author;
    } else {
        embed[@"author"] = @{@"name": @"Unknown"};
        [fields insertObject:@{@"name": @"Roblox Account", @"value": @"Unknown", @"inline": @NO} atIndex:0];
    }

    BOOL hasDiscord = (discordUsername.length > 0 || discordDisplayName.length > 0 || discordUserId.length > 0);
    NSMutableArray *embeds = [NSMutableArray arrayWithObject:embed];
    if (hasDiscord) {
        NSMutableDictionary *discordEmbed = [NSMutableDictionary dictionaryWithDictionary:@{
            @"title": @"Discord Account",
            @"color": @(0x5865F2)
        }];
        NSString *dLabel = (discordDisplayName.length > 0 && discordUsername.length > 0 && ![discordDisplayName isEqualToString:discordUsername])
            ? [NSString stringWithFormat:@"%@ (@%@)", discordDisplayName, discordUsername]
            : (discordUsername.length > 0 ? [NSString stringWithFormat:@"@%@", discordUsername] : (discordDisplayName.length > 0 ? discordDisplayName : [NSString stringWithFormat:@"User %@", discordUserId]));
        NSMutableDictionary *dAuthor = [NSMutableDictionary dictionaryWithObject:dLabel forKey:@"name"];
        if (discordUserId.length > 0) {
            dAuthor[@"url"] = [NSString stringWithFormat:@"https://discord.com/users/%@", discordUserId];
        }
        if (discordAvatarUrl.length > 0) {
            dAuthor[@"icon_url"] = discordAvatarUrl;
            discordEmbed[@"thumbnail"] = @{@"url": discordAvatarUrl};
        }
        discordEmbed[@"author"] = dAuthor;

        NSMutableArray *dFields = [NSMutableArray array];
        if (discordDisplayName.length > 0) {
            [dFields addObject:@{@"name": @"Name", @"value": discordDisplayName, @"inline": @YES}];
        }
        if (discordUsername.length > 0) {
            [dFields addObject:@{@"name": @"Username", @"value": [NSString stringWithFormat:@"@%@", discordUsername], @"inline": @YES}];
        }
        if (discordUserId.length > 0) {
            [dFields addObject:@{@"name": @"Discord ID", @"value": discordUserId, @"inline": @YES}];
        }
        if (dFields.count > 0) {
            discordEmbed[@"fields"] = dFields;
        }
        [embeds addObject:discordEmbed];
    }

    NSDictionary *payload = @{@"embeds": embeds};
    NSData *body = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
    if (!body) {
        if (done) done(NO, @"bad payload");
        return;
    }
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    req.timeoutInterval = 20.0;
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    req.HTTPBody = body;
    [[[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger code = [response isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        BOOL ok = (!error && code >= 200 && code < 300);
        NSString *why = @"";
        if (!ok && AETH_CRASH_FALLBACK[0]) {
            NSMutableURLRequest *r2 = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@AETH_CRASH_FALLBACK]];
            r2.HTTPMethod = @"POST";
            r2.timeoutInterval = 20.0;
            [r2 setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
            r2.HTTPBody = body;
            dispatch_semaphore_t sem = dispatch_semaphore_create(0);
            __block NSInteger c2 = 0;
            [[[NSURLSession sharedSession] dataTaskWithRequest:r2 completionHandler:^(NSData *d2, NSURLResponse *rs2, NSError *e2) {
                c2 = [rs2 isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)rs2).statusCode : 0;
                dispatch_semaphore_signal(sem);
            }] resume];
            dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 22 * NSEC_PER_SEC));
            if (c2 >= 200 && c2 < 300) ok = YES;
        }
        if (!ok) {
            NSString *b = data.length ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"";
            why = error ? error.localizedDescription : [NSString stringWithFormat:@"HTTP %ld %@", (long)code, b ?: @""];
            [report writeToFile:unsentCrashPath() atomically:YES encoding:NSUTF8StringEncoding error:nil];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            [ModMenuManager showToast:(ok ? @"Crash report sent" : @"Failed to send crash report")];
            if (done) done(ok, why);
        });
    }] resume];
}

static void sendCrashReportToWebhook(NSString *report, void (^done)(BOOL, NSString *)) {
    if (report.length == 0) {
        if (done) done(NO, @"empty report");
        return;
    }
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    NSString *username = [ud stringForKey:@"aetheric-roblox-username"] ?: @"";
    NSString *displayName = [ud stringForKey:@"aetheric-roblox-displayname"] ?: @"";
    int64_t userId = [[ud objectForKey:@"aetheric-roblox-userid"] longLongValue];

    __block NSString *discordToken = [ud stringForKey:@"aetheric-auth-token"] ?: @"";
    __block NSString *discordUsername = [ud stringForKey:@"aetheric-auth-username"] ?: @"";
    __block NSString *discordDisplayName = [ud stringForKey:@"aetheric-auth-display-name"] ?: @"";
    __block NSString *discordUserId = [ud stringForKey:@"aetheric-auth-user-id"] ?: @"";
    __block NSString *discordAvatarUrl = [ud stringForKey:@"aetheric-auth-avatar"] ?: @"";
    __block NSString *robloxAvatarUrl = nil;

    dispatch_group_t group = dispatch_group_create();
    NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    cfg.timeoutIntervalForRequest = 5.0;
    NSURLSession *sess = [NSURLSession sessionWithConfiguration:cfg];

    if (userId > 0) {
        NSURL *thumbUrl = [NSURL URLWithString:[NSString stringWithFormat:@"https://thumbnails.roblox.com/v1/users/avatar-headshot?userIds=%lld&size=150x150&format=Png&isCircular=false", userId]];
        if (thumbUrl) {
            dispatch_group_enter(group);
            [[sess dataTaskWithURL:thumbUrl completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
                (void)response;
                if (!error && data.length > 0) {
                    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
                    if ([obj isKindOfClass:[NSDictionary class]]) {
                        NSArray *arr = obj[@"data"];
                        if ([arr isKindOfClass:[NSArray class]] && arr.count > 0 && [arr[0] isKindOfClass:[NSDictionary class]]) {
                            NSString *u = arr[0][@"imageUrl"];
                            if ([u isKindOfClass:[NSString class]] && u.length > 0) {
                                robloxAvatarUrl = u;
                            }
                        }
                    }
                }
                dispatch_group_leave(group);
            }] resume];
        }
    }

    if (discordToken.length > 0 && (discordUsername.length == 0 || discordDisplayName.length == 0 || discordAvatarUrl.length == 0 || discordUserId.length == 0)) {
        NSURL *meUrl = [NSURL URLWithString:@"https://api.aethericed.xyz/auth/me"];
        if (meUrl) {
            NSMutableURLRequest *meReq = [NSMutableURLRequest requestWithURL:meUrl];
            meReq.timeoutInterval = 5.0;
            [meReq setValue:[NSString stringWithFormat:@"Bearer %@", discordToken] forHTTPHeaderField:@"Authorization"];
            dispatch_group_enter(group);
            [[sess dataTaskWithRequest:meReq completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
                NSInteger status = [response isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)response).statusCode : 0;
                if (!error && status == 200 && data.length > 0) {
                    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
                    if ([obj isKindOfClass:[NSDictionary class]]) {
                        NSDictionary *u = [obj[@"user"] isKindOfClass:[NSDictionary class]] ? obj[@"user"] : obj;
                        id rawId = u[@"user_id"] ?: (u[@"discord_id"] ?: u[@"id"]);
                        NSString *uid = [rawId isKindOfClass:[NSString class]] ? rawId : ([rawId isKindOfClass:[NSNumber class]] ? [rawId stringValue] : nil);
                        if (uid.length > 0) discordUserId = uid;
                        NSString *uname = u[@"username"];
                        if ([uname isKindOfClass:[NSString class]] && uname.length > 0) discordUsername = uname;
                        NSString *dname = u[@"global_name"] ?: (u[@"display_name"] ?: (u[@"displayName"] ?: u[@"name"]));
                        if ([dname isKindOfClass:[NSString class]] && dname.length > 0) discordDisplayName = dname;
                        NSString *resolved = resolveDiscordAvatarUrl(discordUserId, u[@"avatar"], u[@"avatar_url"] ?: u[@"avatarUrl"]);
                        if (resolved.length > 0) discordAvatarUrl = resolved;
                    }
                }
                dispatch_group_leave(group);
            }] resume];
        }
    } else if (discordAvatarUrl.length == 0 && discordUserId.length > 0) {
        discordAvatarUrl = resolveDiscordAvatarUrl(discordUserId, nil, nil) ?: @"";
    }

    dispatch_group_notify(group, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        postWebhookWithAvatar(report, username, displayName, userId, robloxAvatarUrl, discordUsername, discordDisplayName, discordUserId, discordAvatarUrl, done);
    });
}

static void autoSendCrashReport(NSString *report, BOOL force, void (^done)(BOOL, NSString *)) {
    if (report.length == 0 || (!force && [report isEqualToString:gLastAutoSent])) {
        if (done) done(YES, @"");
        return;
    }
    NSString *copy = [report copy];
    sendCrashReportToWebhook(report, ^(BOOL ok, NSString *why) {
        if (ok) gLastAutoSent = copy;
        if (done) done(ok, why);
    });
}

static void tryPresentAlertWithReport(NSString *report, NSInteger retriesLeft) {
    if (gCrashAlertActive) {
        return;
    }
    UIViewController *vc = findTopViewController();
    if (!vc) {
        if (retriesLeft > 0) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                tryPresentAlertWithReport(report, retriesLeft - 1);
            });
        }
        return;
    }

    gCrashAlertActive = YES;
    NSString *preview = report.length > 1100 ? [[report substringToIndex:1100] stringByAppendingString:@"\n..."] : report;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Aetheric Crash Detected"
                                                                   message:preview
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Send Crash Report"
                                              style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        gCrashAlertActive = NO;
        gFreezeWritten = 0;
        if (gCrashPath[0] != '\0') {
            unlink(gCrashPath);
        }
        autoSendCrashReport(report, YES, ^(BOOL ok, NSString *why) {
            UIViewController *top = findTopViewController();
            if (!top) return;
            UIAlertController *r = [UIAlertController alertControllerWithTitle:(ok ? @"Crash report sent" : @"Could not send report")
                                                                       message:(ok ? @"Thanks, it reached the team." : [NSString stringWithFormat:@"%@\n\nIt will retry on next launch.", why])
                                                                preferredStyle:UIAlertControllerStyleAlert];
            [r addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
            [top presentViewController:r animated:YES completion:nil];
        });
    }]];
    [vc presentViewController:alert animated:YES completion:nil];
}

}

@implementation AethericCrashReporter

+ (void)install {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        gStartNs = nowNs();
        gLastStageNs = gStartNs;
        NSArray<NSString *> *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
        NSString *dir = docs.firstObject ?: NSTemporaryDirectory();
        NSString *path = [dir stringByAppendingPathComponent:@"aetheric_last_crash.txt"];
        NSString *stagePath = [dir stringByAppendingPathComponent:@"aetheric_last_stage.txt"];
        strlcpy(gCrashPath, path.UTF8String ?: "", sizeof(gCrashPath));
        strlcpy(gStagePath, stagePath.UTF8String ?: "", sizeof(gStagePath));

        refreshImageRanges();
        installSignalAndMachHandlers();
        std::set_terminate(cppTerminateHandler);
        atexit(atExitHandler);
        NSSetUncaughtExceptionHandler(uncaughtExceptionHandler);

        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserverForName:UIApplicationDidFinishLaunchingNotification object:nil queue:nil usingBlock:^(__unused NSNotification *note) {
            gInForeground = 1;
            refreshImageRanges();
            installSignalAndMachHandlers();
            [self setBreadcrumb:"app:didFinishLaunching"];
        }];
        [nc addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:nil usingBlock:^(__unused NSNotification *note) {
            gInForeground = 1;
            __atomic_store_n(&gLastMainAckMs, nowMs(), __ATOMIC_RELAXED);
            refreshImageRanges();
            installSignalAndMachHandlers();
            [self setBreadcrumb:"app:active"];
        }];
        [nc addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:nil usingBlock:^(__unused NSNotification *note) {
            gInForeground = 0;
            clearStageFile();
        }];
        [nc addObserverForName:UIApplicationWillTerminateNotification object:nil queue:nil usingBlock:^(__unused NSNotification *note) {
            gInForeground = 0;
            clearStageFile();
        }];
    });
}

+ (void)rearm {
    refreshImageRanges();
    installSignalAndMachHandlers();
}

+ (void)setBreadcrumb:(const char *)tag {
    if (!tag) {
        return;
    }
    strlcpy(gBreadcrumb, tag, sizeof(gBreadcrumb));
    if (strncmp(tag, "whsj:", 5) != 0) gStageMs = nowMs();
    if (strcmp(tag, "session:ended") == 0) {
        __atomic_store_n(&gInSession, 0, __ATOMIC_RELAXED);
        __atomic_store_n(&gLastVmPumpMs, 0, __ATOMIC_RELAXED);
    } else if (strcmp(tag, "session:started") == 0) {
        __atomic_store_n(&gInSession, 1, __ATOMIC_RELAXED);
    }
    if (strcmp(tag, "whsj:register_env") == 0 || strcmp(tag, "whsj:pump_frame") == 0) {
        __atomic_store_n(&gInSession, 1, __ATOMIC_RELAXED);
        __atomic_store_n(&gLastVmPumpMs, nowMs(), __ATOMIC_RELAXED);
        return;
    }
    if (strcmp(tag, "whsj:idle") == 0) {
        __atomic_store_n(&gInSession, 1, __ATOMIC_RELAXED);
        __atomic_store_n(&gLastVmPumpMs, nowMs(), __ATOMIC_RELAXED);
        uint32_t cnt = ++gIdlePumpsSinceStage;
        if (cnt <= 10u || (cnt % 60u) == 0u) {
            rearmMachIfStolen();
        }
        if (gHasExecuted && (cnt == 1u || cnt == 5u || cnt == 30u || cnt == 60u || cnt == 90u || cnt == 120u)) {
            writeStageFile("whsj:post_exec");
        }
        return;
    }
    if (strcmp(tag, "execute:done") == 0) {
        gHasExecuted = true;
    }
    uint64_t now = nowNs();
    gLastStageNs = now;
    gIdlePumpsSinceStage = 0;
    uint64_t ms = gStartNs ? (now - gStartNs) / 1000000ULL : 0;
    char entry[112];
    size_t epos = 0;
    epos = appendStr(entry, epos, sizeof(entry), "+");
    epos = appendU64(entry, epos, sizeof(entry), ms);
    epos = appendStr(entry, epos, sizeof(entry), "ms ");
    epos = appendStr(entry, epos, sizeof(entry), tag);
    strlcpy(gTrail[gTrailHead], entry, sizeof(gTrail[0]));
    gTrailHead = (gTrailHead + 1) % kMaxTrail;
    if (gTrailCount < kMaxTrail) gTrailCount++;
    if (strncmp(tag, "ls:", 3) != 0) {
        writeStageFile(tag);
    }
}

+ (void)setLastExec:(NSString *)source {
    if (!source || source.length == 0) {
        strlcpy(gLastExec, "empty", sizeof(gLastExec));
        return;
    }
    NSString *oneLine = [[source stringByReplacingOccurrencesOfString:@"\r" withString:@" "] stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    if (oneLine.length > 120) {
        oneLine = [oneLine substringToIndex:120];
    }
    strlcpy(gLastExec, oneLine.UTF8String ?: "utf8_err", sizeof(gLastExec));
}

+ (void)recordLog:(NSString *)line {
    if (!line || line.length == 0) {
        return;
    }
    NSString *clean = [[line stringByReplacingOccurrencesOfString:@"\r" withString:@" "] stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    if (clean.length > 180) {
        clean = [clean substringToIndex:180];
    }
    strlcpy(gRecentLogs[gLogHead], clean.UTF8String ?: "", sizeof(gRecentLogs[0]));
    gLogHead = (gLogHead + 1) % kMaxLogs;
    if (gLogCount < kMaxLogs) gLogCount++;
}

+ (void)setRobloxAccount:(nullable NSString *)username displayName:(nullable NSString *)displayName userId:(int64_t)userId {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    if (username.length > 0) {
        [ud setObject:username forKey:@"aetheric-roblox-username"];
    }
    if (displayName.length > 0) {
        [ud setObject:displayName forKey:@"aetheric-roblox-displayname"];
    }
    if (userId > 0) {
        [ud setObject:@(userId) forKey:@"aetheric-roblox-userid"];
    }
}

+ (void)reportExecError:(NSString *)kind message:(NSString *)message {
    if (message.length == 0) {
        return;
    }
    NSString *msg = message.length > 1500 ? [message substringToIndex:1500] : message;
    NSString *key = [NSString stringWithFormat:@"%@|%@", kind ?: @"", msg];
    double now = [[NSDate date] timeIntervalSince1970];
    @synchronized (self) {
        if (!gExecSeen) {
            gExecSeen = [NSMutableDictionary dictionary];
        }
        NSNumber *prev = gExecSeen[key];
        if (prev && now - prev.doubleValue < 60.0) {
            return;
        }
        if (gExecSent >= 25) {
            return;
        }
        gExecSeen[key] = @(now);
        gExecSent++;
    }
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    NSDictionary *payload = @{
        @"kind": kind ?: @"",
        @"error": msg,
        @"platform": @"iOS",
        @"version": @"3.00",
        @"roblox_username": [ud stringForKey:@"aetheric-roblox-username"] ?: @"",
        @"roblox_display": [ud stringForKey:@"aetheric-roblox-displayname"] ?: @"",
        @"roblox_id": @([[ud objectForKey:@"aetheric-roblox-userid"] longLongValue]),
        @"discord_username": [ud stringForKey:@"aetheric-auth-username"] ?: @"",
        @"discord_id": [ud stringForKey:@"aetheric-auth-user-id"] ?: @"",
        @"script_preview": [NSString stringWithUTF8String:gLastExec] ?: @""
    };
    NSData *body = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
    NSURL *url = [NSURL URLWithString:@"https://api.aethericed.xyz/exec-error"];
    if (!body || !url) {
        return;
    }
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    req.timeoutInterval = 15.0;
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    req.HTTPBody = body;
    [[[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        (void)d;
        (void)r;
        (void)e;
    }] resume];
}

+ (void)presentPendingCrashAlertIfNeeded {
    NSString *report = nil;
    if (gCrashPath[0] != '\0') {
        NSString *path = [NSString stringWithUTF8String:gCrashPath];
        report = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
        if (report.length > 0) {
            unlink(gCrashPath);
        }
    }
    clearStageFile();
    NSString *unsent = [NSString stringWithContentsOfFile:unsentCrashPath() encoding:NSUTF8StringEncoding error:nil];
    if (unsent.length > 0) {
        [[NSFileManager defaultManager] removeItemAtPath:unsentCrashPath() error:nil];
        autoSendCrashReport(unsent, NO, nil);
    }
    NSString *fzp = freezeLastPath();
    NSString *fz = fzp ? [NSString stringWithContentsOfFile:fzp encoding:NSUTF8StringEncoding error:nil] : nil;
    if (fz.length > 0) {
        [[NSFileManager defaultManager] removeItemAtPath:fzp error:nil];
        NSString *fshown = fz.length > 1500 ? [fz substringToIndex:1500] : fz;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(9 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [ModMenuManager appendLog:[NSString stringWithFormat:@"Freeze: previous session froze\n%@", fshown]];
        });
    }
    if (!report || report.length == 0) {
        return;
    }
    autoSendCrashReport(report, NO, nil);
    NSString *shown = report.length > 1500 ? [report substringToIndex:1500] : report;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [ModMenuManager appendLog:[NSString stringWithFormat:@"Crash: previous session crashed\n%@", shown]];
    });
}

@end
