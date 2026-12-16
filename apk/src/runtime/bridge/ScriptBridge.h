#pragma once

#include <stdint.h>
#include <string>

class AethericScriptBridge {
public:
    static AethericScriptBridge &shared();

    bool attach();
    void detach();
    bool isAttached();
    bool isInGameSession();
    int checkSessionHealth();
    bool executeSource(const std::string &source, std::string *errorOut = nullptr);
    std::string lastAttachDiagnostic();
    void onStep(void *job);
    uintptr_t robloxBase();

private:
    AethericScriptBridge() = default;
};
