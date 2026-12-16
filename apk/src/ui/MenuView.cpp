#include "ui/MenuView.h"
#include "ui/AethericIconData.h"
#include "ui/BridgeDex.h"
#include "ui/MenuHTML.h"
#include "crash/CrashReporter.h"

#include <android/log.h>
#include <cstring>
#include <ctime>
#include <mutex>
#include <string>
#include <vector>

namespace {

JavaVM *gVm = nullptr;
std::mutex gUiMutex;
jclass gBridgeClass = nullptr;
jobject gActivity = nullptr;
bool gBridgeInstalled = false;
std::function<void(const std::string &)> gOnRunScript;
std::vector<std::string> gPendingLogs;
std::vector<std::string> gPendingRobloxLogs;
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

void clearException(JNIEnv *env) {
    if (env && env->ExceptionCheck()) {
        env->ExceptionClear();
    }
}

jobject getCurrentActivity(JNIEnv *env) {
    if (!env) {
        return nullptr;
    }
    jclass atClass = env->FindClass("android/app/ActivityThread");
    if (!atClass) {
        clearException(env);
        return nullptr;
    }
    jmethodID curAtMid = env->GetStaticMethodID(atClass, "currentActivityThread", "()Landroid/app/ActivityThread;");
    jobject at = curAtMid ? env->CallStaticObjectMethod(atClass, curAtMid) : nullptr;
    clearException(env);
    if (!at) {
        env->DeleteLocalRef(atClass);
        return nullptr;
    }
    jfieldID actsField = env->GetFieldID(atClass, "mActivities", "Landroid/util/ArrayMap;");
    jobject map = actsField ? env->GetObjectField(at, actsField) : nullptr;
    clearException(env);
    env->DeleteLocalRef(at);
    env->DeleteLocalRef(atClass);
    if (!map) {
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
    return found;
}

std::string jsonEscape(const std::string &s) {
    std::string out;
    out.reserve(s.size() + 16);
    out.push_back('"');
    for (unsigned char c : s) {
        if (c == '"') {
            out += "\\\"";
        } else if (c == '\\') {
            out += "\\\\";
        } else if (c == '\n') {
            out += "\\n";
        } else if (c == '\r') {
            out += "\\r";
        } else if (c == '\t') {
            out += "\\t";
        } else if (c < 0x20) {
            char buf[8];
            snprintf(buf, sizeof(buf), "\\u%04x", c);
            out += buf;
        } else {
            out.push_back(static_cast<char>(c));
        }
    }
    out.push_back('"');
    return out;
}

bool jsonExtractString(const std::string &json, const char *key, std::string &out) {
    std::string pat = std::string("\"") + key + "\"";
    size_t pos = json.find(pat);
    if (pos == std::string::npos) {
        return false;
    }
    pos = json.find(':', pos + pat.size());
    if (pos == std::string::npos) {
        return false;
    }
    pos++;
    while (pos < json.size() && (json[pos] == ' ' || json[pos] == '\t')) {
        pos++;
    }
    if (pos >= json.size() || json[pos] != '"') {
        return false;
    }
    pos++;
    std::string res;
    while (pos < json.size()) {
        char c = json[pos++];
        if (c == '"') {
            out = res;
            return true;
        }
        if (c == '\\' && pos < json.size()) {
            char e = json[pos++];
            if (e == 'n') res.push_back('\n');
            else if (e == 'r') res.push_back('\r');
            else if (e == 't') res.push_back('\t');
            else if (e == '"' || e == '\\' || e == '/') res.push_back(e);
            else if (e == 'u' && pos + 4 <= json.size()) {
                unsigned int cp = 0;
                if (sscanf(json.c_str() + pos, "%4x", &cp) == 1) {
                    if (cp < 0x80) {
                        res.push_back(static_cast<char>(cp));
                    } else if (cp < 0x800) {
                        res.push_back(static_cast<char>(0xC0 | (cp >> 6)));
                        res.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
                    } else {
                        res.push_back(static_cast<char>(0xE0 | (cp >> 12)));
                        res.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
                        res.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
                    }
                }
                pos += 4;
            } else {
                res.push_back(e);
            }
        } else {
            res.push_back(c);
        }
    }
    return false;
}

bool jsonExtractBool(const std::string &json, const char *key, bool &out) {
    std::string pat = std::string("\"") + key + "\"";
    size_t pos = json.find(pat);
    if (pos == std::string::npos) {
        return false;
    }
    pos = json.find(':', pos + pat.size());
    if (pos == std::string::npos) {
        return false;
    }
    pos++;
    while (pos < json.size() && (json[pos] == ' ' || json[pos] == '\t')) {
        pos++;
    }
    if (json.compare(pos, 4, "true") == 0) {
        out = true;
        return true;
    }
    if (json.compare(pos, 5, "false") == 0) {
        out = false;
        return true;
    }
    return false;
}

bool jsonExtractInt(const std::string &json, const char *key, int &out) {
    std::string pat = std::string("\"") + key + "\"";
    size_t pos = json.find(pat);
    if (pos == std::string::npos) {
        return false;
    }
    pos = json.find(':', pos + pat.size());
    if (pos == std::string::npos) {
        return false;
    }
    pos++;
    while (pos < json.size() && (json[pos] == ' ' || json[pos] == '\t')) {
        pos++;
    }
    char *endPtr = nullptr;
    long v = strtol(json.c_str() + pos, &endPtr, 10);
    if (endPtr == json.c_str() + pos) {
        return false;
    }
    out = static_cast<int>(v);
    return true;
}

void evalJsOnBridge(const std::string &js) {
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
        jmethodID mid = env->GetStaticMethodID(cls, "evalJs", "(Landroid/app/Activity;Ljava/lang/String;)V");
        if (mid) {
            jstring jjs = env->NewStringUTF(js.c_str());
            env->CallStaticVoidMethod(cls, mid, act, jjs);
            env->DeleteLocalRef(jjs);
        }
        clearException(env);
    }
    if (cls) env->DeleteLocalRef(cls);
    if (act) env->DeleteLocalRef(act);
    detachEnv(didAttach);
}

void JNICALL nativeOnJsMessage(JNIEnv *env, jclass clazz, jstring jmsg) {
    (void)clazz;
    if (!jmsg) {
        return;
    }
    const char *raw = env->GetStringUTFChars(jmsg, nullptr);
    if (!raw) {
        return;
    }
    std::string json(raw);
    env->ReleaseStringUTFChars(jmsg, raw);

    std::string type;
    if (!jsonExtractString(json, "type", type)) {
        return;
    }
    if (type == "execute") {
        std::string source;
        if (jsonExtractString(json, "source", source)) {
            std::function<void(const std::string &)> cb;
            {
                std::lock_guard<std::mutex> lock(gUiMutex);
                cb = gOnRunScript;
            }
            if (cb) {
                cb(source);
            }
        }
    } else if (type == "logoRect") {
        bool hidden = false;
        if (jsonExtractBool(json, "hidden", hidden) && hidden) {
            ModMenuManager::hideMenu();
        }
    } else if (type == "copyText") {
        std::string text;
        if (jsonExtractString(json, "text", text)) {
            ModMenuManager::setClipboardText(text);
        }
    } else if (type == "readClip") {
        int id = 0;
        if (jsonExtractInt(json, "id", id)) {
            std::string clip = ModMenuManager::getClipboardText();
            std::string js = "window.__aethericResolveClip(" + std::to_string(id) + "," + jsonEscape(clip) + ");";
            evalJsOnBridge(js);
        }
    } else if (type == "setting") {
        std::string key;
        bool val = false;
        if (jsonExtractString(json, "key", key) && jsonExtractBool(json, "value", val)) {
            std::lock_guard<std::mutex> lock(gUiMutex);
            if (key == "antiAfk") {
                gAntiAfk = val;
            } else if (key == "bgKeepAlive") {
                gBgKeepAlive = val;
            }
        }
    }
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
    AethericCrashReporter::sendCrashReportToWebhook(report);
}

bool ensureBridgeLoaded(JNIEnv *env, jobject act) {
    std::lock_guard<std::mutex> lock(gUiMutex);
    if (gBridgeClass) {
        return true;
    }
    jclass actClass = env->GetObjectClass(act);
    jmethodID getClMid = env->GetMethodID(actClass, "getClassLoader", "()Ljava/lang/ClassLoader;");
    jobject parentCl = getClMid ? env->CallObjectMethod(act, getClMid) : nullptr;
    clearException(env);
    env->DeleteLocalRef(actClass);
    if (!parentCl) {
        return false;
    }

    jclass bbClass = env->FindClass("java/nio/ByteBuffer");
    jmethodID allocMid = bbClass ? env->GetStaticMethodID(bbClass, "allocateDirect", "(I)Ljava/nio/ByteBuffer;") : nullptr;
    jobject bb = allocMid ? env->CallStaticObjectMethod(bbClass, allocMid, static_cast<jint>(kAethericBridgeDexLen)) : nullptr;
    clearException(env);
    if (!bb) {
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
    clearException(env);
    env->DeleteLocalRef(bb);
    env->DeleteLocalRef(bbClass);
    env->DeleteLocalRef(parentCl);
    if (!dexCl) {
        if (dexClClass) env->DeleteLocalRef(dexClClass);
        return false;
    }

    jmethodID loadClassMid = env->GetMethodID(dexClClass, "loadClass", "(Ljava/lang/String;)Ljava/lang/Class;");
    jstring clsName = env->NewStringUTF("com.aetheric.bridge.AethericBridge");
    jclass loaded = loadClassMid ? reinterpret_cast<jclass>(env->CallObjectMethod(dexCl, loadClassMid, clsName)) : nullptr;
    clearException(env);
    env->DeleteLocalRef(clsName);
    env->DeleteLocalRef(dexCl);
    env->DeleteLocalRef(dexClClass);
    if (!loaded) {
        return false;
    }

    JNINativeMethod methods[] = {
        {"nativeOnJsMessage", "(Ljava/lang/String;)V", reinterpret_cast<void *>(nativeOnJsMessage)},
        {"nativeOnSendCrash", "(Ljava/lang/String;)V", reinterpret_cast<void *>(nativeOnSendCrash)},
    };
    if (env->RegisterNatives(loaded, methods, 2) != 0) {
        clearException(env);
        env->DeleteLocalRef(loaded);
        return false;
    }
    gBridgeClass = reinterpret_cast<jclass>(env->NewGlobalRef(loaded));
    env->DeleteLocalRef(loaded);
    return gBridgeClass != nullptr;
}

std::string buildAndroidMenuHtml() {
    std::string html(reinterpret_cast<const char *>(kMenuHtml), sizeof(kMenuHtml));
    const char *shim =
        "<script>"
        "window.webkit={messageHandlers:{aetheric:{postMessage:function(p){"
        "try{window.AethericAndroid.postMessage(JSON.stringify(p));}catch(e){}"
        "}}}};"
        "</script>";
    size_t headPos = html.find("<head>");
    if (headPos != std::string::npos) {
        html.insert(headPos + 6, shim);
    } else {
        html.insert(0, shim);
    }
    return html;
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

void ModMenuManager::setup() {
    bool didAttach = false;
    JNIEnv *env = attachEnv(didAttach);
    if (!env) {
        return;
    }
    jobject act = getCurrentActivity(env);
    if (!act) {
        detachEnv(didAttach);
        return;
    }
    if (!ensureBridgeLoaded(env, act)) {
        env->DeleteLocalRef(act);
        detachEnv(didAttach);
        return;
    }
    {
        std::lock_guard<std::mutex> lock(gUiMutex);
        if (gActivity) {
            env->DeleteGlobalRef(gActivity);
        }
        gActivity = env->NewGlobalRef(act);
    }

    jclass cls = nullptr;
    {
        std::lock_guard<std::mutex> lock(gUiMutex);
        cls = reinterpret_cast<jclass>(env->NewLocalRef(gBridgeClass));
    }
    jmethodID installMid = cls ? env->GetStaticMethodID(cls, "install", "(Landroid/app/Activity;Ljava/lang/String;[B)V") : nullptr;
    if (installMid) {
        std::string html = buildAndroidMenuHtml();
        jstring jhtml = env->NewStringUTF(html.c_str());
        jbyteArray jicon = env->NewByteArray(static_cast<jsize>(kAethericIconPngLen));
        if (jicon) {
            env->SetByteArrayRegion(jicon, 0, static_cast<jsize>(kAethericIconPngLen), reinterpret_cast<const jbyte *>(kAethericIconPng));
        }
        env->CallStaticVoidMethod(cls, installMid, act, jhtml, jicon);
        clearException(env);
        if (jicon) env->DeleteLocalRef(jicon);
        if (jhtml) env->DeleteLocalRef(jhtml);
        {
            std::lock_guard<std::mutex> lock(gUiMutex);
            gBridgeInstalled = true;
        }
    }
    if (cls) env->DeleteLocalRef(cls);
    env->DeleteLocalRef(act);
    detachEnv(didAttach);

    std::vector<std::string> logsCopy;
    std::vector<std::string> rbxCopy;
    {
        std::lock_guard<std::mutex> lock(gUiMutex);
        logsCopy.swap(gPendingLogs);
        rbxCopy.swap(gPendingRobloxLogs);
    }
    for (const auto &l : logsCopy) {
        evalJsOnBridge("if(window.appendLog)window.appendLog(" + jsonEscape(l) + ");");
    }
    for (const auto &l : rbxCopy) {
        evalJsOnBridge("if(window.appendRobloxLog)window.appendRobloxLog(" + jsonEscape(l) + ");");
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

void ModMenuManager::appendLog(const std::string &line) {
    std::string formatted = formatTimestampedLine(line);
    AethericCrashReporter::recordLog(formatted);
    bool installed = false;
    {
        std::lock_guard<std::mutex> lock(gUiMutex);
        installed = gBridgeInstalled;
        if (!installed) {
            gPendingLogs.push_back(formatted);
            if (gPendingLogs.size() > 200) {
                gPendingLogs.erase(gPendingLogs.begin());
            }
        }
    }
    if (installed) {
        evalJsOnBridge("if(window.appendLog)window.appendLog(" + jsonEscape(formatted) + ");");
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
        evalJsOnBridge("if(window.appendRobloxLog)window.appendRobloxLog(" + jsonEscape(formatted) + ");");
    }
}

void ModMenuManager::showPendingCrashAlert(const std::string &report) {
    if (report.empty()) return;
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
    evalJsOnBridge("if(window.toast)window.toast(" + jsonEscape(message) + ");");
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
