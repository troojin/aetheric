#pragma once

#include <stdint.h>
#include <string>

namespace AethericCrashReporter {

void install();
void ensureSignalHandlers();
void setStorageDir(const std::string &workspaceDir);
void setInForeground(bool fg);
void rearm();
void setBreadcrumb(const char *stage);
void setLastExec(const std::string &source);
void setRobloxBase(uintptr_t base);
void recordLog(const std::string &line);
void noteWhsjPump();
void noteMainHeartbeat();
void setInSession(bool active);
void setRobloxAccount(const std::string &username, const std::string &displayName, int64_t userId);
void setDiscordAccount(const std::string &username, const std::string &displayName, const std::string &userId, const std::string &avatarUrl);
void recordExternalCrash(const std::string &report);
std::string consumePendingCrashReport();
std::string consumeLastFreeze();
bool sendCrashReportToWebhook(const std::string &reportText, std::string *errorOut = nullptr);
void autoSendCrashReport(const std::string &report);
void flushUnsentReports();
void reportExecError(const std::string &kind, const std::string &message);

}
