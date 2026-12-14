#pragma once

#include <stdint.h>
#include <string>

class AethericCrashReporter {
public:
    static void install();
    static void rearm();
    static void setBreadcrumb(const char *stage);
    static void setLastExec(const std::string &source);
    static void setRobloxBase(uintptr_t base);
    static std::string consumePendingCrashReport();
};
