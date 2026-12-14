#include "runtime/env/API.h"
#include "runtime/env/Internal.h"

#include <dlfcn.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <algorithm>
#include <mutex>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>

AethericLuaAPI gEnvLua = {};
bool gEnvRegistered = false;
int gGenvRef = 0;
int gRenvRef = 0;

namespace {

struct SavedClosureSnapshot {
    int origRef = 0;
    int hookRef = 0;
    int targetRef = 0;
    uint8_t origIsC = 0;
    uint8_t origNup = 0;
    uint8_t origStack = 0;
    void *origEnv = nullptr;
    void *origDebugname = nullptr;
    void *origCont = nullptr;
    void *origF = nullptr;
    void *origProto = nullptr;
    void *origGlobalState = nullptr;
};

std::mutex gEnvStateLock;
std::unordered_map<const void *, SavedClosureSnapshot> gHookedClosures;
std::unordered_set<const void *> gExecutorClosures;
std::unordered_map<const void *, int> gNewCClosures;
std::unordered_set<lua_State *> gExecutorThreads;

void *currentRunningClosure(lua_State *L) {
    const auto *off = gEnvLua.offsets;
    if (!off || !off->luaStateCi) return nullptr;
    uint8_t *ci = *reinterpret_cast<uint8_t **>(reinterpret_cast<uint8_t *>(L) + off->luaStateCi);
    if (!ci) return nullptr;
    auto *funcTv = *reinterpret_cast<AethericTValue **>(ci + 8);
    if (!funcTv || funcTv->tt != AETHERIC_LUA_TFUNCTION) return nullptr;
    return reinterpret_cast<void *>(funcTv->value);
}

int passthroughCont(lua_State *L, int status) {
    (void)status;
    return gEnvLua.gettop ? gEnvLua.gettop(L) : 0;
}

int newcclosureCont(lua_State *L, int status) {
    (void)status;
    return gEnvLua.gettop ? gEnvLua.gettop(L) : 0;
}

int l_checkcaller(lua_State *L) {
    gEnvLua.pushboolean(L, envIsExecutorThread(L) ? 1 : 0);
    return 1;
}

int l_getgenv(lua_State *L) {
    gEnvLua.getref(L, gGenvRef);
    return 1;
}

int l_getrenv(lua_State *L) {
    gEnvLua.getref(L, gRenvRef);
    return 1;
}

int l_getreg(lua_State *L) {
    gEnvLua.pushvalue(L, AETHERIC_LUA_REGISTRYINDEX);
    return 1;
}

int l_iscclosure(lua_State *L) {
    if (gEnvLua.type(L, 1) != AETHERIC_LUA_TFUNCTION) {
        return envRaiseError(L, "expected function");
    }
    gEnvLua.pushboolean(L, gEnvLua.iscfunction(L, 1) ? 1 : 0);
    return 1;
}

int l_islclosure(lua_State *L) {
    if (gEnvLua.type(L, 1) != AETHERIC_LUA_TFUNCTION) {
        return envRaiseError(L, "expected function");
    }
    gEnvLua.pushboolean(L, gEnvLua.isLfunction(L, 1) ? 1 : 0);
    return 1;
}

int l_isexecutorclosure(lua_State *L) {
    if (gEnvLua.type(L, 1) != AETHERIC_LUA_TFUNCTION) {
        gEnvLua.pushboolean(L, 0);
        return 1;
    }
    auto *tv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, 1));
    void *cl = tv ? reinterpret_cast<void *>(tv->value) : nullptr;
    gEnvLua.pushboolean(L, envIsExecutorClosurePtr(cl) ? 1 : 0);
    return 1;
}

int newcclosureEntry(lua_State *L) {
    const auto *off = gEnvLua.offsets;
    uint8_t *cl = reinterpret_cast<uint8_t *>(currentRunningClosure(L));
    if (!cl) return envRaiseError(L, "newcclosure missing active closure");
    int targetRef = envGetNewCClosureTargetRef(cl);
    if (targetRef != 0) {
        gEnvLua.getref(L, targetRef);
    } else {
        return envRaiseError(L, "newcclosure missing target function");
    }
    gEnvLua.insert(L, 1);
    void *funcPtr = gEnvLua.toobject(L, 1);
    gEnvLua.luaD_call(L, funcPtr, AETHERIC_LUA_MULTRET, 1);
    return gEnvLua.gettop(L);
}

int l_newcclosure(lua_State *L) {
    if (gEnvLua.type(L, 1) != AETHERIC_LUA_TFUNCTION) {
        return envRaiseError(L, "expected function");
    }
    if (gEnvLua.iscfunction(L, 1)) {
        gEnvLua.pushvalue(L, 1);
        return 1;
    }
    const char *dname = "newcclosure";
    if (gEnvLua.gettop(L) >= 2 && gEnvLua.type(L, 2) == AETHERIC_LUA_TSTRING) {
        dname = gEnvLua.tolstring(L, 2, nullptr);
    }
    gEnvLua.pushvalue(L, 1);
    int targetRef = gEnvLua.ref(L, -1);
    gEnvLua.settop(L, -2);
    gEnvLua.pushvalue(L, 1);
    gEnvLua.pushcclosurek(L, newcclosureEntry, dname, 1, newcclosureCont);
    auto *tv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -1));
    if (tv && tv->tt == AETHERIC_LUA_TFUNCTION) {
        void *cl = reinterpret_cast<void *>(tv->value);
        envMarkNewCClosurePtr(cl, targetRef);
        envMarkExecutorClosure(cl);
    }
    return 1;
}

int l_loadstring(lua_State *L) {
    size_t len = 0;
    const char *src = gEnvLua.tolstring(L, 1, &len);
    if (!src) return envRaiseError(L, "expected string");
    const char *chunk = "=loadstring";
    if (gEnvLua.gettop(L) >= 2 && gEnvLua.type(L, 2) == AETHERIC_LUA_TSTRING) {
        chunk = gEnvLua.tolstring(L, 2, nullptr);
    }
    if (!gEnvLua.compile_and_load || gEnvLua.compile_and_load(L, src, len, chunk) != 0) {
        gEnvLua.pushnil(L);
        gEnvLua.pushstring(L, "compile failed");
        return 2;
    }
    if (gEnvLua.set_proto_caps) {
        gEnvLua.set_proto_caps(L, -1, &AETHERIC_FULL_CAPS);
    }
    auto *tv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -1));
    if (tv && tv->tt == AETHERIC_LUA_TFUNCTION) {
        envMarkExecutorClosure(reinterpret_cast<void *>(tv->value));
    }
    return 1;
}

int l_getrawmetatable(lua_State *L) {
    if (!gEnvLua.getmetatable(L, 1)) {
        gEnvLua.pushnil(L);
    }
    return 1;
}

int l_setrawmetatable(lua_State *L) {
    if (gEnvLua.gettop(L) < 2) return envRaiseError(L, "expected two arguments");
    int wasRo = 0;
    if (gEnvLua.type(L, 1) == AETHERIC_LUA_TTABLE && gEnvLua.getreadonly) {
        wasRo = gEnvLua.getreadonly(L, 1);
        if (wasRo && gEnvLua.setreadonly) gEnvLua.setreadonly(L, 1, 0);
    }
    gEnvLua.settop(L, 2);
    gEnvLua.setmetatable(L, 1);
    if (wasRo && gEnvLua.setreadonly) gEnvLua.setreadonly(L, 1, 1);
    gEnvLua.pushvalue(L, 1);
    return 1;
}

int l_isreadonly(lua_State *L) {
    if (gEnvLua.type(L, 1) != AETHERIC_LUA_TTABLE) return envRaiseError(L, "expected table");
    gEnvLua.pushboolean(L, gEnvLua.getreadonly(L, 1) ? 1 : 0);
    return 1;
}

int l_setreadonly(lua_State *L) {
    if (gEnvLua.type(L, 1) != AETHERIC_LUA_TTABLE) return envRaiseError(L, "expected table");
    gEnvLua.setreadonly(L, 1, gEnvLua.toboolean(L, 2) ? 1 : 0);
    return 0;
}

int l_identifyexecutor(lua_State *L) {
    gEnvLua.pushstring(L, "Aetheric");
    gEnvLua.pushstring(L, "1.0.0-android");
    return 2;
}

}

bool envHasApi(void) {
    return gEnvRegistered && gEnvLua.offsets != nullptr && gEnvLua.settop != nullptr;
}

uintptr_t envAtRva(uintptr_t rva) {
    return rva ? (static_cast<uintptr_t>(gEnvLua.slide) + rva) : 0;
}

int envSafePCall(lua_State *L, int nargs, int nresults, int errfunc) {
    if (!gEnvLua.pcall) return -1;
    return gEnvLua.pcall(L, nargs, nresults, errfunc);
}

int envRaiseError(lua_State *L, const char *msg) {
    if (gEnvLua.pushstring) gEnvLua.pushstring(L, msg ? msg : "error");
    return 0;
}

int envYieldableCall(lua_State *L, int nargs, int nresults) {
    if (!gEnvLua.luaD_call || !gEnvLua.toobject) return 0;
    int funcIdx = gEnvLua.gettop(L) - nargs;
    void *fn = gEnvLua.toobject(L, funcIdx);
    gEnvLua.luaD_call(L, fn, nresults, 1);
    return gEnvLua.gettop(L);
}

void envRegisterFunction(lua_State *L, int tableIdx, const char *name, lua_CFunction fn, lua_Continuation cont, int nup) {
    if (!L || !name || !fn || !gEnvLua.pushcclosurek || !gEnvLua.setfield) return;
    int absIdx = (tableIdx < 0 && tableIdx > -10000) ? (gEnvLua.gettop(L) + tableIdx + 1) : tableIdx;
    gEnvLua.pushcclosurek(L, fn, name, nup, cont);
    gEnvLua.setfield(L, absIdx, name);
}

void envRegisterAliases(lua_State *L, const char *const *paths, size_t count, lua_CFunction fn, lua_Continuation cont) {
    if (!L || !paths || !fn || gGenvRef == 0) return;
    int saved = gEnvLua.gettop(L);
    gEnvLua.getref(L, gGenvRef);
    int envIdx = gEnvLua.gettop(L);
    for (size_t i = 0; i < count; i++) {
        if (!paths[i]) continue;
        std::string p(paths[i]);
        size_t dot = p.find('.');
        if (dot == std::string::npos) {
            envRegisterFunction(L, envIdx, p.c_str(), fn, cont, 0);
        } else {
            std::string sub = p.substr(0, dot);
            std::string key = p.substr(dot + 1);
            envEnsureSubtable(L, envIdx, sub.c_str());
            envRegisterFunction(L, -1, key.c_str(), fn, cont, 0);
            gEnvLua.settop(L, envIdx);
        }
    }
    gEnvLua.settop(L, saved);
}

void envEnsureSubtable(lua_State *L, int rootIdx, const char *name) {
    int absIdx = (rootIdx < 0 && rootIdx > -10000) ? (gEnvLua.gettop(L) + rootIdx + 1) : rootIdx;
    gEnvLua.getfield(L, absIdx, name);
    if (gEnvLua.type(L, -1) != AETHERIC_LUA_TTABLE) {
        gEnvLua.settop(L, -2);
        gEnvLua.createtable(L, 0, 16);
        gEnvLua.pushvalue(L, -1);
        gEnvLua.setfield(L, absIdx, name);
    }
}

void envPushValueOrNil(lua_State *L, const AethericTValue *tv) {
    if (!tv || !gEnvLua.pushnil) return;
    gEnvLua.pushnil(L);
}

bool envIsExecutorThread(lua_State *L) {
    std::lock_guard<std::mutex> lock(gEnvStateLock);
    return gExecutorThreads.find(L) != gExecutorThreads.end();
}

void envMarkExecutorThread(lua_State *L) {
    if (!L) return;
    std::lock_guard<std::mutex> lock(gEnvStateLock);
    gExecutorThreads.insert(L);
}

void envMarkExecutorClosure(const void *cl) {
    if (!cl) return;
    std::lock_guard<std::mutex> lock(gEnvStateLock);
    gExecutorClosures.insert(cl);
}

bool envIsExecutorClosurePtr(const void *cl) {
    std::lock_guard<std::mutex> lock(gEnvStateLock);
    return gExecutorClosures.find(cl) != gExecutorClosures.end();
}

bool envIsNewCClosurePtr(const void *cl) {
    std::lock_guard<std::mutex> lock(gEnvStateLock);
    return gNewCClosures.find(cl) != gNewCClosures.end();
}

void envMarkNewCClosurePtr(const void *cl, int targetRef) {
    if (!cl) return;
    std::lock_guard<std::mutex> lock(gEnvStateLock);
    gNewCClosures[cl] = targetRef;
}

int envGetNewCClosureTargetRef(const void *cl) {
    std::lock_guard<std::mutex> lock(gEnvStateLock);
    auto it = gNewCClosures.find(cl);
    return it != gNewCClosures.end() ? it->second : 0;
}

void envCopyProtoCapsRecursive(void *proto, const uint64_t *capsPtr) {
    (void)proto;
    (void)capsPtr;
}

void AethericRegisterEnvAPI(lua_State *L, const AethericLuaAPI *api) {
    if (!L || !api) return;
    gEnvLua = *api;
    if (!gEnvLua.createtable || !gEnvLua.ref || !gEnvLua.pushvalue || !gEnvLua.setfield) return;

    if (gRenvRef != 0) {
        gEnvLua.unref(L, gRenvRef);
        gRenvRef = 0;
    }
    if (gGenvRef != 0) {
        gEnvLua.unref(L, gGenvRef);
        gGenvRef = 0;
    }

    gEnvLua.pushvalue(L, AETHERIC_LUA_GLOBALSINDEX);
    gRenvRef = gEnvLua.ref(L, -1);
    gEnvLua.settop(L, -2);

    gEnvLua.createtable(L, 0, 128);
    int envIdx = gEnvLua.gettop(L);

    gEnvLua.createtable(L, 0, 2);
    gEnvLua.getref(L, gRenvRef);
    gEnvLua.setfield(L, -2, "__index");
    gEnvLua.setmetatable(L, envIdx);

    gEnvLua.pushvalue(L, envIdx);
    gGenvRef = gEnvLua.ref(L, -1);
    gEnvLua.settop(L, envIdx);

    envRegisterFunction(L, envIdx, "checkcaller", l_checkcaller);
    envRegisterFunction(L, envIdx, "getgenv", l_getgenv);
    envRegisterFunction(L, envIdx, "getrenv", l_getrenv);
    envRegisterFunction(L, envIdx, "getreg", l_getreg);
    envRegisterFunction(L, envIdx, "iscclosure", l_iscclosure);
    envRegisterFunction(L, envIdx, "islclosure", l_islclosure);
    envRegisterFunction(L, envIdx, "isexecutorclosure", l_isexecutorclosure);
    envRegisterFunction(L, envIdx, "newcclosure", l_newcclosure);
    envRegisterFunction(L, envIdx, "loadstring", l_loadstring);
    envRegisterFunction(L, envIdx, "getrawmetatable", l_getrawmetatable);
    envRegisterFunction(L, envIdx, "setrawmetatable", l_setrawmetatable);
    envRegisterFunction(L, envIdx, "isreadonly", l_isreadonly);
    envRegisterFunction(L, envIdx, "setreadonly", l_setreadonly);
    envRegisterFunction(L, envIdx, "identifyexecutor", l_identifyexecutor);
    envRegisterFunction(L, envIdx, "getexecutorname", l_identifyexecutor);

    envRegisterCryptAndCodecLibs(L, envIdx);
    envRegisterFilesystemAndNetworkLibs(L, envIdx);
    envRegisterRobloxAndDrawingLibs(L, envIdx);

    gEnvLua.settop(L, 0);
    gEnvRegistered = true;
}

void AethericAttachThreadEnv(lua_State *L) {
    if (!L || !envHasApi() || gGenvRef == 0) return;
    envMarkExecutorThread(L);
    envEnsureLazyLuaHooks(L);
    int saved = gEnvLua.gettop(L);
    gEnvLua.createtable(L, 0, 16);
    int threadEnv = gEnvLua.gettop(L);
    gEnvLua.createtable(L, 0, 2);
    gEnvLua.getref(L, gGenvRef);
    gEnvLua.setfield(L, -2, "__index");
    gEnvLua.setmetatable(L, threadEnv);
    gEnvLua.replace(L, AETHERIC_LUA_GLOBALSINDEX);
    gEnvLua.settop(L, saved);
}

void AethericPumpEnvFrame(lua_State *L) {
    if (!L || !envHasApi()) return;
    envPumpNetworkingAndDrawingFrame(L);
}

void AethericPushGenv(lua_State *L) {
    if (!L || !envHasApi() || gGenvRef == 0) return;
    gEnvLua.getref(L, gGenvRef);
}

void AethericResetEnvAPI(void) {
    {
        std::lock_guard<std::mutex> lock(gEnvStateLock);
        gHookedClosures.clear();
        gExecutorClosures.clear();
        gNewCClosures.clear();
        gExecutorThreads.clear();
    }
    gGenvRef = 0;
    gRenvRef = 0;
    gEnvRegistered = false;
    envResetLibState();
    envResetRobloxAndDrawingState();
}
