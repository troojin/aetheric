#include <android/log.h>
#include <dlfcn.h>
#include <jni.h>
#include <pthread.h>
#include <stdint.h>
#include <unistd.h>

#include "crash/CrashReporter.h"
#include "hooks/Hooks.h"
#include "menu/Menu.h"
#include "network/Networking.h"
#include "ui/MenuView.h"

namespace {

using FnGetCreatedJavaVMs = jint (*)(JavaVM **, jsize, jsize *);

void ensureJavaVM() {
    auto fn = reinterpret_cast<FnGetCreatedJavaVMs>(dlsym(RTLD_DEFAULT, "JNI_GetCreatedJavaVMs"));
    if (!fn) {
        return;
    }
    JavaVM *vm = nullptr;
    jsize count = 0;
    if (fn(&vm, 1, &count) == JNI_OK && count > 0 && vm != nullptr) {
        AethericNetworking::setJavaVM(vm);
        ModMenuManager::setJavaVM(vm);
    }
}

void *initThread(void *arg) {
    (void)arg;
    sleep(2);
    ensureJavaVM();
    AethericCrashReporter::install();
    std::string pending = AethericCrashReporter::consumePendingCrashReport();
    if (!pending.empty()) {
        ModMenuManager::appendLog("System: Previous crash report detected");
    }
    installAndroidHooks();
    AethericMenu::configure();
    ModMenuManager::setup();
    if (!pending.empty()) {
        ModMenuManager::showPendingCrashAlert(pending);
    }
    return nullptr;
}

__attribute__((constructor)) void aethericEntry(void) {
    pthread_t tid = 0;
    if (pthread_create(&tid, nullptr, initThread, nullptr) == 0) {
        pthread_detach(tid);
    }
}

}

extern "C" JNIEXPORT jint JNICALL JNI_OnLoad(JavaVM *vm, void *reserved) {
    (void)reserved;
    AethericNetworking::setJavaVM(vm);
    ModMenuManager::setJavaVM(vm);
    return JNI_VERSION_1_6;
}
