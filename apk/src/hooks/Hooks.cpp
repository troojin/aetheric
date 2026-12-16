#include "hooks/Hooks.h"
#include "config/Offsets.h"
#include "crash/CrashReporter.h"
#include "menu/Menu.h"
#include "runtime/bridge/ScriptBridge.h"
#include "ui/MenuView.h"

#include <android/log.h>
#include <link.h>
#include <stdint.h>
#include <string.h>
#include <sys/mman.h>
#include <thread>
#include <unistd.h>

namespace {

using FnWHSJStep = uint64_t (*)(void *job, const void *stats);

FnWHSJStep gOrigWhsjStep = nullptr;
bool gHookInstalled = false;

int findRobloxPhdr(struct dl_phdr_info *info, size_t size, void *data) {
    (void)size;
    if (info && info->dlpi_name && strstr(info->dlpi_name, "libroblox.so") != nullptr) {
        *reinterpret_cast<uintptr_t *>(data) = static_cast<uintptr_t>(info->dlpi_addr);
        return 1;
    }
    return 0;
}

uint64_t hook_whsj_step(void *job, const void *stats) {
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
        return false;
    }
    AethericCrashReporter::setRobloxBase(base);
    const AethericOffsets::VersionOffsets *off = AethericOffsets::findOffsetsForVersion("2.749.1427");
    if (!off || !off->whsjVtable) {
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
    if (mprotect(reinterpret_cast<void *>(pageStart), static_cast<size_t>(pageSize), PROT_READ | PROT_WRITE) != 0) {
        __android_log_print(ANDROID_LOG_WARN, "Aetheric", "mprotect failed for whsjVtable");
        return false;
    }

    void *orig = vtable[slot];
    if (orig != reinterpret_cast<void *>(&hook_whsj_step)) {
        gOrigWhsjStep = reinterpret_cast<FnWHSJStep>(orig);
        __atomic_store_n(&vtable[slot], reinterpret_cast<void *>(&hook_whsj_step), __ATOMIC_RELEASE);
        __builtin___clear_cache(reinterpret_cast<char *>(slotAddr), reinterpret_cast<char *>(slotAddr + sizeof(void *)));
    }
    gHookInstalled = true;
    __android_log_print(ANDROID_LOG_INFO, "Aetheric", "Android WHSJ hook installed at base=0x%llx", static_cast<unsigned long long>(base));
    return true;
}

}

void installAndroidHooks() {
    if (!tryInstallWhsjHook()) {
        std::thread([]() {
            for (int i = 0; i < 30; i++) {
                usleep(500000);
                if (tryInstallWhsjHook()) {
                    break;
                }
            }
        }).detach();
    }
}
