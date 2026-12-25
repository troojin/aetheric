#include "network/Networking.h"

#include <android/log.h>

namespace {
JavaVM *gJavaVM = nullptr;
}

void AethericNetworking::setJavaVM(JavaVM *vm) {
    gJavaVM = vm;
}

JavaVM *AethericNetworking::javaVM() {
    return gJavaVM;
}

AethericHTTPResponse AethericNetworking::performRequest(const std::string &url,
                                                      const std::string &method,
                                                      const std::map<std::string, std::string> &headers,
                                                      const std::string &body) {
    AethericHTTPResponse resp;
    if (!gJavaVM) {
        resp.statusMessage = "JavaVM not initialized";
        return resp;
    }

    JNIEnv *env = nullptr;
    bool attached = false;
    if (gJavaVM->GetEnv(reinterpret_cast<void **>(&env), JNI_VERSION_1_6) != JNI_OK) {
        if (gJavaVM->AttachCurrentThread(&env, nullptr) != JNI_OK || !env) {
            resp.statusMessage = "AttachCurrentThread failed";
            return resp;
        }
        attached = true;
    }

    jclass urlCls = env->FindClass("java/net/URL");
    jmethodID urlCtor = env->GetMethodID(urlCls, "<init>", "(Ljava/lang/String;)V");
    jmethodID openConn = env->GetMethodID(urlCls, "openConnection", "()Ljava/net/URLConnection;");
    jstring jUrl = env->NewStringUTF(url.c_str());
    jobject urlObj = env->NewObject(urlCls, urlCtor, jUrl);
    jobject conn = urlObj ? env->CallObjectMethod(urlObj, openConn) : nullptr;
    if (env->ExceptionCheck() || !conn) {
        env->ExceptionClear();
        resp.statusMessage = "Invalid URL or openConnection failed";
        if (attached) gJavaVM->DetachCurrentThread();
        return resp;
    }

    jclass httpCls = env->FindClass("java/net/HttpURLConnection");
    jmethodID setMethod = env->GetMethodID(httpCls, "setRequestMethod", "(Ljava/lang/String;)V");
    jmethodID setConnTo = env->GetMethodID(httpCls, "setConnectTimeout", "(I)V");
    jmethodID setReadTo = env->GetMethodID(httpCls, "setReadTimeout", "(I)V");
    jmethodID setHdr = env->GetMethodID(httpCls, "setRequestProperty", "(Ljava/lang/String;Ljava/lang/String;)V");
    jmethodID setDoOut = env->GetMethodID(httpCls, "setDoOutput", "(Z)V");
    jmethodID getOut = env->GetMethodID(httpCls, "getOutputStream", "()Ljava/io/OutputStream;");
    jmethodID getCode = env->GetMethodID(httpCls, "getResponseCode", "()I");
    jmethodID getMsg = env->GetMethodID(httpCls, "getResponseMessage", "()Ljava/lang/String;");
    jmethodID getIn = env->GetMethodID(httpCls, "getInputStream", "()Ljava/io/InputStream;");
    jmethodID getErr = env->GetMethodID(httpCls, "getErrorStream", "()Ljava/io/InputStream;");
    jmethodID disconn = env->GetMethodID(httpCls, "disconnect", "()V");

    std::string upperMethod = method.empty() ? "GET" : method;
    for (char &ch : upperMethod) {
        if (ch >= 'a' && ch <= 'z') {
            ch = static_cast<char>(ch - 'a' + 'A');
        }
    }
    bool isLoopback = (url.find("://127.0.0.1") != std::string::npos ||
                       url.find("://localhost") != std::string::npos ||
                       url.find("://[::1]") != std::string::npos);
    int timeoutMs = isLoopback ? 1000 : (headers.empty() ? 20000 : 10000);
    jstring jMethod = env->NewStringUTF(upperMethod.c_str());
    env->CallVoidMethod(conn, setMethod, jMethod);
    env->CallVoidMethod(conn, setConnTo, timeoutMs);
    env->CallVoidMethod(conn, setReadTo, timeoutMs);

    for (const auto &kv : headers) {
        jstring k = env->NewStringUTF(kv.first.c_str());
        jstring v = env->NewStringUTF(kv.second.c_str());
        env->CallVoidMethod(conn, setHdr, k, v);
        env->DeleteLocalRef(k);
        env->DeleteLocalRef(v);
    }

    if (!body.empty()) {
        env->CallVoidMethod(conn, setDoOut, JNI_TRUE);
        jobject os = env->CallObjectMethod(conn, getOut);
        if (os && !env->ExceptionCheck()) {
            jbyteArray arr = env->NewByteArray(static_cast<jsize>(body.size()));
            env->SetByteArrayRegion(arr, 0, static_cast<jsize>(body.size()), reinterpret_cast<const jbyte *>(body.data()));
            jclass osCls = env->FindClass("java/io/OutputStream");
            jmethodID writeId = env->GetMethodID(osCls, "write", "([B)V");
            jmethodID closeId = env->GetMethodID(osCls, "close", "()V");
            env->CallVoidMethod(os, writeId, arr);
            env->CallVoidMethod(os, closeId);
            env->DeleteLocalRef(arr);
            env->DeleteLocalRef(osCls);
            env->DeleteLocalRef(os);
        }
    }

    jint code = env->CallIntMethod(conn, getCode);
    if (env->ExceptionCheck()) {
        env->ExceptionClear();
        resp.statusMessage = "HTTP request failed";
        env->CallVoidMethod(conn, disconn);
        if (attached) gJavaVM->DetachCurrentThread();
        return resp;
    }
    resp.statusCode = code;
    resp.success = (code >= 200 && code < 300);

    jstring jMsg = static_cast<jstring>(env->CallObjectMethod(conn, getMsg));
    if (jMsg) {
        const char *mStr = env->GetStringUTFChars(jMsg, nullptr);
        if (mStr) {
            resp.statusMessage = mStr;
            env->ReleaseStringUTFChars(jMsg, mStr);
        }
        env->DeleteLocalRef(jMsg);
    }

    jobject stream = (code >= 200 && code < 400)
        ? env->CallObjectMethod(conn, getIn)
        : env->CallObjectMethod(conn, getErr);
    if (env->ExceptionCheck()) {
        env->ExceptionClear();
        stream = nullptr;
    }
    if (stream) {
        jclass isCls = env->FindClass("java/io/InputStream");
        jmethodID readId = env->GetMethodID(isCls, "read", "([B)I");
        jmethodID closeId = env->GetMethodID(isCls, "close", "()V");
        jbyteArray buf = env->NewByteArray(8192);
        while (true) {
            jint n = env->CallIntMethod(stream, readId, buf);
            if (env->ExceptionCheck() || n <= 0) {
                env->ExceptionClear();
                break;
            }
            jbyte *ptr = env->GetByteArrayElements(buf, nullptr);
            if (ptr) {
                resp.body.append(reinterpret_cast<const char *>(ptr), static_cast<size_t>(n));
                env->ReleaseByteArrayElements(buf, ptr, JNI_ABORT);
            }
        }
        env->CallVoidMethod(stream, closeId);
        env->DeleteLocalRef(buf);
        env->DeleteLocalRef(isCls);
        env->DeleteLocalRef(stream);
    }

    env->CallVoidMethod(conn, disconn);
    env->DeleteLocalRef(httpCls);
    env->DeleteLocalRef(conn);
    env->DeleteLocalRef(urlObj);
    env->DeleteLocalRef(jUrl);
    env->DeleteLocalRef(jMethod);
    env->DeleteLocalRef(urlCls);

    if (attached) {
        gJavaVM->DetachCurrentThread();
    }
    return resp;
}
