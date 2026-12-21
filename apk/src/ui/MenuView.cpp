#include "ui/MenuView.h"
#include "common/Log.h"
#include "fs/VirtualFS.h"
#include "ui/AethericIconData.h"
#include "ui/BridgeDex.h"
#include "ui/StarfieldData.h"
#include "crash/CrashReporter.h"

#include <android/log.h>
#include <cstring>
#include <ctime>
#include <mutex>
#include <pthread.h>
#include <string>
#include <unistd.h>
#include <utility>
#include <vector>

namespace {

JavaVM *gVm = nullptr;
std::mutex gUiMutex;
jclass gBridgeClass = nullptr;
jobject gActivity = nullptr;
bool gBridgeInstalled = false;
std::function<void(const std::string &)> gOnRunScript;
std::vector<std::pair<std::string, std::string>> gPendingLogs;
std::vector<std::string> gPendingRobloxLogs;
std::string gPendingCrashReport;
bool gAntiAfk = true;
bool gBgKeepAlive = true;

JNIEnv *attachEnv(bool &didAttach) {
    didAttach = false;
    if (!gVm) {
        return nullptr;
    }
    JNIEnv *env = nullptr;
    jint r = gVm->GetEnv(reinterpret_cast<void **>(&env), JNI_VERSION_1_6);
    if (r == JNI_OK) {
        return env;
    }
    if (r == JNI_EDETACHED && gVm->AttachCurrentThread(&env, nullptr) == JNI_OK) {
        didAttach = true;
        return env;
    }
    return nullptr;
}

void detachEnv(bool didAttach) {
    if (didAttach && gVm) {
        gVm->DetachCurrentThread();
    }
}

void clearException(JNIEnv *env, const char *ctx = "jni") {
    aethLogAndClearJniException(env, ctx);
}

jobject getApplicationContext(JNIEnv *env) {
    if (!env) return nullptr;
    jclass atClass = env->FindClass("android/app/ActivityThread");
    if (!atClass) {
        clearException(env, "FindClass(ActivityThread)");
        return nullptr;
    }
    jmethodID curAppMid = env->GetStaticMethodID(atClass, "currentApplication", "()Landroid/app/Application;");
    jobject app = curAppMid ? env->CallStaticObjectMethod(atClass, curAppMid) : nullptr;
    clearException(env, "currentApplication");
    env->DeleteLocalRef(atClass);
    return app;
}

void ensureDebugLogFile(JNIEnv *env, jobject ctx) {
    static bool sPathSet = false;
    static bool sFilesSet = false;
    if ((sPathSet && sFilesSet) || !env) return;
    jobject localCtx = ctx ? nullptr : getApplicationContext(env);
    jobject useCtx = ctx ? ctx : localCtx;
    if (!useCtx) return;

    jclass ctxCls = env->GetObjectClass(useCtx);
    if (!sFilesSet) {
        jmethodID filesMid = ctxCls ? env->GetMethodID(ctxCls, "getFilesDir", "()Ljava/io/File;") : nullptr;
        jobject filesDir = filesMid ? env->CallObjectMethod(useCtx, filesMid) : nullptr;
        clearException(env, "getFilesDir");
        if (filesDir) {
            jclass fCls = env->GetObjectClass(filesDir);
            jmethodID absMid = fCls ? env->GetMethodID(fCls, "getAbsolutePath", "()Ljava/lang/String;") : nullptr;
            jstring jpath = absMid ? reinterpret_cast<jstring>(env->CallObjectMethod(filesDir, absMid)) : nullptr;
            clearException(env, "getFilesDir.getAbsolutePath");
            if (fCls) env->DeleteLocalRef(fCls);
            if (jpath) {
                const char *utf = env->GetStringUTFChars(jpath, nullptr);
                if (utf) {
                    std::string root = std::string(utf) + "/Aetheric";
                    env->ReleaseStringUTFChars(jpath, utf);
                    sFilesSet = true;
                    AethericVirtualFS::shared().setRootPath(root);
                    AethericCrashReporter::setStorageDir(AethericVirtualFS::shared().workspacePath());
                    AETH_LOGI("VirtualFS root: %s", root.c_str());
                }
                env->DeleteLocalRef(jpath);
            }
            env->DeleteLocalRef(filesDir);
        }
    }
    if (!sPathSet) {
        jmethodID extMid = ctxCls ? env->GetMethodID(ctxCls, "getExternalFilesDir", "(Ljava/lang/String;)Ljava/io/File;") : nullptr;
        jobject dir = extMid ? env->CallObjectMethod(useCtx, extMid, nullptr) : nullptr;
        clearException(env, "getExternalFilesDir");
        if (dir) {
            jclass fileCls = env->GetObjectClass(dir);
            jmethodID absMid = fileCls ? env->GetMethodID(fileCls, "getAbsolutePath", "()Ljava/lang/String;") : nullptr;
            jstring jpath = absMid ? reinterpret_cast<jstring>(env->CallObjectMethod(dir, absMid)) : nullptr;
            clearException(env, "getAbsolutePath");
            if (fileCls) env->DeleteLocalRef(fileCls);
            if (jpath) {
                const char *utf = env->GetStringUTFChars(jpath, nullptr);
                if (utf) {
                    std::string full = std::string(utf) + "/aetheric_debug.txt";
                    env->ReleaseStringUTFChars(jpath, utf);
                    sPathSet = true;
                    aethSetDebugLogPath(full);
                    AETH_LOGI("Debug log path: %s", full.c_str());
                }
                env->DeleteLocalRef(jpath);
            }
            env->DeleteLocalRef(dir);
        }
    }
    if (ctxCls) env->DeleteLocalRef(ctxCls);
    if (localCtx) env->DeleteLocalRef(localCtx);
}

bool isActivityUsable(JNIEnv *env, jobject act) {
    if (!env || !act) return false;
    jclass cls = env->GetObjectClass(act);
    jmethodID finMid = cls ? env->GetMethodID(cls, "isFinishing", "()Z") : nullptr;
    jboolean finishing = finMid ? env->CallBooleanMethod(act, finMid) : JNI_FALSE;
    clearException(env, "isFinishing");
    jmethodID desMid = cls ? env->GetMethodID(cls, "isDestroyed", "()Z") : nullptr;
    jboolean destroyed = desMid ? env->CallBooleanMethod(act, desMid) : JNI_FALSE;
    clearException(env, "isDestroyed");
    if (cls) env->DeleteLocalRef(cls);
    return !finishing && !destroyed;
}

jobject getCurrentActivity(JNIEnv *env, bool allowSplash = false) {
    if (!env) {
        AETH_LOGW("getCurrentActivity: env is null");
        return nullptr;
    }
    jclass atClass = env->FindClass("android/app/ActivityThread");
    if (!atClass) {
        clearException(env, "FindClass(ActivityThread)");
        return nullptr;
    }
    jmethodID curAtMid = env->GetStaticMethodID(atClass, "currentActivityThread", "()Landroid/app/ActivityThread;");
    jobject at = curAtMid ? env->CallStaticObjectMethod(atClass, curAtMid) : nullptr;
    clearException(env, "currentActivityThread");
    if (!at) {
        AETH_LOGW("getCurrentActivity: currentActivityThread returned null");
        env->DeleteLocalRef(atClass);
        return nullptr;
    }
    jfieldID actsField = env->GetFieldID(atClass, "mActivities", "Landroid/util/ArrayMap;");
    jobject map = actsField ? env->GetObjectField(at, actsField) : nullptr;
    clearException(env, "mActivities");
    env->DeleteLocalRef(at);
    env->DeleteLocalRef(atClass);
    if (!map) {
        AETH_LOGW("getCurrentActivity: mActivities is null");
        return nullptr;
    }
    jclass mapClass = env->GetObjectClass(map);
    jmethodID valuesMid = env->GetMethodID(mapClass, "values", "()Ljava/util/Collection;");
    jobject values = valuesMid ? env->CallObjectMethod(map, valuesMid) : nullptr;
    clearException(env);
    env->DeleteLocalRef(mapClass);
    env->DeleteLocalRef(map);
    if (!values) {
        return nullptr;
    }
    jclass colClass = env->GetObjectClass(values);
    jmethodID iterMid = env->GetMethodID(colClass, "iterator", "()Ljava/util/Iterator;");
    jobject it = iterMid ? env->CallObjectMethod(values, iterMid) : nullptr;
    clearException(env);
    env->DeleteLocalRef(colClass);
    env->DeleteLocalRef(values);
    if (!it) {
        return nullptr;
    }
    jclass itClass = env->GetObjectClass(it);
    jmethodID hasNextMid = env->GetMethodID(itClass, "hasNext", "()Z");
    jmethodID nextMid = env->GetMethodID(itClass, "next", "()Ljava/lang/Object;");
    jobject found = nullptr;
    while (hasNextMid && nextMid && env->CallBooleanMethod(it, hasNextMid)) {
        jobject rec = env->CallObjectMethod(it, nextMid);
        clearException(env);
        if (!rec) {
            continue;
        }
        jclass recClass = env->GetObjectClass(rec);
        jfieldID pausedFid = env->GetFieldID(recClass, "paused", "Z");
        jfieldID actFid = env->GetFieldID(recClass, "activity", "Landroid/app/Activity;");
        jboolean paused = pausedFid ? env->GetBooleanField(rec, pausedFid) : JNI_TRUE;
        jobject act = actFid ? env->GetObjectField(rec, actFid) : nullptr;
        clearException(env);
        env->DeleteLocalRef(recClass);
        env->DeleteLocalRef(rec);
        if (act) {
            if (!isActivityUsable(env, act)) {
                env->DeleteLocalRef(act);
                continue;
            }
            if (!allowSplash) {
                jclass aCls = env->GetObjectClass(act);
                jmethodID gCls = aCls ? env->GetMethodID(aCls, "getClass", "()Ljava/lang/Class;") : nullptr;
                jobject cObj = gCls ? env->CallObjectMethod(act, gCls) : nullptr;
                clearException(env, "getClass.splash");
                bool isSplash = false;
                if (cObj) {
                    jclass cCls = env->GetObjectClass(cObj);
                    jmethodID nmMid = cCls ? env->GetMethodID(cCls, "getName", "()Ljava/lang/String;") : nullptr;
                    jstring jn = nmMid ? reinterpret_cast<jstring>(env->CallObjectMethod(cObj, nmMid)) : nullptr;
                    clearException(env, "getName.splash");
                    if (jn) {
                        const char *u = env->GetStringUTFChars(jn, nullptr);
                        if (u && strstr(u, "ActivitySplash") != nullptr) isSplash = true;
                        if (u) env->ReleaseStringUTFChars(jn, u);
                        env->DeleteLocalRef(jn);
                    }
                    if (cCls) env->DeleteLocalRef(cCls);
                    env->DeleteLocalRef(cObj);
                }
                if (aCls) env->DeleteLocalRef(aCls);
                if (isSplash) {
                    env->DeleteLocalRef(act);
                    continue;
                }
            }
            if (!paused) {
                if (found) {
                    env->DeleteLocalRef(found);
                }
                found = act;
                break;
            }
            if (!found) {
                found = act;
            } else {
                env->DeleteLocalRef(act);
            }
        }
    }
    env->DeleteLocalRef(itClass);
    env->DeleteLocalRef(it);
    if (!found) {
        AETH_LOGW("getCurrentActivity: no usable activity (allowSplash=%d)", allowSplash ? 1 : 0);
    } else {
        jclass actCls = env->GetObjectClass(found);
        jmethodID getNameMid = actCls ? env->GetMethodID(actCls, "getClass", "()Ljava/lang/Class;") : nullptr;
        jobject clsObj = getNameMid ? env->CallObjectMethod(found, getNameMid) : nullptr;
        clearException(env, "getClass");
        std::string clsNameStr = "?";
        if (clsObj) {
            jclass clsCls = env->GetObjectClass(clsObj);
            jmethodID nameMid = clsCls ? env->GetMethodID(clsCls, "getName", "()Ljava/lang/String;") : nullptr;
            jstring jname = nameMid ? reinterpret_cast<jstring>(env->CallObjectMethod(clsObj, nameMid)) : nullptr;
            clearException(env, "getName");
            if (jname) {
                const char *utf = env->GetStringUTFChars(jname, nullptr);
                if (utf) {
                    clsNameStr = utf;
                    env->ReleaseStringUTFChars(jname, utf);
                }
                env->DeleteLocalRef(jname);
            }
            if (clsCls) env->DeleteLocalRef(clsCls);
            env->DeleteLocalRef(clsObj);
        }
        if (actCls) env->DeleteLocalRef(actCls);
        AETH_LOGI("getCurrentActivity: found activity=%p class=%s", found, clsNameStr.c_str());
    }
    return found;
}

void callBridgeOneString(const char *methodName, const std::string &arg) {
    bool didAttach = false;
    JNIEnv *env = attachEnv(didAttach);
    if (!env) {
        return;
    }
    jclass cls = nullptr;
    jobject act = nullptr;
    {
        std::lock_guard<std::mutex> lock(gUiMutex);
        if (gBridgeClass && gActivity && gBridgeInstalled) {
            cls = reinterpret_cast<jclass>(env->NewLocalRef(gBridgeClass));
            act = env->NewLocalRef(gActivity);
        }
    }
    if (cls && act) {
        jmethodID mid = env->GetStaticMethodID(cls, methodName, "(Landroid/app/Activity;Ljava/lang/String;)V");
        if (mid) {
            jstring jarg = env->NewStringUTF(arg.c_str());
            env->CallStaticVoidMethod(cls, mid, act, jarg);
            if (jarg) env->DeleteLocalRef(jarg);
        }
        clearException(env, methodName);
    }
    if (cls) env->DeleteLocalRef(cls);
    if (act) env->DeleteLocalRef(act);
    detachEnv(didAttach);
}

void callBridgeTwoStrings(const char *methodName, const std::string &arg1, const std::string &arg2) {
    bool didAttach = false;
    JNIEnv *env = attachEnv(didAttach);
    if (!env) {
        return;
    }
    jclass cls = nullptr;
    jobject act = nullptr;
    {
        std::lock_guard<std::mutex> lock(gUiMutex);
        if (gBridgeClass && gActivity && gBridgeInstalled) {
            cls = reinterpret_cast<jclass>(env->NewLocalRef(gBridgeClass));
            act = env->NewLocalRef(gActivity);
        }
    }
    if (cls && act) {
        jmethodID mid = env->GetStaticMethodID(cls, methodName, "(Landroid/app/Activity;Ljava/lang/String;Ljava/lang/String;)V");
        if (mid) {
            jstring jarg1 = env->NewStringUTF(arg1.c_str());
            jstring jarg2 = env->NewStringUTF(arg2.c_str());
            env->CallStaticVoidMethod(cls, mid, act, jarg1, jarg2);
            if (jarg1) env->DeleteLocalRef(jarg1);
            if (jarg2) env->DeleteLocalRef(jarg2);
        }
        clearException(env, methodName);
    }
    if (cls) env->DeleteLocalRef(cls);
    if (act) env->DeleteLocalRef(act);
    detachEnv(didAttach);
}

void JNICALL nativeExecute(JNIEnv *env, jclass clazz, jstring jsource) {
    (void)clazz;
    if (!jsource) {
        return;
    }
    const char *raw = env->GetStringUTFChars(jsource, nullptr);
    if (!raw) {
        return;
    }
    std::string source(raw);
    env->ReleaseStringUTFChars(jsource, raw);
    std::function<void(const std::string &)> cb;
    {
        std::lock_guard<std::mutex> lock(gUiMutex);
        cb = gOnRunScript;
    }
    if (cb) {
        cb(source);
    }
}

void JNICALL nativeOnSetting(JNIEnv *env, jclass clazz, jstring jkey, jboolean value) {
    (void)clazz;
    if (!jkey) {
        return;
    }
    const char *raw = env->GetStringUTFChars(jkey, nullptr);
    if (!raw) {
        return;
    }
    std::string key(raw);
    env->ReleaseStringUTFChars(jkey, raw);
    bool val = (value == JNI_TRUE);
    std::lock_guard<std::mutex> lock(gUiMutex);
    if (key == "antiAfk") {
        gAntiAfk = val;
    } else if (key == "bgKeepAlive") {
        gBgKeepAlive = val;
    }
}

void JNICALL nativeAppendLog(JNIEnv *env, jclass clazz, jstring jline) {
    (void)clazz;
    if (!jline) {
        return;
    }
    const char *raw = env->GetStringUTFChars(jline, nullptr);
    if (!raw) {
        return;
    }
    std::string line(raw);
    env->ReleaseStringUTFChars(jline, raw);
    ModMenuManager::appendLog(line);
}

void JNICALL nativeOnSendCrash(JNIEnv *env, jclass clazz, jstring jreport) {
    (void)clazz;
    if (!jreport) {
        return;
    }
    const char *raw = env->GetStringUTFChars(jreport, nullptr);
    if (!raw) {
        return;
    }
    std::string report(raw);
    env->ReleaseStringUTFChars(jreport, raw);
    {
        std::lock_guard<std::mutex> lock(gUiMutex);
        gPendingCrashReport.clear();
    }
    AethericCrashReporter::sendCrashReportToWebhook(report);
}

void JNICALL nativeRecordJavaCrash(JNIEnv *env, jclass clazz, jstring jreport) {
    (void)clazz;
    if (!jreport) return;
    const char *raw = env->GetStringUTFChars(jreport, nullptr);
    if (!raw) return;
    std::string report(raw);
    env->ReleaseStringUTFChars(jreport, raw);
    AethericCrashReporter::recordExternalCrash(report);
}

void JNICALL nativeSetForeground(JNIEnv *env, jclass clazz, jboolean fg) {
    (void)env;
    (void)clazz;
    AethericCrashReporter::setInForeground(fg == JNI_TRUE);
}

void JNICALL nativeHeartbeatAck(JNIEnv *env, jclass clazz) {
    (void)env;
    (void)clazz;
    AethericCrashReporter::noteMainHeartbeat();
}

void JNICALL nativeOnAppForeground(JNIEnv *env, jclass clazz) {
    (void)env;
    (void)clazz;
    AethericCrashReporter::setInForeground(true);
    std::string pending = AethericCrashReporter::consumePendingCrashReport();
    if (!pending.empty()) {
        ModMenuManager::showPendingCrashAlert(pending);
    }
}

bool ensureBridgeLoaded(JNIEnv *env, jobject act) {
    std::lock_guard<std::mutex> lock(gUiMutex);
    if (gBridgeClass) {
        return true;
    }
    jclass actClass = env->GetObjectClass(act);
    jmethodID getClMid = env->GetMethodID(actClass, "getClassLoader", "()Ljava/lang/ClassLoader;");
    jobject parentCl = getClMid ? env->CallObjectMethod(act, getClMid) : nullptr;
    clearException(env, "getClassLoader");
    env->DeleteLocalRef(actClass);
    if (!parentCl) {
        AETH_LOGE("ensureBridgeLoaded: getClassLoader failed");
        return false;
    }

    jclass bbClass = env->FindClass("java/nio/ByteBuffer");
    jmethodID allocMid = bbClass ? env->GetStaticMethodID(bbClass, "allocateDirect", "(I)Ljava/nio/ByteBuffer;") : nullptr;
    jobject bb = allocMid ? env->CallStaticObjectMethod(bbClass, allocMid, static_cast<jint>(kAethericBridgeDexLen)) : nullptr;
    clearException(env, "ByteBuffer.allocateDirect");
    if (!bb) {
        AETH_LOGE("ensureBridgeLoaded: ByteBuffer.allocateDirect(%zu) failed", kAethericBridgeDexLen);
        if (bbClass) env->DeleteLocalRef(bbClass);
        env->DeleteLocalRef(parentCl);
        return false;
    }
    void *dst = env->GetDirectBufferAddress(bb);
    if (dst) {
        memcpy(dst, kAethericBridgeDex, kAethericBridgeDexLen);
    }

    jclass dexClClass = env->FindClass("dalvik/system/InMemoryDexClassLoader");
    jmethodID dexCtor = dexClClass ? env->GetMethodID(dexClClass, "<init>", "(Ljava/nio/ByteBuffer;Ljava/lang/ClassLoader;)V") : nullptr;
    jobject dexCl = dexCtor ? env->NewObject(dexClClass, dexCtor, bb, parentCl) : nullptr;
    clearException(env, "InMemoryDexClassLoader.<init>");
    env->DeleteLocalRef(bb);
    env->DeleteLocalRef(bbClass);
    env->DeleteLocalRef(parentCl);
    if (!dexCl) {
        AETH_LOGE("ensureBridgeLoaded: InMemoryDexClassLoader creation failed");
        if (dexClClass) env->DeleteLocalRef(dexClClass);
        return false;
    }

    jmethodID loadClassMid = env->GetMethodID(dexClClass, "loadClass", "(Ljava/lang/String;)Ljava/lang/Class;");
    jstring clsName = env->NewStringUTF("com.aetheric.bridge.AethericBridge");
    jclass loaded = loadClassMid ? reinterpret_cast<jclass>(env->CallObjectMethod(dexCl, loadClassMid, clsName)) : nullptr;
    clearException(env, "loadClass(AethericBridge)");
    env->DeleteLocalRef(clsName);
    env->DeleteLocalRef(dexCl);
    env->DeleteLocalRef(dexClClass);
    if (!loaded) {
        AETH_LOGE("ensureBridgeLoaded: loadClass(com.aetheric.bridge.AethericBridge) returned null");
        return false;
    }

    JNINativeMethod methods[] = {
        {"nativeExecute", "(Ljava/lang/String;)V", reinterpret_cast<void *>(nativeExecute)},
        {"nativeOnSetting", "(Ljava/lang/String;Z)V", reinterpret_cast<void *>(nativeOnSetting)},
        {"nativeAppendLog", "(Ljava/lang/String;)V", reinterpret_cast<void *>(nativeAppendLog)},
        {"nativeOnSendCrash", "(Ljava/lang/String;)V", reinterpret_cast<void *>(nativeOnSendCrash)},
        {"nativeRecordJavaCrash", "(Ljava/lang/String;)V", reinterpret_cast<void *>(nativeRecordJavaCrash)},
        {"nativeSetForeground", "(Z)V", reinterpret_cast<void *>(nativeSetForeground)},
        {"nativeHeartbeatAck", "()V", reinterpret_cast<void *>(nativeHeartbeatAck)},
        {"nativeOnAppForeground", "()V", reinterpret_cast<void *>(nativeOnAppForeground)},
    };
    if (env->RegisterNatives(loaded, methods, 8) != 0) {
        clearException(env, "RegisterNatives(AethericBridge)");
        AETH_LOGE("ensureBridgeLoaded: RegisterNatives failed");
        env->DeleteLocalRef(loaded);
        return false;
    }
    gBridgeClass = reinterpret_cast<jclass>(env->NewGlobalRef(loaded));
    env->DeleteLocalRef(loaded);
    AETH_LOGI("ensureBridgeLoaded: loaded gBridgeClass=%p dexLen=%zu", gBridgeClass, kAethericBridgeDexLen);
    return gBridgeClass != nullptr;
}

std::string formatTimestampedLine(const std::string &line) {
    if (!line.empty() && line[0] == '[') {
        return line;
    }
    time_t now = time(nullptr);
    struct tm tmv {};
    localtime_r(&now, &tmv);
    char ts[16];
    snprintf(ts, sizeof(ts), "[%02d:%02d:%02d] ", tmv.tm_hour, tmv.tm_min, tmv.tm_sec);
    return std::string(ts) + line;
}

}

void ModMenuManager::setJavaVM(JavaVM *vm) {
    gVm = vm;
}

bool gWatcherStarted = false;
bool gOverlayVisible = false;

void resetBridgeFields(JNIEnv *env, jclass cls) {
    if (!env || !cls) return;
    jfieldID instFid = env->GetStaticFieldID(cls, "sInstalled", "Z");
    if (instFid) env->SetStaticBooleanField(cls, instFid, JNI_FALSE);
    clearException(env, "reset sInstalled");
}

bool installOnActivity(JNIEnv *env, jobject act) {
    if (!env || !act || !isActivityUsable(env, act)) {
        return false;
    }
    bool sameAct = false;
    {
        std::lock_guard<std::mutex> lock(gUiMutex);
        if (gActivity && env->IsSameObject(gActivity, act) && gBridgeInstalled) {
            sameAct = true;
        }
    }
    if (sameAct) {
        return true;
    }
    if (!ensureBridgeLoaded(env, act)) {
        AETH_LOGE("installOnActivity: ensureBridgeLoaded failed");
        return false;
    }

    jclass cls = nullptr;
    bool hadPrevActivity = false;
    {
        std::lock_guard<std::mutex> lock(gUiMutex);
        hadPrevActivity = (gActivity != nullptr);
        if (gActivity) {
            env->DeleteGlobalRef(gActivity);
        }
        gActivity = env->NewGlobalRef(act);
        gBridgeInstalled = false;
        cls = reinterpret_cast<jclass>(env->NewLocalRef(gBridgeClass));
    }
    if (hadPrevActivity && cls) {
        AETH_LOGI("installOnActivity: activity changed, resetting bridge static fields");
        resetBridgeFields(env, cls);
    }

    jmethodID installMid = cls ? env->GetStaticMethodID(cls, "install", "(Landroid/app/Activity;[B[B)V") : nullptr;
    clearException(env, "GetStaticMethodID(install)");
    bool installed = false;
    if (installMid) {
        AETH_LOGI("installOnActivity: calling AethericBridge.install act=%p icon=%zu star=%u", act, kAethericIconPngLen, kStarfieldJpgLen);
        jbyteArray jicon = env->NewByteArray(static_cast<jsize>(kAethericIconPngLen));
        if (jicon) {
            env->SetByteArrayRegion(jicon, 0, static_cast<jsize>(kAethericIconPngLen), reinterpret_cast<const jbyte *>(kAethericIconPng));
        }
        jbyteArray jstar = env->NewByteArray(static_cast<jsize>(kStarfieldJpgLen));
        if (jstar) {
            env->SetByteArrayRegion(jstar, 0, static_cast<jsize>(kStarfieldJpgLen), reinterpret_cast<const jbyte *>(kStarfieldJpg));
        }
        env->CallStaticVoidMethod(cls, installMid, act, jicon, jstar);
        bool hadExc = aethLogAndClearJniException(env, "AethericBridge.install");
        if (jicon) env->DeleteLocalRef(jicon);
        if (jstar) env->DeleteLocalRef(jstar);
        if (!hadExc) {
            bool vis = false;
            {
                std::lock_guard<std::mutex> lock(gUiMutex);
                gBridgeInstalled = true;
                installed = true;
                vis = gOverlayVisible;
            }
            jmethodID visMid = env->GetStaticMethodID(cls, "setOverlayVisible", "(Landroid/app/Activity;Z)V");
            clearException(env, "GetStaticMethodID(setOverlayVisible)");
            if (visMid) {
                env->CallStaticVoidMethod(cls, visMid, act, vis ? JNI_TRUE : JNI_FALSE);
                clearException(env, "setOverlayVisible");
            }
            AETH_LOGI("installOnActivity: AethericBridge.install succeeded, gBridgeInstalled=true vis=%d", vis ? 1 : 0);
        } else {
            AETH_LOGE("installOnActivity: AethericBridge.install threw Java exception");
        }
    } else {
        AETH_LOGE("installOnActivity: installMid not found on AethericBridge");
    }
    if (cls) env->DeleteLocalRef(cls);
    return installed;
}

void flushPendingLogsToUi() {
    std::vector<std::pair<std::string, std::string>> logsCopy;
    std::vector<std::string> rbxCopy;
    {
        std::lock_guard<std::mutex> lock(gUiMutex);
        if (!gBridgeInstalled) return;
        logsCopy.swap(gPendingLogs);
        rbxCopy.swap(gPendingRobloxLogs);
    }
    for (const auto &l : logsCopy) {
        callBridgeTwoStrings("appendLog", l.first, l.second);
    }
    for (const auto &l : rbxCopy) {
        callBridgeOneString("appendRobloxLog", l);
    }
}

void showNativeToast(JNIEnv *env, jobject ctx, const char *msg);

void tryFlushCrashAlertOnWatcher(JNIEnv *env) {
    std::string pending;
    jclass cls = nullptr;
    {
        std::lock_guard<std::mutex> lock(gUiMutex);
        if (gPendingCrashReport.empty() || !gBridgeClass) return;
        pending = gPendingCrashReport;
        cls = reinterpret_cast<jclass>(env->NewLocalRef(gBridgeClass));
    }
    if (!cls) return;
    jobject act = getCurrentActivity(env, true);
    if (act) {
        jmethodID mid = env->GetStaticMethodID(cls, "showCrashAlert", "(Landroid/app/Activity;Ljava/lang/String;)V");
        if (mid) {
            jstring jrep = env->NewStringUTF(pending.c_str());
            env->CallStaticVoidMethod(cls, mid, act, jrep);
            env->DeleteLocalRef(jrep);
        }
        clearException(env, "tryFlushCrashAlertOnWatcher");
        env->DeleteLocalRef(act);
    }
    env->DeleteLocalRef(cls);
}

void *activityWatcherThread(void *arg) {
    (void)arg;
    while (true) {
        usleep(750000);
        bool didAttach = false;
        JNIEnv *env = attachEnv(didAttach);
        if (!env) continue;
        jobject act = getCurrentActivity(env, false);
        if (act) {
            ensureDebugLogFile(env, act);
            bool needsInstall = false;
            {
                std::lock_guard<std::mutex> lock(gUiMutex);
                if (!gActivity || !env->IsSameObject(gActivity, act) || !gBridgeInstalled) {
                    needsInstall = true;
                }
            }
            if (needsInstall) {
                if (installOnActivity(env, act)) {
                    flushPendingLogsToUi();
                } else {
                    showNativeToast(env, act, "Aetheric: UI attach failed");
                }
            }
            env->DeleteLocalRef(act);
        }
        tryFlushCrashAlertOnWatcher(env);
        detachEnv(didAttach);
    }
    return nullptr;
}

void showNativeToast(JNIEnv *env, jobject ctx, const char *msg) {
    if (!env || !ctx || !msg) return;
    jclass looperCls = env->FindClass("android/os/Looper");
    if (!looperCls) {
        clearException(env, "FindClass(Looper)");
        return;
    }
    jmethodID myLooperMid = env->GetStaticMethodID(looperCls, "myLooper", "()Landroid/os/Looper;");
    jobject looper = myLooperMid ? env->CallStaticObjectMethod(looperCls, myLooperMid) : nullptr;
    clearException(env, "myLooper");
    if (!looper) {
        jmethodID prepMid = env->GetStaticMethodID(looperCls, "prepare", "()V");
        if (prepMid) env->CallStaticVoidMethod(looperCls, prepMid);
        clearException(env, "Looper.prepare");
    } else {
        env->DeleteLocalRef(looper);
    }
    env->DeleteLocalRef(looperCls);

    jclass toastCls = env->FindClass("android/widget/Toast");
    if (!toastCls) {
        clearException(env, "FindClass(Toast)");
        return;
    }
    jmethodID makeMid = env->GetStaticMethodID(toastCls, "makeText", "(Landroid/content/Context;Ljava/lang/CharSequence;I)Landroid/widget/Toast;");
    if (makeMid) {
        jstring jmsg = env->NewStringUTF(msg);
        jobject t = env->CallStaticObjectMethod(toastCls, makeMid, ctx, jmsg, 1);
        clearException(env, "Toast.makeText");
        if (jmsg) env->DeleteLocalRef(jmsg);
        if (t) {
            jmethodID showMid = env->GetMethodID(toastCls, "show", "()V");
            if (showMid) env->CallVoidMethod(t, showMid);
            clearException(env, "Toast.show");
            env->DeleteLocalRef(t);
        }
    }
    env->DeleteLocalRef(toastCls);
}

void ModMenuManager::installEarlyGuards() {
    bool didAttach = false;
    JNIEnv *env = attachEnv(didAttach);
    if (!env) {
        AETH_LOGW("installEarlyGuards: attachEnv null");
        return;
    }
    jobject app = getApplicationContext(env);
    if (app) {
        ensureDebugLogFile(env, app);
        if (ensureBridgeLoaded(env, app)) {
            jclass cls = nullptr;
            {
                std::lock_guard<std::mutex> lock(gUiMutex);
                if (gBridgeClass) cls = reinterpret_cast<jclass>(env->NewLocalRef(gBridgeClass));
            }
            if (cls) {
                jmethodID mid = env->GetStaticMethodID(cls, "installRuntimeGuards", "(Landroid/content/Context;)V");
                clearException(env, "GetStaticMethodID(installRuntimeGuards)");
                if (mid) {
                    env->CallStaticVoidMethod(cls, mid, app);
                    clearException(env, "installRuntimeGuards");
                }
                env->DeleteLocalRef(cls);
            }
        }
        env->DeleteLocalRef(app);
    } else {
        ensureDebugLogFile(env, nullptr);
    }
    detachEnv(didAttach);
}

void ModMenuManager::setup() {
    AETH_LOGI("ModMenuManager::setup: start gVm=%p", reinterpret_cast<void *>(gVm));
    bool didAttach = false;
    JNIEnv *env = attachEnv(didAttach);
    if (!env) {
        AETH_LOGE("ModMenuManager::setup: attachEnv returned null");
    } else {
        ensureDebugLogFile(env, nullptr);
        jobject act = getCurrentActivity(env, false);
        if (!act) {
            AETH_LOGW("ModMenuManager::setup: getCurrentActivity returned null, will retry in watcher");
        } else {
            if (installOnActivity(env, act)) {
                flushPendingLogsToUi();
            } else {
                showNativeToast(env, act, "Aetheric: UI install failed (see aetheric_debug.txt)");
            }
            env->DeleteLocalRef(act);
        }
        tryFlushCrashAlertOnWatcher(env);
        detachEnv(didAttach);
    }

    bool startWatcher = false;
    {
        std::lock_guard<std::mutex> lock(gUiMutex);
        if (!gWatcherStarted) {
            gWatcherStarted = true;
            startWatcher = true;
        }
    }
    if (startWatcher) {
        pthread_t tid = 0;
        if (pthread_create(&tid, nullptr, activityWatcherThread, nullptr) == 0) {
            pthread_detach(tid);
        }
    }
}

void ModMenuManager::showMenu() {
    bool didAttach = false;
    JNIEnv *env = attachEnv(didAttach);
    if (!env) return;
    jclass cls = nullptr;
    jobject act = nullptr;
    {
        std::lock_guard<std::mutex> lock(gUiMutex);
        if (gBridgeClass && gActivity) {
            cls = reinterpret_cast<jclass>(env->NewLocalRef(gBridgeClass));
            act = env->NewLocalRef(gActivity);
        }
    }
    if (cls && act) {
        jmethodID mid = env->GetStaticMethodID(cls, "showMenu", "(Landroid/app/Activity;)V");
        if (mid) env->CallStaticVoidMethod(cls, mid, act);
        clearException(env);
    }
    if (cls) env->DeleteLocalRef(cls);
    if (act) env->DeleteLocalRef(act);
    detachEnv(didAttach);
}

void ModMenuManager::hideMenu() {
    bool didAttach = false;
    JNIEnv *env = attachEnv(didAttach);
    if (!env) return;
    jclass cls = nullptr;
    jobject act = nullptr;
    {
        std::lock_guard<std::mutex> lock(gUiMutex);
        if (gBridgeClass && gActivity) {
            cls = reinterpret_cast<jclass>(env->NewLocalRef(gBridgeClass));
            act = env->NewLocalRef(gActivity);
        }
    }
    if (cls && act) {
        jmethodID mid = env->GetStaticMethodID(cls, "hideMenu", "(Landroid/app/Activity;)V");
        if (mid) env->CallStaticVoidMethod(cls, mid, act);
        clearException(env);
    }
    if (cls) env->DeleteLocalRef(cls);
    if (act) env->DeleteLocalRef(act);
    detachEnv(didAttach);
}

void ModMenuManager::toggleMenu() {
    bool didAttach = false;
    JNIEnv *env = attachEnv(didAttach);
    if (!env) return;
    jclass cls = nullptr;
    jobject act = nullptr;
    {
        std::lock_guard<std::mutex> lock(gUiMutex);
        if (gBridgeClass && gActivity) {
            cls = reinterpret_cast<jclass>(env->NewLocalRef(gBridgeClass));
            act = env->NewLocalRef(gActivity);
        }
    }
    if (cls && act) {
        jmethodID mid = env->GetStaticMethodID(cls, "toggleMenu", "(Landroid/app/Activity;)V");
        if (mid) env->CallStaticVoidMethod(cls, mid, act);
        clearException(env);
    }
    if (cls) env->DeleteLocalRef(cls);
    if (act) env->DeleteLocalRef(act);
    detachEnv(didAttach);
}

void ModMenuManager::unloadMenu() {
    hideMenu();
}

void ModMenuManager::setOverlayVisible(bool visible) {
    {
        std::lock_guard<std::mutex> lock(gUiMutex);
        gOverlayVisible = visible;
    }
    bool didAttach = false;
    JNIEnv *env = attachEnv(didAttach);
    if (!env) return;
    jclass cls = nullptr;
    jobject act = nullptr;
    {
        std::lock_guard<std::mutex> lock(gUiMutex);
        if (gBridgeClass && gActivity) {
            cls = reinterpret_cast<jclass>(env->NewLocalRef(gBridgeClass));
            act = env->NewLocalRef(gActivity);
        }
    }
    if (cls && act) {
        jmethodID mid = env->GetStaticMethodID(cls, "setOverlayVisible", "(Landroid/app/Activity;Z)V");
        if (mid) env->CallStaticVoidMethod(cls, mid, act, visible ? JNI_TRUE : JNI_FALSE);
        clearException(env, "setOverlayVisible");
    }
    if (cls) env->DeleteLocalRef(cls);
    if (act) env->DeleteLocalRef(act);
    detachEnv(didAttach);
}

void ModMenuManager::appendLog(const std::string &line) {
    appendLog(line, "");
}

void ModMenuManager::appendLog(const std::string &summary, const std::string &fullDetail) {
    std::string formatted = formatTimestampedLine(summary);
    std::string formattedDetail = fullDetail.empty() ? formatted : formatTimestampedLine(fullDetail);
    AethericCrashReporter::recordLog(formatted);
    bool installed = false;
    {
        std::lock_guard<std::mutex> lock(gUiMutex);
        installed = gBridgeInstalled;
        if (!installed) {
            gPendingLogs.emplace_back(formatted, formattedDetail);
            if (gPendingLogs.size() > 200) {
                gPendingLogs.erase(gPendingLogs.begin());
            }
        }
    }
    if (installed) {
        callBridgeTwoStrings("appendLog", formatted, formattedDetail);
    }
}

void ModMenuManager::appendRobloxLog(const std::string &line) {
    std::string formatted = formatTimestampedLine(line);
    bool installed = false;
    {
        std::lock_guard<std::mutex> lock(gUiMutex);
        installed = gBridgeInstalled;
        if (!installed) {
            gPendingRobloxLogs.push_back(formatted);
            if (gPendingRobloxLogs.size() > 200) {
                gPendingRobloxLogs.erase(gPendingRobloxLogs.begin());
            }
        }
    }
    if (installed) {
        callBridgeOneString("appendRobloxLog", formatted);
    }
}

void ModMenuManager::showPendingCrashAlert(const std::string &report) {
    if (report.empty()) return;
    {
        std::lock_guard<std::mutex> lock(gUiMutex);
        gPendingCrashReport = report;
    }
    bool didAttach = false;
    JNIEnv *env = attachEnv(didAttach);
    if (!env) return;
    jclass cls = nullptr;
    {
        std::lock_guard<std::mutex> lock(gUiMutex);
        if (gBridgeClass) {
            cls = reinterpret_cast<jclass>(env->NewLocalRef(gBridgeClass));
        }
    }
    jobject act = getCurrentActivity(env, true);
    if (cls && act) {
        jmethodID mid = env->GetStaticMethodID(cls, "showCrashAlert", "(Landroid/app/Activity;Ljava/lang/String;)V");
        if (mid) {
            jstring jrep = env->NewStringUTF(report.c_str());
            env->CallStaticVoidMethod(cls, mid, act, jrep);
            env->DeleteLocalRef(jrep);
        }
        clearException(env);
    }
    if (cls) env->DeleteLocalRef(cls);
    if (act) env->DeleteLocalRef(act);
    detachEnv(didAttach);
}

void ModMenuManager::showToast(const std::string &message) {
    callBridgeOneString("showToast", message);
}

void ModMenuManager::setOnRunScript(std::function<void(const std::string &)> handler) {
    std::lock_guard<std::mutex> lock(gUiMutex);
    gOnRunScript = std::move(handler);
}

std::string ModMenuManager::getClipboardText() {
    bool didAttach = false;
    JNIEnv *env = attachEnv(didAttach);
    if (!env) return "";
    jobject act = getCurrentActivity(env);
    if (!act) {
        detachEnv(didAttach);
        return "";
    }
    std::string out;
    jclass actClass = env->GetObjectClass(act);
    jmethodID getSvcMid = env->GetMethodID(actClass, "getSystemService", "(Ljava/lang/String;)Ljava/lang/Object;");
    jstring svcName = env->NewStringUTF("clipboard");
    jobject cm = getSvcMid ? env->CallObjectMethod(act, getSvcMid, svcName) : nullptr;
    clearException(env);
    env->DeleteLocalRef(svcName);
    env->DeleteLocalRef(actClass);
    env->DeleteLocalRef(act);
    if (cm) {
        jclass cmClass = env->GetObjectClass(cm);
        jmethodID getClipMid = env->GetMethodID(cmClass, "getPrimaryClip", "()Landroid/content/ClipData;");
        jobject clip = getClipMid ? env->CallObjectMethod(cm, getClipMid) : nullptr;
        clearException(env);
        env->DeleteLocalRef(cmClass);
        env->DeleteLocalRef(cm);
        if (clip) {
            jclass clipClass = env->GetObjectClass(clip);
            jmethodID countMid = env->GetMethodID(clipClass, "getItemCount", "()I");
            jmethodID itemMid = env->GetMethodID(clipClass, "getItemAt", "(I)Landroid/content/ClipData$Item;");
            if (countMid && itemMid && env->CallIntMethod(clip, countMid) > 0) {
                jobject item = env->CallObjectMethod(clip, itemMid, 0);
                clearException(env);
                if (item) {
                    jclass itemClass = env->GetObjectClass(item);
                    jmethodID getTextMid = env->GetMethodID(itemClass, "getText", "()Ljava/lang/CharSequence;");
                    jobject cs = getTextMid ? env->CallObjectMethod(item, getTextMid) : nullptr;
                    clearException(env);
                    env->DeleteLocalRef(itemClass);
                    env->DeleteLocalRef(item);
                    if (cs) {
                        jclass csClass = env->GetObjectClass(cs);
                        jmethodID toStrMid = env->GetMethodID(csClass, "toString", "()Ljava/lang/String;");
                        jstring jstr = toStrMid ? reinterpret_cast<jstring>(env->CallObjectMethod(cs, toStrMid)) : nullptr;
                        clearException(env);
                        env->DeleteLocalRef(csClass);
                        env->DeleteLocalRef(cs);
                        if (jstr) {
                            const char *raw = env->GetStringUTFChars(jstr, nullptr);
                            if (raw) {
                                out = raw;
                                env->ReleaseStringUTFChars(jstr, raw);
                            }
                            env->DeleteLocalRef(jstr);
                        }
                    }
                }
            }
            env->DeleteLocalRef(clipClass);
            env->DeleteLocalRef(clip);
        }
    }
    detachEnv(didAttach);
    return out;
}

void ModMenuManager::setClipboardText(const std::string &text) {
    bool didAttach = false;
    JNIEnv *env = attachEnv(didAttach);
    if (!env) return;
    jobject act = getCurrentActivity(env);
    if (!act) {
        detachEnv(didAttach);
        return;
    }
    jclass actClass = env->GetObjectClass(act);
    jmethodID getSvcMid = env->GetMethodID(actClass, "getSystemService", "(Ljava/lang/String;)Ljava/lang/Object;");
    jstring svcName = env->NewStringUTF("clipboard");
    jobject cm = getSvcMid ? env->CallObjectMethod(act, getSvcMid, svcName) : nullptr;
    clearException(env);
    env->DeleteLocalRef(svcName);
    env->DeleteLocalRef(actClass);
    env->DeleteLocalRef(act);
    if (cm) {
        jclass cdClass = env->FindClass("android/content/ClipData");
        jmethodID newPlainMid = cdClass ? env->GetStaticMethodID(cdClass, "newPlainText", "(Ljava/lang/CharSequence;Ljava/lang/CharSequence;)Landroid/content/ClipData;") : nullptr;
        jstring label = env->NewStringUTF("Aetheric");
        jstring val = env->NewStringUTF(text.c_str());
        jobject clip = newPlainMid ? env->CallStaticObjectMethod(cdClass, newPlainMid, label, val) : nullptr;
        clearException(env);
        env->DeleteLocalRef(label);
        env->DeleteLocalRef(val);
        if (cdClass) env->DeleteLocalRef(cdClass);
        if (clip) {
            jclass cmClass = env->GetObjectClass(cm);
            jmethodID setClipMid = env->GetMethodID(cmClass, "setPrimaryClip", "(Landroid/content/ClipData;)V");
            if (setClipMid) env->CallVoidMethod(cm, setClipMid, clip);
            clearException(env);
            env->DeleteLocalRef(cmClass);
            env->DeleteLocalRef(clip);
        }
        env->DeleteLocalRef(cm);
    }
    detachEnv(didAttach);
}

bool ModMenuManager::isAntiAfkEnabled() {
    std::lock_guard<std::mutex> lock(gUiMutex);
    return gAntiAfk;
}

bool ModMenuManager::isBgKeepAliveEnabled() {
    std::lock_guard<std::mutex> lock(gUiMutex);
    return gBgKeepAlive;
}
