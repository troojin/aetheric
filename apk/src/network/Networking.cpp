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

static bool equalsIgnoreCase(const std::string &a, const char *b) {
    size_t i = 0;
    for (; i < a.size() && b[i]; i++) {
        char ca = (a[i] >= 'A' && a[i] <= 'Z') ? static_cast<char>(a[i] - 'A' + 'a') : a[i];
        char cb = (b[i] >= 'A' && b[i] <= 'Z') ? static_cast<char>(b[i] - 'A' + 'a') : b[i];
        if (ca != cb) return false;
    }
    return i == a.size() && b[i] == '\0';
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
    jmethodID urlRelCtor = env->GetMethodID(urlCls, "<init>", "(Ljava/net/URL;Ljava/lang/String;)V");
    jmethodID urlToString = env->GetMethodID(urlCls, "toString", "()Ljava/lang/String;");
    jmethodID openConn = env->GetMethodID(urlCls, "openConnection", "()Ljava/net/URLConnection;");

    jclass httpCls = env->FindClass("java/net/HttpURLConnection");
    jmethodID setFollow = env->GetMethodID(httpCls, "setInstanceFollowRedirects", "(Z)V");
    jmethodID setMethod = env->GetMethodID(httpCls, "setRequestMethod", "(Ljava/lang/String;)V");
    jmethodID setConnTo = env->GetMethodID(httpCls, "setConnectTimeout", "(I)V");
    jmethodID setReadTo = env->GetMethodID(httpCls, "setReadTimeout", "(I)V");
    jmethodID setHdr = env->GetMethodID(httpCls, "setRequestProperty", "(Ljava/lang/String;Ljava/lang/String;)V");
    jmethodID setDoOut = env->GetMethodID(httpCls, "setDoOutput", "(Z)V");
    jmethodID getOut = env->GetMethodID(httpCls, "getOutputStream", "()Ljava/io/OutputStream;");
    jmethodID getCode = env->GetMethodID(httpCls, "getResponseCode", "()I");
    jmethodID getMsg = env->GetMethodID(httpCls, "getResponseMessage", "()Ljava/lang/String;");
    jmethodID getHdrField = env->GetMethodID(httpCls, "getHeaderField", "(Ljava/lang/String;)Ljava/lang/String;");
    jmethodID getHdrFields = env->GetMethodID(httpCls, "getHeaderFields", "()Ljava/util/Map;");
    jmethodID getIn = env->GetMethodID(httpCls, "getInputStream", "()Ljava/io/InputStream;");
    jmethodID getErr = env->GetMethodID(httpCls, "getErrorStream", "()Ljava/io/InputStream;");
    jmethodID disconn = env->GetMethodID(httpCls, "disconnect", "()V");

    std::string curUrl = url;
    std::string upperMethod = method.empty() ? "GET" : method;
    for (char &ch : upperMethod) {
        if (ch >= 'a' && ch <= 'z') {
            ch = static_cast<char>(ch - 'a' + 'A');
        }
    }
    std::string curBody = body;

    jobject finalConn = nullptr;
    jobject finalUrlObj = nullptr;
    jint finalCode = 0;

    for (int hop = 0; hop < 8; hop++) {
        jstring jUrl = env->NewStringUTF(curUrl.c_str());
        jobject urlObj = env->NewObject(urlCls, urlCtor, jUrl);
        env->DeleteLocalRef(jUrl);
        jobject conn = urlObj ? env->CallObjectMethod(urlObj, openConn) : nullptr;
        if (env->ExceptionCheck() || !conn) {
            env->ExceptionClear();
            if (urlObj) env->DeleteLocalRef(urlObj);
            resp.statusMessage = "Invalid URL or openConnection failed";
            break;
        }

        bool isLoopback = (curUrl.find("://127.0.0.1") != std::string::npos ||
                           curUrl.find("://localhost") != std::string::npos ||
                           curUrl.find("://[::1]") != std::string::npos);
        int connTimeoutMs = isLoopback ? 1000 : 20000;
        int readTimeoutMs = isLoopback ? 1000 : 20000;

        env->CallVoidMethod(conn, setFollow, JNI_FALSE);
        jstring jMethod = env->NewStringUTF(upperMethod.c_str());
        env->CallVoidMethod(conn, setMethod, jMethod);
        env->DeleteLocalRef(jMethod);
        env->CallVoidMethod(conn, setConnTo, connTimeoutMs);
        env->CallVoidMethod(conn, setReadTo, readTimeoutMs);

        for (const auto &kv : headers) {
            if (equalsIgnoreCase(kv.first, "accept-encoding")) continue;
            jstring k = env->NewStringUTF(kv.first.c_str());
            jstring v = env->NewStringUTF(kv.second.c_str());
            env->CallVoidMethod(conn, setHdr, k, v);
            env->DeleteLocalRef(k);
            env->DeleteLocalRef(v);
        }

        if (upperMethod != "GET" && upperMethod != "HEAD" && upperMethod != "DELETE") {
            env->CallVoidMethod(conn, setDoOut, JNI_TRUE);
            jobject os = env->CallObjectMethod(conn, getOut);
            if (os && !env->ExceptionCheck()) {
                jclass osCls = env->FindClass("java/io/OutputStream");
                if (!curBody.empty()) {
                    jbyteArray arr = env->NewByteArray(static_cast<jsize>(curBody.size()));
                    env->SetByteArrayRegion(arr, 0, static_cast<jsize>(curBody.size()), reinterpret_cast<const jbyte *>(curBody.data()));
                    jmethodID writeId = env->GetMethodID(osCls, "write", "([B)V");
                    env->CallVoidMethod(os, writeId, arr);
                    env->DeleteLocalRef(arr);
                }
                jmethodID closeId = env->GetMethodID(osCls, "close", "()V");
                env->CallVoidMethod(os, closeId);
                env->DeleteLocalRef(osCls);
                env->DeleteLocalRef(os);
            } else if (env->ExceptionCheck()) {
                env->ExceptionClear();
            }
        }

        jint code = env->CallIntMethod(conn, getCode);
        if (env->ExceptionCheck()) {
            env->ExceptionClear();
            resp.statusMessage = "HTTP request failed";
            env->CallVoidMethod(conn, disconn);
            env->DeleteLocalRef(conn);
            env->DeleteLocalRef(urlObj);
            break;
        }

        if (code == 301 || code == 302 || code == 303 || code == 307 || code == 308) {
            jstring jLocKey = env->NewStringUTF("Location");
            jstring jLoc = static_cast<jstring>(env->CallObjectMethod(conn, getHdrField, jLocKey));
            env->DeleteLocalRef(jLocKey);
            if (jLoc) {
                jobject nextUrlObj = env->NewObject(urlCls, urlRelCtor, urlObj, jLoc);
                env->DeleteLocalRef(jLoc);
                if (!env->ExceptionCheck() && nextUrlObj) {
                    jstring jNext = static_cast<jstring>(env->CallObjectMethod(nextUrlObj, urlToString));
                    const char *nextStr = jNext ? env->GetStringUTFChars(jNext, nullptr) : nullptr;
                    if (nextStr) {
                        curUrl = nextStr;
                        env->ReleaseStringUTFChars(jNext, nextStr);
                    }
                    if (jNext) env->DeleteLocalRef(jNext);
                    env->DeleteLocalRef(nextUrlObj);
                    env->CallVoidMethod(conn, disconn);
                    env->DeleteLocalRef(conn);
                    env->DeleteLocalRef(urlObj);
                    if (code == 301 || code == 302 || code == 303) {
                        if (upperMethod != "GET" && upperMethod != "HEAD") {
                            upperMethod = "GET";
                            curBody.clear();
                        }
                    }
                    continue;
                }
                env->ExceptionClear();
                if (nextUrlObj) env->DeleteLocalRef(nextUrlObj);
            }
        }

        finalConn = conn;
        finalUrlObj = urlObj;
        finalCode = code;
        break;
    }

    if (finalConn) {
        resp.statusCode = finalCode;
        resp.success = (finalCode >= 200 && finalCode < 300);

        jstring jMsg = static_cast<jstring>(env->CallObjectMethod(finalConn, getMsg));
        if (jMsg) {
            const char *mStr = env->GetStringUTFChars(jMsg, nullptr);
            if (mStr) {
                resp.statusMessage = mStr;
                env->ReleaseStringUTFChars(jMsg, mStr);
            }
            env->DeleteLocalRef(jMsg);
        }

        jobject hdrMap = env->CallObjectMethod(finalConn, getHdrFields);
        if (hdrMap && !env->ExceptionCheck()) {
            jclass mapCls = env->FindClass("java/util/Map");
            jclass setCls = env->FindClass("java/util/Set");
            jclass iterCls = env->FindClass("java/util/Iterator");
            jclass entryCls = env->FindClass("java/util/Map$Entry");
            jclass listCls = env->FindClass("java/util/List");
            jmethodID entrySetId = env->GetMethodID(mapCls, "entrySet", "()Ljava/util/Set;");
            jmethodID iterId = env->GetMethodID(setCls, "iterator", "()Ljava/util/Iterator;");
            jmethodID hasNextId = env->GetMethodID(iterCls, "hasNext", "()Z");
            jmethodID nextId = env->GetMethodID(iterCls, "next", "()Ljava/lang/Object;");
            jmethodID getKeyId = env->GetMethodID(entryCls, "getKey", "()Ljava/lang/Object;");
            jmethodID getValId = env->GetMethodID(entryCls, "getValue", "()Ljava/lang/Object;");
            jmethodID listSizeId = env->GetMethodID(listCls, "size", "()I");
            jmethodID listGetId = env->GetMethodID(listCls, "get", "(I)Ljava/lang/Object;");
            jobject entries = env->CallObjectMethod(hdrMap, entrySetId);
            jobject it = entries ? env->CallObjectMethod(entries, iterId) : nullptr;
            while (it && env->CallBooleanMethod(it, hasNextId)) {
                jobject entry = env->CallObjectMethod(it, nextId);
                jstring jk = static_cast<jstring>(env->CallObjectMethod(entry, getKeyId));
                jobject jvList = env->CallObjectMethod(entry, getValId);
                if (jk && jvList) {
                    const char *ks = env->GetStringUTFChars(jk, nullptr);
                    std::string key = ks ? ks : "";
                    if (ks) env->ReleaseStringUTFChars(jk, ks);
                    jint sz = env->CallIntMethod(jvList, listSizeId);
                    std::string val;
                    for (jint i = 0; i < sz; i++) {
                        jstring jv = static_cast<jstring>(env->CallObjectMethod(jvList, listGetId, i));
                        if (jv) {
                            const char *vs = env->GetStringUTFChars(jv, nullptr);
                            if (vs) {
                                if (!val.empty()) val += ", ";
                                val += vs;
                                env->ReleaseStringUTFChars(jv, vs);
                            }
                            env->DeleteLocalRef(jv);
                        }
                    }
                    if (!key.empty()) resp.headers[key] = val;
                }
                if (jk) env->DeleteLocalRef(jk);
                if (jvList) env->DeleteLocalRef(jvList);
                env->DeleteLocalRef(entry);
            }
            if (it) env->DeleteLocalRef(it);
            if (entries) env->DeleteLocalRef(entries);
            env->DeleteLocalRef(listCls);
            env->DeleteLocalRef(entryCls);
            env->DeleteLocalRef(iterCls);
            env->DeleteLocalRef(setCls);
            env->DeleteLocalRef(mapCls);
            env->DeleteLocalRef(hdrMap);
        } else if (env->ExceptionCheck()) {
            env->ExceptionClear();
        }

        jstring jCeKey = env->NewStringUTF("Content-Encoding");
        jstring jCeVal = static_cast<jstring>(env->CallObjectMethod(finalConn, getHdrField, jCeKey));
        env->DeleteLocalRef(jCeKey);
        bool isGzip = false;
        bool isDeflate = false;
        if (jCeVal) {
            const char *ceStr = env->GetStringUTFChars(jCeVal, nullptr);
            if (ceStr) {
                if (equalsIgnoreCase(ceStr, "gzip") || equalsIgnoreCase(ceStr, "x-gzip")) {
                    isGzip = true;
                } else if (equalsIgnoreCase(ceStr, "deflate") || equalsIgnoreCase(ceStr, "x-deflate")) {
                    isDeflate = true;
                }
                env->ReleaseStringUTFChars(jCeVal, ceStr);
            }
            env->DeleteLocalRef(jCeVal);
        }

        jobject stream = (finalCode >= 200 && finalCode < 400)
            ? env->CallObjectMethod(finalConn, getIn)
            : env->CallObjectMethod(finalConn, getErr);
        if (env->ExceptionCheck()) {
            env->ExceptionClear();
            stream = nullptr;
        }
        if (stream && (isGzip || isDeflate)) {
            const char *clsName = isGzip ? "java/util/zip/GZIPInputStream" : "java/util/zip/InflaterInputStream";
            jclass zCls = env->FindClass(clsName);
            jmethodID zCtor = zCls ? env->GetMethodID(zCls, "<init>", "(Ljava/io/InputStream;)V") : nullptr;
            jobject zStream = zCtor ? env->NewObject(zCls, zCtor, stream) : nullptr;
            if (!env->ExceptionCheck() && zStream) {
                env->DeleteLocalRef(stream);
                stream = zStream;
            } else {
                env->ExceptionClear();
            }
            if (zCls) env->DeleteLocalRef(zCls);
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

        env->CallVoidMethod(finalConn, disconn);
        env->DeleteLocalRef(finalConn);
        if (finalUrlObj) env->DeleteLocalRef(finalUrlObj);
    }

    env->DeleteLocalRef(httpCls);
    env->DeleteLocalRef(urlCls);

    if (attached) {
        gJavaVM->DetachCurrentThread();
    }
    return resp;
}
