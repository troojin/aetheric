#include "runtime/bridge/ScriptBridge.h"
#include "config/Offsets.h"
#include "crash/CrashReporter.h"
#include "menu/Menu.h"
#include "network/Networking.h"
#include "runtime/bridge/LuaAPI.h"
#include "runtime/env/API.h"
#include "ui/MenuView.h"

#include "Luau/BytecodeBuilder.h"
#include "Luau/Compiler.h"

#include <android/log.h>
#include <link.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>
#include <algorithm>
#include <mutex>
#include <regex>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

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
using FnLuaDCall = void (*)(lua_State *L, void *func, int nResults);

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

ResolvedAPI gAPI;
AethericLuaAPI gEnvAPI;
lua_State *gRegisteredEnvState = nullptr;
std::string gLastAttachDiag;
std::mutex gBridgeLock;
std::vector<std::string> gExecQueue;

void *gLastJob = nullptr;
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

int fallbackPCall(lua_State *L, int nargs, int nresults, int errfunc) {
    if (!gAPI.luaDCall || !gAPI.luaGetTop) return 2;
    (void)errfunc;
    int top = gAPI.luaGetTop(L);
    int funcIdx = top - nargs;
    if (funcIdx < 1) return 2;
    RawTValue *b = stackBase(L);
    void *func = b + (funcIdx - 1);
    gAPI.luaDCall(L, func, nresults);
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

bool resolveImportForProto(lua_State *L, const RawTValue *kPtr, uint32_t sizek, uint32_t id, RawTValue *outVal) {
    if (!L || !kPtr || !outVal || !gAPI.off) {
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

    int savedTop = gAPI.luaGetTop(L);
    for (int step = 0; step < count; step++) {
        const uint8_t *tstr = reinterpret_cast<const uint8_t *>(static_cast<uintptr_t>(kPtr[ids[step]].value));
        const char *key = reinterpret_cast<const char *>(tstr + gAPI.off->tstringData);
        if (step == 0) {
            if (!gEnvAPI.getfield) {
                gAPI.luaSetTop(L, savedTop);
                return false;
            }
            gEnvAPI.getfield(L, AETHERIC_LUA_GLOBALSINDEX, key);
        } else {
            int topT = gEnvAPI.type ? gEnvAPI.type(L, -1) : AETHERIC_LUA_TNIL;
            if (topT != AETHERIC_LUA_TTABLE) {
                gAPI.luaSetTop(L, savedTop);
                return false;
            }
            gEnvAPI.getfield(L, -1, key);
        }
    }

    int finalT = gEnvAPI.type ? gEnvAPI.type(L, -1) : AETHERIC_LUA_TNIL;
    if (finalT == AETHERIC_LUA_TNIL) {
        gAPI.luaSetTop(L, savedTop);
        return false;
    }
    RawTValue *topPtr = stackTop(L);
    if (!topPtr) {
        gAPI.luaSetTop(L, savedTop);
        return false;
    }
    *outVal = *(topPtr - 1);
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
    if (!readByte(version) || version < 3 || version > 6) {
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

    if (typesVersion == 3) {
        uint8_t index = 0;
        while (readByte(index) && index != 0) {
            uint32_t tlen = 0;
            if (!readVarInt(tlen) || pos + tlen > size) return 1;
            pos += tlen;
        }
    }

    void *source = gAPI.luaSNewLstr(L, chunkname ? chunkname : "=Aetheric", strlen(chunkname ? chunkname : "=Aetheric"));
    uint8_t memcat = *reinterpret_cast<uint8_t *>(reinterpret_cast<uint8_t *>(L) + off->luaStateActivememcat);

    uint32_t protoCount = 0;
    if (!readVarInt(protoCount) || protoCount == 0) return 1;
    std::vector<uint8_t *> protos(protoCount, nullptr);

    for (uint32_t i = 0; i < protoCount; i++) {
        uint8_t *p = reinterpret_cast<uint8_t *>(gAPI.luaFNewProto(L));
        if (!p) return 1;
        protos[i] = p;
        *reinterpret_cast<void **>(p + off->protoSource) = source;
        if (off->protoMaxstacksize) p[off->protoMaxstacksize] = 0;

        uint8_t maxstacksize = 0, numparams = 0, nups = 0, isvararg = 0;
        if (!readByte(maxstacksize) || !readByte(numparams) || !readByte(nups) || !readByte(isvararg)) return 1;
        if (off->protoMaxstacksize) p[off->protoMaxstacksize] = maxstacksize;
        p[off->protoNumparams] = numparams;
        p[off->protoNups] = nups;
        p[off->protoIsVararg] = isvararg;

        if (version >= 4) {
            uint8_t flags = 0;
            if (!readByte(flags)) return 1;
            if (off->protoFlags) p[off->protoFlags] = flags;
            uint32_t typeinfoSize = 0;
            if (!readVarInt(typeinfoSize) || pos + typeinfoSize > size) return 1;
            pos += typeinfoSize;
        }

        uint32_t sizecode = 0;
        if (!readVarInt(sizecode) || pos + static_cast<size_t>(sizecode) * 4 > size) return 1;
        uint32_t *codePtr = reinterpret_cast<uint32_t *>(gAPI.luaMNew(L, static_cast<size_t>(sizecode) * 4, memcat));
        if (!codePtr) return 1;
        memcpy(codePtr, data + pos, static_cast<size_t>(sizecode) * 4);
        pos += static_cast<size_t>(sizecode) * 4;
        *reinterpret_cast<uint32_t **>(p + off->protoCode) = codePtr;
        *reinterpret_cast<uint32_t *>(p + off->protoSizeCode) = sizecode;

        uint32_t sizek = 0;
        if (!readVarInt(sizek)) return 1;
        RawTValue *kPtr = sizek
            ? reinterpret_cast<RawTValue *>(gAPI.luaMNew(L, static_cast<size_t>(sizek) * sizeof(RawTValue), memcat))
            : nullptr;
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
                    if (pos + 8 > size) return 1;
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
                    void *tbl = gAPI.luaHNew ? gAPI.luaHNew(L, 0, static_cast<int>(tlen)) : nullptr;
                    if (tbl) {
                        tv->value = reinterpret_cast<uint64_t>(tbl);
                        tv->tt = AETHERIC_LUA_TTABLE;
                    }
                    for (uint32_t e = 0; e < tlen; e++) {
                        uint32_t keyIdx = 0;
                        if (!readVarInt(keyIdx)) return 1;
                        if (tbl && keyIdx < sizek && gEnvAPI.settable) {
                            RawTValue *topPtr = stackTop(L);
                            topPtr[0].value = reinterpret_cast<uint64_t>(tbl);
                            topPtr[0].extra = 0;
                            topPtr[0].tt = AETHERIC_LUA_TTABLE;
                            topPtr[1] = kPtr[keyIdx];
                            topPtr[2].value = 0;
                            topPtr[2].extra = 0;
                            topPtr[2].tt = AETHERIC_LUA_TNIL;
                            setStackTop(L, topPtr + 3);
                            gEnvAPI.settable(L, -3);
                            gAPI.luaSetTop(L, -2);
                        }
                    }
                    break;
                }
                case 6: {
                    uint32_t fid = 0;
                    if (!readVarInt(fid) || fid >= i) return 1;
                    void *cl = gAPI.luaFNewLclosure(L, 0, nullptr, protos[fid]);
                    if (cl) {
                        tv->value = reinterpret_cast<uint64_t>(cl);
                        tv->tt = AETHERIC_LUA_TFUNCTION;
                    }
                    break;
                }
                case 7: {
                    if (pos + 16 > size) return 1;
                    uint64_t lo = 0, hi = 0;
                    memcpy(&lo, data + pos, 8);
                    memcpy(&hi, data + pos + 8, 8);
                    pos += 16;
                    tv->value = lo;
                    tv->extra = static_cast<uint32_t>(hi & 0xffffffffU);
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
        if (!readByte(hasLineinfo)) return 1;
        if (hasLineinfo) {
            uint8_t linegaplog2 = 0;
            if (!readByte(linegaplog2)) return 1;
            p[off->protoLinegaplog2] = linegaplog2;
            uint32_t intervals = ((sizecode - 1) >> linegaplog2) + 1;
            size_t lineBytes = sizecode + static_cast<size_t>(intervals) * 4;
            if (pos + lineBytes > size) return 1;
            uint8_t *li = reinterpret_cast<uint8_t *>(gAPI.luaMNew(L, sizecode, memcat));
            memcpy(li, data + pos, sizecode);
            pos += sizecode;
            int32_t *absli = reinterpret_cast<int32_t *>(gAPI.luaMNew(L, static_cast<size_t>(intervals) * 4, memcat));
            memcpy(absli, data + pos, static_cast<size_t>(intervals) * 4);
            pos += static_cast<size_t>(intervals) * 4;
            *reinterpret_cast<uint8_t **>(p + off->protoLineinfo) = li;
            if (off->protoAbslineinfo) *reinterpret_cast<int32_t **>(p + off->protoAbslineinfo) = absli;
            if (off->protoSizeLineinfo) *reinterpret_cast<uint32_t *>(p + off->protoSizeLineinfo) = sizecode;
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
            *reinterpret_cast<void ***>(p + off->protoUpvalues) = uvPtr;
            *reinterpret_cast<uint32_t *>(p + off->protoSizeUpvalues) = sizeupvalues;
            for (uint32_t uv = 0; uv < sizeupvalues; uv++) {
                uvPtr[uv] = readString();
            }
        }
    }

    uint32_t mainId = 0;
    if (!readVarInt(mainId) || mainId >= protoCount) return 1;
    void *mainProto = protos[mainId];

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

    void *cl = gAPI.luaFNewLclosure(L, 0, envPtr, mainProto);
    if (!cl) return 1;

    RawTValue *t = stackTop(L);
    t->value = reinterpret_cast<uint64_t>(cl);
    t->extra = 0;
    t->tt = AETHERIC_LUA_TFUNCTION;
    setStackTop(L, t + 1);
    return 0;
}

bool compileForRoblox(const char *source, size_t sourceLen, std::string &outBytecode, std::string &outError) {
    if (!source || sourceLen == 0) {
        outError = "empty source";
        return false;
    }
    Luau::CompileOptions opts;
    opts.optimizationLevel = 1;
    opts.debugLevel = 1;
    opts.coverageLevel = 0;

    std::string compiled = Luau::compile(std::string(source, sourceLen), opts, {});
    if (compiled.empty() || static_cast<uint8_t>(compiled[0]) == 0) {
        outError = (compiled.size() > 1) ? compiled.substr(1) : "compile failed";
        return false;
    }
    outBytecode = std::move(compiled);
    return true;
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
        std::smatch m;
        if (std::regex_match(current, m, standaloneRx) && m.size() >= 2) {
            std::string url = m[1].str();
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

    std::string rewritten;
    std::sregex_iterator begin(current.begin(), current.end(), inlineRx);
    std::sregex_iterator end;
    if (begin == end) {
        return current;
    }

    size_t lastPos = 0;
    for (auto it = begin; it != end; ++it) {
        const std::smatch &m = *it;
        rewritten.append(current, lastPos, static_cast<size_t>(m.position()) - lastPos);
        std::string url = m[1].str();
        auto cit = cache.find(url);
        std::string body;
        if (cit == cache.end()) {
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

void populateEnvAPI(uintptr_t base, const VersionOffsets *off) {
    auto at = [base](uintptr_t rva) -> uintptr_t {
        return rva ? (base + rva) : 0;
    };
    memset(&gEnvAPI, 0, sizeof(gEnvAPI));
    gEnvAPI.slide = static_cast<intptr_t>(base);
    gEnvAPI.offsets = off;
    gEnvAPI.newthread = gAPI.luaNewThread;
    gEnvAPI.gettop = gAPI.luaGetTop;
    gEnvAPI.settop = gAPI.luaSetTop;
    gEnvAPI.remove = reinterpret_cast<decltype(gEnvAPI.remove)>(at(off->luaRemove));
    gEnvAPI.insert = reinterpret_cast<decltype(gEnvAPI.insert)>(at(off->luaInsert));
    gEnvAPI.replace = gAPI.luaReplace;
    gEnvAPI.pushvalue = reinterpret_cast<decltype(gEnvAPI.pushvalue)>(at(off->luaPushValue));
    gEnvAPI.type = reinterpret_cast<decltype(gEnvAPI.type)>(at(off->luaType));
    gEnvAPI.typename_fn = reinterpret_cast<decltype(gEnvAPI.typename_fn)>(at(off->luaTypename));
    gEnvAPI.iscfunction = reinterpret_cast<decltype(gEnvAPI.iscfunction)>(at(off->luaIsCFunction));
    gEnvAPI.isLfunction = reinterpret_cast<decltype(gEnvAPI.isLfunction)>(at(off->luaIsLFunction));
    gEnvAPI.tonumberx = off->luaToNumberX ? reinterpret_cast<decltype(gEnvAPI.tonumberx)>(at(off->luaToNumberX)) : fallbackToNumberX;
    gEnvAPI.tointegerx = off->luaToIntegerX ? reinterpret_cast<decltype(gEnvAPI.tointegerx)>(at(off->luaToIntegerX)) : fallbackToIntegerX;
    gEnvAPI.toboolean = off->luaToBoolean ? reinterpret_cast<decltype(gEnvAPI.toboolean)>(at(off->luaToBoolean)) : fallbackToBoolean;
    gEnvAPI.tolstring = gAPI.luaToLString;
    gEnvAPI.objlen = off->luaObjLen ? reinterpret_cast<decltype(gEnvAPI.objlen)>(at(off->luaObjLen)) : fallbackObjLen;
    gEnvAPI.touserdata = off->luaToUserdata ? reinterpret_cast<decltype(gEnvAPI.touserdata)>(at(off->luaToUserdata)) : fallbackToUserdata;
    gEnvAPI.pushnil = reinterpret_cast<decltype(gEnvAPI.pushnil)>(at(off->luaPushNil));
    gEnvAPI.pushnumber = reinterpret_cast<decltype(gEnvAPI.pushnumber)>(at(off->luaPushNumber));
    gEnvAPI.pushinteger = off->luaPushInteger ? reinterpret_cast<decltype(gEnvAPI.pushinteger)>(at(off->luaPushInteger)) : fallbackPushInteger;
    gEnvAPI.pushlstring = reinterpret_cast<decltype(gEnvAPI.pushlstring)>(at(off->luaPushLString));
    gEnvAPI.pushstring = reinterpret_cast<decltype(gEnvAPI.pushstring)>(at(off->luaPushString));
    gEnvAPI.pushcclosurek = reinterpret_cast<decltype(gEnvAPI.pushcclosurek)>(at(off->luaPushCClosureK));
    gEnvAPI.pushboolean = off->luaPushBoolean ? reinterpret_cast<decltype(gEnvAPI.pushboolean)>(at(off->luaPushBoolean)) : fallbackPushBoolean;
    gEnvAPI.gettable = reinterpret_cast<decltype(gEnvAPI.gettable)>(at(off->luaGetTable));
    gEnvAPI.getfield = reinterpret_cast<decltype(gEnvAPI.getfield)>(at(off->luaGetField));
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
    gEnvAPI.rawset = off->luaRawSet ? reinterpret_cast<decltype(gEnvAPI.rawset)>(at(off->luaRawSet)) : fallbackRawSet;
    gEnvAPI.rawseti = off->luaRawSetI ? reinterpret_cast<decltype(gEnvAPI.rawseti)>(at(off->luaRawSetI)) : fallbackRawSetI;
    gEnvAPI.setmetatable = reinterpret_cast<decltype(gEnvAPI.setmetatable)>(at(off->luaSetMetatable));
    gEnvAPI.setfenv = reinterpret_cast<decltype(gEnvAPI.setfenv)>(at(off->luaSetFenv));
    gEnvAPI.pcall = off->luaPCall ? reinterpret_cast<decltype(gEnvAPI.pcall)>(at(off->luaPCall)) : fallbackPCall;
    gEnvAPI.xmove = off->luaXMove ? reinterpret_cast<decltype(gEnvAPI.xmove)>(at(off->luaXMove)) : fallbackXMove;
    gEnvAPI.next = reinterpret_cast<decltype(gEnvAPI.next)>(at(off->luaNext));
    gEnvAPI.ref = reinterpret_cast<decltype(gEnvAPI.ref)>(at(off->luaRef));
    gEnvAPI.getref = reinterpret_cast<decltype(gEnvAPI.getref)>(at(off->luaGetRef));
    gEnvAPI.getuserdatatag = off->luaGetUserdataTag ? reinterpret_cast<decltype(gEnvAPI.getuserdatatag)>(at(off->luaGetUserdataTag)) : fallbackGetUserdataTag;
    gEnvAPI.getthreaddata = gAPI.luaGetThreadData;
    gEnvAPI.set_proto_caps = gAPI.setProtoCaps;
    gEnvAPI.sandbox_thread = gAPI.sandboxThread;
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
    uint8_t *scBytes = reinterpret_cast<uint8_t *>(sc);
    uintptr_t cand = *reinterpret_cast<uintptr_t *>(scBytes + gAPI.off->scriptContextState0);
    if (isPlausiblePtr(cand)) {
        uint8_t tt = *reinterpret_cast<uint8_t *>(cand);
        if (tt == 8 || tt == 9) {
            return reinterpret_cast<lua_State *>(cand);
        }
    }
    for (int off = 0; off <= 0x40; off += 8) {
        uintptr_t p = *reinterpret_cast<uintptr_t *>(scBytes + gAPI.off->scriptContextState0 + off);
        if (isPlausiblePtr(p)) {
            uint8_t tt = *reinterpret_cast<uint8_t *>(p);
            if (tt == 8 || tt == 9) {
                return reinterpret_cast<lua_State *>(p);
            }
        }
    }
    return nullptr;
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

void executeOneOnVMThread(lua_State *baseState, const std::string &resolvedSource) {
    if (!baseState || resolvedSource.empty()) return;
    AethericCrashReporter::setLastExec(resolvedSource);
    AethericCrashReporter::setBreadcrumb("execute:compile");

    std::string bytecode;
    std::string compileErr;
    if (!compileForRoblox(resolvedSource.data(), resolvedSource.size(), bytecode, compileErr)) {
        ModMenuManager::appendLog("Error: Script syntax error " + (compileErr.empty() ? std::string("compile error") : compileErr));
        return;
    }

    int savedTop = gAPI.luaGetTop(baseState);
    lua_State *co = gAPI.luaNewThread ? gAPI.luaNewThread(baseState) : baseState;
    if (!co) {
        gAPI.luaSetTop(baseState, savedTop);
        ModMenuManager::appendLog("Error: Could not create script thread");
        return;
    }

    if (co != baseState && gAPI.luaGetThreadData && gAPI.off) {
        void *coExtra = gAPI.luaGetThreadData(co);
        if (isPlausiblePtr(reinterpret_cast<uintptr_t>(coExtra))) {
            *reinterpret_cast<uint32_t *>(reinterpret_cast<uint8_t *>(coExtra) + gAPI.off->extraIdentity) = 8;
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
    int loadStatus = bridgeDeserializeBytecode(co, "=Aetheric", bytecode.data(), bytecode.size(), 0);
    if (loadStatus != 0) {
        gAPI.luaSetTop(co, 0);
        gAPI.luaSetTop(baseState, savedTop);
        ModMenuManager::appendLog("Error: Failed to load script bytecode");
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
    if (gRegisteredEnvState != nullptr) {
        AethericResetEnvAPI();
        gRegisteredEnvState = nullptr;
    }
    if (clearQueue) {
        gExecQueue.clear();
    }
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
    std::lock_guard<std::mutex> lock(gBridgeLock);
    if (!resolveRobloxLib()) return 0;
    return (gAttached && gGlobalState != nullptr) ? 1 : 0;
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
        gExecQueue.push_back(std::move(resolved));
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
    if (!job || gInExec) {
        return;
    }
    if (!resolveRobloxLib() || !gAPI.off) {
        return;
    }
    if (gAPI.off->whsjIsNonLuaApp) {
        uint8_t isNonLua = *reinterpret_cast<uint8_t *>(reinterpret_cast<uint8_t *>(job) + gAPI.off->whsjIsNonLuaApp);
        if (isNonLua != 0) {
            return;
        }
    }

    void *sc = *reinterpret_cast<void **>(reinterpret_cast<uint8_t *>(job) + gAPI.off->whsjScriptContext);
    if (!isPlausiblePtr(reinterpret_cast<uintptr_t>(sc))) {
        return;
    }
    lua_State *L = decodeStateFromScriptContext(sc);
    if (!L) {
        return;
    }

    std::string nextScript;
    bool newlyAttached = false;
    {
        std::lock_guard<std::mutex> lock(gBridgeLock);
        if (!gAttached || gLastJob != job || gGlobalState != L) {
            newlyAttached = true;
        }
        gLastJob = job;
        gScriptContext = sc;
        gGlobalState = L;
        gAttached = true;
        if (!gExecQueue.empty()) {
            nextScript = std::move(gExecQueue.front());
            gExecQueue.erase(gExecQueue.begin());
        }
    }

    if (newlyAttached) {
        AethericMenu::onSessionStarted();
    }

    gInExec = true;
    AethericCrashReporter::setBreadcrumb("whsj:register_env");
    ensureEnvRegistered(L, sc);
    AethericCrashReporter::setBreadcrumb("whsj:pump_frame");
    AethericPumpEnvFrame(L);
    if (!nextScript.empty()) {
        executeOneOnVMThread(L, nextScript);
    }
    AethericCrashReporter::setBreadcrumb("whsj:idle");
    gInExec = false;
}
