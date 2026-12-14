#include "runtime/bridge/ScriptBridge.h"
#include "config/Offsets.h"
#include "crash/CrashReporter.h"
#include "network/Networking.h"
#include "runtime/bridge/LuaAPI.h"
#include "runtime/env/API.h"
#include "ui/MenuView.h"

#include "Luau/BytecodeBuilder.h"
#include "Luau/Compiler.h"

#include <link.h>
#include <stdint.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>
#include <mutex>
#include <regex>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

namespace {

using AethericOffsets::VersionOffsets;

static constexpr size_t kWHSJStepSlot = 9;
static constexpr size_t kVtablePrefixSlots = 2;
static constexpr size_t kVtableCopySlots = 16;

using FnWHSJStep = uint64_t (*)(void *job, const void *stats);
using FnLuaNewThread = lua_State *(*)(lua_State *L);
using FnLuaGetTop = int (*)(lua_State *L);
using FnLuaSetTop = void (*)(lua_State *L, int idx);
using FnLuaReplace = void (*)(lua_State *L, int idx);
using FnLuaToLString = const char *(*)(lua_State *L, int idx, size_t *len);
using FnLuaGetThreadData = void *(*)(lua_State *L);
using FnLuauLoad = int (*)(lua_State *L, const char *chunkname, const char *data, size_t size, int env);
using FnSetProtoCaps = void (*)(lua_State *L, int idx, const uint64_t *capsPtr);
using FnSpawnCFunction = int (*)(lua_State *L);
using FnSandboxThread = void (*)(lua_State *L);
using FnTaskSpawn = int (*)(lua_State *L);

static const uint64_t kFullCapabilities = 0xFFFFFFFFFFFFFFFFULL;

struct ResolvedAPI {
    uintptr_t base = 0;
    const VersionOffsets *off = nullptr;
    FnLuaNewThread luaNewThread = nullptr;
    FnLuaGetTop luaGetTop = nullptr;
    FnLuaSetTop luaSetTop = nullptr;
    FnLuaReplace luaReplace = nullptr;
    FnLuaToLString luaToLString = nullptr;
    FnLuaGetThreadData luaGetThreadData = nullptr;
    FnLuauLoad luauLoad = nullptr;
    const uint8_t *opcodeTable = nullptr;
    FnSetProtoCaps setProtoCaps = nullptr;
    FnSpawnCFunction spawnCFunction = nullptr;
    FnSandboxThread sandboxThread = nullptr;
    FnTaskSpawn taskSpawn = nullptr;

    bool valid() const {
        return base != 0 && off != nullptr && luaGetTop && luaSetTop;
    }
};

ResolvedAPI gAPI;
AethericLuaAPI gEnvAPI;
lua_State *gRegisteredEnvState = nullptr;
std::string gLastAttachDiag;
std::mutex gBridgeLock;
std::vector<std::string> gExecQueue;

void *gHookedJob = nullptr;
void **gOrigVtable = nullptr;
void *gCloneVtableStorage[kVtablePrefixSlots + kVtableCopySlots] = {};
FnWHSJStep gOrigStep = nullptr;
void *gScriptContext = nullptr;
lua_State *gGlobalState = nullptr;
bool gAttached = false;
bool gPendingRetryScheduled = false;
thread_local bool gInExec = false;

int findRobloxPhdr(struct dl_phdr_info *info, size_t size, void *data) {
    (void)size;
    if (info && info->dlpi_name && strstr(info->dlpi_name, "libroblox.so") != nullptr) {
        *reinterpret_cast<uintptr_t *>(data) = static_cast<uintptr_t>(info->dlpi_addr);
        return 1;
    }
    return 0;
}

bool isPlausiblePtr(uintptr_t p) {
    uintptr_t stripped = p & 0x00FFFFFFFFFFFFFFULL;
    return stripped >= 0x100000000ULL && stripped < 0x0000800000000000ULL && (stripped & 0x7ULL) == 0;
}

void populateEnvAPI(uintptr_t base, const VersionOffsets *off) {
    auto at = [base](uintptr_t rva) -> uintptr_t {
        return rva ? (base + rva) : 0;
    };
    memset(&gEnvAPI, 0, sizeof(gEnvAPI));
    gEnvAPI.slide = static_cast<intptr_t>(base);
    gEnvAPI.offsets = off;
    gEnvAPI.settop = reinterpret_cast<decltype(gEnvAPI.settop)>(at(off->luaSetTop));
    gEnvAPI.pushvalue = reinterpret_cast<decltype(gEnvAPI.pushvalue)>(at(off->luaPushValue));
    gEnvAPI.pushstring = reinterpret_cast<decltype(gEnvAPI.pushstring)>(at(off->luaPushString));
    gEnvAPI.pushinteger = reinterpret_cast<decltype(gEnvAPI.pushinteger)>(at(off->luaPushInteger));
    gEnvAPI.pushboolean = reinterpret_cast<decltype(gEnvAPI.pushboolean)>(at(off->luaPushBoolean));
    gEnvAPI.pushcclosurek = reinterpret_cast<decltype(gEnvAPI.pushcclosurek)>(at(off->luaPushCClosureK));
    gEnvAPI.setfield = reinterpret_cast<decltype(gEnvAPI.setfield)>(at(off->luaSetField));
    gEnvAPI.xmove = reinterpret_cast<decltype(gEnvAPI.xmove)>(at(off->luaXMove));
    gEnvAPI.log_message = [](const char *msg) {
        if (msg) ModMenuManager::appendLog(msg);
    };
}

bool resolveRobloxLib() {
    if (gAPI.valid()) {
        return true;
    }
    uintptr_t base = 0;
    dl_iterate_phdr(findRobloxPhdr, &base);
    if (base == 0) {
        gLastAttachDiag = "libroblox.so not loaded";
        return false;
    }
    const VersionOffsets *off = AethericOffsets::findOffsetsForVersion("2.749.1427");
    auto at = [base](uintptr_t rva) -> uintptr_t {
        return rva ? (base + rva) : 0;
    };
    gAPI.base = base;
    gAPI.off = off;
    gAPI.luaSetTop = reinterpret_cast<FnLuaSetTop>(at(off->luaSetTop));
    AethericCrashReporter::setRobloxBase(base);
    populateEnvAPI(base, off);
    return true;
}

std::string preprocessHttpLoadstrings(const std::string &source, std::string *outError) {
    if (source.empty()) {
        return source;
    }
    std::regex standaloneRx(
        "^\\s*loadstring\\s*\\(\\s*(?:game\\s*:\\s*HttpGet(?:Async)?|httpget)\\s*\\(\\s*[\"'](https?://[^\"']+)[\"']\\s*(?:,\\s*(?:true|false)\\s*)?\\)\\s*\\)\\s*(?:\\(\\s*\\))?\\s*;?\\s*$",
        std::regex_constants::icase);
    std::smatch match;
    if (std::regex_match(source, match, standaloneRx) && match.size() >= 2) {
        std::string url = match[1].str();
        ModMenuManager::appendLog("System: Fetching " + url);
        AethericHTTPResponse resp = AethericNetworking::performRequest(url, "GET", {}, "");
        if (!resp.success || resp.body.empty()) {
            if (outError) {
                *outError = "HTTP fetch failed (status " + std::to_string(resp.statusCode) + ")";
            }
            return "";
        }
        ModMenuManager::appendLog("System: Loaded " + std::to_string(resp.body.size()) + " bytes from URL");
        return resp.body;
    }
    return source;
}

void ensureEnvRegistered(lua_State *baseState, void *sc) {
    if (!baseState || !gAPI.valid()) return;
    if (gRegisteredEnvState == baseState) return;
    if (gRegisteredEnvState != nullptr) {
        AethericResetEnvAPI();
    }
    gEnvAPI.base_state = baseState;
    gEnvAPI.script_context = sc;
    AethericRegisterEnvAPI(baseState, &gEnvAPI);
    gRegisteredEnvState = baseState;
    ModMenuManager::appendLog("Executor environment ready");
}

void detachLocked(bool clearQueue) {
    if (gHookedJob && gOrigVtable) {
        void ***vtSlot = reinterpret_cast<void ***>(gHookedJob);
        if (*vtSlot == &gCloneVtableStorage[kVtablePrefixSlots]) {
            *vtSlot = gOrigVtable;
        }
    }
    gHookedJob = nullptr;
    gOrigVtable = nullptr;
    gOrigStep = nullptr;
    gScriptContext = nullptr;
    gGlobalState = nullptr;
    gAttached = false;
    if (gRegisteredEnvState != nullptr) {
        AethericResetEnvAPI();
        gRegisteredEnvState = nullptr;
    }
    if (clearQueue) {
        gExecQueue.clear();
    }
}

uint64_t hook_whsj_step(void *job, const void *stats) {
    FnWHSJStep orig = gOrigStep;
    uint64_t res = orig ? orig(job, stats) : 0;
    if (gInExec) return res;
    gInExec = true;
    AethericPumpEnvFrame(gGlobalState);
    gInExec = false;
    return res;
}

}

AethericScriptBridge &AethericScriptBridge::shared() {
    static AethericScriptBridge inst;
    return inst;
}

bool AethericScriptBridge::attach() {
    std::lock_guard<std::mutex> lock(gBridgeLock);
    return resolveRobloxLib();
}

void AethericScriptBridge::detach() {
    std::lock_guard<std::mutex> lock(gBridgeLock);
    detachLocked(true);
    gPendingRetryScheduled = false;
}

bool AethericScriptBridge::isAttached() {
    std::lock_guard<std::mutex> lock(gBridgeLock);
    return gAttached;
}

bool AethericScriptBridge::isInGameSession() {
    std::lock_guard<std::mutex> lock(gBridgeLock);
    return resolveRobloxLib();
}

int AethericScriptBridge::checkSessionHealth() {
    std::lock_guard<std::mutex> lock(gBridgeLock);
    if (!resolveRobloxLib()) return 0;
    return gAttached ? 1 : 0;
}

bool AethericScriptBridge::executeSource(const std::string &source, std::string *errorOut) {
    if (source.empty()) {
        if (errorOut) *errorOut = "Empty script source";
        return false;
    }
    {
        std::lock_guard<std::mutex> lock(gBridgeLock);
        if (!resolveRobloxLib()) {
            if (errorOut) *errorOut = "Luau VM not ready yet";
            return false;
        }
    }
    std::string srcCopy = source;
    std::thread([srcCopy]() {
        std::string fetchErr;
        std::string resolved = preprocessHttpLoadstrings(srcCopy, &fetchErr);
        if (resolved.empty()) {
            ModMenuManager::appendLog("Error: " + (fetchErr.empty() ? std::string("HTTP fetch failed") : fetchErr));
            return;
        }
        std::lock_guard<std::mutex> lock(gBridgeLock);
        gExecQueue.push_back(resolved);
    }).detach();
    return true;
}

std::string AethericScriptBridge::lastAttachDiagnostic() {
    std::lock_guard<std::mutex> lock(gBridgeLock);
    return gLastAttachDiag;
}
