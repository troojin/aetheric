#pragma once

#include <stdint.h>
#include <string>

namespace AethericCrashReporter {

void install();
void rearm();
void setBreadcrumb(const char *stage);
void setLastExec(const std::string &source);
void setRobloxBase(uintptr_t base);
void recordLog(const std::string &line);
void noteWhsjPump();
void setRobloxAccount(const std::string &username, const std::string &displayName, int64_t userId);
std::string consumePendingCrashReport();
bool sendCrashReportToWebhook(const std::string &reportText, std::string *errorOut = nullptr);

}
