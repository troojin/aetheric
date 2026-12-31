#include "crash/CrashReporter.h"
#if __has_include("CrashFallback.h")
#include "CrashFallback.h"
#endif
#ifndef AETH_CRASH_FALLBACK
#define AETH_CRASH_FALLBACK ""
#endif
#include "common/Log.h"
#include "fs/VirtualFS.h"
#include "network/Networking.h"

#include <android/log.h>
#include <dlfcn.h>
#include <exception>
#include <functional>
#include <map>
#include <thread>
#include <fcntl.h>
#include <jni.h>
#include <mutex>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <ucontext.h>
#include <unistd.h>
#include <unwind.h>

namespace {

static constexpr const char *kCrashWebhookUrl =
    "https://api.aethericed.xyz/crash-report";
static constexpr const char *kExecErrorUrl =
    "https://api.aethericed.xyz/exec-error";

char gCrashPath[512] = {};
char gStatePath[512] = {};
char gBreadcrumb[128] = "init";
char gLastExec[256] = "none";
uintptr_t gRobloxBase = 0;
uintptr_t gAethericBase = 0;
volatile sig_atomic_t gCrashHandling = 0;
volatile sig_atomic_t gInForeground = 1;
bool gInstalled = false;
struct sigaction gOldActions[64] = {};
std::mutex gSigMutex;
uint8_t gAltStack[65536] = {};
bool gAltStackReady = false;
uint64_t gStartMs = 0;
uint64_t gStageStartMs = 0;
uint64_t gIdlePumps = 0;
volatile uint64_t gLastMainAckMs = 0;
volatile uint64_t gLastVmPumpMs = 0;
volatile sig_atomic_t gInSession = 0;
volatile sig_atomic_t gFreezeWritten = 0;
bool gWatchdogRunning = false;

struct TrailEntry {
    uint64_t tMs;
    char stage[64];
};
static constexpr int kTrailCap = 40;
TrailEntry gTrail[kTrailCap] = {};
int gTrailHead = 0;
int gTrailCount = 0;

static constexpr int kLogCap = 12;
char gRecentLogs[kLogCap][256] = {};
int gLogHead = 0;
int gLogCount = 0;

std::mutex gAccountMutex;
std::string gRbxUsername;
std::string gRbxDisplayName;
int64_t gRbxUserId = 0;
std::string gDiscordUsername;
std::string gDiscordDisplayName;
std::string gDiscordUserId;
std::string gDiscordAvatarUrl;

uint64_t nowMs() {
    struct timespec ts {};
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return static_cast<uint64_t>(ts.tv_sec) * 1000ULL + static_cast<uint64_t>(ts.tv_nsec) / 1000000ULL;
}

void writeStr(int fd, const char *s) {
    if (fd >= 0 && s) {
        size_t n = 0;
        while (s[n]) n++;
        if (n > 0) {
            (void)write(fd, s, n);
        }
    }
}

void writeDec(int fd, uint64_t v) {
    char buf[32];
    int pos = 0;
    if (v == 0) {
        buf[pos++] = '0';
    } else {
        char rev[32];
        int rp = 0;
        while (v > 0) {
            rev[rp++] = static_cast<char>('0' + (v % 10));
            v /= 10;
        }
        while (rp > 0) {
            buf[pos++] = rev[--rp];
        }
    }
    buf[pos] = 0;
    writeStr(fd, buf);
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
            buf[pos++] = static_cast<char>(d < 10 ? ('0' + d) : ('a' + d - 10));
        }
    }
    buf[pos] = 0;
    writeStr(fd, buf);
}

void writeContextFooter(int fd) {
    uint64_t now = nowMs();
    uint64_t up = (gStartMs && now >= gStartMs) ? (now - gStartMs) : 0;
    uint64_t age = (gStageStartMs && now >= gStageStartMs) ? (now - gStageStartMs) : 0;
    writeStr(fd, "\nBuild: 3.00\nUptimeMs: ");
    writeDec(fd, up);
    writeStr(fd, " | StageAgeMs: ");
    writeDec(fd, age);
    writeStr(fd, " | IdlePumps: ");
    writeDec(fd, gIdlePumps);

    uint64_t ack = gLastMainAckMs, pump = gLastVmPumpMs;
    writeStr(fd, "\nForeground: ");
    writeStr(fd, gInForeground ? "yes" : "no");
    writeStr(fd, " | InSession: ");
    writeStr(fd, gInSession ? "yes" : "no");
    writeStr(fd, " | MainAckAgoMs: ");
    writeDec(fd, (ack && now >= ack) ? now - ack : 0);
    writeStr(fd, " | VmPumpAgoMs: ");
    writeDec(fd, (pump && now >= pump) ? now - pump : 0);

    char st[2048] = {};
    int sfd = open("/proc/self/status", O_RDONLY);
    if (sfd >= 0) {
        (void)read(sfd, st, sizeof(st) - 1);
        close(sfd);
        const char *keys[] = {"VmRSS:", "VmSize:", "Threads:"};
        writeStr(fd, "\nProc:");
        for (const char *k : keys) {
            const char *p = strstr(st, k);
            if (!p) continue;
            writeStr(fd, " ");
            while (*p && *p != '\n') {
                if (*p != '\t') (void)write(fd, p, 1);
                p++;
            }
            writeStr(fd, " |");
        }
    }

    writeStr(fd, "\nTrail:");
    int start = (gTrailCount < kTrailCap) ? 0 : gTrailHead;
    for (int i = 0; i < gTrailCount; i++) {
        int idx = (start + i) % kTrailCap;
        writeStr(fd, "\n  +");
        writeDec(fd, gTrail[idx].tMs);
        writeStr(fd, "ms ");
        writeStr(fd, gTrail[idx].stage);
    }

    if (gLogCount > 0) {
        writeStr(fd, "\nRecentLogs:");
        int lstart = (gLogCount < kLogCap) ? 0 : gLogHead;
        for (int i = 0; i < gLogCount; i++) {
            int idx = (lstart + i) % kLogCap;
            writeStr(fd, "\n  ");
            writeStr(fd, gRecentLogs[idx]);
        }
    }
    writeStr(fd, "\n");
}

struct UnwindState {
    int fd;
    int count;
};

_Unwind_Reason_Code unwindCallback(struct _Unwind_Context *ctx, void *arg) {
    auto *st = reinterpret_cast<UnwindState *>(arg);
    if (!st || st->count >= 24) {
        return _URC_END_OF_STACK;
    }
    uintptr_t pc = _Unwind_GetIP(ctx);
    if (pc != 0) {
        writeStr(st->fd, "\n  #");
        writeDec(st->fd, static_cast<uint64_t>(st->count));
        writeStr(st->fd, " ");
        writeHex(st->fd, pc);
        if (gAethericBase && pc >= gAethericBase && pc < gAethericBase + 0x2000000ULL) {
            writeStr(st->fd, " (libaetheric+");
            writeHex(st->fd, pc - gAethericBase);
            writeStr(st->fd, ")");
        } else if (gRobloxBase && pc >= gRobloxBase && pc < gRobloxBase + 0x10000000ULL) {
            writeStr(st->fd, " (libroblox+");
            writeHex(st->fd, pc - gRobloxBase);
            writeStr(st->fd, ")");
        }
        st->count++;
    }
    return _URC_NO_REASON;
}

const char *signalName(int sig) {
    switch (sig) {
        case SIGSEGV: return "SIGSEGV";
        case SIGABRT: return "SIGABRT";
        case SIGBUS: return "SIGBUS";
        case SIGILL: return "SIGILL";
        case SIGFPE: return "SIGFPE";
        default: return "SIGNAL";
    }
}

void callOldAction(int sig, siginfo_t *info, void *uctx) {
    if (sig <= 0 || sig >= 64) {
        _exit(1);
    }
    const struct sigaction &old = gOldActions[sig];
    if ((old.sa_flags & SA_SIGINFO) && old.sa_sigaction) {
        old.sa_sigaction(sig, info, uctx);
        return;
    }
    if (old.sa_handler != SIG_DFL && old.sa_handler != SIG_IGN && old.sa_handler != nullptr) {
        old.sa_handler(sig);
        return;
    }
    sigaction(sig, &old, nullptr);
    raise(sig);
}

bool shouldForwardToRuntime(int sig, void *uctx) {
    if ((sig != SIGSEGV && sig != SIGBUS) || !uctx || sig <= 0 || sig >= 64) {
        return false;
    }
    const struct sigaction &old = gOldActions[sig];
    bool hasCustomOld = ((old.sa_flags & SA_SIGINFO) && old.sa_sigaction != nullptr) ||
                        (old.sa_handler != SIG_DFL && old.sa_handler != SIG_IGN && old.sa_handler != nullptr);
    if (!hasCustomOld) {
        return false;
    }
    auto *uc = reinterpret_cast<ucontext_t *>(uctx);
    uintptr_t pc = static_cast<uintptr_t>(uc->uc_mcontext.pc);
    if (gAethericBase && pc >= gAethericBase && pc < gAethericBase + 0x2000000ULL) {
        return false;
    }
    if (gRobloxBase && pc >= gRobloxBase && pc < gRobloxBase + 0x10000000ULL) {
        return false;
    }
    Dl_info dli {};
    if (dladdr(reinterpret_cast<const void *>(pc), &dli) && dli.dli_fname) {
        if (strstr(dli.dli_fname, "libaetheric") != nullptr || strstr(dli.dli_fname, "libroblox") != nullptr) {
            return false;
        }
    }
    return true;
}

void signalHandler(int sig, siginfo_t *info, void *uctx) {
    if (shouldForwardToRuntime(sig, uctx)) {
        callOldAction(sig, info, uctx);
        return;
    }
    if (__sync_lock_test_and_set(&gCrashHandling, 1) != 0) {
        _exit(1);
    }
    int fd = open(gCrashPath, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd >= 0) {
        writeStr(fd, "Signal: ");
        writeStr(fd, signalName(sig));
        writeStr(fd, " (");
        writeDec(fd, static_cast<uint64_t>(sig));
        writeStr(fd, ")");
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
        writeStr(fd, "\nFrames:");
        UnwindState st {fd, 0};
        _Unwind_Backtrace(unwindCallback, &st);
        writeContextFooter(fd);
        close(fd);
    }
    unlink(gStatePath);
    if (sig > 0 && sig < 64) {
        sigaction(sig, &gOldActions[sig], nullptr);
    } else {
        signal(sig, SIG_DFL);
    }
    raise(sig);
}

void terminateHandler() {
    if (__sync_lock_test_and_set(&gCrashHandling, 1) != 0) {
        _exit(1);
    }
    int fd = open(gCrashPath, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd >= 0) {
        writeStr(fd, "C++ std::terminate\nBreadcrumb: ");
        writeStr(fd, gBreadcrumb);
        writeStr(fd, "\nLastExec: ");
        writeStr(fd, gLastExec);
        writeStr(fd, "\nAethericBase: ");
        writeHex(fd, gAethericBase);
        writeStr(fd, "\nRobloxBase: ");
        writeHex(fd, gRobloxBase);
        writeStr(fd, "\nFrames:");
        UnwindState st {fd, 0};
        _Unwind_Backtrace(unwindCallback, &st);
        writeContextFooter(fd);
        close(fd);
    }
    unlink(gStatePath);
    abort();
}

void onExitCheck(void) {
    if (gCrashHandling || !gInForeground) {
        return;
    }
    int fd = open(gStatePath, O_RDONLY);
    if (fd >= 0) {
        close(fd);
        int cfd = open(gCrashPath, O_WRONLY | O_CREAT | O_TRUNC, 0644);
        if (cfd >= 0) {
            writeStr(cfd, "Silent Force-Close (no signal/Java exception caught)\nStage: ");
            writeStr(cfd, gBreadcrumb);
            writeStr(cfd, "\nLastExec: ");
            writeStr(cfd, gLastExec);
            writeStr(cfd, "\nAethericBase: ");
            writeHex(cfd, gAethericBase);
            writeStr(cfd, "\nRobloxBase: ");
            writeHex(cfd, gRobloxBase);
            writeContextFooter(cfd);
            close(cfd);
        }
        unlink(gStatePath);
    }
}

void ensureParentDir(const char *path) {
    if (!path) return;
    char tmp[512];
    snprintf(tmp, sizeof(tmp), "%s", path);
    for (char *p = tmp + 1; *p; p++) {
        if (*p == '/') {
            *p = '\0';
            mkdir(tmp, 0755);
            *p = '/';
        }
    }
}

std::string resolveEarlyWorkspaceDir() {
    char cmd[256] = {};
    int fd = open("/proc/self/cmdline", O_RDONLY);
    if (fd >= 0) {
        ssize_t n = read(fd, cmd, sizeof(cmd) - 1);
        close(fd);
        if (n > 0) {
            cmd[n] = '\0';
            std::string pkg(cmd);
            size_t colon = pkg.find(':');
            if (colon != std::string::npos) pkg.resize(colon);
            if (!pkg.empty()) {
                std::string u0 = "/data/user/0/" + pkg + "/files";
                if (access(u0.c_str(), W_OK) == 0) {
                    return u0 + "/Aetheric/workspace";
                }
                std::string dd = "/data/data/" + pkg + "/files";
                if (access(dd.c_str(), W_OK) == 0) {
                    return dd + "/Aetheric/workspace";
                }
            }
        }
    }
    return AethericVirtualFS::shared().workspacePath();
}

std::string extractJsonString(const std::string &json, const char *key) {
    if (json.empty() || !key) return "";
    std::string needle = std::string("\"") + key + "\":";
    size_t pos = json.find(needle);
    if (pos == std::string::npos) return "";
    pos += needle.size();
    while (pos < json.size() && (json[pos] == ' ' || json[pos] == '\t')) pos++;
    if (pos >= json.size()) return "";
    if (json[pos] == '"') {
        pos++;
        std::string out;
        while (pos < json.size() && json[pos] != '"') {
            if (json[pos] == '\\' && pos + 1 < json.size()) {
                pos++;
            }
            out.push_back(json[pos++]);
        }
        return out;
    }
    if (json.compare(pos, 4, "null") == 0) return "";
    size_t end = pos;
    while (end < json.size() && json[end] != ',' && json[end] != '}' && json[end] != ' ') end++;
    return json.substr(pos, end - pos);
}

std::string resolveDiscordAvatarUrl(const std::string &uid, const std::string &avatarRaw, const std::string &avatarUrl) {
    if (avatarUrl.rfind("http", 0) == 0) {
        return avatarUrl;
    }
    if (!avatarRaw.empty()) {
        if (avatarRaw.rfind("http", 0) == 0) return avatarRaw;
        if (!uid.empty()) {
            const char *ext = (avatarRaw.rfind("a_", 0) == 0) ? "gif" : "png";
            return "https://cdn.discordapp.com/avatars/" + uid + "/" + avatarRaw + "." + ext + "?size=256";
        }
    }
    if (!uid.empty()) {
        unsigned long long num = strtoull(uid.c_str(), nullptr, 10);
        if (num > 0) {
            return "https://cdn.discordapp.com/embed/avatars/" + std::to_string((num >> 22) % 6ULL) + ".png";
        }
    }
    return "";
}

void readDiscordPrefsFromJni(std::string &tok, std::string &uname, std::string &dname, std::string &uid, std::string &av) {
    JavaVM *vm = AethericNetworking::javaVM();
    if (!vm) return;
    JNIEnv *env = nullptr;
    bool attached = false;
    if (vm->GetEnv(reinterpret_cast<void **>(&env), JNI_VERSION_1_6) != JNI_OK) {
        if (vm->AttachCurrentThread(&env, nullptr) != JNI_OK || !env) return;
        attached = true;
    }
    jclass atCls = env->FindClass("android/app/ActivityThread");
    if (env->ExceptionCheck()) { env->ExceptionClear(); atCls = nullptr; }
    jobject app = nullptr;
    if (atCls) {
        jmethodID curMid = env->GetStaticMethodID(atCls, "currentApplication", "()Landroid/app/Application;");
        if (env->ExceptionCheck()) { env->ExceptionClear(); curMid = nullptr; }
        if (curMid) app = env->CallStaticObjectMethod(atCls, curMid);
        if (env->ExceptionCheck()) { env->ExceptionClear(); app = nullptr; }
        env->DeleteLocalRef(atCls);
    }
    if (app) {
        jclass ctxCls = env->GetObjectClass(app);
        jmethodID spMid = ctxCls ? env->GetMethodID(ctxCls, "getSharedPreferences", "(Ljava/lang/String;I)Landroid/content/SharedPreferences;") : nullptr;
        if (env->ExceptionCheck()) { env->ExceptionClear(); spMid = nullptr; }
        jstring pName = spMid ? env->NewStringUTF("aetheric_menu_prefs") : nullptr;
        jobject sp = (spMid && pName) ? env->CallObjectMethod(app, spMid, pName, 0) : nullptr;
        if (env->ExceptionCheck()) { env->ExceptionClear(); sp = nullptr; }
        if (pName) env->DeleteLocalRef(pName);
        if (ctxCls) env->DeleteLocalRef(ctxCls);
        if (sp) {
            jclass spCls = env->GetObjectClass(sp);
            jmethodID gsMid = spCls ? env->GetMethodID(spCls, "getString", "(Ljava/lang/String;Ljava/lang/String;)Ljava/lang/String;") : nullptr;
            if (env->ExceptionCheck()) { env->ExceptionClear(); gsMid = nullptr; }
            auto getPref = [&](const char *k) -> std::string {
                if (!gsMid) return "";
                jstring jk = env->NewStringUTF(k);
                jstring jdef = env->NewStringUTF("");
                jstring jv = reinterpret_cast<jstring>(env->CallObjectMethod(sp, gsMid, jk, jdef));
                if (env->ExceptionCheck()) { env->ExceptionClear(); jv = nullptr; }
                env->DeleteLocalRef(jk);
                env->DeleteLocalRef(jdef);
                std::string res;
                if (jv) {
                    const char *utf = env->GetStringUTFChars(jv, nullptr);
                    if (utf) {
                        res = utf;
                        env->ReleaseStringUTFChars(jv, utf);
                    }
                    env->DeleteLocalRef(jv);
                }
                return res;
            };
            if (tok.empty()) tok = getPref("authToken");
            if (uname.empty()) uname = getPref("authUsername");
            if (uname.empty()) uname = getPref("authUser");
            if (dname.empty()) dname = getPref("authDisplayName");
            if (uid.empty()) uid = getPref("authUserId");
            if (av.empty()) av = getPref("authAvatar");
            if (spCls) env->DeleteLocalRef(spCls);
            env->DeleteLocalRef(sp);
        }
        env->DeleteLocalRef(app);
    }
    if (attached) vm->DetachCurrentThread();
}

const char *gCheckSrc = "watchdog";

void writeFreezeReport(const char *kind, uint64_t hangMs, uint64_t limitMs) {
    if (!gCrashPath[0] || gCrashHandling) return;
    ensureParentDir(gCrashPath);
    int fd = open(gCrashPath, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd < 0) return;
    writeStr(fd, "App Freeze / Hang Detected\nKind: ");
    writeStr(fd, kind ? kind : "Hang");
    writeStr(fd, " (");
    writeDec(fd, hangMs);
    writeStr(fd, "ms, limit ");
    writeDec(fd, limitMs);
    writeStr(fd, "ms)\nTrigger: ");
    writeStr(fd, gCheckSrc);
    writeStr(fd, "\nBreadcrumb: ");
    writeStr(fd, gBreadcrumb);
    writeStr(fd, "\nStageAgeMs: ");
    writeDec(fd, gStageStartMs && nowMs() >= gStageStartMs ? nowMs() - gStageStartMs : 0);
    writeStr(fd, "\nLastExec: ");
    writeStr(fd, gLastExec);
    writeStr(fd, "\nAethericBase: ");
    writeHex(fd, gAethericBase);
    writeStr(fd, "\nRobloxBase: ");
    writeHex(fd, gRobloxBase);
    writeContextFooter(fd);
    close(fd);
    gFreezeWritten = 1;
}

void checkFreezeState(uint64_t uiThresholdMs, uint64_t vmExecThresholdMs, uint64_t vmIdleThresholdMs) {
    if (gFreezeWritten || gCrashHandling || !gCrashPath[0]) return;
    uint64_t cur = nowMs();
    uint64_t mainAck = __atomic_load_n(&gLastMainAckMs, __ATOMIC_RELAXED);
    uint64_t uiHang = (mainAck > 0 && cur > mainAck) ? (cur - mainAck) : 0;
    if (uiHang >= uiThresholdMs) {
        writeFreezeReport("UI Main Thread Hang", uiHang, uiThresholdMs);
        return;
    }
    bool inSess = (__atomic_load_n(&gInSession, __ATOMIC_RELAXED) != 0);
    if (!inSess) return;
    uint64_t vmPump = __atomic_load_n(&gLastVmPumpMs, __ATOMIC_RELAXED);
    uint64_t vmHang = (vmPump > 0 && cur > vmPump) ? (cur - vmPump) : 0;
    bool inExec = (strncmp(gBreadcrumb, "execute:", 8) == 0 && strcmp(gBreadcrumb, "execute:done") != 0);
    uint64_t lim = inExec ? vmExecThresholdMs : vmIdleThresholdMs;
    if (vmHang >= lim) {
        writeFreezeReport(inExec ? "Script Execution Hang" : "Roblox VM Hang", vmHang, lim);
    }
}

bool gFreezeSent = false;

void *watchdogThreadMain(void *arg) {
    (void)arg;
    __atomic_store_n(&gLastMainAckMs, nowMs(), __ATOMIC_RELAXED);
    while (true) {
        usleep(1000000);
        AethericCrashReporter::ensureSignalHandlers();
        if (!gInForeground || gCrashHandling) {
            __atomic_store_n(&gLastMainAckMs, nowMs(), __ATOMIC_RELAXED);
            continue;
        }
        checkFreezeState(4500ULL, 9000ULL, 10000ULL);
        if (!gFreezeWritten) gFreezeSent = false;
        if (gFreezeWritten && !gFreezeSent) {
            gFreezeSent = true;
            std::string rep;
            if (FILE *f = fopen(gCrashPath, "rb")) {
                char b[4096];
                size_t n;
                while ((n = fread(b, 1, sizeof(b), f)) > 0) rep.append(b, n);
                fclose(f);
            }
            if (!rep.empty()) {
                unlink(gCrashPath);
                {
                    std::string fp = gCrashPath;
                    size_t sl = fp.find_last_of('/');
                    if (sl != std::string::npos) {
                        fp = fp.substr(0, sl + 1) + "freeze_last.txt";
                        if (FILE *wf = fopen(fp.c_str(), "wb")) {
                            fwrite(rep.data(), 1, rep.size(), wf);
                            fclose(wf);
                        }
                    }
                }
                std::string err;
                AethericCrashReporter::sendCrashReportToWebhook(rep, &err);
            }
        }
    }
    return nullptr;
}

const char *exitReasonName(int reason) {
    switch (reason) {
        case 1: return "EXIT_SELF";
        case 2: return "SIGNALED";
        case 3: return "LOW_MEMORY";
        case 4: return "CRASH";
        case 5: return "CRASH_NATIVE";
        case 6: return "ANR";
        case 7: return "INITIALIZATION_FAILURE";
        case 8: return "PERMISSION_CHANGE";
        case 9: return "EXCESSIVE_RESOURCE_USAGE";
        case 10: return "USER_REQUESTED";
        case 11: return "USER_STOPPED";
        case 12: return "DEPENDENCY_DIED";
        case 13: return "OTHER";
        case 14: return "FREEZER";
        case 15: return "PACKAGE_STATE_CHANGE";
        case 16: return "PACKAGE_UPDATED";
        default: return "UNKNOWN";
    }
}

struct ExitInfoResult {
    std::string summary;
    bool benignExit = false;
};

static bool containsIgnoreCase(const std::string &haystack, const char *needle) {
    if (!needle || !needle[0]) return false;
    std::string h = haystack;
    std::string n = needle;
    for (char &c : h) c = static_cast<char>(tolower(static_cast<unsigned char>(c)));
    for (char &c : n) c = static_cast<char>(tolower(static_cast<unsigned char>(c)));
    return h.find(n) != std::string::npos;
}

static bool isBenignProcessExit(int reason, int status, const std::string &desc, const std::string &pname, const std::string &mainPkg) {
    if (reason == 10 || reason == 11) {
        return true;
    }
    if (reason == 1 && status == 0) {
        return true;
    }
    if (reason == 13 && status == 0) {
        if (containsIgnoreCase(desc, "swipe") ||
            containsIgnoreCase(desc, "remove") ||
            containsIgnoreCase(desc, "user") ||
            containsIgnoreCase(desc, "clean") ||
            containsIgnoreCase(desc, "force")) {
            return true;
        }
    }
    if (!mainPkg.empty() && !pname.empty() && pname != mainPkg) {
        if (reason != 4 && reason != 5 && reason != 6 && reason != 2 && reason != 3) {
            return true;
        }
    }
    return false;
}

ExitInfoResult queryPreviousExitInfoFromJni() {
    ExitInfoResult res;
    JavaVM *vm = AethericNetworking::javaVM();
    if (!vm) return res;
    JNIEnv *env = nullptr;
    bool attached = false;
    if (vm->GetEnv(reinterpret_cast<void **>(&env), JNI_VERSION_1_6) != JNI_OK) {
        if (vm->AttachCurrentThread(&env, nullptr) != JNI_OK || !env) return res;
        attached = true;
    }
    jclass verCls = env->FindClass("android/os/Build$VERSION");
    if (env->ExceptionCheck()) { env->ExceptionClear(); verCls = nullptr; }
    jint sdkInt = 0;
    if (verCls) {
        jfieldID sdkFid = env->GetStaticFieldID(verCls, "SDK_INT", "I");
        if (env->ExceptionCheck()) { env->ExceptionClear(); sdkFid = nullptr; }
        if (sdkFid) sdkInt = env->GetStaticIntField(verCls, sdkFid);
        env->DeleteLocalRef(verCls);
    }
    if (sdkInt < 30) {
        if (attached) vm->DetachCurrentThread();
        return res;
    }
    jclass atCls = env->FindClass("android/app/ActivityThread");
    if (env->ExceptionCheck()) { env->ExceptionClear(); atCls = nullptr; }
    jobject app = nullptr;
    if (atCls) {
        jmethodID curMid = env->GetStaticMethodID(atCls, "currentApplication", "()Landroid/app/Application;");
        if (env->ExceptionCheck()) { env->ExceptionClear(); curMid = nullptr; }
        if (curMid) app = env->CallStaticObjectMethod(atCls, curMid);
        if (env->ExceptionCheck()) { env->ExceptionClear(); app = nullptr; }
        env->DeleteLocalRef(atCls);
    }
    if (app) {
        jclass ctxCls = env->GetObjectClass(app);
        jmethodID pkgMid = ctxCls ? env->GetMethodID(ctxCls, "getPackageName", "()Ljava/lang/String;") : nullptr;
        jmethodID svcMid = ctxCls ? env->GetMethodID(ctxCls, "getSystemService", "(Ljava/lang/String;)Ljava/lang/Object;") : nullptr;
        if (env->ExceptionCheck()) { env->ExceptionClear(); pkgMid = nullptr; svcMid = nullptr; }
        jstring pkgStr = pkgMid ? reinterpret_cast<jstring>(env->CallObjectMethod(app, pkgMid)) : nullptr;
        if (env->ExceptionCheck()) { env->ExceptionClear(); pkgStr = nullptr; }
        std::string pkgName;
        if (pkgStr) {
            const char *pu = env->GetStringUTFChars(pkgStr, nullptr);
            if (pu) {
                pkgName = pu;
                env->ReleaseStringUTFChars(pkgStr, pu);
            }
        }
        jstring svcKey = env->NewStringUTF("activity");
        jobject am = (svcMid && svcKey) ? env->CallObjectMethod(app, svcMid, svcKey) : nullptr;
        if (env->ExceptionCheck()) { env->ExceptionClear(); am = nullptr; }
        if (svcKey) env->DeleteLocalRef(svcKey);
        if (ctxCls) env->DeleteLocalRef(ctxCls);
        if (am && pkgStr) {
            jclass amCls = env->GetObjectClass(am);
            jmethodID histMid = amCls ? env->GetMethodID(amCls, "getHistoricalProcessExitReasons", "(Ljava/lang/String;II)Ljava/util/List;") : nullptr;
            if (env->ExceptionCheck()) { env->ExceptionClear(); histMid = nullptr; }
            jobject list = histMid ? env->CallObjectMethod(am, histMid, pkgStr, 0, 10) : nullptr;
            if (env->ExceptionCheck()) { env->ExceptionClear(); list = nullptr; }
            if (amCls) env->DeleteLocalRef(amCls);
            if (list) {
                jclass listCls = env->GetObjectClass(list);
                jmethodID sizeMid = listCls ? env->GetMethodID(listCls, "size", "()I") : nullptr;
                jmethodID getMid = listCls ? env->GetMethodID(listCls, "get", "(I)Ljava/lang/Object;") : nullptr;
                if (env->ExceptionCheck()) { env->ExceptionClear(); sizeMid = nullptr; getMid = nullptr; }
                jint sz = sizeMid ? env->CallIntMethod(list, sizeMid) : 0;
                if (env->ExceptionCheck()) { env->ExceptionClear(); sz = 0; }
                if (sz > 0 && getMid) {
                    jobject pickedInfo = nullptr;
                    for (jint idx = 0; idx < sz; idx++) {
                        jobject cand = env->CallObjectMethod(list, getMid, idx);
                        if (env->ExceptionCheck()) { env->ExceptionClear(); cand = nullptr; }
                        if (!cand) continue;
                        jclass cCls = env->GetObjectClass(cand);
                        jmethodID pMid = cCls ? env->GetMethodID(cCls, "getProcessName", "()Ljava/lang/String;") : nullptr;
                        if (env->ExceptionCheck()) { env->ExceptionClear(); pMid = nullptr; }
                        jstring jp = pMid ? reinterpret_cast<jstring>(env->CallObjectMethod(cand, pMid)) : nullptr;
                        if (env->ExceptionCheck()) { env->ExceptionClear(); jp = nullptr; }
                        std::string candPname;
                        if (jp) {
                            const char *pu = env->GetStringUTFChars(jp, nullptr);
                            if (pu) {
                                candPname = pu;
                                env->ReleaseStringUTFChars(jp, pu);
                            }
                            env->DeleteLocalRef(jp);
                        }
                        if (cCls) env->DeleteLocalRef(cCls);
                        if (!pickedInfo) {
                            pickedInfo = cand;
                        }
                        if (!pkgName.empty() && candPname == pkgName) {
                            if (pickedInfo != cand) {
                                env->DeleteLocalRef(pickedInfo);
                                pickedInfo = cand;
                            }
                            break;
                        }
                        if (pickedInfo != cand) {
                            env->DeleteLocalRef(cand);
                        }
                    }
                    jobject info = pickedInfo;
                    if (info) {
                        jclass iCls = env->GetObjectClass(info);
                        auto callInt = [&](const char *m) -> jint {
                            jmethodID mid = iCls ? env->GetMethodID(iCls, m, "()I") : nullptr;
                            if (env->ExceptionCheck()) { env->ExceptionClear(); return -1; }
                            jint v = mid ? env->CallIntMethod(info, mid) : -1;
                            if (env->ExceptionCheck()) { env->ExceptionClear(); return -1; }
                            return v;
                        };
                        auto callLong = [&](const char *m) -> jlong {
                            jmethodID mid = iCls ? env->GetMethodID(iCls, m, "()J") : nullptr;
                            if (env->ExceptionCheck()) { env->ExceptionClear(); return -1; }
                            jlong v = mid ? env->CallLongMethod(info, mid) : -1;
                            if (env->ExceptionCheck()) { env->ExceptionClear(); return -1; }
                            return v;
                        };
                        auto callStr = [&](const char *m) -> std::string {
                            jmethodID mid = iCls ? env->GetMethodID(iCls, m, "()Ljava/lang/String;") : nullptr;
                            if (env->ExceptionCheck()) { env->ExceptionClear(); return ""; }
                            jstring js = mid ? reinterpret_cast<jstring>(env->CallObjectMethod(info, mid)) : nullptr;
                            if (env->ExceptionCheck()) { env->ExceptionClear(); return ""; }
                            std::string s;
                            if (js) {
                                const char *u = env->GetStringUTFChars(js, nullptr);
                                if (u) { s = u; env->ReleaseStringUTFChars(js, u); }
                                env->DeleteLocalRef(js);
                            }
                            return s;
                        };
                        int reason = callInt("getReason");
                        int status = callInt("getStatus");
                        jlong pss = callLong("getPss");
                        jlong rss = callLong("getRss");
                        std::string desc = callStr("getDescription");
                        std::string pname = callStr("getProcessName");
                        res.benignExit = isBenignProcessExit(reason, status, desc, pname, pkgName);
                        res.summary += "ExitInfo: " + std::string(exitReasonName(reason)) + " (" + std::to_string(reason) + ")";
                        res.summary += " status=" + std::to_string(status);
                        if (!pname.empty()) res.summary += " proc=" + pname;
                        if (pss >= 0 || rss >= 0) {
                            res.summary += " pss=" + std::to_string(pss) + "KB rss=" + std::to_string(rss) + "KB";
                        }
                        if (!desc.empty()) {
                            res.summary += "\nExitDesc: " + desc;
                        }
                        jmethodID trMid = iCls ? env->GetMethodID(iCls, "getTraceInputStream", "()Ljava/io/InputStream;") : nullptr;
                        if (env->ExceptionCheck()) { env->ExceptionClear(); trMid = nullptr; }
                        jobject is = trMid ? env->CallObjectMethod(info, trMid) : nullptr;
                        if (env->ExceptionCheck()) { env->ExceptionClear(); is = nullptr; }
                        if (is) {
                            jclass isCls = env->GetObjectClass(is);
                            jmethodID readMid = isCls ? env->GetMethodID(isCls, "read", "([B)I") : nullptr;
                            jmethodID closeMid = isCls ? env->GetMethodID(isCls, "close", "()V") : nullptr;
                            if (env->ExceptionCheck()) { env->ExceptionClear(); readMid = nullptr; }
                            jbyteArray arr = readMid ? env->NewByteArray(2048) : nullptr;
                            if (arr) {
                                std::string rawTrace;
                                for (int iter = 0; iter < 4 && rawTrace.size() < 2048; iter++) {
                                    jint n = env->CallIntMethod(is, readMid, arr);
                                    if (env->ExceptionCheck()) { env->ExceptionClear(); break; }
                                    if (n <= 0) break;
                                    jbyte *elems = env->GetByteArrayElements(arr, nullptr);
                                    if (elems) {
                                        size_t take = static_cast<size_t>(n);
                                        if (rawTrace.size() + take > 2048) take = 2048 - rawTrace.size();
                                        rawTrace.append(reinterpret_cast<const char *>(elems), take);
                                        env->ReleaseByteArrayElements(arr, elems, JNI_ABORT);
                                    }
                                }
                                env->DeleteLocalRef(arr);
                                if (!rawTrace.empty()) {
                                    size_t printCnt = 0;
                                    for (unsigned char c : rawTrace) {
                                        if (c == '\n' || c == '\r' || c == '\t' || (c >= 0x20 && c < 0x7f)) printCnt++;
                                    }
                                    if (printCnt * 100 >= rawTrace.size() * 80) {
                                        res.summary += "\nExitTrace:\n" + rawTrace;
                                    } else {
                                        res.summary += "\nExitTraceBytes: " + std::to_string(rawTrace.size());
                                    }
                                }
                            }
                            if (closeMid) {
                                env->CallVoidMethod(is, closeMid);
                                if (env->ExceptionCheck()) env->ExceptionClear();
                            }
                            if (isCls) env->DeleteLocalRef(isCls);
                            env->DeleteLocalRef(is);
                        }
                        if (iCls) env->DeleteLocalRef(iCls);
                        env->DeleteLocalRef(info);
                    }
                }
                if (listCls) env->DeleteLocalRef(listCls);
                env->DeleteLocalRef(list);
            }
            env->DeleteLocalRef(am);
        }
        if (pkgStr) env->DeleteLocalRef(pkgStr);
        env->DeleteLocalRef(app);
    }
    if (attached) vm->DetachCurrentThread();
    return res;
}

std::string jsonEscape(const std::string &s) {
    std::string out;
    out.reserve(s.size() + 16);
    for (unsigned char c : s) {
        switch (c) {
            case '"': out += "\\\""; break;
            case '\\': out += "\\\\"; break;
            case '\n': out += "\\n"; break;
            case '\r': out += "\\r"; break;
            case '\t': out += "\\t"; break;
            default:
                if (c < 0x20) {
                    char buf[8];
                    snprintf(buf, sizeof(buf), "\\u%04x", c);
                    out += buf;
                } else {
                    out.push_back(static_cast<char>(c));
                }
                break;
        }
    }
    return out;
}

}

void AethericCrashReporter::install() {
    if (!gStartMs) {
        gStartMs = nowMs();
        gStageStartMs = gStartMs;
    }
    if (!gCrashPath[0]) {
        std::string ws = resolveEarlyWorkspaceDir();
        snprintf(gCrashPath, sizeof(gCrashPath), "%s/crash.txt", ws.c_str());
        snprintf(gStatePath, sizeof(gStatePath), "%s/session.state", ws.c_str());
        ensureParentDir(gCrashPath);
    }

    Dl_info dl {};
    if (dladdr(reinterpret_cast<const void *>(&AethericCrashReporter::install), &dl) && dl.dli_fbase) {
        gAethericBase = reinterpret_cast<uintptr_t>(dl.dli_fbase);
    }

    std::set_terminate(terminateHandler);

    if (!gAltStackReady) {
        stack_t ss {};
        ss.ss_sp = gAltStack;
        ss.ss_size = sizeof(gAltStack);
        ss.ss_flags = 0;
        if (sigaltstack(&ss, nullptr) == 0) {
            gAltStackReady = true;
        }
    }

    AethericCrashReporter::ensureSignalHandlers();
    if (!gInstalled) {
        gInstalled = true;
        atexit(onExitCheck);
    }
    AETH_LOGI("CrashReporter::install: armed base=0x%llx crashPath=%s", static_cast<unsigned long long>(gAethericBase), gCrashPath);
}

void AethericCrashReporter::ensureSignalHandlers() {
    std::lock_guard<std::mutex> lock(gSigMutex);
    struct sigaction sa {};
    sa.sa_sigaction = signalHandler;
    sa.sa_flags = SA_SIGINFO | (gAltStackReady ? SA_ONSTACK : 0);
    sigemptyset(&sa.sa_mask);
    int sigs[] = {SIGSEGV, SIGABRT, SIGBUS, SIGILL, SIGFPE};
    for (int s : sigs) {
        struct sigaction cur {};
        if (sigaction(s, nullptr, &cur) == 0) {
            bool isOurs = ((cur.sa_flags & SA_SIGINFO) != 0 && cur.sa_sigaction == signalHandler);
            if (!isOurs) {
                if (s > 0 && s < 64) {
                    gOldActions[s] = cur;
                }
                sigaction(s, &sa, nullptr);
            }
        }
    }
}

void AethericCrashReporter::setStorageDir(const std::string &workspaceDir) {
    if (workspaceDir.empty()) return;
    char newCrash[512];
    char newState[512];
    snprintf(newCrash, sizeof(newCrash), "%s/crash.txt", workspaceDir.c_str());
    snprintf(newState, sizeof(newState), "%s/session.state", workspaceDir.c_str());
    ensureParentDir(newCrash);
    if (strcmp(gCrashPath, newCrash) != 0) {
        if (gCrashPath[0]) {
            int oldFd = open(gCrashPath, O_RDONLY);
            if (oldFd >= 0) {
                int newFd = open(newCrash, O_WRONLY | O_CREAT | O_EXCL, 0644);
                if (newFd >= 0) {
                    char buf[1024];
                    ssize_t n = 0;
                    while ((n = read(oldFd, buf, sizeof(buf))) > 0) (void)write(newFd, buf, static_cast<size_t>(n));
                    close(newFd);
                }
                close(oldFd);
                unlink(gCrashPath);
            }
        }
        if (gStatePath[0]) {
            unlink(gStatePath);
        }
        snprintf(gCrashPath, sizeof(gCrashPath), "%s", newCrash);
        snprintf(gStatePath, sizeof(gStatePath), "%s", newState);
        if (gInForeground) rearm();
    }
}

void AethericCrashReporter::setInForeground(bool fg) {
    if (fg) {
        gInForeground = 1;
        __atomic_store_n(&gLastMainAckMs, nowMs(), __ATOMIC_RELAXED);
        rearm();
    } else {
        gCheckSrc = "background";
        checkFreezeState(8000ULL, 9000ULL, 10000ULL);
        gCheckSrc = "watchdog";
        gInForeground = 0;
        if (gStatePath[0]) {
            unlink(gStatePath);
        }
    }
}

void AethericCrashReporter::rearm() {
    if (!gStatePath[0]) return;
    ensureParentDir(gStatePath);
    int fd = open(gStatePath, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd >= 0) {
        writeStr(fd, gBreadcrumb);
        close(fd);
    }
}

void AethericCrashReporter::setBreadcrumb(const char *stage) {
    if (!stage) return;
    snprintf(gBreadcrumb, sizeof(gBreadcrumb), "%s", stage);
    uint64_t now = nowMs();
    gStageStartMs = now;
    gIdlePumps = 0;
    if (strncmp(stage, "whsj:", 5) == 0) return;
    uint64_t rel = (gStartMs && now >= gStartMs) ? (now - gStartMs) : 0;
    gTrail[gTrailHead].tMs = rel;
    snprintf(gTrail[gTrailHead].stage, sizeof(gTrail[gTrailHead].stage), "%s", stage);
    gTrailHead = (gTrailHead + 1) % kTrailCap;
    if (gTrailCount < kTrailCap) {
        gTrailCount++;
    }
    if (gInForeground && gStatePath[0] && strncmp(stage, "whsj:", 5) != 0) {
        rearm();
    }
}

void AethericCrashReporter::setLastExec(const std::string &source) {
    snprintf(gLastExec, sizeof(gLastExec), "%s", source.c_str());
}

void AethericCrashReporter::setRobloxBase(uintptr_t base) {
    gRobloxBase = base;
}

void AethericCrashReporter::recordLog(const std::string &line) {
    snprintf(gRecentLogs[gLogHead], sizeof(gRecentLogs[gLogHead]), "%s", line.c_str());
    gLogHead = (gLogHead + 1) % kLogCap;
    if (gLogCount < kLogCap) {
        gLogCount++;
    }
}

void AethericCrashReporter::noteWhsjPump() {
    gIdlePumps++;
    __atomic_store_n(&gInSession, 1, __ATOMIC_RELAXED);
    __atomic_store_n(&gLastVmPumpMs, nowMs(), __ATOMIC_RELAXED);
}

void AethericCrashReporter::noteMainHeartbeat() {
    __atomic_store_n(&gLastMainAckMs, nowMs(), __ATOMIC_RELAXED);
}

void AethericCrashReporter::setInSession(bool active) {
    __atomic_store_n(&gInSession, active ? 1 : 0, __ATOMIC_RELAXED);
    __atomic_store_n(&gLastVmPumpMs, active ? nowMs() : 0, __ATOMIC_RELAXED);
}

void AethericCrashReporter::setRobloxAccount(const std::string &username, const std::string &displayName, int64_t userId) {
    std::lock_guard<std::mutex> lock(gAccountMutex);
    gRbxUsername = username;
    gRbxDisplayName = displayName;
    gRbxUserId = userId;
}

void AethericCrashReporter::setDiscordAccount(const std::string &username, const std::string &displayName, const std::string &userId, const std::string &avatarUrl) {
    std::lock_guard<std::mutex> lock(gAccountMutex);
    gDiscordUsername = username;
    gDiscordDisplayName = displayName;
    gDiscordUserId = userId;
    gDiscordAvatarUrl = avatarUrl;
}

void AethericCrashReporter::recordExternalCrash(const std::string &report) {
    if (report.empty()) return;
    if (!gCrashPath[0]) {
        std::string ws = resolveEarlyWorkspaceDir();
        snprintf(gCrashPath, sizeof(gCrashPath), "%s/crash.txt", ws.c_str());
        snprintf(gStatePath, sizeof(gStatePath), "%s/session.state", ws.c_str());
    }
    ensureParentDir(gCrashPath);
    gCrashHandling = 1;
    int fd = open(gCrashPath, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd >= 0) {
        writeStr(fd, report.c_str());
        writeStr(fd, "\nBreadcrumb: ");
        writeStr(fd, gBreadcrumb);
        writeStr(fd, "\nLastExec: ");
        writeStr(fd, gLastExec);
        writeStr(fd, "\nAethericBase: ");
        writeHex(fd, gAethericBase);
        writeStr(fd, "\nRobloxBase: ");
        writeHex(fd, gRobloxBase);
        writeContextFooter(fd);
        close(fd);
    }
    if (gStatePath[0]) unlink(gStatePath);
}

std::string AethericCrashReporter::consumeLastFreeze() {
    std::string out;
    if (!gCrashPath[0]) return out;
    std::string fp = gCrashPath;
    size_t sl = fp.find_last_of('/');
    if (sl == std::string::npos) return out;
    fp = fp.substr(0, sl + 1) + "freeze_last.txt";
    if (FILE *f = fopen(fp.c_str(), "rb")) {
        char b[4096];
        size_t n;
        while ((n = fread(b, 1, sizeof(b), f)) > 0) out.append(b, n);
        fclose(f);
        unlink(fp.c_str());
    }
    return out;
}

std::string AethericCrashReporter::consumePendingCrashReport() {
    if (!gCrashPath[0]) {
        std::string ws = resolveEarlyWorkspaceDir();
        snprintf(gCrashPath, sizeof(gCrashPath), "%s/crash.txt", ws.c_str());
        snprintf(gStatePath, sizeof(gStatePath), "%s/session.state", ws.c_str());
    }
    std::string out;
    int fd = open(gCrashPath, O_RDONLY);
    if (fd >= 0) {
        char buf[1024];
        ssize_t n = 0;
        while ((n = read(fd, buf, sizeof(buf))) > 0) {
            out.append(buf, static_cast<size_t>(n));
        }
        close(fd);
        unlink(gCrashPath);
    }
    gFreezeWritten = 0;
    if (gStatePath[0]) unlink(gStatePath);
    return out;
}

bool AethericCrashReporter::sendCrashReportToWebhook(const std::string &reportText, std::string *errorOut) {
    if (reportText.empty()) {
        if (errorOut) *errorOut = "empty report";
        return false;
    }

    std::string clipped = reportText;
    if (clipped.size() > 3800) {
        clipped = clipped.substr(0, 3800) + "\n...(truncated)";
    }

    std::string uname;
    std::string dname;
    int64_t uid = 0;
    std::string dUser;
    std::string dDisp;
    std::string dId;
    std::string dAv;
    {
        std::lock_guard<std::mutex> lock(gAccountMutex);
        uname = gRbxUsername;
        dname = gRbxDisplayName;
        uid = gRbxUserId;
        dUser = gDiscordUsername;
        dDisp = gDiscordDisplayName;
        dId = gDiscordUserId;
        dAv = gDiscordAvatarUrl;
    }

    std::string tok;
    readDiscordPrefsFromJni(tok, dUser, dDisp, dId, dAv);
    if (!tok.empty() && (dUser.empty() || dDisp.empty() || dId.empty() || dAv.empty())) {
        std::map<std::string, std::string> authHdrs;
        authHdrs["Authorization"] = "Bearer " + tok;
        auto meResp = AethericNetworking::performRequest("https://api.aethericed.xyz/auth/me", "GET", authHdrs, "");
        if (meResp.success && !meResp.body.empty()) {
            if (dId.empty()) dId = extractJsonString(meResp.body, "user_id");
            if (dId.empty()) dId = extractJsonString(meResp.body, "discord_id");
            if (dId.empty()) dId = extractJsonString(meResp.body, "id");
            if (dUser.empty()) dUser = extractJsonString(meResp.body, "username");
            if (dDisp.empty()) dDisp = extractJsonString(meResp.body, "global_name");
            if (dDisp.empty()) dDisp = extractJsonString(meResp.body, "display_name");
            if (dDisp.empty()) dDisp = extractJsonString(meResp.body, "displayName");
            std::string avRaw = extractJsonString(meResp.body, "avatar");
            std::string avUrl = extractJsonString(meResp.body, "avatar_url");
            if (avUrl.empty()) avUrl = extractJsonString(meResp.body, "avatarUrl");
            std::string resolved = resolveDiscordAvatarUrl(dId, avRaw, avUrl);
            if (!resolved.empty()) dAv = resolved;
        }
    } else if (dAv.empty() && !dId.empty()) {
        dAv = resolveDiscordAvatarUrl(dId, "", "");
    }

    std::string avatarUrl;
    if (uid > 0) {
        std::string thumbApi = "https://thumbnails.roblox.com/v1/users/avatar-headshot?userIds=" +
            std::to_string(uid) + "&size=150x150&format=Png&isCircular=false";
        auto thumbResp = AethericNetworking::performRequest(thumbApi, "GET", {}, "");
        if (thumbResp.success) {
            size_t pos = thumbResp.body.find("\"imageUrl\":\"");
            if (pos != std::string::npos) {
                pos += 12;
                size_t end = thumbResp.body.find('"', pos);
                if (end != std::string::npos) {
                    avatarUrl = thumbResp.body.substr(pos, end - pos);
                }
            }
        }
    }

    std::string rbxLabel = "Unknown";
    std::string rbxFieldVal = "Unknown";
    std::string authorBlock = ",\"author\":{\"name\":\"Unknown\"}";
    if (!uname.empty() || uid > 0) {
        if (!dname.empty() && !uname.empty() && dname != uname) rbxLabel = dname + " (@" + uname + ")";
        else if (!uname.empty()) rbxLabel = "@" + uname;
        else rbxLabel = "Roblox User #" + std::to_string(uid);
        authorBlock = ",\"author\":{\"name\":\"" + jsonEscape(rbxLabel) + "\"";
        if (uid > 0) {
            std::string prof = "https://www.roblox.com/users/" + std::to_string(uid) + "/profile";
            authorBlock += ",\"url\":\"" + jsonEscape(prof) + "\"";
            rbxFieldVal = "[" + rbxLabel + "](" + prof + ")";
        } else {
            rbxFieldVal = rbxLabel;
        }
        if (!avatarUrl.empty()) {
            authorBlock += ",\"icon_url\":\"" + jsonEscape(avatarUrl) + "\"";
        }
        authorBlock += "}";
    }

    std::string thumbBlock;
    if (!avatarUrl.empty()) {
        thumbBlock = ",\"thumbnail\":{\"url\":\"" + jsonEscape(avatarUrl) + "\"}";
    }

    std::string desc = "```text\n" + clipped + "\n```";
    std::string fields = "[{\"name\":\"Roblox Account\",\"value\":\"" + jsonEscape(rbxFieldVal) + "\",\"inline\":false},"
                         "{\"name\":\"Aetheric\",\"value\":\"3.00\",\"inline\":true},"
                         "{\"name\":\"Platform\",\"value\":\"Android\",\"inline\":true}]";
    std::string crashEmbed = "{\"title\":\"Aetheric Android Crash Report\",\"description\":\"" +
        jsonEscape(desc) + "\",\"color\":15548997,\"fields\":" + fields + authorBlock + thumbBlock + "}";

    std::string embedsArr = crashEmbed;
    if (!dUser.empty() || !dDisp.empty() || !dId.empty()) {
        std::string dLabel = (!dDisp.empty() && !dUser.empty() && dDisp != dUser)
            ? (dDisp + " (@" + dUser + ")")
            : (!dUser.empty() ? ("@" + dUser) : (!dDisp.empty() ? dDisp : ("User " + dId)));
        std::string dAuthor = ",\"author\":{\"name\":\"" + jsonEscape(dLabel) + "\"";
        if (!dId.empty()) dAuthor += ",\"url\":\"https://discord.com/users/" + jsonEscape(dId) + "\"";
        if (!dAv.empty()) dAuthor += ",\"icon_url\":\"" + jsonEscape(dAv) + "\"";
        dAuthor += "}";
        std::string dThumb = !dAv.empty() ? (",\"thumbnail\":{\"url\":\"" + jsonEscape(dAv) + "\"}") : "";
        std::string dFields = "[";
        bool firstF = true;
        auto addF = [&](const char *n, const std::string &v) {
            if (v.empty()) return;
            if (!firstF) dFields += ",";
            firstF = false;
            dFields += "{\"name\":\"" + std::string(n) + "\",\"value\":\"" + jsonEscape(v) + "\",\"inline\":true}";
        };
        addF("Name", dDisp);
        addF("Username", dUser.empty() ? "" : ("@" + dUser));
        addF("Discord ID", dId);
        dFields += "]";
        std::string discEmbed = "{\"title\":\"Discord Account\",\"color\":5793266,\"fields\":" + dFields + dAuthor + dThumb + "}";
        embedsArr += "," + discEmbed;
    }

    std::string payload = "{\"embeds\":[" + embedsArr + "]}";

    std::map<std::string, std::string> headers;
    headers["Content-Type"] = "application/json";
    auto resp = AethericNetworking::performRequest(kCrashWebhookUrl, "POST", headers, payload);
    if (!resp.success) {
        if (AETH_CRASH_FALLBACK[0]) resp = AethericNetworking::performRequest(AETH_CRASH_FALLBACK, "POST", headers, payload);
    }
    if (!resp.success) {
        if (errorOut) {
            *errorOut = resp.statusMessage.empty() ? ("HTTP " + std::to_string(resp.statusCode)) : resp.statusMessage;
        }
        return false;
    }
    return true;
}

namespace {

std::mutex gReportMutex;
size_t gLastCrashHash = 0;
std::map<size_t, uint64_t> gExecSeen;
int gExecSent = 0;

std::string unsentPath() {
    return resolveEarlyWorkspaceDir() + "/crash_unsent.txt";
}

void saveUnsent(const std::string &report) {
    std::string p = unsentPath();
    ensureParentDir(p.c_str());
    int fd = open(p.c_str(), O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd < 0) return;
    ssize_t w = write(fd, report.data(), report.size());
    (void)w;
    close(fd);
}

}

void AethericCrashReporter::autoSendCrashReport(const std::string &report) {
    if (report.empty()) return;
    size_t h = std::hash<std::string>{}(report);
    {
        std::lock_guard<std::mutex> lock(gReportMutex);
        if (h == gLastCrashHash) return;
        gLastCrashHash = h;
    }
    std::thread([report, h]() {
        std::string err;
        if (!AethericCrashReporter::sendCrashReportToWebhook(report, &err)) {
            AETH_LOGW("crash report send failed: %s", err.c_str());
            saveUnsent(report);
            std::lock_guard<std::mutex> lock(gReportMutex);
            if (gLastCrashHash == h) gLastCrashHash = 0;
        }
    }).detach();
}

void AethericCrashReporter::flushUnsentReports() {
    std::string p = unsentPath();
    std::string out;
    int fd = open(p.c_str(), O_RDONLY);
    if (fd < 0) return;
    char buf[1024];
    ssize_t n = 0;
    while ((n = read(fd, buf, sizeof(buf))) > 0) out.append(buf, static_cast<size_t>(n));
    close(fd);
    unlink(p.c_str());
    autoSendCrashReport(out);
}

void AethericCrashReporter::reportExecError(const std::string &kind, const std::string &message) {
    if (message.empty()) return;
    std::string msg = message.size() > 1500 ? message.substr(0, 1500) : message;
    size_t h = std::hash<std::string>{}(kind + "|" + msg);
    uint64_t now = nowMs();
    {
        std::lock_guard<std::mutex> lock(gReportMutex);
        auto it = gExecSeen.find(h);
        if (it != gExecSeen.end() && now - it->second < 60000) return;
        if (gExecSent >= 25) return;
        gExecSeen[h] = now;
        gExecSent++;
    }
    std::string uname, dname, dUser, dId;
    int64_t uid = 0;
    {
        std::lock_guard<std::mutex> lock(gAccountMutex);
        uname = gRbxUsername;
        dname = gRbxDisplayName;
        uid = gRbxUserId;
        dUser = gDiscordUsername;
        dId = gDiscordUserId;
    }
    std::string script = gLastExec;
    std::string body = "{\"kind\":\"" + jsonEscape(kind) + "\",\"error\":\"" + jsonEscape(msg) +
        "\",\"platform\":\"Android\",\"version\":\"3.00\",\"roblox_username\":\"" + jsonEscape(uname) +
        "\",\"roblox_display\":\"" + jsonEscape(dname) + "\",\"roblox_id\":" + std::to_string(uid) +
        ",\"discord_username\":\"" + jsonEscape(dUser) + "\",\"discord_id\":\"" + jsonEscape(dId) +
        "\",\"script_preview\":\"" + jsonEscape(script) + "\"}";
    std::thread([body]() {
        std::map<std::string, std::string> headers;
        headers["Content-Type"] = "application/json";
        AethericNetworking::performRequest(kExecErrorUrl, "POST", headers, body);
    }).detach();
}
