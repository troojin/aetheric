#pragma once

#include <jni.h>
#include <functional>
#include <string>

class ModMenuManager {
public:
    static void setJavaVM(JavaVM *vm);
    static void setup();
    static void showMenu();
    static void hideMenu();
    static void toggleMenu();
    static void unloadMenu();
    static void appendLog(const std::string &line);
    static void showToast(const std::string &message);
    static void setOnRunScript(std::function<void(const std::string &)> handler);
    static std::string getClipboardText();
    static void setClipboardText(const std::string &text);
    static bool isAntiAfkEnabled();
    static bool isBgKeepAliveEnabled();
};
