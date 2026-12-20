#include "crash/CrashReporter.h"
#include "common/Log.h"
#include "fs/VirtualFS.h"
#include "network/Networking.h"

#include <android/log.h>
#include <dlfcn.h>
#include <exception>
#include <fcntl.h>
#include <mutex>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <ucontext.h>
#include <unistd.h>
#include <unwind.h>

namespace {

static constexpr const char *kCrashWebhookUrl =
    "https://discord.com/api/webhooks/1584313841540538419/cmaJ_3_v85C7_MSXlf7OZmLm5nC3kJRXZBHS5JaiMt0WB54Cd9aSx0LO6eAEOHXTH1Lp";

char gCrashPath[512] = {};
char gStatePath[512] = {};
char gBreadcrumb[128] = "init";
char gLastExec[256] = "none";
uintptr_t gRobloxBase = 0;
uintptr_t gAethericBase = 0;
volatile sig_atomic_t gCrashHandling = 0;
uint64_t gStartMs = 0;
uint64_t gStageStartMs = 0;
uint64_t gIdlePumps = 0;

struct TrailEntry {
    uint64_t tMs;
    char stage[64];
};
static constexpr int kTrailCap = 24;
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
    writeStr(fd, "\nUptimeMs: ");
    writeDec(fd, up);
    writeStr(fd, " | StageAgeMs: ");
    writeDec(fd, age);
    writeStr(fd, " | IdlePumps: ");
    writeDec(fd, gIdlePumps);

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

void signalHandler(int sig, siginfo_t *info, void *uctx) {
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
    signal(sig, SIG_DFL);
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
    if (gCrashHandling) {
        return;
    }
    int fd = open(gStatePath, O_RDONLY);
    if (fd >= 0) {
        close(fd);
        int cfd = open(gCrashPath, O_WRONLY | O_CREAT | O_TRUNC, 0644);
        if (cfd >= 0) {
            writeStr(cfd, "Silent Force-Close (no signal caught)\nStage: ");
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
    gStartMs = nowMs();
    gStageStartMs = gStartMs;
    std::string ws = AethericVirtualFS::shared().workspacePath();
    snprintf(gCrashPath, sizeof(gCrashPath), "%s/crash.txt", ws.c_str());
    snprintf(gStatePath, sizeof(gStatePath), "%s/session.state", ws.c_str());

    Dl_info dl {};
    if (dladdr(reinterpret_cast<const void *>(&AethericCrashReporter::install), &dl) && dl.dli_fbase) {
        gAethericBase = reinterpret_cast<uintptr_t>(dl.dli_fbase);
    }

    std::set_terminate(terminateHandler);

    struct sigaction sa {};
    sa.sa_sigaction = signalHandler;
    sa.sa_flags = SA_SIGINFO | SA_RESETHAND;
    sigemptyset(&sa.sa_mask);
    int sigs[] = {SIGSEGV, SIGABRT, SIGBUS, SIGILL, SIGFPE};
    for (int s : sigs) {
        sigaction(s, &sa, nullptr);
    }
    atexit(onExitCheck);
    AETH_LOGI("CrashReporter::install: armed base=0x%llx crashPath=%s", static_cast<unsigned long long>(gAethericBase), gCrashPath);
}

void AethericCrashReporter::rearm() {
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
    uint64_t rel = (gStartMs && now >= gStartMs) ? (now - gStartMs) : 0;
    gTrail[gTrailHead].tMs = rel;
    snprintf(gTrail[gTrailHead].stage, sizeof(gTrail[gTrailHead].stage), "%s", stage);
    gTrailHead = (gTrailHead + 1) % kTrailCap;
    if (gTrailCount < kTrailCap) {
        gTrailCount++;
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
}

void AethericCrashReporter::setRobloxAccount(const std::string &username, const std::string &displayName, int64_t userId) {
    std::lock_guard<std::mutex> lock(gAccountMutex);
    gRbxUsername = username;
    gRbxDisplayName = displayName;
    gRbxUserId = userId;
}

std::string AethericCrashReporter::consumePendingCrashReport() {
    if (!gCrashPath[0]) {
        std::string ws = AethericVirtualFS::shared().workspacePath();
        snprintf(gCrashPath, sizeof(gCrashPath), "%s/crash.txt", ws.c_str());
    }
    int fd = open(gCrashPath, O_RDONLY);
    if (fd < 0) {
        return "";
    }
    std::string out;
    char buf[1024];
    ssize_t n = 0;
    while ((n = read(fd, buf, sizeof(buf))) > 0) {
        out.append(buf, static_cast<size_t>(n));
    }
    close(fd);
    unlink(gCrashPath);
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
    {
        std::lock_guard<std::mutex> lock(gAccountMutex);
        uname = gRbxUsername;
        dname = gRbxDisplayName;
        uid = gRbxUserId;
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

    std::string authorBlock;
    if (!uname.empty() || uid > 0) {
        std::string label = !dname.empty() ? (dname + " (@" + uname + ")") : ("@" + uname);
        if (uid > 0 && label == "@") {
            label = "Roblox User #" + std::to_string(uid);
        }
        authorBlock = ",\"author\":{\"name\":\"" + jsonEscape(label) + "\"";
        if (uid > 0) {
            authorBlock += ",\"url\":\"https://www.roblox.com/users/" + std::to_string(uid) + "/profile\"";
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
    std::string payload = "{\"username\":\"Aetheric Crash Reporter\",\"embeds\":[{\"title\":\"Aetheric Android Crash Report\",\"description\":\"" +
        jsonEscape(desc) + "\",\"color\":15548997" + authorBlock + thumbBlock + "}]}";

    std::map<std::string, std::string> headers;
    headers["Content-Type"] = "application/json";
    auto resp = AethericNetworking::performRequest(kCrashWebhookUrl, "POST", headers, payload);
    if (!resp.success) {
        if (errorOut) {
            *errorOut = resp.statusMessage.empty() ? ("HTTP " + std::to_string(resp.statusCode)) : resp.statusMessage;
        }
        return false;
    }
    return true;
}
