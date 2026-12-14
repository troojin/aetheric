#pragma once

#include <jni.h>
#include <functional>
#include <map>
#include <string>

struct AethericHTTPResponse {
    bool success = false;
    long statusCode = 0;
    std::string statusMessage;
    std::map<std::string, std::string> headers;
    std::string body;
};

class AethericNetworking {
public:
    static void setJavaVM(JavaVM *vm);
    static JavaVM *javaVM();
    static AethericHTTPResponse performRequest(const std::string &url,
                                               const std::string &method,
                                               const std::map<std::string, std::string> &headers,
                                               const std::string &body);
};
