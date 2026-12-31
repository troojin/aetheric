#include <android/log.h>
#include <atomic>
#include <dlfcn.h>
#include <jni.h>
#include <pthread.h>
#include <stdint.h>
#include <unistd.h>

#include "common/Log.h"
#include "crash/CrashReporter.h"
#include "hooks/Hooks.h"
#include "menu/Menu.h"
#include "network/Networking.h"
#include "ui/MenuView.h"

namespace {

using FnGetCreatedJavaVMs = jint (*)(JavaVM **, jsize, jsize *);

std::atomic<JavaVM *> gEarlyJavaVM{nullptr};

JavaVM *findJavaVM() {
    auto trySym = [](void *handle, const char *libName) -> JavaVM * {
        auto fn = reinterpret_cast<FnGetCreatedJavaVMs>(dlsym(handle, "JNI_GetCreatedJavaVMs"));
        if (!fn) {
            AETH_LOGW("findJavaVM: no JNI_GetCreatedJavaVMs in %s", libName);
            return nullptr;
        }
        JavaVM *vm = nullptr;
        jsize count = 0;
        jint rc = fn(&vm, 1, &count);
        AETH_LOGI("findJavaVM(%s): rc=%d count=%d vm=%p", libName, (int)rc, (int)count, (void *)vm);
        if (rc == JNI_OK && count > 0 && vm != nullptr) {
            return vm;
        }
        return nullptr;
    };

    if (JavaVM *vm = trySym(RTLD_DEFAULT, "RTLD_DEFAULT")) {
        return vm;
    }

    const char *libs[] = {"libnativehelper.so", "libart.so", "libandroid_runtime.so"};
    for (const char *lib : libs) {
        void *h = dlopen(lib, RTLD_NOLOAD);
        if (!h) {
            h = dlopen(lib, RTLD_NOW);
        }
        if (h) {
            if (JavaVM *vm = trySym(h, lib)) {
                return vm;
            }
            auto **artVmPtr = reinterpret_cast<JavaVM **>(dlsym(h, "_ZN7android14AndroidRuntime7mJavaVME"));
            if (artVmPtr && *artVmPtr) {
                AETH_LOGI("findJavaVM(%s): AndroidRuntime::mJavaVM=%p", lib, (void *)(*artVmPtr));
                return *artVmPtr;
            }
        } else {
            AETH_LOGW("findJavaVM: dlopen(%s) failed: %s", lib, dlerror() ? dlerror() : "?");
        }
    }
    return nullptr;
}

void ensureJavaVM() {
    JavaVM *vm = gEarlyJavaVM.load(std::memory_order_acquire);
    for (int i = 0; i < 50 && !vm; i++) {
        usleep(10000);
        vm = gEarlyJavaVM.load(std::memory_order_acquire);
    }
    if (!vm) {
        vm = findJavaVM();
    }
    if (!vm) {
        for (int i = 0; i < 35 && !vm; i++) {
            usleep(150000);
            vm = gEarlyJavaVM.load(std::memory_order_acquire);
            if (!vm) {
                vm = findJavaVM();
            }
        }
    }
    if (vm) {
        AethericNetworking::setJavaVM(vm);
        ModMenuManager::setJavaVM(vm);
    } else {
        AETH_LOGE("ensureJavaVM: failed to locate JavaVM");
    }
}

void *initThread(void *arg) {
    (void)arg;
    AETH_LOGI("initThread: started");
    ensureJavaVM();
    AethericCrashReporter::setBreadcrumb("app:jvm_ready");
    ModMenuManager::installEarlyGuards();
    AethericCrashReporter::flushUnsentReports();
    std::string pending = AethericCrashReporter::consumePendingCrashReport();
    if (!pending.empty()) {
        AethericCrashReporter::autoSendCrashReport(pending);
        AETH_LOGW("initThread: pending crash report detected (%zu bytes)", pending.size());
        ModMenuManager::appendLog("System: Previous crash report detected");
        ModMenuManager::appendLog("Crash: " + pending.substr(0, 1500));
    }
    std::string lastFreeze = AethericCrashReporter::consumeLastFreeze();
    if (!lastFreeze.empty()) {
        ModMenuManager::appendLog("Freeze: previous session froze\n" + lastFreeze.substr(0, 1500));
    }
    AETH_LOGI("initThread: calling installAndroidHooks");
    installAndroidHooks();
    AethericCrashReporter::setBreadcrumb("app:hooks_installed");
    AETH_LOGI("initThread: calling AethericMenu::configure");
    AethericCrashReporter::setBreadcrumb("app:menu_configure");
    AethericMenu::configure();
    AETH_LOGI("initThread: calling ModMenuManager::setup");
    AethericCrashReporter::setBreadcrumb("app:ui_setup");
    ModMenuManager::setup();
    AethericCrashReporter::setBreadcrumb("app:init_done");
    AETH_LOGI("initThread: finished");
    return nullptr;
}

__attribute__((constructor)) void aethericEntry(void) {
    AETH_LOGI("aethericEntry: constructor invoked");
    AethericCrashReporter::install();
    AethericCrashReporter::rearm();
    AethericCrashReporter::setBreadcrumb("app:ctor");
    pthread_t tid = 0;
    int rc = pthread_create(&tid, nullptr, initThread, nullptr);
    AETH_LOGI("aethericEntry: pthread_create rc=%d", rc);
    if (rc == 0) {
        pthread_detach(tid);
    }
}

}

extern "C" JNIEXPORT jint JNICALL JNI_OnLoad(JavaVM *vm, void *reserved) {
    (void)reserved;
    AETH_LOGI("JNI_OnLoad: vm=%p", (void *)vm);
    gEarlyJavaVM.store(vm, std::memory_order_release);
    AethericNetworking::setJavaVM(vm);
    ModMenuManager::setJavaVM(vm);
    return JNI_VERSION_1_6;
}
