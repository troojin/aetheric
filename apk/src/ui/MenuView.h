#pragma once

#include <jni.h>
#include <functional>
#include <string>

class ModMenuManager {
public:
    static void setJavaVM(JavaVM *vm);
    static void installEarlyGuards();
    static void setup();
    static void showMenu();
    static void hideMenu();
    static void toggleMenu();
    static void unloadMenu();
    static void setOverlayVisible(bool visible);
    static void appendLog(const std::string &line);
    static void appendLog(const std::string &summary, const std::string &fullDetail);
    static void appendRobloxLog(const std::string &line);
    static void showPendingCrashAlert(const std::string &report);
    static void showToast(const std::string &message);
    static void setOnRunScript(std::function<void(const std::string &)> handler);
    static std::string getClipboardText();
    static void setClipboardText(const std::string &text);
    static bool isAntiAfkEnabled();
    static bool isBgKeepAliveEnabled();
};
