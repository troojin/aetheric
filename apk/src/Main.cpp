#include <android/log.h>
#include <dlfcn.h>
#include <link.h>
#include <pthread.h>
#include <stdint.h>
#include <string.h>
#include <unistd.h>

#include "config/Offsets.h"

namespace {

uintptr_t gRobloxBase = 0;

int findRobloxCallback(struct dl_phdr_info *info, size_t size, void *data) {
    (void)size;
    (void)data;
    if (info && info->dlpi_name && strstr(info->dlpi_name, "libroblox.so") != nullptr) {
        gRobloxBase = static_cast<uintptr_t>(info->dlpi_addr);
        return 1;
    }
    return 0;
}

void *initThread(void *arg) {
    (void)arg;
    for (int i = 0; i < 60 && gRobloxBase == 0; i++) {
        dl_iterate_phdr(findRobloxCallback, nullptr);
        if (gRobloxBase != 0) {
            break;
        }
        usleep(100000);
    }
    if (gRobloxBase != 0) {
        const auto *off = AethericOffsets::findOffsetsForVersion("2.749.1427");
        __android_log_print(ANDROID_LOG_INFO, "Aetheric", "libroblox.so base=0x%lx whsjVtable=0x%lx",
                            static_cast<unsigned long>(gRobloxBase),
                            static_cast<unsigned long>(gRobloxBase + off->whsjVtable));
    } else {
        __android_log_print(ANDROID_LOG_WARN, "Aetheric", "libroblox.so not found");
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
