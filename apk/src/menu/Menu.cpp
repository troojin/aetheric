#include "menu/Menu.h"
#include "common/Log.h"
#include "crash/CrashReporter.h"
#include "fs/VirtualFS.h"
#include "runtime/bridge/ScriptBridge.h"
#include "runtime/env/API.h"
#include "ui/MenuView.h"

#include <atomic>
#include <thread>
#include <unistd.h>

namespace {

std::atomic<bool> gSessionActive {false};
std::atomic<bool> gAutoexecRan {false};
std::atomic<uint64_t> gAttachGen {0};

void runAutoexecIfNeeded() {
    if (!gSessionActive.load() || gAutoexecRan.exchange(true)) {
        return;
    }
    auto scripts = AethericVirtualFS::shared().enabledAutoexecScriptPaths();
    for (const auto &rel : scripts) {
        std::string src = AethericVirtualFS::shared().readText(rel);
        if (src.empty()) continue;
        std::string err;
        if (AethericScriptBridge::shared().executeSource(src, &err)) {
            ModMenuManager::appendLog("System: Autoexec queued " + rel);
        } else {
            ModMenuManager::appendLog("Error: Autoexec failed (" + rel + "): " + err);
        }
    }
    auto tpQueue = AethericDrainTeleportQueue();
    for (const auto &tpSrc : tpQueue) {
        if (tpSrc.empty()) continue;
        std::string err;
        AethericScriptBridge::shared().executeSource(tpSrc, &err);
    }
}

void showUiWhenLoaded(uint64_t gen) {
    AethericResetGameLoaded();
    std::string err;
    AethericScriptBridge::shared().executeSource("if not game:IsLoaded() then game.Loaded:Wait() end task.wait(1) __aeth_loaded()", &err);
    for (int i = 0; i < 40; i++) {
        if (!gSessionActive.load() || gAttachGen.load() != gen) return;
        if (AethericGameLoaded()) break;
        usleep(250000);
    }
    if (gSessionActive.load() && gAttachGen.load() == gen) {
        ModMenuManager::setOverlayVisible(true);
        runAutoexecIfNeeded();
    }
}

void attachRetryWorker(uint64_t gen) {
    AETH_LOGI("attachRetryWorker: started gen=%llu", static_cast<unsigned long long>(gen));
    usleep(3000000);
    for (int i = 0; i < 60; i++) {
        if (!gSessionActive.load() || gAttachGen.load() != gen) {
            AETH_LOGI("attachRetryWorker: aborted gen=%llu active=%d", static_cast<unsigned long long>(gen), gSessionActive.load() ? 1 : 0);
            return;
        }
        if (AethericScriptBridge::shared().attach()) {
            AETH_LOGI("attachRetryWorker: attached to Roblox VM at attempt=%d", i + 1);
            ModMenuManager::appendLog("Connected to Roblox VM");
            showUiWhenLoaded(gen);
            while (gSessionActive.load() && gAttachGen.load() == gen) {
                usleep(1000000);
                int health = AethericScriptBridge::shared().checkSessionHealth();
                if (health == 2) {
                    AETH_LOGI("attachRetryWorker: reconnected to Roblox VM");
                    ModMenuManager::appendLog("System: Reconnected to Roblox VM");
                }
            }
            return;
        }
        if (i == 0 || (i + 1) % 10 == 0) {
            AETH_LOGW("attachRetryWorker: waiting for VM attempt=%d/60 diag=%s", i + 1, AethericScriptBridge::shared().lastAttachDiagnostic().c_str());
        }
        usleep(500000);
    }
    AETH_LOGE("attachRetryWorker: timed out diag=%s", AethericScriptBridge::shared().lastAttachDiagnostic().c_str());
    ModMenuManager::appendLog("Error: Could not connect to Roblox VM (timed out)");
    ModMenuManager::setOverlayVisible(true);
}

}

void AethericMenu::configure() {
    (void)AethericVirtualFS::shared();
    ModMenuManager::appendLog("Welcome to Aetheric!");
    ModMenuManager::appendLog("System: Storage and workspace ready");
    ModMenuManager::setOnRunScript([](const std::string &source) {
        if (source.empty()) {
            ModMenuManager::appendLog("Error: Cannot execute empty script");
            return;
        }
        std::string err;
        bool attached = AethericScriptBridge::shared().isAttached();
        if (AethericScriptBridge::shared().executeSource(source, &err)) {
            ModMenuManager::appendLog(attached ? "System: Running script..." : "System: Script queued, connecting to VM...");
        } else {
            ModMenuManager::appendLog("Error: Could not run script (" + err + ")");
        }
    });
}

void AethericMenu::onSessionStarted() {
    AETH_LOGI("AethericMenu::onSessionStarted");
    AethericCrashReporter::rearm();
    AethericCrashReporter::setInSession(true);
    AethericCrashReporter::setBreadcrumb("session:started");
    if (gSessionActive.exchange(true)) {
        return;
    }
    gAutoexecRan.store(false);
    uint64_t gen = ++gAttachGen;
    ModMenuManager::appendLog("System: Joined game session");
    std::thread([gen]() { attachRetryWorker(gen); }).detach();
}

void AethericMenu::onSessionEnded() {
    AETH_LOGI("AethericMenu::onSessionEnded");
    AethericCrashReporter::setInSession(false);
    gSessionActive.store(false);
    gAutoexecRan.store(false);
    ++gAttachGen;
    AethericScriptBridge::shared().detach();
    ModMenuManager::appendLog("System: Left game session");
    ModMenuManager::setOverlayVisible(false);
    ModMenuManager::unloadMenu();
}
