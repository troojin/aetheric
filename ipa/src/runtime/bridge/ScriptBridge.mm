#import <Foundation/Foundation.h>
#import <mach-o/dyld.h>
#import <os/lock.h>
#include <atomic>
#include <chrono>
#import <pthread.h>
#import <stdint.h>
#import <stdlib.h>
#import <string.h>
#include <string>
#include <thread>
#include <vector>
#include "Luau/Allocator.h"
#include "Luau/Ast.h"
#include "Luau/BytecodeBuilder.h"
#include "Luau/BytecodeUtils.h"
#include "Luau/Compiler.h"
#include "Luau/Parser.h"
#import "config/Offsets.h"
#import "runtime/env/API.h"
#import "runtime/env/Rewrite.h"
#import "runtime/env/Yield.h"
#import "runtime/bridge/LuaAPI.h"
#import "runtime/bridge/ScriptBridge.h"
#import "menu/Menu.h"
#import "ui/MenuView.h"
#import "crash/CrashReporter.h"
#import "runtime/network/Networking.h"

int32_t AethericGetFpsCap(void);

namespace {

using AethericOffsets::VersionOffsets;

static constexpr size_t kWHSJStepSlot      = 9;
static constexpr size_t kVtablePrefixSlots = 2;
static constexpr size_t kVtableCopySlots   = 16;

struct MutexGuardLayout {
    void *mutexPtr;
    uint8_t locked;
    uint8_t pad[7];
};

struct BridgeTValue {
    uint64_t value;
    uint32_t extra;
    int32_t tt;
};

using FnMutexLock             = void (*)(MutexGuardLayout *guard, void *mtx, int tryFlag);
using FnMutexUnlock           = void (*)(MutexGuardLayout *guard);
using FnWHSJStep              = uint64_t (*)(void *job, const void *stats);
using FnLuaNewThread          = lua_State *(*)(lua_State *L);
using FnLuaGetTop             = int (*)(lua_State *L);
using FnLuaSetTop             = void (*)(lua_State *L, int idx);
using FnLuaReplace            = void (*)(lua_State *L, int idx);
using FnLuaToLString          = const char *(*)(lua_State *L, int idx, size_t *len);
using FnLuaGetThreadData      = void *(*)(lua_State *L);
using FnLuauLoad              = int (*)(lua_State *L, const char *chunkname, const char *data, size_t size, int env);
using FnSetProtoCaps          = void (*)(lua_State *L, int idx, const uint64_t *capsPtr);
using FnSpawnCFunction        = int (*)(lua_State *L);
using FnSandboxThread         = void (*)(lua_State *L);
using FnTaskSpawn             = int (*)(lua_State *L);
using FnLuaFNewProto          = void *(*)(lua_State *L);
using FnLuaMNew               = void *(*)(lua_State *L, size_t size, uint8_t memcat);
using FnLuaFNewLclosure       = void *(*)(lua_State *L, int nelems, void *e, void *p);
using FnLuaSNewLstr           = void *(*)(lua_State *L, const char *str, size_t len);
using FnGetSingleSurfaceApp   = void *(*)(void);
using FnSingleSurfaceIsInGame = bool (*)(void *app);

static const uint64_t kFullCapabilities = 0xFFFFFFFFFFFFFFFFULL;

struct ResolvedAPI {
    intptr_t slide = 0;
    const VersionOffsets *off = nullptr;
    FnMutexLock mutexLock = nullptr;
    FnMutexUnlock mutexUnlock = nullptr;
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
    FnLuaFNewProto luaFNewProto = nullptr;
    FnLuaMNew luaMNew = nullptr;
    FnLuaFNewLclosure luaFNewLclosure = nullptr;
    FnLuaSNewLstr luaSNewLstr = nullptr;
    FnGetSingleSurfaceApp getSingleSurfaceApp = nullptr;
    FnSingleSurfaceIsInGame singleSurfaceIsInGame = nullptr;

    bool valid() const {
        return slide != 0 && off != nullptr && luaNewThread && luaGetTop && luaSetTop &&
               luaToLString && luaGetThreadData && luauLoad && opcodeTable &&
               setProtoCaps && spawnCFunction;
    }
};

struct ScopedUnfairLock {
    os_unfair_lock *lk;
    explicit ScopedUnfairLock(os_unfair_lock *l) : lk(l) { os_unfair_lock_lock(lk); }
    ~ScopedUnfairLock() { os_unfair_lock_unlock(lk); }
};

struct QueuedScript {
    std::string preview;
    std::string bytecode;
};

static ResolvedAPI gAPI;
static AethericLuaAPI gEnvAPI;
static lua_State *gRegisteredEnvState = nullptr;
static NSString *gLastAttachDiag = nil;
static os_unfair_lock gBridgeLock = OS_UNFAIR_LOCK_INIT;
static std::vector<QueuedScript> gExecQueue;

static void *gHookedJob = nullptr;
static void **gOrigVtable = nullptr;
static void *gCloneVtableStorage[kVtablePrefixSlots + kVtableCopySlots] = {};
static FnWHSJStep gOrigStep = nullptr;
static void *gScriptContext = nullptr;
static lua_State *gGlobalState = nullptr;
static bool gAttached = false;
static bool gPendingRetryScheduled = false;
static __thread bool gInExec = false;
static std::atomic<bool> gExecBusy{false};

static bool isPlausiblePtr(uintptr_t p) {
    uintptr_t stripped = p & 0x00FFFFFFFFFFFFFFULL;
    return stripped >= 0x100000000ULL && stripped < 0x0000800000000000ULL && (stripped & 0x7ULL) == 0;
}

static bool isPlausibleAnyAlignPtr(uintptr_t p) {
    uintptr_t stripped = p & 0x00FFFFFFFFFFFFFFULL;
    return stripped >= 0x100000000ULL && stripped < 0x0000800000000000ULL;
}

static std::string readStdStringPtr(uintptr_t strPtr) {
    if (!isPlausiblePtr(strPtr)) {
        return {};
    }
    const uint8_t *s = reinterpret_cast<const uint8_t *>(strPtr);
    int8_t tag = static_cast<int8_t>(s[23]);
    if (tag < 0) {
        uintptr_t ptr = *reinterpret_cast<const uintptr_t *>(s);
        size_t len = *reinterpret_cast<const size_t *>(s + 8);
        if (!isPlausibleAnyAlignPtr(ptr) || len == 0 || len > 64) {
            return {};
        }
        return std::string(reinterpret_cast<const char *>(ptr), len);
    }
    uint8_t len = static_cast<uint8_t>(tag);
    if (len == 0 || len > 22) {
        return {};
    }
    return std::string(reinterpret_cast<const char *>(s), len);
}

static std::string readJobName(uintptr_t jobAddr) {
    if (!isPlausiblePtr(jobAddr)) {
        return {};
    }
    return readStdStringPtr(jobAddr + 0x18);
}

static std::string readDataModelName(void *dm) {
    if (!dm || !gAPI.off) {
        return {};
    }
    uintptr_t instOff = gAPI.off->dataModelInstanceOffset ? gAPI.off->dataModelInstanceOffset : 0x1F0;
    uintptr_t namePtr = *reinterpret_cast<const uintptr_t *>(reinterpret_cast<const uint8_t *>(dm) + instOff + 0x68);
    return readStdStringPtr(namePtr);
}

static const VersionOffsets *selectVersionOffsets() {
    NSString *ver = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    return AethericOffsets::findOffsetsForVersion([ver isKindOfClass:[NSString class]] ? ver.UTF8String : nullptr);
}

static bool compileForRoblox(const char *src, size_t len, std::string &outBytecode, std::string &outError);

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

static int bridgeSafePCall(lua_State *L, int nargs, int nresults, int errfunc) {
    const auto *off = gEnvAPI.offsets;
    if (!L || !off || !gEnvAPI.luaD_pcall || (!gEnvAPI.luaD_call && !gEnvAPI.luaF_call) || !gEnvAPI.gettop) {
        return 2;
    }
    int topIdx = gEnvAPI.gettop(L);
    if (topIdx < nargs + 1) {
        return 2;
    }
    uint8_t *base = reinterpret_cast<uint8_t *>(L);
    uint8_t *stack = *reinterpret_cast<uint8_t **>(base + off->luaStateStack);
    uint8_t *top = *reinterpret_cast<uint8_t **>(base + off->luaStateTop);
    uint8_t *func = top - static_cast<ptrdiff_t>(nargs + 1) * sizeof(BridgeTValue);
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

static bool resolveImportForProto(lua_State *L, const BridgeTValue *kPtr, uint32_t sizek, uint32_t id, BridgeTValue *outTv) {
    outTv->value = 0;
    outTv->extra = 0;
    outTv->tt = AETHERIC_LUA_TNIL;
    if (!L || !gEnvAPI.getfield || !gEnvAPI.type || !gEnvAPI.toobject || !gEnvAPI.settop) {
        return false;
    }
    int count = static_cast<int>(id >> 30);
    if (count < 1 || count > 3) {
        return false;
    }
    uint32_t ids[3] = {
        (id >> 20) & 0x3ffU,
        (id >> 10) & 0x3ffU,
        id & 0x3ffU
    };
    const auto *off = gEnvAPI.offsets;
    if (!off) {
        return false;
    }
    bool usePCall = (gEnvAPI.pushcclosurek && gEnvAPI.pcall && gEnvAPI.pushstring && gEnvAPI.tolstring && gEnvAPI.pushvalue && gEnvAPI.gettop);
    int savedTop = gEnvAPI.gettop(L);
    for (int step = 0; step < count; step++) {
        uint32_t idx = ids[step];
        if (idx >= sizek || kPtr[idx].tt != AETHERIC_LUA_TSTRING || !kPtr[idx].value) {
            gEnvAPI.settop(L, savedTop);
            return false;
        }
        const char *key = reinterpret_cast<const char *>(kPtr[idx].value) + off->tstringData;
        if (step == 0) {
            if (usePCall) {
                gEnvAPI.pushcclosurek(L, importStepGetGlobalC, "imp_g", 0, nullptr);
                gEnvAPI.pushstring(L, key);
                if (gEnvAPI.pcall(L, 1, 1, 0) != 0) {
                    gEnvAPI.settop(L, savedTop);
                    return false;
                }
            } else {
                gEnvAPI.getfield(L, AETHERIC_LUA_GLOBALSINDEX, key);
            }
        } else {
            int curType = gEnvAPI.type(L, -1);
            if (curType != AETHERIC_LUA_TTABLE && curType != AETHERIC_LUA_TUSERDATA) {
                gEnvAPI.settop(L, savedTop);
                return false;
            }
            if (usePCall) {
                gEnvAPI.pushcclosurek(L, importStepGetFieldC, "imp_f", 0, nullptr);
                gEnvAPI.pushvalue(L, -2);
                gEnvAPI.pushstring(L, key);
                if (gEnvAPI.pcall(L, 2, 1, 0) != 0) {
                    gEnvAPI.settop(L, savedTop);
                    return false;
                }
            } else {
                gEnvAPI.getfield(L, -1, key);
            }
        }
        if (gEnvAPI.type(L, -1) == AETHERIC_LUA_TNIL) {
            gEnvAPI.settop(L, savedTop);
            return false;
        }
    }
    auto *resTv = reinterpret_cast<BridgeTValue *>(gEnvAPI.toobject(L, -1));
    if (resTv) {
        *outTv = *resTv;
    }
    gEnvAPI.settop(L, savedTop);
    return outTv->tt != AETHERIC_LUA_TNIL;
}

static int bridgeDeserializeBytecode(lua_State *L, const char *chunkname, const std::string &bytecode, std::string &outError) {
    const VersionOffsets *off = gAPI.off;
    if (!L || !off || !gAPI.luaFNewProto || !gAPI.luaMNew || !gAPI.luaFNewLclosure || !gAPI.luaSNewLstr ||
        !gEnvAPI.pushnil || !gEnvAPI.toobject || !gEnvAPI.createtable || !gEnvAPI.settop) {
        outError = "missing deserializer API";
        return 1;
    }

    const uint8_t *buf = reinterpret_cast<const uint8_t *>(bytecode.data());
    size_t len = bytecode.size();
    size_t pos = 0;

    auto readByte = [&](uint8_t &out) -> bool {
        if (pos >= len) return false;
        out = buf[pos++];
        return true;
    };
    auto readU32 = [&](uint32_t &out) -> bool {
        if (pos + 4 > len) return false;
        memcpy(&out, buf + pos, 4);
        pos += 4;
        return true;
    };
    auto readVarInt = [&](uint32_t &out) -> bool {
        uint32_t result = 0;
        uint32_t shift = 0;
        uint8_t byte = 0;
        do {
            if (pos >= len || shift >= 35) return false;
            byte = buf[pos++];
            result |= static_cast<uint32_t>(byte & 0x7f) << shift;
            shift += 7;
        } while (byte & 0x80);
        out = result;
        return true;
    };

    uint8_t version = 0;
    if (!readByte(version) || version < 3 || version > 14) {
        outError = "unsupported bytecode version";
        return 1;
    }
    uint8_t typesVersion = 0;
    if (version >= 4) {
        if (!readByte(typesVersion)) {
            outError = "truncated bytecode header";
            return 1;
        }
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
    if (!readVarInt(stringCount)) {
        outError = "truncated string table";
        return 1;
    }
    std::vector<void *> strings;
    strings.reserve(stringCount);
    for (uint32_t i = 0; i < stringCount; i++) {
        uint32_t slen = 0;
        if (!readVarInt(slen) || pos + slen > len) {
            outError = "truncated string entry";
            return 1;
        }
        void *ts = gAPI.luaSNewLstr(L, reinterpret_cast<const char *>(buf + pos), slen);
        pos += slen;
        strings.push_back(ts);
    }

    while (true) {
        uint8_t utTag = 0;
        if (!readByte(utTag)) {
            outError = "truncated userdata table";
            return 1;
        }
        if (utTag == 0) break;
        uint32_t utName = 0;
        if (!readVarInt(utName)) {
            outError = "truncated userdata entry";
            return 1;
        }
    }

    uint32_t protoCount = 0;
    if (!readVarInt(protoCount) || protoCount == 0) {
        outError = "empty proto list";
        return 1;
    }

    uint8_t memcat = *reinterpret_cast<const uint8_t *>(reinterpret_cast<const uint8_t *>(L) + off->luaStateActivememcat);
    void *env = *reinterpret_cast<void **>(reinterpret_cast<uint8_t *>(L) + off->luaStateGt);
    const char *cname = (chunkname && chunkname[0]) ? chunkname : "=Aetheric";
    void *sourceTs = gAPI.luaSNewLstr(L, cname, strlen(cname));

    std::vector<uint8_t *> protos(protoCount, nullptr);
    for (uint32_t i = 0; i < protoCount; i++) {
        protos[i] = reinterpret_cast<uint8_t *>(gAPI.luaFNewProto(L));
        if (!protos[i]) {
            outError = "failed to allocate proto";
            return 1;
        }
    }

    {
        char bc[64];
        snprintf(bc, sizeof(bc), "ls:deser v=%u protos=%u len=%zu", version, protoCount, len);
        [AethericCrashReporter setBreadcrumb:bc];
    }
    for (uint32_t pi = 0; pi < protoCount; pi++) {
        size_t protoEnd = len;
        if (version >= 12) {
            uint32_t protoBytes = 0;
            if (!readVarInt(protoBytes) || pos + protoBytes > len) {
                outError = "truncated proto payload";
                return 1;
            }
            protoEnd = pos + protoBytes;
        }

        uint8_t *p = protos[pi];
        uint8_t maxstacksize = 0, numparams = 0, nups = 0, isvararg = 0, flags = 0;
        if (!readByte(maxstacksize) || !readByte(numparams) || !readByte(nups) || !readByte(isvararg)) {
            outError = "truncated proto header";
            return 1;
        }
        if (version >= 4 && !readByte(flags)) {
            outError = "truncated proto flags";
            return 1;
        }
        p[off->protoMaxstacksize] = maxstacksize;
        p[off->protoNumparams] = numparams;
        p[off->protoNups] = nups;
        p[off->protoIsVararg] = isvararg;
        p[off->protoFlags] = flags;

        if (typesVersion >= 1) {
            uint32_t typeInfoLen = 0;
            if (!readVarInt(typeInfoLen) || pos + typeInfoLen > protoEnd) {
                outError = "truncated typeinfo";
                return 1;
            }
            pos += typeInfoLen;
        }

        uint32_t sizecode = 0;
        if (!readVarInt(sizecode) || pos + static_cast<size_t>(sizecode) * 4 > protoEnd) {
            outError = "truncated code";
            return 1;
        }
        void *codeMem = nullptr;
        if (sizecode > 0) {
            codeMem = gAPI.luaMNew(L, static_cast<size_t>(sizecode) * 4, memcat);
            memcpy(codeMem, buf + pos, static_cast<size_t>(sizecode) * 4);
            pos += static_cast<size_t>(sizecode) * 4;
            uint32_t *codeWords = reinterpret_cast<uint32_t *>(codeMem);
            for (uint32_t pc = 0; pc < sizecode;) {
                uint32_t insn = codeWords[pc];
                uint8_t encOp = static_cast<uint8_t>(insn & 0xffu);
                uint8_t rawOp = static_cast<uint8_t>(encOp * 203u);
                int opLen = Luau::getOpLength(static_cast<LuauOpcode>(rawOp));
                if (opLen < 1) {
                    opLen = 1;
                }
                uint8_t decOp = gAPI.opcodeTable ? gAPI.opcodeTable[encOp] : encOp;
                codeWords[pc] = (insn & ~0xffu) | static_cast<uint32_t>(decOp);
                if (rawOp == LOP_CALLFB && pc + 1u < sizecode && gAPI.opcodeTable) {
                    codeWords[pc] = (insn & ~0xffu) | gAPI.opcodeTable[static_cast<uint8_t>(LOP_CALL * 227u)];
                    codeWords[pc + 1u] = gAPI.opcodeTable[static_cast<uint8_t>(LOP_NOP * 227u)];
                } else if (rawOp == LOP_CONSTRUCT && pc + 1u < sizecode) {
                    codeWords[pc + 1u] = 0xFFFFFFFFu;
                }
                pc += static_cast<uint32_t>(opLen);
            }
        }
        if (off->protoCaps) {
            *reinterpret_cast<const uint64_t **>(p + off->protoCaps) = &kFullCapabilities;
        }
        *reinterpret_cast<void **>(p + off->protoCode) = codeMem;
        *reinterpret_cast<void **>(p + off->protoCodeEntry) = codeMem;
        *reinterpret_cast<int32_t *>(p + off->protoSizeCode) = static_cast<int32_t>(sizecode);

        uint32_t sizek = 0;
        if (!readVarInt(sizek)) {
            outError = "truncated constant count";
            return 1;
        }
        BridgeTValue *kPtr = nullptr;
        if (sizek > 0) {
            kPtr = reinterpret_cast<BridgeTValue *>(gAPI.luaMNew(L, static_cast<size_t>(sizek) * sizeof(BridgeTValue), memcat));
            memset(kPtr, 0, static_cast<size_t>(sizek) * sizeof(BridgeTValue));
        }
        *reinterpret_cast<void **>(p + off->protoK) = kPtr;
        *reinterpret_cast<int32_t *>(p + off->protoSizeK) = static_cast<int32_t>(sizek);

        for (uint32_t ci = 0; ci < sizek; ci++) {
            uint8_t ctype = 0;
            if (!readByte(ctype)) {
                outError = "truncated constant";
                return 1;
            }
            BridgeTValue *tv = &kPtr[ci];
            switch (ctype) {
                case 0:
                    tv->tt = AETHERIC_LUA_TNIL;
                    break;
                case 1: {
                    uint8_t bval = 0;
                    if (!readByte(bval)) return 1;
                    tv->value = bval ? 1 : 0;
                    tv->tt = AETHERIC_LUA_TBOOLEAN;
                    break;
                }
                case 2: {
                    if (pos + 8 > protoEnd) return 1;
                    memcpy(&tv->value, buf + pos, 8);
                    pos += 8;
                    tv->tt = AETHERIC_LUA_TNUMBER;
                    break;
                }
                case 3: {
                    uint32_t sid = 0;
                    if (!readVarInt(sid)) return 1;
                    if (sid > 0 && sid <= strings.size()) {
                        tv->value = reinterpret_cast<uint64_t>(strings[sid - 1]);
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
                    gEnvAPI.createtable(L, 0, static_cast<int>(tlen));
                    int tblIdx = gEnvAPI.gettop(L);
                    for (uint32_t ti = 0; ti < tlen; ti++) {
                        uint32_t kIdx = 0;
                        if (!readVarInt(kIdx)) {
                            gEnvAPI.settop(L, -2);
                            return 1;
                        }
                        if (kIdx < sizek && gEnvAPI.rawset && gEnvAPI.pushnil) {
                            gEnvAPI.pushnil(L);
                            auto *kTv = reinterpret_cast<BridgeTValue *>(gEnvAPI.toobject(L, -1));
                            if (kTv) *kTv = kPtr[kIdx];
                            gEnvAPI.pushnil(L);
                            auto *vTv = reinterpret_cast<BridgeTValue *>(gEnvAPI.toobject(L, -1));
                            if (vTv) {
                                vTv->value = 0;
                                vTv->extra = 0;
                                vTv->tt = AETHERIC_LUA_TNUMBER;
                            }
                            gEnvAPI.rawset(L, tblIdx);
                        }
                    }
                    auto *tblTv = reinterpret_cast<BridgeTValue *>(gEnvAPI.toobject(L, -1));
                    if (tblTv) {
                        *tv = *tblTv;
                    }
                    gEnvAPI.settop(L, -2);
                    break;
                }
                case 6: {
                    uint32_t pid = 0;
                    if (!readVarInt(pid)) return 1;
                    if (pid < protos.size()) {
                        uint8_t nups = protos[pid][off->protoNups];
                        uint8_t *subCl = reinterpret_cast<uint8_t *>(gAPI.luaFNewLclosure(L, static_cast<int>(nups), env, protos[pid]));
                        if (subCl) {
                            for (uint8_t u = 0; u < nups; u++) {
                                auto *uTv = reinterpret_cast<BridgeTValue *>(subCl + off->closureLUprefs) + u;
                                uTv->value = 0;
                                uTv->extra = 0;
                                uTv->tt = AETHERIC_LUA_TNIL;
                            }
                            tv->value = reinterpret_cast<uint64_t>(subCl);
                            tv->tt = AETHERIC_LUA_TFUNCTION;
                            gEnvAPI.pushnil(L);
                            auto *cTv = reinterpret_cast<BridgeTValue *>(gEnvAPI.toobject(L, -1));
                            if (cTv) {
                                *cTv = *tv;
                                gAPI.setProtoCaps(L, -1, &kFullCapabilities);
                            }
                            gEnvAPI.settop(L, -2);
                        }
                    }
                    break;
                }
                case 7: {
                    if (pos + 16 > protoEnd) return 1;
                    float vec[4] = {};
                    memcpy(vec, buf + pos, 16);
                    pos += 16;
                    memcpy(&tv->value, vec, 8);
                    memcpy(&tv->extra, &vec[2], 4);
                    tv->tt = AETHERIC_LUA_TVECTOR;
                    break;
                }
                case 8: {
                    uint32_t tlen = 0;
                    if (!readVarInt(tlen)) return 1;
                    gEnvAPI.createtable(L, 0, static_cast<int>(tlen));
                    int tblIdx = gEnvAPI.gettop(L);
                    for (uint32_t ti = 0; ti < tlen; ti++) {
                        uint32_t kIdx = 0, cVal = 0;
                        if (!readVarInt(kIdx) || !readU32(cVal)) {
                            gEnvAPI.settop(L, -2);
                            return 1;
                        }
                        if (kIdx < sizek && (cVal < sizek || cVal == 0xFFFFFFFFu) && gEnvAPI.rawset && gEnvAPI.pushnil) {
                            gEnvAPI.pushnil(L);
                            auto *kTv = reinterpret_cast<BridgeTValue *>(gEnvAPI.toobject(L, -1));
                            if (kTv) *kTv = kPtr[kIdx];
                            gEnvAPI.pushnil(L);
                            auto *vTv = reinterpret_cast<BridgeTValue *>(gEnvAPI.toobject(L, -1));
                            if (vTv) {
                                if (cVal < sizek) {
                                    *vTv = kPtr[cVal];
                                } else {
                                    vTv->value = 0;
                                    vTv->extra = 0;
                                    vTv->tt = AETHERIC_LUA_TNUMBER;
                                }
                            }
                            gEnvAPI.rawset(L, tblIdx);
                        }
                    }
                    auto *tblTv = reinterpret_cast<BridgeTValue *>(gEnvAPI.toobject(L, -1));
                    if (tblTv) {
                        *tv = *tblTv;
                    }
                    gEnvAPI.settop(L, -2);
                    break;
                }
                case 11: {
                    if (pos + 32 > protoEnd) return 1;
                    double dvec[4] = {};
                    memcpy(dvec, buf + pos, 32);
                    pos += 32;
                    float fvec[3] = {static_cast<float>(dvec[0]), static_cast<float>(dvec[1]), static_cast<float>(dvec[2])};
                    memcpy(&tv->value, fvec, 8);
                    memcpy(&tv->extra, &fvec[2], 4);
                    tv->tt = AETHERIC_LUA_TVECTOR;
                    break;
                }
                default:
                    outError = "unsupported constant tag";
                    return 1;
            }
        }

        uint32_t sizep = 0;
        if (!readVarInt(sizep)) {
            outError = "truncated child protos";
            return 1;
        }
        void **pArr = nullptr;
        if (sizep > 0) {
            pArr = reinterpret_cast<void **>(gAPI.luaMNew(L, static_cast<size_t>(sizep) * sizeof(void *), memcat));
            for (uint32_t j = 0; j < sizep; j++) {
                uint32_t cid = 0;
                if (!readVarInt(cid) || cid >= protos.size()) {
                    outError = "invalid child proto";
                    return 1;
                }
                pArr[j] = protos[cid];
            }
        }
        *reinterpret_cast<void **>(p + off->protoP) = pArr;
        *reinterpret_cast<int32_t *>(p + off->protoSizeP) = static_cast<int32_t>(sizep);

        uint32_t linedefined = 0, debugnameId = 0;
        if (!readVarInt(linedefined) || !readVarInt(debugnameId)) {
            outError = "truncated proto debug info";
            return 1;
        }
        *reinterpret_cast<int32_t *>(p + off->protoLinedefined) = static_cast<int32_t>(linedefined);
        *reinterpret_cast<void **>(p + off->protoSource) = sourceTs;
        if (debugnameId > 0 && debugnameId <= strings.size()) {
            *reinterpret_cast<void **>(p + off->protoDebugname) = strings[debugnameId - 1];
        }

        uint8_t hasLines = 0;
        if (readByte(hasLines) && hasLines) {
            uint8_t lg = 0;
            if (readByte(lg) && sizecode > 0 && lg < 32 && pos + sizecode <= protoEnd) {
                *reinterpret_cast<uint8_t *>(p + off->protoLinegaplog2) = lg;
                uint32_t intervals = ((sizecode - 1) >> lg) + 1;
                uint32_t alignedCode = (sizecode + 3u) & ~3u;
                uint32_t totalBytes = alignedCode + intervals * 4u;
                if (pos + sizecode + intervals * 4u <= protoEnd) {
                    uint8_t *liBuf = reinterpret_cast<uint8_t *>(gAPI.luaMNew(L, totalBytes, memcat));
                    uint8_t *lineBytes = liBuf;
                    int32_t *absLines = reinterpret_cast<int32_t *>(liBuf + alignedCode);
                    uint8_t lastOff = 0;
                    for (uint32_t li = 0; li < sizecode; li++) {
                        lastOff = static_cast<uint8_t>(lastOff + buf[pos++]);
                        lineBytes[li] = lastOff;
                    }
                    int32_t lastLine = 0;
                    for (uint32_t ai = 0; ai < intervals; ai++) {
                        int32_t delta = 0;
                        memcpy(&delta, buf + pos, 4);
                        pos += 4;
                        lastLine += delta;
                        absLines[ai] = lastLine;
                    }
                    *reinterpret_cast<void **>(p + off->protoLineinfo) = lineBytes;
                    *reinterpret_cast<void **>(p + off->protoAbslineinfo) = absLines;
                    *reinterpret_cast<uint32_t *>(p + off->protoSizeLineinfo) = totalBytes;
                }
            }
        }

        uint8_t hasDebug = 0;
        if (readByte(hasDebug) && hasDebug) {
            uint32_t nLocals = 0;
            if (readVarInt(nLocals)) {
                for (uint32_t li = 0; li < nLocals; li++) {
                    uint32_t ln = 0, spc = 0, epc = 0;
                    uint8_t reg = 0;
                    readVarInt(ln);
                    readVarInt(spc);
                    readVarInt(epc);
                    readByte(reg);
                }
            }
            uint32_t nUpvals = 0;
            if (readVarInt(nUpvals)) {
                void **uvArr = nUpvals
                    ? reinterpret_cast<void **>(gAPI.luaMNew(L, static_cast<size_t>(nUpvals) * sizeof(void *), memcat))
                    : nullptr;
                if (uvArr && off->protoUpvalues) {
                    *reinterpret_cast<void ***>(p + off->protoUpvalues) = uvArr;
                }
                if (off->protoSizeUpvalues) {
                    *reinterpret_cast<uint32_t *>(p + off->protoSizeUpvalues) = nUpvals;
                }
                for (uint32_t ui = 0; ui < nUpvals; ui++) {
                    uint32_t un = 0;
                    readVarInt(un);
                    if (uvArr) {
                        uvArr[ui] = (un > 0 && un <= strings.size()) ? strings[un - 1] : nullptr;
                    }
                }
            }
        }

        if (version >= 12) {
            pos = protoEnd;
        } else {
            uint32_t fbCount = 0;
            if (readVarInt(fbCount)) {
                for (uint32_t fi = 0; fi < fbCount; fi++) {
                    uint8_t kind = 0;
                    if (readByte(kind) && (kind == 0 || kind == 1)) {
                        uint32_t arg = 0;
                        readVarInt(arg);
                    }
                }
            }
            if ((flags & 8u) != 0) {
                uint32_t cost = 0;
                readVarInt(cost);
            }
        }
    }

    uint32_t mainId = 0;
    if (!readVarInt(mainId) || mainId >= protos.size()) {
        outError = "invalid main proto";
        return 1;
    }
    [AethericCrashReporter setBreadcrumb:"ls:newlclosure"];
    void *mainCl = gAPI.luaFNewLclosure(L, 0, env, protos[mainId]);
    if (!mainCl) {
        outError = "failed to create main closure";
        return 1;
    }
    gEnvAPI.pushnil(L);
    auto *topTv = reinterpret_cast<BridgeTValue *>(gEnvAPI.toobject(L, -1));
    topTv->value = reinterpret_cast<uint64_t>(mainCl);
    topTv->extra = 0;
    topTv->tt = AETHERIC_LUA_TFUNCTION;
    [AethericCrashReporter setBreadcrumb:"ls:setcaps"];
    gAPI.setProtoCaps(L, -1, &kFullCapabilities);
    [AethericCrashReporter setBreadcrumb:"ls:deser_done"];
    return 0;
}

static int bridgeLoadCompiled(lua_State *L, const char *cname, const std::string &bytecode, std::string &outError) {
    if (!bytecode.empty() && static_cast<uint8_t>(bytecode[0]) > 14 && bytecode.size() < 0x100 && gAPI.luauLoad) {
        [AethericCrashReporter setBreadcrumb:"ls:luauLoad"];
        int st = gAPI.luauLoad(L, cname, bytecode.data(), bytecode.size(), 0);
        if (st == 0) {
            gAPI.setProtoCaps(L, -1, &kFullCapabilities);
            return 0;
        }
        size_t errLen = 0;
        const char *errMsg = gAPI.luaToLString ? gAPI.luaToLString(L, -1, &errLen) : nullptr;
        outError = (errMsg && errLen) ? std::string(errMsg, errLen) : "load error";
        if (gAPI.luaSetTop) {
            gAPI.luaSetTop(L, -2);
        }
    }
    int st = bridgeDeserializeBytecode(L, cname, bytecode, outError);
    if (st != 0) {
        if (outError.empty()) {
            outError = "load error";
        }
        if (gEnvAPI.pushlstring) {
            gEnvAPI.pushlstring(L, outError.data(), outError.size());
        }
    }
    return st;
}

static int bridgeCompileAndLoad(lua_State *L, const char *source, size_t len, const char *chunkname) {
    if (!L || !source || !gAPI.luauLoad || !gEnvAPI.pushlstring || !gAPI.setProtoCaps) {
        return 1;
    }
    std::string bytecode;
    std::string compileErr;
    {
        char bs[64];
        snprintf(bs, sizeof(bs), "ls:compile len=%zu", len);
        [AethericCrashReporter setBreadcrumb:bs];
    }
    if (!compileForRoblox(source, len, bytecode, compileErr)) {
        if (compileErr.empty()) {
            compileErr = "compile error";
        }
        gEnvAPI.pushlstring(L, compileErr.data(), compileErr.size());
        return 1;
    }
    const char *cname = (chunkname && chunkname[0]) ? chunkname : "=Aetheric";
    std::string loadErr;
    {
        char bb[64];
        snprintf(bb, sizeof(bb), "ls:compiled bc=%zu b0=%u", bytecode.size(), bytecode.empty() ? 0u : (unsigned)(uint8_t)bytecode[0]);
        [AethericCrashReporter setBreadcrumb:bb];
    }
    return bridgeLoadCompiled(L, cname, bytecode, loadErr);
}

static uint32_t bridgeGetIdentity(lua_State *L) {
    if (!L || !gAPI.luaGetThreadData || !gAPI.off) {
        return 0;
    }
    uint8_t *extra = reinterpret_cast<uint8_t *>(gAPI.luaGetThreadData(L));
    if (!isPlausiblePtr(reinterpret_cast<uintptr_t>(extra))) {
        return 0;
    }
    return *reinterpret_cast<uint32_t *>(extra + gAPI.off->extraIdentity);
}

static void bridgeSetIdentity(lua_State *L, uint32_t identity) {
    if (!L || !gAPI.luaGetThreadData || !gAPI.off) {
        return;
    }
    uint8_t *extra = reinterpret_cast<uint8_t *>(gAPI.luaGetThreadData(L));
    if (!isPlausiblePtr(reinterpret_cast<uintptr_t>(extra))) {
        return;
    }
    *reinterpret_cast<uint32_t *>(extra + gAPI.off->extraIdentity) = identity;
}

static uint64_t bridgeGetCapabilities(lua_State *L) {
    if (!L || !gAPI.luaGetThreadData || !gAPI.off) {
        return 0;
    }
    uint8_t *extra = reinterpret_cast<uint8_t *>(gAPI.luaGetThreadData(L));
    if (!isPlausiblePtr(reinterpret_cast<uintptr_t>(extra))) {
        return 0;
    }
    return *reinterpret_cast<uint64_t *>(extra + gAPI.off->extraCapabilities);
}

static void bridgeSetCapabilities(lua_State *L, uint64_t caps) {
    if (!L || !gAPI.luaGetThreadData || !gAPI.off) {
        return;
    }
    uint8_t *extra = reinterpret_cast<uint8_t *>(gAPI.luaGetThreadData(L));
    if (!isPlausiblePtr(reinterpret_cast<uintptr_t>(extra))) {
        return;
    }
    *reinterpret_cast<uint64_t *>(extra + gAPI.off->extraCapabilities) = caps;
}

static void bridgeSetProtoCaps(lua_State *L, int idx, const uint64_t *capsPtr) {
    if (!L || !capsPtr || !gAPI.off || !gAPI.off->setProtoCapabilities || !gEnvAPI.toobject) {
        return;
    }
    auto *tv = reinterpret_cast<const BridgeTValue *>(gEnvAPI.toobject(L, idx));
    if (!tv || tv->tt != AETHERIC_LUA_TFUNCTION || !tv->value) {
        return;
    }
    const uint8_t *cl = reinterpret_cast<const uint8_t *>(tv->value);
    if (*reinterpret_cast<const uint8_t *>(cl + gAPI.off->closureIsC) != 0) {
        return;
    }
    uintptr_t fn = static_cast<uintptr_t>(gAPI.slide) + gAPI.off->setProtoCapabilities;
    const uint64_t *stableCaps = (*capsPtr == kFullCapabilities) ? &kFullCapabilities : capsPtr;
    reinterpret_cast<FnSetProtoCaps>(fn)(L, idx, stableCaps);
}

static void bridgeLogMessage(const char *msg) {
    if (!msg) {
        return;
    }
    NSString *ns = [NSString stringWithUTF8String:msg];
    if (ns) {
        [ModMenuManager appendLog:ns];
    }
}

static int bridgeGetRef(lua_State *L, int ref) {
    if (!L || !gEnvAPI.rawgeti || !gEnvAPI.pushnil) {
        return 0;
    }
    if (ref <= 0) {
        gEnvAPI.pushnil(L);
        return 0;
    }
    return gEnvAPI.rawgeti(L, AETHERIC_LUA_REGISTRYINDEX, ref);
}

struct RawTV {
    uint64_t value;
    uint32_t extra;
    int32_t tt;
};

static int rawIsCFunction(lua_State *L, int idx) {
    auto *o = reinterpret_cast<RawTV *>(gEnvAPI.toobject(L, idx));
    if (!o || o->tt != AETHERIC_LUA_TFUNCTION || !o->value) return 0;
    return reinterpret_cast<uint8_t *>(o->value)[gEnvAPI.offsets->closureIsC] ? 1 : 0;
}

static int rawIsLFunction(lua_State *L, int idx) {
    auto *o = reinterpret_cast<RawTV *>(gEnvAPI.toobject(L, idx));
    if (!o || o->tt != AETHERIC_LUA_TFUNCTION || !o->value) return 0;
    return reinterpret_cast<uint8_t *>(o->value)[gEnvAPI.offsets->closureIsC] ? 0 : 1;
}

static void populateEnvAPI(intptr_t slide, const VersionOffsets *off) {
    auto at = [slide](uintptr_t rva) -> uintptr_t {
        return rva ? (static_cast<uintptr_t>(slide) + rva) : 0;
    };
    memset(&gEnvAPI, 0, sizeof(gEnvAPI));
    gEnvAPI.slide = slide;
    gEnvAPI.offsets = off;
    gEnvAPI.toobject = reinterpret_cast<decltype(gEnvAPI.toobject)>(at(off->luaAToObject));
    gEnvAPI.newthread = reinterpret_cast<decltype(gEnvAPI.newthread)>(at(off->luaNewThread));
    gEnvAPI.xpush = reinterpret_cast<decltype(gEnvAPI.xpush)>(at(off->luaXPush));
    gEnvAPI.xmove = reinterpret_cast<decltype(gEnvAPI.xmove)>(at(off->luaXMove));
    gEnvAPI.getthreaddata = reinterpret_cast<decltype(gEnvAPI.getthreaddata)>(at(off->luaGetThreadData));
    gEnvAPI.setthreaddata = reinterpret_cast<decltype(gEnvAPI.setthreaddata)>(at(off->luaSetThreadData));
    gEnvAPI.gettop = reinterpret_cast<decltype(gEnvAPI.gettop)>(at(off->luaGetTop));
    gEnvAPI.settop = reinterpret_cast<decltype(gEnvAPI.settop)>(at(off->luaSetTop));
    gEnvAPI.pushvalue = reinterpret_cast<decltype(gEnvAPI.pushvalue)>(at(off->luaPushValue));
    gEnvAPI.remove = reinterpret_cast<decltype(gEnvAPI.remove)>(at(off->luaRemove));
    gEnvAPI.insert = reinterpret_cast<decltype(gEnvAPI.insert)>(at(off->luaInsert));
    gEnvAPI.replace = reinterpret_cast<decltype(gEnvAPI.replace)>(at(off->luaReplace));
    gEnvAPI.type = reinterpret_cast<decltype(gEnvAPI.type)>(at(off->luaType));
    gEnvAPI.typename_fn = reinterpret_cast<decltype(gEnvAPI.typename_fn)>(at(off->luaTypename));
    gEnvAPI.iscfunction = rawIsCFunction;
    gEnvAPI.isLfunction = rawIsLFunction;
    gEnvAPI.tolstring = reinterpret_cast<decltype(gEnvAPI.tolstring)>(at(off->luaToLString));
    gEnvAPI.toboolean = reinterpret_cast<decltype(gEnvAPI.toboolean)>(at(off->luaToBoolean));
    gEnvAPI.tonumberx = reinterpret_cast<decltype(gEnvAPI.tonumberx)>(at(off->luaToNumberX));
    gEnvAPI.tointegerx = reinterpret_cast<decltype(gEnvAPI.tointegerx)>(at(off->luaToIntegerX));
    gEnvAPI.objlen = reinterpret_cast<decltype(gEnvAPI.objlen)>(at(off->luaObjLen));
    gEnvAPI.tocfunction = reinterpret_cast<decltype(gEnvAPI.tocfunction)>(at(off->luaToCFunction));
    gEnvAPI.touserdata = reinterpret_cast<decltype(gEnvAPI.touserdata)>(at(off->luaToUserdata));
    gEnvAPI.touserdatatagged = reinterpret_cast<decltype(gEnvAPI.touserdatatagged)>(at(off->luaToUserdataTagged));
    gEnvAPI.getuserdatatag = reinterpret_cast<decltype(gEnvAPI.getuserdatatag)>(at(off->luaGetUserdataTag));
    gEnvAPI.newuserdatataggedwithmetatable = reinterpret_cast<decltype(gEnvAPI.newuserdatataggedwithmetatable)>(at(off->luaNewUserdataTaggedMetatable));
    gEnvAPI.pushnil = reinterpret_cast<decltype(gEnvAPI.pushnil)>(at(off->luaPushNil));
    gEnvAPI.pushnumber = reinterpret_cast<decltype(gEnvAPI.pushnumber)>(at(off->luaPushNumber));
    gEnvAPI.pushinteger = reinterpret_cast<decltype(gEnvAPI.pushinteger)>(at(off->luaPushInteger));
    gEnvAPI.pushlstring = reinterpret_cast<decltype(gEnvAPI.pushlstring)>(at(off->luaPushLString));
    gEnvAPI.pushstring = reinterpret_cast<decltype(gEnvAPI.pushstring)>(at(off->luaPushString));
    gEnvAPI.pushboolean = reinterpret_cast<decltype(gEnvAPI.pushboolean)>(at(off->luaPushBoolean));
    gEnvAPI.pushcclosurek = reinterpret_cast<decltype(gEnvAPI.pushcclosurek)>(at(off->luaPushCClosureK));
    gEnvAPI.pushlightuserdata = reinterpret_cast<decltype(gEnvAPI.pushlightuserdata)>(at(off->luaPushLightUserdata));
    gEnvAPI.pushthread = reinterpret_cast<decltype(gEnvAPI.pushthread)>(at(off->luaPushThread));
    gEnvAPI.createtable = reinterpret_cast<decltype(gEnvAPI.createtable)>(at(off->luaCreateTable));
    gEnvAPI.gettable = reinterpret_cast<decltype(gEnvAPI.gettable)>(at(off->luaGetTable));
    gEnvAPI.getfield = reinterpret_cast<decltype(gEnvAPI.getfield)>(at(off->luaGetField));
    gEnvAPI.rawgetfield = reinterpret_cast<decltype(gEnvAPI.rawgetfield)>(at(off->luaRawGetField));
    gEnvAPI.rawget = reinterpret_cast<decltype(gEnvAPI.rawget)>(at(off->luaRawGet));
    gEnvAPI.rawgeti = reinterpret_cast<decltype(gEnvAPI.rawgeti)>(at(off->luaRawGetI));
    gEnvAPI.settable = reinterpret_cast<decltype(gEnvAPI.settable)>(at(off->luaSetTable));
    gEnvAPI.setfield = reinterpret_cast<decltype(gEnvAPI.setfield)>(at(off->luaSetField));
    gEnvAPI.rawsetfield = reinterpret_cast<decltype(gEnvAPI.rawsetfield)>(at(off->luaRawSetField));
    gEnvAPI.rawset = reinterpret_cast<decltype(gEnvAPI.rawset)>(at(off->luaRawSet));
    gEnvAPI.rawseti = reinterpret_cast<decltype(gEnvAPI.rawseti)>(at(off->luaRawSetI));
    gEnvAPI.getmetatable = reinterpret_cast<decltype(gEnvAPI.getmetatable)>(at(off->luaGetMetatable));
    gEnvAPI.setmetatable = reinterpret_cast<decltype(gEnvAPI.setmetatable)>(at(off->luaSetMetatable));
    gEnvAPI.getreadonly = reinterpret_cast<decltype(gEnvAPI.getreadonly)>(at(off->luaGetReadOnly));
    gEnvAPI.setreadonly = reinterpret_cast<decltype(gEnvAPI.setreadonly)>(at(off->luaSetReadOnly));
    gEnvAPI.setsafeenv = reinterpret_cast<decltype(gEnvAPI.setsafeenv)>(at(off->luaSetSafeEnv));
    gEnvAPI.setfenv = reinterpret_cast<decltype(gEnvAPI.setfenv)>(at(off->luaSetFenv));
    gEnvAPI.getfenv = reinterpret_cast<decltype(gEnvAPI.getfenv)>(at(off->luaGetFenv));
    gEnvAPI.next = reinterpret_cast<decltype(gEnvAPI.next)>(at(off->luaNext));
    gEnvAPI.getupvalue = reinterpret_cast<decltype(gEnvAPI.getupvalue)>(at(off->luaGetUpvalue));
    gEnvAPI.setupvalue = reinterpret_cast<decltype(gEnvAPI.setupvalue)>(at(off->luaSetUpvalue));
    gEnvAPI.ref = reinterpret_cast<decltype(gEnvAPI.ref)>(at(off->luaRef));
    gEnvAPI.unref = reinterpret_cast<decltype(gEnvAPI.unref)>(at(off->luaUnref));
    gEnvAPI.getref = bridgeGetRef;
    gEnvAPI.clonefunction = reinterpret_cast<decltype(gEnvAPI.clonefunction)>(at(off->luaCloneFunction));
    gEnvAPI.namecallatom = reinterpret_cast<decltype(gEnvAPI.namecallatom)>(at(off->luaNamecallAtom));
    gEnvAPI.call = reinterpret_cast<decltype(gEnvAPI.call)>(at(off->luaCall));
    gEnvAPI.luau_load = reinterpret_cast<decltype(gEnvAPI.luau_load)>(at(off->luauLoad));
    gEnvAPI.luaD_call = reinterpret_cast<decltype(gEnvAPI.luaD_call)>(at(off->luaDCallYield));
    gEnvAPI.luaD_pcall = reinterpret_cast<decltype(gEnvAPI.luaD_pcall)>(at(off->luaDPcall));
    gEnvAPI.luaF_call = reinterpret_cast<decltype(gEnvAPI.luaF_call)>(at(off->luaFCall));
    gEnvAPI.pcall = (off->luaDPcall && (off->luaDCallYield || off->luaFCall)) ? bridgeSafePCall : reinterpret_cast<decltype(gEnvAPI.pcall)>(at(off->luaPCall));
    gEnvAPI.visitgco = reinterpret_cast<decltype(gEnvAPI.visitgco)>(at(off->luaMVisitGco));
    gEnvAPI.newLclosure = reinterpret_cast<decltype(gEnvAPI.newLclosure)>(at(off->luaFNewLclosure));
    gEnvAPI.newCclosure = reinterpret_cast<decltype(gEnvAPI.newCclosure)>(at(off->luaFNewCclosure));
    gEnvAPI.copyProto = reinterpret_cast<decltype(gEnvAPI.copyProto)>(at(off->luaFCopyProto));
    gEnvAPI.newLstr = reinterpret_cast<decltype(gEnvAPI.newLstr)>(at(off->luaSNewLstr));
    gEnvAPI.set_proto_caps = bridgeSetProtoCaps;
    gEnvAPI.compile_and_load = bridgeCompileAndLoad;
    gEnvAPI.compile_source = [](const char *src, size_t srcLen, void (*cb)(const char *bc, size_t bcLen, void *ud), void *ud) -> int {
        if (!src || !cb) return 1;
        std::string bc;
        std::string err;
        if (!compileForRoblox(src, srcLen, bc, err)) {
            return 1;
        }
        cb(bc.data(), bc.size(), ud);
        return 0;
    };
    gEnvAPI.compile_to_bc = [](const char *src, size_t srcLen, void (*onOk)(const char *bc, size_t bcLen, void *ud), void (*onErr)(const char *err, size_t errLen, void *ud), void *ud) -> int {
        if (!src || !onOk) return 1;
        std::string bc;
        std::string err;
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
        std::string loadErr;
        std::string bcStr(bc, bcLen);
        return bridgeLoadCompiled(L, (chunkname && chunkname[0]) ? chunkname : "=loadstring", bcStr, loadErr);
    };
    gEnvAPI.lua_error = reinterpret_cast<decltype(gEnvAPI.lua_error)>(at(off->luaError));
    gEnvAPI.task_spawn = reinterpret_cast<decltype(gEnvAPI.task_spawn)>(at(off->taskSpawn));
    gEnvAPI.sandbox_thread = reinterpret_cast<decltype(gEnvAPI.sandbox_thread)>(at(off->sandboxThread));
    gEnvAPI.get_identity = bridgeGetIdentity;
    gEnvAPI.set_identity = bridgeSetIdentity;
    gEnvAPI.get_capabilities = bridgeGetCapabilities;
    gEnvAPI.set_capabilities = bridgeSetCapabilities;
    gEnvAPI.log_message = bridgeLogMessage;
}

static void ensureEnvRegistered(lua_State *baseState, void *sc) {
    if (!baseState || !gAPI.valid()) {
        return;
    }
    if (gRegisteredEnvState == baseState) {
        return;
    }
    if (gRegisteredEnvState != nullptr) {
        AethericResetEnvAPI();
    }
    gEnvAPI.base_state = baseState;
    gEnvAPI.script_context = sc;
    AethericRegisterEnvAPI(baseState, &gEnvAPI);
    gRegisteredEnvState = baseState;
    [ModMenuManager appendLog:@"Executor environment ready"];
}

static bool resolveRobloxLib() {
    if (gAPI.valid()) {
        return true;
    }
    uint32_t count = _dyld_image_count();
    intptr_t slide = 0;
    bool found = false;
    for (uint32_t i = 0; i < count; i++) {
        const char *name = _dyld_get_image_name(i);
        if (!name) {
            continue;
        }
        if (strstr(name, "RobloxLib.framework/RobloxLib") != nullptr) {
            slide = _dyld_get_image_vmaddr_slide(i);
            found = true;
            break;
        }
    }
    if (!found) {
        gLastAttachDiag = @"RobloxLib.framework/RobloxLib not loaded";
        return false;
    }

    const VersionOffsets *off = selectVersionOffsets();
    if (!off) {
        NSString *v = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
        gLastAttachDiag = [NSString stringWithFormat:@"Roblox %@ is not supported yet", v ?: @"?"];
        return false;
    }
    auto at = [slide](uintptr_t rva) -> uintptr_t {
        return rva ? (static_cast<uintptr_t>(slide) + rva) : 0;
    };

    gAPI.slide                 = slide;
    gAPI.off                   = off;
    gAPI.mutexLock             = reinterpret_cast<FnMutexLock>(at(off->mutexLock));
    gAPI.mutexUnlock           = reinterpret_cast<FnMutexUnlock>(at(off->mutexUnlock));
    gAPI.luaNewThread          = reinterpret_cast<FnLuaNewThread>(at(off->luaNewThread));
    gAPI.luaGetTop             = reinterpret_cast<FnLuaGetTop>(at(off->luaGetTop));
    gAPI.luaSetTop             = reinterpret_cast<FnLuaSetTop>(at(off->luaSetTop));
    gAPI.luaReplace            = reinterpret_cast<FnLuaReplace>(at(off->luaReplace));
    gAPI.luaToLString          = reinterpret_cast<FnLuaToLString>(at(off->luaToLString));
    gAPI.luaGetThreadData      = reinterpret_cast<FnLuaGetThreadData>(at(off->luaGetThreadData));
    gAPI.luauLoad              = reinterpret_cast<FnLuauLoad>(at(off->luauLoad));
    gAPI.opcodeTable           = reinterpret_cast<const uint8_t *>(at(off->opcodeTable));
    gAPI.setProtoCaps          = off->setProtoCapabilities ? bridgeSetProtoCaps : nullptr;
    gAPI.spawnCFunction        = reinterpret_cast<FnSpawnCFunction>(at(off->spawnCFunction));
    gAPI.sandboxThread         = reinterpret_cast<FnSandboxThread>(at(off->sandboxThread));
    gAPI.taskSpawn             = reinterpret_cast<FnTaskSpawn>(at(off->taskSpawn));
    gAPI.luaFNewProto          = reinterpret_cast<FnLuaFNewProto>(at(off->luaFNewProto));
    gAPI.luaMNew               = reinterpret_cast<FnLuaMNew>(at(off->luaMNew));
    gAPI.luaFNewLclosure       = reinterpret_cast<FnLuaFNewLclosure>(at(off->luaFNewLclosure));
    gAPI.luaSNewLstr           = reinterpret_cast<FnLuaSNewLstr>(at(off->luaSNewLstr));
    gAPI.getSingleSurfaceApp   = reinterpret_cast<FnGetSingleSurfaceApp>(at(off->getSingleSurfaceApp));
    gAPI.singleSurfaceIsInGame = reinterpret_cast<FnSingleSurfaceIsInGame>(at(off->singleSurfaceIsInGame));
    populateEnvAPI(slide, off);
    if (!gAPI.valid()) {
        gLastAttachDiag = [NSString stringWithFormat:@"ResolvedAPI invalid slide=0x%lx ver=%s", (long)slide, off ? off->shortVersion : "nil"];
        return false;
    }
    return true;
}

struct CompileJob {
    const char *src;
    size_t len;
    std::string *outBytecode;
    std::string *outError;
    bool ok;
};

static void compileForRobloxOnce(CompileJob *job, const char *psrc, size_t plen) {
    Luau::Allocator allocator;
    Luau::AstNameTable names(allocator);
    Luau::ParseOptions parseOptions;
    Luau::ParseResult parseResult = Luau::Parser::parse(psrc, plen, names, allocator, parseOptions);
    if (!parseResult.errors.empty()) {
        const Luau::ParseError &err = parseResult.errors.front();
        *job->outError = Luau::format(":%d: %s", err.getLocation().begin.line + 1, err.what());
        job->ok = false;
        return;
    }

    try {
        Luau::CompileOptions compileOptions;
        compileOptions.optimizationLevel = 1;
        compileOptions.debugLevel = plen > 131072 ? 1 : 2;
        compileOptions.typeInfoLevel = 0;
        compileOptions.coverageLevel = 0;

        Luau::BytecodeBuilder bcb;
        bcb.setEncodeRobloxOpcodes(true);
        Luau::compileOrThrow(bcb, parseResult, names, compileOptions);
        *job->outBytecode = bcb.getBytecode();
        job->ok = !job->outBytecode->empty();
    } catch (const Luau::CompileError &e) {
        *job->outError = Luau::format(":%d: %s", e.getLocation().begin.line + 1, e.what());
        job->ok = false;
    } catch (const std::exception &e) {
        *job->outError = e.what();
        job->ok = false;
    }
}

static void compileForRobloxCore(CompileJob *job) {
    const char *src = job->src;
    size_t len = job->len;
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

static void *compileForRobloxThreadEntry(void *arg) {
    compileForRobloxCore(reinterpret_cast<CompileJob *>(arg));
    return nullptr;
}

static bool compileForRoblox(const char *src, size_t len, std::string &outBytecode, std::string &outError) {
    if (!src || len == 0) {
        outError = "empty source";
        return false;
    }
    CompileJob job{src, len, &outBytecode, &outError, false};
    if (len > 4096) {
        pthread_attr_t attr;
        if (pthread_attr_init(&attr) == 0) {
            pthread_attr_setstacksize(&attr, len > 65536 ? (16u * 1024u * 1024u) : (8u * 1024u * 1024u));
            pthread_t tid = nullptr;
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

static lua_State *decodeGlobalState(void *scriptContext) {
    if (!scriptContext || !gAPI.off) {
        return nullptr;
    }
    const VersionOffsets *off = gAPI.off;
    const uint8_t ttOff = (off->shortVersion && strncmp(off->shortVersion, "2.751.", 6) == 0) ? 0 : 1;
    for (uint32_t idx = 0; idx < 8; idx++) {
        uintptr_t encAddr = reinterpret_cast<uintptr_t>(scriptContext) +
                            off->scriptContextState0 +
                            static_cast<uintptr_t>(idx) * off->scriptContextStride;
        uint32_t rawLo = *reinterpret_cast<const uint32_t *>(encAddr);
        uint32_t rawHi = *reinterpret_cast<const uint32_t *>(encAddr + 4);
        uint32_t key = static_cast<uint32_t>(encAddr);
        uint32_t lo = off->stateUsesXor ? (rawLo ^ key) : (rawLo - key);
        uint32_t hi = off->stateUsesXor ? (rawHi ^ key) : (rawHi - key);
        uintptr_t candidate = (static_cast<uint64_t>(hi) << 32) | static_cast<uint64_t>(lo);
        if (!isPlausiblePtr(candidate)) {
            continue;
        }
        const uint8_t *rawObj = reinterpret_cast<const uint8_t *>(candidate);
        if (rawObj[ttOff] != AETHERIC_LUA_TTHREAD) {
            continue;
        }
        lua_State *L = reinterpret_cast<lua_State *>(candidate);
        void *ud = gAPI.luaGetThreadData(L);
        if (isPlausiblePtr(reinterpret_cast<uintptr_t>(ud))) {
            return L;
        }
        uintptr_t gPtr = *reinterpret_cast<const uintptr_t *>(rawObj + off->luaStateGlobal);
        if (isPlausiblePtr(gPtr)) {
            return L;
        }
    }
    return nullptr;
}

static void *resolveDataModelFromScriptContext(void *sc) {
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
            int32_t t = *reinterpret_cast<const int32_t *>(reinterpret_cast<const uint8_t *>(dmBase) + gAPI.off->dataModelType);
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

static bool isUGCGameJob(void *job, int32_t *outType = nullptr, int32_t *outSubType = nullptr) {
    if (!job || !gAPI.off) {
        return false;
    }
    uintptr_t scAddr = *reinterpret_cast<const uintptr_t *>(reinterpret_cast<const uint8_t *>(job) + gAPI.off->whsjScriptContext);
    if (!isPlausiblePtr(scAddr)) {
        return false;
    }
    void *sc = reinterpret_cast<void *>(scAddr);
    if (!decodeGlobalState(sc)) {
        return false;
    }
    void *dm = resolveDataModelFromScriptContext(sc);
    if (!isPlausiblePtr(reinterpret_cast<uintptr_t>(dm))) {
        return gAPI.off->whsjIsNonLuaApp != 0 &&
               (*reinterpret_cast<const uint8_t *>(reinterpret_cast<const uint8_t *>(job) + gAPI.off->whsjIsNonLuaApp) != 0);
    }
    int32_t dmType = -1;
    int32_t subType = -1;
    if (gAPI.off->dataModelType != 0) {
        dmType = *reinterpret_cast<const int32_t *>(reinterpret_cast<const uint8_t *>(dm) + gAPI.off->dataModelType);
    }
    if (gAPI.off->dataModelSubType != 0) {
        subType = *reinterpret_cast<const int32_t *>(reinterpret_cast<const uint8_t *>(dm) + gAPI.off->dataModelSubType);
    }
    if (outType) {
        *outType = dmType;
    }
    if (outSubType) {
        *outSubType = subType;
    }
    std::string dmName = readDataModelName(dm);
    if (dmName == "Ugc") {
        return true;
    }
    if (dmName == "LuaApp") {
        return false;
    }
    if (dmType == 0) {
        return true;
    }
    if (dmType == 4) {
        return subType == 1;
    }
    if (gAPI.off->whsjIsNonLuaApp != 0) {
        return *reinterpret_cast<const uint8_t *>(reinterpret_cast<const uint8_t *>(job) + gAPI.off->whsjIsNonLuaApp) != 0;
    }
    return false;
}

static bool isJobInTaskSchedulerLocked(void *targetJob) {
    if (!targetJob || !gAPI.off) {
        return false;
    }
    uintptr_t tsSlot = static_cast<uintptr_t>(gAPI.slide) + gAPI.off->taskSchedulerPtr;
    void *ts = *reinterpret_cast<void **>(tsSlot);
    if (!isPlausiblePtr(reinterpret_cast<uintptr_t>(ts))) {
        return false;
    }
    bool found = false;
    MutexGuardLayout guard{};
    void *mtx = reinterpret_cast<uint8_t *>(ts) + gAPI.off->taskSchedulerMutex;
    gAPI.mutexLock(&guard, mtx, 0);

    uintptr_t *vec = reinterpret_cast<uintptr_t *>(reinterpret_cast<uint8_t *>(ts) + gAPI.off->taskSchedulerJobs);
    uintptr_t beginAddr = vec[0];
    uintptr_t endAddr = vec[1];
    if (isPlausiblePtr(beginAddr) && endAddr > beginAddr && (endAddr - beginAddr) <= 0x100000) {
        size_t count = (endAddr - beginAddr) / 16;
        uintptr_t *entries = reinterpret_cast<uintptr_t *>(beginAddr);
        for (size_t i = 0; i < count; i++) {
            if (reinterpret_cast<void *>(entries[i * 2]) == targetJob) {
                found = true;
                break;
            }
        }
    }

    gAPI.mutexUnlock(&guard);
    return found;
}

static void *findWaitingHybridScriptsJob() {
    const VersionOffsets *off = gAPI.off;
    if (!off) {
        gLastAttachDiag = @"off=nil";
        return nullptr;
    }
    uintptr_t tsSlot = static_cast<uintptr_t>(gAPI.slide) + off->taskSchedulerPtr;
    void *ts = *reinterpret_cast<void **>(tsSlot);
    if (!isPlausiblePtr(reinterpret_cast<uintptr_t>(ts))) {
        gLastAttachDiag = [NSString stringWithFormat:@"ver=%s slide=0x%lx ts=0x%lx invalid",
                           off->shortVersion, (long)gAPI.slide, (unsigned long)ts];
        return nullptr;
    }

    uintptr_t targetVtable = static_cast<uintptr_t>(gAPI.slide) + off->whsjVtable;
    void *bestType0Job = nullptr;
    void *bestOtherUGCJob = nullptr;
    void *fallbackInGameJob = nullptr;
    size_t jobCount = 0;
    size_t whsjHits = 0;
    size_t whsjNameHits = 0;
    size_t decodeFail = 0;
    size_t dm4Rejected = 0;
    uintptr_t sampleJobVt = 0;
    uintptr_t sampleSc = 0;
    int32_t sampleDmType = -99;
    int32_t sampleSubType = -99;
    std::string subTypesStr;
    std::string dmNamesStr;
    std::string sampleNames;

    MutexGuardLayout guard{};
    void *mtx = reinterpret_cast<uint8_t *>(ts) + off->taskSchedulerMutex;
    gAPI.mutexLock(&guard, mtx, 0);

    uintptr_t *vec = reinterpret_cast<uintptr_t *>(reinterpret_cast<uint8_t *>(ts) + off->taskSchedulerJobs);
    uintptr_t beginAddr = vec[0];
    uintptr_t endAddr = vec[1];
    if (isPlausiblePtr(beginAddr) && endAddr > beginAddr && (endAddr - beginAddr) <= 0x100000) {
        jobCount = (endAddr - beginAddr) / 16;
        uintptr_t *entries = reinterpret_cast<uintptr_t *>(beginAddr);
        for (size_t i = 0; i < jobCount; i++) {
            uintptr_t jobAddr = entries[i * 2];
            if (!isPlausiblePtr(jobAddr)) {
                continue;
            }
            uintptr_t vt = *reinterpret_cast<uintptr_t *>(jobAddr);
            if (!sampleJobVt) {
                sampleJobVt = vt;
            }
            std::string jname = readJobName(jobAddr);
            if (i < 4 && !jname.empty()) {
                if (!sampleNames.empty()) sampleNames += ",";
                sampleNames += jname;
            }
            bool vtMatch = (vt == targetVtable) || (gHookedJob && reinterpret_cast<void *>(jobAddr) == gHookedJob);
            bool nameMatch = (jname == "WaitingHybridScriptsJob");
            if (!vtMatch && !nameMatch) {
                continue;
            }
            if (vtMatch) whsjHits++;
            if (nameMatch) whsjNameHits++;
            void *candidate = reinterpret_cast<void *>(jobAddr);
            uintptr_t scAddr = *reinterpret_cast<const uintptr_t *>(reinterpret_cast<const uint8_t *>(candidate) + off->whsjScriptContext);
            if (!sampleSc) sampleSc = scAddr;
            int32_t dmType = -1;
            int32_t subType = -1;
            if (!isUGCGameJob(candidate, &dmType, &subType)) {
                void *scPtr = isPlausiblePtr(scAddr) ? reinterpret_cast<void *>(scAddr) : nullptr;
                bool decoded = scPtr && (decodeGlobalState(scPtr) != nullptr);
                if (scPtr && !decoded) {
                    decodeFail++;
                }
                if (dmType == 4) {
                    dm4Rejected++;
                }
                std::string dmName = scPtr ? readDataModelName(resolveDataModelFromScriptContext(scPtr)) : std::string();
                if (!dmNamesStr.empty()) dmNamesStr += ",";
                dmNamesStr += dmName.empty() ? "?" : dmName;
                if (decoded && dmName != "LuaApp") {
                    fallbackInGameJob = candidate;
                }
                sampleDmType = dmType;
                sampleSubType = subType;
                if (!subTypesStr.empty()) subTypesStr += ",";
                subTypesStr += std::to_string(dmType) + ":" + std::to_string(subType);
                continue;
            }
            sampleDmType = dmType;
            sampleSubType = subType;
            if (dmType == 0 || (dmType == 4 && subType == 1)) {
                bestType0Job = candidate;
            } else {
                bestOtherUGCJob = candidate;
            }
        }
    }

    gAPI.mutexUnlock(&guard);
    void *result = bestType0Job ? bestType0Job : bestOtherUGCJob;
    if (!result && fallbackInGameJob && whsjHits >= 2 && gAPI.getSingleSurfaceApp && gAPI.singleSurfaceIsInGame) {
        void *app = gAPI.getSingleSurfaceApp();
        if (isPlausiblePtr(reinterpret_cast<uintptr_t>(app))) {
            void *impl = *reinterpret_cast<void **>(reinterpret_cast<uint8_t *>(app) + 8);
            if (isPlausiblePtr(reinterpret_cast<uintptr_t>(impl)) && gAPI.singleSurfaceIsInGame(app)) {
                result = fallbackInGameJob;
            }
        }
    }
    if (!result) {
        gLastAttachDiag = [NSString stringWithFormat:@"ver=%s slide=0x%lx ts=0x%lx vec=[0x%lx..0x%lx] jobs=%zu vtHits=%zu nameHits=%zu sc=0x%lx decFail=%zu dm4=%zu dmType=%d sub=%d subs=[%s] dms=[%s] sampVt=0x%lx names=[%s]",
                           off->shortVersion, (long)gAPI.slide, (unsigned long)ts,
                           (unsigned long)beginAddr, (unsigned long)endAddr,
                           jobCount, whsjHits, whsjNameHits, (unsigned long)sampleSc,
                           decodeFail, dm4Rejected, (int)sampleDmType, (int)sampleSubType,
                           subTypesStr.c_str(), dmNamesStr.c_str(),
                           (unsigned long)(sampleJobVt ? (sampleJobVt - gAPI.slide) : 0),
                           sampleNames.c_str()];
    }
    return result;
}

static NSString *luaLongBracketEncode(NSString *text) {
    NSString *s = text ?: @"";
    for (NSUInteger eqCount = 0; eqCount < 16; eqCount++) {
        NSMutableString *eq = [NSMutableString string];
        for (NSUInteger i = 0; i < eqCount; i++) {
            [eq appendString:@"="];
        }
        NSString *closeTok = [NSString stringWithFormat:@"]%@]", eq];
        if ([s rangeOfString:closeTok].location == NSNotFound) {
            NSString *openTok = [NSString stringWithFormat:@"[%@[", eq];
            NSString *prefix = [s hasPrefix:@"\n"] ? @"\n" : @"";
            return [NSString stringWithFormat:@"%@%@%@%@", openTok, prefix, s, closeTok];
        }
    }
    return @"\"\"";
}

static NSString *preprocessHttpLoadstrings(NSString *source, NSString **outError) {
    NSString *current = source;
    for (int depth = 0; depth < 3; depth++) {
        if (!current || current.length == 0) {
            return current;
        }
        NSString *trimmed = [current stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (trimmed.length > 32768) {
            return current;
        }
        NSString *standalonePat = @"^loadstring\\s*\\(\\s*(?:game\\s*:\\s*HttpGet(?:Async)?|game\\s*\\.\\s*HttpGet(?:Async)?\\(\\s*game\\s*,|httpget)\\s*(?:\\(\\s*)?[\"'](https?://[^\"']+)[\"']\\s*(?:,\\s*(?:true|false))?\\s*\\)\\s*\\)\\s*(?:\\(\\s*\\))?\\s*;?\\s*$";
        NSRegularExpression *standaloneRx = [NSRegularExpression regularExpressionWithPattern:standalonePat options:NSRegularExpressionCaseInsensitive error:nil];
        NSTextCheckingResult *standaloneMatch = standaloneRx ? [standaloneRx firstMatchInString:trimmed options:0 range:NSMakeRange(0, trimmed.length)] : nil;
        if (standaloneMatch && standaloneMatch.numberOfRanges >= 2) {
            NSString *url = [trimmed substringWithRange:[standaloneMatch rangeAtIndex:1]];
            if ([url.lowercaseString containsString:@"luarmor.net"]) {
                return current;
            }
            [AethericCrashReporter setBreadcrumb:"execute:http_fetch"];
            [ModMenuManager appendLog:[NSString stringWithFormat:@"System: Fetching %@", url]];
            AethericHTTPResponse *resp = [AethericNetworking performRequestWithURL:url method:@"GET" headers:nil body:nil];
            if (!resp.success || !resp.body) {
                if (outError) {
                    *outError = [NSString stringWithFormat:@"HTTP fetch failed (status %ld)", (long)resp.statusCode];
                }
                return nil;
            }
            if (resp.rawBody.length && ![[NSString alloc] initWithData:resp.rawBody encoding:NSUTF8StringEncoding]) {
                return current;
            }
            [ModMenuManager appendLog:[NSString stringWithFormat:@"System: Loaded %lu bytes from URL", (unsigned long)resp.body.length]];
            current = resp.body;
            continue;
        }

        NSString *callPat = @"(?:game\\s*:\\s*HttpGet(?:Async)?\\s*\\(\\s*|game\\s*\\.\\s*HttpGet(?:Async)?\\s*\\(\\s*game\\s*,\\s*|httpget\\s*\\(\\s*)[\"'](https?://[^\"']+)[\"']\\s*(?:,\\s*(?:true|false)\\s*)?\\)";
        NSRegularExpression *callRx = [NSRegularExpression regularExpressionWithPattern:callPat options:NSRegularExpressionCaseInsensitive error:nil];
        NSArray<NSTextCheckingResult *> *matches = callRx ? [callRx matchesInString:current options:0 range:NSMakeRange(0, current.length)] : nil;
        if (!matches || matches.count == 0) {
            return current;
        }

        NSMutableDictionary<NSString *, NSString *> *cache = [NSMutableDictionary dictionary];
        NSMutableString *rewritten = [current mutableCopy];
        [AethericCrashReporter setBreadcrumb:"execute:http_fetch"];
        NSMutableSet<NSString *> *urls = [NSMutableSet set];
        for (NSTextCheckingResult *m in matches) {
            if (m.numberOfRanges >= 2) {
                NSString *u = [current substringWithRange:[m rangeAtIndex:1]];
                if (![u.lowercaseString containsString:@"luarmor.net"]) {
                    [urls addObject:u];
                }
            }
        }
        if (urls.count > 1) {
            NSLock *cl = [[NSLock alloc] init];
            dispatch_group_t grp = dispatch_group_create();
            dispatch_queue_t q = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
            for (NSString *u in urls) {
                dispatch_group_async(grp, q, ^{
                    AethericHTTPResponse *r = [AethericNetworking performRequestWithURL:u method:@"GET" headers:nil body:nil];
                    if (r.success && r.body && (!r.rawBody.length || [[NSString alloc] initWithData:r.rawBody encoding:NSUTF8StringEncoding])) {
                        [cl lock];
                        cache[u] = r.body;
                        [cl unlock];
                    }
                });
            }
            dispatch_group_wait(grp, DISPATCH_TIME_FOREVER);
        }
        for (NSInteger idx = static_cast<NSInteger>(matches.count) - 1; idx >= 0; idx--) {
            NSTextCheckingResult *m = matches[static_cast<NSUInteger>(idx)];
            if (m.numberOfRanges < 2) {
                continue;
            }
            NSString *url = [current substringWithRange:[m rangeAtIndex:1]];
            if ([url.lowercaseString containsString:@"luarmor.net"]) {
                continue;
            }
            NSString *body = cache[url];
            if (!body) {
                [ModMenuManager appendLog:[NSString stringWithFormat:@"System: Fetching %@", url]];
                AethericHTTPResponse *resp = [AethericNetworking performRequestWithURL:url method:@"GET" headers:nil body:nil];
                if (!resp.success || !resp.body) {
                    continue;
                }
                if (resp.rawBody.length && ![[NSString alloc] initWithData:resp.rawBody encoding:NSUTF8StringEncoding]) {
                    continue;
                }
                body = resp.body;
                cache[url] = body;
            }
            [rewritten replaceCharactersInRange:m.range withString:luaLongBracketEncode(body)];
        }
        return rewritten;
    }
    return current;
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

static void executeOneOnVMThread(lua_State *baseState, QueuedScript &&item) {
    if (item.bytecode.empty()) {
        return;
    }
    static int sHelperGen = 0;
    int envGen = AethericEnvGeneration();
    if (envGen > 0 && envGen != sHelperGen) {
        sHelperGen = envGen;
        std::string hbc;
        std::string he;
        if (compileForRoblox(kHelperSrc, sizeof(kHelperSrc) - 1, hbc, he)) {
            int hTop = gAPI.luaGetTop(baseState);
            lua_State *hco = gAPI.luaNewThread(baseState);
            if (hco) {
                void *hExtra = gAPI.luaGetThreadData(hco);
                if (isPlausiblePtr(reinterpret_cast<uintptr_t>(hExtra)) && gAPI.off) {
                    *reinterpret_cast<uint32_t *>(reinterpret_cast<uint8_t *>(hExtra) + gAPI.off->extraIdentity) = 8;
                    *reinterpret_cast<uint64_t *>(reinterpret_cast<uint8_t *>(hExtra) + gAPI.off->extraCapabilities) = kFullCapabilities;
                    *reinterpret_cast<uint64_t *>(reinterpret_cast<uint8_t *>(hExtra) + gAPI.off->extraScript) = 0;
                    *reinterpret_cast<uint64_t *>(reinterpret_cast<uint8_t *>(hExtra) + gAPI.off->extraScript + 8) = 0;
                }
                if (gAPI.sandboxThread && gAPI.luaReplace) {
                    gAPI.sandboxThread(hco);
                    gAPI.luaReplace(hco, AETHERIC_LUA_GLOBALSINDEX);
                }
                AethericAttachThreadEnv(hco);
                gAPI.luaSetTop(hco, 0);
                std::string hlErr;
                if (bridgeLoadCompiled(hco, "=__aeth_helpers", hbc, hlErr) == 0) {
                    gAPI.setProtoCaps(hco, -1, &kFullCapabilities);
                    bridgeSafePCall(hco, 0, 0, 0);
                }
                gAPI.luaSetTop(hco, 0);
            }
            gAPI.luaSetTop(baseState, hTop);
        }
        [ModMenuManager appendLog:[NSString stringWithFormat:@"Debug: helpers y=%d go=%d", AethericEnvHelperType(baseState, "__aeth_y"), AethericEnvHelperType(baseState, "__aeth_go")]];
    }
    if (!item.preview.empty()) {
        NSString *prevNs = [[NSString alloc] initWithBytes:item.preview.data()
                                                    length:item.preview.size()
                                                  encoding:NSUTF8StringEncoding];
        if (prevNs) {
            [AethericCrashReporter setLastExec:prevNs];
        }
    }

    int savedTop = gAPI.luaGetTop(baseState);
    lua_State *co = gAPI.luaNewThread(baseState);
    if (!co) {
        gAPI.luaSetTop(baseState, savedTop);
        [ModMenuManager appendLog:@"Error: Could not create script thread"];
        [AethericCrashReporter reportExecError:@"thread" message:@"Could not create script thread"];
        return;
    }

    void *coExtra = gAPI.luaGetThreadData(co);
    if (isPlausiblePtr(reinterpret_cast<uintptr_t>(coExtra)) && gAPI.off) {
        *reinterpret_cast<uint32_t *>(reinterpret_cast<uint8_t *>(coExtra) + gAPI.off->extraIdentity) = 8;
        *reinterpret_cast<uint64_t *>(reinterpret_cast<uint8_t *>(coExtra) + gAPI.off->extraCapabilities) = kFullCapabilities;
        *reinterpret_cast<uint64_t *>(reinterpret_cast<uint8_t *>(coExtra) + gAPI.off->extraScript) = 0;
        *reinterpret_cast<uint64_t *>(reinterpret_cast<uint8_t *>(coExtra) + gAPI.off->extraScript + 8) = 0;
    }

    if (gAPI.sandboxThread && gAPI.luaReplace) {
        gAPI.sandboxThread(co);
        gAPI.luaReplace(co, AETHERIC_LUA_GLOBALSINDEX);
    }

    [AethericCrashReporter setBreadcrumb:"execute:attach_env"];
    AethericAttachThreadEnv(co);
    if (gEnvAPI.getfield && gEnvAPI.type && gEnvAPI.settop) {
        gEnvAPI.getfield(co, AETHERIC_LUA_GLOBALSINDEX, "getgenv");
        int ggType = gEnvAPI.type(co, -1);
        gEnvAPI.settop(co, -2);
        if (ggType != AETHERIC_LUA_TFUNCTION) {
            [ModMenuManager appendLog:[NSString stringWithFormat:@"Warn: co getgenv type=%d", ggType]];
        }
    }

    [AethericCrashReporter setBreadcrumb:"execute:load"];
    gAPI.luaSetTop(co, 0);
    std::string loadErr;
    int loadStatus = bridgeLoadCompiled(co, "=Aetheric", item.bytecode, loadErr);
    if (loadStatus != 0) {
        gAPI.luaSetTop(co, 0);
        gAPI.luaSetTop(baseState, savedTop);
        @autoreleasepool {
            NSString *msg = loadErr.empty()
                ? @"load error"
                : [NSString stringWithUTF8String:loadErr.c_str()];
            [ModMenuManager appendLog:[NSString stringWithFormat:@"Error: Failed to load script (%@)", msg]];
            [AethericCrashReporter reportExecError:@"load" message:msg];
        }
        return;
    }

    [AethericCrashReporter rearm];
    [AethericCrashReporter setBreadcrumb:"execute:spawn"];
    gAPI.setProtoCaps(co, -1, &kFullCapabilities);
    if (gAPI.taskSpawn) {
        gAPI.taskSpawn(co);
    } else {
        gAPI.spawnCFunction(co);
    }
    [AethericCrashReporter setBreadcrumb:"execute:done"];
    gAPI.luaSetTop(baseState, savedTop);
    @autoreleasepool {
        [ModMenuManager appendLog:@"Script executed successfully"];
        [AethericMenu trackStatEvent:@"script_executed" eventId:[[NSUUID UUID] UUIDString]];
    }
}

static uint64_t hook_whsj_step(void *job, const void *stats) {
    FnWHSJStep orig = gOrigStep;
    uint64_t res = orig ? orig(job, stats) : 0;

    if (gInExec) {
        return res;
    }

    QueuedScript nextScript;
    bool hasNext = false;
    lua_State *L = nullptr;
    void *sc = nullptr;
    if (!os_unfair_lock_trylock(&gBridgeLock)) {
        return res;
    }
    {
        struct Unlock { ~Unlock() { os_unfair_lock_unlock(&gBridgeLock); } } unlock;
        if (!gAttached || job != gHookedJob) {
            return res;
        }
        if (*reinterpret_cast<void **>(job) != &gCloneVtableStorage[kVtablePrefixSlots]) {
            return res;
        }
        if (!isUGCGameJob(job)) {
            return res;
        }
        sc = *reinterpret_cast<void **>(reinterpret_cast<uint8_t *>(job) + gAPI.off->whsjScriptContext);
        L = decodeGlobalState(sc);
        if (!L) {
            return res;
        }
        gScriptContext = sc;
        gGlobalState = L;
        if (!gExecQueue.empty()) {
            nextScript = std::move(gExecQueue.front());
            gExecQueue.erase(gExecQueue.begin());
            hasNext = true;
        }
    }

    gInExec = true;
    gExecBusy.store(true);
    struct Reset { ~Reset() { gInExec = false; gExecBusy.store(false); } } reset;
    @autoreleasepool {
        [AethericCrashReporter setBreadcrumb:"whsj:register_env"];
        ensureEnvRegistered(L, sc);
        [AethericCrashReporter setBreadcrumb:"whsj:pump_frame"];
        AethericPumpEnvFrame(L);
    }
    if (hasNext) {
        executeOneOnVMThread(L, std::move(nextScript));
    }
    [AethericCrashReporter setBreadcrumb:"whsj:idle"];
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
    return res;
}

static void detachLocked(bool clearQueue) {
    if (gHookedJob && gOrigVtable && isJobInTaskSchedulerLocked(gHookedJob)) {
        void ***vtSlot = reinterpret_cast<void ***>(gHookedJob);
        if (*vtSlot == &gCloneVtableStorage[kVtablePrefixSlots]) {
            *vtSlot = gOrigVtable;
        }
    }
    gHookedJob = nullptr;
    gOrigVtable = nullptr;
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
    [AethericCrashReporter setBreadcrumb:"session:ended"];
}

static bool isInGameSessionInternal() {
    if (!resolveRobloxLib()) {
        return false;
    }
    if (gAPI.getSingleSurfaceApp && gAPI.singleSurfaceIsInGame) {
        void *app = gAPI.getSingleSurfaceApp();
        if (isPlausiblePtr(reinterpret_cast<uintptr_t>(app))) {
            void *impl = *reinterpret_cast<void **>(reinterpret_cast<uint8_t *>(app) + 8);
            if (isPlausiblePtr(reinterpret_cast<uintptr_t>(impl)) && gAPI.singleSurfaceIsInGame(app)) {
                return true;
            }
        }
    }
    return findWaitingHybridScriptsJob() != nullptr;
}

static bool attachLocked() {
    if (!resolveRobloxLib()) {
        return false;
    }

    void *job = findWaitingHybridScriptsJob();
    if (!job) {
        if (gHookedJob || gAttached) {
            detachLocked(false);
        }
        return false;
    }

    void *sc = *reinterpret_cast<void **>(reinterpret_cast<uint8_t *>(job) + gAPI.off->whsjScriptContext);
    if (!isPlausiblePtr(reinterpret_cast<uintptr_t>(sc))) {
        gLastAttachDiag = [NSString stringWithFormat:@"attachLocked: sc=0x%lx invalid job=0x%lx",
                           (unsigned long)sc, (unsigned long)job];
        return false;
    }

    lua_State *L = decodeGlobalState(sc);
    if (!L) {
        gLastAttachDiag = [NSString stringWithFormat:@"attachLocked: decodeGlobalState failed sc=0x%lx job=0x%lx",
                           (unsigned long)sc, (unsigned long)job];
        return false;
    }

    if (gAttached && gHookedJob == job) {
        gScriptContext = sc;
        gGlobalState = L;
        return true;
    }

    if (gHookedJob && gHookedJob != job) {
        detachLocked(false);
    }

    void ***vtSlot = reinterpret_cast<void ***>(job);
    void **curVt = *vtSlot;
    if (!isPlausiblePtr(reinterpret_cast<uintptr_t>(curVt))) {
        gLastAttachDiag = [NSString stringWithFormat:@"attachLocked: curVt=0x%lx invalid job=0x%lx",
                           (unsigned long)curVt, (unsigned long)job];
        return false;
    }

    gScriptContext = sc;
    gGlobalState = L;
    gAttached = true;

    if (curVt != &gCloneVtableStorage[kVtablePrefixSlots]) {
        memcpy(gCloneVtableStorage,
               curVt - kVtablePrefixSlots,
               (kVtablePrefixSlots + kVtableCopySlots) * sizeof(void *));
        gOrigVtable = curVt;
        gOrigStep = reinterpret_cast<FnWHSJStep>(curVt[kWHSJStepSlot]);
        gCloneVtableStorage[kVtablePrefixSlots + kWHSJStepSlot] = reinterpret_cast<void *>(&hook_whsj_step);
        gHookedJob = job;
        __atomic_thread_fence(__ATOMIC_RELEASE);
        *vtSlot = &gCloneVtableStorage[kVtablePrefixSlots];
    }
    return true;
}

static void schedulePendingAttachRetry(NSInteger remaining) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        bool attached = false;
        bool hasPending = false;
        bool inGame = false;
        {
            ScopedUnfairLock lock(&gBridgeLock);
            hasPending = !gExecQueue.empty();
            if (!hasPending) {
                gPendingRetryScheduled = false;
                return;
            }
            attached = attachLocked();
            if (attached) {
                gPendingRetryScheduled = false;
                return;
            }
            inGame = isInGameSessionInternal();
            if (remaining <= 0 || !inGame) {
                gPendingRetryScheduled = false;
            }
        }
        if (!attached && hasPending && remaining > 0 && inGame) {
            schedulePendingAttachRetry(remaining - 1);
        } else if (!attached && hasPending) {
            [ModMenuManager appendLog:@"Error: Could not run script (VM unavailable)"];
        }
    });
}

}

@implementation AethericScriptBridge

+ (instancetype)shared {
    static AethericScriptBridge *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[AethericScriptBridge alloc] init];
    });
    return instance;
}

- (BOOL)attach {
    ScopedUnfairLock lock(&gBridgeLock);
    return attachLocked() ? YES : NO;
}

- (void)detach {
    {
        ScopedUnfairLock lock(&gBridgeLock);
        if (gHookedJob && gOrigVtable && isJobInTaskSchedulerLocked(gHookedJob)) {
            void ***vtSlot = reinterpret_cast<void ***>(gHookedJob);
            if (*vtSlot == &gCloneVtableStorage[kVtablePrefixSlots]) {
                *vtSlot = gOrigVtable;
            }
        }
        gHookedJob = nullptr;
        gOrigVtable = nullptr;
        gScriptContext = nullptr;
        gGlobalState = nullptr;
        gAttached = false;
        gPendingRetryScheduled = false;
        gExecQueue.clear();
    }
    for (int i = 0; i < 500 && gExecBusy.load(); i++) {
        usleep(1000);
    }
    ScopedUnfairLock lock(&gBridgeLock);
    detachLocked(true);
    gPendingRetryScheduled = false;
}

- (BOOL)isAttached {
    ScopedUnfairLock lock(&gBridgeLock);
    return (resolveRobloxLib() && gAttached && gHookedJob && gGlobalState != nullptr) ? YES : NO;
}

- (BOOL)isInGameSession {
    ScopedUnfairLock lock(&gBridgeLock);
    return isInGameSessionInternal() ? YES : NO;
}

- (NSInteger)checkSessionHealth {
    if (gExecBusy.load()) {
        return 1;
    }
    ScopedUnfairLock lock(&gBridgeLock);
    if (!resolveRobloxLib()) {
        return 0;
    }
    void *job = findWaitingHybridScriptsJob();
    if (!job) {
        if (gHookedJob || gAttached) {
            detachLocked(false);
        }
        return 0;
    }
    if (gAttached && gHookedJob == job) {
        void *sc = *reinterpret_cast<void **>(reinterpret_cast<uint8_t *>(job) + gAPI.off->whsjScriptContext);
        if (isPlausiblePtr(reinterpret_cast<uintptr_t>(sc))) {
            lua_State *L = decodeGlobalState(sc);
            if (L && L == gGlobalState) {
                return 1;
            }
        }
    }
    return attachLocked() ? 2 : 0;
}

- (BOOL)executeSource:(NSString *)source error:(NSString * _Nullable * _Nullable)errorOut {
    if (!source || source.length == 0) {
        if (errorOut) {
            *errorOut = @"Empty script source";
        }
        return NO;
    }

    bool ready = false;
    {
        ScopedUnfairLock lock(&gBridgeLock);
        ready = (resolveRobloxLib() && gAttached && gHookedJob && gGlobalState != nullptr) || attachLocked() || isInGameSessionInternal();
    }
    if (!ready) {
        if (errorOut) {
            *errorOut = @"Luau VM not ready yet — join a game session first";
        }
        return NO;
    }

    NSString *sourceCopy = [source copy];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *fetchErr = nil;
        NSString *resolved = preprocessHttpLoadstrings(sourceCopy, &fetchErr);
        if (!resolved) {
            [ModMenuManager appendLog:[NSString stringWithFormat:@"Error: %@", fetchErr ?: @"HTTP fetch failed"]];
            [AethericCrashReporter reportExecError:@"fetch" message:fetchErr ?: @"HTTP fetch failed"];
            return;
        }
        NSData *utf8Data = [resolved dataUsingEncoding:NSUTF8StringEncoding];
        if (!utf8Data || utf8Data.length == 0) {
            [ModMenuManager appendLog:@"Error: Empty or invalid UTF-8 script"];
            return;
        }
        [AethericCrashReporter setBreadcrumb:"execute:compile"];
        std::string bytecode;
        std::string compileErr;
        CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
        std::string rw;
        const char *cb = static_cast<const char *>(utf8Data.bytes);
        size_t cl = utf8Data.length;
        if (aethRewriteGetObjects(cb, cl, rw)) {
            cb = rw.data();
            cl = rw.size();
        }
        BOOL compiled = compileForRoblox(cb, cl, bytecode, compileErr);
        [ModMenuManager appendLog:[NSString stringWithFormat:@"Debug: compile src=%lu bc=%lu ok=%d ms=%d", (unsigned long)utf8Data.length, (unsigned long)bytecode.size(), (int)compiled, (int)((CFAbsoluteTimeGetCurrent() - t0) * 1000)]];
        if (!compiled) {
            NSString *msg = compileErr.empty()
                ? @"compile error"
                : [NSString stringWithUTF8String:compileErr.c_str()];
            [ModMenuManager appendLog:[NSString stringWithFormat:@"Error: Script syntax error %@", msg]];
            [AethericCrashReporter reportExecError:@"compile" message:msg];
            return;
        }
        QueuedScript item;
        size_t prevLen = utf8Data.length < 160 ? utf8Data.length : 160;
        item.preview.assign(static_cast<const char *>(utf8Data.bytes), prevLen);
        item.bytecode = std::move(bytecode);
        bool needsRetry = false;
        {
            ScopedUnfairLock lock(&gBridgeLock);
            if (!attachLocked()) {
                if (!isInGameSessionInternal()) {
                    [ModMenuManager appendLog:@"Error: Luau VM not ready yet — join a game session first"];
                    return;
                }
                gExecQueue.push_back(std::move(item));
                if (!gPendingRetryScheduled) {
                    gPendingRetryScheduled = true;
                    needsRetry = true;
                }
            } else {
                gExecQueue.push_back(std::move(item));
            }
        }
        if (needsRetry) {
            schedulePendingAttachRetry(120);
        }
    });
    return YES;
}

- (nullable NSString *)lastAttachDiagnostic {
    ScopedUnfairLock lock(&gBridgeLock);
    return gLastAttachDiag;
}

@end
