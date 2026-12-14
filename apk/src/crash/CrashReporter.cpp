#include "crash/CrashReporter.h"
#include "fs/VirtualFS.h"

#include <android/log.h>
#include <dlfcn.h>
#include <exception>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <ucontext.h>
#include <unistd.h>
#include <unwind.h>

namespace {

char gCrashPath[512] = {};
char gStatePath[512] = {};
char gBreadcrumb[128] = "init";
char gLastExec[256] = "";
uintptr_t gRobloxBase = 0;
uintptr_t gAethericBase = 0;
volatile sig_atomic_t gCrashHandling = 0;

void writeStr(int fd, const char *s) {
    if (fd >= 0 && s) {
        size_t n = 0;
        while (s[n]) n++;
        write(fd, s, n);
    }
}

void writeHex(int fd, uintptr_t v) {
    char buf[20];
    buf[0] = '0';
    buf[1] = 'x';
    int pos = 2;
    bool started = false;
    for (int shift = 60; shift >= 0; shift -= 4) {
        int d = static_cast<int>((v >> shift) & 0xF);
        if (d != 0 || started || shift == 0) {
            started = true;
            buf[pos++] = d < 10 ? ('0' + d) : ('a' + d - 10);
        }
    }
    buf[pos] = 0;
    writeStr(fd, buf);
}

void signalHandler(int sig, siginfo_t *info, void *uctx) {
    if (__sync_lock_test_and_set(&gCrashHandling, 1) != 0) {
        _exit(1);
    }
    int fd = open(gCrashPath, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd >= 0) {
        writeStr(fd, "Signal: ");
        writeHex(fd, static_cast<uintptr_t>(sig));
        if (info) {
            writeStr(fd, "\nFaultAddr: ");
            writeHex(fd, reinterpret_cast<uintptr_t>(info->si_addr));
        }
        writeStr(fd, "\nBreadcrumb: ");
        writeStr(fd, gBreadcrumb);
        writeStr(fd, "\nLastExec: ");
        writeStr(fd, gLastExec);
        writeStr(fd, "\nAethericBase: ");
        writeHex(fd, gAethericBase);
        writeStr(fd, "\nRobloxBase: ");
        writeHex(fd, gRobloxBase);
        if (uctx) {
            auto *uc = reinterpret_cast<ucontext_t *>(uctx);
            writeStr(fd, "\nPC: ");
            writeHex(fd, static_cast<uintptr_t>(uc->uc_mcontext.pc));
            writeStr(fd, "\nLR: ");
            writeHex(fd, static_cast<uintptr_t>(uc->uc_mcontext.regs[30]));
            writeStr(fd, "\nSP: ");
            writeHex(fd, static_cast<uintptr_t>(uc->uc_mcontext.sp));
        }
        writeStr(fd, "\n");
        close(fd);
    }
    unlink(gStatePath);
    signal(sig, SIG_DFL);
    raise(sig);
}

void onExitCheck(void) {
    if (gCrashHandling) {
        return;
    }
    int fd = open(gStatePath, O_RDONLY);
    if (fd >= 0) {
        close(fd);
        int cfd = open(gCrashPath, O_WRONLY | O_CREAT | O_TRUNC, 0644);
        if (cfd >= 0) {
            writeStr(cfd, "Silent Force-Close\nStage: ");
            writeStr(cfd, gBreadcrumb);
            writeStr(cfd, "\nLastExec: ");
            writeStr(cfd, gLastExec);
            writeStr(cfd, "\n");
            close(cfd);
        }
        unlink(gStatePath);
    }
}

}

void AethericCrashReporter::install() {
    std::string ws = AethericVirtualFS::shared().workspacePath();
    snprintf(gCrashPath, sizeof(gCrashPath), "%s/crash.txt", ws.c_str());
    snprintf(gStatePath, sizeof(gStatePath), "%s/session.state", ws.c_str());

    Dl_info dl {};
    if (dladdr(reinterpret_cast<const void *>(&AethericCrashReporter::install), &dl) && dl.dli_fbase) {
        gAethericBase = reinterpret_cast<uintptr_t>(dl.dli_fbase);
    }

    struct sigaction sa {};
    sa.sa_sigaction = signalHandler;
    sa.sa_flags = SA_SIGINFO | SA_RESETHAND;
    sigemptyset(&sa.sa_mask);
    int sigs[] = {SIGSEGV, SIGABRT, SIGBUS, SIGILL, SIGFPE, SIGTRAP};
    for (int s : sigs) {
        sigaction(s, &sa, nullptr);
    }
    atexit(onExitCheck);
}

void AethericCrashReporter::rearm() {
    int fd = open(gStatePath, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd >= 0) {
        writeStr(fd, gBreadcrumb);
        close(fd);
    }
}

void AethericCrashReporter::setBreadcrumb(const char *stage) {
    if (stage) {
        snprintf(gBreadcrumb, sizeof(gBreadcrumb), "%s", stage);
    }
}

void AethericCrashReporter::setLastExec(const std::string &source) {
    snprintf(gLastExec, sizeof(gLastExec), "%s", source.c_str());
}

void AethericCrashReporter::setRobloxBase(uintptr_t base) {
    gRobloxBase = base;
}

std::string AethericCrashReporter::consumePendingCrashReport() {
    std::string out = AethericVirtualFS::shared().readText("workspace/crash.txt");
    if (!out.empty()) {
        AethericVirtualFS::shared().deleteFile("workspace/crash.txt");
    }
    return out;
}
