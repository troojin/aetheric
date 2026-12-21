#include "hooks/Hooks.h"
#include "common/Log.h"
#include "config/Offsets.h"
#include "crash/CrashReporter.h"
#include "menu/Menu.h"
#include "runtime/bridge/ScriptBridge.h"
#include "ui/MenuView.h"

#include <android/log.h>
#include <errno.h>
#include <link.h>
#include <mutex>
#include <stdint.h>
#include <string.h>
#include <sys/mman.h>
#include <thread>
#include <unistd.h>
#include <vector>

namespace {

using FnWHSJStep = uint64_t (*)(void *job, const void *stats);

FnWHSJStep gOrigWhsjStep = nullptr;
bool gHookInstalled = false;
uintptr_t gRobloxBase = 0;
std::mutex gSeenJobsLock;
std::vector<void *> gSeenJobs;

int findRobloxPhdr(struct dl_phdr_info *info, size_t size, void *data) {
    (void)size;
    if (info && info->dlpi_name && strstr(info->dlpi_name, "libroblox.so") != nullptr) {
        *reinterpret_cast<uintptr_t *>(data) = static_cast<uintptr_t>(info->dlpi_addr);
        return 1;
    }
    return 0;
}

void logJobIfNew(void *job, const void *stats) {
    if (!job) return;
    bool isNew = false;
    {
        std::lock_guard<std::mutex> lock(gSeenJobsLock);
        bool found = false;
        for (void *j : gSeenJobs) {
            if (j == job) {
                found = true;
                break;
            }
        }
        if (!found && gSeenJobs.size() < 64) {
            gSeenJobs.push_back(job);
            isNew = true;
        }
    }
    if (!isNew) return;
    const AethericOffsets::VersionOffsets *off = AethericOffsets::findOffsetsForVersion("2.750.2046");
    uintptr_t vt = *reinterpret_cast<const uintptr_t *>(job);
    uintptr_t vtRva = (gRobloxBase && vt >= gRobloxBase) ? (vt - gRobloxBase) : 0;
    void *sc = (off && off->whsjScriptContext)
        ? *reinterpret_cast<void *const *>(reinterpret_cast<const uint8_t *>(job) + off->whsjScriptContext)
        : nullptr;
    uint8_t flag = (off && off->whsjIsNonLuaApp)
        ? *reinterpret_cast<const uint8_t *>(reinterpret_cast<const uint8_t *>(job) + off->whsjIsNonLuaApp)
        : 0;
    AETH_LOGI("hook_whsj_step: job=%p vt=0x%llx (rva=0x%llx) sc=%p flag=%u stats=%p orig=%p",
              job,
              static_cast<unsigned long long>(vt),
              static_cast<unsigned long long>(vtRva),
              sc,
              flag,
              stats,
              reinterpret_cast<void *>(gOrigWhsjStep));
}

uint64_t hook_whsj_step(void *job, const void *stats) {
    static std::once_flag sStepOnce;
    std::call_once(sStepOnce, []() {
        AethericCrashReporter::ensureSignalHandlers();
        AethericCrashReporter::setBreadcrumb("app:whsj_step");
    });
    logJobIfNew(job, stats);
    FnWHSJStep orig = gOrigWhsjStep;
    uint64_t res = orig ? orig(job, stats) : 0;
    AethericCrashReporter::noteWhsjPump();
    if (job) {
        AethericScriptBridge::shared().onStep(job);
    }
    return res;
}

bool tryInstallWhsjHook() {
    if (gHookInstalled) {
        return true;
    }
    uintptr_t base = 0;
    dl_iterate_phdr(findRobloxPhdr, &base);
    if (base == 0) {
        AETH_LOGW("tryInstallWhsjHook: libroblox.so not loaded yet");
        return false;
    }
    gRobloxBase = base;
    AethericCrashReporter::setRobloxBase(base);
    AethericCrashReporter::ensureSignalHandlers();
    const AethericOffsets::VersionOffsets *off = AethericOffsets::findOffsetsForVersion("2.750.2046");
    if (!off || !off->whsjVtable) {
        AETH_LOGE("tryInstallWhsjHook: missing whsjVtable offset (off=%p)", reinterpret_cast<const void *>(off));
        return false;
    }

    auto **vtable = reinterpret_cast<void **>(base + off->whsjVtable);
    size_t slot = off->whsjStepSlot;
    uintptr_t slotAddr = reinterpret_cast<uintptr_t>(&vtable[slot]);
    long pageSize = sysconf(_SC_PAGESIZE);
    if (pageSize <= 0) {
        pageSize = 4096;
    }
    uintptr_t pageStart = slotAddr & ~(static_cast<uintptr_t>(pageSize) - 1);
    uintptr_t pageEnd = (slotAddr + sizeof(void *) - 1) & ~(static_cast<uintptr_t>(pageSize) - 1);
    size_t protLen = static_cast<size_t>((pageEnd - pageStart) + static_cast<uintptr_t>(pageSize));
    AETH_LOGI("tryInstallWhsjHook: base=0x%llx vtable=%p slot=%zu slotAddr=0x%llx pageStart=0x%llx",
              static_cast<unsigned long long>(base),
              reinterpret_cast<void *>(vtable),
              slot,
              static_cast<unsigned long long>(slotAddr),
              static_cast<unsigned long long>(pageStart));
    if (mprotect(reinterpret_cast<void *>(pageStart), protLen, PROT_READ | PROT_WRITE) != 0) {
        int err = errno;
        AETH_LOGE("tryInstallWhsjHook: mprotect failed errno=%d (%s)", err, strerror(err));
        return false;
    }

    void *orig = vtable[slot];
    AETH_LOGI("tryInstallWhsjHook: origSlot=%p hook=%p", orig, reinterpret_cast<void *>(&hook_whsj_step));
    if (orig != reinterpret_cast<void *>(&hook_whsj_step)) {
        gOrigWhsjStep = reinterpret_cast<FnWHSJStep>(orig);
        __atomic_store_n(&vtable[slot], reinterpret_cast<void *>(&hook_whsj_step), __ATOMIC_RELEASE);
        __builtin___clear_cache(reinterpret_cast<char *>(slotAddr), reinterpret_cast<char *>(slotAddr + sizeof(void *)));
    }
    gHookInstalled = true;
    AethericCrashReporter::ensureSignalHandlers();
    AethericCrashReporter::setBreadcrumb("app:whsj_hooked");
    AETH_LOGI("tryInstallWhsjHook: Android WHSJ hook installed at base=0x%llx", static_cast<unsigned long long>(base));
    return true;
}

}

void installAndroidHooks() {
    AETH_LOGI("installAndroidHooks: trying immediate hook");
    if (!tryInstallWhsjHook()) {
        std::thread([]() {
            for (int i = 0; i < 150; i++) {
                usleep(100000);
                if (i == 0 || (i + 1) % 10 == 0) {
                    AETH_LOGI("installAndroidHooks: retry %d/150", i + 1);
                }
                if (tryInstallWhsjHook()) {
                    return;
                }
            }
            AETH_LOGE("installAndroidHooks: gave up after 150 retries");
        }).detach();
    }
}
