#include <android/log.h>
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

void *initThread(void *arg) {
    (void)arg;
    sleep(1);
    AethericCrashReporter::install();
    std::string pending = AethericCrashReporter::consumePendingCrashReport();
    if (!pending.empty()) {
        ModMenuManager::appendLog("System: Previous crash report detected");
    }
    installAndroidHooks();
    AethericMenu::configure();
    ModMenuManager::setup();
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
