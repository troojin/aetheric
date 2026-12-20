#pragma once

#include <android/log.h>
#include <cstdarg>
#include <cstdio>
#include <cstring>
#include <jni.h>
#include <mutex>
#include <string>
#include <unistd.h>
#include <vector>

#define AETH_LOG_TAG "Aetheric"

inline std::mutex &aethDebugLogMutex() {
    static std::mutex m;
    return m;
}

inline std::string &aethDebugLogPath() {
    static std::string p;
    return p;
}

inline std::vector<std::string> &aethDebugLogBuffer() {
    static std::vector<std::string> b;
    return b;
}

inline void aethSetDebugLogPath(const std::string &path) {
    if (path.empty()) return;
    std::lock_guard<std::mutex> lock(aethDebugLogMutex());
    aethDebugLogPath() = path;
    FILE *f = fopen(path.c_str(), "a");
    if (f) {
        for (const auto &line : aethDebugLogBuffer()) {
            fwrite(line.data(), 1, line.size(), f);
            fputc('\n', f);
        }
        aethDebugLogBuffer().clear();
        fclose(f);
    }
}

inline void aethWriteDebugLine(const char *lvl, const char *fmt, ...) {
    char msg[1024];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(msg, sizeof(msg), fmt, ap);
    va_end(ap);

    char line[1152];
    snprintf(line, sizeof(line), "[%s][%d:%d] %s", lvl, (int)getpid(), (int)gettid(), msg);

    std::lock_guard<std::mutex> lock(aethDebugLogMutex());
    if (!aethDebugLogPath().empty()) {
        FILE *f = fopen(aethDebugLogPath().c_str(), "a");
        if (f) {
            fwrite(line, 1, strlen(line), f);
            fputc('\n', f);
            fclose(f);
            return;
        }
    }
    if (aethDebugLogBuffer().size() < 300) {
        aethDebugLogBuffer().emplace_back(line);
    }
}

#define AETH_LOGI(fmt, ...) \
    do { \
        __android_log_print(ANDROID_LOG_INFO, AETH_LOG_TAG, "[%d:%d] " fmt, (int)getpid(), (int)gettid(), ##__VA_ARGS__); \
        aethWriteDebugLine("I", fmt, ##__VA_ARGS__); \
    } while (0)

#define AETH_LOGW(fmt, ...) \
    do { \
        __android_log_print(ANDROID_LOG_WARN, AETH_LOG_TAG, "[%d:%d] " fmt, (int)getpid(), (int)gettid(), ##__VA_ARGS__); \
        aethWriteDebugLine("W", fmt, ##__VA_ARGS__); \
    } while (0)

#define AETH_LOGE(fmt, ...) \
    do { \
        __android_log_print(ANDROID_LOG_ERROR, AETH_LOG_TAG, "[%d:%d] " fmt, (int)getpid(), (int)gettid(), ##__VA_ARGS__); \
        aethWriteDebugLine("E", fmt, ##__VA_ARGS__); \
    } while (0)

#define AETH_LOGF(fmt, ...) \
    do { \
        __android_log_print(ANDROID_LOG_FATAL, AETH_LOG_TAG, "[%d:%d] " fmt, (int)getpid(), (int)gettid(), ##__VA_ARGS__); \
        aethWriteDebugLine("F", fmt, ##__VA_ARGS__); \
    } while (0)

inline bool aethLogAndClearJniException(JNIEnv *env, const char *context) {
    if (!env || !env->ExceptionCheck()) {
        return false;
    }
    jthrowable exc = env->ExceptionOccurred();
    env->ExceptionClear();
    if (!exc) {
        AETH_LOGE("JNI exception in %s (null throwable)", context ? context : "?");
        return true;
    }
    jclass logCls = env->FindClass("android/util/Log");
    if (env->ExceptionCheck()) {
        env->ExceptionClear();
        logCls = nullptr;
    }
    jstring traceStr = nullptr;
    if (logCls) {
        jmethodID getStackMid = env->GetStaticMethodID(logCls, "getStackTraceString", "(Ljava/lang/Throwable;)Ljava/lang/String;");
        if (env->ExceptionCheck()) {
            env->ExceptionClear();
            getStackMid = nullptr;
        }
        if (getStackMid) {
            traceStr = reinterpret_cast<jstring>(env->CallStaticObjectMethod(logCls, getStackMid, exc));
            if (env->ExceptionCheck()) {
                env->ExceptionClear();
                traceStr = nullptr;
            }
        }
        env->DeleteLocalRef(logCls);
    }
    if (traceStr) {
        const char *utf = env->GetStringUTFChars(traceStr, nullptr);
        if (utf) {
            AETH_LOGE("JNI exception in %s:\n%s", context ? context : "?", utf);
            env->ReleaseStringUTFChars(traceStr, utf);
        } else {
            AETH_LOGE("JNI exception in %s (GetStringUTFChars failed)", context ? context : "?");
        }
        env->DeleteLocalRef(traceStr);
    } else {
        AETH_LOGE("JNI exception in %s (no stack string)", context ? context : "?");
    }
    env->DeleteLocalRef(exc);
    return true;
}
