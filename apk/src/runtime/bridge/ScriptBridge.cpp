#include "runtime/bridge/ScriptBridge.h"
#include "common/Log.h"
#include "config/Offsets.h"
#include "crash/CrashReporter.h"
#include "menu/Menu.h"
#include "network/Networking.h"
#include "runtime/bridge/LuaAPI.h"
#include "runtime/env/API.h"
#include "runtime/env/Rewrite.h"
#include "runtime/env/Yield.h"
#include "ui/MenuView.h"

#include "Luau/Allocator.h"
#include "Luau/Ast.h"
#include "Luau/BytecodeBuilder.h"
#include "Luau/BytecodeUtils.h"
#include "Luau/Compiler.h"
#include "Luau/Parser.h"

#include <android/log.h>
#include <atomic>
#include <chrono>
#include <link.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <thread>
#include <sys/mman.h>
#include <unistd.h>
#include <algorithm>
#include <mutex>
#include <regex>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

int32_t AethericGetFpsCap(void);

namespace {

using AethericOffsets::VersionOffsets;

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
using FnLuaSNewLstr = void *(*)(lua_State *L, const char *str, size_t len);
using FnLuaFNewProto = void *(*)(lua_State *L);
using FnLuaFNewLclosure = void *(*)(lua_State *L, int nelems, void *e, void *p);
using FnLuaHNew = void *(*)(lua_State *L, int narray, int nhash);
using FnLuaMNew = void *(*)(lua_State *L, size_t size, uint8_t memcat);
using FnLuaDPcall = int (*)(lua_State *L, void (*func)(lua_State *, void *), void *ud, ptrdiff_t oldtop, ptrdiff_t ef);
using FnLuaDCall = void (*)(lua_State *L, void *func, int nResults, int allowYield);

static const uint64_t kFullCapabilities = 0xFFFFFFFFFFFFFFFFULL;

struct ResolvedAPI {
    uintptr_t base = 0;
    const VersionOffsets *off = nullptr;
    const uint8_t *opcodeTable = nullptr;
    FnLuaNewThread luaNewThread = nullptr;
    FnLuaGetTop luaGetTop = nullptr;
    FnLuaSetTop luaSetTop = nullptr;
    FnLuaReplace luaReplace = nullptr;
    FnLuaToLString luaToLString = nullptr;
    FnLuaGetThreadData luaGetThreadData = nullptr;
    FnLuauLoad luauLoad = nullptr;
    FnSetProtoCaps setProtoCaps = nullptr;
    FnSpawnCFunction spawnCFunction = nullptr;
    FnSandboxThread sandboxThread = nullptr;
    FnTaskSpawn taskSpawn = nullptr;
    FnLuaSNewLstr luaSNewLstr = nullptr;
    FnLuaFNewProto luaFNewProto = nullptr;
    FnLuaFNewLclosure luaFNewLclosure = nullptr;
    FnLuaHNew luaHNew = nullptr;
    FnLuaMNew luaMNew = nullptr;
    FnLuaDPcall luaDPcall = nullptr;
    FnLuaDCall luaDCall = nullptr;

    bool valid() const {
        return base != 0 && off != nullptr && luaSetTop != nullptr;
    }
};

struct RawTValue {
    uint64_t value;
    uint32_t extra;
    int32_t tt;
};

static_assert(sizeof(RawTValue) == 16, "RawTValue must be 16 bytes");

struct QueuedScript {
    std::string preview;
    std::string bytecode;
};

ResolvedAPI gAPI;
AethericLuaAPI gEnvAPI;
lua_State *gRegisteredEnvState = nullptr;
std::string gLastAttachDiag;
std::mutex gBridgeLock;
std::vector<QueuedScript> gExecQueue;

void *gLastJob = nullptr;
void *gScriptContext = nullptr;
lua_State *gGlobalState = nullptr;
bool gAttached = false;
std::atomic<bool> gExecBusy{false};
bool gPendingRetryScheduled = false;
int64_t gLastGameStepMs = 0;
std::unordered_map<lua_State *, uint32_t> gThreadIdentities;
thread_local bool gInExec = false;

int64_t nowSteadyMs() {
    return std::chrono::duration_cast<std::chrono::milliseconds>(
               std::chrono::steady_clock::now().time_since_epoch())
        .count();
}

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
    return stripped >= 0x10000000ULL && stripped < 0x0000800000000000ULL && (stripped & 0x7ULL) == 0;
}

RawTValue *stackBase(lua_State *L) {
    return *reinterpret_cast<RawTValue **>(reinterpret_cast<uint8_t *>(L) + gAPI.off->luaStateBase);
}

RawTValue *stackTop(lua_State *L) {
    return *reinterpret_cast<RawTValue **>(reinterpret_cast<uint8_t *>(L) + gAPI.off->luaStateTop);
}

void setStackTop(lua_State *L, RawTValue *top) {
    *reinterpret_cast<RawTValue **>(reinterpret_cast<uint8_t *>(L) + gAPI.off->luaStateTop) = top;
}

RawTValue *indexToSlot(lua_State *L, int idx) {
    if (idx > 0) {
        RawTValue *b = stackBase(L);
        RawTValue *t = stackTop(L);
        RawTValue *o = b + (idx - 1);
        return (o < t) ? o : nullptr;
    }
    if (idx > -10000 && idx < 0) {
        RawTValue *t = stackTop(L);
        RawTValue *b = stackBase(L);
        RawTValue *o = t + idx;
        return (o >= b) ? o : nullptr;
    }
    return nullptr;
}

int fallbackGetTop(lua_State *L) {
    RawTValue *b = stackBase(L);
    RawTValue *t = stackTop(L);
    return static_cast<int>(t - b);
}

void fallbackPushBoolean(lua_State *L, int b) {
    RawTValue *t = stackTop(L);
    t->value = static_cast<uint64_t>(b ? 1 : 0);
    t->extra = 0;
    t->tt = AETHERIC_LUA_TBOOLEAN;
    setStackTop(L, t + 1);
}

void fallbackPushInteger(lua_State *L, int n) {
    double d = static_cast<double>(n);
    uint64_t bits = 0;
    memcpy(&bits, &d, sizeof(bits));
    RawTValue *t = stackTop(L);
    t->value = bits;
    t->extra = 0;
    t->tt = AETHERIC_LUA_TNUMBER;
    setStackTop(L, t + 1);
}

const char *fallbackToLString(lua_State *L, int idx, size_t *len) {
    RawTValue *o = indexToSlot(L, idx);
    if (!o || o->tt != AETHERIC_LUA_TSTRING || !o->value) {
        if (len) *len = 0;
        return nullptr;
    }
    uint8_t *ts = reinterpret_cast<uint8_t *>(static_cast<uintptr_t>(o->value));
    if (len) {
        *len = *reinterpret_cast<uint32_t *>(ts + 0x14);
    }
    return reinterpret_cast<const char *>(ts + gAPI.off->tstringData);
}

double fallbackToNumberX(lua_State *L, int idx, int *isnum) {
    RawTValue *o = indexToSlot(L, idx);
    if (!o || o->tt != AETHERIC_LUA_TNUMBER) {
        if (isnum) *isnum = 0;
        return 0.0;
    }
    if (isnum) *isnum = 1;
    double d = 0.0;
    memcpy(&d, &o->value, sizeof(d));
    return d;
}

int fallbackToIntegerX(lua_State *L, int idx, int *isnum) {
    int ok = 0;
    double d = fallbackToNumberX(L, idx, &ok);
    if (isnum) *isnum = ok;
    return ok ? static_cast<int>(d) : 0;
}

int fallbackIsC(lua_State *L, int idx) {
    RawTValue *o = indexToSlot(L, idx);
    if (!o || o->tt != AETHERIC_LUA_TFUNCTION || !o->value) return 0;
    return reinterpret_cast<uint8_t *>(o->value)[3] ? 1 : 0;
}

int fallbackIsL(lua_State *L, int idx) {
    RawTValue *o = indexToSlot(L, idx);
    if (!o || o->tt != AETHERIC_LUA_TFUNCTION || !o->value) return 0;
    return reinterpret_cast<uint8_t *>(o->value)[3] ? 0 : 1;
}

int fallbackToBoolean(lua_State *L, int idx) {
    RawTValue *o = indexToSlot(L, idx);
    if (!o || o->tt == AETHERIC_LUA_TNIL) return 0;
    if (o->tt == AETHERIC_LUA_TBOOLEAN) return (static_cast<uint32_t>(o->value) != 0) ? 1 : 0;
    return 1;
}

void *fallbackToUserdata(lua_State *L, int idx) {
    RawTValue *o = indexToSlot(L, idx);
    if (!o) return nullptr;
    if (o->tt == AETHERIC_LUA_TLIGHTUSERDATA) {
        return reinterpret_cast<void *>(static_cast<uintptr_t>(o->value));
    }
    if (o->tt == AETHERIC_LUA_TUSERDATA && o->value) {
        return reinterpret_cast<void *>(static_cast<uintptr_t>(o->value) + 0x10);
    }
    return nullptr;
}

size_t fallbackObjLen(lua_State *L, int idx) {
    RawTValue *o = indexToSlot(L, idx);
    if (!o || !o->value) return 0;
    if (o->tt == AETHERIC_LUA_TSTRING) {
        uint8_t *ts = reinterpret_cast<uint8_t *>(static_cast<uintptr_t>(o->value));
        return *reinterpret_cast<uint32_t *>(ts + 0x14);
    }
    if (o->tt == AETHERIC_LUA_TTABLE) {
        uint8_t *tbl = reinterpret_cast<uint8_t *>(static_cast<uintptr_t>(o->value));
        return *reinterpret_cast<uint32_t *>(tbl + gAPI.off->tableSizearray);
    }
    if (o->tt == AETHERIC_LUA_TUSERDATA) {
        uint8_t *ud = reinterpret_cast<uint8_t *>(static_cast<uintptr_t>(o->value));
        return *reinterpret_cast<uint32_t *>(ud + 0x4);
    }
    return 0;
}

int fallbackGetReadOnly(lua_State *L, int idx) {
    RawTValue *o = indexToSlot(L, idx);
    if (!o || o->tt != AETHERIC_LUA_TTABLE || !o->value) return 0;
    uint8_t *tbl = reinterpret_cast<uint8_t *>(static_cast<uintptr_t>(o->value));
    return tbl[gAPI.off->tableReadonly] ? 1 : 0;
}

int fallbackRawGetField(lua_State *L, int idx, const char *k) {
    int absIdx = (idx < 0 && idx > -10000) ? (gEnvAPI.gettop(L) + idx + 1) : idx;
    gEnvAPI.pushstring(L, k);
    return gEnvAPI.rawget(L, absIdx);
}

void fallbackRawSetField(lua_State *L, int idx, const char *k) {
    int absIdx = (idx < 0 && idx > -10000) ? (gEnvAPI.gettop(L) + idx + 1) : idx;
    gEnvAPI.pushstring(L, k);
    gEnvAPI.insert(L, -2);
    gEnvAPI.rawset(L, absIdx);
}

void fallbackSetReadOnly(lua_State *L, int idx, int enabled) {
    RawTValue *o = indexToSlot(L, idx);
    if (!o || o->tt != AETHERIC_LUA_TTABLE || !o->value) return;
    uint8_t *tbl = reinterpret_cast<uint8_t *>(static_cast<uintptr_t>(o->value));
    tbl[gAPI.off->tableReadonly] = enabled ? 1 : 0;
}

int fallbackGetMetatable(lua_State *L, int objindex) {
    RawTValue *o = indexToSlot(L, objindex);
    if (!o || !o->value) return 0;
    void *mt = nullptr;
    if (o->tt == AETHERIC_LUA_TTABLE) {
        uint8_t *tbl = reinterpret_cast<uint8_t *>(static_cast<uintptr_t>(o->value));
        mt = *reinterpret_cast<void **>(tbl + gAPI.off->tableMetatable);
    } else if (o->tt == AETHERIC_LUA_TUSERDATA) {
        uint8_t *ud = reinterpret_cast<uint8_t *>(static_cast<uintptr_t>(o->value));
        mt = *reinterpret_cast<void **>(ud + gAPI.off->udataMetatable);
    }
    if (!mt) return 0;
    RawTValue *t = stackTop(L);
    t->value = reinterpret_cast<uint64_t>(mt);
    t->extra = 0;
    t->tt = AETHERIC_LUA_TTABLE;
    setStackTop(L, t + 1);
    return 1;
}

void fallbackGetFenv(lua_State *L, int idx) {
    RawTValue *o = indexToSlot(L, idx);
    void *env = nullptr;
    if (o && o->value) {
        if (o->tt == AETHERIC_LUA_TFUNCTION) {
            uint8_t *cl = reinterpret_cast<uint8_t *>(static_cast<uintptr_t>(o->value));
            env = *reinterpret_cast<void **>(cl + gAPI.off->closureEnv);
        } else if (o->tt == AETHERIC_LUA_TTHREAD) {
            uint8_t *th = reinterpret_cast<uint8_t *>(static_cast<uintptr_t>(o->value));
            env = *reinterpret_cast<void **>(th + gAPI.off->luaStateGt);
        }
    }
    RawTValue *t = stackTop(L);
    if (env) {
        t->value = reinterpret_cast<uint64_t>(env);
        t->extra = 0;
        t->tt = AETHERIC_LUA_TTABLE;
    } else {
        t->value = 0;
        t->extra = 0;
        t->tt = AETHERIC_LUA_TNIL;
    }
    setStackTop(L, t + 1);
}

void fallbackXMove(lua_State *from, lua_State *to, int n) {
    if (from == to || n <= 0) return;
    RawTValue *fromTop = stackTop(from);
    RawTValue *toTop = stackTop(to);
    fromTop -= n;
    for (int i = 0; i < n; i++) {
        toTop[i] = fromTop[i];
    }
    setStackTop(from, fromTop);
    setStackTop(to, toTop + n);
}

int fallbackRawGetI(lua_State *L, int idx, int n) {
    if (gEnvAPI.pushinteger && gEnvAPI.rawget) {
        int absIdx = (idx > 0 || idx <= -10000) ? idx : (fallbackGetTop(L) + idx + 1);
        gEnvAPI.pushinteger(L, n);
        return gEnvAPI.rawget(L, absIdx);
    } else {
        gEnvAPI.pushnil(L);
        return AETHERIC_LUA_TNIL;
    }
}

void fallbackRawSetI(lua_State *L, int idx, int n) {
    if (gEnvAPI.pushinteger && gEnvAPI.insert && gEnvAPI.rawset) {
        int absIdx = (idx > 0 || idx <= -10000) ? idx : (fallbackGetTop(L) + idx + 1);
        gEnvAPI.pushinteger(L, n);
        gEnvAPI.insert(L, -2);
        gEnvAPI.rawset(L, absIdx);
    } else if (gEnvAPI.settop) {
        gEnvAPI.settop(L, -2);
    }
}

int fallbackGetRef(lua_State *L, int ref) {
    if (!L) return AETHERIC_LUA_TNIL;
    if (ref <= 0 || !gEnvAPI.rawgeti) {
        if (gEnvAPI.pushnil) gEnvAPI.pushnil(L);
        return AETHERIC_LUA_TNIL;
    }
    return gEnvAPI.rawgeti(L, AETHERIC_LUA_REGISTRYINDEX, ref);
}

void fallbackSetProtoCaps(lua_State *L, int idx, const uint64_t *capsPtr) {
    if (!capsPtr || !gAPI.off) return;
    RawTValue *o = indexToSlot(L, idx);
    if (!o || o->tt != AETHERIC_LUA_TFUNCTION || !o->value) return;
    uint8_t *cl = reinterpret_cast<uint8_t *>(static_cast<uintptr_t>(o->value));
    if (cl[gAPI.off->closureIsC]) return;
    uint8_t *p = *reinterpret_cast<uint8_t **>(cl + gAPI.off->closureP);
    if (!p) return;
    static const uint64_t sFullCaps = kFullCapabilities;
    const uint64_t *ptr = (*capsPtr == kFullCapabilities) ? &sFullCaps : capsPtr;
    *reinterpret_cast<const uint64_t **>(p + gAPI.off->protoCaps) = ptr;
}

struct BridgeCallS {
    void *func;
    int nresults;
};

static void bridgeSyncFCall(lua_State *L, void *ud) {
    auto *c = reinterpret_cast<BridgeCallS *>(ud);
    if (gEnvAPI.luaD_call) {
        gEnvAPI.luaD_call(L, c->func, c->nresults, 0);
    }
}

int bridgeSafePCall(lua_State *L, int nargs, int nresults, int errfunc) {
    const auto *off = gEnvAPI.offsets;
    if (!L || !off || !gEnvAPI.luaD_pcall || (!gEnvAPI.luaD_call && !gEnvAPI.luaF_call) || !gAPI.luaGetTop) {
        return 2;
    }
    int topIdx = gAPI.luaGetTop(L);
    if (topIdx < nargs + 1) {
        return 2;
    }
    uint8_t *base = reinterpret_cast<uint8_t *>(L);
    uint8_t *stack = *reinterpret_cast<uint8_t **>(base + off->luaStateStack);
    uint8_t *top = *reinterpret_cast<uint8_t **>(base + off->luaStateTop);
    uint8_t *func = top - static_cast<ptrdiff_t>(nargs + 1) * sizeof(RawTValue);
    if (!stack || !top || func < stack) {
        return 2;
    }
    ptrdiff_t oldFunc = func - stack;
    ptrdiff_t ef = 0;
    if (errfunc != 0 && gEnvAPI.toobject) {
        uint8_t *efPtr = reinterpret_cast<uint8_t *>(gEnvAPI.toobject(L, errfunc));
        if (efPtr) {
            ef = efPtr - stack;
        }
    }
    BridgeCallS c{func, nresults};
    return gEnvAPI.luaD_pcall(L, gEnvAPI.luaD_call ? bridgeSyncFCall : gEnvAPI.luaF_call, &c, oldFunc, ef);
}

int fallbackPCall(lua_State *L, int nargs, int nresults, int errfunc) {
    if (!gAPI.luaDCall || !gAPI.luaGetTop) return 2;
    (void)errfunc;
    int top = gAPI.luaGetTop(L);
    int funcIdx = top - nargs;
    if (funcIdx < 1) return 2;
    RawTValue *b = stackBase(L);
    void *func = b + (funcIdx - 1);
    gAPI.luaDCall(L, func, nresults, 1);
    return 0;
}

int fallbackRawGet(lua_State *L, int idx) {
    if (gEnvAPI.gettable) {
        return gEnvAPI.gettable(L, idx);
    }
    return AETHERIC_LUA_TNIL;
}

void fallbackRawSet(lua_State *L, int idx) {
    if (gEnvAPI.settable) {
        gEnvAPI.settable(L, idx);
    }
}

int fallbackGetUserdataTag(lua_State *L, int idx) {
    RawTValue *o = indexToSlot(L, idx);
    if (!o || o->tt != AETHERIC_LUA_TUSERDATA || !o->value) return -1;
    uint8_t *ud = reinterpret_cast<uint8_t *>(static_cast<uintptr_t>(o->value));
    return static_cast<int>(ud[0x3]);
}

static int importStepGetGlobalC(lua_State *L) {
    if (!gEnvAPI.getfield || !gEnvAPI.tolstring || !gEnvAPI.gettop || gEnvAPI.gettop(L) < 1) {
        return 0;
    }
    const char *k = gEnvAPI.tolstring(L, 1, nullptr);
    if (!k) {
        return 0;
    }
    gEnvAPI.getfield(L, AETHERIC_LUA_GLOBALSINDEX, k);
    return 1;
}

static int importStepGetFieldC(lua_State *L) {
    if (!gEnvAPI.getfield || !gEnvAPI.tolstring || !gEnvAPI.gettop || gEnvAPI.gettop(L) < 2) {
        return 0;
    }
    const char *k = gEnvAPI.tolstring(L, 2, nullptr);
    if (!k) {
        return 0;
    }
    gEnvAPI.getfield(L, 1, k);
    return 1;
}

bool resolveImportForProto(lua_State *L, const RawTValue *kPtr, uint32_t sizek, uint32_t id, RawTValue *outVal) {
    outVal->value = 0;
    outVal->extra = 0;
    outVal->tt = AETHERIC_LUA_TNIL;
    if (!L || !kPtr || !outVal || !gAPI.off || !gEnvAPI.getfield || !gEnvAPI.type) {
        return false;
    }
    int count = static_cast<int>(id >> 30);
    if (count <= 0 || count > 3) {
        return false;
    }
    uint32_t ids[3] = {
        (id >> 20) & 0x3ffU,
        (id >> 10) & 0x3ffU,
        id & 0x3ffU,
    };
    for (int i = 0; i < count; i++) {
        if (ids[i] >= sizek) {
            return false;
        }
        const RawTValue &kv = kPtr[ids[i]];
        if (kv.tt != AETHERIC_LUA_TSTRING || !kv.value) {
            return false;
        }
    }

    bool usePCall = (gEnvAPI.pushcclosurek && gEnvAPI.pcall && gEnvAPI.pushstring && gEnvAPI.tolstring && gEnvAPI.pushvalue && gEnvAPI.gettop);
    int savedTop = gAPI.luaGetTop(L);
    for (int step = 0; step < count; step++) {
        const uint8_t *tstr = reinterpret_cast<const uint8_t *>(static_cast<uintptr_t>(kPtr[ids[step]].value));
        const char *key = reinterpret_cast<const char *>(tstr + gAPI.off->tstringData);
        if (step == 0) {
            if (usePCall) {
                gEnvAPI.pushcclosurek(L, importStepGetGlobalC, "imp_g", 0, nullptr);
                gEnvAPI.pushstring(L, key);
                if (gEnvAPI.pcall(L, 1, 1, 0) != 0) {
                    gAPI.luaSetTop(L, savedTop);
                    return false;
                }
            } else {
                gEnvAPI.getfield(L, AETHERIC_LUA_GLOBALSINDEX, key);
            }
        } else {
            int topT = gEnvAPI.type(L, -1);
            if (topT != AETHERIC_LUA_TTABLE && topT != AETHERIC_LUA_TUSERDATA) {
                gAPI.luaSetTop(L, savedTop);
                return false;
            }
            if (usePCall) {
                gEnvAPI.pushcclosurek(L, importStepGetFieldC, "imp_f", 0, nullptr);
                gEnvAPI.pushvalue(L, -2);
                gEnvAPI.pushstring(L, key);
                if (gEnvAPI.pcall(L, 2, 1, 0) != 0) {
                    gAPI.luaSetTop(L, savedTop);
                    return false;
                }
            } else {
                gEnvAPI.getfield(L, -1, key);
            }
        }
        if (gEnvAPI.type(L, -1) == AETHERIC_LUA_TNIL) {
            gAPI.luaSetTop(L, savedTop);
            return false;
        }
    }

    RawTValue *resPtr = gEnvAPI.toobject ? reinterpret_cast<RawTValue *>(gEnvAPI.toobject(L, -1)) : nullptr;
    if (!resPtr) {
        RawTValue *topPtr = stackTop(L);
        resPtr = topPtr ? (topPtr - 1) : nullptr;
    }
    if (!resPtr || resPtr->tt == AETHERIC_LUA_TNIL) {
        gAPI.luaSetTop(L, savedTop);
        return false;
    }
    *outVal = *resPtr;
    gAPI.luaSetTop(L, savedTop);
    return true;
}

int bridgeDeserializeBytecode(lua_State *L, const char *chunkname, const char *data, size_t size, int envIdx) {
    if (!L || !data || size == 0 || !gAPI.off || !gAPI.luaFNewProto || !gAPI.luaFNewLclosure ||
        !gAPI.luaSNewLstr || !gAPI.luaMNew) {
        return 1;
    }
    const VersionOffsets *off = gAPI.off;
    size_t pos = 0;

    auto readByte = [&](uint8_t &out) -> bool {
        if (pos >= size) return false;
        out = static_cast<uint8_t>(data[pos++]);
        return true;
    };
    auto readU32 = [&](uint32_t &out) -> bool {
        if (pos + 4 > size) return false;
        memcpy(&out, data + pos, 4);
        pos += 4;
        return true;
    };
    auto readVarInt = [&](uint32_t &out) -> bool {
        uint32_t res = 0;
        uint32_t shift = 0;
        for (int i = 0; i < 5; i++) {
            uint8_t b = 0;
            if (!readByte(b)) return false;
            res |= static_cast<uint32_t>(b & 0x7f) << shift;
            if ((b & 0x80) == 0) {
                out = res;
                return true;
            }
            shift += 7;
        }
        return false;
    };

    uint8_t version = 0;
    if (!readByte(version) || version < 3 || version > 14) {
        return 1;
    }
    uint8_t typesVersion = 0;
    if (version >= 4) {
        if (!readByte(typesVersion)) return 1;
    }

    uint8_t *gPtr = *reinterpret_cast<uint8_t **>(reinterpret_cast<uint8_t *>(L) + off->luaStateGlobal);
    struct ScopedGCPause {
        uint64_t *threshPtr;
        uint8_t *stoppedPtr;
        uint64_t savedThresh;
        uint8_t savedStopped;
        explicit ScopedGCPause(uint8_t *g, const VersionOffsets *offsets)
            : threshPtr((g && offsets) ? reinterpret_cast<uint64_t *>(g + offsets->globalGcThreshold) : nullptr),
              stoppedPtr((g && offsets) ? (g + offsets->globalGcStopped) : nullptr),
              savedThresh(0),
              savedStopped(0) {
            if (threshPtr) {
                savedThresh = *threshPtr;
                *threshPtr = UINT64_MAX;
            }
            if (stoppedPtr) {
                savedStopped = *stoppedPtr;
                *stoppedPtr = 1;
            }
        }
        ~ScopedGCPause() {
            if (stoppedPtr) {
                *stoppedPtr = savedStopped;
            }
            if (threshPtr) {
                *threshPtr = savedThresh;
            }
        }
    } gcPause(gPtr, off);

    uint32_t stringCount = 0;
    if (!readVarInt(stringCount)) return 1;
    std::vector<void *> strings(stringCount, nullptr);
    for (uint32_t i = 0; i < stringCount; i++) {
        uint32_t slen = 0;
        if (!readVarInt(slen) || pos + slen > size) return 1;
        strings[i] = gAPI.luaSNewLstr(L, data + pos, slen);
        pos += slen;
    }

    auto readString = [&]() -> void * {
        uint32_t idx = 0;
        if (!readVarInt(idx) || idx == 0 || idx > stringCount) return nullptr;
        return strings[idx - 1];
    };

    while (true) {
        uint8_t utTag = 0;
        if (!readByte(utTag)) return 1;
        if (utTag == 0) break;
        uint32_t utName = 0;
        if (!readVarInt(utName)) return 1;
    }

    void *source = gAPI.luaSNewLstr(L, chunkname ? chunkname : "=Aetheric", strlen(chunkname ? chunkname : "=Aetheric"));
    uint8_t memcat = *reinterpret_cast<uint8_t *>(reinterpret_cast<uint8_t *>(L) + off->luaStateActivememcat);

    uint32_t protoCount = 0;
    if (!readVarInt(protoCount) || protoCount == 0) return 1;
    std::vector<uint8_t *> protos(protoCount, nullptr);
    for (uint32_t i = 0; i < protoCount; i++) {
        protos[i] = reinterpret_cast<uint8_t *>(gAPI.luaFNewProto(L));
        if (!protos[i]) return 1;
    }

    void *envPtr = nullptr;
    if (envIdx != 0) {
        RawTValue *eo = indexToSlot(L, envIdx);
        if (eo && eo->tt == AETHERIC_LUA_TTABLE) {
            envPtr = reinterpret_cast<void *>(static_cast<uintptr_t>(eo->value));
        }
    }
    if (!envPtr) {
        envPtr = *reinterpret_cast<void **>(reinterpret_cast<uint8_t *>(L) + off->luaStateGt);
    }

    for (uint32_t i = 0; i < protoCount; i++) {
        size_t protoEnd = size;
        if (version >= 12) {
            uint32_t protoBytes = 0;
            if (!readVarInt(protoBytes) || pos + protoBytes > size) return 1;
            protoEnd = pos + protoBytes;
        }

        uint8_t *p = protos[i];
        *reinterpret_cast<void **>(p + off->protoSource) = source;
        if (off->protoMaxstacksize) p[off->protoMaxstacksize] = 0;

        uint8_t maxstacksize = 0, numparams = 0, nups = 0, isvararg = 0;
        if (!readByte(maxstacksize) || !readByte(numparams) || !readByte(nups) || !readByte(isvararg)) return 1;
        if (off->protoMaxstacksize) p[off->protoMaxstacksize] = maxstacksize;
        p[off->protoNumparams] = numparams;
        p[off->protoNups] = nups;
        p[off->protoIsVararg] = isvararg;

        uint8_t flags = 0;
        if (version >= 4) {
            if (!readByte(flags)) return 1;
            if (off->protoFlags) p[off->protoFlags] = flags;
        }
        if (typesVersion >= 1) {
            uint32_t typeinfoSize = 0;
            if (!readVarInt(typeinfoSize) || pos + typeinfoSize > protoEnd) return 1;
            pos += typeinfoSize;
        }

        uint32_t sizecode = 0;
        if (!readVarInt(sizecode) || pos + static_cast<size_t>(sizecode) * 4 > protoEnd) return 1;
        uint32_t *codePtr = sizecode
            ? reinterpret_cast<uint32_t *>(gAPI.luaMNew(L, static_cast<size_t>(sizecode) * 4, memcat))
            : nullptr;
        if (sizecode && !codePtr) return 1;
        if (sizecode) {
            memcpy(codePtr, data + pos, static_cast<size_t>(sizecode) * 4);
            pos += static_cast<size_t>(sizecode) * 4;
            for (uint32_t pc = 0; pc < sizecode;) {
                uint32_t insn = codePtr[pc];
                uint8_t encOp = static_cast<uint8_t>(insn & 0xffu);
                uint8_t rawOp = static_cast<uint8_t>(encOp * 203u);
                int opLen = Luau::getOpLength(static_cast<LuauOpcode>(rawOp));
                if (opLen < 1) opLen = 1;
                uint8_t decOp = gAPI.opcodeTable ? gAPI.opcodeTable[encOp] : encOp;
                codePtr[pc] = (insn & ~0xffu) | static_cast<uint32_t>(decOp);
                if (rawOp == LOP_CALLFB && pc + 1u < sizecode && gAPI.opcodeTable) {
                    codePtr[pc] = (insn & ~0xffu) | gAPI.opcodeTable[static_cast<uint8_t>(LOP_CALL * 227u)];
                    codePtr[pc + 1u] = gAPI.opcodeTable[static_cast<uint8_t>(LOP_NOP * 227u)];
                } else if (rawOp == LOP_CONSTRUCT && pc + 1u < sizecode) {
                    codePtr[pc + 1u] = 0xFFFFFFFFu;
                }
                pc += static_cast<uint32_t>(opLen);
            }
        }
        if (off->protoCaps) {
            *reinterpret_cast<const uint64_t **>(p + off->protoCaps) = &kFullCapabilities;
        }
        *reinterpret_cast<uint32_t **>(p + off->protoCode) = codePtr;
        if (off->protoCodeEntry) {
            *reinterpret_cast<void **>(p + off->protoCodeEntry) = codePtr;
        }
        *reinterpret_cast<uint32_t *>(p + off->protoSizeCode) = sizecode;

        uint32_t sizek = 0;
        if (!readVarInt(sizek)) return 1;
        RawTValue *kPtr = sizek
            ? reinterpret_cast<RawTValue *>(gAPI.luaMNew(L, static_cast<size_t>(sizek) * sizeof(RawTValue), memcat))
            : nullptr;
        if (kPtr) {
            memset(kPtr, 0, static_cast<size_t>(sizek) * sizeof(RawTValue));
        }
        *reinterpret_cast<RawTValue **>(p + off->protoK) = kPtr;
        *reinterpret_cast<uint32_t *>(p + off->protoSizeK) = sizek;

        for (uint32_t k = 0; k < sizek; k++) {
            uint8_t kt = 0;
            if (!readByte(kt)) return 1;
            RawTValue *tv = &kPtr[k];
            tv->value = 0;
            tv->extra = 0;
            tv->tt = AETHERIC_LUA_TNIL;
            switch (kt) {
                case 0:
                    tv->tt = AETHERIC_LUA_TNIL;
                    break;
                case 1: {
                    uint8_t b = 0;
                    if (!readByte(b)) return 1;
                    tv->value = static_cast<uint64_t>(b ? 1 : 0);
                    tv->tt = AETHERIC_LUA_TBOOLEAN;
                    break;
                }
                case 2: {
                    if (pos + 8 > protoEnd) return 1;
                    uint64_t bits = 0;
                    memcpy(&bits, data + pos, 8);
                    pos += 8;
                    tv->value = bits;
                    tv->tt = AETHERIC_LUA_TNUMBER;
                    break;
                }
                case 3: {
                    void *s = readString();
                    if (s) {
                        tv->value = reinterpret_cast<uint64_t>(s);
                        tv->tt = AETHERIC_LUA_TSTRING;
                    }
                    break;
                }
                case 4: {
                    uint32_t impId = 0;
                    if (!readU32(impId)) return 1;
                    resolveImportForProto(L, kPtr, sizek, impId, tv);
                    break;
                }
                case 5: {
                    uint32_t tlen = 0;
                    if (!readVarInt(tlen)) return 1;
                    if (gEnvAPI.createtable && gEnvAPI.pushnil && gEnvAPI.toobject && gEnvAPI.rawset) {
                        gEnvAPI.createtable(L, 0, static_cast<int>(tlen));
                        int tblIdx = gEnvAPI.gettop(L);
                        for (uint32_t e = 0; e < tlen; e++) {
                            uint32_t keyIdx = 0;
                            if (!readVarInt(keyIdx)) {
                                gAPI.luaSetTop(L, -2);
                                return 1;
                            }
                            if (keyIdx < sizek) {
                                gEnvAPI.pushnil(L);
                                auto *kTv = reinterpret_cast<RawTValue *>(gEnvAPI.toobject(L, -1));
                                if (kTv) *kTv = kPtr[keyIdx];
                                gEnvAPI.pushnil(L);
                                auto *vTv = reinterpret_cast<RawTValue *>(gEnvAPI.toobject(L, -1));
                                if (vTv) {
                                    vTv->value = 0;
                                    vTv->extra = 0;
                                    vTv->tt = AETHERIC_LUA_TNUMBER;
                                }
                                gEnvAPI.rawset(L, tblIdx);
                            }
                        }
                        auto *tblTv = reinterpret_cast<RawTValue *>(gEnvAPI.toobject(L, -1));
                        if (tblTv) {
                            *tv = *tblTv;
                        }
                        gAPI.luaSetTop(L, -2);
                    } else {
                        for (uint32_t e = 0; e < tlen; e++) {
                            uint32_t keyIdx = 0;
                            if (!readVarInt(keyIdx)) return 1;
                        }
                    }
                    break;
                }
                case 6: {
                    uint32_t fid = 0;
                    if (!readVarInt(fid) || fid >= protoCount) return 1;
                    uint8_t cnups = protos[fid][off->protoNups];
                    void *cl = gAPI.luaFNewLclosure(L, static_cast<int>(cnups), envPtr, protos[fid]);
                    if (cl) {
                        uint8_t *subBytes = reinterpret_cast<uint8_t *>(cl);
                        for (uint8_t u = 0; u < cnups; u++) {
                            auto *uTv = reinterpret_cast<RawTValue *>(subBytes + off->closureLUprefs) + u;
                            uTv->value = 0;
                            uTv->extra = 0;
                            uTv->tt = AETHERIC_LUA_TNIL;
                        }
                        tv->value = reinterpret_cast<uint64_t>(cl);
                        tv->tt = AETHERIC_LUA_TFUNCTION;
                        if (gEnvAPI.pushnil && gEnvAPI.toobject) {
                            gEnvAPI.pushnil(L);
                            auto *cTv = reinterpret_cast<RawTValue *>(gEnvAPI.toobject(L, -1));
                            if (cTv) {
                                *cTv = *tv;
                                gAPI.setProtoCaps(L, -1, &kFullCapabilities);
                            }
                            gAPI.luaSetTop(L, -2);
                        }
                    }
                    break;
                }
                case 7: {
                    if (pos + 16 > protoEnd) return 1;
                    float vec[4] = {};
                    memcpy(vec, data + pos, 16);
                    pos += 16;
                    memcpy(&tv->value, vec, 8);
                    memcpy(&tv->extra, &vec[2], 4);
                    tv->tt = AETHERIC_LUA_TVECTOR;
                    break;
                }
                case 8: {
                    uint32_t tlen = 0;
                    if (!readVarInt(tlen)) return 1;
                    if (gEnvAPI.createtable && gEnvAPI.pushnil && gEnvAPI.toobject && gEnvAPI.rawset) {
                        gEnvAPI.createtable(L, 0, static_cast<int>(tlen));
                        int tblIdx = gEnvAPI.gettop(L);
                        for (uint32_t te = 0; te < tlen; te++) {
                            uint32_t keyIdx = 0;
                            uint32_t valIdx = 0;
                            if (!readVarInt(keyIdx) || !readU32(valIdx)) {
                                gAPI.luaSetTop(L, -2);
                                return 1;
                            }
                            if (keyIdx < sizek && (valIdx < sizek || valIdx == 0xFFFFFFFFu)) {
                                gEnvAPI.pushnil(L);
                                auto *kTv = reinterpret_cast<RawTValue *>(gEnvAPI.toobject(L, -1));
                                if (kTv) *kTv = kPtr[keyIdx];
                                gEnvAPI.pushnil(L);
                                auto *vTv = reinterpret_cast<RawTValue *>(gEnvAPI.toobject(L, -1));
                                if (vTv) {
                                    if (valIdx < sizek) {
                                        *vTv = kPtr[valIdx];
                                    } else {
                                        vTv->value = 0;
                                        vTv->extra = 0;
                                        vTv->tt = AETHERIC_LUA_TNUMBER;
                                    }
                                }
                                gEnvAPI.rawset(L, tblIdx);
                            }
                        }
                        auto *tblTv = reinterpret_cast<RawTValue *>(gEnvAPI.toobject(L, -1));
                        if (tblTv) {
                            *tv = *tblTv;
                        }
                        gAPI.luaSetTop(L, -2);
                    } else {
                        for (uint32_t te = 0; te < tlen; te++) {
                            uint32_t keyIdx = 0, valIdx = 0;
                            if (!readVarInt(keyIdx) || !readU32(valIdx)) return 1;
                        }
                    }
                    break;
                }
                case 11: {
                    if (pos + 32 > protoEnd) return 1;
                    double dvec[4] = {};
                    memcpy(dvec, data + pos, 32);
                    pos += 32;
                    float fvec[3] = {static_cast<float>(dvec[0]), static_cast<float>(dvec[1]), static_cast<float>(dvec[2])};
                    memcpy(&tv->value, fvec, 8);
                    memcpy(&tv->extra, &fvec[2], 4);
                    tv->tt = AETHERIC_LUA_TVECTOR;
                    break;
                }
                default:
                    return 1;
            }
        }

        uint32_t sizep = 0;
        if (!readVarInt(sizep)) return 1;
        void **pPtr = sizep
            ? reinterpret_cast<void **>(gAPI.luaMNew(L, static_cast<size_t>(sizep) * sizeof(void *), memcat))
            : nullptr;
        *reinterpret_cast<void ***>(p + off->protoP) = pPtr;
        *reinterpret_cast<uint32_t *>(p + off->protoSizeP) = sizep;
        for (uint32_t c = 0; c < sizep; c++) {
            uint32_t fid = 0;
            if (!readVarInt(fid) || fid >= protoCount) return 1;
            pPtr[c] = protos[fid];
        }

        uint32_t linedefined = 0;
        if (!readVarInt(linedefined)) return 1;
        *reinterpret_cast<uint32_t *>(p + off->protoLinedefined) = linedefined;
        void *dbgName = readString();
        *reinterpret_cast<void **>(p + off->protoDebugname) = dbgName;

        uint8_t hasLineinfo = 0;
        if (readByte(hasLineinfo) && hasLineinfo) {
            uint8_t linegaplog2 = 0;
            if (!readByte(linegaplog2)) return 1;
            p[off->protoLinegaplog2] = linegaplog2;
            uint32_t intervals = sizecode ? (((sizecode - 1) >> linegaplog2) + 1) : 0;
            uint32_t alignedCode = (sizecode + 3u) & ~3u;
            uint32_t totalBytes = alignedCode + intervals * 4u;
            if (pos + sizecode + static_cast<size_t>(intervals) * 4 > protoEnd) return 1;
            uint8_t *liBuf = totalBytes
                ? reinterpret_cast<uint8_t *>(gAPI.luaMNew(L, totalBytes, memcat))
                : nullptr;
            uint8_t *li = liBuf;
            int32_t *absli = liBuf ? reinterpret_cast<int32_t *>(liBuf + alignedCode) : nullptr;
            uint8_t lastOff = 0;
            for (uint32_t liIdx = 0; liIdx < sizecode; liIdx++) {
                lastOff = static_cast<uint8_t>(lastOff + static_cast<uint8_t>(data[pos++]));
                if (li) li[liIdx] = lastOff;
            }
            int32_t lastLine = 0;
            for (uint32_t ai = 0; ai < intervals; ai++) {
                int32_t delta = 0;
                memcpy(&delta, data + pos, 4);
                pos += 4;
                lastLine += delta;
                if (absli) absli[ai] = lastLine;
            }
            *reinterpret_cast<uint8_t **>(p + off->protoLineinfo) = li;
            if (off->protoAbslineinfo) *reinterpret_cast<int32_t **>(p + off->protoAbslineinfo) = absli;
            if (off->protoSizeLineinfo) *reinterpret_cast<uint32_t *>(p + off->protoSizeLineinfo) = totalBytes;
        }

        uint8_t hasDebuginfo = 0;
        if (!readByte(hasDebuginfo)) return 1;
        if (hasDebuginfo) {
            uint32_t sizelocvars = 0;
            if (!readVarInt(sizelocvars)) return 1;
            for (uint32_t lv = 0; lv < sizelocvars; lv++) {
                (void)readString();
                uint32_t a = 0, b = 0;
                uint8_t reg = 0;
                if (!readVarInt(a) || !readVarInt(b) || !readByte(reg)) return 1;
            }
            uint32_t sizeupvalues = 0;
            if (!readVarInt(sizeupvalues)) return 1;
            void **uvPtr = sizeupvalues
                ? reinterpret_cast<void **>(gAPI.luaMNew(L, static_cast<size_t>(sizeupvalues) * sizeof(void *), memcat))
                : nullptr;
            if (uvPtr && off->protoUpvalues) *reinterpret_cast<void ***>(p + off->protoUpvalues) = uvPtr;
            if (off->protoSizeUpvalues) *reinterpret_cast<uint32_t *>(p + off->protoSizeUpvalues) = sizeupvalues;
            for (uint32_t uv = 0; uv < sizeupvalues; uv++) {
                void *s = readString();
                if (uvPtr) uvPtr[uv] = s;
            }
        }
        if (version >= 12) {
            pos = protoEnd;
        }
    }

    uint32_t mainId = 0;
    if (!readVarInt(mainId) || mainId >= protoCount) return 1;
    void *mainProto = protos[mainId];

    void *cl = gAPI.luaFNewLclosure(L, 0, envPtr, mainProto);
    if (!cl) return 1;

    if (gEnvAPI.pushnil && gEnvAPI.toobject) {
        gEnvAPI.pushnil(L);
        RawTValue *t = reinterpret_cast<RawTValue *>(gEnvAPI.toobject(L, -1));
        if (t) {
            t->value = reinterpret_cast<uint64_t>(cl);
            t->extra = 0;
            t->tt = AETHERIC_LUA_TFUNCTION;
        }
    } else {
        RawTValue *t = stackTop(L);
        t->value = reinterpret_cast<uint64_t>(cl);
        t->extra = 0;
        t->tt = AETHERIC_LUA_TFUNCTION;
        setStackTop(L, t + 1);
    }
    return 0;
}

struct CompileJob {
    const char *source;
    size_t sourceLen;
    std::string *outBytecode;
    std::string *outError;
    bool ok;
};

void compileForRobloxOnce(CompileJob *job, const char *psrc, size_t plen) {
    Luau::Allocator allocator;
    Luau::AstNameTable names(allocator);
    Luau::ParseOptions parseOptions;
    Luau::ParseResult parseResult = Luau::Parser::parse(psrc, plen, names, allocator, parseOptions);
    if (!parseResult.errors.empty()) {
        const Luau::ParseError &err = parseResult.errors.front();
        *job->outError = ":" + std::to_string(err.getLocation().begin.line + 1) + ": " + err.what();
        job->ok = false;
        return;
    }
    try {
        Luau::CompileOptions opts;
        opts.optimizationLevel = 1;
        opts.debugLevel = plen > 131072 ? 1 : 2;
        opts.typeInfoLevel = 0;
        opts.coverageLevel = 0;

        Luau::BytecodeBuilder bcb;
        bcb.setEncodeRobloxOpcodes(true);
        Luau::compileOrThrow(bcb, parseResult, names, opts);
        *job->outBytecode = bcb.getBytecode();
        if (job->outBytecode->empty()) {
            *job->outError = "compile failed";
            job->ok = false;
            return;
        }
        job->ok = true;
    } catch (const Luau::CompileError &e) {
        *job->outError = ":" + std::to_string(e.getLocation().begin.line + 1) + ": " + e.what();
        job->ok = false;
    } catch (const std::exception &e) {
        *job->outError = e.what();
        job->ok = false;
    }
}

void compileForRobloxCore(CompileJob *job) {
    const char *src = job->source;
    size_t len = job->sourceLen;
    if (len >= 3 && static_cast<unsigned char>(src[0]) == 0xEF &&
        static_cast<unsigned char>(src[1]) == 0xBB && static_cast<unsigned char>(src[2]) == 0xBF) {
        src += 3;
        len -= 3;
    }
    while (len > 0 && src[len - 1] == '\0') {
        len--;
    }
    std::string inst;
    if (len > 16384 && aethInstrument(src, len, inst)) {
        compileForRobloxOnce(job, inst.data(), inst.size());
        if (job->ok) return;
        job->outError->clear();
        job->outBytecode->clear();
    }
    compileForRobloxOnce(job, src, len);
}

void *compileForRobloxThreadEntry(void *arg) {
    compileForRobloxCore(reinterpret_cast<CompileJob *>(arg));
    return nullptr;
}

bool compileForRoblox(const char *source, size_t sourceLen, std::string &outBytecode, std::string &outError) {
    if (!source || sourceLen == 0) {
        outError = "empty source";
        return false;
    }
    CompileJob job{source, sourceLen, &outBytecode, &outError, false};
    if (sourceLen > 4096) {
        pthread_attr_t attr;
        if (pthread_attr_init(&attr) == 0) {
            pthread_attr_setstacksize(&attr, sourceLen > 65536 ? (16u * 1024u * 1024u) : (8u * 1024u * 1024u));
            pthread_t tid = 0;
            int rc = pthread_create(&tid, &attr, compileForRobloxThreadEntry, &job);
            pthread_attr_destroy(&attr);
            if (rc == 0 && tid) {
                pthread_join(tid, nullptr);
                return job.ok;
            }
        }
    }
    compileForRobloxCore(&job);
    return job.ok;
}

std::string luaLongBracketEncode(const std::string &s) {
    int eqCount = 0;
    while (true) {
        std::string closeTok = "]" + std::string(static_cast<size_t>(eqCount), '=') + "]";
        if (s.find(closeTok) == std::string::npos) {
            break;
        }
        eqCount++;
    }
    std::string eq(static_cast<size_t>(eqCount), '=');
    return "[" + eq + "[\n" + s + "]" + eq + "]";
}

std::string preprocessHttpLoadstrings(const std::string &source, std::string *outError) {
    if (source.empty()) {
        return source;
    }
    std::unordered_map<std::string, std::string> cache;
    std::regex standaloneRx(
        "^\\s*loadstring\\s*\\(\\s*(?:game\\s*:\\s*HttpGet(?:Async)?|httpget)\\s*\\(\\s*[\"'](https?://[^\"']+)[\"']\\s*(?:,\\s*(?:true|false)\\s*)?\\)\\s*\\)\\s*(?:\\(\\s*\\))?\\s*;?\\s*$",
        std::regex_constants::icase);
    std::regex inlineRx(
        "(?:game\\s*:\\s*HttpGet(?:Async)?|httpget)\\s*\\(\\s*[\"'](https?://[^\"']+)[\"']\\s*(?:,\\s*(?:true|false)\\s*)?\\)",
        std::regex_constants::icase);

    std::string current = source;
    for (int pass = 0; pass < 3; pass++) {
        if (current.size() > 32768) {
            return current;
        }
        std::smatch m;
        if (std::regex_match(current, m, standaloneRx) && m.size() >= 2) {
            std::string url = m[1].str();
            std::string lowerUrl = url;
            for (char &ch : lowerUrl) ch = static_cast<char>(tolower(static_cast<unsigned char>(ch)));
            if (lowerUrl.find("luarmor.net") != std::string::npos) {
                return current;
            }
            auto it = cache.find(url);
            if (it == cache.end()) {
                ModMenuManager::appendLog("System: Fetching " + url);
                AethericHTTPResponse resp = AethericNetworking::performRequest(url, "GET", {}, "");
                if (!resp.success || resp.body.empty()) {
                    if (outError) {
                        *outError = "HTTP fetch failed (status " + std::to_string(resp.statusCode) + ")";
                    }
                    return "";
                }
                ModMenuManager::appendLog("System: Loaded " + std::to_string(resp.body.size()) + " bytes from URL");
                cache[url] = resp.body;
                current = resp.body;
            } else {
                current = it->second;
            }
            continue;
        }
        break;
    }

    if (current.size() > 32768) {
        return current;
    }
    std::string rewritten;
    std::sregex_iterator begin(current.begin(), current.end(), inlineRx);
    std::sregex_iterator end;
    if (begin == end) {
        return current;
    }

    std::vector<std::string> urls;
    for (auto it = begin; it != end; ++it) {
        std::string u = (*it)[1].str();
        std::string lu = u;
        for (char &ch : lu) ch = static_cast<char>(tolower(static_cast<unsigned char>(ch)));
        if (lu.find("luarmor.net") != std::string::npos) continue;
        if (cache.find(u) == cache.end() && std::find(urls.begin(), urls.end(), u) == urls.end()) {
            urls.push_back(u);
        }
    }
    if (urls.size() > 1) {
        std::vector<std::string> bodies(urls.size());
        std::vector<std::thread> ts;
        for (size_t i = 0; i < urls.size(); i++) {
            ts.emplace_back([&urls, &bodies, i]() {
                AethericHTTPResponse r = AethericNetworking::performRequest(urls[i], "GET", {}, "");
                if (r.success && !r.body.empty()) {
                    bodies[i] = r.body;
                }
            });
        }
        for (auto &t : ts) {
            t.join();
        }
        for (size_t i = 0; i < urls.size(); i++) {
            if (!bodies[i].empty()) {
                cache[urls[i]] = bodies[i];
            }
        }
    }

    size_t lastPos = 0;
    for (auto it = begin; it != end; ++it) {
        const std::smatch &m = *it;
        rewritten.append(current, lastPos, static_cast<size_t>(m.position()) - lastPos);
        std::string url = m[1].str();
        std::string lu = url;
        for (char &ch : lu) ch = static_cast<char>(tolower(static_cast<unsigned char>(ch)));
        if (lu.find("luarmor.net") != std::string::npos) {
            rewritten.append(current, static_cast<size_t>(m.position()), static_cast<size_t>(m.length()));
            lastPos = static_cast<size_t>(m.position() + m.length());
            continue;
        }
        auto cit = cache.find(url);
        std::string body;
        if (cit == cache.end()) {
            ModMenuManager::appendLog("System: Fetching " + url);
            AethericHTTPResponse resp = AethericNetworking::performRequest(url, "GET", {}, "");
            if (!resp.success || resp.body.empty()) {
                rewritten.append(current, static_cast<size_t>(m.position()), static_cast<size_t>(m.length()));
                lastPos = static_cast<size_t>(m.position() + m.length());
                continue;
            }
            ModMenuManager::appendLog("System: Loaded " + std::to_string(resp.body.size()) + " bytes from URL");
            cache[url] = resp.body;
            body = resp.body;
        } else {
            body = cit->second;
        }
        rewritten += luaLongBracketEncode(body);
        lastPos = static_cast<size_t>(m.position() + m.length());
    }
    rewritten.append(current, lastPos, current.size() - lastPos);
    return rewritten;
}

uint32_t bridgeGetIdentity(lua_State *L) {
    if (!L || !gAPI.luaGetThreadData || !gAPI.off) {
        return 8;
    }
    uint8_t *extra = reinterpret_cast<uint8_t *>(gAPI.luaGetThreadData(L));
    if (isPlausiblePtr(reinterpret_cast<uintptr_t>(extra))) {
        if (gAPI.off->extraIdentity) {
            return *reinterpret_cast<uint32_t *>(extra + gAPI.off->extraIdentity);
        }
        uint64_t caps = *reinterpret_cast<uint64_t *>(extra + gAPI.off->extraCapabilities);
        return (caps == kFullCapabilities || (caps & 0x3fULL) == 0x3fULL) ? 8u : 2u;
    }
    std::lock_guard<std::mutex> lock(gBridgeLock);
    auto it = gThreadIdentities.find(L);
    if (it != gThreadIdentities.end()) {
        return it->second;
    }
    return 2;
}

void bridgeSetIdentity(lua_State *L, uint32_t identity) {
    if (!L) {
        return;
    }
    if (gAPI.luaGetThreadData && gAPI.off && gAPI.off->extraIdentity) {
        uint8_t *extra = reinterpret_cast<uint8_t *>(gAPI.luaGetThreadData(L));
        if (isPlausiblePtr(reinterpret_cast<uintptr_t>(extra))) {
            *reinterpret_cast<uint32_t *>(extra + gAPI.off->extraIdentity) = identity;
        }
    }
    std::lock_guard<std::mutex> lock(gBridgeLock);
    gThreadIdentities[L] = identity;
}

uint64_t bridgeGetCapabilities(lua_State *L) {
    if (!L || !gAPI.luaGetThreadData || !gAPI.off) {
        return 0;
    }
    uint8_t *extra = reinterpret_cast<uint8_t *>(gAPI.luaGetThreadData(L));
    if (!isPlausiblePtr(reinterpret_cast<uintptr_t>(extra))) {
        return 0;
    }
    return *reinterpret_cast<uint64_t *>(extra + gAPI.off->extraCapabilities);
}

void bridgeSetCapabilities(lua_State *L, uint64_t caps) {
    if (!L || !gAPI.luaGetThreadData || !gAPI.off) {
        return;
    }
    uint8_t *extra = reinterpret_cast<uint8_t *>(gAPI.luaGetThreadData(L));
    if (!isPlausiblePtr(reinterpret_cast<uintptr_t>(extra))) {
        return;
    }
    *reinterpret_cast<uint64_t *>(extra + gAPI.off->extraCapabilities) = caps;
}

void populateEnvAPI(uintptr_t base, const VersionOffsets *off) {
    auto at = [base](uintptr_t rva) -> uintptr_t {
        return rva ? (base + rva) : 0;
    };
    memset(&gEnvAPI, 0, sizeof(gEnvAPI));
    gEnvAPI.slide = static_cast<intptr_t>(base);
    gEnvAPI.offsets = off;
    gEnvAPI.toobject = reinterpret_cast<decltype(gEnvAPI.toobject)>(at(off->luaAToObject));
    gEnvAPI.newthread = gAPI.luaNewThread;
    gEnvAPI.xpush = reinterpret_cast<decltype(gEnvAPI.xpush)>(at(off->luaXPush));
    gEnvAPI.gettop = gAPI.luaGetTop;
    gEnvAPI.settop = gAPI.luaSetTop;
    gEnvAPI.remove = reinterpret_cast<decltype(gEnvAPI.remove)>(at(off->luaRemove));
    gEnvAPI.insert = reinterpret_cast<decltype(gEnvAPI.insert)>(at(off->luaInsert));
    gEnvAPI.replace = gAPI.luaReplace;
    gEnvAPI.pushvalue = reinterpret_cast<decltype(gEnvAPI.pushvalue)>(at(off->luaPushValue));
    gEnvAPI.type = reinterpret_cast<decltype(gEnvAPI.type)>(at(off->luaType));
    gEnvAPI.typename_fn = reinterpret_cast<decltype(gEnvAPI.typename_fn)>(at(off->luaTypename));
    gEnvAPI.iscfunction = fallbackIsC;
    gEnvAPI.isLfunction = fallbackIsL;
    gEnvAPI.tonumberx = off->luaToNumberX ? reinterpret_cast<decltype(gEnvAPI.tonumberx)>(at(off->luaToNumberX)) : fallbackToNumberX;
    gEnvAPI.tointegerx = off->luaToIntegerX ? reinterpret_cast<decltype(gEnvAPI.tointegerx)>(at(off->luaToIntegerX)) : fallbackToIntegerX;
    gEnvAPI.toboolean = off->luaToBoolean ? reinterpret_cast<decltype(gEnvAPI.toboolean)>(at(off->luaToBoolean)) : fallbackToBoolean;
    gEnvAPI.tolstring = gAPI.luaToLString;
    gEnvAPI.objlen = off->luaObjLen ? reinterpret_cast<decltype(gEnvAPI.objlen)>(at(off->luaObjLen)) : fallbackObjLen;
    gEnvAPI.tocfunction = reinterpret_cast<decltype(gEnvAPI.tocfunction)>(at(off->luaToCFunction));
    gEnvAPI.touserdata = off->luaToUserdata ? reinterpret_cast<decltype(gEnvAPI.touserdata)>(at(off->luaToUserdata)) : fallbackToUserdata;
    gEnvAPI.touserdatatagged = reinterpret_cast<decltype(gEnvAPI.touserdatatagged)>(at(off->luaToUserdataTagged));
    gEnvAPI.newuserdatataggedwithmetatable = reinterpret_cast<decltype(gEnvAPI.newuserdatataggedwithmetatable)>(at(off->luaNewUserdataTaggedMetatable));
    gEnvAPI.pushnil = reinterpret_cast<decltype(gEnvAPI.pushnil)>(at(off->luaPushNil));
    gEnvAPI.pushnumber = reinterpret_cast<decltype(gEnvAPI.pushnumber)>(at(off->luaPushNumber));
    gEnvAPI.pushinteger = off->luaPushInteger ? reinterpret_cast<decltype(gEnvAPI.pushinteger)>(at(off->luaPushInteger)) : fallbackPushInteger;
    gEnvAPI.pushlstring = reinterpret_cast<decltype(gEnvAPI.pushlstring)>(at(off->luaPushLString));
    gEnvAPI.pushstring = reinterpret_cast<decltype(gEnvAPI.pushstring)>(at(off->luaPushString));
    gEnvAPI.pushcclosurek = reinterpret_cast<decltype(gEnvAPI.pushcclosurek)>(at(off->luaPushCClosureK));
    gEnvAPI.pushboolean = off->luaPushBoolean ? reinterpret_cast<decltype(gEnvAPI.pushboolean)>(at(off->luaPushBoolean)) : fallbackPushBoolean;
    gEnvAPI.pushlightuserdata = reinterpret_cast<decltype(gEnvAPI.pushlightuserdata)>(at(off->luaPushLightUserdata));
    gEnvAPI.pushthread = reinterpret_cast<decltype(gEnvAPI.pushthread)>(at(off->luaPushThread));
    gEnvAPI.gettable = reinterpret_cast<decltype(gEnvAPI.gettable)>(at(off->luaGetTable));
    gEnvAPI.getfield = reinterpret_cast<decltype(gEnvAPI.getfield)>(at(off->luaGetField));
    gEnvAPI.rawgetfield = off->luaRawGetField ? reinterpret_cast<decltype(gEnvAPI.rawgetfield)>(at(off->luaRawGetField)) : fallbackRawGetField;
    gEnvAPI.rawget = off->luaRawGet ? reinterpret_cast<decltype(gEnvAPI.rawget)>(at(off->luaRawGet)) : fallbackRawGet;
    gEnvAPI.rawgeti = off->luaRawGetI ? reinterpret_cast<decltype(gEnvAPI.rawgeti)>(at(off->luaRawGetI)) : fallbackRawGetI;
    gEnvAPI.createtable = reinterpret_cast<decltype(gEnvAPI.createtable)>(at(off->luaCreateTable));
    gEnvAPI.setreadonly = off->luaSetReadOnly ? reinterpret_cast<decltype(gEnvAPI.setreadonly)>(at(off->luaSetReadOnly)) : fallbackSetReadOnly;
    gEnvAPI.getreadonly = off->luaGetReadOnly ? reinterpret_cast<decltype(gEnvAPI.getreadonly)>(at(off->luaGetReadOnly)) : fallbackGetReadOnly;
    gEnvAPI.setsafeenv = reinterpret_cast<decltype(gEnvAPI.setsafeenv)>(at(off->luaSetSafeEnv));
    gEnvAPI.getmetatable = off->luaGetMetatable ? reinterpret_cast<decltype(gEnvAPI.getmetatable)>(at(off->luaGetMetatable)) : fallbackGetMetatable;
    gEnvAPI.getfenv = off->luaGetFenv ? reinterpret_cast<decltype(gEnvAPI.getfenv)>(at(off->luaGetFenv)) : fallbackGetFenv;
    gEnvAPI.settable = reinterpret_cast<decltype(gEnvAPI.settable)>(at(off->luaSetTable));
    gEnvAPI.setfield = reinterpret_cast<decltype(gEnvAPI.setfield)>(at(off->luaSetField));
    gEnvAPI.rawsetfield = off->luaRawSetField ? reinterpret_cast<decltype(gEnvAPI.rawsetfield)>(at(off->luaRawSetField)) : fallbackRawSetField;
    gEnvAPI.rawset = off->luaRawSet ? reinterpret_cast<decltype(gEnvAPI.rawset)>(at(off->luaRawSet)) : fallbackRawSet;
    gEnvAPI.rawseti = off->luaRawSetI ? reinterpret_cast<decltype(gEnvAPI.rawseti)>(at(off->luaRawSetI)) : fallbackRawSetI;
    gEnvAPI.setmetatable = reinterpret_cast<decltype(gEnvAPI.setmetatable)>(at(off->luaSetMetatable));
    gEnvAPI.setfenv = reinterpret_cast<decltype(gEnvAPI.setfenv)>(at(off->luaSetFenv));
    gEnvAPI.call = reinterpret_cast<decltype(gEnvAPI.call)>(at(off->luaCall));
    gEnvAPI.luau_load = gAPI.luauLoad;
    gEnvAPI.luaD_call = gAPI.luaDCall;
    gEnvAPI.luaD_pcall = gAPI.luaDPcall;
    gEnvAPI.luaF_call = reinterpret_cast<decltype(gEnvAPI.luaF_call)>(at(off->luaFCall));
    gEnvAPI.pcall = (gEnvAPI.luaD_pcall && (gEnvAPI.luaD_call || gEnvAPI.luaF_call)) ? bridgeSafePCall : (off->luaPCall ? reinterpret_cast<decltype(gEnvAPI.pcall)>(at(off->luaPCall)) : fallbackPCall);
    gEnvAPI.visitgco = reinterpret_cast<decltype(gEnvAPI.visitgco)>(at(off->luaMVisitGco));
    gEnvAPI.newLstr = gAPI.luaSNewLstr;
    gEnvAPI.newLclosure = gAPI.luaFNewLclosure;
    gEnvAPI.xmove = off->luaXMove ? reinterpret_cast<decltype(gEnvAPI.xmove)>(at(off->luaXMove)) : fallbackXMove;
    gEnvAPI.next = reinterpret_cast<decltype(gEnvAPI.next)>(at(off->luaNext));
    gEnvAPI.getupvalue = reinterpret_cast<decltype(gEnvAPI.getupvalue)>(at(off->luaGetUpvalue));
    gEnvAPI.setupvalue = reinterpret_cast<decltype(gEnvAPI.setupvalue)>(at(off->luaSetUpvalue));
    gEnvAPI.ref = reinterpret_cast<decltype(gEnvAPI.ref)>(at(off->luaRef));
    gEnvAPI.unref = reinterpret_cast<decltype(gEnvAPI.unref)>(at(off->luaUnref));
    gEnvAPI.getref = off->luaGetRef ? reinterpret_cast<decltype(gEnvAPI.getref)>(at(off->luaGetRef)) : fallbackGetRef;
    gEnvAPI.clonefunction = reinterpret_cast<decltype(gEnvAPI.clonefunction)>(at(off->luaCloneFunction));
    gEnvAPI.getuserdatatag = off->luaGetUserdataTag ? reinterpret_cast<decltype(gEnvAPI.getuserdatatag)>(at(off->luaGetUserdataTag)) : fallbackGetUserdataTag;
    gEnvAPI.getthreaddata = gAPI.luaGetThreadData;
    gEnvAPI.setthreaddata = reinterpret_cast<decltype(gEnvAPI.setthreaddata)>(at(off->luaSetThreadData));
    gEnvAPI.set_proto_caps = gAPI.setProtoCaps;
    gEnvAPI.lua_error = reinterpret_cast<decltype(gEnvAPI.lua_error)>(at(off->luaError));
    gEnvAPI.task_spawn = gAPI.taskSpawn;
    gEnvAPI.sandbox_thread = gAPI.sandboxThread;
    gEnvAPI.get_identity = bridgeGetIdentity;
    gEnvAPI.set_identity = bridgeSetIdentity;
    gEnvAPI.get_capabilities = bridgeGetCapabilities;
    gEnvAPI.set_capabilities = bridgeSetCapabilities;
    gEnvAPI.compile_and_load = [](lua_State *L, const char *src, size_t srcLen, const char *chunkname) -> int {
        if (!L || !src) return 1;
        std::string bc, err;
        if (!compileForRoblox(src, srcLen, bc, err)) {
            if (gEnvAPI.pushlstring) gEnvAPI.pushlstring(L, err.data(), err.size());
            return 1;
        }
        int r = bridgeDeserializeBytecode(L, chunkname ? chunkname : "=Aetheric", bc.data(), bc.size(), 0);
        if (r != 0 && gEnvAPI.pushstring) {
            gEnvAPI.pushstring(L, "failed to load bytecode");
        }
        return r;
    };
    gEnvAPI.compile_source = [](const char *src, size_t srcLen, void (*cb)(const char *bc, size_t bcLen, void *ud), void *ud) -> int {
        if (!src || !cb) return 1;
        std::string bc, err;
        if (!compileForRoblox(src, srcLen, bc, err)) {
            return 1;
        }
        cb(bc.data(), bc.size(), ud);
        return 0;
    };
    gEnvAPI.compile_to_bc = [](const char *src, size_t srcLen, void (*onOk)(const char *bc, size_t bcLen, void *ud), void (*onErr)(const char *err, size_t errLen, void *ud), void *ud) -> int {
        if (!src || !onOk) return 1;
        std::string bc, err;
        if (!compileForRoblox(src, srcLen, bc, err)) {
            if (err.empty()) err = "compile error";
            if (onErr) onErr(err.data(), err.size(), ud);
            return 1;
        }
        onOk(bc.data(), bc.size(), ud);
        return 0;
    };
    gEnvAPI.load_compiled = [](lua_State *L, const char *chunkname, const char *bc, size_t bcLen) -> int {
        if (!L || !bc || bcLen == 0) {
            if (gEnvAPI.pushstring) gEnvAPI.pushstring(L, "empty bytecode");
            return 1;
        }
        int r = bridgeDeserializeBytecode(L, (chunkname && chunkname[0]) ? chunkname : "=loadstring", bc, bcLen, 0);
        if (r != 0 && gEnvAPI.pushstring) {
            gEnvAPI.pushstring(L, "failed to load bytecode");
        }
        return r;
    };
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
    const VersionOffsets *off = AethericOffsets::findOffsetsForVersion("2.751.1608");
    auto at = [base](uintptr_t rva) -> uintptr_t {
        return rva ? (base + rva) : 0;
    };
    gAPI.base = base;
    gAPI.off = off;
    gAPI.opcodeTable = reinterpret_cast<const uint8_t *>(at(off->opcodeTable));
    gAPI.luaNewThread = off->luaNewThread ? reinterpret_cast<FnLuaNewThread>(at(off->luaNewThread)) : nullptr;
    gAPI.luaGetTop = off->luaGetTop ? reinterpret_cast<FnLuaGetTop>(at(off->luaGetTop)) : fallbackGetTop;
    gAPI.luaSetTop = reinterpret_cast<FnLuaSetTop>(at(off->luaSetTop));
    gAPI.luaReplace = reinterpret_cast<FnLuaReplace>(at(off->luaReplace));
    gAPI.luaToLString = off->luaToLString ? reinterpret_cast<FnLuaToLString>(at(off->luaToLString)) : fallbackToLString;
    gAPI.luaGetThreadData = reinterpret_cast<FnLuaGetThreadData>(at(off->luaGetThreadData));
    gAPI.luauLoad = reinterpret_cast<FnLuauLoad>(at(off->luauLoad));
    gAPI.setProtoCaps = off->setProtoCapabilities ? reinterpret_cast<FnSetProtoCaps>(at(off->setProtoCapabilities)) : fallbackSetProtoCaps;
    gAPI.spawnCFunction = reinterpret_cast<FnSpawnCFunction>(at(off->spawnCFunction));
    gAPI.sandboxThread = reinterpret_cast<FnSandboxThread>(at(off->sandboxThread));
    gAPI.taskSpawn = reinterpret_cast<FnTaskSpawn>(at(off->taskSpawn));
    gAPI.luaSNewLstr = reinterpret_cast<FnLuaSNewLstr>(at(off->luaSNewLstr));
    gAPI.luaFNewProto = reinterpret_cast<FnLuaFNewProto>(at(off->luaFNewProto));
    gAPI.luaFNewLclosure = reinterpret_cast<FnLuaFNewLclosure>(at(off->luaFNewLclosure));
    gAPI.luaHNew = reinterpret_cast<FnLuaHNew>(at(off->luaHNew));
    gAPI.luaMNew = reinterpret_cast<FnLuaMNew>(at(off->luaMNew));
    gAPI.luaDPcall = reinterpret_cast<FnLuaDPcall>(at(off->luaDPcall));
    gAPI.luaDCall = reinterpret_cast<FnLuaDCall>(at(off->luaDCall));

    AethericCrashReporter::setRobloxBase(base);
    populateEnvAPI(base, off);
    return true;
}

lua_State *decodeStateFromScriptContext(void *sc) {
    if (!sc || !gAPI.off || !gAPI.off->scriptContextState0) {
        return nullptr;
    }
    uintptr_t scAddr = reinterpret_cast<uintptr_t>(sc);
    uintptr_t stride = gAPI.off->scriptContextStride ? gAPI.off->scriptContextStride : 0x320;
    const uint8_t ttOff = (gAPI.off->shortVersion && strncmp(gAPI.off->shortVersion, "2.751.", 6) == 0) ? 0 : 1;
    for (uint32_t idx = 0; idx < 8; idx++) {
        uintptr_t encAddr = scAddr + gAPI.off->scriptContextState0 + static_cast<uintptr_t>(idx) * stride;
        uint32_t rawLo = *reinterpret_cast<const uint32_t *>(encAddr);
        uint32_t rawHi = *reinterpret_cast<const uint32_t *>(encAddr + 4);
        uint32_t key = static_cast<uint32_t>(encAddr);
        uint32_t lo = gAPI.off->stateUsesXor ? (rawLo ^ key) : (rawLo - key);
        uint32_t hi = gAPI.off->stateUsesXor ? (rawHi ^ key) : (rawHi - key);
        uintptr_t candidate = (static_cast<uint64_t>(hi) << 32) | static_cast<uint64_t>(lo);
        if (isPlausiblePtr(candidate)) {
            const uint8_t *rawObj = reinterpret_cast<const uint8_t *>(candidate);
            if (rawObj[ttOff] == AETHERIC_LUA_TTHREAD) {
                return reinterpret_cast<lua_State *>(candidate);
            }
        }
    }
    uint8_t *scBytes = reinterpret_cast<uint8_t *>(sc);
    for (int off = 0; off <= 0x40; off += 8) {
        uintptr_t p = *reinterpret_cast<uintptr_t *>(scBytes + gAPI.off->scriptContextState0 + off);
        if (isPlausiblePtr(p)) {
            const uint8_t *rawObj = reinterpret_cast<const uint8_t *>(p);
            if (rawObj[1] == AETHERIC_LUA_TTHREAD || rawObj[0] == AETHERIC_LUA_TTHREAD) {
                return reinterpret_cast<lua_State *>(p);
            }
        }
    }
    return nullptr;
}

void *resolveDataModelFromScriptContext(void *sc) {
    if (!sc || !gAPI.off) {
        return nullptr;
    }
    void *cur = sc;
    for (int depth = 0; depth < 16; depth++) {
        uintptr_t parent = *reinterpret_cast<const uintptr_t *>(reinterpret_cast<const uint8_t *>(cur) + gAPI.off->scriptContextParent);
        if (!isPlausiblePtr(parent)) {
            break;
        }
        cur = reinterpret_cast<void *>(parent);
    }
    if (cur != sc) {
        uintptr_t instOff = gAPI.off->dataModelInstanceOffset ? gAPI.off->dataModelInstanceOffset : 0x1F0;
        uintptr_t dmBase = reinterpret_cast<uintptr_t>(cur) - instOff;
        if (isPlausiblePtr(dmBase)) {
            int32_t t = gAPI.off->dataModelType
                ? *reinterpret_cast<const int32_t *>(reinterpret_cast<const uint8_t *>(dmBase) + gAPI.off->dataModelType)
                : -1;
            if (t >= 0 && t <= 5) {
                return reinterpret_cast<void *>(dmBase);
            }
        }
    }
    if (gAPI.off->scriptContextOwner != 0) {
        uintptr_t owner = *reinterpret_cast<const uintptr_t *>(reinterpret_cast<const uint8_t *>(sc) + gAPI.off->scriptContextOwner);
        if (isPlausiblePtr(owner)) {
            return reinterpret_cast<void *>(owner);
        }
    }
    return nullptr;
}

std::string readStdStringPtr(uintptr_t ptr) {
    if (!isPlausiblePtr(ptr)) {
        return {};
    }
    const auto *raw = reinterpret_cast<const uint8_t *>(ptr);
    if ((raw[0] & 1u) == 0u) {
        size_t len = raw[0] >> 1u;
        if (len > 22) {
            return {};
        }
        return std::string(reinterpret_cast<const char *>(raw + 1), len);
    }
    size_t len = *reinterpret_cast<const size_t *>(raw + 8);
    uintptr_t dataPtr = *reinterpret_cast<const uintptr_t *>(raw + 16);
    if (len > 128 || !isPlausiblePtr(dataPtr)) {
        return {};
    }
    return std::string(reinterpret_cast<const char *>(dataPtr), len);
}

std::string readDataModelName(void *dm) {
    if (!dm || !gAPI.off) {
        return {};
    }
    uintptr_t instOff = gAPI.off->dataModelInstanceOffset ? gAPI.off->dataModelInstanceOffset : 0x1F0;
    uintptr_t namePtr = *reinterpret_cast<const uintptr_t *>(reinterpret_cast<const uint8_t *>(dm) + instOff + 0x68);
    return readStdStringPtr(namePtr);
}

bool isGameStep(void *job, void *sc, int32_t *outDmType, uint16_t *outSubType, uint8_t *outNonLuaFlag, std::string *outDmName, void **outDm) {
    uint8_t isNonLua = 0;
    if (gAPI.off && gAPI.off->whsjIsNonLuaApp) {
        isNonLua = *reinterpret_cast<const uint8_t *>(reinterpret_cast<const uint8_t *>(job) + gAPI.off->whsjIsNonLuaApp);
    }
    if (outNonLuaFlag) {
        *outNonLuaFlag = isNonLua;
    }
    int32_t dmType = -1;
    uint16_t subType = 0;
    void *dm = resolveDataModelFromScriptContext(sc);
    if (outDm) {
        *outDm = dm;
    }
    if (dm && gAPI.off && gAPI.off->dataModelType) {
        dmType = *reinterpret_cast<const int32_t *>(reinterpret_cast<const uint8_t *>(dm) + gAPI.off->dataModelType);
    }
    if (dm && gAPI.off && gAPI.off->dataModelSubType) {
        subType = *reinterpret_cast<const uint16_t *>(reinterpret_cast<const uint8_t *>(dm) + gAPI.off->dataModelSubType);
    }
    if (outDmType) {
        *outDmType = dmType;
    }
    if (outSubType) {
        *outSubType = subType;
    }
    std::string dmName = readDataModelName(dm);
    if (outDmName) {
        *outDmName = dmName;
    }
    if (dmName == "Ugc") {
        return true;
    }
    if (dmName == "LuaApp" || dmName == "Voice" || dmName == "Call" || dmName == "InterstitialAd") {
        return false;
    }
    if (dmType == 0) {
        return true;
    }
    if (dmType == 4) {
        return (subType == 1) || (isNonLua != 0);
    }
    if (dmType >= 0 && dmType <= 5) {
        return true;
    }
    return isNonLua != 0;
}

struct SeenStepEntry {
    void *job;
    void *sc;
    int32_t dmType;
    uint16_t subType;
    uint8_t isNonLua;
    bool accepted;
};

std::mutex gSeenStepLock;
std::vector<SeenStepEntry> gSeenSteps;

bool recordDistinctStep(void *job, void *sc, int32_t dmType, uint16_t subType, uint8_t isNonLua, bool accepted) {
    std::lock_guard<std::mutex> lock(gSeenStepLock);
    for (const auto &e : gSeenSteps) {
        if (e.job == job && e.sc == sc && e.dmType == dmType && e.subType == subType && e.isNonLua == isNonLua && e.accepted == accepted) {
            return false;
        }
    }
    if (gSeenSteps.size() >= 64) {
        gSeenSteps.erase(gSeenSteps.begin());
    }
    gSeenSteps.push_back(SeenStepEntry{job, sc, dmType, subType, isNonLua, accepted});
    return true;
}

void ensureEnvRegistered(lua_State *baseState, void *sc) {
    if (!baseState || !gAPI.valid()) return;
    if (gRegisteredEnvState == baseState) return;
    if (gRegisteredEnvState != nullptr) {
        AethericResetEnvAPI();
    }
    gEnvAPI.base_state = baseState;
    gEnvAPI.script_context = sc;
    AETH_LOGI("ensureEnvRegistered: calling AethericRegisterEnvAPI L=%p sc=%p", reinterpret_cast<void *>(baseState), sc);
    AethericRegisterEnvAPI(baseState, &gEnvAPI);
    gRegisteredEnvState = baseState;
    AETH_LOGI("ensureEnvRegistered: completed L=%p", reinterpret_cast<void *>(baseState));
    ModMenuManager::appendLog("Executor environment ready");
}

static const char kHelperSrc[] =
    "local clock = os.clock\n"
    "local last = clock()\n"
    "local g = getgenv()\n"
    "local cy = __aeth_can_yield\n"
    "local isy = coroutine.isyieldable\n"
    "g.__aeth_y = function()\n"
    "local t = clock()\n"
    "if t - last > 0.15 and isy() and (not cy or cy()) then\n"
    "last = t\n"
    "task.wait()\n"
    "last = clock()\n"
    "end\n"
    "end\n"
    "g.__aeth_go = function(id)\n"
    "if type(id) == \"number\" or (type(id) == \"string\" and id:match(\"^%d+$\")) then id = \"rbxassetid://\" .. id end\n"
    "return { game:GetService(\"InsertService\"):LoadLocalAsset(id) }\n"
    "end\n";

void executeOneOnVMThread(lua_State *baseState, const QueuedScript &item) {
    if (!baseState || item.bytecode.empty()) return;
    static int sHelperGen = 0;
    int envGen = AethericEnvGeneration();
    if (envGen > 0 && envGen != sHelperGen) {
        sHelperGen = envGen;
        std::string hbc;
        std::string he;
        if (compileForRoblox(kHelperSrc, sizeof(kHelperSrc) - 1, hbc, he)) {
            int hTop = gAPI.luaGetTop(baseState);
            lua_State *hco = gAPI.luaNewThread ? gAPI.luaNewThread(baseState) : baseState;
            if (hco) {
                if (hco != baseState && gAPI.luaGetThreadData && gAPI.off) {
                    {
                        std::lock_guard<std::mutex> lock(gBridgeLock);
                        gThreadIdentities[hco] = 8;
                    }
                    void *hExtra = gAPI.luaGetThreadData(hco);
                    if (isPlausiblePtr(reinterpret_cast<uintptr_t>(hExtra))) {
                        if (gAPI.off->extraIdentity) {
                            *reinterpret_cast<uint32_t *>(reinterpret_cast<uint8_t *>(hExtra) + gAPI.off->extraIdentity) = 8;
                        }
                        *reinterpret_cast<uint64_t *>(reinterpret_cast<uint8_t *>(hExtra) + gAPI.off->extraCapabilities) = kFullCapabilities;
                        *reinterpret_cast<uint64_t *>(reinterpret_cast<uint8_t *>(hExtra) + gAPI.off->extraScript) = 0;
                        *reinterpret_cast<uint64_t *>(reinterpret_cast<uint8_t *>(hExtra) + gAPI.off->extraScript + 8) = 0;
                    }
                    if (gAPI.sandboxThread && gAPI.luaReplace) {
                        gAPI.sandboxThread(hco);
                        gAPI.luaReplace(hco, AETHERIC_LUA_GLOBALSINDEX);
                    }
                }
                AethericAttachThreadEnv(hco);
                gAPI.luaSetTop(hco, 0);
                if (bridgeDeserializeBytecode(hco, "=__aeth_helpers", hbc.data(), hbc.size(), 0) == 0) {
                    gAPI.setProtoCaps(hco, -1, &kFullCapabilities);
                    bridgeSafePCall(hco, 0, 0, 0);
                }
                gAPI.luaSetTop(hco, 0);
            }
            gAPI.luaSetTop(baseState, hTop);
        }
        ModMenuManager::appendLog("Debug: helpers y=" + std::to_string(AethericEnvHelperType(baseState, "__aeth_y")) + " go=" + std::to_string(AethericEnvHelperType(baseState, "__aeth_go")));
    }
    if (!item.preview.empty()) {
        AethericCrashReporter::setLastExec(item.preview);
    }

    int savedTop = gAPI.luaGetTop(baseState);
    lua_State *co = gAPI.luaNewThread ? gAPI.luaNewThread(baseState) : baseState;
    if (!co) {
        gAPI.luaSetTop(baseState, savedTop);
        ModMenuManager::appendLog("Error: Could not create script thread");
        AethericCrashReporter::reportExecError("thread", "Could not create script thread");
        return;
    }
    if (co != baseState && gAPI.luaGetThreadData && gAPI.off) {
        {
            std::lock_guard<std::mutex> lock(gBridgeLock);
            gThreadIdentities[co] = 8;
        }
        void *coExtra = gAPI.luaGetThreadData(co);
        if (isPlausiblePtr(reinterpret_cast<uintptr_t>(coExtra))) {
            if (gAPI.off->extraIdentity) {
                *reinterpret_cast<uint32_t *>(reinterpret_cast<uint8_t *>(coExtra) + gAPI.off->extraIdentity) = 8;
            }
            *reinterpret_cast<uint64_t *>(reinterpret_cast<uint8_t *>(coExtra) + gAPI.off->extraCapabilities) = kFullCapabilities;
            *reinterpret_cast<uint64_t *>(reinterpret_cast<uint8_t *>(coExtra) + gAPI.off->extraScript) = 0;
            *reinterpret_cast<uint64_t *>(reinterpret_cast<uint8_t *>(coExtra) + gAPI.off->extraScript + 8) = 0;
        }
        if (gAPI.sandboxThread && gAPI.luaReplace) {
            gAPI.sandboxThread(co);
            gAPI.luaReplace(co, AETHERIC_LUA_GLOBALSINDEX);
        }
    }

    AethericCrashReporter::setBreadcrumb("execute:attach_env");
    AethericAttachThreadEnv(co);

    AethericCrashReporter::setBreadcrumb("execute:load");
    gAPI.luaSetTop(co, 0);
    int loadStatus = bridgeDeserializeBytecode(co, "=Aetheric", item.bytecode.data(), item.bytecode.size(), 0);
    if (loadStatus != 0) {
        gAPI.luaSetTop(co, 0);
        gAPI.luaSetTop(baseState, savedTop);
        ModMenuManager::appendLog("Error: Failed to load script bytecode");
        AethericCrashReporter::reportExecError("load", "Failed to load script bytecode");
        return;
    }

    AethericCrashReporter::rearm();
    AethericCrashReporter::setBreadcrumb("execute:spawn");
    gAPI.setProtoCaps(co, -1, &kFullCapabilities);
    if (gAPI.taskSpawn) {
        gAPI.taskSpawn(co);
    } else if (gAPI.spawnCFunction) {
        gAPI.spawnCFunction(co);
    }
    AethericCrashReporter::setBreadcrumb("execute:done");
    gAPI.luaSetTop(baseState, savedTop);
    ModMenuManager::appendLog("Script executed successfully");
}

void detachLocked(bool clearQueue) {
    gLastJob = nullptr;
    gScriptContext = nullptr;
    gGlobalState = nullptr;
    gAttached = false;
    gLastGameStepMs = 0;
    gThreadIdentities.clear();
    if (gRegisteredEnvState != nullptr) {
        AethericResetEnvAPI();
        gRegisteredEnvState = nullptr;
    }
    if (clearQueue) {
        gExecQueue.clear();
    }
    AethericCrashReporter::setInSession(false);
}

}

AethericScriptBridge &AethericScriptBridge::shared() {
    static AethericScriptBridge inst;
    return inst;
}

bool AethericScriptBridge::attach() {
    std::lock_guard<std::mutex> lock(gBridgeLock);
    if (!resolveRobloxLib()) {
        return false;
    }
    return gAttached && gGlobalState != nullptr;
}

void AethericScriptBridge::detach() {
    {
        std::lock_guard<std::mutex> lock(gBridgeLock);
        gLastJob = nullptr;
        gScriptContext = nullptr;
        gGlobalState = nullptr;
        gAttached = false;
        gPendingRetryScheduled = false;
        gExecQueue.clear();
    }
    for (int i = 0; i < 500 && gExecBusy.load(); i++) {
        std::this_thread::sleep_for(std::chrono::milliseconds(1));
    }
    std::lock_guard<std::mutex> lock(gBridgeLock);
    detachLocked(true);
    gPendingRetryScheduled = false;
}

bool AethericScriptBridge::isAttached() {
    std::lock_guard<std::mutex> lock(gBridgeLock);
    return gAttached && gGlobalState != nullptr;
}

bool AethericScriptBridge::isInGameSession() {
    std::lock_guard<std::mutex> lock(gBridgeLock);
    return gAttached && gGlobalState != nullptr;
}

int AethericScriptBridge::checkSessionHealth() {
    bool timedOutSession = false;
    {
        std::lock_guard<std::mutex> lock(gBridgeLock);
        if (!resolveRobloxLib()) return 0;
        if (gAttached && !gExecBusy.load() && gLastGameStepMs > 0 && (nowSteadyMs() - gLastGameStepMs) > 10000) {
            detachLocked(false);
            timedOutSession = true;
        } else {
            return (gAttached && gGlobalState != nullptr) ? 1 : 0;
        }
    }
    if (timedOutSession) {
        AETH_LOGI("checkSessionHealth: game session ended, hiding overlay");
        std::thread([]() { AethericMenu::onSessionEnded(); }).detach();
    }
    return 0;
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
            std::string e = fetchErr.empty() ? std::string("HTTP fetch failed") : fetchErr;
            ModMenuManager::appendLog("Error: " + e);
            AethericCrashReporter::reportExecError("fetch", e);
            return;
        }
        AethericCrashReporter::setBreadcrumb("execute:compile");
        std::string bytecode;
        std::string compileErr;
        auto t0 = std::chrono::steady_clock::now();
        std::string rw;
        if (aethRewriteGetObjects(resolved.data(), resolved.size(), rw)) resolved = rw;
        bool compiled = compileForRoblox(resolved.data(), resolved.size(), bytecode, compileErr);
        ModMenuManager::appendLog("Debug: compile src=" + std::to_string(resolved.size()) + " bc=" + std::to_string(bytecode.size()) + " ok=" + std::to_string((int)compiled) + " ms=" + std::to_string((int)std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now() - t0).count()));
        if (!compiled) {
            std::string e = compileErr.empty() ? std::string("compile error") : compileErr;
            ModMenuManager::appendLog("Error: Script syntax error " + e);
            AethericCrashReporter::reportExecError("compile", e);
            return;
        }
        QueuedScript item;
        item.preview = srcCopy.substr(0, 160);
        item.bytecode = std::move(bytecode);
        std::lock_guard<std::mutex> lock(gBridgeLock);
        gExecQueue.push_back(std::move(item));
    }).detach();
    return true;
}

std::string AethericScriptBridge::lastAttachDiagnostic() {
    std::lock_guard<std::mutex> lock(gBridgeLock);
    return gLastAttachDiag;
}

uintptr_t AethericScriptBridge::robloxBase() {
    std::lock_guard<std::mutex> lock(gBridgeLock);
    resolveRobloxLib();
    return gAPI.base;
}

void AethericScriptBridge::onStep(void *job) {
    static bool sLoggedNoSc = false;
    static bool sLoggedNoState = false;
    if (!job || gInExec) {
        return;
    }
    if (!resolveRobloxLib() || !gAPI.off) {
        return;
    }

    void *sc = *reinterpret_cast<void **>(reinterpret_cast<uint8_t *>(job) + gAPI.off->whsjScriptContext);
    if (!isPlausiblePtr(reinterpret_cast<uintptr_t>(sc))) {
        if (!sLoggedNoSc) {
            sLoggedNoSc = true;
            AETH_LOGW("onStep: implausible ScriptContext=%p on job=%p", sc, job);
        }
        return;
    }

    int32_t dmType = -1;
    uint16_t subType = 0;
    uint8_t isNonLua = 0;
    std::string dmName;
    void *dm = nullptr;
    bool accepted = isGameStep(job, sc, &dmType, &subType, &isNonLua, &dmName, &dm);
    if (recordDistinctStep(job, sc, dmType, subType, isNonLua, accepted)) {
        AETH_LOGI("onStep: %s job=%p sc=%p dm=%p name='%s' dmType=%d sub=%u flag=%u",
                  accepted ? "ACCEPT" : "IGNORE",
                  job,
                  sc,
                  dm,
                  dmName.c_str(),
                  dmType,
                  static_cast<unsigned int>(subType),
                  isNonLua);
    }
    if (!accepted) {
        bool sessionEnded = false;
        {
            std::lock_guard<std::mutex> lock(gBridgeLock);
            if (gAttached && gLastGameStepMs > 0 && (nowSteadyMs() - gLastGameStepMs) > 2000) {
                detachLocked(false);
                sessionEnded = true;
            }
        }
        if (sessionEnded) {
            AETH_LOGI("onStep: returned to menu, ending session");
            AethericMenu::onSessionEnded();
        }
        return;
    }

    lua_State *L = decodeStateFromScriptContext(sc);
    if (!L) {
        if (!sLoggedNoState) {
            sLoggedNoState = true;
            uintptr_t scAddr = reinterpret_cast<uintptr_t>(sc);
            uintptr_t enc0 = scAddr + gAPI.off->scriptContextState0;
            uint32_t rlo0 = *reinterpret_cast<const uint32_t *>(enc0);
            uint32_t rhi0 = *reinterpret_cast<const uint32_t *>(enc0 + 4);
            uint32_t key0 = static_cast<uint32_t>(enc0);
            uintptr_t cand0 = (static_cast<uint64_t>(rhi0 - key0) << 32) | static_cast<uint64_t>(rlo0 - key0);
            AETH_LOGW("onStep: decodeStateFromScriptContext null sc=%p dmType=%d sub=%u flag=%u enc0=0x%llx rlo=0x%x rhi=0x%x cand0=0x%llx",
                      sc,
                      dmType,
                      static_cast<unsigned int>(subType),
                      isNonLua,
                      static_cast<unsigned long long>(enc0),
                      rlo0,
                      rhi0,
                      static_cast<unsigned long long>(cand0));
        }
        return;
    }

    AethericCrashReporter::noteWhsjPump();

    QueuedScript nextScript;
    bool hasNextScript = false;
    bool newlyAttached = false;
    {
        std::lock_guard<std::mutex> lock(gBridgeLock);
        gLastGameStepMs = nowSteadyMs();
        if (!gAttached || gLastJob != job || gGlobalState != L) {
            newlyAttached = true;
            AETH_LOGI("onStep: attaching in-game job=%p sc=%p dmType=%d flag=%u L=%p",
                      job, sc, dmType, isNonLua, reinterpret_cast<void *>(L));
        }
        gLastJob = job;
        gScriptContext = sc;
        gGlobalState = L;
        gAttached = true;
        if (!gExecQueue.empty()) {
            nextScript = std::move(gExecQueue.front());
            gExecQueue.erase(gExecQueue.begin());
            hasNextScript = true;
        }
    }

    if (newlyAttached) {
        AethericMenu::onSessionStarted();
    }

    gExecBusy.store(true);
    gInExec = true;
    struct Reset {
        ~Reset() {
            std::lock_guard<std::mutex> lock(gBridgeLock);
            gExecBusy.store(false);
            gLastGameStepMs = nowSteadyMs();
            gInExec = false;
        }
    } reset;
    AethericCrashReporter::setBreadcrumb("whsj:register_env");
    ensureEnvRegistered(L, sc);
    AethericCrashReporter::setBreadcrumb("whsj:pump_frame");
    AethericPumpEnvFrame(L);
    if (hasNextScript) {
        executeOneOnVMThread(L, nextScript);
    }
    AethericCrashReporter::setBreadcrumb("whsj:idle");
    int32_t cap = AethericGetFpsCap();
    if (cap > 0) {
        using clock = std::chrono::steady_clock;
        static std::atomic<int64_t> sNextNs{0};
        int64_t interval = 1000000000LL / cap;
        int64_t now = std::chrono::duration_cast<std::chrono::nanoseconds>(clock::now().time_since_epoch()).count();
        int64_t target = sNextNs.load(std::memory_order_relaxed);
        if (target > now && target - now <= interval) {
            std::this_thread::sleep_for(std::chrono::nanoseconds(target - now));
            now = target;
        }
        sNextNs.store(now + interval, std::memory_order_relaxed);
    }
}
