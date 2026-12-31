#include <atomic>
#include "runtime/env/API.h"
#include "runtime/env/Internal.h"
#include "runtime/env/Rewrite.h"
#import "crash/CrashReporter.h"
#import "ui/MenuView.h"

#import <CommonCrypto/CommonDigest.h>
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <os/lock.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <algorithm>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>

AethericLuaAPI gEnvLua = {};
bool gEnvRegistered = false;
int gGenvRef = 0;
static int gEnvGeneration = 0;
int gRenvRef = 0;

namespace {

struct SavedClosureSnapshot {
    int origRef = 0;
    int hookRef = 0;
    int hookEnvRef = 0;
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

struct OthFrame {
    lua_State *origThread = nullptr;
    int rootRef = 0;
};

struct DebugAethericEntry {
    bool hasName = false;
    bool hasLine = false;
    bool hasSource = false;
    std::string name;
    int line = 0;
    std::string source;
};

static os_unfair_lock gEnvStateLock = OS_UNFAIR_LOCK_INIT;
static std::unordered_map<const void *, SavedClosureSnapshot> gHookedClosures;
static std::unordered_set<const void *> gExecutorClosures;
static std::unordered_map<const void *, int> gNewCClosures;
static std::unordered_map<const void *, DebugAethericEntry> gDebugAetherics;
static std::unordered_map<lua_State *, std::vector<OthFrame>> gOthStacks;
static std::unordered_map<void *, std::pair<void *, int>> gNamecallTsByGlobal;
static std::unordered_map<uintptr_t, int> gPinnedDebugStrRefs;

static void *pinDebugTString(lua_State *L, const char *s, size_t len, uintptr_t pinKey) {
    if (!L || !s) {
        return nullptr;
    }
    gEnvLua.pushlstring(L, s, len);
    auto *tv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -1));
    void *ts = (tv && tv->tt == AETHERIC_LUA_TSTRING) ? reinterpret_cast<void *>(tv->value) : nullptr;
    int newRef = gEnvLua.ref(L, -1);
    gEnvLua.settop(L, -2);
    if (newRef != 0) {
        int oldRef = 0;
        os_unfair_lock_lock(&gEnvStateLock);
        auto it = gPinnedDebugStrRefs.find(pinKey);
        if (it != gPinnedDebugStrRefs.end()) {
            oldRef = it->second;
        }
        gPinnedDebugStrRefs[pinKey] = newRef;
        os_unfair_lock_unlock(&gEnvStateLock);
        if (oldRef != 0 && oldRef != newRef) {
            gEnvLua.unref(L, oldRef);
        }
    }
    return ts;
}

static const char *readCClosureDebugName(const void *rawPtr, const AethericOffsets::VersionOffsets *off) {
    if (!rawPtr) {
        return nullptr;
    }
    const auto *bytes = reinterpret_cast<const uint8_t *>(rawPtr);
    if (off && bytes[1] == 5) {
        return reinterpret_cast<const char *>(bytes + off->tstringData);
    }
    return reinterpret_cast<const char *>(rawPtr);
}
static int gHookTrampolineProtoRef = 0;
static uintptr_t gSelfImageStart = 0;
static uintptr_t gSelfImageEnd = 0;

static void initSelfImageRange(void) {
    if (gSelfImageStart != 0) {
        return;
    }
    Dl_info info = {};
    if (dladdr(reinterpret_cast<const void *>(&AethericRegisterEnvAPI), &info) && info.dli_fbase) {
        gSelfImageStart = reinterpret_cast<uintptr_t>(info.dli_fbase);
        gSelfImageEnd = gSelfImageStart + 0x2000000ULL;
    }
}

static bool isAddressInSelfImage(const void *ptr) {
    if (!ptr) {
        return false;
    }
    initSelfImageRange();
    uintptr_t addr = reinterpret_cast<uintptr_t>(ptr);
    if (gSelfImageStart == 0 || addr < gSelfImageStart || addr >= gSelfImageEnd) {
        return false;
    }
    Dl_info info = {};
    return dladdr(ptr, &info) != 0 && info.dli_fbase == reinterpret_cast<void *>(gSelfImageStart);
}

static int luaUpvalueIndex(int n) {
    return -10003 - n;
}

static void *currentRunningClosure(lua_State *L) {
    const auto *off = gEnvLua.offsets;
    uint8_t *ci = *reinterpret_cast<uint8_t **>(reinterpret_cast<uint8_t *>(L) + off->luaStateCi);
    if (!ci) {
        return nullptr;
    }
    auto *funcTv = *reinterpret_cast<AethericTValue **>(ci + off->callInfoFunc);
    if (!funcTv || funcTv->tt != AETHERIC_LUA_TFUNCTION) {
        return nullptr;
    }
    return reinterpret_cast<void *>(funcTv->value);
}

static int passthroughCont(lua_State *L, int status) {
    (void)status;
    return gEnvLua.gettop(L);
}

static int newcclosureCont(lua_State *L, int status) {
    (void)status;
    return gEnvLua.gettop(L);
}

static thread_local std::vector<lua_State *> gSyncResumeThreads;
static int gOrigCoResumeRef = 0;
static int gOrigCoCreateRef = 0;

static bool isSyncResumeThread(lua_State *L) {
    for (lua_State *t : gSyncResumeThreads) {
        if (t == L) {
            return true;
        }
    }
    return false;
}

struct SyncResumeGuard {
    bool pushed = false;
    explicit SyncResumeGuard(lua_State *co) {
        if (co) {
            gSyncResumeThreads.push_back(co);
            pushed = true;
        }
    }
    ~SyncResumeGuard() {
        if (pushed && !gSyncResumeThreads.empty()) {
            gSyncResumeThreads.pop_back();
        }
    }
};

static int l_coroutine_resume_wrap(lua_State *L) {
    int nargs = gEnvLua.gettop(L);
    if (gOrigCoResumeRef == 0) {
        return envRaiseError(L, "coroutine.resume unavailable");
    }
    lua_State *co = nullptr;
    if (nargs >= 1 && gEnvLua.type(L, 1) == AETHERIC_LUA_TTHREAD) {
        auto *tv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, 1));
        if (tv) {
            co = reinterpret_cast<lua_State *>(tv->value);
        }
    }
    SyncResumeGuard guard(co);
    gEnvLua.getref(L, gOrigCoResumeRef);
    gEnvLua.insert(L, 1);
    if (envSafePCall(L, nargs, AETHERIC_LUA_MULTRET, 0) != 0) {
        if (gEnvLua.lua_error) {
            return gEnvLua.lua_error(L);
        }
        return envRaiseError(L, "coroutine.resume failed");
    }
    return gEnvLua.gettop(L);
}

static int l_coroutine_wrap_runner(lua_State *L) {
    const auto *off = gEnvLua.offsets;
    uint8_t *cl = reinterpret_cast<uint8_t *>(currentRunningClosure(L));
    if (!cl || *reinterpret_cast<uint8_t *>(cl + off->closureNupvalues) < 1 || gOrigCoResumeRef == 0) {
        return envRaiseError(L, "coroutine wrapper missing thread");
    }
    auto *upv = reinterpret_cast<AethericTValue *>(cl + off->closureCUpvals);
    if (upv[0].tt != AETHERIC_LUA_TTHREAD || !upv[0].value) {
        return envRaiseError(L, "coroutine wrapper invalid thread");
    }
    lua_State *co = reinterpret_cast<lua_State *>(upv[0].value);
    int nargs = gEnvLua.gettop(L);
    gEnvLua.getref(L, gOrigCoResumeRef);
    gEnvLua.insert(L, 1);
    envPushValueOrNil(L, &upv[0]);
    gEnvLua.insert(L, 2);
    SyncResumeGuard guard(co);
    if (envSafePCall(L, nargs + 1, AETHERIC_LUA_MULTRET, 0) != 0) {
        if (gEnvLua.lua_error) {
            return gEnvLua.lua_error(L);
        }
        return envRaiseError(L, "coroutine wrap error");
    }
    int nres = gEnvLua.gettop(L);
    if (nres >= 1 && !gEnvLua.toboolean(L, 1)) {
        if (nres >= 2) {
            gEnvLua.pushvalue(L, 2);
        } else {
            gEnvLua.pushstring(L, "coroutine error");
        }
        if (gEnvLua.lua_error) {
            return gEnvLua.lua_error(L);
        }
        return envRaiseError(L, "coroutine error");
    }
    if (nres >= 1) {
        gEnvLua.remove(L, 1);
    }
    return gEnvLua.gettop(L);
}

static int l_coroutine_wrap_hook(lua_State *L) {
    if (gOrigCoCreateRef == 0) {
        return envRaiseError(L, "coroutine.create unavailable");
    }
    int nargs = gEnvLua.gettop(L);
    if (nargs < 1) {
        gEnvLua.pushnil(L);
        nargs = 1;
    }
    gEnvLua.getref(L, gOrigCoCreateRef);
    gEnvLua.pushvalue(L, 1);
    if (envSafePCall(L, 1, 1, 0) != 0) {
        if (gEnvLua.lua_error) {
            return gEnvLua.lua_error(L);
        }
        return envRaiseError(L, "bad argument #1 to 'wrap' (function expected)");
    }
    gEnvLua.pushcclosurek(L, l_coroutine_wrap_runner, "wrap", 1, nullptr);
    auto *tv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -1));
    if (tv && tv->tt == AETHERIC_LUA_TFUNCTION) {
        envMarkExecutorClosure(reinterpret_cast<void *>(tv->value));
    }
    return 1;
}

static int envCanAllowYield(lua_State *L) {
    const auto *off = gEnvLua.offsets;
    if (!L || !off || !gEnvLua.luaD_call || !off->callInfoStride || isSyncResumeThread(L)) {
        return 0;
    }
    uint8_t *ci = *reinterpret_cast<uint8_t **>(reinterpret_cast<uint8_t *>(L) + off->luaStateCi);
    uint8_t *baseCi = *reinterpret_cast<uint8_t **>(reinterpret_cast<uint8_t *>(L) + off->luaStateBaseCi);
    uint8_t *firstFrame = baseCi ? (baseCi + off->callInfoStride) : nullptr;
    if (!ci || !firstFrame || ci <= firstFrame) {
        return 0;
    }
    if (off->shortVersion && strncmp(off->shortVersion, "2.751.", 6) == 0) {
        uint16_t nCcalls = *reinterpret_cast<const uint16_t *>(reinterpret_cast<const uint8_t *>(L) + 0x58);
        uint16_t baseCcalls = *reinterpret_cast<const uint16_t *>(reinterpret_cast<const uint8_t *>(L) + 0x5A);
        if (nCcalls > baseCcalls) {
            return 0;
        }
    } else if (off->shortVersion && strncmp(off->shortVersion, "2.750.", 6) == 0) {
        uint16_t nCcalls = *reinterpret_cast<const uint16_t *>(reinterpret_cast<const uint8_t *>(L) + 0x78);
        uint16_t baseCcalls = *reinterpret_cast<const uint16_t *>(reinterpret_cast<const uint8_t *>(L) + 0x7A);
        if (nCcalls > baseCcalls) {
            return 0;
        }
    }
    auto *selfFunc = *reinterpret_cast<AethericTValue **>(ci + off->callInfoFunc);
    if (selfFunc && selfFunc->tt == AETHERIC_LUA_TFUNCTION && selfFunc->value) {
        uint8_t *selfCl = reinterpret_cast<uint8_t *>(selfFunc->value);
        if (*reinterpret_cast<uint8_t *>(selfCl + off->closureIsC)) {
            if (!off->closureCont || !*reinterpret_cast<void **>(selfCl + off->closureCont)) {
                return 0;
            }
        }
    }
    int depth = 0;
    for (uint8_t *cur = ci; cur > firstFrame; cur -= off->callInfoStride) {
        if (++depth > 256) {
            return 0;
        }
        uint8_t *prev = cur - off->callInfoStride;
        auto *prevFunc = *reinterpret_cast<AethericTValue **>(prev + off->callInfoFunc);
        if (!prevFunc || prevFunc->tt != AETHERIC_LUA_TFUNCTION || !prevFunc->value) {
            return 0;
        }
        uint8_t *prevCl = reinterpret_cast<uint8_t *>(prevFunc->value);
        if (*reinterpret_cast<uint8_t *>(prevCl + off->closureIsC)) {
            if (!off->closureCont || !*reinterpret_cast<void **>(prevCl + off->closureCont)) {
                return 0;
            }
        } else {
            auto *curFunc = *reinterpret_cast<AethericTValue **>(cur + off->callInfoFunc);
            auto *prevTop = *reinterpret_cast<AethericTValue **>(prev + 0x18);
            if (curFunc && prevTop && curFunc >= prevTop) {
                return 0;
            }
        }
    }
    return 1;
}

static int newcclosureEntry(lua_State *L) {
    const auto *off = gEnvLua.offsets;
    uint8_t *cl = reinterpret_cast<uint8_t *>(currentRunningClosure(L));
    if (!cl) {
        return envRaiseError(L, "newcclosure missing active closure");
    }
    uint8_t nup = *reinterpret_cast<uint8_t *>(cl + off->closureNupvalues);
    bool pushed = false;
    if (nup >= 1) {
        auto *upv = reinterpret_cast<AethericTValue *>(cl + off->closureCUpvals);
        if (upv[0].tt == AETHERIC_LUA_TFUNCTION) {
            envPushValueOrNil(L, &upv[0]);
            pushed = true;
        }
    }
    if (!pushed) {
        int targetRef = envGetNewCClosureTargetRef(cl);
        if (targetRef != 0) {
            gEnvLua.getref(L, targetRef);
            if (gEnvLua.type(L, -1) == AETHERIC_LUA_TFUNCTION) {
                pushed = true;
            } else {
                gEnvLua.settop(L, -2);
            }
        }
    }
    if (!pushed) {
        return envRaiseError(L, "newcclosure missing target function");
    }
    gEnvLua.insert(L, 1);
    void *funcPtr = gEnvLua.toobject(L, 1);
    gEnvLua.luaD_call(L, funcPtr, AETHERIC_LUA_MULTRET, 0);
    uint8_t st = *reinterpret_cast<uint8_t *>(reinterpret_cast<uint8_t *>(L) + off->luaStateStatus);
    if (st == AETHERIC_LUA_YIELD || st == AETHERIC_LUA_BREAK || st == AETHERIC_LUA_BREAK_ALT) {
        return -1;
    }
    return gEnvLua.gettop(L);
}

static std::unordered_map<lua_State *, void *> gNcSaved;
static std::unordered_map<void *, void *> gHookOrigF;

static int hookOrigEntry(lua_State *L) {
    const auto *off = gEnvLua.offsets;
    void *cl = currentRunningClosure(L);
    void *f = nullptr;
    os_unfair_lock_lock(&gEnvStateLock);
    auto it = gHookOrigF.find(cl);
    if (it != gHookOrigF.end()) {
        f = it->second;
    }
    void **ncp = reinterpret_cast<void **>(reinterpret_cast<uint8_t *>(L) + off->luaStateNamecall);
    if (!*ncp) {
        auto sv = gNcSaved.find(L);
        if (sv != gNcSaved.end()) {
            *ncp = sv->second;
        }
    }
    os_unfair_lock_unlock(&gEnvStateLock);
    if (!f) {
        return envRaiseError(L, "hook original missing");
    }
    return reinterpret_cast<lua_CFunction>(f)(L);
}

static void wrapHookOrig(lua_State *L) {
    const auto *off = gEnvLua.offsets;
    auto *tv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -1));
    if (!tv || tv->tt != AETHERIC_LUA_TFUNCTION) {
        return;
    }
    uint8_t *cl = reinterpret_cast<uint8_t *>(tv->value);
    if (!cl[off->closureIsC]) {
        return;
    }
    void *f = *reinterpret_cast<void **>(cl + off->closureF);
    if (f == reinterpret_cast<void *>(hookOrigEntry)) {
        return;
    }
    os_unfair_lock_lock(&gEnvStateLock);
    gHookOrigF[cl] = f;
    os_unfair_lock_unlock(&gEnvStateLock);
    *reinterpret_cast<lua_CFunction *>(cl + off->closureF) = hookOrigEntry;
}

static int hookedCClosureEntry(lua_State *L) {
    const auto *off = gEnvLua.offsets;
    void *cl = currentRunningClosure(L);
    void *curGlobal = *reinterpret_cast<void **>(reinterpret_cast<uint8_t *>(L) + off->luaStateGlobal);
    int hookRef = 0;
    void *origGlobal = nullptr;
    void *origF = nullptr;
    uint8_t origIsC = 0;
    os_unfair_lock_lock(&gEnvStateLock);
    auto it = gHookedClosures.find(cl);
    if (it != gHookedClosures.end()) {
        hookRef = it->second.hookRef;
        origGlobal = it->second.origGlobalState;
        origF = it->second.origF;
        origIsC = it->second.origIsC;
    }
    os_unfair_lock_unlock(&gEnvStateLock);
    if (origGlobal && curGlobal != origGlobal && origIsC && origF) {
        return reinterpret_cast<lua_CFunction>(origF)(L);
    }
    if (hookRef == 0) {
        return envRaiseError(L, "hooked closure missing replacement");
    }
    void **ncp = reinterpret_cast<void **>(reinterpret_cast<uint8_t *>(L) + off->luaStateNamecall);
    void *nc = *ncp;
    void *prevNc = nullptr;
    if (nc) {
        os_unfair_lock_lock(&gEnvStateLock);
        prevNc = gNcSaved[L];
        gNcSaved[L] = nc;
        os_unfair_lock_unlock(&gEnvStateLock);
    }
    gEnvLua.getref(L, hookRef);
    if (gEnvLua.type(L, -1) != AETHERIC_LUA_TFUNCTION) {
        gEnvLua.settop(L, -2);
        if (nc) {
            os_unfair_lock_lock(&gEnvStateLock);
            gNcSaved[L] = prevNc;
            os_unfair_lock_unlock(&gEnvStateLock);
            *ncp = nc;
        }
        return envRaiseError(L, "hooked closure missing replacement");
    }
    gEnvLua.insert(L, 1);
    void *funcPtr = gEnvLua.toobject(L, 1);
    gEnvLua.luaD_call(L, funcPtr, AETHERIC_LUA_MULTRET, 0);
    if (nc) {
        os_unfair_lock_lock(&gEnvStateLock);
        gNcSaved[L] = prevNc;
        os_unfair_lock_unlock(&gEnvStateLock);
        *ncp = nc;
    }
    uint8_t st = *reinterpret_cast<uint8_t *>(reinterpret_cast<uint8_t *>(L) + off->luaStateStatus);
    if (st == AETHERIC_LUA_YIELD || st == AETHERIC_LUA_BREAK || st == AETHERIC_LUA_BREAK_ALT) {
        return -1;
    }
    return gEnvLua.gettop(L);
}

static void *getHookTrampolineClosure(lua_State *L) {
    if (gHookTrampolineProtoRef == 0) {
        static const char kShimSrc[] = "return function(...) return _AETHERIC_HOOK_TARGET(...) end";
        if (gEnvLua.compile_and_load(L, kShimSrc, sizeof(kShimSrc) - 1, "=AethericHookShim") != 0) {
            gEnvLua.settop(L, -2);
            return nullptr;
        }
        gEnvLua.set_proto_caps(L, -1, &AETHERIC_FULL_CAPS);
        if (envSafePCall(L, 0, 1, 0) != 0) {
            gEnvLua.settop(L, -2);
            return nullptr;
        }
        gHookTrampolineProtoRef = gEnvLua.ref(L, -1);
        gEnvLua.settop(L, -2);
    }
    gEnvLua.getref(L, gHookTrampolineProtoRef);
    AethericTValue *tv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -1));
    void *res = (tv && tv->tt == AETHERIC_LUA_TFUNCTION) ? reinterpret_cast<void *>(tv->value) : nullptr;
    gEnvLua.settop(L, -2);
    return res;
}

static void restoreClosureFromSnapshot(lua_State *L, void *targetCl, const SavedClosureSnapshot &snap) {
    const auto *off = gEnvLua.offsets;
    uint8_t *dst = reinterpret_cast<uint8_t *>(targetCl);
    gEnvLua.getref(L, snap.origRef);
    AethericTValue *origTv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -1));
    uint8_t *src = (origTv && origTv->tt == AETHERIC_LUA_TFUNCTION) ? reinterpret_cast<uint8_t *>(origTv->value) : nullptr;
    *reinterpret_cast<uint8_t *>(dst + off->closureIsC) = snap.origIsC;
    *reinterpret_cast<uint8_t *>(dst + off->closureNupvalues) = snap.origNup;
    *reinterpret_cast<uint8_t *>(dst + off->closureStacksize) = snap.origStack;
    *reinterpret_cast<void **>(dst + off->closureEnv) = snap.origEnv;
    if (snap.origIsC) {
        *reinterpret_cast<void **>(dst + off->closureDebugname) = snap.origDebugname;
        *reinterpret_cast<void **>(dst + off->closureCont) = snap.origCont;
        *reinterpret_cast<void **>(dst + off->closureF) = snap.origF;
        if (src) {
            for (uint8_t i = 0; i < snap.origNup; i++) {
                auto *dUp = reinterpret_cast<AethericTValue *>(dst + off->closureCUpvals) + i;
                auto *sUp = reinterpret_cast<AethericTValue *>(src + off->closureCUpvals) + i;
                *dUp = *sUp;
            }
        }
    } else {
        *reinterpret_cast<void **>(dst + off->closureP) = snap.origProto;
        if (src) {
            for (uint8_t i = 0; i < snap.origNup; i++) {
                auto *dUp = reinterpret_cast<AethericTValue *>(dst + off->closureLUprefs) + i;
                auto *sUp = reinterpret_cast<AethericTValue *>(src + off->closureLUprefs) + i;
                *dUp = *sUp;
            }
        }
    }
    gEnvLua.settop(L, -2);
}

static void *resolveClosureOrLevel(lua_State *L, int idx, int *outLevel = nullptr) {
    const auto *off = gEnvLua.offsets;
    int t = gEnvLua.type(L, idx);
    if (t == AETHERIC_LUA_TFUNCTION) {
        if (outLevel) {
            *outLevel = -1;
        }
        auto *tv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, idx));
        return tv ? reinterpret_cast<void *>(tv->value) : nullptr;
    }
    if (t == AETHERIC_LUA_TNUMBER) {
        int isnum = 0;
        int level = gEnvLua.tointegerx(L, idx, &isnum);
        if (!isnum || level < 0) {
            return nullptr;
        }
        uint8_t *baseCi = *reinterpret_cast<uint8_t **>(reinterpret_cast<uint8_t *>(L) + off->luaStateBaseCi);
        uint8_t *ci = *reinterpret_cast<uint8_t **>(reinterpret_cast<uint8_t *>(L) + off->luaStateCi);
        ptrdiff_t depth = (ci - baseCi) / static_cast<ptrdiff_t>(off->callInfoStride);
        if (level > depth) {
            return nullptr;
        }
        if (outLevel) {
            *outLevel = level;
        }
        uint8_t *targetCi = ci - level * static_cast<ptrdiff_t>(off->callInfoStride);
        auto *funcTv = *reinterpret_cast<AethericTValue **>(targetCi + off->callInfoFunc);
        if (!funcTv || funcTv->tt != AETHERIC_LUA_TFUNCTION) {
            return nullptr;
        }
        return reinterpret_cast<void *>(funcTv->value);
    }
    return nullptr;
}

static uint8_t *resolveCallInfoAtLevel(lua_State *L, int level) {
    const auto *off = gEnvLua.offsets;
    uint8_t *baseCi = *reinterpret_cast<uint8_t **>(reinterpret_cast<uint8_t *>(L) + off->luaStateBaseCi);
    uint8_t *ci = *reinterpret_cast<uint8_t **>(reinterpret_cast<uint8_t *>(L) + off->luaStateCi);
    if (!baseCi || !ci || level < 0) {
        return nullptr;
    }
    ptrdiff_t depth = (ci - baseCi) / static_cast<ptrdiff_t>(off->callInfoStride);
    if (level > depth) {
        return nullptr;
    }
    return ci - level * static_cast<ptrdiff_t>(off->callInfoStride);
}

static void hashProtoRecursive(CC_SHA512_CTX *ctx, const uint8_t *proto) {
    const auto *off = gEnvLua.offsets;
    if (!proto) {
        return;
    }
    uint8_t params = *reinterpret_cast<const uint8_t *>(proto + off->protoNumparams);
    uint8_t vararg = *reinterpret_cast<const uint8_t *>(proto + off->protoIsVararg);
    uint8_t nups = *reinterpret_cast<const uint8_t *>(proto + off->protoNups);
    CC_SHA384_Update(ctx, &params, 1);
    CC_SHA384_Update(ctx, &vararg, 1);
    CC_SHA384_Update(ctx, &nups, 1);

    int32_t sizecode = *reinterpret_cast<const int32_t *>(proto + off->protoSizeCode);
    const uint8_t *code = *reinterpret_cast<const uint8_t *const *>(proto + off->protoCode);
    CC_SHA384_Update(ctx, &sizecode, sizeof(sizecode));
    if (code && sizecode > 0) {
        CC_SHA384_Update(ctx, code, static_cast<CC_LONG>(sizecode) * 4);
    }

    int32_t sizek = *reinterpret_cast<const int32_t *>(proto + off->protoSizeK);
    const AethericTValue *k = *reinterpret_cast<const AethericTValue *const *>(proto + off->protoK);
    CC_SHA384_Update(ctx, &sizek, sizeof(sizek));
    if (k && sizek > 0) {
        for (int32_t i = 0; i < sizek; i++) {
            int32_t tt = k[i].tt;
            CC_SHA384_Update(ctx, &tt, sizeof(tt));
            if (tt == AETHERIC_LUA_TBOOLEAN) {
                uint32_t b = static_cast<uint32_t>(k[i].value & 1);
                CC_SHA384_Update(ctx, &b, sizeof(b));
            } else if (tt == AETHERIC_LUA_TNUMBER) {
                CC_SHA384_Update(ctx, &k[i].value, sizeof(uint64_t));
            } else if (tt == AETHERIC_LUA_TVECTOR) {
                CC_SHA384_Update(ctx, &k[i].value, 12);
            } else if (tt == AETHERIC_LUA_TSTRING) {
                const uint8_t *ts = reinterpret_cast<const uint8_t *>(k[i].value);
                if (ts) {
                    uint32_t slen = *reinterpret_cast<const uint32_t *>(ts + 0x14);
                    const char *sdata = reinterpret_cast<const char *>(ts + off->tstringData);
                    CC_SHA384_Update(ctx, &slen, sizeof(slen));
                    CC_SHA384_Update(ctx, sdata, slen);
                }
            }
        }
    }

    int32_t sizep = *reinterpret_cast<const int32_t *>(proto + off->protoSizeP);
    const uint8_t *const *subs = *reinterpret_cast<const uint8_t *const *const *>(proto + off->protoP);
    CC_SHA384_Update(ctx, &sizep, sizeof(sizep));
    if (subs && sizep > 0) {
        for (int32_t i = 0; i < sizep; i++) {
            hashProtoRecursive(ctx, subs[i]);
        }
    }
}

static int l_checkcaller(lua_State *L) {
    gEnvLua.pushboolean(L, envIsExecutorThread(L) ? 1 : 0);
    return 1;
}

static int l_isourthread(lua_State *L) {
    lua_State *target = L;
    if (gEnvLua.gettop(L) >= 1 && gEnvLua.type(L, 1) == AETHERIC_LUA_TTHREAD) {
        auto *tv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, 1));
        if (tv) {
            target = reinterpret_cast<lua_State *>(tv->value);
        }
    }
    gEnvLua.pushboolean(L, envIsExecutorThread(target) ? 1 : 0);
    return 1;
}

static int l_getcallingscript(lua_State *L) {
    if (envIsExecutorThread(L)) {
        gEnvLua.pushnil(L);
        return 1;
    }
    const auto *off = gEnvLua.offsets;
    uint8_t *extra = reinterpret_cast<uint8_t *>(gEnvLua.getthreaddata(L));
    if (!extra) {
        gEnvLua.pushnil(L);
        return 1;
    }
    void **scriptSp = reinterpret_cast<void **>(extra + off->extraScript);
    if (!scriptSp[0]) {
        gEnvLua.pushnil(L);
        return 1;
    }
    using FnPushInstance = void (*)(lua_State *, void **);
    auto pushInst = reinterpret_cast<FnPushInstance>(envAtRva(off->pushInstance));
    if (pushInst) {
        pushInst(L, scriptSp);
        return 1;
    }
    gEnvLua.pushnil(L);
    return 1;
}

static int l_iscclosure(lua_State *L) {
    if (gEnvLua.type(L, 1) != AETHERIC_LUA_TFUNCTION) {
        return envRaiseError(L, "expected function");
    }
    auto *tv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, 1));
    gEnvLua.pushboolean(L, (tv && tv->value && reinterpret_cast<uint8_t *>(tv->value)[gEnvLua.offsets->closureIsC]) ? 1 : 0);
    return 1;
}

static int l_islclosure(lua_State *L) {
    if (gEnvLua.type(L, 1) != AETHERIC_LUA_TFUNCTION) {
        return envRaiseError(L, "expected function");
    }
    auto *tv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, 1));
    gEnvLua.pushboolean(L, (tv && tv->value && !reinterpret_cast<uint8_t *>(tv->value)[gEnvLua.offsets->closureIsC]) ? 1 : 0);
    return 1;
}

static int l_isexecutorclosure(lua_State *L) {
    if (gEnvLua.type(L, 1) != AETHERIC_LUA_TFUNCTION) {
        gEnvLua.pushboolean(L, 0);
        return 1;
    }
    auto *tv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, 1));
    void *cl = tv ? reinterpret_cast<void *>(tv->value) : nullptr;
    gEnvLua.pushboolean(L, envIsExecutorClosurePtr(cl) ? 1 : 0);
    return 1;
}

static int l_isnewcclosure(lua_State *L) {
    if (gEnvLua.type(L, 1) != AETHERIC_LUA_TFUNCTION) {
        gEnvLua.pushboolean(L, 0);
        return 1;
    }
    auto *tv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, 1));
    void *cl = tv ? reinterpret_cast<void *>(tv->value) : nullptr;
    gEnvLua.pushboolean(L, envIsNewCClosurePtr(cl) ? 1 : 0);
    return 1;
}

static int cloneFunctionAtIndex(lua_State *L, int idx) {
    int absIdx = (idx < 0 && idx > -10000) ? (gEnvLua.gettop(L) + idx + 1) : idx;
    if (gEnvLua.type(L, absIdx) != AETHERIC_LUA_TFUNCTION) {
        return envRaiseError(L, "expected function");
    }
    auto *srcTv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, absIdx));
    uint8_t *srcCl = srcTv ? reinterpret_cast<uint8_t *>(srcTv->value) : nullptr;
    const auto *off = gEnvLua.offsets;
    if (srcCl && *reinterpret_cast<uint8_t *>(srcCl + off->closureIsC)) {
        uint8_t nup = *reinterpret_cast<uint8_t *>(srcCl + off->closureNupvalues);
        void *env = *reinterpret_cast<void **>(srcCl + off->closureEnv);
        lua_CFunction cf = *reinterpret_cast<lua_CFunction *>(srcCl + off->closureF);
        lua_Continuation cont = *reinterpret_cast<lua_Continuation *>(srcCl + off->closureCont);
        void *rawDname = *reinterpret_cast<void **>(srcCl + off->closureDebugname);
        if (cf == hookOrigEntry) {
            os_unfair_lock_lock(&gEnvStateLock);
            auto oit = gHookOrigF.find(srcCl);
            if (oit != gHookOrigF.end()) {
                cf = reinterpret_cast<lua_CFunction>(oit->second);
            }
            os_unfair_lock_unlock(&gEnvStateLock);
        }
        if (cf == hookedCClosureEntry) {
            os_unfair_lock_lock(&gEnvStateLock);
            auto it = gHookedClosures.find(srcCl);
            if (it != gHookedClosures.end() && it->second.origIsC && it->second.origF) {
                cf = reinterpret_cast<lua_CFunction>(it->second.origF);
                cont = reinterpret_cast<lua_Continuation>(it->second.origCont);
                rawDname = it->second.origDebugname;
            }
            os_unfair_lock_unlock(&gEnvStateLock);
        }
        const char *dnameStr = readCClosureDebugName(rawDname, off);
        for (uint8_t i = 0; i < nup; i++) {
            auto *up = reinterpret_cast<AethericTValue *>(srcCl + off->closureCUpvals) + i;
            envPushValueOrNil(L, up);
        }
        gEnvLua.pushcclosurek(L, cf, dnameStr, nup, cont);
        auto *dstTv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -1));
        if (dstTv && dstTv->tt == AETHERIC_LUA_TFUNCTION) {
            uint8_t *dstCl = reinterpret_cast<uint8_t *>(dstTv->value);
            *reinterpret_cast<void **>(dstCl + off->closureEnv) = env;
            if (envIsExecutorClosurePtr(srcCl)) {
                envMarkExecutorClosure(dstCl);
            }
            int ref = envGetNewCClosureTargetRef(srcCl);
            if (ref != 0) {
                envMarkNewCClosurePtr(dstCl, ref);
            }
        }
        return 1;
    }
    gEnvLua.clonefunction(L, absIdx);
    auto *dstTv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -1));
    if (dstTv && dstTv->tt == AETHERIC_LUA_TFUNCTION && envIsExecutorClosurePtr(srcCl)) {
        envMarkExecutorClosure(reinterpret_cast<void *>(dstTv->value));
    }
    return 1;
}

static int l_clonefunction(lua_State *L) {
    return cloneFunctionAtIndex(L, 1);
}

static int l_newcclosure(lua_State *L) {
    if (gEnvLua.type(L, 1) != AETHERIC_LUA_TFUNCTION) {
        return envRaiseError(L, "expected function");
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

static int l_newlclosure(lua_State *L) {
    if (gEnvLua.type(L, 1) != AETHERIC_LUA_TFUNCTION) {
        return envRaiseError(L, "expected function");
    }
    if (gEnvLua.isLfunction(L, 1)) {
        gEnvLua.pushvalue(L, 1);
        return 1;
    }
    static const char kNewLSrc[] = "local f = ...; return function(...) return f(...) end";
    if (gEnvLua.compile_and_load(L, kNewLSrc, sizeof(kNewLSrc) - 1, "=newlclosure") != 0) {
        return envRaiseError(L, "newlclosure compile failed");
    }
    gEnvLua.set_proto_caps(L, -1, &AETHERIC_FULL_CAPS);
    gEnvLua.pushvalue(L, 1);
    if (envSafePCall(L, 1, 1, 0) != 0) {
        const char *err = gEnvLua.tolstring(L, -1, nullptr);
        return envRaiseError(L, err ? err : "newlclosure failed");
    }
    auto *tv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -1));
    if (tv && tv->tt == AETHERIC_LUA_TFUNCTION) {
        envMarkExecutorClosure(reinterpret_cast<void *>(tv->value));
    }
    return 1;
}

static int performHookFunction(lua_State *L, int targetIdx, int hookIdx) {
    if (gEnvLua.type(L, targetIdx) != AETHERIC_LUA_TFUNCTION || gEnvLua.type(L, hookIdx) != AETHERIC_LUA_TFUNCTION) {
        return envRaiseError(L, "hookfunction expects two functions");
    }
    const auto *off = gEnvLua.offsets;
    auto *tTv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, targetIdx));
    auto *hTv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, hookIdx));
    uint8_t *tCl = reinterpret_cast<uint8_t *>(tTv->value);
    uint8_t *hCl = reinterpret_cast<uint8_t *>(hTv->value);
    if (tCl == hCl) {
        gEnvLua.pushvalue(L, targetIdx);
        return 1;
    }

    bool restoringViaOld = false;
    int hookOrigRefCheck = 0;
    os_unfair_lock_lock(&gEnvStateLock);
    auto existing = gHookedClosures.find(tCl);
    if (existing != gHookedClosures.end()) {
        restoringViaOld = true;
        hookOrigRefCheck = existing->second.origRef;
    }
    os_unfair_lock_unlock(&gEnvStateLock);
    int returnOldRef = 0;

    if (restoringViaOld && hookOrigRefCheck != 0) {
        gEnvLua.getref(L, hookOrigRefCheck);
        auto *chkTv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -1));
        bool sameAsOrig = (chkTv && reinterpret_cast<void *>(chkTv->value) == hCl);
        gEnvLua.settop(L, -2);
        if (sameAsOrig) {
            SavedClosureSnapshot snap{};
            bool erased = false;
            os_unfair_lock_lock(&gEnvStateLock);
            auto curIt = gHookedClosures.find(tCl);
            if (curIt != gHookedClosures.end()) {
                snap = curIt->second;
                gHookedClosures.erase(curIt);
                erased = true;
            }
            os_unfair_lock_unlock(&gEnvStateLock);
            if (erased) {
                restoreClosureFromSnapshot(L, tCl, snap);
                gEnvLua.getref(L, snap.origRef);
                gEnvLua.unref(L, snap.origRef);
                if (snap.hookRef) {
                    gEnvLua.unref(L, snap.hookRef);
                }
                if (snap.hookEnvRef) {
                    gEnvLua.unref(L, snap.hookEnvRef);
                }
                if (snap.targetRef) {
                    gEnvLua.unref(L, snap.targetRef);
                }
                return 1;
            }
        }
    }

    if (!restoringViaOld) {
        SavedClosureSnapshot snap;
        cloneFunctionAtIndex(L, targetIdx);
        wrapHookOrig(L);
        snap.origRef = gEnvLua.ref(L, -1);
        gEnvLua.settop(L, -2);
        snap.origIsC = *reinterpret_cast<uint8_t *>(tCl + off->closureIsC);
        snap.origNup = *reinterpret_cast<uint8_t *>(tCl + off->closureNupvalues);
        snap.origStack = *reinterpret_cast<uint8_t *>(tCl + off->closureStacksize);
        snap.origEnv = *reinterpret_cast<void **>(tCl + off->closureEnv);
        snap.origGlobalState = *reinterpret_cast<void **>(reinterpret_cast<uint8_t *>(L) + off->luaStateGlobal);
        if (snap.origIsC) {
            snap.origDebugname = *reinterpret_cast<void **>(tCl + off->closureDebugname);
            snap.origCont = *reinterpret_cast<void **>(tCl + off->closureCont);
            snap.origF = *reinterpret_cast<void **>(tCl + off->closureF);
        } else {
            snap.origProto = *reinterpret_cast<void **>(tCl + off->closureP);
        }
        gEnvLua.pushvalue(L, targetIdx);
        snap.targetRef = gEnvLua.ref(L, -1);
        gEnvLua.settop(L, -2);
        os_unfair_lock_lock(&gEnvStateLock);
        gHookedClosures[tCl] = snap;
        os_unfair_lock_unlock(&gEnvStateLock);
        returnOldRef = snap.origRef;
    } else {
        cloneFunctionAtIndex(L, targetIdx);
        wrapHookOrig(L);
        returnOldRef = gEnvLua.ref(L, -1);
        gEnvLua.settop(L, -2);
        int oldHookRef = 0;
        os_unfair_lock_lock(&gEnvStateLock);
        auto curIt = gHookedClosures.find(tCl);
        if (curIt != gHookedClosures.end() && curIt->second.hookRef) {
            oldHookRef = curIt->second.hookRef;
            curIt->second.hookRef = 0;
        }
        os_unfair_lock_unlock(&gEnvStateLock);
        if (oldHookRef) {
            gEnvLua.unref(L, oldHookRef);
        }
    }

    gEnvLua.pushvalue(L, hookIdx);
    int hookRef = gEnvLua.ref(L, -1);
    gEnvLua.settop(L, -2);
    os_unfair_lock_lock(&gEnvStateLock);
    gHookedClosures[tCl].hookRef = hookRef;
    os_unfair_lock_unlock(&gEnvStateLock);

    uint8_t targetIsC = *reinterpret_cast<uint8_t *>(tCl + off->closureIsC);
    if (targetIsC) {
        *reinterpret_cast<lua_Continuation *>(tCl + off->closureCont) = passthroughCont;
        *reinterpret_cast<lua_CFunction *>(tCl + off->closureF) = hookedCClosureEntry;
    } else {
        uint8_t tNup = *reinterpret_cast<uint8_t *>(tCl + off->closureNupvalues);
        uint8_t hIsC = *reinterpret_cast<uint8_t *>(hCl + off->closureIsC);
        uint8_t hNup = *reinterpret_cast<uint8_t *>(hCl + off->closureNupvalues);
        if (!hIsC && hNup <= tNup) {
            *reinterpret_cast<uint8_t *>(tCl + off->closureStacksize) = *reinterpret_cast<uint8_t *>(hCl + off->closureStacksize);
            *reinterpret_cast<uint8_t *>(tCl + off->closureNupvalues) = hNup;
            *reinterpret_cast<void **>(tCl + off->closureEnv) = *reinterpret_cast<void **>(hCl + off->closureEnv);
            *reinterpret_cast<void **>(tCl + off->closureP) = *reinterpret_cast<void **>(hCl + off->closureP);
            for (uint8_t i = 0; i < hNup; i++) {
                auto *dUp = reinterpret_cast<AethericTValue *>(tCl + off->closureLUprefs) + i;
                auto *sUp = reinterpret_cast<AethericTValue *>(hCl + off->closureLUprefs) + i;
                *dUp = *sUp;
            }
        } else {
            uint8_t *shim = reinterpret_cast<uint8_t *>(getHookTrampolineClosure(L));
            if (!shim) {
                return envRaiseError(L, "failed to create L-hook trampoline");
            }
            gEnvLua.createtable(L, 0, 2);
            gEnvLua.pushvalue(L, hookIdx);
            gEnvLua.rawsetfield(L, -2, "_AETHERIC_HOOK_TARGET");
            gEnvLua.createtable(L, 0, 1);
            gEnvLua.getref(L, gRenvRef ? gRenvRef : 0);
            if (gEnvLua.type(L, -1) != AETHERIC_LUA_TTABLE) {
                gEnvLua.settop(L, -2);
                gEnvLua.pushvalue(L, AETHERIC_LUA_GLOBALSINDEX);
            }
            gEnvLua.setfield(L, -2, "__index");
            gEnvLua.setmetatable(L, -2);
            auto *envTv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -1));
            void *envTbl = reinterpret_cast<void *>(envTv->value);
            *reinterpret_cast<uint8_t *>(tCl + off->closureStacksize) = *reinterpret_cast<uint8_t *>(shim + off->closureStacksize);
            *reinterpret_cast<uint8_t *>(tCl + off->closureNupvalues) = 0;
            *reinterpret_cast<void **>(tCl + off->closureEnv) = envTbl;
            *reinterpret_cast<void **>(tCl + off->closureP) = *reinterpret_cast<void **>(shim + off->closureP);
            int envRef = gEnvLua.ref(L, -1);
            gEnvLua.settop(L, -2);
            int oldEnvRef = 0;
            os_unfair_lock_lock(&gEnvStateLock);
            oldEnvRef = gHookedClosures[tCl].hookEnvRef;
            gHookedClosures[tCl].hookEnvRef = envRef;
            os_unfair_lock_unlock(&gEnvStateLock);
            if (oldEnvRef) {
                gEnvLua.unref(L, oldEnvRef);
            }
        }
    }

    gEnvLua.getref(L, returnOldRef);
    return 1;
}

static int l_hookfunction(lua_State *L) {
    return performHookFunction(L, 1, 2);
}

static int l_restorefunction(lua_State *L) {
    if (gEnvLua.type(L, 1) != AETHERIC_LUA_TFUNCTION) {
        return envRaiseError(L, "expected function");
    }
    auto *tv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, 1));
    void *tCl = tv ? reinterpret_cast<void *>(tv->value) : nullptr;
    SavedClosureSnapshot snap{};
    bool found = false;
    os_unfair_lock_lock(&gEnvStateLock);
    auto it = gHookedClosures.find(tCl);
    if (it != gHookedClosures.end()) {
        snap = it->second;
        gHookedClosures.erase(it);
        found = true;
    }
    os_unfair_lock_unlock(&gEnvStateLock);
    if (!found) {
        return 0;
    }
    restoreClosureFromSnapshot(L, tCl, snap);
    if (snap.origRef) {
        gEnvLua.unref(L, snap.origRef);
    }
    if (snap.hookRef) {
        gEnvLua.unref(L, snap.hookRef);
    }
    if (snap.targetRef) {
        gEnvLua.unref(L, snap.targetRef);
    }
    return 0;
}

static int l_isfunctionhooked(lua_State *L) {
    if (gEnvLua.type(L, 1) != AETHERIC_LUA_TFUNCTION) {
        gEnvLua.pushboolean(L, 0);
        return 1;
    }
    auto *tv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, 1));
    void *tCl = tv ? reinterpret_cast<void *>(tv->value) : nullptr;
    os_unfair_lock_lock(&gEnvStateLock);
    bool hooked = gHookedClosures.find(tCl) != gHookedClosures.end();
    os_unfair_lock_unlock(&gEnvStateLock);
    gEnvLua.pushboolean(L, hooked ? 1 : 0);
    return 1;
}

static int l_hookmetamethod(lua_State *L) {
    if (gEnvLua.gettop(L) < 3 || gEnvLua.type(L, 2) != AETHERIC_LUA_TSTRING || gEnvLua.type(L, 3) != AETHERIC_LUA_TFUNCTION) {
        return envRaiseError(L, "hookmetamethod expects (object, metamethod, hook)");
    }
    if (!gEnvLua.getmetatable(L, 1)) {
        return envRaiseError(L, "object has no metatable");
    }
    const char *mm = gEnvLua.tolstring(L, 2, nullptr);
    gEnvLua.rawgetfield(L, -1, mm);
    if (gEnvLua.type(L, -1) != AETHERIC_LUA_TFUNCTION) {
        return envRaiseError(L, "metamethod is not a function");
    }
    int origIdx = gEnvLua.gettop(L);
    int res = performHookFunction(L, origIdx, 3);
    const auto *off = gEnvLua.offsets;
    if (res >= 1 && off && off->closureDebugname && mm && strcmp(mm, "__namecall") == 0 &&
        gEnvLua.type(L, -1) == AETHERIC_LUA_TFUNCTION) {
        auto *retTv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -1));
        uint8_t *retCl = retTv ? reinterpret_cast<uint8_t *>(retTv->value) : nullptr;
        if (retCl && retCl[off->closureIsC] != 0) {
            void **dbgSlot = reinterpret_cast<void **>(retCl + off->closureDebugname);
            if (!*dbgSlot) {
                void *gPtr = *reinterpret_cast<void **>(reinterpret_cast<uint8_t *>(L) + off->luaStateGlobal);
                void *ts = nullptr;
                os_unfair_lock_lock(&gEnvStateLock);
                auto it = gNamecallTsByGlobal.find(gPtr);
                if (it != gNamecallTsByGlobal.end()) {
                    ts = it->second.first;
                }
                os_unfair_lock_unlock(&gEnvStateLock);
                if (!ts) {
                    gEnvLua.pushlstring(L, "__namecall", 10);
                    auto *strTv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -1));
                    if (strTv && strTv->tt == AETHERIC_LUA_TSTRING && strTv->value) {
                        ts = reinterpret_cast<void *>(strTv->value);
                        int ref = gEnvLua.ref(L, -1);
                        os_unfair_lock_lock(&gEnvStateLock);
                        gNamecallTsByGlobal[gPtr] = std::make_pair(ts, ref);
                        os_unfair_lock_unlock(&gEnvStateLock);
                    }
                    gEnvLua.settop(L, -2);
                }
                if (ts) {
                    *dbgSlot = ts;
                }
            }
        }
    }
    return res;
}

__attribute__((noinline)) static void logLoadstringFailure(const char *err) {
    if (err) {
        [ModMenuManager appendLog:[NSString stringWithFormat:@"Error: loadstring failed (%s)", err]];
    }
}

struct PendingCompile {
    bool done = false;
    bool ok = false;
    bool logErr = true;
    std::string chunk;
    std::string bc;
    std::string err;
};

static os_unfair_lock gCompileLock = OS_UNFAIR_LOCK_INIT;
static std::unordered_map<int, PendingCompile> gCompilePending;
static int gCompileNextId = 1;
static int gCompileWaitRef = 0;

static int l_compile_poll(lua_State *L) {
    int ok = 0;
    int id = gEnvLua.tointegerx(L, 1, &ok);
    int state = 0;
    PendingCompile job;
    os_unfair_lock_lock(&gCompileLock);
    auto it = gCompilePending.find(id);
    if (it == gCompilePending.end()) {
        state = 0;
    } else if (!it->second.done) {
        state = 1;
    } else {
        state = 2;
        job = std::move(it->second);
        gCompilePending.erase(it);
    }
    os_unfair_lock_unlock(&gCompileLock);
    if (state == 1) {
        gEnvLua.pushinteger(L, 0);
        return 1;
    }
    if (state == 0) {
        gEnvLua.pushinteger(L, 2);
        gEnvLua.pushstring(L, "compile lost");
        return 2;
    }
    if (!job.ok) {
        if (job.logErr) {
            logLoadstringFailure(job.err.c_str());
        }
        gEnvLua.pushinteger(L, 2);
        gEnvLua.pushlstring(L, job.err.data(), job.err.size());
        return 2;
    }
    if (gEnvLua.load_compiled(L, job.chunk.c_str(), job.bc.data(), job.bc.size()) != 0) {
        if (job.logErr) {
            const char *err = gEnvLua.tolstring(L, -1, nullptr);
            logLoadstringFailure(err);
        }
        gEnvLua.pushinteger(L, 2);
        gEnvLua.insert(L, -2);
        return 2;
    }
    gEnvLua.set_proto_caps(L, -1, &AETHERIC_FULL_CAPS);
    auto *tv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -1));
    if (tv && tv->tt == AETHERIC_LUA_TFUNCTION) {
        envMarkExecutorClosure(reinterpret_cast<void *>(tv->value));
    }
    gEnvLua.pushinteger(L, 1);
    gEnvLua.insert(L, -2);
    return 2;
}

static void prepareCompileWait(lua_State *L) {
    static const char kSrc[] =
        "local poll = ... "
        "local w = (task and task.wait) or wait "
        "if type(w) ~= \"function\" then return nil end "
        "return function(id) "
        "while true do "
        "local st, v = poll(id) "
        "if st == 1 then return v end "
        "if st == 2 then return nil, v end "
        "w() "
        "end "
        "end";
    int savedTop = gEnvLua.gettop(L);
    if (gEnvLua.compile_and_load(L, kSrc, sizeof(kSrc) - 1, "=compilewait") != 0) {
        gEnvLua.settop(L, savedTop);
        return;
    }
    gEnvLua.set_proto_caps(L, -1, &AETHERIC_FULL_CAPS);
    if (gRenvRef != 0 && gEnvLua.getref && gEnvLua.setfenv) {
        gEnvLua.getref(L, gRenvRef);
        if (gEnvLua.type(L, -1) == AETHERIC_LUA_TTABLE) {
            gEnvLua.setfenv(L, -2);
        } else {
            gEnvLua.settop(L, -2);
        }
    }
    gEnvLua.pushcclosurek(L, l_compile_poll, "compile_poll", 0, nullptr);
    if (gGenvRef != 0 && gEnvLua.getref) {
        gEnvLua.getref(L, gGenvRef);
        auto *gv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -1));
        auto *pv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -2));
        if (gv && gv->tt == AETHERIC_LUA_TTABLE && pv && pv->tt == AETHERIC_LUA_TFUNCTION && gEnvLua.offsets) {
            *reinterpret_cast<void **>(reinterpret_cast<uint8_t *>(pv->value) + gEnvLua.offsets->closureEnv) = reinterpret_cast<void *>(gv->value);
        }
        gEnvLua.settop(L, -2);
    }
    if (envSafePCall(L, 1, 1, 0) != 0) {
        gEnvLua.settop(L, savedTop);
        return;
    }
    auto *tv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -1));
    if (tv && tv->tt == AETHERIC_LUA_TFUNCTION) {
        envMarkExecutorClosure(reinterpret_cast<void *>(tv->value));
        gCompileWaitRef = gEnvLua.ref(L, -1);
    }
    gEnvLua.settop(L, savedTop);
}

static int startCompileJob(std::string src, std::string chunk, bool logErr) {
    int id;
    os_unfair_lock_lock(&gCompileLock);
    if (gCompilePending.size() > 128) {
        for (auto it = gCompilePending.begin(); it != gCompilePending.end();) {
            it = it->second.done ? gCompilePending.erase(it) : std::next(it);
        }
    }
    id = gCompileNextId++;
    auto &entry = gCompilePending[id];
    entry.logErr = logErr;
    entry.chunk = std::move(chunk);
    os_unfair_lock_unlock(&gCompileLock);
    auto compileFn = gEnvLua.compile_to_bc;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        struct Out { std::string bc; std::string err; } out;
        int rc = compileFn(
            src.data(), src.size(),
            [](const char *bc, size_t bcLen, void *ud) {
                reinterpret_cast<Out *>(ud)->bc.assign(bc, bcLen);
            },
            [](const char *err, size_t errLen, void *ud) {
                reinterpret_cast<Out *>(ud)->err.assign(err, errLen);
            },
            &out);
        os_unfair_lock_lock(&gCompileLock);
        auto it = gCompilePending.find(id);
        if (it != gCompilePending.end()) {
            it->second.ok = (rc == 0 && !out.bc.empty());
            it->second.bc = std::move(out.bc);
            it->second.err = std::move(out.err);
            it->second.done = true;
        }
        os_unfair_lock_unlock(&gCompileLock);
    });
    return id;
}

static int compileAndLoadYieldableImpl(lua_State *L, const char *src, size_t len, const char *chunk, bool logErr) {
    const char *safeChunk = (chunk && chunk[0]) ? chunk : "=loadstring";
    if (len >= 3 && static_cast<unsigned char>(src[0]) == 0xEF &&
        static_cast<unsigned char>(src[1]) == 0xBB && static_cast<unsigned char>(src[2]) == 0xBF) {
        src += 3;
        len -= 3;
    }
    while (len > 0 && src[len - 1] == '\0') {
        len--;
    }
    std::string rwSrc;
    if (aethRewriteGetObjects(src, len, rwSrc)) {
        src = rwSrc.data();
        len = rwSrc.size();
    }
    if (!gHttpForceSync && len > 16384 && envCanAllowYield(L) && gEnvLua.compile_to_bc && gEnvLua.load_compiled) {
        std::string srcCopy(src, len);
        std::string chunkCopy(safeChunk);
        if (gCompileWaitRef == 0) {
            prepareCompileWait(L);
        }
        if (gCompileWaitRef != 0) {
            int id = startCompileJob(std::move(srcCopy), std::move(chunkCopy), logErr);
            gEnvLua.settop(L, 0);
            gEnvLua.getref(L, gCompileWaitRef);
            gEnvLua.pushinteger(L, id);
            void *fn = gEnvLua.toobject(L, 1);
            gEnvLua.luaD_call(L, fn, AETHERIC_LUA_MULTRET, 1);
            const auto *off = gEnvLua.offsets;
            uint8_t st = *reinterpret_cast<uint8_t *>(reinterpret_cast<uint8_t *>(L) + off->luaStateStatus);
            if (st == AETHERIC_LUA_YIELD || st == AETHERIC_LUA_BREAK || st == AETHERIC_LUA_BREAK_ALT) {
                return -1;
            }
            return gEnvLua.gettop(L);
        }
    }
    if (gEnvLua.compile_and_load(L, src, len, safeChunk) != 0) {
        if (logErr) {
            const char *err = gEnvLua.tolstring(L, -1, nullptr);
            logLoadstringFailure(err);
        }
        gEnvLua.pushnil(L);
        gEnvLua.insert(L, -2);
        return 2;
    }
    [AethericCrashReporter setBreadcrumb:"ls:post_caps"];
    gEnvLua.set_proto_caps(L, -1, &AETHERIC_FULL_CAPS);
    auto *tv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -1));
    if (tv && tv->tt == AETHERIC_LUA_TFUNCTION) {
        envMarkExecutorClosure(reinterpret_cast<void *>(tv->value));
    }
    [AethericCrashReporter setBreadcrumb:"ls:ret"];
    return 1;
}

static int l_loadstring(lua_State *L) {
    [AethericCrashReporter setBreadcrumb:"lua:loadstring"];
    if (gEnvLua.type(L, 1) != AETHERIC_LUA_TSTRING) {
        envDbg(L, "loadstring-badarg", gEnvLua.type(L, 1));
        return envRaiseError(L, "expected string");
    }
    size_t len = 0;
    const char *src = gEnvLua.tolstring(L, 1, &len);
    if (!src) {
        return envRaiseError(L, "expected string");
    }
    const char *chunk = "=loadstring";
    if (gEnvLua.gettop(L) >= 2 && gEnvLua.type(L, 2) == AETHERIC_LUA_TSTRING) {
        chunk = gEnvLua.tolstring(L, 2, nullptr);
    }
    if (len > 20000) {
        [ModMenuManager appendLog:[NSString stringWithFormat:@"Debug: loadstring start len=%zu", len]];
    }
    int r = compileAndLoadYieldableImpl(L, src, len, chunk, false);
    envDbg(L, "loadstring", r);
    return r;
}

static int l_getgenv(lua_State *L) {
    gEnvLua.getref(L, gGenvRef);
    return 1;
}

static int l_getrenv(lua_State *L) {
    gEnvLua.getref(L, gRenvRef);
    return 1;
}

static int l_gettenv(lua_State *L) {
    int t = gEnvLua.type(L, 1);
    if (t == AETHERIC_LUA_TTHREAD) {
        auto *tv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, 1));
        lua_State *target = tv ? reinterpret_cast<lua_State *>(tv->value) : nullptr;
        if (target == L) {
            gEnvLua.pushvalue(L, AETHERIC_LUA_GLOBALSINDEX);
            if (gEnvLua.type(L, -1) == AETHERIC_LUA_TTABLE) {
                return 1;
            }
            gEnvLua.settop(L, -2);
        } else if (target && gEnvLua.xmove && gEnvLua.pushvalue) {
            const auto *off = gEnvLua.offsets;
            uint8_t st = *reinterpret_cast<const uint8_t *>(reinterpret_cast<const uint8_t *>(target) + off->luaStateStatus);
            if (st != 6) {
                gEnvLua.pushvalue(target, AETHERIC_LUA_GLOBALSINDEX);
                gEnvLua.xmove(target, L, 1);
                if (gEnvLua.type(L, -1) == AETHERIC_LUA_TTABLE) {
                    return 1;
                }
                gEnvLua.settop(L, -2);
            }
        }
        gEnvLua.getref(L, gRenvRef);
        return 1;
    }
    if (t == AETHERIC_LUA_TUSERDATA) {
        gEnvLua.getref(L, gGenvRef);
        if (gEnvLua.type(L, -1) == AETHERIC_LUA_TTABLE) {
            gEnvLua.getfield(L, -1, "getsenv");
            if (gEnvLua.type(L, -1) == AETHERIC_LUA_TFUNCTION) {
                gEnvLua.pushvalue(L, 1);
                if (envSafePCall(L, 1, 1, 0) == 0 && gEnvLua.type(L, -1) == AETHERIC_LUA_TTABLE) {
                    return 1;
                }
            }
        }
        gEnvLua.getref(L, gRenvRef);
        return 1;
    }
    return envRaiseError(L, "invalid argument #1 to 'gettenv' (thread or LuaSourceContainer expected)");
}

static int l_getreg(lua_State *L) {
    gEnvLua.pushvalue(L, AETHERIC_LUA_REGISTRYINDEX);
    return 1;
}

struct GcCollectCtx {
    uint8_t otherWhite;
    bool includeTables;
    std::vector<std::pair<void *, uint8_t>> items;
};

static bool gcCollectVisitor(void *context, void *page, void *gco) {
    (void)page;
    auto *ctx = reinterpret_cast<GcCollectCtx *>(context);
    uint8_t *obj = reinterpret_cast<uint8_t *>(gco);
    const bool is2751 = (gEnvLua.offsets && gEnvLua.offsets->shortVersion && strncmp(gEnvLua.offsets->shortVersion, "2.751.", 6) == 0);
    uint8_t markedOff = is2751 ? 1 : ((gEnvLua.offsets && gEnvLua.offsets->globalGcStopped) ? 2 : 0);
    if ((obj[markedOff] & ctx->otherWhite & 3) != 0) {
        return false;
    }
    uint8_t tt = obj[is2751 ? 0 : 1];
    if (tt == AETHERIC_LUA_TFUNCTION || (ctx->includeTables && tt == AETHERIC_LUA_TTABLE)) {
        ctx->items.emplace_back(obj, tt);
    }
    return false;
}

static void pushCollectedGcTable(lua_State *L, bool includeTables) {
    const auto *off = gEnvLua.offsets;
    uint8_t *gPtr = *reinterpret_cast<uint8_t **>(reinterpret_cast<uint8_t *>(L) + off->luaStateGlobal);
    uint32_t stoppedOff = (off && off->globalGcStopped) ? off->globalGcStopped : 0x59;
    uint32_t whiteOff = (off && off->globalGcStopped) ? (off->globalGcStopped + 2) : 0x58;
    uint8_t curWhite = gPtr ? gPtr[whiteOff] : 0;
    GcCollectCtx ctx{static_cast<uint8_t>((curWhite ^ 3) & 3), includeTables, {}};
    ctx.items.reserve(512);
    if (gEnvLua.visitgco) {
        gEnvLua.visitgco(L, &ctx, gcCollectVisitor);
    }
    uint8_t savedStopped = 0;
    if (gPtr) {
        savedStopped = gPtr[stoppedOff];
        gPtr[stoppedOff] = 1;
    }
    gEnvLua.createtable(L, static_cast<int>(ctx.items.size()), 0);
    int tblIdx = gEnvLua.gettop(L);
    int idx = 0;
    for (const auto &entry : ctx.items) {
        gEnvLua.pushnil(L);
        auto *tv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -1));
        tv->value = reinterpret_cast<uint64_t>(entry.first);
        tv->extra = 0;
        tv->tt = static_cast<int32_t>(entry.second);
        gEnvLua.rawseti(L, tblIdx, ++idx);
    }
    if (gPtr) {
        gPtr[stoppedOff] = savedStopped;
    }
}

static int l_getgc(lua_State *L) {
    bool includeTables = gEnvLua.gettop(L) >= 1 && gEnvLua.toboolean(L, 1) != 0;
    pushCollectedGcTable(L, includeTables);
    return 1;
}

static bool tableMatchesPairs(lua_State *L, int candIdx, int pairsTblIdx) {
    gEnvLua.pushnil(L);
    while (gEnvLua.next(L, pairsTblIdx) != 0) {
        gEnvLua.pushvalue(L, -2);
        gEnvLua.rawget(L, candIdx);
        AethericTValue *got = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -1));
        AethericTValue *want = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -2));
        bool eq = (got && want && got->tt == want->tt && got->value == want->value);
        if (eq && got->tt == AETHERIC_LUA_TSTRING) {
            size_t l1 = 0, l2 = 0;
            const char *s1 = gEnvLua.tolstring(L, -1, &l1);
            const char *s2 = gEnvLua.tolstring(L, -2, &l2);
            eq = (l1 == l2 && memcmp(s1, s2, l1) == 0);
        }
        gEnvLua.settop(L, -3);
        if (!eq) {
            gEnvLua.settop(L, -2);
            return false;
        }
    }
    return true;
}

static bool tableMatchesKeys(lua_State *L, int candIdx, int keysTblIdx) {
    gEnvLua.pushnil(L);
    while (gEnvLua.next(L, keysTblIdx) != 0) {
        gEnvLua.pushvalue(L, -1);
        gEnvLua.rawget(L, candIdx);
        bool present = gEnvLua.type(L, -1) != AETHERIC_LUA_TNIL;
        gEnvLua.settop(L, -3);
        if (!present) {
            gEnvLua.settop(L, -2);
            return false;
        }
    }
    return true;
}

static int l_filtergc(lua_State *L) {
    if (gEnvLua.gettop(L) < 2 || gEnvLua.type(L, 1) != AETHERIC_LUA_TSTRING || gEnvLua.type(L, 2) != AETHERIC_LUA_TTABLE) {
        return envRaiseError(L, "filtergc expects (filterType, options, returnOne?)");
    }
    const char *kind = gEnvLua.tolstring(L, 1, nullptr);
    bool wantTable = (strcmp(kind, "table") == 0);
    bool wantFunc = (strcmp(kind, "function") == 0);
    bool returnOne = gEnvLua.gettop(L) >= 3 && gEnvLua.toboolean(L, 3) != 0;

    pushCollectedGcTable(L, wantTable);
    int gcTbl = gEnvLua.gettop(L);
    int gcCount = static_cast<int>(gEnvLua.objlen(L, gcTbl));

    gEnvLua.createtable(L, 16, 0);
    int outTbl = gEnvLua.gettop(L);
    int outCount = 0;

    gEnvLua.getfield(L, 2, "KeyValuePairs");
    int kvpIdx = gEnvLua.type(L, -1) == AETHERIC_LUA_TTABLE ? gEnvLua.gettop(L) : 0;
    gEnvLua.getfield(L, 2, "Keys");
    int keysIdx = gEnvLua.type(L, -1) == AETHERIC_LUA_TTABLE ? gEnvLua.gettop(L) : 0;
    gEnvLua.getfield(L, 2, "Values");
    int valsIdx = gEnvLua.type(L, -1) == AETHERIC_LUA_TTABLE ? gEnvLua.gettop(L) : 0;
    gEnvLua.getfield(L, 2, "Metatable");
    int mtIdx = gEnvLua.type(L, -1) == AETHERIC_LUA_TTABLE ? gEnvLua.gettop(L) : 0;
    gEnvLua.getfield(L, 2, "Name");
    const char *wantName = gEnvLua.type(L, -1) == AETHERIC_LUA_TSTRING ? gEnvLua.tolstring(L, -1, nullptr) : nullptr;
    gEnvLua.getfield(L, 2, "IgnoreExecutor");
    bool ignoreExec = gEnvLua.type(L, -1) != AETHERIC_LUA_TNIL ? gEnvLua.toboolean(L, -1) != 0 : true;
    gEnvLua.getfield(L, 2, "Constants");
    int constsIdx = gEnvLua.type(L, -1) == AETHERIC_LUA_TTABLE ? gEnvLua.gettop(L) : 0;

    const auto *off = gEnvLua.offsets;
    for (int i = 1; i <= gcCount; i++) {
        gEnvLua.rawgeti(L, gcTbl, i);
        int candIdx = gEnvLua.gettop(L);
        int ctype = gEnvLua.type(L, candIdx);
        bool matched = false;
        if (wantTable && ctype == AETHERIC_LUA_TTABLE) {
            matched = true;
            if (kvpIdx && !tableMatchesPairs(L, candIdx, kvpIdx)) {
                matched = false;
            }
            if (matched && keysIdx && !tableMatchesKeys(L, candIdx, keysIdx)) {
                matched = false;
            }
            if (matched && valsIdx) {
                gEnvLua.pushnil(L);
                while (gEnvLua.next(L, valsIdx) != 0) {
                    bool foundVal = false;
                    AethericTValue *wantPtr = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -1));
                    AethericTValue wantCopy {};
                    bool hasWant = (wantPtr != nullptr);
                    if (hasWant) {
                        wantCopy = *wantPtr;
                    }
                    gEnvLua.pushnil(L);
                    while (gEnvLua.next(L, candIdx) != 0) {
                        AethericTValue *got = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -1));
                        if (hasWant && got && got->tt == wantCopy.tt && got->value == wantCopy.value) {
                            foundVal = true;
                            gEnvLua.settop(L, -3);
                            break;
                        }
                        gEnvLua.settop(L, -2);
                    }
                    gEnvLua.settop(L, -2);
                    if (!foundVal) {
                        matched = false;
                        gEnvLua.settop(L, -2);
                        break;
                    }
                }
            }
            if (matched && mtIdx) {
                if (gEnvLua.getmetatable(L, candIdx)) {
                    auto *mtGot = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -1));
                    auto *mtWant = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, mtIdx));
                    matched = (mtGot && mtWant && mtGot->value == mtWant->value);
                    gEnvLua.settop(L, -2);
                } else {
                    matched = false;
                }
            }
        } else if (wantFunc && ctype == AETHERIC_LUA_TFUNCTION) {
            auto *tv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, candIdx));
            uint8_t *cl = tv ? reinterpret_cast<uint8_t *>(tv->value) : nullptr;
            if (cl) {
                bool isC = *reinterpret_cast<uint8_t *>(cl + off->closureIsC) != 0;
                if (!ignoreExec || !envIsExecutorClosurePtr(cl)) {
                    matched = true;
                    if (wantName) {
                        const char *nm = nullptr;
                        if (isC) {
                            nm = readCClosureDebugName(*reinterpret_cast<void **>(cl + off->closureDebugname), off);
                        } else {
                            uint8_t *p = *reinterpret_cast<uint8_t **>(cl + off->closureP);
                            uint8_t *dn = p ? *reinterpret_cast<uint8_t **>(p + off->protoDebugname) : nullptr;
                            if (dn) {
                                nm = reinterpret_cast<const char *>(dn + off->tstringData);
                            }
                        }
                        matched = (nm && strcmp(nm, wantName) == 0);
                    }
                    if (matched && constsIdx && !isC) {
                        uint8_t *p = *reinterpret_cast<uint8_t **>(cl + off->closureP);
                        int32_t sizek = p ? *reinterpret_cast<int32_t *>(p + off->protoSizeK) : 0;
                        auto *k = p ? *reinterpret_cast<AethericTValue **>(p + off->protoK) : nullptr;
                        gEnvLua.pushnil(L);
                        while (gEnvLua.next(L, constsIdx) != 0) {
                            bool foundC = false;
                            AethericTValue *want = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -1));
                            for (int32_t ci = 0; want && ci < sizek && k; ci++) {
                                if (k[ci].tt == want->tt && k[ci].value == want->value) {
                                    foundC = true;
                                    break;
                                }
                            }
                            gEnvLua.settop(L, -2);
                            if (!foundC) {
                                matched = false;
                                gEnvLua.settop(L, -2);
                                break;
                            }
                        }
                    } else if (matched && constsIdx && isC) {
                        matched = false;
                    }
                }
            }
        }
        if (matched) {
            if (returnOne) {
                gEnvLua.pushvalue(L, candIdx);
                return 1;
            }
            gEnvLua.pushvalue(L, candIdx);
            gEnvLua.rawseti(L, outTbl, ++outCount);
        }
        gEnvLua.settop(L, -2);
    }

    if (returnOne) {
        gEnvLua.pushnil(L);
        return 1;
    }
    gEnvLua.pushvalue(L, outTbl);
    return 1;
}

static int l_getrawmetatable(lua_State *L) {
    if (!gEnvLua.getmetatable(L, 1)) {
        gEnvLua.pushnil(L);
    }
    return 1;
}

static int l_setrawmetatable(lua_State *L) {
    if (gEnvLua.gettop(L) < 2) {
        return envRaiseError(L, "expected two arguments");
    }
    int wasRo = 0;
    if (gEnvLua.type(L, 1) == AETHERIC_LUA_TTABLE) {
        wasRo = gEnvLua.getreadonly(L, 1);
        if (wasRo) {
            gEnvLua.setreadonly(L, 1, 0);
        }
    }
    gEnvLua.settop(L, 2);
    gEnvLua.setmetatable(L, 1);
    if (wasRo) {
        gEnvLua.setreadonly(L, 1, 1);
    }
    gEnvLua.pushvalue(L, 1);
    return 1;
}

static int l_isreadonly(lua_State *L) {
    if (gEnvLua.type(L, 1) != AETHERIC_LUA_TTABLE) {
        return envRaiseError(L, "expected table");
    }
    gEnvLua.pushboolean(L, gEnvLua.getreadonly(L, 1) ? 1 : 0);
    return 1;
}

static int l_setreadonly(lua_State *L) {
    if (gEnvLua.type(L, 1) != AETHERIC_LUA_TTABLE) {
        return envRaiseError(L, "expected table");
    }
    int ro = gEnvLua.toboolean(L, 2) ? 1 : 0;
    gEnvLua.setreadonly(L, 1, ro);
    return 0;
}

static int l_makereadonly(lua_State *L) {
    if (gEnvLua.type(L, 1) != AETHERIC_LUA_TTABLE) {
        return envRaiseError(L, "expected table");
    }
    gEnvLua.setreadonly(L, 1, 1);
    gEnvLua.pushvalue(L, 1);
    return 1;
}

static int l_makewritable(lua_State *L) {
    if (gEnvLua.type(L, 1) != AETHERIC_LUA_TTABLE) {
        return envRaiseError(L, "expected table");
    }
    gEnvLua.setreadonly(L, 1, 0);
    gEnvLua.pushvalue(L, 1);
    return 1;
}

static int l_getnamecallmethod(lua_State *L) {
    const auto *off = gEnvLua.offsets;
    uint8_t *ts = *reinterpret_cast<uint8_t **>(reinterpret_cast<uint8_t *>(L) + off->luaStateNamecall);
    if (!ts) {
        os_unfair_lock_lock(&gEnvStateLock);
        auto sv = gNcSaved.find(L);
        if (sv != gNcSaved.end()) {
            ts = reinterpret_cast<uint8_t *>(sv->second);
        }
        os_unfair_lock_unlock(&gEnvStateLock);
    }
    if (!ts) {
        gEnvLua.pushnil(L);
        return 1;
    }
    uint32_t slen = *reinterpret_cast<uint32_t *>(ts + 0x14);
    const char *s = reinterpret_cast<const char *>(ts + off->tstringData);
    gEnvLua.pushlstring(L, s, slen);
    return 1;
}

static int l_setnamecallmethod(lua_State *L) {
    size_t len = 0;
    const char *s = gEnvLua.tolstring(L, 1, &len);
    if (!s) {
        return envRaiseError(L, "expected string");
    }
    const auto *off = gEnvLua.offsets;
    void *ts = pinDebugTString(L, s, len, reinterpret_cast<uintptr_t>(L) ^ 2ULL);
    if (ts) {
        *reinterpret_cast<void **>(reinterpret_cast<uint8_t *>(L) + off->luaStateNamecall) = ts;
    }
    return 0;
}

static int l_getthreadidentity(lua_State *L) {
    uint32_t id = gEnvLua.get_identity ? gEnvLua.get_identity(L) : 8;
    gEnvLua.pushinteger(L, static_cast<int>(id));
    return 1;
}

static int l_setthreadidentity(lua_State *L) {
    int isnum = 0;
    int newId = gEnvLua.tointegerx(L, 1, &isnum);
    if (!isnum) {
        return envRaiseError(L, "expected number");
    }
    bool wasExec = envIsExecutorThread(L);
    if (gEnvLua.set_identity) {
        gEnvLua.set_identity(L, static_cast<uint32_t>(newId));
    }
    if (wasExec) {
        envMarkExecutorThread(L);
    }
    return 0;
}

static int l_identifyexecutor(lua_State *L) {
    gEnvLua.pushstring(L, "Aetheric");
    gEnvLua.pushstring(L, "3.00");
    return 2;
}

static int l_gethwid(lua_State *L) {
    NSString *hwid = envPersistentHWID();
    const char *cstr = hwid.UTF8String ?: "AETHERIC-HWID";
    gEnvLua.pushstring(L, cstr);
    return 1;
}

static int l_getfunctionhash(lua_State *L) {
    if (gEnvLua.type(L, 1) != AETHERIC_LUA_TFUNCTION || gEnvLua.iscfunction(L, 1)) {
        return envRaiseError(L, "getfunctionhash requires a Lua function");
    }
    const auto *off = gEnvLua.offsets;
    auto *tv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, 1));
    uint8_t *cl = tv ? reinterpret_cast<uint8_t *>(tv->value) : nullptr;
    uint8_t *proto = cl ? *reinterpret_cast<uint8_t **>(cl + off->closureP) : nullptr;
    if (!proto) {
        return envRaiseError(L, "missing function prototype");
    }
    CC_SHA512_CTX ctx;
    CC_SHA384_Init(&ctx);
    hashProtoRecursive(&ctx, proto);
    uint8_t digest[CC_SHA384_DIGEST_LENGTH];
    CC_SHA384_Final(digest, &ctx);
    std::string hex = envHashSHA384Hex(digest, sizeof(digest));
    gEnvLua.pushlstring(L, hex.data(), hex.size());
    return 1;
}

static uint8_t *resolveLuaProtoArg(lua_State *L, int idx) {
    const auto *off = gEnvLua.offsets;
    uint8_t *cl = reinterpret_cast<uint8_t *>(resolveClosureOrLevel(L, idx));
    if (!cl || *reinterpret_cast<uint8_t *>(cl + off->closureIsC)) {
        return nullptr;
    }
    return *reinterpret_cast<uint8_t **>(cl + off->closureP);
}

static void pushConstantValue(lua_State *L, AethericTValue *k) {
    int tt = k->tt;
    if (tt == AETHERIC_LUA_TNIL || tt == AETHERIC_LUA_TBOOLEAN || tt == AETHERIC_LUA_TNUMBER || tt == AETHERIC_LUA_TVECTOR || tt == AETHERIC_LUA_TSTRING) {
        envPushValueOrNil(L, k);
    } else {
        gEnvLua.pushnil(L);
    }
}

static int l_debug_getconstant(lua_State *L) {
    uint8_t *p = resolveLuaProtoArg(L, 1);
    if (!p) {
        return envRaiseError(L, "expected Lua function");
    }
    int isnum = 0;
    int idx = gEnvLua.tointegerx(L, 2, &isnum);
    const auto *off = gEnvLua.offsets;
    int32_t sizek = *reinterpret_cast<int32_t *>(p + off->protoSizeK);
    if (!isnum || idx < 1 || idx > sizek) {
        return envRaiseError(L, "constant index out of range");
    }
    auto *k = *reinterpret_cast<AethericTValue **>(p + off->protoK);
    pushConstantValue(L, &k[idx - 1]);
    return 1;
}

static int l_debug_getconstants(lua_State *L) {
    uint8_t *p = resolveLuaProtoArg(L, 1);
    if (!p) {
        return envRaiseError(L, "expected Lua function");
    }
    const auto *off = gEnvLua.offsets;
    int32_t sizek = *reinterpret_cast<int32_t *>(p + off->protoSizeK);
    auto *k = *reinterpret_cast<AethericTValue **>(p + off->protoK);
    gEnvLua.createtable(L, sizek, 0);
    int tblIdx = gEnvLua.gettop(L);
    for (int32_t i = 0; i < sizek; i++) {
        pushConstantValue(L, &k[i]);
        gEnvLua.rawseti(L, tblIdx, i + 1);
    }
    return 1;
}

static int l_debug_setconstant(lua_State *L) {
    if (gEnvLua.gettop(L) < 3) {
        return envRaiseError(L, "expected 3 arguments");
    }
    uint8_t *p = resolveLuaProtoArg(L, 1);
    if (!p) {
        return envRaiseError(L, "expected Lua function");
    }
    int isnum = 0;
    int idx = gEnvLua.tointegerx(L, 2, &isnum);
    const auto *off = gEnvLua.offsets;
    int32_t sizek = *reinterpret_cast<int32_t *>(p + off->protoSizeK);
    if (!isnum || idx < 1 || idx > sizek) {
        return envRaiseError(L, "constant index out of range");
    }
    auto *k = *reinterpret_cast<AethericTValue **>(p + off->protoK);
    auto *valTv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, 3));
    if (valTv) {
        k[idx - 1] = *valTv;
    }
    return 0;
}

struct ActiveProtoCtx {
    lua_State *L;
    void *targetProto;
    int tableIdx;
    int count;
    const AethericOffsets::VersionOffsets *off;
};

static bool activeProtoVisitor(void *context, void *page, void *gco) {
    (void)page;
    auto *ctx = reinterpret_cast<ActiveProtoCtx *>(context);
    uint8_t *obj = reinterpret_cast<uint8_t *>(gco);
    if (obj[1] == AETHERIC_LUA_TFUNCTION && obj[ctx->off->closureIsC] == 0) {
        void *p = *reinterpret_cast<void **>(obj + ctx->off->closureP);
        if (p == ctx->targetProto) {
            gEnvLua.pushnil(ctx->L);
            auto *tv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(ctx->L, -1));
            tv->value = reinterpret_cast<uint64_t>(obj);
            tv->extra = 0;
            tv->tt = AETHERIC_LUA_TFUNCTION;
            gEnvLua.rawseti(ctx->L, ctx->tableIdx, ++ctx->count);
        }
    }
    return false;
}

static void pushInactiveProtoClosure(lua_State *L, uint8_t *outerCl, uint8_t *subProto) {
    const auto *off = gEnvLua.offsets;
    uint8_t nups = *reinterpret_cast<uint8_t *>(subProto + off->protoNups);
    void *env = *reinterpret_cast<void **>(outerCl + off->closureEnv);
    uint8_t *newCl = reinterpret_cast<uint8_t *>(gEnvLua.newLclosure(L, nups, env, subProto));
    for (uint8_t i = 0; i < nups; i++) {
        auto *up = reinterpret_cast<AethericTValue *>(newCl + off->closureLUprefs) + i;
        up->value = 0;
        up->extra = 0;
        up->tt = AETHERIC_LUA_TNIL;
    }
    gEnvLua.pushnil(L);
    auto *tv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -1));
    tv->value = reinterpret_cast<uint64_t>(newCl);
    tv->extra = 0;
    tv->tt = AETHERIC_LUA_TFUNCTION;
    if (envIsExecutorClosurePtr(outerCl)) {
        envMarkExecutorClosure(newCl);
    }
}

static int l_debug_getproto(lua_State *L) {
    uint8_t *outerCl = reinterpret_cast<uint8_t *>(resolveClosureOrLevel(L, 1));
    const auto *off = gEnvLua.offsets;
    if (!outerCl || *reinterpret_cast<uint8_t *>(outerCl + off->closureIsC)) {
        return envRaiseError(L, "expected Lua function");
    }
    uint8_t *p = *reinterpret_cast<uint8_t **>(outerCl + off->closureP);
    int isnum = 0;
    int idx = gEnvLua.tointegerx(L, 2, &isnum);
    int32_t sizep = p ? *reinterpret_cast<int32_t *>(p + off->protoSizeP) : 0;
    if (!isnum || idx < 1 || idx > sizep) {
        return envRaiseError(L, "proto index out of range");
    }
    uint8_t **subs = *reinterpret_cast<uint8_t ***>(p + off->protoP);
    uint8_t *subP = subs[idx - 1];
    bool activated = gEnvLua.gettop(L) >= 3 && gEnvLua.toboolean(L, 3) != 0;
    if (activated) {
        gEnvLua.createtable(L, 4, 0);
        int tblIdx = gEnvLua.gettop(L);
        ActiveProtoCtx ctx{L, subP, tblIdx, 0, off};
        gEnvLua.visitgco(L, &ctx, activeProtoVisitor);
        return 1;
    }
    pushInactiveProtoClosure(L, outerCl, subP);
    return 1;
}

static int l_debug_getprotos(lua_State *L) {
    uint8_t *outerCl = reinterpret_cast<uint8_t *>(resolveClosureOrLevel(L, 1));
    const auto *off = gEnvLua.offsets;
    if (!outerCl || *reinterpret_cast<uint8_t *>(outerCl + off->closureIsC)) {
        return envRaiseError(L, "expected Lua function");
    }
    uint8_t *p = *reinterpret_cast<uint8_t **>(outerCl + off->closureP);
    int32_t sizep = p ? *reinterpret_cast<int32_t *>(p + off->protoSizeP) : 0;
    uint8_t **subs = p ? *reinterpret_cast<uint8_t ***>(p + off->protoP) : nullptr;
    gEnvLua.createtable(L, sizep, 0);
    int tblIdx = gEnvLua.gettop(L);
    for (int32_t i = 0; i < sizep && subs; i++) {
        pushInactiveProtoClosure(L, outerCl, subs[i]);
        gEnvLua.rawseti(L, tblIdx, i + 1);
    }
    return 1;
}

static int l_debug_getupvalue(lua_State *L) {
    void *cl = resolveClosureOrLevel(L, 1);
    if (!cl) {
        return envRaiseError(L, "expected function or valid level");
    }
    int isnum = 0;
    int idx = gEnvLua.tointegerx(L, 2, &isnum);
    if (!isnum || idx < 1) {
        gEnvLua.pushnil(L);
        return 1;
    }
    gEnvLua.pushnil(L);
    auto *fnTv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -1));
    fnTv->value = reinterpret_cast<uint64_t>(cl);
    fnTv->tt = AETHERIC_LUA_TFUNCTION;
    const char *nm = gEnvLua.getupvalue(L, -1, idx);
    if (!nm) {
        gEnvLua.settop(L, -2);
        gEnvLua.pushnil(L);
        return 1;
    }
    gEnvLua.remove(L, -2);
    return 1;
}

static int l_debug_getupvalues(lua_State *L) {
    void *cl = resolveClosureOrLevel(L, 1);
    if (!cl) {
        return envRaiseError(L, "expected function or valid level");
    }
    const auto *off = gEnvLua.offsets;
    uint8_t *clBytes = reinterpret_cast<uint8_t *>(cl);
    int nup = *reinterpret_cast<uint8_t *>(clBytes + off->closureNupvalues);
    if (*reinterpret_cast<uint8_t *>(clBytes + off->closureIsC) == 0) {
        uint8_t *p = *reinterpret_cast<uint8_t **>(clBytes + off->closureP);
        if (p) {
            nup = *reinterpret_cast<uint8_t *>(p + off->protoNups);
        }
    }
    gEnvLua.createtable(L, nup, 0);
    int tblIdx = gEnvLua.gettop(L);
    gEnvLua.pushnil(L);
    auto *fnTv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -1));
    fnTv->value = reinterpret_cast<uint64_t>(cl);
    fnTv->tt = AETHERIC_LUA_TFUNCTION;
    int fnIdx = gEnvLua.gettop(L);
    for (int i = 1; i <= nup; i++) {
        if (gEnvLua.getupvalue(L, fnIdx, i)) {
            gEnvLua.rawseti(L, tblIdx, i);
        }
    }
    gEnvLua.settop(L, tblIdx);
    return 1;
}

static int l_debug_setupvalue(lua_State *L) {
    if (gEnvLua.gettop(L) < 3) {
        return envRaiseError(L, "expected 3 arguments");
    }
    void *cl = resolveClosureOrLevel(L, 1);
    if (!cl) {
        return envRaiseError(L, "expected function or valid level");
    }
    int isnum = 0;
    int idx = gEnvLua.tointegerx(L, 2, &isnum);
    if (!isnum || idx < 1) {
        return 0;
    }
    gEnvLua.pushnil(L);
    auto *fnTv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -1));
    fnTv->value = reinterpret_cast<uint64_t>(cl);
    fnTv->tt = AETHERIC_LUA_TFUNCTION;
    int fnIdx = gEnvLua.gettop(L);
    gEnvLua.pushvalue(L, 3);
    gEnvLua.setupvalue(L, fnIdx, idx);
    gEnvLua.settop(L, fnIdx - 1);
    return 0;
}

static void getStackRangeAtLevel(lua_State *L, int level, AethericTValue **outBase, int *outCount) {
    const auto *off = gEnvLua.offsets;
    uint8_t *targetCi = resolveCallInfoAtLevel(L, level);
    if (!targetCi) {
        *outBase = nullptr;
        *outCount = 0;
        return;
    }
    auto *frameBase = *reinterpret_cast<AethericTValue **>(targetCi + 0x0);
    uint8_t *curCi = *reinterpret_cast<uint8_t **>(reinterpret_cast<uint8_t *>(L) + off->luaStateCi);
    AethericTValue *frameLimit = nullptr;
    if (targetCi == curCi) {
        frameLimit = *reinterpret_cast<AethericTValue **>(reinterpret_cast<uint8_t *>(L) + off->luaStateTop);
    } else {
        uint8_t *nextCi = targetCi + off->callInfoStride;
        frameLimit = *reinterpret_cast<AethericTValue **>(nextCi + off->callInfoFunc);
    }
    auto *stackStart = *reinterpret_cast<AethericTValue **>(reinterpret_cast<uint8_t *>(L) + off->luaStateStack);
    auto *lTop = *reinterpret_cast<AethericTValue **>(reinterpret_cast<uint8_t *>(L) + off->luaStateTop);
    if (!frameBase || !frameLimit || !stackStart || !lTop || frameBase < stackStart || frameLimit < frameBase) {
        *outBase = nullptr;
        *outCount = 0;
        return;
    }
    if (frameLimit > lTop) {
        frameLimit = lTop;
    }
    int n = static_cast<int>(frameLimit - frameBase);
    if (n > 256) {
        n = 256;
    }
    *outBase = frameBase;
    *outCount = n;
}

static int l_debug_getstack(lua_State *L) {
    int isnum = 0;
    int level = gEnvLua.tointegerx(L, 1, &isnum);
    if (!isnum || level < 0) {
        return envRaiseError(L, "invalid stack level");
    }
    AethericTValue *base = nullptr;
    int count = 0;
    getStackRangeAtLevel(L, level, &base, &count);
    if (!base) {
        return envRaiseError(L, "stack level out of range");
    }
    if (gEnvLua.gettop(L) >= 2 && gEnvLua.type(L, 2) == AETHERIC_LUA_TNUMBER) {
        int slot = gEnvLua.tointegerx(L, 2, &isnum);
        if (!isnum || slot < 1 || slot > count) {
            gEnvLua.pushnil(L);
            return 1;
        }
        AethericTValue copy = base[slot - 1];
        envPushValueOrNil(L, &copy);
        return 1;
    }
    std::vector<AethericTValue> snapshot;
    snapshot.reserve(static_cast<size_t>(count));
    for (int i = 0; i < count; i++) {
        snapshot.push_back(base[i]);
    }
    gEnvLua.createtable(L, count, 0);
    int tblIdx = gEnvLua.gettop(L);
    for (int i = 0; i < count; i++) {
        envPushValueOrNil(L, &snapshot[static_cast<size_t>(i)]);
        gEnvLua.rawseti(L, tblIdx, i + 1);
    }
    return 1;
}

static int l_debug_setstack(lua_State *L) {
    if (gEnvLua.gettop(L) < 3) {
        return envRaiseError(L, "expected 3 arguments");
    }
    int isnum = 0;
    int level = gEnvLua.tointegerx(L, 1, &isnum);
    int slot = gEnvLua.tointegerx(L, 2, &isnum);
    AethericTValue *base = nullptr;
    int count = 0;
    getStackRangeAtLevel(L, level, &base, &count);
    if (!base) {
        return envRaiseError(L, "stack level out of range");
    }
    if (slot < 1 || slot > count) {
        return envRaiseError(L, "stack slot out of range");
    }
    auto *val = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, 3));
    if (val) {
        base[slot - 1] = *val;
    }
    return 0;
}

static int l_debug_isvalidlevel(lua_State *L) {
    int isnum = 0;
    int level = gEnvLua.tointegerx(L, 1, &isnum);
    bool valid = isnum && resolveCallInfoAtLevel(L, level) != nullptr;
    gEnvLua.pushboolean(L, valid ? 1 : 0);
    return 1;
}

static void pushDebugInfoForClosure(lua_State *L, void *cl) {
    const auto *off = gEnvLua.offsets;
    uint8_t *clBytes = reinterpret_cast<uint8_t *>(cl);
    bool isC = *reinterpret_cast<uint8_t *>(clBytes + off->closureIsC) != 0;
    DebugAethericEntry ovCopy;
    bool hasOv = false;
    os_unfair_lock_lock(&gEnvStateLock);
    auto ovIt = gDebugAetherics.find(cl);
    if (ovIt != gDebugAetherics.end()) {
        ovCopy = ovIt->second;
        hasOv = true;
    }
    os_unfair_lock_unlock(&gEnvStateLock);

    gEnvLua.createtable(L, 0, 10);
    int tbl = gEnvLua.gettop(L);

    gEnvLua.pushnil(L);
    auto *fnTv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -1));
    fnTv->value = reinterpret_cast<uint64_t>(cl);
    fnTv->tt = AETHERIC_LUA_TFUNCTION;
    gEnvLua.setfield(L, tbl, "func");

    gEnvLua.pushstring(L, isC ? "C" : "Lua");
    gEnvLua.setfield(L, tbl, "what");

    int nups = *reinterpret_cast<uint8_t *>(clBytes + off->closureNupvalues);
    if (!isC) {
        uint8_t *p = *reinterpret_cast<uint8_t **>(clBytes + off->closureP);
        if (p) {
            nups = *reinterpret_cast<uint8_t *>(p + off->protoNups);
        }
    }
    gEnvLua.pushinteger(L, nups);
    gEnvLua.setfield(L, tbl, "nups");

    const char *src = isC ? "=[C]" : "";
    const char *name = "";
    int line = isC ? -1 : 0;
    int nparams = 0;
    int isvararg = isC ? 1 : 0;

    if (isC) {
        const char *dn = readCClosureDebugName(*reinterpret_cast<void **>(clBytes + off->closureDebugname), off);
        if (dn) {
            name = dn;
        }
    } else {
        uint8_t *p = *reinterpret_cast<uint8_t **>(clBytes + off->closureP);
        if (p) {
            uint8_t *sTs = *reinterpret_cast<uint8_t **>(p + off->protoSource);
            if (sTs) {
                src = reinterpret_cast<const char *>(sTs + off->tstringData);
            }
            uint8_t *nTs = *reinterpret_cast<uint8_t **>(p + off->protoDebugname);
            if (nTs) {
                name = reinterpret_cast<const char *>(nTs + off->tstringData);
            }
            line = *reinterpret_cast<int32_t *>(p + off->protoLinedefined);
            nparams = *reinterpret_cast<uint8_t *>(p + off->protoNumparams);
            isvararg = *reinterpret_cast<uint8_t *>(p + off->protoIsVararg);
        }
    }

    if (hasOv) {
        if (ovCopy.hasName) {
            name = ovCopy.name.c_str();
        }
        if (ovCopy.hasLine) {
            line = ovCopy.line;
        }
        if (ovCopy.hasSource) {
            src = ovCopy.source.c_str();
        }
    }

    gEnvLua.pushstring(L, name);
    gEnvLua.setfield(L, tbl, "name");
    gEnvLua.pushstring(L, src);
    gEnvLua.setfield(L, tbl, "source");
    const char *shortSrc = (src[0] == '@' || src[0] == '=') ? (src + 1) : src;
    gEnvLua.pushstring(L, shortSrc);
    gEnvLua.setfield(L, tbl, "short_src");
    gEnvLua.pushinteger(L, line);
    gEnvLua.setfield(L, tbl, "currentline");
    gEnvLua.pushinteger(L, nparams);
    gEnvLua.setfield(L, tbl, "numparams");
    gEnvLua.pushinteger(L, isvararg ? 1 : 0);
    gEnvLua.setfield(L, tbl, "is_vararg");
}

static int l_debug_getinfo(lua_State *L) {
    void *cl = resolveClosureOrLevel(L, 1);
    if (!cl) {
        return envRaiseError(L, "expected function or valid stack level");
    }
    pushDebugInfoForClosure(L, cl);
    return 1;
}

static int l_debug_getcallstack(lua_State *L) {
    lua_State *target = L;
    if (gEnvLua.gettop(L) >= 1 && gEnvLua.type(L, 1) == AETHERIC_LUA_TTHREAD) {
        auto *tv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, 1));
        if (tv) {
            target = reinterpret_cast<lua_State *>(tv->value);
        }
    }
    const auto *off = gEnvLua.offsets;
    uint8_t *baseCi = *reinterpret_cast<uint8_t **>(reinterpret_cast<uint8_t *>(target) + off->luaStateBaseCi);
    uint8_t *ci = *reinterpret_cast<uint8_t **>(reinterpret_cast<uint8_t *>(target) + off->luaStateCi);
    gEnvLua.createtable(L, 16, 0);
    int outTbl = gEnvLua.gettop(L);
    int outCount = 0;
    if (!baseCi || !ci) {
        return 1;
    }
    for (uint8_t *cur = ci; cur > baseCi; cur -= off->callInfoStride) {
        auto *funcTv = *reinterpret_cast<AethericTValue **>(cur + off->callInfoFunc);
        if (!funcTv || funcTv->tt != AETHERIC_LUA_TFUNCTION) {
            continue;
        }
        pushDebugInfoForClosure(L, reinterpret_cast<void *>(funcTv->value));
        gEnvLua.rawseti(L, outTbl, ++outCount);
    }
    return 1;
}

static int l_debug_getsafeenv(lua_State *L) {
    void *cl = resolveClosureOrLevel(L, 1);
    if (!cl) {
        return envRaiseError(L, "expected function");
    }
    const auto *off = gEnvLua.offsets;
    uint8_t *clBytes = reinterpret_cast<uint8_t *>(cl);
    uint8_t *envTbl = *reinterpret_cast<uint8_t **>(clBytes + off->closureEnv);
    bool safe = envTbl ? (*reinterpret_cast<uint8_t *>(envTbl + off->tableSafeenv) != 0) : false;
    gEnvLua.pushboolean(L, safe ? 1 : 0);
    return 1;
}

static int l_debug_setsafeenv(lua_State *L) {
    void *cl = resolveClosureOrLevel(L, 1);
    if (!cl) {
        return envRaiseError(L, "expected function");
    }
    bool safe = gEnvLua.toboolean(L, 2) != 0;
    const auto *off = gEnvLua.offsets;
    uint8_t *clBytes = reinterpret_cast<uint8_t *>(cl);
    uint8_t *envTbl = *reinterpret_cast<uint8_t **>(clBytes + off->closureEnv);
    if (envTbl) {
        *reinterpret_cast<uint8_t *>(envTbl + off->tableSafeenv) = safe ? 1 : 0;
    }
    return 0;
}

static void applyDebugNameToClosure(lua_State *L, void *cl, const char *name, size_t len) {
    const auto *off = gEnvLua.offsets;
    uint8_t *clBytes = reinterpret_cast<uint8_t *>(cl);
    if (*reinterpret_cast<uint8_t *>(clBytes + off->closureIsC)) {
        void *ts = pinDebugTString(L, name, len, reinterpret_cast<uintptr_t>(cl) | 1ULL);
        if (ts) {
            *reinterpret_cast<void **>(clBytes + off->closureDebugname) = ts;
        }
    } else {
        uint8_t *p = *reinterpret_cast<uint8_t **>(clBytes + off->closureP);
        if (p) {
            void *ts = pinDebugTString(L, name, len, reinterpret_cast<uintptr_t>(p) | 1ULL);
            if (ts) {
                *reinterpret_cast<void **>(p + off->protoDebugname) = ts;
            }
        }
    }
    os_unfair_lock_lock(&gEnvStateLock);
    gDebugAetherics[cl].hasName = true;
    gDebugAetherics[cl].name.assign(name, len);
    os_unfair_lock_unlock(&gEnvStateLock);
}

static int l_debug_setname(lua_State *L) {
    void *cl = resolveClosureOrLevel(L, 1);
    if (!cl) {
        return envRaiseError(L, "expected function");
    }
    size_t len = 0;
    const char *name = gEnvLua.tolstring(L, 2, &len);
    if (!name) {
        return envRaiseError(L, "expected string name");
    }
    applyDebugNameToClosure(L, cl, name, len);
    return 0;
}

static int l_debug_setinfo(lua_State *L) {
    void *cl = resolveClosureOrLevel(L, 1);
    if (!cl || gEnvLua.type(L, 2) != AETHERIC_LUA_TTABLE) {
        return envRaiseError(L, "debug.setinfo expects (function, table)");
    }
    const auto *off = gEnvLua.offsets;
    uint8_t *clBytes = reinterpret_cast<uint8_t *>(cl);
    bool isC = *reinterpret_cast<uint8_t *>(clBytes + off->closureIsC) != 0;
    uint8_t *p = isC ? nullptr : *reinterpret_cast<uint8_t **>(clBytes + off->closureP);

    gEnvLua.getfield(L, 2, "name");
    if (gEnvLua.type(L, -1) == AETHERIC_LUA_TSTRING) {
        size_t len = 0;
        const char *nm = gEnvLua.tolstring(L, -1, &len);
        if (nm) {
            applyDebugNameToClosure(L, cl, nm, len);
        }
    }
    gEnvLua.settop(L, -2);

    gEnvLua.getfield(L, 2, "currentline");
    if (gEnvLua.type(L, -1) == AETHERIC_LUA_TNUMBER) {
        int line = gEnvLua.tointegerx(L, -1, nullptr);
        if (p) {
            *reinterpret_cast<int32_t *>(p + off->protoLinedefined) = line;
        }
        os_unfair_lock_lock(&gEnvStateLock);
        gDebugAetherics[cl].hasLine = true;
        gDebugAetherics[cl].line = line;
        os_unfair_lock_unlock(&gEnvStateLock);
    }
    gEnvLua.settop(L, -2);

    gEnvLua.getfield(L, 2, "source");
    if (gEnvLua.type(L, -1) == AETHERIC_LUA_TSTRING) {
        size_t len = 0;
        const char *src = gEnvLua.tolstring(L, -1, &len);
        if (src) {
            if (p) {
                void *ts = pinDebugTString(L, src, len, reinterpret_cast<uintptr_t>(p));
                if (ts) {
                    *reinterpret_cast<void **>(p + off->protoSource) = ts;
                }
            }
            os_unfair_lock_lock(&gEnvStateLock);
            gDebugAetherics[cl].hasSource = true;
            gDebugAetherics[cl].source.assign(src, len);
            os_unfair_lock_unlock(&gEnvStateLock);
        }
    }
    gEnvLua.settop(L, -2);
    return 0;
}

static int othWrapperCont(lua_State *L, int status) {
    (void)status;
    os_unfair_lock_lock(&gEnvStateLock);
    auto it = gOthStacks.find(L);
    if (it != gOthStacks.end() && !it->second.empty()) {
        it->second.pop_back();
    }
    os_unfair_lock_unlock(&gEnvStateLock);
    return gEnvLua.gettop(L);
}

static int othWrapperEntry(lua_State *L) {
    const auto *off = gEnvLua.offsets;
    uint8_t *cl = reinterpret_cast<uint8_t *>(currentRunningClosure(L));
    if (!cl || *reinterpret_cast<uint8_t *>(cl + off->closureNupvalues) < 2) {
        return envRaiseError(L, "oth wrapper missing state");
    }
    auto *upv = reinterpret_cast<AethericTValue *>(cl + off->closureCUpvals);
    int origRef = static_cast<int>(upv[1].value);
    os_unfair_lock_lock(&gEnvStateLock);
    gOthStacks[L].push_back({L, origRef});
    os_unfair_lock_unlock(&gEnvStateLock);

    envPushValueOrNil(L, &upv[0]);
    gEnvLua.insert(L, 1);
    void *funcPtr = gEnvLua.toobject(L, 1);
    gEnvLua.luaD_call(L, funcPtr, AETHERIC_LUA_MULTRET, 0);
    uint8_t st = *reinterpret_cast<uint8_t *>(reinterpret_cast<uint8_t *>(L) + off->luaStateStatus);
    if (st == AETHERIC_LUA_YIELD || st == AETHERIC_LUA_BREAK || st == AETHERIC_LUA_BREAK_ALT) {
        return -1;
    }
    os_unfair_lock_lock(&gEnvStateLock);
    auto it = gOthStacks.find(L);
    if (it != gOthStacks.end() && !it->second.empty()) {
        it->second.pop_back();
    }
    os_unfair_lock_unlock(&gEnvStateLock);
    return gEnvLua.gettop(L);
}

static int l_oth_hook(lua_State *L) {
    if (gEnvLua.type(L, 1) != AETHERIC_LUA_TFUNCTION || gEnvLua.type(L, 2) != AETHERIC_LUA_TFUNCTION) {
        return envRaiseError(L, "oth.hook expects (target, callback)");
    }
    gEnvLua.pushvalue(L, 1);
    l_clonefunction(L);
    int rootRef = gEnvLua.ref(L, -1);
    gEnvLua.settop(L, -2);

    gEnvLua.pushvalue(L, 2);
    gEnvLua.pushinteger(L, rootRef);
    gEnvLua.pushcclosurek(L, othWrapperEntry, "oth_hook", 2, othWrapperCont);
    auto *wTv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -1));
    if (wTv && wTv->tt == AETHERIC_LUA_TFUNCTION) {
        envMarkExecutorClosure(reinterpret_cast<void *>(wTv->value));
    }
    int wrapIdx = gEnvLua.gettop(L);
    return performHookFunction(L, 1, wrapIdx);
}

static int l_oth_unhook(lua_State *L) {
    return l_restorefunction(L);
}

static int l_oth_get_original_thread(lua_State *L) {
    lua_State *orig = nullptr;
    os_unfair_lock_lock(&gEnvStateLock);
    auto it = gOthStacks.find(L);
    if (it != gOthStacks.end() && !it->second.empty()) {
        orig = it->second.back().origThread;
    }
    os_unfair_lock_unlock(&gEnvStateLock);
    if (!orig) {
        gEnvLua.pushnil(L);
        return 1;
    }
    gEnvLua.pushnil(L);
    auto *tv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -1));
    tv->value = reinterpret_cast<uint64_t>(orig);
    tv->extra = 0;
    tv->tt = AETHERIC_LUA_TTHREAD;
    return 1;
}

static int l_oth_get_root_callback(lua_State *L) {
    int rootRef = 0;
    os_unfair_lock_lock(&gEnvStateLock);
    auto it = gOthStacks.find(L);
    if (it != gOthStacks.end() && !it->second.empty()) {
        rootRef = it->second.back().rootRef;
    }
    os_unfair_lock_unlock(&gEnvStateLock);
    if (rootRef == 0) {
        gEnvLua.pushnil(L);
        return 1;
    }
    gEnvLua.getref(L, rootRef);
    return 1;
}

static int l_oth_is_hook_thread(lua_State *L) {
    os_unfair_lock_lock(&gEnvStateLock);
    auto it = gOthStacks.find(L);
    bool active = (it != gOthStacks.end() && !it->second.empty());
    os_unfair_lock_unlock(&gEnvStateLock);
    gEnvLua.pushboolean(L, active ? 1 : 0);
    return 1;
}

static const char *const kCheckCallerAliases[] = {"checkcaller"};
static const char *const kIsOurThreadAliases[] = {"isourthread"};
static const char *const kGetCallingScriptAliases[] = {"getcallingscript"};
static const char *const kIsCClosureAliases[] = {"iscclosure"};
static const char *const kIsLClosureAliases[] = {"islclosure"};
static const char *const kIsExecClosureAliases[] = {"isexecutorclosure", "checkclosure", "isourclosure", "is_our_closure"};
static const char *const kIsNewCClosureAliases[] = {"isnewcclosure"};
static const char *const kCloneFunctionAliases[] = {"clonefunction"};
static const char *const kNewCClosureAliases[] = {"newcclosure"};
static const char *const kNewLClosureAliases[] = {"newlclosure"};
static const char *const kHookFunctionAliases[] = {"hookfunction", "replaceclosure"};
static const char *const kRestoreFunctionAliases[] = {"restorefunction"};
static const char *const kIsFunctionHookedAliases[] = {"isfunctionhooked"};
static const char *const kHookMetamethodAliases[] = {"hookmetamethod"};
static const char *const kLoadstringAliases[] = {"loadstring"};
static const char *const kGetgenvAliases[] = {"getgenv"};
static const char *const kGetrenvAliases[] = {"getrenv"};
static const char *const kGetTenvAliases[] = {"gettenv"};
static const char *const kGetregAliases[] = {"getreg", "getregistry", "debug.getregistry"};
static const char *const kGetgcAliases[] = {"getgc"};
static const char *const kFiltergcAliases[] = {"filtergc"};
static const char *const kGetRawMtAliases[] = {"getrawmetatable"};
static const char *const kSetRawMtAliases[] = {"setrawmetatable"};
static const char *const kIsReadOnlyAliases[] = {"isreadonly"};
static const char *const kSetReadOnlyAliases[] = {"setreadonly"};
static const char *const kMakeReadOnlyAliases[] = {"makereadonly"};
static const char *const kMakeWritableAliases[] = {"makewritable"};
static const char *const kGetNamecallAliases[] = {"getnamecallmethod"};
static const char *const kSetNamecallAliases[] = {"setnamecallmethod"};
static const char *const kGetIdentityAliases[] = {"getthreadidentity", "getidentity", "getthreadcontext", "get_thread_identity"};
static const char *const kSetIdentityAliases[] = {"setthreadidentity", "setidentity", "setthreadcontext", "set_thread_identity"};
static std::atomic<bool> gAethGameLoaded{false};

static int l_aethLoaded(lua_State *L) {
    (void)L;
    gAethGameLoaded.store(true);
    return 0;
}

static int l_aethCanYield(lua_State *L) {
    gEnvLua.pushboolean(L, envCanAllowYield(L) ? 1 : 0);
    return 1;
}

static const char *const kAethLoadedAliases[] = {"__aeth_loaded"};
static const char *const kAethCanYieldAliases[] = {"__aeth_can_yield"};
static const char *const kIdentifyExecutorAliases[] = {"identifyexecutor", "getexecutorname"};
static const char *const kGetHwidAliases[] = {"gethwid"};
static const char *const kGetFunctionHashAliases[] = {"getfunctionhash"};

}

bool AethericGameLoaded(void) {
    return gAethGameLoaded.load();
}

void AethericResetGameLoaded(void) {
    gAethGameLoaded.store(false);
}

bool envHasApi(void) {
    return gEnvRegistered && gEnvLua.offsets != nullptr && gEnvLua.base_state != nullptr;
}

uintptr_t envAtRva(uintptr_t rva) {
    return rva ? (static_cast<uintptr_t>(gEnvLua.slide) + rva) : 0;
}

struct EnvSyncCallS {
    void *func;
    int nresults;
};

static void envSyncFCall(lua_State *L, void *ud) {
    auto *c = reinterpret_cast<EnvSyncCallS *>(ud);
    if (gEnvLua.luaD_call) {
        gEnvLua.luaD_call(L, c->func, c->nresults, 0);
    }
}

int envSafePCall(lua_State *L, int nargs, int nresults, int errfunc) {
    const auto *off = gEnvLua.offsets;
    uint8_t *base = reinterpret_cast<uint8_t *>(L);
    uint8_t *stack = *reinterpret_cast<uint8_t **>(base + off->luaStateStack);
    uint8_t *top = *reinterpret_cast<uint8_t **>(base + off->luaStateTop);
    uint8_t *func = top - static_cast<ptrdiff_t>(nargs + 1) * sizeof(AethericTValue);
    ptrdiff_t oldFunc = func - stack;
    ptrdiff_t ef = 0;
    if (errfunc != 0) {
        uint8_t *efPtr = reinterpret_cast<uint8_t *>(gEnvLua.toobject(L, errfunc));
        if (efPtr) {
            ef = efPtr - stack;
        }
    }
    EnvSyncCallS c{func, nresults};
    return gEnvLua.luaD_pcall(L, gEnvLua.luaD_call ? envSyncFCall : gEnvLua.luaF_call, &c, oldFunc, ef);
}

int envRaiseError(lua_State *L, const char *msg) {
    const char *text = msg ? msg : "error";
    gEnvLua.getfield(L, AETHERIC_LUA_GLOBALSINDEX, "error");
    if (gEnvLua.type(L, -1) == AETHERIC_LUA_TFUNCTION) {
        gEnvLua.pushstring(L, text);
        gEnvLua.pushinteger(L, 2);
        gEnvLua.call(L, 2, 0);
        return 0;
    }
    gEnvLua.settop(L, -2);
    gEnvLua.pushstring(L, text);
    if (gEnvLua.lua_error) {
        return gEnvLua.lua_error(L);
    }
    return 0;
}

int envYieldableCall(lua_State *L, int nargs, int nresults) {
    const auto *off = gEnvLua.offsets;
    uint8_t *top = *reinterpret_cast<uint8_t **>(reinterpret_cast<uint8_t *>(L) + off->luaStateTop);
    void *func = top - static_cast<ptrdiff_t>(nargs + 1) * sizeof(AethericTValue);
    gEnvLua.luaD_call(L, func, nresults, 0);
    uint8_t st = *reinterpret_cast<uint8_t *>(reinterpret_cast<uint8_t *>(L) + off->luaStateStatus);
    return (st == AETHERIC_LUA_YIELD || st == AETHERIC_LUA_BREAK || st == AETHERIC_LUA_BREAK_ALT) ? -1 : 0;
}

int envCompileCont(lua_State *L, int status) {
    (void)status;
    int n = gEnvLua.gettop(L);
    envDbg(L, "loadstring-cont", n);
    return n;
}

void envRegisterFunction(lua_State *L, int tableIdx, const char *name, lua_CFunction fn, lua_Continuation cont, int nup) {
    if (tableIdx < 0 && tableIdx > -10000) {
        tableIdx = gEnvLua.gettop(L) + tableIdx + 1 - nup;
    }
    gEnvLua.pushcclosurek(L, fn, name, nup, cont ? cont : passthroughCont);
    auto *tv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -1));
    if (tv && tv->tt == AETHERIC_LUA_TFUNCTION) {
        envMarkExecutorClosure(reinterpret_cast<void *>(tv->value));
    }
    gEnvLua.setfield(L, tableIdx, name);
}

void envEnsureSubtable(lua_State *L, int rootIdx, const char *name) {
    int absRoot = rootIdx < 0 ? (gEnvLua.gettop(L) + rootIdx + 1) : rootIdx;
    gEnvLua.rawgetfield(L, absRoot, name);
    if (gEnvLua.type(L, -1) != AETHERIC_LUA_TTABLE) {
        gEnvLua.settop(L, -2);
        gEnvLua.createtable(L, 0, 8);
        gEnvLua.pushvalue(L, -1);
        gEnvLua.rawsetfield(L, absRoot, name);
    }
}

void envRegisterAliases(lua_State *L, const char *const *paths, size_t count, lua_CFunction fn, lua_Continuation cont) {
    int envIdx = gEnvLua.gettop(L);
    for (size_t i = 0; i < count; i++) {
        const char *path = paths[i];
        std::vector<std::string> parts;
        const char *start = path;
        while (const char *dot = strchr(start, '.')) {
            parts.emplace_back(start, static_cast<size_t>(dot - start));
            start = dot + 1;
        }
        parts.emplace_back(start);

        int cur = envIdx;
        for (size_t p = 0; p + 1 < parts.size(); p++) {
            envEnsureSubtable(L, cur, parts[p].c_str());
            cur = gEnvLua.gettop(L);
        }
        envRegisterFunction(L, cur, parts.back().c_str(), fn, cont);
        gEnvLua.settop(L, envIdx);
    }
}

void envPushValueOrNil(lua_State *L, const AethericTValue *tv) {
    gEnvLua.pushnil(L);
    if (!tv || tv->tt == AETHERIC_LUA_TNONE || tv->tt == AETHERIC_LUA_TNIL) {
        return;
    }
    auto *dst = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -1));
    if (dst) {
        *dst = *tv;
    }
}

bool envIsExecutorThread(lua_State *L) {
    if (!L || !gEnvLua.offsets || !gEnvLua.getthreaddata) {
        return false;
    }
    const auto *off = gEnvLua.offsets;
    uintptr_t extraAddr = reinterpret_cast<uintptr_t>(gEnvLua.getthreaddata(L));
    uintptr_t stripped = extraAddr & 0x00FFFFFFFFFFFFFFULL;
    if (stripped < 0x100000000ULL || stripped >= 0x0000800000000000ULL || (stripped & 0x7ULL) != 0) {
        return false;
    }
    uint8_t *extra = reinterpret_cast<uint8_t *>(extraAddr);
    uint64_t caps = *reinterpret_cast<uint64_t *>(extra + off->extraCapabilities);
    void *scriptPtr = *reinterpret_cast<void **>(extra + off->extraScript);
    return (caps & AETHERIC_EXECUTOR_CAP_BIT) != 0 && scriptPtr == nullptr;
}

bool envIsCallerExecutorLua(lua_State *L) {
    const auto *off = gEnvLua.offsets;
    if (!L || !off || !off->callInfoStride) {
        return false;
    }
    uint8_t *ci = *reinterpret_cast<uint8_t **>(reinterpret_cast<uint8_t *>(L) + off->luaStateCi);
    uint8_t *baseCi = *reinterpret_cast<uint8_t **>(reinterpret_cast<uint8_t *>(L) + off->luaStateBaseCi);
    if (!ci || !baseCi || ci <= baseCi) {
        return false;
    }
    int depth = 0;
    for (uint8_t *cur = ci; cur > baseCi && depth < 64; cur -= off->callInfoStride, depth++) {
        auto *fv = *reinterpret_cast<AethericTValue **>(cur + off->callInfoFunc);
        if (!fv || fv->tt != AETHERIC_LUA_TFUNCTION || !fv->value) {
            continue;
        }
        const uint8_t *cl = reinterpret_cast<const uint8_t *>(fv->value);
        if (!*reinterpret_cast<const uint8_t *>(cl + off->closureIsC)) {
            return envIsExecutorClosurePtr(cl);
        }
    }
    return false;
}

void envMarkExecutorThread(lua_State *L) {
    if (!L || !gEnvLua.offsets || !gEnvLua.getthreaddata) {
        return;
    }
    const auto *off = gEnvLua.offsets;
    uint8_t *extra = reinterpret_cast<uint8_t *>(gEnvLua.getthreaddata(L));
    if (!extra) {
        return;
    }
    *reinterpret_cast<uint64_t *>(extra + off->extraCapabilities) = AETHERIC_FULL_CAPS;
    *reinterpret_cast<void **>(extra + off->extraScript) = nullptr;
    *reinterpret_cast<void **>(extra + off->extraScript + 8) = nullptr;
}

void envMarkExecutorClosure(const void *cl) {
    if (cl) {
        os_unfair_lock_lock(&gEnvStateLock);
        gExecutorClosures.insert(cl);
        os_unfair_lock_unlock(&gEnvStateLock);
    }
}

bool envIsExecutorClosurePtr(const void *cl) {
    if (!cl || !gEnvLua.offsets) {
        return false;
    }
    os_unfair_lock_lock(&gEnvStateLock);
    bool foundExec = gExecutorClosures.find(cl) != gExecutorClosures.end();
    os_unfair_lock_unlock(&gEnvStateLock);
    if (foundExec) {
        return true;
    }
    const auto *off = gEnvLua.offsets;
    const uint8_t *bytes = reinterpret_cast<const uint8_t *>(cl);
    uint8_t isC = *reinterpret_cast<const uint8_t *>(bytes + off->closureIsC);
    if (isC) {
        const void *fn = *reinterpret_cast<const void *const *>(bytes + off->closureF);
        return isAddressInSelfImage(fn);
    }
    const uint8_t *proto = *reinterpret_cast<const uint8_t *const *>(bytes + off->closureP);
    if (!proto) {
        return false;
    }
    const void *caps = *reinterpret_cast<const void *const *>(proto + off->protoCaps);
    if (caps && *reinterpret_cast<const uint64_t *>(caps) == AETHERIC_FULL_CAPS) {
        return true;
    }
    return false;
}

bool envIsNewCClosurePtr(const void *cl) {
    os_unfair_lock_lock(&gEnvStateLock);
    bool found = gNewCClosures.find(cl) != gNewCClosures.end();
    os_unfair_lock_unlock(&gEnvStateLock);
    return found;
}

void envMarkNewCClosurePtr(const void *cl, int targetRef) {
    if (cl) {
        os_unfair_lock_lock(&gEnvStateLock);
        gNewCClosures[cl] = targetRef;
        os_unfair_lock_unlock(&gEnvStateLock);
    }
}

int envGetNewCClosureTargetRef(const void *cl) {
    os_unfair_lock_lock(&gEnvStateLock);
    auto it = gNewCClosures.find(cl);
    int res = it != gNewCClosures.end() ? it->second : 0;
    os_unfair_lock_unlock(&gEnvStateLock);
    return res;
}

void envCopyProtoCapsRecursive(void *proto, const uint64_t *capsPtr) {
    const auto *off = gEnvLua.offsets;
    if (!proto) {
        return;
    }
    uint8_t *p = reinterpret_cast<uint8_t *>(proto);
    *reinterpret_cast<const void **>(p + off->protoCaps) = capsPtr;
    int32_t sizep = *reinterpret_cast<int32_t *>(p + off->protoSizeP);
    void **subs = *reinterpret_cast<void ***>(p + off->protoP);
    for (int32_t i = 0; i < sizep && subs; i++) {
        envCopyProtoCapsRecursive(subs[i], capsPtr);
    }
}

std::string envHashSHA384Hex(const uint8_t *bytes, size_t len) {
    static const char kHex[] = "0123456789abcdef";
    std::string out;
    out.resize(len * 2);
    for (size_t i = 0; i < len; i++) {
        out[i * 2] = kHex[(bytes[i] >> 4) & 0xF];
        out[i * 2 + 1] = kHex[bytes[i] & 0xF];
    }
    return out;
}

NSString *envPersistentHWID(void) {
    static NSString *cached = nil;
    if (cached) {
        return cached;
    }
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    NSString *saved = [ud stringForKey:@"AethericPersistentHWID"];
    if (!saved || saved.length < 16) {
        NSUUID *idfv = [[UIDevice currentDevice] identifierForVendor];
        NSString *raw = idfv ? idfv.UUIDString : [[NSUUID UUID] UUIDString];
        NSData *utf8 = [raw dataUsingEncoding:NSUTF8StringEncoding];
        uint8_t digest[CC_SHA256_DIGEST_LENGTH];
        CC_SHA256(utf8.bytes, static_cast<CC_LONG>(utf8.length), digest);
        std::string hex = envHashSHA384Hex(digest, sizeof(digest));
        saved = [NSString stringWithUTF8String:hex.c_str()];
        [ud setObject:saved forKey:@"AethericPersistentHWID"];
        [ud synchronize];
    }
    cached = saved;
    return cached;
}

static int l_bit_tobit(lua_State *L) {
    int isnum = 0;
    double d = gEnvLua.tonumberx(L, 1, &isnum);
    if (!isnum) {
        return envRaiseError(L, "bad argument #1 to 'tobit' (number expected)");
    }
    int32_t v = static_cast<int32_t>(static_cast<int64_t>(d));
    gEnvLua.pushnumber(L, static_cast<double>(v));
    return 1;
}

static int l_bit_bswap(lua_State *L) {
    int isnum = 0;
    double d = gEnvLua.tonumberx(L, 1, &isnum);
    if (!isnum) {
        return envRaiseError(L, "bad argument #1 to 'bswap' (number expected)");
    }
    uint32_t u = static_cast<uint32_t>(static_cast<int64_t>(d));
    int32_t sw = static_cast<int32_t>(__builtin_bswap32(u));
    gEnvLua.pushnumber(L, static_cast<double>(sw));
    return 1;
}

static int l_bit_tohex(lua_State *L) {
    int isnum = 0;
    double d = gEnvLua.tonumberx(L, 1, &isnum);
    if (!isnum) {
        return envRaiseError(L, "bad argument #1 to 'tohex' (number expected)");
    }
    uint32_t u = static_cast<uint32_t>(static_cast<int64_t>(d));
    int n = 8;
    if (gEnvLua.gettop(L) >= 2 && gEnvLua.type(L, 2) != AETHERIC_LUA_TNIL) {
        int nOk = 0;
        n = gEnvLua.tointegerx(L, 2, &nOk);
        if (!nOk) {
            n = 8;
        }
    }
    bool upper = (n < 0);
    if (n < 0) n = -n;
    if (n < 1) n = 1;
    if (n > 8) n = 8;
    if (n < 8) {
        u &= (0xFFFFFFFFU >> ((8 - n) * 4));
    }
    char fmt[16];
    snprintf(fmt, sizeof(fmt), "%%0%d%c", n, upper ? 'X' : 'x');
    char buf[16];
    snprintf(buf, sizeof(buf), fmt, u);
    gEnvLua.pushstring(L, buf);
    return 1;
}

static int envRunProtected(lua_State *L, void (*fn)(lua_State *, void *), void *ud) {
    const auto *off = gEnvLua.offsets;
    if (!L || !off || !gEnvLua.luaD_pcall || !gEnvLua.gettop || !gEnvLua.settop) {
        fn(L, ud);
        return 0;
    }
    int savedTop = gEnvLua.gettop(L);
    uint8_t *base = reinterpret_cast<uint8_t *>(L);
    uint8_t *stack = *reinterpret_cast<uint8_t **>(base + off->luaStateStack);
    uint8_t *top = *reinterpret_cast<uint8_t **>(base + off->luaStateTop);
    if (!stack || !top || top < stack) {
        return 2;
    }
    ptrdiff_t oldTop = top - stack;
    int status = gEnvLua.luaD_pcall(L, fn, ud, oldTop, 0);
    if (status != 0) {
        gEnvLua.settop(L, savedTop);
    }
    return status;
}

static void registerEnvAPIProtected(lua_State *L, void *ud) {
    (void)ud;
    int savedTop = gEnvLua.gettop(L);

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

    gEnvLua.getref(L, gRenvRef);
    gEnvLua.getfield(L, -1, "debug");
    int rDebugIdx = gEnvLua.gettop(L);
    gEnvLua.createtable(L, 0, 32);
    int eDebugIdx = gEnvLua.gettop(L);
    if (gEnvLua.type(L, rDebugIdx) == AETHERIC_LUA_TTABLE) {
        gEnvLua.createtable(L, 0, 1);
        gEnvLua.pushvalue(L, rDebugIdx);
        gEnvLua.setfield(L, -2, "__index");
        gEnvLua.setmetatable(L, eDebugIdx);
    }
    gEnvLua.setfield(L, envIdx, "debug");
    gEnvLua.settop(L, envIdx);

    gEnvLua.getref(L, gRenvRef);
    gEnvLua.getfield(L, -1, "coroutine");
    if (gEnvLua.type(L, -1) == AETHERIC_LUA_TTABLE) {
        int rCoIdx = gEnvLua.gettop(L);
        gEnvLua.getfield(L, rCoIdx, "resume");
        if (gEnvLua.type(L, -1) == AETHERIC_LUA_TFUNCTION) {
            gOrigCoResumeRef = gEnvLua.ref(L, -1);
        }
        gEnvLua.settop(L, rCoIdx);
        gEnvLua.getfield(L, rCoIdx, "create");
        if (gEnvLua.type(L, -1) == AETHERIC_LUA_TFUNCTION) {
            gOrigCoCreateRef = gEnvLua.ref(L, -1);
        }
        gEnvLua.settop(L, rCoIdx);
        if (gOrigCoResumeRef != 0) {
            gEnvLua.createtable(L, 0, 4);
            int eCoIdx = gEnvLua.gettop(L);
            gEnvLua.createtable(L, 0, 1);
            gEnvLua.pushvalue(L, rCoIdx);
            gEnvLua.setfield(L, -2, "__index");
            gEnvLua.setmetatable(L, eCoIdx);
            envRegisterFunction(L, eCoIdx, "resume", l_coroutine_resume_wrap);
            if (gOrigCoCreateRef != 0) {
                envRegisterFunction(L, eCoIdx, "wrap", l_coroutine_wrap_hook);
            }
            gEnvLua.setfield(L, envIdx, "coroutine");
        }
    }
    gEnvLua.settop(L, envIdx);

    gEnvLua.getfield(L, envIdx, "bit32");
    if (gEnvLua.type(L, -1) == AETHERIC_LUA_TTABLE) {
        int b32Idx = gEnvLua.gettop(L);
        gEnvLua.createtable(L, 0, 16);
        int bitIdx = gEnvLua.gettop(L);
        gEnvLua.createtable(L, 0, 1);
        gEnvLua.pushvalue(L, b32Idx);
        gEnvLua.setfield(L, -2, "__index");
        gEnvLua.setmetatable(L, bitIdx);
        envRegisterFunction(L, bitIdx, "tobit", l_bit_tobit);
        envRegisterFunction(L, bitIdx, "bswap", l_bit_bswap);
        envRegisterFunction(L, bitIdx, "tohex", l_bit_tohex);
        gEnvLua.getfield(L, b32Idx, "lrotate");
        gEnvLua.setfield(L, bitIdx, "rol");
        gEnvLua.getfield(L, b32Idx, "rrotate");
        gEnvLua.setfield(L, bitIdx, "ror");
        gEnvLua.setfield(L, envIdx, "bit");
    }
    gEnvLua.settop(L, envIdx);

    gEnvLua.getfield(L, envIdx, "_G");
    if (gEnvLua.type(L, -1) != AETHERIC_LUA_TTABLE) {
        gEnvLua.settop(L, envIdx);
        gEnvLua.createtable(L, 0, 16);
        gEnvLua.setfield(L, envIdx, "_G");
    } else {
        gEnvLua.settop(L, envIdx);
    }

    gEnvLua.getfield(L, envIdx, "shared");
    if (gEnvLua.type(L, -1) != AETHERIC_LUA_TTABLE) {
        gEnvLua.settop(L, envIdx);
        gEnvLua.createtable(L, 0, 16);
        gEnvLua.setfield(L, envIdx, "shared");
    } else {
        gEnvLua.settop(L, envIdx);
    }

    envRegisterAliases(L, kCheckCallerAliases, 1, l_checkcaller);
    envRegisterAliases(L, kIsOurThreadAliases, 1, l_isourthread);
    envRegisterAliases(L, kGetCallingScriptAliases, 1, l_getcallingscript);
    envRegisterAliases(L, kIsCClosureAliases, 1, l_iscclosure);
    envRegisterAliases(L, kIsLClosureAliases, 1, l_islclosure);
    envRegisterAliases(L, kIsExecClosureAliases, 4, l_isexecutorclosure);
    envRegisterAliases(L, kIsNewCClosureAliases, 1, l_isnewcclosure);
    envRegisterAliases(L, kCloneFunctionAliases, 1, l_clonefunction);
    envRegisterAliases(L, kNewCClosureAliases, 1, l_newcclosure);
    envRegisterAliases(L, kNewLClosureAliases, 1, l_newlclosure);
    envRegisterAliases(L, kHookFunctionAliases, 2, l_hookfunction);
    envRegisterAliases(L, kRestoreFunctionAliases, 1, l_restorefunction);
    envRegisterAliases(L, kIsFunctionHookedAliases, 1, l_isfunctionhooked);
    envRegisterAliases(L, kHookMetamethodAliases, 1, l_hookmetamethod);
    envRegisterAliases(L, kLoadstringAliases, 1, l_loadstring, envCompileCont);
    envRegisterAliases(L, kGetgenvAliases, 1, l_getgenv);
    envRegisterAliases(L, kGetrenvAliases, 1, l_getrenv);
    envRegisterAliases(L, kGetTenvAliases, 1, l_gettenv);
    envRegisterAliases(L, kGetregAliases, 3, l_getreg);
    envRegisterAliases(L, kGetgcAliases, 1, l_getgc);
    envRegisterAliases(L, kFiltergcAliases, 1, l_filtergc);
    envRegisterAliases(L, kGetRawMtAliases, 1, l_getrawmetatable);
    envRegisterAliases(L, kSetRawMtAliases, 1, l_setrawmetatable);
    envRegisterAliases(L, kIsReadOnlyAliases, 1, l_isreadonly);
    envRegisterAliases(L, kSetReadOnlyAliases, 1, l_setreadonly);
    envRegisterAliases(L, kMakeReadOnlyAliases, 1, l_makereadonly);
    envRegisterAliases(L, kMakeWritableAliases, 1, l_makewritable);
    envRegisterAliases(L, kGetNamecallAliases, 1, l_getnamecallmethod);
    envRegisterAliases(L, kSetNamecallAliases, 1, l_setnamecallmethod);
    envRegisterAliases(L, kGetIdentityAliases, 4, l_getthreadidentity);
    envRegisterAliases(L, kSetIdentityAliases, 4, l_setthreadidentity);
    envRegisterAliases(L, kIdentifyExecutorAliases, 2, l_identifyexecutor);
    envRegisterAliases(L, kAethLoadedAliases, 1, l_aethLoaded);
    envRegisterAliases(L, kAethCanYieldAliases, 1, l_aethCanYield);
    envRegisterAliases(L, kGetHwidAliases, 1, l_gethwid);
    envRegisterAliases(L, kGetFunctionHashAliases, 1, l_getfunctionhash);

    envEnsureSubtable(L, envIdx, "debug");
    int dbgSub = gEnvLua.gettop(L);
    envRegisterFunction(L, dbgSub, "getconstant", l_debug_getconstant);
    envRegisterFunction(L, dbgSub, "getconstants", l_debug_getconstants);
    envRegisterFunction(L, dbgSub, "setconstant", l_debug_setconstant);
    envRegisterFunction(L, dbgSub, "getproto", l_debug_getproto);
    envRegisterFunction(L, dbgSub, "getprotos", l_debug_getprotos);
    envRegisterFunction(L, dbgSub, "getupvalue", l_debug_getupvalue);
    envRegisterFunction(L, dbgSub, "getupvalues", l_debug_getupvalues);
    envRegisterFunction(L, dbgSub, "setupvalue", l_debug_setupvalue);
    envRegisterFunction(L, dbgSub, "getstack", l_debug_getstack);
    envRegisterFunction(L, dbgSub, "setstack", l_debug_setstack);
    envRegisterFunction(L, dbgSub, "getinfo", l_debug_getinfo);
    envRegisterFunction(L, dbgSub, "isvalidlevel", l_debug_isvalidlevel);
    envRegisterFunction(L, dbgSub, "getcallstack", l_debug_getcallstack);
    envRegisterFunction(L, dbgSub, "getsafeenv", l_debug_getsafeenv);
    envRegisterFunction(L, dbgSub, "setsafeenv", l_debug_setsafeenv);
    envRegisterFunction(L, dbgSub, "setinfo", l_debug_setinfo);
    envRegisterFunction(L, dbgSub, "setname", l_debug_setname);
    gEnvLua.settop(L, envIdx);

    envEnsureSubtable(L, envIdx, "oth");
    int othSub = gEnvLua.gettop(L);
    envRegisterFunction(L, othSub, "hook", l_oth_hook);
    envRegisterFunction(L, othSub, "unhook", l_oth_unhook);
    envRegisterFunction(L, othSub, "get_original_thread", l_oth_get_original_thread);
    envRegisterFunction(L, othSub, "get_root_callback", l_oth_get_root_callback);
    envRegisterFunction(L, othSub, "is_hook_thread", l_oth_is_hook_thread);
    gEnvLua.settop(L, envIdx);

    gEnvLua.settop(L, envIdx);
    gGenvRef = gEnvLua.ref(L, envIdx);

    envRegisterCryptAndCodecLibs(L, envIdx);
    envRegisterFilesystemAndNetworkLibs(L, envIdx);
    envRegisterRobloxAndDrawingLibs(L, envIdx);

    gEnvLua.settop(L, savedTop);

    envInstallEngineHooks();
}

void AethericRegisterEnvAPI(lua_State *L, const AethericLuaAPI *api) {
    if (!L || !api) {
        return;
    }
    gEnvLua = *api;
    gEnvLua.base_state = L;
    gEnvRegistered = true;
    gEnvGeneration++;
    int st = envRunProtected(L, registerEnvAPIProtected, nullptr);
    [ModMenuManager appendLog:[NSString stringWithFormat:@"Debug: env register status=%d genv=%d", st, gGenvRef]];
}

static void attachThreadEnvProtected(lua_State *L, void *ud) {
    (void)ud;
    envEnsureLazyLuaHooks(L);
    int savedTop = gEnvLua.gettop(L);
    gEnvLua.createtable(L, 0, 16);
    int threadEnv = gEnvLua.gettop(L);
    gEnvLua.createtable(L, 0, 2);
    gEnvLua.getref(L, gGenvRef);
    gEnvLua.setfield(L, -2, "__index");
    gEnvLua.setmetatable(L, threadEnv);
    gEnvLua.replace(L, AETHERIC_LUA_GLOBALSINDEX);
    gEnvLua.settop(L, savedTop);
}

int AethericEnvGeneration(void) {
    return gEnvGeneration;
}

int AethericEnvHelperType(lua_State *L, const char *name) {
    if (!L || !envHasApi() || gGenvRef == 0) {
        return -1;
    }
    int top = gEnvLua.gettop(L);
    gEnvLua.getref(L, gGenvRef);
    gEnvLua.getfield(L, -1, name);
    int t = gEnvLua.type(L, -1);
    gEnvLua.settop(L, top);
    return t;
}

void AethericAttachThreadEnv(lua_State *L) {
    if (!L || !envHasApi() || gGenvRef == 0) {
        [ModMenuManager appendLog:[NSString stringWithFormat:@"Debug: env not attached api=%d genv=%d", (int)envHasApi(), gGenvRef]];
        return;
    }
    envMarkExecutorThread(L);
    envRunProtected(L, attachThreadEnvProtected, nullptr);
}

static void pumpEnvFrameProtected(lua_State *L, void *ud) {
    (void)ud;
    envPumpNetworkingAndDrawingFrame(L);
}

void AethericPumpEnvFrame(lua_State *L) {
    if (!L || !envHasApi()) {
        return;
    }
    envRunProtected(L, pumpEnvFrameProtected, nullptr);
}

void AethericPushGenv(lua_State *L) {
    if (!L || !envHasApi() || gGenvRef == 0) {
        return;
    }
    gEnvLua.getref(L, gGenvRef);
}

int envCanYield(lua_State *L) {
    return envCanAllowYield(L);
}

int envCompileAndLoadYieldable(lua_State *L, const char *src, size_t len, const char *chunk, bool logErr) {
    return compileAndLoadYieldableImpl(L, src, len, chunk, logErr);
}

void AethericResetEnvAPI(void) {
    os_unfair_lock_lock(&gEnvStateLock);
    gHookedClosures.clear();
    gExecutorClosures.clear();
    gNewCClosures.clear();
    gHookOrigF.clear();
    gNcSaved.clear();
    gDebugAetherics.clear();
    gOthStacks.clear();
    gNamecallTsByGlobal.clear();
    gPinnedDebugStrRefs.clear();
    os_unfair_lock_unlock(&gEnvStateLock);
    gHookTrampolineProtoRef = 0;
    os_unfair_lock_lock(&gCompileLock);
    gCompilePending.clear();
    os_unfair_lock_unlock(&gCompileLock);
    gCompileWaitRef = 0;
    gOrigCoResumeRef = 0;
    gOrigCoCreateRef = 0;
    gGenvRef = 0;
    gRenvRef = 0;
    gEnvRegistered = false;
    envResetLibState();
    envResetRobloxAndDrawingState();
}
