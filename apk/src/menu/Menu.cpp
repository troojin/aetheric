#include "menu/Menu.h"
#include "crash/CrashReporter.h"
#include "fs/VirtualFS.h"
#include "runtime/bridge/ScriptBridge.h"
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
}

void attachRetryWorker(uint64_t gen) {
    usleep(3000000);
    for (int i = 0; i < 60; i++) {
        if (!gSessionActive.load() || gAttachGen.load() != gen) {
            return;
        }
        if (AethericScriptBridge::shared().attach()) {
            ModMenuManager::appendLog("Connected to Roblox VM");
            runAutoexecIfNeeded();
            while (gSessionActive.load() && gAttachGen.load() == gen) {
                usleep(1000000);
                int health = AethericScriptBridge::shared().checkSessionHealth();
                if (health == 2) {
                    ModMenuManager::appendLog("System: Reconnected to Roblox VM");
                }
            }
            return;
        }
        usleep(500000);
    }
    ModMenuManager::appendLog("Error: Could not connect to Roblox VM (timed out)");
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
    AethericCrashReporter::rearm();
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
    gSessionActive.store(false);
    gAutoexecRan.store(false);
    ++gAttachGen;
    AethericScriptBridge::shared().detach();
    ModMenuManager::appendLog("System: Left game session");
    ModMenuManager::unloadMenu();
}
