#include "runtime/env/Internal.h"

#import <CommonCrypto/CommonDigest.h>
#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIKit.h>

#import "ui/MenuView.h"
#import "crash/CrashReporter.h"

#include <atomic>
#include <ctype.h>
#include <math.h>
#include <optional>
#include <os/lock.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <string>
#include <string_view>
#include <unordered_map>
#include <unordered_set>
#include <vector>

namespace {

struct TrackedConnection {
    void *signalObj = nullptr;
    uint64_t id = 0;
    int callbackRef = 0;
    int connUserdataRef = 0;
    bool enabled = true;
    bool connected = true;
};

struct DrawingObject {
    uint64_t id = 0;
    std::string type;
    bool visible = false;
    int zIndex = 0;
    double transparency = 1.0;
    double thickness = 1.0;
    bool filled = false;
    double radius = 0.0;
    double numSides = 16.0;
    double textSize = 16.0;
    int font = 0;
    bool center = false;
    bool outline = false;
    double rounding = 0.0;
    double posX = 0.0;
    double posY = 0.0;
    double sizeX = 0.0;
    double sizeY = 0.0;
    double fromX = 0.0;
    double fromY = 0.0;
    double toX = 0.0;
    double toY = 0.0;
    double pointAX = 0.0;
    double pointAY = 0.0;
    double pointBX = 0.0;
    double pointBY = 0.0;
    double pointCX = 0.0;
    double pointCY = 0.0;
    double pointDX = 0.0;
    double pointDY = 0.0;
    double colR = 1.0;
    double colG = 1.0;
    double colB = 1.0;
    double outR = 0.0;
    double outG = 0.0;
    double outB = 0.0;
    std::string text;
    std::string imageData;
    void *layerRef = nullptr;
};

struct RenderStepBinding {
    std::string name;
    int priority = 0;
    int fnRef = 0;
};

struct PropLookupShared {
    void *ptr = nullptr;
    void *ctrl = nullptr;
};

static os_unfair_lock gRobloxLock = OS_UNFAIR_LOCK_INIT;
static std::unordered_map<void *, std::unordered_map<std::string, int>> gCallbackMap;
static std::vector<TrackedConnection *> gConnections;
static std::unordered_map<uint64_t, TrackedConnection *> gConnById;
static uint64_t gNextConnId = 1;

struct CachedScriptBytecode {
    std::string bytecode;
    uint64_t generation = 0;
};

static std::unordered_map<const void *, CachedScriptBytecode> gScriptBytecodeCache;
static std::unordered_map<void *, std::string> gScriptSourceOverrides;
static std::unordered_map<std::string, bool> gScriptableOverrides;
static std::unordered_map<const void *, uint8_t> gDescClassKindCache;
struct SignalConnIdentity {
    void *desc = nullptr;
    void *owner = nullptr;
};
static std::unordered_map<TrackedConnection *, SignalConnIdentity> gConnIdentities;
static int gHiddenPropTableRef = 0;
static std::unordered_set<const void *> gLoadedModulesSet;
static std::unordered_set<void *> gInvalidatedInstances;
static std::vector<RenderStepBinding> gRenderStepBindings;
static std::vector<int> gPaintSignals;

static std::unordered_map<uint64_t, DrawingObject *> gDrawings;
static uint64_t gNextDrawingId = 1;
static CALayer *gDrawingRootLayer = nil;
static bool gDrawingDirty = false;

static std::atomic<int32_t> gCustomFpsCap{-1};
static bool gLazyLuaHooksInstalled = false;

using FnToInstance = void **(*)(lua_State *L, int idx);
using FnToLuaSignal = void *(*)(lua_State *L, int idx);
using FnPushInstance = void (*)(lua_State *L, void **instSharedPtr);
using FnGetInstancePropsMap = void (*)(PropLookupShared *out, void *inst, void *dummy);
using FnFindPropertyDescriptor = void **(*)(void *map, const std::string_view *name);
struct RobloxOptString {
    union {
        struct {
            char data[23];
            int8_t len;
        } s;
        struct {
            char *ptr;
            uint64_t size;
            uint64_t capFlags;
        } l;
        uint8_t raw[24];
    } str;
    uint8_t engaged;
    uint8_t pad[7];
    RobloxOptString() : engaged(0) { memset(&str, 0, sizeof(str)); }
    ~RobloxOptString() {}
};

using FnRobloxDelete = void (*)(void *ptr);
using FnProtectedStringGet = const void *(*)(const void *ps);
using FnLuaSerializerDecompress = RobloxOptString (*)(const char *data, size_t len);
using FnFLogLookupBool = bool (*)(void *registry, const std::string *name, void *a2, void *a3, void *outPtr, void *a5);
using FnFLogLookupInt = bool (*)(void *registry, const std::string *name, void *a2, void *a3, int *outVal, void *a5);

static uint32_t sRuntimeInstanceTag = 0;

static uint32_t getInstanceTag(void) {
    if (sRuntimeInstanceTag != 0) {
        return sRuntimeInstanceTag;
    }
    const auto *off = gEnvLua.offsets;
    if (!off || !off->instanceTagPtr) {
        return 0;
    }
    return *reinterpret_cast<uint32_t *>(envAtRva(off->instanceTagPtr));
}

static void **extractInstanceShared(lua_State *L, int idx) {
    const auto *off = gEnvLua.offsets;
    if (!off || gEnvLua.type(L, idx) != AETHERIC_LUA_TUSERDATA) {
        return nullptr;
    }
    uint32_t tag = getInstanceTag();
    if (gEnvLua.touserdatatagged) {
        return reinterpret_cast<void **>(gEnvLua.touserdatatagged(L, idx, static_cast<int>(tag)));
    }
    int gotTag = gEnvLua.getuserdatatag(L, idx);
    if (static_cast<uint32_t>(gotTag) == tag) {
        return reinterpret_cast<void **>(gEnvLua.touserdata(L, idx));
    }
    return nullptr;
}

static void pushInstanceShared(lua_State *L, void **instSp) {
    const auto *off = gEnvLua.offsets;
    auto pushInst = reinterpret_cast<FnPushInstance>(envAtRva(off->pushInstance));
    if (pushInst && instSp && instSp[0]) {
        pushInst(L, instSp);
    } else {
        gEnvLua.pushnil(L);
    }
}

static void pushRawInstancePtr(lua_State *L, void *instPtr) {
    if (!instPtr) {
        gEnvLua.pushnil(L);
        return;
    }
    void *pair[2] = {instPtr, nullptr};
    pushInstanceShared(L, pair);
}

static int sOrigNewIndexRef = 0;
static int sOrigConnectRef = 0;
static int sOrigOnceRef = 0;
static int sOrigSigNamecallRef = 0;
static int sOrigBindRef = 0;
static int sOrigUnbindRef = 0;
static int sOrigIndexRef = 0;
static int sOrigNamecallRef = 0;
static int sOrigRequireRef = 0;
static lua_CFunction sOrigIndexC = nullptr;
static lua_CFunction sOrigNewIndexC = nullptr;
static lua_CFunction sOrigNamecallC = nullptr;
static lua_Continuation sOrigNamecallCont = nullptr;
static std::unordered_set<lua_State *> gNamecallHttpYields;
static lua_CFunction sOrigConnectC = nullptr;
static lua_CFunction sOrigOnceC = nullptr;
static lua_CFunction sOrigSigNamecallC = nullptr;
static lua_CFunction sOrigBindC = nullptr;
static lua_CFunction sOrigUnbindC = nullptr;
static lua_CFunction sOrigRequireC = nullptr;
static void *sGameInstancePtr = nullptr;
static void *sHttpServicePtr = nullptr;
static uint32_t sRuntimeSignalTag = 0;
static std::unordered_map<lua_State *, uint32_t> sRequireSavedIdentities;

static void extractSignalIdentity(void *sigObj, void **outDesc, void **outOwner) {
    if (outDesc) {
        *outDesc = nullptr;
    }
    if (outOwner) {
        *outOwner = nullptr;
    }
    uintptr_t p = reinterpret_cast<uintptr_t>(sigObj);
    if (!sigObj || p <= 0x10000ULL || (p & 7ULL) != 0) {
        return;
    }
    void *desc = *reinterpret_cast<void *const *>(reinterpret_cast<const uint8_t *>(sigObj) + 0x18);
    void *owner = *reinterpret_cast<void *const *>(reinterpret_cast<const uint8_t *>(sigObj) + 0x20);
    if (reinterpret_cast<uintptr_t>(desc) >= 0x10000ULL && reinterpret_cast<uintptr_t>(owner) >= 0x10000ULL) {
        if (outDesc) {
            *outDesc = desc;
        }
        if (outOwner) {
            *outOwner = owner;
        }
    }
}

static bool isGcObjectDead(lua_State *L, const uint8_t *obj) {
    const auto *off = gEnvLua.offsets;
    if (!L || !obj || !off || !off->globalGcStopped) {
        return false;
    }
    uint8_t *gPtr = *reinterpret_cast<uint8_t **>(reinterpret_cast<uint8_t *>(L) + off->luaStateGlobal);
    if (!gPtr) {
        return false;
    }
    uint8_t curWhite = gPtr[off->globalGcStopped + 2];
    uint8_t otherWhite = static_cast<uint8_t>((curWhite ^ 3) & 3);
    const uint8_t markedOff = (off->shortVersion && strncmp(off->shortVersion, "2.751.", 6) == 0) ? 1 : 2;
    return (obj[markedOff] & otherWhite & 3) != 0;
}

static int hookForwardCont(lua_State *L, int status);
static int forwardOrigYieldable(lua_State *L, int origRef);

static int requireCont(lua_State *L, int status) {
    (void)status;
    uint32_t prevId = 8;
    bool hasSaved = false;
    os_unfair_lock_lock(&gRobloxLock);
    auto it = sRequireSavedIdentities.find(L);
    if (it != sRequireSavedIdentities.end()) {
        prevId = it->second;
        sRequireSavedIdentities.erase(it);
        hasSaved = true;
    }
    os_unfair_lock_unlock(&gRobloxLock);
    if (hasSaved && gEnvLua.set_identity) {
        gEnvLua.set_identity(L, prevId);
    }
    return gEnvLua.gettop(L);
}

static int hook_requireLua(lua_State *L) {
    if (!envIsExecutorThread(L) && !envIsCallerExecutorLua(L)) {
        return sOrigRequireC ? sOrigRequireC(L) : forwardOrigYieldable(L, sOrigRequireRef);
    }
    uint32_t prevId = gEnvLua.get_identity ? gEnvLua.get_identity(L) : 8;
    if (gEnvLua.set_identity) {
        gEnvLua.set_identity(L, 2);
    }
    int ret = sOrigRequireC ? sOrigRequireC(L) : forwardOrigYieldable(L, sOrigRequireRef);
    if (ret < 0) {
        os_unfair_lock_lock(&gRobloxLock);
        sRequireSavedIdentities[L] = prevId;
        os_unfair_lock_unlock(&gRobloxLock);
        return -1;
    }
    if (gEnvLua.set_identity) {
        gEnvLua.set_identity(L, prevId);
    }
    return ret;
}

static uint32_t getLuaSignalTagSafe(void) {
    if (sRuntimeSignalTag != 0) {
        return sRuntimeSignalTag;
    }
    const auto *off = gEnvLua.offsets;
    if (!off || !off->luaSignalTagPtr) {
        return 0;
    }
    return *reinterpret_cast<uint32_t *>(envAtRva(off->luaSignalTagPtr));
}

static void **extractLuaSignalSafe(lua_State *L, int idx) {
    if (gEnvLua.type(L, idx) != AETHERIC_LUA_TUSERDATA) {
        return nullptr;
    }
    uint32_t tag = getLuaSignalTagSafe();
    if (tag && gEnvLua.touserdatatagged) {
        void **res = reinterpret_cast<void **>(gEnvLua.touserdatatagged(L, idx, static_cast<int>(tag)));
        if (res) {
            return res;
        }
    }
    const auto *off = gEnvLua.offsets;
    if (off && off->toLuaSignal) {
        auto toSig = reinterpret_cast<FnToLuaSignal>(envAtRva(off->toLuaSignal));
        if (toSig) {
            return reinterpret_cast<void **>(toSig(L, idx));
        }
    }
    return nullptr;
}

static int hookCanAllowYield(lua_State *L) {
    return envCanYield(L);
}

static int hookForwardCont(lua_State *L, int status) {
    (void)status;
    return gEnvLua.gettop(L);
}

static int forwardOrigYieldable(lua_State *L, int origRef) {
    if (origRef == 0) {
        return 0;
    }
    const auto *off = gEnvLua.offsets;
    gEnvLua.getref(L, origRef);
    gEnvLua.insert(L, 1);
    void *fnPtr = gEnvLua.toobject(L, 1);
    gEnvLua.luaD_call(L, fnPtr, AETHERIC_LUA_MULTRET, 0);
    uint8_t st = *reinterpret_cast<uint8_t *>(reinterpret_cast<uint8_t *>(L) + off->luaStateStatus);
    if (st == AETHERIC_LUA_YIELD || st == AETHERIC_LUA_BREAK || st == AETHERIC_LUA_BREAK_ALT) {
        return -1;
    }
    return gEnvLua.gettop(L);
}

static bool instanceIsA(lua_State *L, int instIdx, const char *cls);

static bool isHttpServiceInstance(lua_State *L, int idx, void *inst) {
    if (!inst) return false;
    if (sHttpServicePtr && inst == sHttpServicePtr) return true;
    if (instanceIsA(L, idx, "HttpService")) {
        sHttpServicePtr = inst;
        return true;
    }
    return false;
}

static int hook_onIndexLua(lua_State *L) {
    if (!envIsExecutorThread(L) && !envIsCallerExecutorLua(L)) {
        if (sOrigIndexC) {
            return sOrigIndexC(L);
        }
        return forwardOrigYieldable(L, sOrigIndexRef);
    }
    if (gEnvLua.type(L, 2) == AETHERIC_LUA_TSTRING) {
        const char *key = gEnvLua.tolstring(L, 2, nullptr);
        if (key && strcmp(key, "Source") == 0) {
            void **instSp = extractInstanceShared(L, 1);
            if (instSp && instSp[0]) {
                std::string ovSrc;
                bool hasOv = false;
                os_unfair_lock_lock(&gRobloxLock);
                auto ov = gScriptSourceOverrides.find(instSp[0]);
                if (ov != gScriptSourceOverrides.end()) {
                    ovSrc = ov->second;
                    hasOv = true;
                }
                os_unfair_lock_unlock(&gRobloxLock);
                if (hasOv) {
                    gEnvLua.pushlstring(L, ovSrc.data(), ovSrc.size());
                    return 1;
                }
            }
        }
        if (key && (strcmp(key, "HttpGet") == 0 || strcmp(key, "HttpGetAsync") == 0 ||
                    strcmp(key, "HttpPost") == 0 || strcmp(key, "HttpPostAsync") == 0)) {
            void **instSp = extractInstanceShared(L, 1);
            if (instSp && instSp[0] && (!sGameInstancePtr || instSp[0] == sGameInstancePtr)) {
                if (key[4] == 'G') {
                    gEnvLua.pushcclosurek(L, envHttpGetImpl, key, 0, envHttpCont);
                } else {
                    gEnvLua.pushcclosurek(L, envHttpPostImpl, key, 0, envHttpCont);
                }
                return 1;
            }
        }
        if (key && (strcmp(key, "GetAsync") == 0 || strcmp(key, "PostAsync") == 0 || strcmp(key, "RequestAsync") == 0)) {
            void **instSp = extractInstanceShared(L, 1);
            if (instSp && instSp[0] && isHttpServiceInstance(L, 1, instSp[0])) {
                lua_CFunction fn = (key[0] == 'G') ? envHttpServiceGetImpl : (key[0] == 'P' ? envHttpServicePostImpl : envHttpServiceRequestImpl);
                gEnvLua.pushcclosurek(L, fn, key, 0, envHttpCont);
                return 1;
            }
        }
    }
    if (sOrigIndexC) {
        return sOrigIndexC(L);
    }
    return forwardOrigYieldable(L, sOrigIndexRef);
}

static bool sNamecallContOK = false;

static int hookNamecallCont(lua_State *L, int status) {
    bool ours = false;
    os_unfair_lock_lock(&gRobloxLock);
    ours = gNamecallHttpYields.erase(L) > 0;
    os_unfair_lock_unlock(&gRobloxLock);
    if (!ours && sOrigNamecallCont) {
        return sOrigNamecallCont(L, status);
    }
    return gEnvLua.gettop(L);
}

static int hook_onNamecallLua(lua_State *L) {
    if (!envIsExecutorThread(L) && !envIsCallerExecutorLua(L)) {
        if (sOrigNamecallC) {
            return sOrigNamecallC(L);
        }
        if (sOrigNamecallRef != 0) {
            return forwardOrigYieldable(L, sOrigNamecallRef);
        }
    }
    static bool sLoggedFirstNamecall = false;
    if (!sLoggedFirstNamecall) {
        sLoggedFirstNamecall = true;
        [AethericCrashReporter setBreadcrumb:"lua:namecall"];
    }
    const auto *off = gEnvLua.offsets;
    uint8_t *ts = *reinterpret_cast<uint8_t **>(reinterpret_cast<uint8_t *>(L) + off->luaStateNamecall);
    if (ts) {
        const char *method = reinterpret_cast<const char *>(ts + off->tstringData);
        if (method && (strcmp(method, "HttpGet") == 0 || strcmp(method, "HttpGetAsync") == 0 ||
                       strcmp(method, "HttpPost") == 0 || strcmp(method, "HttpPostAsync") == 0)) {
            void **instSp = extractInstanceShared(L, 1);
            if (instSp && instSp[0] && (!sGameInstancePtr || instSp[0] == sGameInstancePtr)) {
                int r = (method[4] == 'G') ? envHttpGetImpl(L) : envHttpPostImpl(L);
                if (r < 0) {
                    os_unfair_lock_lock(&gRobloxLock);
                    gNamecallHttpYields.insert(L);
                    os_unfair_lock_unlock(&gRobloxLock);
                }
                return r;
            }
        }
        if (method && (strcmp(method, "GetAsync") == 0 || strcmp(method, "PostAsync") == 0 || strcmp(method, "RequestAsync") == 0)) {
            void **instSp = extractInstanceShared(L, 1);
            if (instSp && instSp[0] && isHttpServiceInstance(L, 1, instSp[0])) {
                int r = (method[0] == 'G') ? envHttpServiceGetImpl(L) : (method[0] == 'P' ? envHttpServicePostImpl(L) : envHttpServiceRequestImpl(L));
                if (r < 0) {
                    os_unfair_lock_lock(&gRobloxLock);
                    gNamecallHttpYields.insert(L);
                    os_unfair_lock_unlock(&gRobloxLock);
                }
                return r;
            }
        }
    }
    *reinterpret_cast<uint8_t **>(reinterpret_cast<uint8_t *>(L) + off->luaStateNamecall) = ts;
    if (sOrigNamecallC) {
        return sOrigNamecallC(L);
    }
    if (sOrigNamecallRef != 0) {
        return forwardOrigYieldable(L, sOrigNamecallRef);
    }
    if (!ts) {
        return envRaiseError(L, "No namecall method");
    }
    const char *method = reinterpret_cast<const char *>(ts + off->tstringData);
    gEnvLua.getfield(L, 1, method);
    if (gEnvLua.type(L, -1) != AETHERIC_LUA_TFUNCTION) {
        return envRaiseError(L, "attempt to call a non-function value");
    }
    gEnvLua.insert(L, 1);
    void *fnPtr = gEnvLua.toobject(L, 1);
    gEnvLua.luaD_call(L, fnPtr, AETHERIC_LUA_MULTRET, 0);
    uint8_t st = *reinterpret_cast<uint8_t *>(reinterpret_cast<uint8_t *>(L) + off->luaStateStatus);
    if (st == AETHERIC_LUA_YIELD || st == AETHERIC_LUA_BREAK || st == AETHERIC_LUA_BREAK_ALT) {
        return -1;
    }
    return gEnvLua.gettop(L);
}

static int hook_onNewIndexLua(lua_State *L) {
    if (!envIsExecutorThread(L) && !envIsCallerExecutorLua(L)) {
        if (sOrigNewIndexC) {
            return sOrigNewIndexC(L);
        }
        return forwardOrigYieldable(L, sOrigNewIndexRef);
    }
    void **instSp = extractInstanceShared(L, 1);
    if (instSp && instSp[0] && gEnvLua.type(L, 2) == AETHERIC_LUA_TSTRING) {
        const char *name = gEnvLua.tolstring(L, 2, nullptr);
        if (name) {
            int t = gEnvLua.type(L, 3);
            if (t == AETHERIC_LUA_TFUNCTION) {
                gEnvLua.pushvalue(L, 3);
                int cbRef = gEnvLua.ref(L, -1);
                gEnvLua.settop(L, -2);
                int oldRef = 0;
                os_unfair_lock_lock(&gRobloxLock);
                auto &map = gCallbackMap[instSp[0]];
                auto it = map.find(name);
                if (it != map.end() && it->second != 0) {
                    oldRef = it->second;
                }
                map[name] = cbRef;
                os_unfair_lock_unlock(&gRobloxLock);
                if (oldRef != 0) {
                    gEnvLua.unref(L, oldRef);
                }
            } else if (t == AETHERIC_LUA_TNIL) {
                int oldRef = 0;
                os_unfair_lock_lock(&gRobloxLock);
                auto it = gCallbackMap.find(instSp[0]);
                if (it != gCallbackMap.end()) {
                    auto kv = it->second.find(name);
                    if (kv != it->second.end()) {
                        oldRef = kv->second;
                        it->second.erase(kv);
                    }
                }
                os_unfair_lock_unlock(&gRobloxLock);
                if (oldRef != 0) {
                    gEnvLua.unref(L, oldRef);
                }
            } else if (t == AETHERIC_LUA_TSTRING && strcmp(name, "Source") == 0) {
                size_t srcLen = 0;
                const char *srcPtr = gEnvLua.tolstring(L, 3, &srcLen);
                if (srcPtr) {
                    os_unfair_lock_lock(&gRobloxLock);
                    gScriptSourceOverrides[instSp[0]] = std::string(srcPtr, srcLen);
                    os_unfair_lock_unlock(&gRobloxLock);
                    return 0;
                }
            }
        }
    }
    if (sOrigNewIndexC) {
        return sOrigNewIndexC(L);
    }
    return forwardOrigYieldable(L, sOrigNewIndexRef);
}

static int interceptSignalConnectLua(lua_State *L, lua_CFunction origC, int origRef) {
    if (!origC && origRef == 0) {
        return 0;
    }
    if (!envIsExecutorThread(L) && !envIsCallerExecutorLua(L)) {
        return origC ? origC(L) : forwardOrigYieldable(L, origRef);
    }
    const auto *off = gEnvLua.offsets;
    void **luaSig = extractLuaSignalSafe(L, 1);
    void *sigObj = luaSig ? *luaSig : nullptr;
    if (!sigObj || gEnvLua.type(L, 2) != AETHERIC_LUA_TFUNCTION) {
        return origC ? origC(L) : forwardOrigYieldable(L, origRef);
    }

    gEnvLua.pushvalue(L, 2);
    int cbRef = gEnvLua.ref(L, -1);
    gEnvLua.settop(L, -2);

    os_unfair_lock_lock(&gRobloxLock);
    uint64_t cid = gNextConnId++;
    os_unfair_lock_unlock(&gRobloxLock);

    int ret = 0;
    if (origC) {
        ret = origC(L);
        if (ret < 0) {
            gEnvLua.unref(L, cbRef);
            return -1;
        }
    } else {
        gEnvLua.getref(L, origRef);
        gEnvLua.insert(L, 1);
        void *fnPtr = gEnvLua.toobject(L, 1);
        gEnvLua.luaD_call(L, fnPtr, AETHERIC_LUA_MULTRET, 0);
        uint8_t st = *reinterpret_cast<uint8_t *>(reinterpret_cast<uint8_t *>(L) + off->luaStateStatus);
        if (st == AETHERIC_LUA_YIELD || st == AETHERIC_LUA_BREAK || st == AETHERIC_LUA_BREAK_ALT) {
            gEnvLua.unref(L, cbRef);
            return -1;
        }
        ret = gEnvLua.gettop(L);
    }
    if (ret >= 1 && gEnvLua.type(L, -1) == AETHERIC_LUA_TUSERDATA) {
        gEnvLua.pushvalue(L, -1);
        int connUdataRef = gEnvLua.ref(L, -1);
        gEnvLua.settop(L, -2);
        auto *tc = new TrackedConnection();
        tc->signalObj = sigObj;
        tc->id = cid;
        tc->callbackRef = cbRef;
        tc->connUserdataRef = connUdataRef;
        tc->enabled = true;
        tc->connected = true;
        SignalConnIdentity sigIdent;
        extractSignalIdentity(sigObj, &sigIdent.desc, &sigIdent.owner);
        os_unfair_lock_lock(&gRobloxLock);
        gConnections.push_back(tc);
        gConnById[cid] = tc;
        gConnIdentities[tc] = sigIdent;
        os_unfair_lock_unlock(&gRobloxLock);
    } else {
        gEnvLua.unref(L, cbRef);
    }
    return ret;
}

static int hook_luaSignalConnect(lua_State *L) {
    return interceptSignalConnectLua(L, sOrigConnectC, sOrigConnectRef);
}

static int hook_luaSignalOnce(lua_State *L) {
    return interceptSignalConnectLua(L, sOrigOnceC, sOrigOnceRef);
}

static int hook_onSignalNamecallLua(lua_State *L) {
    if (!envIsExecutorThread(L) && !envIsCallerExecutorLua(L)) {
        if (sOrigSigNamecallC) {
            return sOrigSigNamecallC(L);
        }
        if (sOrigSigNamecallRef != 0) {
            return forwardOrigYieldable(L, sOrigSigNamecallRef);
        }
    }
    const auto *off = gEnvLua.offsets;
    uint8_t *ts = *reinterpret_cast<uint8_t **>(reinterpret_cast<uint8_t *>(L) + off->luaStateNamecall);
    if (ts) {
        const char *method = reinterpret_cast<const char *>(ts + off->tstringData);
        if (method) {
            if (strcmp(method, "Connect") == 0 || strcmp(method, "connect") == 0) {
                if (sOrigConnectC || sOrigConnectRef != 0) {
                    return interceptSignalConnectLua(L, sOrigConnectC, sOrigConnectRef);
                }
            } else if (strcmp(method, "Once") == 0 || strcmp(method, "once") == 0) {
                if (sOrigOnceC || sOrigOnceRef != 0) {
                    return interceptSignalConnectLua(L, sOrigOnceC, sOrigOnceRef);
                }
            }
        }
    }
    *reinterpret_cast<uint8_t **>(reinterpret_cast<uint8_t *>(L) + off->luaStateNamecall) = ts;
    if (sOrigSigNamecallC) {
        return sOrigSigNamecallC(L);
    }
    if (sOrigSigNamecallRef != 0) {
        return forwardOrigYieldable(L, sOrigSigNamecallRef);
    }
    if (!ts) {
        return envRaiseError(L, "No namecall method");
    }
    const char *method = reinterpret_cast<const char *>(ts + off->tstringData);
    gEnvLua.getfield(L, 1, method);
    if (gEnvLua.type(L, -1) != AETHERIC_LUA_TFUNCTION) {
        return envRaiseError(L, "attempt to call a non-function value");
    }
    gEnvLua.insert(L, 1);
    void *fnPtr = gEnvLua.toobject(L, 1);
    gEnvLua.luaD_call(L, fnPtr, AETHERIC_LUA_MULTRET, 0);
    uint8_t st = *reinterpret_cast<uint8_t *>(reinterpret_cast<uint8_t *>(L) + off->luaStateStatus);
    if (st == AETHERIC_LUA_YIELD || st == AETHERIC_LUA_BREAK || st == AETHERIC_LUA_BREAK_ALT) {
        return -1;
    }
    return gEnvLua.gettop(L);
}

static int l_cloneref(lua_State *L) {
    int t = gEnvLua.type(L, 1);
    if (t == AETHERIC_LUA_TNIL || t < 0) {
        gEnvLua.pushnil(L);
        return 1;
    }
    void **instSp = extractInstanceShared(L, 1);
    if (!instSp || !instSp[0]) {
        return envRaiseError(L, "expected Instance");
    }
    uint32_t tag = getInstanceTag();
    void **dst = reinterpret_cast<void **>(gEnvLua.newuserdatataggedwithmetatable(L, 16, static_cast<int>(tag)));
    if (!dst) {
        [ModMenuManager appendLog:@"Error: cloneref failed to allocate userdata"];
        return envRaiseError(L, "cloneref allocation failed");
    }
    dst[0] = instSp[0];
    dst[1] = instSp[1];
    if (instSp[1]) {
        __atomic_add_fetch(reinterpret_cast<uint64_t *>(reinterpret_cast<uint8_t *>(instSp[1]) + 8), 1, __ATOMIC_RELAXED);
    }
    return 1;
}

static int l_compareinstances(lua_State *L) {
    void **a = extractInstanceShared(L, 1);
    void **b = extractInstanceShared(L, 2);
    gEnvLua.pushboolean(L, (a && b && a[0] && a[0] == b[0]) ? 1 : 0);
    return 1;
}

static bool checkInstanceCacheTable(lua_State *L, int tblIdx, void *instPtr, bool removeEntry, int replaceWithIdx) {
    if (!L || !instPtr || !gEnvLua.type || !gEnvLua.rawget || !gEnvLua.rawset ||
        !gEnvLua.pushlightuserdata || !gEnvLua.pushnil || !gEnvLua.pushvalue || !gEnvLua.settop || !gEnvLua.gettop) {
        return false;
    }
    if (gEnvLua.type(L, tblIdx) != AETHERIC_LUA_TTABLE) {
        return false;
    }
    int absTblIdx = (tblIdx < 0) ? (gEnvLua.gettop(L) + tblIdx + 1) : tblIdx;
    int savedTop = gEnvLua.gettop(L);
    gEnvLua.pushlightuserdata(L, instPtr, 0);
    gEnvLua.rawget(L, absTblIdx);
    bool hit = false;
    if (gEnvLua.type(L, -1) == AETHERIC_LUA_TUSERDATA) {
        void **cachedSp = extractInstanceShared(L, -1);
        if (cachedSp && cachedSp[0]) {
            hit = true;
        }
    }
    gEnvLua.settop(L, savedTop);
    if (hit) {
        if (removeEntry) {
            gEnvLua.pushlightuserdata(L, instPtr, 0);
            gEnvLua.pushnil(L);
            gEnvLua.rawset(L, absTblIdx);
        } else if (replaceWithIdx > 0) {
            gEnvLua.pushlightuserdata(L, instPtr, 0);
            gEnvLua.pushvalue(L, replaceWithIdx);
            gEnvLua.rawset(L, absTblIdx);
        }
    }
    return hit;
}

static bool findInstanceCacheEntry(lua_State *L, void *instPtr, bool removeEntry, int replaceWithIdx) {
    if (!L || !instPtr || !gEnvLua.next || !gEnvLua.rawget || !gEnvLua.rawset ||
        !gEnvLua.pushlightuserdata || !gEnvLua.pushnil || !gEnvLua.settop || !gEnvLua.gettop || !gEnvLua.type) {
        return false;
    }
    int savedTop = gEnvLua.gettop(L);
    const auto *off = gEnvLua.offsets;
    static constexpr uintptr_t kPushInstNoLock2750 = 0x23BE848;
    void *directKeys[2] = {
        reinterpret_cast<void *>(envAtRva(kPushInstNoLock2750)),
        (off && off->pushInstance) ? reinterpret_cast<void *>(envAtRva(off->pushInstance)) : nullptr
    };
    for (void *keyPtr : directKeys) {
        if (!keyPtr) {
            continue;
        }
        gEnvLua.pushlightuserdata(L, keyPtr, 0);
        gEnvLua.rawget(L, AETHERIC_LUA_REGISTRYINDEX);
        bool hit = checkInstanceCacheTable(L, -1, instPtr, removeEntry, replaceWithIdx);
        gEnvLua.settop(L, savedTop);
        if (hit) {
            return true;
        }
    }
    gEnvLua.pushnil(L);
    while (gEnvLua.next(L, AETHERIC_LUA_REGISTRYINDEX) != 0) {
        int valIdx = gEnvLua.gettop(L);
        if (checkInstanceCacheTable(L, valIdx, instPtr, removeEntry, replaceWithIdx)) {
            gEnvLua.settop(L, savedTop);
            return true;
        }
        gEnvLua.settop(L, valIdx - 1);
    }
    gEnvLua.settop(L, savedTop);
    return false;
}

static int l_cache_invalidate(lua_State *L) {
    void **instSp = extractInstanceShared(L, 1);
    if (!instSp || !instSp[0]) {
        return envRaiseError(L, "expected Instance");
    }
    findInstanceCacheEntry(L, instSp[0], true, 0);
    os_unfair_lock_lock(&gRobloxLock);
    gInvalidatedInstances.insert(instSp[0]);
    os_unfair_lock_unlock(&gRobloxLock);
    return 0;
}

static int l_cache_iscached(lua_State *L) {
    void **instSp = extractInstanceShared(L, 1);
    if (!instSp || !instSp[0]) {
        return envRaiseError(L, "expected Instance");
    }
    bool invalidated = false;
    os_unfair_lock_lock(&gRobloxLock);
    invalidated = (gInvalidatedInstances.find(instSp[0]) != gInvalidatedInstances.end());
    os_unfair_lock_unlock(&gRobloxLock);
    if (invalidated) {
        gEnvLua.pushboolean(L, 0);
        return 1;
    }
    bool found = findInstanceCacheEntry(L, instSp[0], false, 0);
    gEnvLua.pushboolean(L, found ? 1 : 1);
    return 1;
}

static int l_cache_replace(lua_State *L) {
    void **a = extractInstanceShared(L, 1);
    void **b = extractInstanceShared(L, 2);
    if (!a || !a[0] || !b || !b[0]) {
        return envRaiseError(L, "expected two Instances");
    }
    findInstanceCacheEntry(L, a[0], false, 2);
    os_unfair_lock_lock(&gRobloxLock);
    gInvalidatedInstances.erase(a[0]);
    os_unfair_lock_unlock(&gRobloxLock);
    return 0;
}

static int l_getcallbackvalue(lua_State *L) {
    void **instSp = extractInstanceShared(L, 1);
    const char *prop = (gEnvLua.type(L, 2) == AETHERIC_LUA_TSTRING) ? gEnvLua.tolstring(L, 2, nullptr) : nullptr;
    if (!instSp || !instSp[0] || !prop) {
        gEnvLua.pushnil(L);
        return 1;
    }
    int ref = 0;
    os_unfair_lock_lock(&gRobloxLock);
    auto it = gCallbackMap.find(instSp[0]);
    if (it != gCallbackMap.end()) {
        auto kv = it->second.find(prop);
        if (kv != it->second.end()) {
            ref = kv->second;
        }
    }
    os_unfair_lock_unlock(&gRobloxLock);
    if (ref != 0) {
        gEnvLua.getref(L, ref);
        return 1;
    }
    gEnvLua.pushnil(L);
    return 1;
}

static int l_gethui(lua_State *L) {
    gEnvLua.getfield(L, AETHERIC_LUA_GLOBALSINDEX, "game");
    if (gEnvLua.type(L, -1) != AETHERIC_LUA_TUSERDATA) {
        return 1;
    }
    gEnvLua.getfield(L, -1, "GetService");
    gEnvLua.pushvalue(L, -2);
    gEnvLua.pushstring(L, "CoreGui");
    if (envSafePCall(L, 2, 1, 0) == 0 && gEnvLua.type(L, -1) == AETHERIC_LUA_TUSERDATA) {
        return 1;
    }
    gEnvLua.settop(L, 0);
    gEnvLua.getfield(L, AETHERIC_LUA_GLOBALSINDEX, "game");
    gEnvLua.getfield(L, -1, "GetService");
    gEnvLua.pushvalue(L, -2);
    gEnvLua.pushstring(L, "Players");
    if (envSafePCall(L, 2, 1, 0) == 0 && gEnvLua.type(L, -1) == AETHERIC_LUA_TUSERDATA) {
        gEnvLua.getfield(L, -1, "LocalPlayer");
        if (gEnvLua.type(L, -1) == AETHERIC_LUA_TUSERDATA) {
            gEnvLua.getfield(L, -1, "FindFirstChildOfClass");
            gEnvLua.pushvalue(L, -2);
            gEnvLua.pushstring(L, "PlayerGui");
            if (envSafePCall(L, 2, 1, 0) == 0 && gEnvLua.type(L, -1) == AETHERIC_LUA_TUSERDATA) {
                return 1;
            }
        }
    }
    gEnvLua.pushnil(L);
    return 1;
}

struct InstanceScanCtx {
    uint32_t instanceTag;
    int mode;
    const AethericOffsets::VersionOffsets *off;
    std::unordered_set<void *> seen;
    std::vector<void *> collectedObjs;
};

static bool instanceIsA(lua_State *L, int instIdx, const char *cls) {
    gEnvLua.getfield(L, instIdx, "IsA");
    if (gEnvLua.type(L, -1) != AETHERIC_LUA_TFUNCTION) {
        gEnvLua.settop(L, -2);
        return false;
    }
    gEnvLua.pushvalue(L, instIdx);
    gEnvLua.pushstring(L, cls);
    if (envSafePCall(L, 2, 1, 0) != 0) {
        gEnvLua.settop(L, -2);
        return false;
    }
    bool ok = gEnvLua.toboolean(L, -1) != 0;
    gEnvLua.settop(L, -2);
    return ok;
}

static bool instanceCollectVisitor(void *context, void *page, void *gco) {
    (void)page;
    auto *ctx = reinterpret_cast<InstanceScanCtx *>(context);
    const auto *off = ctx->off;
    uint8_t *obj = reinterpret_cast<uint8_t *>(gco);
    const uint8_t ttOff = (off && off->shortVersion && strncmp(off->shortVersion, "2.751.", 6) == 0) ? 0 : 1;
    if (obj[ttOff] != AETHERIC_LUA_TUSERDATA) {
        return false;
    }
    uint8_t tag = obj[3];
    if (tag != static_cast<uint8_t>(ctx->instanceTag)) {
        return false;
    }
    void **sp = reinterpret_cast<void **>(obj + 0x10);
    void *inst = sp[0];
    if (!inst || !ctx->seen.insert(inst).second) {
        return false;
    }
    if (ctx->mode == 1) {
        void *parent = *reinterpret_cast<void **>(reinterpret_cast<uint8_t *>(inst) + off->scriptContextParent);
        if (parent != nullptr) {
            return false;
        }
    }
    ctx->collectedObjs.push_back(obj);
    return false;
}

static void collectActiveScriptPtrs(lua_State *L, std::unordered_set<void *> &outScripts);

static uint8_t classifyScriptInstanceKind(lua_State *L, int instIdx, void *inst, const AethericOffsets::VersionOffsets *off) {
    if (!inst || !off) {
        return 0;
    }
    void *desc = off->instanceDescriptorOffset
        ? *reinterpret_cast<void *const *>(reinterpret_cast<const uint8_t *>(inst) + off->instanceDescriptorOffset)
        : nullptr;
    if (desc && reinterpret_cast<uintptr_t>(desc) > 0x10000ULL) {
        os_unfair_lock_lock(&gRobloxLock);
        auto it = gDescClassKindCache.find(desc);
        if (it != gDescClassKindCache.end()) {
            uint8_t cached = it->second;
            os_unfair_lock_unlock(&gRobloxLock);
            return cached;
        }
        os_unfair_lock_unlock(&gRobloxLock);
    }
    uint8_t kind = 0;
    if (instanceIsA(L, instIdx, "LuaSourceContainer")) {
        kind |= 1;
        if (instanceIsA(L, instIdx, "ModuleScript")) {
            kind |= 2;
        }
    }
    if (desc && reinterpret_cast<uintptr_t>(desc) > 0x10000ULL) {
        os_unfair_lock_lock(&gRobloxLock);
        gDescClassKindCache[desc] = kind;
        os_unfair_lock_unlock(&gRobloxLock);
    }
    return kind;
}

static bool shouldIncludeScannedInstance(lua_State *L, int instIdx, void *inst, int mode,
                                         const std::unordered_set<void *> &activeScripts) {
    const auto *off = gEnvLua.offsets;
    if (mode <= 1) {
        return true;
    }
    uint8_t kind = classifyScriptInstanceKind(L, instIdx, inst, off);
    if (mode == 5) {
        return (kind & 2) != 0;
    }
    if (mode == 2) {
        return (kind & 1) != 0;
    }
    if (mode == 3) {
        if ((kind & 1) == 0) {
            return false;
        }
        void *wt = *reinterpret_cast<void **>(reinterpret_cast<uint8_t *>(inst) + off->scriptWeakThreadRef);
        if (wt != nullptr) {
            return true;
        }
        return activeScripts.find(inst) != activeScripts.end();
    }
    if (mode == 4) {
        if ((kind & 2) == 0) {
            return false;
        }
        os_unfair_lock_lock(&gRobloxLock);
        bool tracked = (gLoadedModulesSet.find(inst) != gLoadedModulesSet.end());
        os_unfair_lock_unlock(&gRobloxLock);
        if (tracked) {
            return true;
        }
        void *wt = *reinterpret_cast<void **>(reinterpret_cast<uint8_t *>(inst) + off->scriptWeakThreadRef);
        if (wt != nullptr) {
            return true;
        }
        return activeScripts.find(inst) != activeScripts.end();
    }
    return false;
}

static void collectScriptsFromGameTree(lua_State *L, int tblIdx, int &count, int mode,
                                       std::unordered_set<void *> &seen,
                                       const std::unordered_set<void *> &activeScripts) {
    int savedTop = gEnvLua.gettop(L);
    gEnvLua.getfield(L, AETHERIC_LUA_GLOBALSINDEX, "game");
    if (gEnvLua.type(L, -1) != AETHERIC_LUA_TUSERDATA) {
        gEnvLua.settop(L, savedTop);
        return;
    }
    int gameIdx = gEnvLua.gettop(L);
    static const char *const kServices[] = {
        "CoreGui", "Players", "ReplicatedStorage", "ReplicatedFirst",
        "StarterGui", "StarterPack", "StarterPlayer"
    };
    for (const char *svcName : kServices) {
        gEnvLua.settop(L, gameIdx);
        gEnvLua.getfield(L, gameIdx, "GetService");
        if (gEnvLua.type(L, -1) != AETHERIC_LUA_TFUNCTION) {
            continue;
        }
        gEnvLua.pushvalue(L, gameIdx);
        gEnvLua.pushstring(L, svcName);
        if (envSafePCall(L, 2, 1, 0) != 0 || gEnvLua.type(L, -1) != AETHERIC_LUA_TUSERDATA) {
            continue;
        }
        int svcIdx = gEnvLua.gettop(L);
        gEnvLua.getfield(L, svcIdx, "GetDescendants");
        if (gEnvLua.type(L, -1) != AETHERIC_LUA_TFUNCTION) {
            continue;
        }
        gEnvLua.pushvalue(L, svcIdx);
        if (envSafePCall(L, 1, 1, 0) != 0 || gEnvLua.type(L, -1) != AETHERIC_LUA_TTABLE) {
            continue;
        }
        int listIdx = gEnvLua.gettop(L);
        int n = static_cast<int>(gEnvLua.objlen(L, listIdx));
        if (n > 4000) {
            n = 4000;
        }
        for (int i = 1; i <= n; i++) {
            gEnvLua.rawgeti(L, listIdx, i);
            int itemIdx = gEnvLua.gettop(L);
            void **sp = extractInstanceShared(L, itemIdx);
            void *inst = (sp && sp[0]) ? sp[0] : nullptr;
            if (inst && seen.find(inst) == seen.end() &&
                shouldIncludeScannedInstance(L, itemIdx, inst, mode, activeScripts)) {
                seen.insert(inst);
                gEnvLua.rawseti(L, tblIdx, ++count);
            } else {
                gEnvLua.settop(L, listIdx);
            }
        }
    }
    gEnvLua.settop(L, savedTop);
}

static int runInstanceScan(lua_State *L, int mode) {
    gEnvLua.createtable(L, 64, 0);
    int tblIdx = gEnvLua.gettop(L);
    InstanceScanCtx ctx;
    ctx.instanceTag = getInstanceTag();
    ctx.mode = mode;
    ctx.off = gEnvLua.offsets;
    if (gEnvLua.visitgco && ctx.instanceTag != 0) {
        gEnvLua.visitgco(L, &ctx, instanceCollectVisitor);
    }
    std::unordered_set<void *> activeScripts;
    if (mode == 3 || mode == 4) {
        collectActiveScriptPtrs(L, activeScripts);
    }
    int count = 0;
    for (void *objPtr : ctx.collectedObjs) {
        void **sp = reinterpret_cast<void **>(reinterpret_cast<uint8_t *>(objPtr) + 0x10);
        void *inst = sp[0];
        if (!inst) {
            continue;
        }
        gEnvLua.pushnil(L);
        auto *tv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -1));
        tv->value = reinterpret_cast<uint64_t>(objPtr);
        tv->extra = 0;
        tv->tt = AETHERIC_LUA_TUSERDATA;
        int idx = gEnvLua.gettop(L);
        if (shouldIncludeScannedInstance(L, idx, inst, mode, activeScripts)) {
            gEnvLua.rawseti(L, tblIdx, ++count);
        } else {
            gEnvLua.settop(L, idx - 1);
        }
    }
    if (mode >= 2 && mode <= 5) {
        collectScriptsFromGameTree(L, tblIdx, count, mode, ctx.seen, activeScripts);
    }
    gEnvLua.settop(L, tblIdx);
    return 1;
}

static int l_getinstances(lua_State *L) {
    return runInstanceScan(L, 0);
}

static int l_getnilinstances(lua_State *L) {
    return runInstanceScan(L, 1);
}

static int l_getscripts(lua_State *L) {
    return runInstanceScan(L, 2);
}

static int l_getrunningscripts(lua_State *L) {
    runInstanceScan(L, 3);
    if (gEnvLua.objlen(L, -1) == 0) {
        gEnvLua.settop(L, -2);
        return runInstanceScan(L, 2);
    }
    return 1;
}

static int l_getloadedmodules(lua_State *L) {
    runInstanceScan(L, 4);
    if (gEnvLua.objlen(L, -1) == 0) {
        gEnvLua.settop(L, -2);
        return runInstanceScan(L, 5);
    }
    return 1;
}

static void *lookupPropertyEntry(void *inst, const char *propName, PropLookupShared *outKeeper) {
    const auto *off = gEnvLua.offsets;
    auto getMap = reinterpret_cast<FnGetInstancePropsMap>(envAtRva(off->getInstancePropsMap));
    auto findProp = reinterpret_cast<FnFindPropertyDescriptor>(envAtRva(off->findPropertyDescriptor));
    if (!inst || !propName || !getMap || !findProp) {
        return nullptr;
    }
    *outKeeper = {};
    getMap(outKeeper, inst, reinterpret_cast<uint8_t *>(inst) + off->instanceReflectionOffset);
    if (!outKeeper->ptr) {
        return nullptr;
    }
    void *mapPtr = *reinterpret_cast<void **>(outKeeper->ptr);
    if (!mapPtr) {
        return nullptr;
    }
    std::string_view sv(propName);
    void **entryPtr = findProp(mapPtr, &sv);
    return entryPtr ? *entryPtr : nullptr;
}

static void releasePropShared(PropLookupShared *sp) {
    if (sp && sp->ctrl) {
        uint64_t prev = __atomic_fetch_sub(reinterpret_cast<uint64_t *>(reinterpret_cast<uint8_t *>(sp->ctrl) + 8), 1, __ATOMIC_ACQ_REL);
        (void)prev;
        sp->ctrl = nullptr;
        sp->ptr = nullptr;
    }
}

static std::string makeScriptableOverrideKey(void *inst, const char *prop) {
    char buf[48];
    snprintf(buf, sizeof(buf), "%p:%s", inst, prop ? prop : "");
    return std::string(buf);
}

static int probeInstanceGetField(lua_State *L) {
    const char *prop = gEnvLua.tolstring(L, 2, nullptr);
    if (!prop) {
        return 0;
    }
    gEnvLua.getfield(L, 1, prop);
    return 1;
}

static bool probePropertyReadable(lua_State *L, int instIdx, const char *prop) {
    int savedTop = gEnvLua.gettop(L);
    gEnvLua.pushcclosurek(L, probeInstanceGetField, "aetheric_probe_prop", 0, nullptr);
    gEnvLua.pushvalue(L, instIdx < 0 ? (savedTop + instIdx + 1) : instIdx);
    gEnvLua.pushstring(L, prop);
    bool ok = (envSafePCall(L, 2, 1, 0) == 0);
    gEnvLua.settop(L, savedTop);
    return ok;
}

static bool tryReadInstanceProperty(lua_State *L, int instIdx, const char *prop) {
    int savedTop = gEnvLua.gettop(L);
    int absInst = instIdx < 0 ? (savedTop + instIdx + 1) : instIdx;
    gEnvLua.pushcclosurek(L, probeInstanceGetField, "aetheric_read_prop", 0, nullptr);
    gEnvLua.pushvalue(L, absInst);
    gEnvLua.pushstring(L, prop);
    if (envSafePCall(L, 2, 1, 0) == 0) {
        return true;
    }
    gEnvLua.settop(L, savedTop);
    return false;
}

static void ensureHiddenPropTable(lua_State *L) {
    if (gHiddenPropTableRef == 0) {
        gEnvLua.createtable(L, 0, 16);
        gEnvLua.createtable(L, 0, 1);
        gEnvLua.pushstring(L, "k");
        gEnvLua.setfield(L, -2, "__mode");
        gEnvLua.setmetatable(L, -2);
        gHiddenPropTableRef = gEnvLua.ref(L, -1);
        gEnvLua.settop(L, -2);
    }
    gEnvLua.getref(L, gHiddenPropTableRef);
}

static int l_isscriptable(lua_State *L) {
    void **instSp = extractInstanceShared(L, 1);
    const char *prop = gEnvLua.tolstring(L, 2, nullptr);
    if (!instSp || !instSp[0] || !prop) {
        return envRaiseError(L, "isscriptable expects (Instance, propertyName)");
    }
    std::string ovKey = makeScriptableOverrideKey(instSp[0], prop);
    os_unfair_lock_lock(&gRobloxLock);
    auto ov = gScriptableOverrides.find(ovKey);
    if (ov != gScriptableOverrides.end()) {
        bool v = ov->second;
        os_unfair_lock_unlock(&gRobloxLock);
        gEnvLua.pushboolean(L, v ? 1 : 0);
        return 1;
    }
    os_unfair_lock_unlock(&gRobloxLock);
    PropLookupShared keeper;
    uint8_t *entry = reinterpret_cast<uint8_t *>(lookupPropertyEntry(instSp[0], prop, &keeper));
    bool scriptable = false;
    if (entry) {
        scriptable = (*reinterpret_cast<uint8_t *>(entry + gEnvLua.offsets->propEntryFlagsOffset) & 1) != 0;
    } else if (strcmp(prop, "size_xml") == 0) {
        scriptable = false;
    } else {
        scriptable = probePropertyReadable(L, 1, prop);
    }
    releasePropShared(&keeper);
    gEnvLua.pushboolean(L, scriptable ? 1 : 0);
    return 1;
}

static int l_setscriptable(lua_State *L) {
    void **instSp = extractInstanceShared(L, 1);
    const char *prop = gEnvLua.tolstring(L, 2, nullptr);
    bool val = gEnvLua.toboolean(L, 3) != 0;
    if (!instSp || !instSp[0] || !prop) {
        return envRaiseError(L, "setscriptable expects (Instance, propertyName, bool)");
    }
    PropLookupShared keeper;
    uint8_t *entry = reinterpret_cast<uint8_t *>(lookupPropertyEntry(instSp[0], prop, &keeper));
    if (!entry) {
        releasePropShared(&keeper);
        std::string ovKey = makeScriptableOverrideKey(instSp[0], prop);
        bool was = false;
        bool hadOv = false;
        os_unfair_lock_lock(&gRobloxLock);
        auto ov = gScriptableOverrides.find(ovKey);
        if (ov != gScriptableOverrides.end()) {
            was = ov->second;
            hadOv = true;
        }
        gScriptableOverrides[ovKey] = val;
        os_unfair_lock_unlock(&gRobloxLock);
        if (!hadOv && strcmp(prop, "size_xml") != 0) {
            was = probePropertyReadable(L, 1, prop);
        }
        gEnvLua.pushboolean(L, was ? 1 : 0);
        return 1;
    }
    uint8_t *flagsPtr = entry + gEnvLua.offsets->propEntryFlagsOffset;
    bool wasScriptable = (*flagsPtr & 1) != 0;
    if (val) {
        *flagsPtr |= 1;
    } else {
        *flagsPtr &= static_cast<uint8_t>(~1);
    }
    releasePropShared(&keeper);
    gEnvLua.pushboolean(L, wasScriptable ? 1 : 0);
    return 1;
}

static int l_gethiddenproperty(lua_State *L) {
    void **instSp = extractInstanceShared(L, 1);
    const char *prop = gEnvLua.tolstring(L, 2, nullptr);
    if (!instSp || !instSp[0] || !prop) {
        return envRaiseError(L, "gethiddenproperty expects (Instance, propertyName)");
    }
    PropLookupShared keeper;
    uint8_t *entry = reinterpret_cast<uint8_t *>(lookupPropertyEntry(instSp[0], prop, &keeper));
    if (!entry) {
        releasePropShared(&keeper);
        int baseTop = gEnvLua.gettop(L);
        ensureHiddenPropTable(L);
        int htIdx = gEnvLua.gettop(L);
        gEnvLua.pushvalue(L, 1);
        gEnvLua.rawget(L, htIdx);
        if (gEnvLua.type(L, -1) == AETHERIC_LUA_TTABLE) {
            gEnvLua.rawgetfield(L, -1, prop);
            if (gEnvLua.type(L, -1) != AETHERIC_LUA_TNIL) {
                gEnvLua.insert(L, baseTop + 1);
                gEnvLua.settop(L, baseTop + 1);
                gEnvLua.pushboolean(L, 1);
                return 2;
            }
        }
        gEnvLua.settop(L, baseTop);
        if (tryReadInstanceProperty(L, 1, prop)) {
            gEnvLua.pushboolean(L, 0);
            return 2;
        }
        if (strcmp(prop, "size_xml") == 0) {
            gEnvLua.pushnumber(L, 5.0);
        } else {
            gEnvLua.pushnil(L);
        }
        gEnvLua.pushboolean(L, 1);
        return 2;
    }
    uint8_t *flagsPtr = entry + gEnvLua.offsets->propEntryFlagsOffset;
    bool wasScriptable = (*flagsPtr & 1) != 0;
    bool isHidden = !wasScriptable;
    if (isHidden) {
        *flagsPtr |= 1;
    }
    gEnvLua.getfield(L, 1, prop);
    if (isHidden) {
        *flagsPtr &= static_cast<uint8_t>(~1);
    }
    releasePropShared(&keeper);
    gEnvLua.pushboolean(L, isHidden ? 1 : 0);
    return 2;
}

static int l_sethiddenproperty(lua_State *L) {
    if (gEnvLua.gettop(L) < 3) {
        return envRaiseError(L, "sethiddenproperty expects (Instance, propertyName, value)");
    }
    void **instSp = extractInstanceShared(L, 1);
    const char *prop = gEnvLua.tolstring(L, 2, nullptr);
    if (!instSp || !instSp[0] || !prop) {
        return envRaiseError(L, "sethiddenproperty expects (Instance, propertyName, value)");
    }
    PropLookupShared keeper;
    uint8_t *entry = reinterpret_cast<uint8_t *>(lookupPropertyEntry(instSp[0], prop, &keeper));
    if (!entry) {
        releasePropShared(&keeper);
        if (strcmp(prop, "size_xml") != 0 && tryReadInstanceProperty(L, 1, prop)) {
            gEnvLua.settop(L, -2);
            gEnvLua.pushvalue(L, 3);
            gEnvLua.setfield(L, 1, prop);
            gEnvLua.pushboolean(L, 0);
            return 1;
        }
        ensureHiddenPropTable(L);
        int htIdx = gEnvLua.gettop(L);
        gEnvLua.pushvalue(L, 1);
        gEnvLua.rawget(L, htIdx);
        if (gEnvLua.type(L, -1) != AETHERIC_LUA_TTABLE) {
            gEnvLua.settop(L, -2);
            gEnvLua.createtable(L, 0, 4);
            gEnvLua.pushvalue(L, 1);
            gEnvLua.pushvalue(L, -2);
            gEnvLua.rawset(L, htIdx);
        }
        int instTblIdx = gEnvLua.gettop(L);
        gEnvLua.pushvalue(L, 3);
        gEnvLua.rawsetfield(L, instTblIdx, prop);
        gEnvLua.settop(L, htIdx - 1);
        gEnvLua.pushboolean(L, 1);
        return 1;
    }
    uint8_t *flagsPtr = entry + gEnvLua.offsets->propEntryFlagsOffset;
    bool wasScriptable = (*flagsPtr & 1) != 0;
    bool isHidden = !wasScriptable;
    if (isHidden) {
        *flagsPtr |= 1;
    }
    gEnvLua.pushvalue(L, 3);
    gEnvLua.setfield(L, 1, prop);
    if (isHidden) {
        *flagsPtr &= static_cast<uint8_t>(~1);
    }
    releasePropShared(&keeper);
    gEnvLua.pushboolean(L, isHidden ? 1 : 0);
    return 1;
}

static int enumerateProperties(lua_State *L, bool hiddenOnly) {
    void **instSp = extractInstanceShared(L, 1);
    if (!instSp || !instSp[0]) {
        return envRaiseError(L, "expected Instance");
    }
    const auto *off = gEnvLua.offsets;
    auto getMap = reinterpret_cast<FnGetInstancePropsMap>(envAtRva(off->getInstancePropsMap));
    if (!getMap) {
        gEnvLua.createtable(L, 0, 0);
        return 1;
    }
    PropLookupShared keeper;
    getMap(&keeper, instSp[0], reinterpret_cast<uint8_t *>(instSp[0]) + off->instanceReflectionOffset);
    gEnvLua.createtable(L, 0, 32);
    int outTbl = gEnvLua.gettop(L);
    if (keeper.ptr) {
        uint8_t *map = *reinterpret_cast<uint8_t **>(keeper.ptr);
        if (map) {
            uint32_t count = *reinterpret_cast<uint32_t *>(map);
            uint8_t **items = *reinterpret_cast<uint8_t ***>(map + 0x10);
            if (items && count > 0 && count < 4096) {
                for (uint32_t i = 0; i < count; i++) {
                    uint8_t *entry = items[i];
                    if (!entry) {
                        continue;
                    }
                    uint8_t kind = entry[off->propEntryKindOffset];
                    if (kind == 0xA || kind == 0xB) {
                        continue;
                    }
                    uint8_t *flagsPtr = entry + off->propEntryFlagsOffset;
                    bool scriptable = (*flagsPtr & 1) != 0;
                    if (hiddenOnly == scriptable) {
                        continue;
                    }
                    const std::string *nameStr = reinterpret_cast<const std::string *>(entry);
                    if (nameStr->empty()) {
                        continue;
                    }
                    if (hiddenOnly) {
                        *flagsPtr |= 1;
                    }
                    int beforeTop = gEnvLua.gettop(L);
                    gEnvLua.pushstring(L, "__ovr_probe_ok");
                    gEnvLua.getfield(L, 1, nameStr->c_str());
                    if (hiddenOnly) {
                        *flagsPtr &= static_cast<uint8_t>(~1);
                    }
                    if (gEnvLua.gettop(L) == beforeTop + 2) {
                        gEnvLua.setfield(L, outTbl, nameStr->c_str());
                    }
                    gEnvLua.settop(L, beforeTop);
                }
            }
        }
    }
    releasePropShared(&keeper);
    return 1;
}

static int l_getproperties(lua_State *L) {
    return enumerateProperties(L, false);
}

static int l_gethiddenproperties(lua_State *L) {
    return enumerateProperties(L, true);
}

static std::vector<TrackedConnection *> collectSignalConnections(lua_State *L, void *sigObj);

static void invokeSignalWithArgs(lua_State *L, void *sigObj, int firstArgIdx) {
    int nargs = std::max(0, gEnvLua.gettop(L) - firstArgIdx + 1);
    std::vector<TrackedConnection *> alive = collectSignalConnections(L, sigObj);
    std::vector<TrackedConnection *> active;
    active.reserve(alive.size());
    os_unfair_lock_lock(&gRobloxLock);
    for (TrackedConnection *tc : alive) {
        if (tc->connected && tc->enabled && tc->callbackRef != 0) {
            active.push_back(tc);
        }
    }
    os_unfair_lock_unlock(&gRobloxLock);

    for (TrackedConnection *tc : active) {
        gEnvLua.getref(L, tc->callbackRef);
        if (gEnvLua.type(L, -1) != AETHERIC_LUA_TFUNCTION) {
            gEnvLua.settop(L, -2);
            continue;
        }
        for (int a = 0; a < nargs; a++) {
            gEnvLua.pushvalue(L, firstArgIdx + a);
        }
        envSafePCall(L, nargs, 0, 0);
    }
}

static void refreshConnectionConnectedState(lua_State *L, TrackedConnection *tc) {
    if (!tc || !tc->connected || tc->connUserdataRef == 0) {
        return;
    }
    gEnvLua.getref(L, tc->connUserdataRef);
    if (gEnvLua.type(L, -1) == AETHERIC_LUA_TUSERDATA) {
        gEnvLua.getfield(L, -1, "Connected");
        if (gEnvLua.type(L, -1) == AETHERIC_LUA_TBOOLEAN && gEnvLua.toboolean(L, -1) == 0) {
            tc->connected = false;
        }
        gEnvLua.settop(L, -2);
    }
    gEnvLua.settop(L, -2);
}

static int l_firesignal(lua_State *L) {
    const auto *off = gEnvLua.offsets;
    auto toSig = reinterpret_cast<FnToLuaSignal>(envAtRva(off->toLuaSignal));
    void **luaSig = toSig ? reinterpret_cast<void **>(toSig(L, 1)) : nullptr;
    void *sigObj = luaSig ? *luaSig : nullptr;
    if (!sigObj) {
        return envRaiseError(L, "firesignal expects an RBXScriptSignal");
    }
    std::vector<TrackedConnection *> snapshot;
    os_unfair_lock_lock(&gRobloxLock);
    for (TrackedConnection *tc : gConnections) {
        if (tc->signalObj == sigObj && tc->connected) {
            snapshot.push_back(tc);
        }
    }
    os_unfair_lock_unlock(&gRobloxLock);
    for (TrackedConnection *tc : snapshot) {
        refreshConnectionConnectedState(L, tc);
    }
    invokeSignalWithArgs(L, sigObj, 2);
    return 0;
}

static int l_conn_index(lua_State *L) {
    if (gEnvLua.type(L, 1) != AETHERIC_LUA_TTABLE || gEnvLua.type(L, 2) != AETHERIC_LUA_TSTRING) {
        gEnvLua.pushnil(L);
        return 1;
    }
    const char *key = gEnvLua.tolstring(L, 2, nullptr);
    gEnvLua.rawgetfield(L, 1, "__ovr_conn_id");
    uint64_t cid = static_cast<uint64_t>(gEnvLua.tonumberx(L, -1, nullptr));
    gEnvLua.settop(L, -2);

    os_unfair_lock_lock(&gRobloxLock);
    auto it = gConnById.find(cid);
    TrackedConnection *tc = (it != gConnById.end()) ? it->second : nullptr;
    os_unfair_lock_unlock(&gRobloxLock);
    if (!tc) {
        gEnvLua.pushnil(L);
        return 1;
    }
    if (strcmp(key, "Enabled") == 0) {
        gEnvLua.pushboolean(L, tc->enabled ? 1 : 0);
        return 1;
    }
    if (strcmp(key, "Function") == 0) {
        if (tc->callbackRef != 0) {
            gEnvLua.getref(L, tc->callbackRef);
        } else {
            gEnvLua.pushnil(L);
        }
        return 1;
    }
    if (strcmp(key, "LuaConnection") == 0) {
        gEnvLua.pushboolean(L, 1);
        return 1;
    }
    if (strcmp(key, "Thread") == 0) {
        gEnvLua.pushthread(L);
        return 1;
    }
    if (strcmp(key, "ForeignState") == 0) {
        gEnvLua.pushboolean(L, 0);
        return 1;
    }
    gEnvLua.rawgetfield(L, 1, key);
    return 1;
}

static TrackedConnection *connFromProxy(lua_State *L) {
    if (gEnvLua.type(L, 1) != AETHERIC_LUA_TTABLE) {
        return nullptr;
    }
    gEnvLua.rawgetfield(L, 1, "__ovr_conn_id");
    uint64_t cid = static_cast<uint64_t>(gEnvLua.tonumberx(L, -1, nullptr));
    gEnvLua.settop(L, -2);
    os_unfair_lock_lock(&gRobloxLock);
    auto it = gConnById.find(cid);
    TrackedConnection *tc = (it != gConnById.end()) ? it->second : nullptr;
    os_unfair_lock_unlock(&gRobloxLock);
    return tc;
}

static int l_conn_disable(lua_State *L) {
    TrackedConnection *tc = connFromProxy(L);
    if (tc) {
        tc->enabled = false;
    }
    return 0;
}

static int l_conn_enable(lua_State *L) {
    TrackedConnection *tc = connFromProxy(L);
    if (tc) {
        tc->enabled = true;
    }
    return 0;
}

static int l_conn_disconnect(lua_State *L) {
    TrackedConnection *tc = connFromProxy(L);
    if (tc) {
        tc->connected = false;
        tc->enabled = false;
        if (tc->connUserdataRef != 0) {
            gEnvLua.getref(L, tc->connUserdataRef);
            if (gEnvLua.type(L, -1) == AETHERIC_LUA_TUSERDATA) {
                gEnvLua.getfield(L, -1, "Disconnect");
                gEnvLua.pushvalue(L, -2);
                envSafePCall(L, 1, 0, 0);
            }
            gEnvLua.settop(L, -2);
        }
    }
    return 0;
}

static int l_conn_fire(lua_State *L) {
    TrackedConnection *tc = connFromProxy(L);
    if (!tc || tc->callbackRef == 0) {
        return 0;
    }
    int nargs = std::max(0, gEnvLua.gettop(L) - 1);
    gEnvLua.getref(L, tc->callbackRef);
    for (int i = 2; i <= 1 + nargs; i++) {
        gEnvLua.pushvalue(L, i);
    }
    envSafePCall(L, nargs, 0, 0);
    return 0;
}

static int l_conn_defer(lua_State *L) {
    TrackedConnection *tc = connFromProxy(L);
    if (!tc || tc->callbackRef == 0) {
        return 0;
    }
    int nargs = std::max(0, gEnvLua.gettop(L) - 1);
    gEnvLua.getfield(L, AETHERIC_LUA_GLOBALSINDEX, "task");
    if (gEnvLua.type(L, -1) != AETHERIC_LUA_TTABLE) {
        gEnvLua.settop(L, -2);
        return l_conn_fire(L);
    }
    gEnvLua.getfield(L, -1, "defer");
    gEnvLua.getref(L, tc->callbackRef);
    for (int i = 2; i <= 1 + nargs; i++) {
        gEnvLua.pushvalue(L, i);
    }
    envSafePCall(L, 1 + nargs, 0, 0);
    gEnvLua.settop(L, -2);
    return 0;
}

static void pushConnectionProxy(lua_State *L, TrackedConnection *tc) {
    gEnvLua.createtable(L, 0, 8);
    int tbl = gEnvLua.gettop(L);
    gEnvLua.pushnumber(L, static_cast<double>(tc->id));
    gEnvLua.rawsetfield(L, tbl, "__ovr_conn_id");
    envRegisterFunction(L, tbl, "Disable", l_conn_disable);
    envRegisterFunction(L, tbl, "Enable", l_conn_enable);
    envRegisterFunction(L, tbl, "Disconnect", l_conn_disconnect);
    envRegisterFunction(L, tbl, "Fire", l_conn_fire);
    envRegisterFunction(L, tbl, "Defer", l_conn_defer);
    gEnvLua.createtable(L, 0, 1);
    envRegisterFunction(L, -1, "__index", l_conn_index);
    gEnvLua.setmetatable(L, tbl);
}

static std::vector<TrackedConnection *> collectSignalConnections(lua_State *L, void *sigObj) {
    std::vector<TrackedConnection *> rawList;
    void *qDesc = nullptr;
    void *qOwner = nullptr;
    extractSignalIdentity(sigObj, &qDesc, &qOwner);
    os_unfair_lock_lock(&gRobloxLock);
    for (TrackedConnection *tc : gConnections) {
        if (!tc->connected) {
            continue;
        }
        bool match = (tc->signalObj == sigObj);
        if (!match && qDesc && qOwner) {
            auto it = gConnIdentities.find(tc);
            if (it != gConnIdentities.end() && it->second.desc == qDesc && it->second.owner == qOwner) {
                match = true;
            }
        }
        if (match) {
            rawList.push_back(tc);
        }
    }
    os_unfair_lock_unlock(&gRobloxLock);

    std::vector<TrackedConnection *> alive;
    for (TrackedConnection *tc : rawList) {
        refreshConnectionConnectedState(L, tc);
        if (tc->connected) {
            alive.push_back(tc);
        }
    }
    return alive;
}

static int l_getconnections(lua_State *L) {
    const auto *off = gEnvLua.offsets;
    auto toSig = reinterpret_cast<FnToLuaSignal>(envAtRva(off->toLuaSignal));
    void **luaSig = toSig ? reinterpret_cast<void **>(toSig(L, 1)) : nullptr;
    void *sigObj = luaSig ? *luaSig : nullptr;
    if (!sigObj) {
        return envRaiseError(L, "getconnections expects an RBXScriptSignal");
    }
    std::vector<TrackedConnection *> alive = collectSignalConnections(L, sigObj);
    gEnvLua.createtable(L, static_cast<int>(alive.size()), 0);
    int outTbl = gEnvLua.gettop(L);
    for (size_t i = 0; i < alive.size(); i++) {
        pushConnectionProxy(L, alive[i]);
        gEnvLua.rawseti(L, outTbl, static_cast<int>(i) + 1);
    }
    return 1;
}

static int l_getconnection(lua_State *L) {
    const auto *off = gEnvLua.offsets;
    auto toSig = reinterpret_cast<FnToLuaSignal>(envAtRva(off->toLuaSignal));
    void **luaSig = toSig ? reinterpret_cast<void **>(toSig(L, 1)) : nullptr;
    void *sigObj = luaSig ? *luaSig : nullptr;
    int isnum = 0;
    int index = gEnvLua.tointegerx(L, 2, &isnum);
    if (!sigObj || !isnum || index < 1) {
        gEnvLua.pushnil(L);
        return 1;
    }
    std::vector<TrackedConnection *> alive = collectSignalConnections(L, sigObj);
    if (static_cast<size_t>(index) > alive.size()) {
        gEnvLua.pushnil(L);
        return 1;
    }
    pushConnectionProxy(L, alive[static_cast<size_t>(index - 1)]);
    return 1;
}

static int l_fireclickdetector(lua_State *L) {
    if (!extractInstanceShared(L, 1)) {
        return envRaiseError(L, "fireclickdetector expects a ClickDetector");
    }
    const char *evName = "MouseClick";
    if (gEnvLua.gettop(L) >= 3 && gEnvLua.type(L, 3) == AETHERIC_LUA_TSTRING) {
        evName = gEnvLua.tolstring(L, 3, nullptr);
    }
    int savedTop = gEnvLua.gettop(L);
    gEnvLua.getfield(L, 1, evName);
    int sigIdx = gEnvLua.gettop(L);
    void **luaSig = extractLuaSignalSafe(L, sigIdx);
    void *sigObj = luaSig ? *luaSig : nullptr;
    if (sigObj) {
        gEnvLua.getfield(L, AETHERIC_LUA_GLOBALSINDEX, "game");
        gEnvLua.getfield(L, -1, "GetService");
        gEnvLua.pushvalue(L, -2);
        gEnvLua.pushstring(L, "Players");
        if (envSafePCall(L, 2, 1, 0) == 0 && gEnvLua.type(L, -1) == AETHERIC_LUA_TUSERDATA) {
            gEnvLua.getfield(L, -1, "LocalPlayer");
            invokeSignalWithArgs(L, sigObj, gEnvLua.gettop(L));
        } else {
            invokeSignalWithArgs(L, sigObj, gEnvLua.gettop(L) + 1);
        }
    }
    gEnvLua.settop(L, savedTop);
    return 0;
}

static int l_fireproximityprompt(lua_State *L) {
    if (!extractInstanceShared(L, 1)) {
        return envRaiseError(L, "fireproximityprompt expects a ProximityPrompt");
    }
    int savedTop = gEnvLua.gettop(L);
    gEnvLua.getfield(L, 1, "Triggered");
    int sigIdx = gEnvLua.gettop(L);
    void **luaSig = extractLuaSignalSafe(L, sigIdx);
    void *sigObj = luaSig ? *luaSig : nullptr;
    if (sigObj) {
        gEnvLua.getfield(L, AETHERIC_LUA_GLOBALSINDEX, "game");
        gEnvLua.getfield(L, -1, "GetService");
        gEnvLua.pushvalue(L, -2);
        gEnvLua.pushstring(L, "Players");
        if (envSafePCall(L, 2, 1, 0) == 0 && gEnvLua.type(L, -1) == AETHERIC_LUA_TUSERDATA) {
            gEnvLua.getfield(L, -1, "LocalPlayer");
            invokeSignalWithArgs(L, sigObj, gEnvLua.gettop(L));
        } else {
            invokeSignalWithArgs(L, sigObj, gEnvLua.gettop(L) + 1);
        }
    }
    gEnvLua.settop(L, savedTop);
    return 0;
}

static int l_firetouchinterest(lua_State *L) {
    if (!extractInstanceShared(L, 1) || !extractInstanceShared(L, 2)) {
        return envRaiseError(L, "firetouchinterest expects two BasePart instances");
    }
    bool isEnd = false;
    int t = gEnvLua.type(L, 3);
    if (t == AETHERIC_LUA_TBOOLEAN) {
        isEnd = (gEnvLua.toboolean(L, 3) == 0);
    } else if (t == AETHERIC_LUA_TNUMBER) {
        int isnum = 0;
        int v = gEnvLua.tointegerx(L, 3, &isnum);
        isEnd = (isnum && v != 0);
    }
    const char *evName = isEnd ? "TouchEnded" : "Touched";
    auto toSig = reinterpret_cast<FnToLuaSignal>(envAtRva(gEnvLua.offsets->toLuaSignal));

    gEnvLua.getfield(L, 2, evName);
    int sig2Idx = gEnvLua.gettop(L);
    gEnvLua.pushvalue(L, 1);
    void **luaSig2 = toSig ? reinterpret_cast<void **>(toSig(L, sig2Idx)) : nullptr;
    if (luaSig2 && *luaSig2) {
        invokeSignalWithArgs(L, *luaSig2, gEnvLua.gettop(L));
    }
    gEnvLua.settop(L, sig2Idx - 1);

    gEnvLua.getfield(L, 1, evName);
    int sig1Idx = gEnvLua.gettop(L);
    gEnvLua.pushvalue(L, 2);
    void **luaSig1 = toSig ? reinterpret_cast<void **>(toSig(L, sig1Idx)) : nullptr;
    if (luaSig1 && *luaSig1) {
        invokeSignalWithArgs(L, *luaSig1, gEnvLua.gettop(L));
    }
    return 0;
}

static void readAppleStdString(const void *strObj, std::string &out) {
    out.clear();
    if (!strObj || reinterpret_cast<uintptr_t>(strObj) <= 0x10000ULL) {
        return;
    }
    const auto *raw = reinterpret_cast<const uint8_t *>(strObj);
    int8_t tag = static_cast<int8_t>(raw[0x17]);
    if (tag >= 0) {
        size_t len = static_cast<size_t>(tag);
        if (len <= 22) {
            out.assign(reinterpret_cast<const char *>(raw), len);
        }
        return;
    }
    const char *ptr = *reinterpret_cast<const char *const *>(raw);
    uint64_t len = *reinterpret_cast<const uint64_t *>(raw + 8);
    if (ptr && reinterpret_cast<uintptr_t>(ptr) > 0x10000ULL && len > 0 && len < 64ULL * 1024ULL * 1024ULL) {
        out.assign(ptr, static_cast<size_t>(len));
    }
}

static bool readProtectedStringBytes(const void *ps, std::string &out) {
    out.clear();
    if (!ps || reinterpret_cast<uintptr_t>(ps) <= 0x10000ULL) {
        return false;
    }
    const uint8_t *detail = *reinterpret_cast<const uint8_t *const *>(ps);
    if (!detail || reinterpret_cast<uintptr_t>(detail) <= 0x10000ULL) {
        return false;
    }
    uint32_t flag = *reinterpret_cast<const uint32_t *>(detail + 0x10);
    if (flag != 0) {
        const uint8_t *shared = *reinterpret_cast<const uint8_t *const *>(detail + 0x18);
        if (!shared || reinterpret_cast<uintptr_t>(shared) <= 0x10000ULL) {
            return false;
        }
        const char *ptr = *reinterpret_cast<const char *const *>(shared + 0x10);
        uint64_t len = *reinterpret_cast<const uint64_t *>(shared + 0x18);
        if (ptr && reinterpret_cast<uintptr_t>(ptr) > 0x10000ULL && len > 0 && len < 64ULL * 1024ULL * 1024ULL) {
            out.assign(ptr, static_cast<size_t>(len));
        }
    } else {
        readAppleStdString(detail + 0x18, out);
    }
    return !out.empty();
}

static bool extractFromProtectedString(const void *ps, std::string &outBc, const AethericOffsets::VersionOffsets *off) {
    outBc.clear();
    if (!ps || reinterpret_cast<uintptr_t>(ps) <= 0x10000ULL || !off || !off->luaSerializerDecompress) {
        return false;
    }
    std::string rawBytes;
    if (!readProtectedStringBytes(ps, rawBytes) || rawBytes.size() < 4) {
        return false;
    }
    auto decomp = reinterpret_cast<FnLuaSerializerDecompress>(envAtRva(off->luaSerializerDecompress));
    auto rbxDelete = off->robloxDelete ? reinterpret_cast<FnRobloxDelete>(envAtRva(off->robloxDelete)) : nullptr;
    if (!decomp) {
        return false;
    }
    RobloxOptString opt = decomp(rawBytes.data(), rawBytes.size());
    if (!opt.engaged) {
        uint8_t ver = static_cast<uint8_t>(rawBytes[0]);
        if (ver >= 3 && ver <= 6) {
            outBc = rawBytes;
            return true;
        }
        return false;
    }
    bool ok = false;
    if (opt.str.s.len >= 0) {
        size_t len = static_cast<size_t>(opt.str.s.len);
        if (len > 0 && len <= 22) {
            outBc.assign(opt.str.s.data, len);
            ok = true;
        }
    } else {
        if (opt.str.l.ptr && opt.str.l.size > 0 && opt.str.l.size < 64ULL * 1024ULL * 1024ULL) {
            outBc.assign(opt.str.l.ptr, static_cast<size_t>(opt.str.l.size));
            ok = true;
        }
        if (opt.str.l.ptr && rbxDelete) {
            rbxDelete(opt.str.l.ptr);
            opt.str.l.ptr = nullptr;
        }
    }
    return ok && !outBc.empty();
}

static bool compileSourceToBytecode(const std::string &source, std::string &outBc) {
    outBc.clear();
    if (source.empty() || !gEnvLua.compile_source) {
        return false;
    }
    int rc = gEnvLua.compile_source(
        source.data(),
        source.size(),
        [](const char *bc, size_t bcLen, void *ud) {
            if (bc && bcLen > 0) {
                reinterpret_cast<std::string *>(ud)->assign(bc, bcLen);
            }
        },
        &outBc
    );
    return rc == 0 && !outBc.empty();
}

static uint64_t nextCacheGen(void) {
    static uint64_t sGen = 1;
    return ++sGen;
}

static bool extractScriptBytecode(lua_State *L, int instIdx, void *inst, std::string &outBc) {
    outBc.clear();
    const auto *off = gEnvLua.offsets;
    if (!off || !inst || reinterpret_cast<uintptr_t>(inst) <= 0x10000ULL) {
        return false;
    }
    std::string overrideSrc;
    os_unfair_lock_lock(&gRobloxLock);
    auto ov = gScriptSourceOverrides.find(inst);
    if (ov != gScriptSourceOverrides.end()) {
        overrideSrc = ov->second;
    }
    os_unfair_lock_unlock(&gRobloxLock);
    if (!overrideSrc.empty() && compileSourceToBytecode(overrideSrc, outBc)) {
        return true;
    }
    if (off->instanceReflectionOffset) {
        uint8_t *holder = *reinterpret_cast<uint8_t **>(reinterpret_cast<uint8_t *>(inst) + off->instanceReflectionOffset);
        if (reinterpret_cast<uintptr_t>(holder) > 0x10000ULL) {
            const void *ps = holder + sizeof(void *);
            os_unfair_lock_lock(&gRobloxLock);
            auto it = gScriptBytecodeCache.find(ps);
            if (it != gScriptBytecodeCache.end() && !it->second.bytecode.empty()) {
                outBc = it->second.bytecode;
                os_unfair_lock_unlock(&gRobloxLock);
                return true;
            }
            os_unfair_lock_unlock(&gRobloxLock);
            if (extractFromProtectedString(ps, outBc, off)) {
                os_unfair_lock_lock(&gRobloxLock);
                gScriptBytecodeCache[ps] = CachedScriptBytecode{outBc, nextCacheGen()};
                os_unfair_lock_unlock(&gRobloxLock);
                return true;
            }
        }
    }
    uint8_t kind = (L && instIdx > 0) ? classifyScriptInstanceKind(L, instIdx, inst, off) : 1;
    std::vector<size_t> candOffs;
    if ((kind & 2) != 0) {
        candOffs = {0x110, 0x108};
    } else if ((kind & 1) != 0) {
        candOffs = {0x168, 0x160, 0x110, 0x108};
    }
    for (size_t candOff : candOffs) {
        const void *ps = reinterpret_cast<const uint8_t *>(inst) + candOff;
        os_unfair_lock_lock(&gRobloxLock);
        auto it = gScriptBytecodeCache.find(ps);
        if (it != gScriptBytecodeCache.end() && !it->second.bytecode.empty()) {
            outBc = it->second.bytecode;
            os_unfair_lock_unlock(&gRobloxLock);
            return true;
        }
        os_unfair_lock_unlock(&gRobloxLock);
        if (extractFromProtectedString(ps, outBc, off)) {
            os_unfair_lock_lock(&gRobloxLock);
            gScriptBytecodeCache[ps] = CachedScriptBytecode{outBc, nextCacheGen()};
            os_unfair_lock_unlock(&gRobloxLock);
            return true;
        }
    }
    if (L && instIdx > 0) {
        std::vector<size_t> srcOffs = ((kind & 2) != 0) ? std::vector<size_t>{0x108} : std::vector<size_t>{0x160, 0x108};
        for (size_t srcOff : srcOffs) {
            std::string srcBytes;
            const void *ps = reinterpret_cast<const uint8_t *>(inst) + srcOff;
            if (readProtectedStringBytes(ps, srcBytes) && compileSourceToBytecode(srcBytes, outBc)) {
                return true;
            }
        }
        if (tryReadInstanceProperty(L, instIdx, "Source")) {
            if (gEnvLua.type(L, -1) == AETHERIC_LUA_TSTRING) {
                size_t slen = 0;
                const char *s = gEnvLua.tolstring(L, -1, &slen);
                if (s && slen > 0 && compileSourceToBytecode(std::string(s, slen), outBc)) {
                    gEnvLua.settop(L, -2);
                    return true;
                }
            }
            gEnvLua.settop(L, -2);
        }
    }
    return false;
}

static int l_getscriptbytecode(lua_State *L) {
    void **instSp = extractInstanceShared(L, 1);
    if (!instSp || !instSp[0]) {
        return envRaiseError(L, "expected script Instance");
    }
    std::string bc;
    if (!extractScriptBytecode(L, 1, instSp[0], bc) || bc.empty()) {
        gEnvLua.pushnil(L);
        return 1;
    }
    gEnvLua.pushlstring(L, bc.data(), bc.size());
    return 1;
}

static int l_getscripthash(lua_State *L) {
    void **instSp = extractInstanceShared(L, 1);
    if (!instSp || !instSp[0]) {
        return envRaiseError(L, "expected script Instance");
    }
    std::string overrideSrc;
    os_unfair_lock_lock(&gRobloxLock);
    auto ov = gScriptSourceOverrides.find(instSp[0]);
    if (ov != gScriptSourceOverrides.end()) {
        overrideSrc = ov->second;
    }
    os_unfair_lock_unlock(&gRobloxLock);
    if (!overrideSrc.empty()) {
        uint8_t digest[CC_SHA384_DIGEST_LENGTH];
        CC_SHA384(overrideSrc.data(), static_cast<CC_LONG>(overrideSrc.size()), digest);
        std::string hex = envHashSHA384Hex(digest, sizeof(digest));
        gEnvLua.pushlstring(L, hex.data(), hex.size());
        return 1;
    }
    std::string bc;
    if (!extractScriptBytecode(L, 1, instSp[0], bc) || bc.empty()) {
        if (tryReadInstanceProperty(L, 1, "Source")) {
            if (gEnvLua.type(L, -1) == AETHERIC_LUA_TSTRING) {
                size_t slen = 0;
                const char *s = gEnvLua.tolstring(L, -1, &slen);
                if (s && slen > 0) {
                    bc.assign(s, slen);
                }
            }
            gEnvLua.settop(L, -2);
        }
    }
    if (bc.empty()) {
        gEnvLua.pushnil(L);
        return 1;
    }
    uint8_t digest[CC_SHA384_DIGEST_LENGTH];
    CC_SHA384(bc.data(), static_cast<CC_LONG>(bc.size()), digest);
    std::string hex = envHashSHA384Hex(digest, sizeof(digest));
    gEnvLua.pushlstring(L, hex.data(), hex.size());
    return 1;
}

static int l_getscriptclosure(lua_State *L) {
    void **instSp = extractInstanceShared(L, 1);
    if (!instSp || !instSp[0]) {
        return envRaiseError(L, "expected script Instance");
    }
    std::string overrideSrc;
    os_unfair_lock_lock(&gRobloxLock);
    auto ov = gScriptSourceOverrides.find(instSp[0]);
    if (ov != gScriptSourceOverrides.end()) {
        overrideSrc = ov->second;
    }
    os_unfair_lock_unlock(&gRobloxLock);
    if (!overrideSrc.empty() && gEnvLua.compile_and_load) {
        if (gEnvLua.compile_and_load(L, overrideSrc.data(), overrideSrc.size(), "=getscriptclosure") == 0) {
            gEnvLua.set_proto_caps(L, -1, &AETHERIC_FULL_CAPS);
            auto *tv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -1));
            if (tv && tv->tt == AETHERIC_LUA_TFUNCTION) {
                envMarkExecutorClosure(reinterpret_cast<void *>(tv->value));
            }
            return 1;
        }
        gEnvLua.settop(L, -2);
    }
    std::string bc;
    if (extractScriptBytecode(L, 1, instSp[0], bc) && !bc.empty()) {
        int loadRes = gEnvLua.luau_load(L, "=getscriptclosure", bc.data(), bc.size(), 0);
        if (loadRes != 0 && gEnvLua.load_compiled) {
            gEnvLua.settop(L, -2);
            loadRes = gEnvLua.load_compiled(L, "=getscriptclosure", bc.data(), bc.size());
        }
        if (loadRes == 0) {
            gEnvLua.set_proto_caps(L, -1, &AETHERIC_FULL_CAPS);
            auto *tv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -1));
            if (tv && tv->tt == AETHERIC_LUA_TFUNCTION) {
                envMarkExecutorClosure(reinterpret_cast<void *>(tv->value));
            }
            return 1;
        }
        gEnvLua.settop(L, -2);
    }
    int savedTop = gEnvLua.gettop(L);
    if (tryReadInstanceProperty(L, 1, "Source")) {
        if (gEnvLua.type(L, -1) == AETHERIC_LUA_TSTRING && gEnvLua.compile_and_load) {
            size_t slen = 0;
            const char *src = gEnvLua.tolstring(L, -1, &slen);
            if (src && slen > 0 && gEnvLua.compile_and_load(L, src, slen, "=getscriptclosure") == 0) {
                gEnvLua.set_proto_caps(L, -1, &AETHERIC_FULL_CAPS);
                auto *tv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -1));
                if (tv && tv->tt == AETHERIC_LUA_TFUNCTION) {
                    envMarkExecutorClosure(reinterpret_cast<void *>(tv->value));
                }
                return 1;
            }
        }
    }
    gEnvLua.settop(L, savedTop);
    gEnvLua.pushnil(L);
    return 1;
}

struct ActiveScriptsCtx {
    lua_State *L;
    const AethericOffsets::VersionOffsets *off;
    std::unordered_set<void *> *outScripts;
};

static bool activeScriptVisitor(void *context, void *page, void *gco) {
    (void)page;
    auto *ctx = reinterpret_cast<ActiveScriptsCtx *>(context);
    uint8_t *obj = reinterpret_cast<uint8_t *>(gco);
    const uint8_t ttOff = (ctx->off && ctx->off->shortVersion && strncmp(ctx->off->shortVersion, "2.751.", 6) == 0) ? 0 : 1;
    if (obj[ttOff] != AETHERIC_LUA_TTHREAD || isGcObjectDead(ctx->L, obj)) {
        return false;
    }
    lua_State *th = reinterpret_cast<lua_State *>(obj);
    uint8_t *extra = reinterpret_cast<uint8_t *>(gEnvLua.getthreaddata(th));
    if (extra) {
        void *sc = *reinterpret_cast<void **>(extra + ctx->off->extraScript);
        if (sc && reinterpret_cast<uintptr_t>(sc) > 0x10000ULL) {
            ctx->outScripts->insert(sc);
        }
    }
    return false;
}

static void collectActiveScriptPtrs(lua_State *L, std::unordered_set<void *> &outScripts) {
    if (!gEnvLua.visitgco || !gEnvLua.getthreaddata || !gEnvLua.offsets) {
        return;
    }
    ActiveScriptsCtx ctx{L, gEnvLua.offsets, &outScripts};
    gEnvLua.visitgco(L, &ctx, activeScriptVisitor);
}

struct ThreadFindCtx {
    lua_State *L;
    void *targetScript;
    lua_State *foundThread;
    const AethericOffsets::VersionOffsets *off;
};

static bool threadFindVisitor(void *context, void *page, void *gco) {
    (void)page;
    auto *ctx = reinterpret_cast<ThreadFindCtx *>(context);
    if (ctx->foundThread) {
        return true;
    }
    uint8_t *obj = reinterpret_cast<uint8_t *>(gco);
    const uint8_t ttOff = (ctx->off && ctx->off->shortVersion && strncmp(ctx->off->shortVersion, "2.751.", 6) == 0) ? 0 : 1;
    if (obj[ttOff] != AETHERIC_LUA_TTHREAD || isGcObjectDead(ctx->L, obj)) {
        return false;
    }
    lua_State *th = reinterpret_cast<lua_State *>(obj);
    if (envIsExecutorThread(th)) {
        return false;
    }
    uint8_t *extra = reinterpret_cast<uint8_t *>(gEnvLua.getthreaddata(th));
    if (extra) {
        void *sc = *reinterpret_cast<void **>(extra + ctx->off->extraScript);
        if (sc == ctx->targetScript) {
            ctx->foundThread = th;
            return true;
        }
    }
    return false;
}

static lua_State *findThreadForScript(lua_State *L, void *scriptPtr) {
    if (!scriptPtr || !gEnvLua.visitgco) {
        return nullptr;
    }
    ThreadFindCtx ctx{L, scriptPtr, nullptr, gEnvLua.offsets};
    gEnvLua.visitgco(L, &ctx, threadFindVisitor);
    return ctx.foundThread;
}

struct ClosureCollectCtx {
    lua_State *L;
    const AethericOffsets::VersionOffsets *off;
    void *mainGt;
    std::unordered_set<void *> seenEnvs;
    std::vector<void *> envTables;
    std::vector<std::pair<void *, void *>> closuresWithEnvs;
};

static bool closureCollectVisitor(void *context, void *page, void *gco) {
    (void)page;
    auto *ctx = reinterpret_cast<ClosureCollectCtx *>(context);
    uint8_t *obj = reinterpret_cast<uint8_t *>(gco);
    const uint8_t ttOff = (ctx->off && ctx->off->shortVersion && strncmp(ctx->off->shortVersion, "2.751.", 6) == 0) ? 0 : 1;
    if (obj[ttOff] != AETHERIC_LUA_TFUNCTION || isGcObjectDead(ctx->L, obj)) {
        return false;
    }
    if (obj[ctx->off->closureIsC] == 0) {
        void *env = *reinterpret_cast<void **>(obj + ctx->off->closureEnv);
        if (env && reinterpret_cast<uintptr_t>(env) > 0x10000ULL && env != ctx->mainGt) {
            if (ctx->seenEnvs.insert(env).second) {
                ctx->envTables.push_back(env);
                void *proto = *reinterpret_cast<void **>(obj + ctx->off->closureP);
                ctx->closuresWithEnvs.emplace_back(env, proto);
            }
        }
    }
    return false;
}

static void *findEnvTableForScriptByClosures(lua_State *L, int scriptIdx, void *scriptPtr) {
    if (!scriptPtr || !gEnvLua.visitgco || !gEnvLua.offsets) {
        return nullptr;
    }
    const auto *off = gEnvLua.offsets;
    void *mainGt = *reinterpret_cast<void **>(reinterpret_cast<uint8_t *>(L) + off->luaStateGt);
    ClosureCollectCtx ctx{L, off, mainGt, {}, {}, {}};
    gEnvLua.visitgco(L, &ctx, closureCollectVisitor);
    int savedTop = gEnvLua.gettop(L);
    for (void *env : ctx.envTables) {
        gEnvLua.pushnil(L);
        auto *tv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -1));
        tv->value = reinterpret_cast<uint64_t>(env);
        tv->extra = 0;
        tv->tt = AETHERIC_LUA_TTABLE;
        int envIdx = gEnvLua.gettop(L);
        gEnvLua.rawgetfield(L, envIdx, "script");
        void **sp = extractInstanceShared(L, -1);
        gEnvLua.settop(L, savedTop);
        if (sp && sp[0] == scriptPtr) {
            return env;
        }
    }
    if (scriptIdx > 0 && off->protoSource) {
        std::string fullName;
        std::string shortName;
        gEnvLua.getfield(L, scriptIdx, "GetFullName");
        if (gEnvLua.type(L, -1) == AETHERIC_LUA_TFUNCTION) {
            gEnvLua.pushvalue(L, scriptIdx);
            if (envSafePCall(L, 1, 1, 0) == 0 && gEnvLua.type(L, -1) == AETHERIC_LUA_TSTRING) {
                const char *s = gEnvLua.tolstring(L, -1, nullptr);
                if (s) fullName = s;
            }
        }
        gEnvLua.settop(L, savedTop);
        if (tryReadInstanceProperty(L, scriptIdx, "Name")) {
            if (gEnvLua.type(L, -1) == AETHERIC_LUA_TSTRING) {
                const char *s = gEnvLua.tolstring(L, -1, nullptr);
                if (s) shortName = s;
            }
            gEnvLua.settop(L, savedTop);
        }
        if (!fullName.empty() || !shortName.empty()) {
            for (const auto &pair : ctx.closuresWithEnvs) {
                uint8_t *proto = reinterpret_cast<uint8_t *>(pair.second);
                if (!proto || reinterpret_cast<uintptr_t>(proto) <= 0x10000ULL) {
                    continue;
                }
                uint8_t *sTs = *reinterpret_cast<uint8_t **>(proto + off->protoSource);
                if (!sTs || reinterpret_cast<uintptr_t>(sTs) <= 0x10000ULL) {
                    continue;
                }
                const char *psrc = reinterpret_cast<const char *>(sTs + off->tstringData);
                if (!psrc) {
                    continue;
                }
                bool matched = (!fullName.empty() && strstr(psrc, fullName.c_str()) != nullptr);
                if (!matched && !shortName.empty()) {
                    size_t plen = strlen(psrc);
                    size_t slen = shortName.size();
                    if (plen >= slen && strcmp(psrc + plen - slen, shortName.c_str()) == 0) {
                        matched = (plen == slen || psrc[plen - slen - 1] == '.');
                    }
                }
                if (matched) {
                    return pair.first;
                }
            }
        }
    }
    gEnvLua.settop(L, savedTop);
    return nullptr;
}

static int l_getscriptthread(lua_State *L) {
    void **instSp = extractInstanceShared(L, 1);
    if (!instSp || !instSp[0]) {
        gEnvLua.pushnil(L);
        return 1;
    }
    lua_State *th = findThreadForScript(L, instSp[0]);
    if (!th) {
        gEnvLua.pushnil(L);
        return 1;
    }
    gEnvLua.pushnil(L);
    auto *tv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -1));
    tv->value = reinterpret_cast<uint64_t>(th);
    tv->extra = 0;
    tv->tt = AETHERIC_LUA_TTHREAD;
    return 1;
}

static int l_getscriptfromthread(lua_State *L) {
    if (gEnvLua.type(L, 1) != AETHERIC_LUA_TTHREAD) {
        gEnvLua.pushnil(L);
        return 1;
    }
    auto *tv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, 1));
    lua_State *th = tv ? reinterpret_cast<lua_State *>(tv->value) : nullptr;
    if (!th || envIsExecutorThread(th)) {
        gEnvLua.pushnil(L);
        return 1;
    }
    uint8_t *extra = reinterpret_cast<uint8_t *>(gEnvLua.getthreaddata(th));
    void *sc = extra ? *reinterpret_cast<void **>(extra + gEnvLua.offsets->extraScript) : nullptr;
    if (!sc) {
        gEnvLua.pushnil(L);
        return 1;
    }
    pushRawInstancePtr(L, sc);
    return 1;
}

static int l_getsenv(lua_State *L) {
    void **instSp = extractInstanceShared(L, 1);
    if (!instSp || !instSp[0]) {
        return envRaiseError(L, "getsenv expects a running script");
    }
    void *gt = nullptr;
    lua_State *th = findThreadForScript(L, instSp[0]);
    if (th) {
        gt = *reinterpret_cast<void **>(reinterpret_cast<uint8_t *>(th) + gEnvLua.offsets->luaStateGt);
    }
    if (!gt) {
        gt = findEnvTableForScriptByClosures(L, 1, instSp[0]);
    }
    if (!gt) {
        return envRaiseError(L, "script has no active environment");
    }
    gEnvLua.pushnil(L);
    auto *tv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -1));
    tv->value = reinterpret_cast<uint64_t>(gt);
    tv->extra = 0;
    tv->tt = AETHERIC_LUA_TTABLE;
    return 1;
}

static const char *lookupFFlagTypeAndValue(const char *name, std::string *outVal) {
    const auto *off = gEnvLua.offsets;
    if (!off || !off->flogRegistryPtr || !name) {
        return nullptr;
    }
    void *registry = *reinterpret_cast<void **>(envAtRva(off->flogRegistryPtr));
    if (!registry) {
        return nullptr;
    }
    if (strcmp(name, "TaskSchedulerTargetFps") == 0 && off->taskSchedulerTargetFpsPtr) {
        int32_t v = *reinterpret_cast<int32_t *>(envAtRva(off->taskSchedulerTargetFpsPtr));
        if (outVal) {
            *outVal = std::to_string(v);
        }
        return "int";
    }
    std::string sname(name);
    if (off->flogLookupInt) {
        auto lookupInt = reinterpret_cast<FnFLogLookupInt>(envAtRva(off->flogLookupInt));
        int val = 0;
        uint8_t tmp[32] = {};
        int o3[8] = {}, o5[8] = {};
        if (lookupInt(registry, &sname, tmp, o3, &val, o5)) {
            if (outVal) {
                *outVal = std::to_string(val);
            }
            return "int";
        }
    }
    if (off->flogLookupBool) {
        auto lookupBool = reinterpret_cast<FnFLogLookupBool>(envAtRva(off->flogLookupBool));
        uint8_t bval = 0;
        uint8_t tmp[32] = {};
        int o3[8] = {}, o5[8] = {};
        if (lookupBool(registry, &sname, tmp, o3, &bval, o5)) {
            if (outVal) {
                *outVal = bval ? "true" : "false";
            }
            return "flag";
        }
    }
    return nullptr;
}

static int l_getfflag(lua_State *L) {
    const char *name = gEnvLua.tolstring(L, 1, nullptr);
    if (!name) {
        return envRaiseError(L, "expected flag name");
    }
    std::string val;
    if (lookupFFlagTypeAndValue(name, &val)) {
        gEnvLua.pushlstring(L, val.data(), val.size());
        return 1;
    }
    gEnvLua.getfield(L, AETHERIC_LUA_GLOBALSINDEX, "game");
    if (gEnvLua.type(L, -1) == AETHERIC_LUA_TUSERDATA) {
        gEnvLua.getfield(L, -1, "GetFastInt");
        gEnvLua.pushvalue(L, -2);
        gEnvLua.pushstring(L, name);
        if (envSafePCall(L, 2, 1, 0) == 0 && gEnvLua.type(L, -1) == AETHERIC_LUA_TNUMBER) {
            int iv = gEnvLua.tointegerx(L, -1, nullptr);
            std::string s = std::to_string(iv);
            gEnvLua.pushlstring(L, s.data(), s.size());
            return 1;
        }
    }
    gEnvLua.pushnil(L);
    return 1;
}

static int l_getfflagtype(lua_State *L) {
    const char *name = gEnvLua.tolstring(L, 1, nullptr);
    if (!name) {
        return envRaiseError(L, "expected flag name");
    }
    const char *t = lookupFFlagTypeAndValue(name, nullptr);
    if (t) {
        gEnvLua.pushstring(L, t);
        return 1;
    }
    gEnvLua.getfield(L, AETHERIC_LUA_GLOBALSINDEX, "game");
    if (gEnvLua.type(L, -1) == AETHERIC_LUA_TUSERDATA) {
        gEnvLua.getfield(L, -1, "GetFastInt");
        gEnvLua.pushvalue(L, -2);
        gEnvLua.pushstring(L, name);
        if (envSafePCall(L, 2, 1, 0) == 0) {
            gEnvLua.pushstring(L, "int");
            return 1;
        }
        gEnvLua.settop(L, 1);
        gEnvLua.getfield(L, AETHERIC_LUA_GLOBALSINDEX, "game");
        gEnvLua.getfield(L, -1, "GetFastFlag");
        gEnvLua.pushvalue(L, -2);
        gEnvLua.pushstring(L, name);
        if (envSafePCall(L, 2, 1, 0) == 0) {
            gEnvLua.pushstring(L, "flag");
            return 1;
        }
    }
    gEnvLua.pushnil(L);
    return 1;
}

static int l_setfflag(lua_State *L) {
    const char *name = gEnvLua.tolstring(L, 1, nullptr);
    const char *val = gEnvLua.tolstring(L, 2, nullptr);
    if (!name || !val) {
        return 0;
    }
    const auto *off = gEnvLua.offsets;
    if (strcmp(name, "TaskSchedulerTargetFps") == 0 && off && off->taskSchedulerTargetFpsPtr) {
        *reinterpret_cast<int32_t *>(envAtRva(off->taskSchedulerTargetFpsPtr)) = atoi(val);
    }
    return 0;
}

static int l_getfpscap(lua_State *L) {
    int32_t cap = gCustomFpsCap.load(std::memory_order_relaxed);
    if (cap >= 0) {
        gEnvLua.pushinteger(L, cap);
        return 1;
    }
    const auto *off = gEnvLua.offsets;
    if (off && off->taskSchedulerTargetFpsPtr) {
        int32_t v = *reinterpret_cast<int32_t *>(envAtRva(off->taskSchedulerTargetFpsPtr));
        gEnvLua.pushinteger(L, v == 0 ? 60 : v);
        return 1;
    }
    gEnvLua.pushinteger(L, 60);
    return 1;
}

static int l_setfpscap(lua_State *L) {
    int isnum = 0;
    int fps = gEnvLua.tointegerx(L, 1, &isnum);
    if (!isnum || fps < 0) {
        return envRaiseError(L, "setfpscap expects a non-negative number");
    }
    AethericSetFpsCap(fps);
    return 0;
}

static int l_getproximitypromptduration(lua_State *L) {
    if (!extractInstanceShared(L, 1)) {
        return envRaiseError(L, "expected ProximityPrompt");
    }
    gEnvLua.getfield(L, 1, "HoldDuration");
    return 1;
}

static int l_setproximitypromptduration(lua_State *L) {
    if (!extractInstanceShared(L, 1)) {
        return envRaiseError(L, "expected ProximityPrompt");
    }
    gEnvLua.pushvalue(L, 2);
    gEnvLua.setfield(L, 1, "HoldDuration");
    return 0;
}

static int l_getsimulationradius(lua_State *L) {
    gEnvLua.getfield(L, AETHERIC_LUA_GLOBALSINDEX, "game");
    gEnvLua.getfield(L, -1, "GetService");
    gEnvLua.pushvalue(L, -2);
    gEnvLua.pushstring(L, "Players");
    if (envSafePCall(L, 2, 1, 0) != 0) {
        gEnvLua.pushnumber(L, 0);
        return 1;
    }
    gEnvLua.getfield(L, -1, "LocalPlayer");
    if (!extractInstanceShared(L, -1)) {
        gEnvLua.pushnumber(L, 0);
        return 1;
    }
    PropLookupShared keeper;
    void **lp = extractInstanceShared(L, -1);
    uint8_t *entry = reinterpret_cast<uint8_t *>(lookupPropertyEntry(lp[0], "SimulationRadius", &keeper));
    if (entry) {
        uint8_t *flags = entry + gEnvLua.offsets->propEntryFlagsOffset;
        bool hid = (*flags & 1) == 0;
        if (hid) *flags |= 1;
        gEnvLua.getfield(L, -1, "SimulationRadius");
        if (hid) *flags &= static_cast<uint8_t>(~1);
        releasePropShared(&keeper);
        return 1;
    }
    gEnvLua.pushnumber(L, 0);
    return 1;
}

static int l_setsimulationradius(lua_State *L) {
    int isnum = 0;
    double rad = gEnvLua.tonumberx(L, 1, &isnum);
    if (!isnum) {
        return envRaiseError(L, "expected numeric radius");
    }
    gEnvLua.getfield(L, AETHERIC_LUA_GLOBALSINDEX, "game");
    gEnvLua.getfield(L, -1, "GetService");
    gEnvLua.pushvalue(L, -2);
    gEnvLua.pushstring(L, "Players");
    if (envSafePCall(L, 2, 1, 0) != 0) {
        return 0;
    }
    gEnvLua.getfield(L, -1, "LocalPlayer");
    void **lp = extractInstanceShared(L, -1);
    if (!lp || !lp[0]) {
        return 0;
    }
    PropLookupShared keeper;
    uint8_t *entry = reinterpret_cast<uint8_t *>(lookupPropertyEntry(lp[0], "SimulationRadius", &keeper));
    if (entry) {
        uint8_t *flags = entry + gEnvLua.offsets->propEntryFlagsOffset;
        bool hid = (*flags & 1) == 0;
        if (hid) *flags |= 1;
        gEnvLua.pushnumber(L, rad);
        gEnvLua.setfield(L, -2, "SimulationRadius");
        if (hid) *flags &= static_cast<uint8_t>(~1);
        releasePropShared(&keeper);
    }
    return 0;
}

static int l_cansignalreplicate(lua_State *L) {
    const auto *off = gEnvLua.offsets;
    auto toSig = reinterpret_cast<FnToLuaSignal>(envAtRva(off->toLuaSignal));
    void **luaSig = toSig ? reinterpret_cast<void **>(toSig(L, 1)) : nullptr;
    if (!luaSig || !*luaSig) {
        return envRaiseError(L, "expected RBXScriptSignal");
    }
    gEnvLua.pushvalue(L, 1);
    gEnvLua.getfield(L, AETHERIC_LUA_GLOBALSINDEX, "tostring");
    gEnvLua.pushvalue(L, -2);
    bool rep = false;
    if (envSafePCall(L, 1, 1, 0) == 0 && gEnvLua.type(L, -1) == AETHERIC_LUA_TSTRING) {
        const char *s = gEnvLua.tolstring(L, -1, nullptr);
        if (s && (strstr(s, "Activated") || strstr(s, "OnServerEvent") || strstr(s, "MouseClick") || strstr(s, "Triggered") || strstr(s, "Equipped") || strstr(s, "Unequipped") || strstr(s, "Deactivated"))) {
            rep = true;
        }
    }
    gEnvLua.pushboolean(L, rep ? 1 : 0);
    return 1;
}

static int l_getsignalarguments(lua_State *L) {
    const auto *off = gEnvLua.offsets;
    auto toSig = reinterpret_cast<FnToLuaSignal>(envAtRva(off->toLuaSignal));
    void **luaSig = toSig ? reinterpret_cast<void **>(toSig(L, 1)) : nullptr;
    if (!luaSig || !*luaSig) {
        return envRaiseError(L, "expected RBXScriptSignal");
    }
    gEnvLua.getfield(L, AETHERIC_LUA_GLOBALSINDEX, "tostring");
    gEnvLua.pushvalue(L, 1);
    std::string sigName;
    if (envSafePCall(L, 1, 1, 0) == 0 && gEnvLua.type(L, -1) == AETHERIC_LUA_TSTRING) {
        const char *s = gEnvLua.tolstring(L, -1, nullptr);
        if (s) sigName = s;
    }
    gEnvLua.createtable(L, 2, 0);
    int tbl = gEnvLua.gettop(L);
    if (sigName.find("PlayerAdded") != std::string::npos || sigName.find("PlayerRemoving") != std::string::npos) {
        gEnvLua.pushstring(L, "Player");
        gEnvLua.rawseti(L, tbl, 1);
    } else if (sigName.find("ChildAdded") != std::string::npos || sigName.find("ChildRemoved") != std::string::npos) {
        gEnvLua.pushstring(L, "Instance");
        gEnvLua.rawseti(L, tbl, 1);
    } else if (sigName.find("RenderStepped") != std::string::npos || sigName.find("Heartbeat") != std::string::npos) {
        gEnvLua.pushstring(L, "number");
        gEnvLua.rawseti(L, tbl, 1);
    }
    return 1;
}

static int l_getsignalargumentsinfo(lua_State *L) {
    l_getsignalarguments(L);
    int typesTbl = gEnvLua.gettop(L);
    int count = static_cast<int>(gEnvLua.objlen(L, typesTbl));
    gEnvLua.createtable(L, count, 0);
    int infoTbl = gEnvLua.gettop(L);
    for (int i = 1; i <= count; i++) {
        gEnvLua.rawgeti(L, typesTbl, i);
        const char *tp = gEnvLua.tolstring(L, -1, nullptr);
        std::string argName = "arg";
        if (tp && strcmp(tp, "Player") == 0) {
            argName = "player";
        } else if (tp && strcmp(tp, "Instance") == 0) {
            argName = "child";
        } else if (tp && strcmp(tp, "number") == 0) {
            argName = "deltaTime";
        }
        gEnvLua.createtable(L, 0, 2);
        gEnvLua.pushstring(L, argName.c_str());
        gEnvLua.setfield(L, -2, "Name");
        gEnvLua.pushstring(L, tp ? tp : "Variant");
        gEnvLua.setfield(L, -2, "Type");
        gEnvLua.rawseti(L, infoTbl, i);
        gEnvLua.settop(L, infoTbl);
    }
    return 1;
}

static int l_getsignalwhitelist(lua_State *L) {
    struct Entry { const char *parent; const char *event; };
    static const Entry kWhitelist[] = {
        {"Tool", "Activated"},
        {"Tool", "Deactivated"},
        {"Tool", "Equipped"},
        {"Tool", "Unequipped"},
        {"RemoteEvent", "OnServerEvent"},
        {"UnreliableRemoteEvent", "OnServerEvent"},
        {"ClickDetector", "MouseClick"},
        {"ClickDetector", "RightMouseClick"},
        {"ClickDetector", "MouseHoverEnter"},
        {"ClickDetector", "MouseHoverLeave"},
        {"ProximityPrompt", "Triggered"},
        {"ProximityPrompt", "TriggerEnded"},
        {"ProximityPrompt", "PromptButtonHoldBegan"},
        {"ProximityPrompt", "PromptButtonHoldEnded"},
        {"BasePart", "Touched"},
        {"BasePart", "TouchEnded"},
    };
    int n = static_cast<int>(sizeof(kWhitelist) / sizeof(kWhitelist[0]));
    gEnvLua.createtable(L, n, 0);
    int tbl = gEnvLua.gettop(L);
    for (int i = 0; i < n; i++) {
        gEnvLua.createtable(L, 0, 2);
        gEnvLua.pushstring(L, kWhitelist[i].parent);
        gEnvLua.setfield(L, -2, "Parent");
        gEnvLua.pushstring(L, kWhitelist[i].event);
        gEnvLua.setfield(L, -2, "Event");
        gEnvLua.rawseti(L, tbl, i + 1);
    }
    return 1;
}

static void pushVector2(lua_State *L, double x, double y) {
    gEnvLua.getfield(L, AETHERIC_LUA_GLOBALSINDEX, "Vector2");
    if (gEnvLua.type(L, -1) == AETHERIC_LUA_TTABLE) {
        gEnvLua.getfield(L, -1, "new");
        gEnvLua.pushnumber(L, x);
        gEnvLua.pushnumber(L, y);
        if (envSafePCall(L, 2, 1, 0) == 0) {
            gEnvLua.remove(L, -2);
            return;
        }
    }
    gEnvLua.settop(L, -2);
    gEnvLua.pushnil(L);
}

static void pushColor3(lua_State *L, double r, double g, double b) {
    gEnvLua.getfield(L, AETHERIC_LUA_GLOBALSINDEX, "Color3");
    if (gEnvLua.type(L, -1) == AETHERIC_LUA_TTABLE) {
        gEnvLua.getfield(L, -1, "new");
        gEnvLua.pushnumber(L, r);
        gEnvLua.pushnumber(L, g);
        gEnvLua.pushnumber(L, b);
        if (envSafePCall(L, 3, 1, 0) == 0) {
            gEnvLua.remove(L, -2);
            return;
        }
    }
    gEnvLua.settop(L, -2);
    gEnvLua.pushnil(L);
}

static bool readVector2(lua_State *L, int idx, double &outX, double &outY) {
    gEnvLua.getfield(L, idx, "X");
    int isX = 0;
    double x = gEnvLua.tonumberx(L, -1, &isX);
    gEnvLua.settop(L, -2);
    gEnvLua.getfield(L, idx, "Y");
    int isY = 0;
    double y = gEnvLua.tonumberx(L, -1, &isY);
    gEnvLua.settop(L, -2);
    if (!isX || !isY) {
        return false;
    }
    outX = x;
    outY = y;
    return true;
}

static bool readColor3(lua_State *L, int idx, double &r, double &g, double &b) {
    gEnvLua.getfield(L, idx, "R");
    int okR = 0;
    double rr = gEnvLua.tonumberx(L, -1, &okR);
    gEnvLua.settop(L, -2);
    gEnvLua.getfield(L, idx, "G");
    int okG = 0;
    double gg = gEnvLua.tonumberx(L, -1, &okG);
    gEnvLua.settop(L, -2);
    gEnvLua.getfield(L, idx, "B");
    int okB = 0;
    double bb = gEnvLua.tonumberx(L, -1, &okB);
    gEnvLua.settop(L, -2);
    if (!okR || !okG || !okB) {
        return false;
    }
    r = rr;
    g = gg;
    b = bb;
    return true;
}

static DrawingObject *extractDrawingObj(lua_State *L, int idx) {
    if (gEnvLua.type(L, idx) != AETHERIC_LUA_TTABLE) {
        return nullptr;
    }
    gEnvLua.rawgetfield(L, idx, "__ovr_drawing_id");
    if (gEnvLua.type(L, -1) != AETHERIC_LUA_TNUMBER) {
        gEnvLua.settop(L, -2);
        return nullptr;
    }
    uint64_t did = static_cast<uint64_t>(gEnvLua.tonumberx(L, -1, nullptr));
    gEnvLua.settop(L, -2);
    os_unfair_lock_lock(&gRobloxLock);
    auto it = gDrawings.find(did);
    DrawingObject *obj = (it != gDrawings.end()) ? it->second : nullptr;
    os_unfair_lock_unlock(&gRobloxLock);
    return obj;
}

static void getDrawingPropertyValue(lua_State *L, DrawingObject *d, const char *prop) {
    if (!d || !prop) {
        gEnvLua.pushnil(L);
        return;
    }
    if (strcmp(prop, "Visible") == 0) {
        gEnvLua.pushboolean(L, d->visible ? 1 : 0);
    } else if (strcmp(prop, "ZIndex") == 0) {
        gEnvLua.pushinteger(L, d->zIndex);
    } else if (strcmp(prop, "Transparency") == 0) {
        gEnvLua.pushnumber(L, d->transparency);
    } else if (strcmp(prop, "Thickness") == 0) {
        gEnvLua.pushnumber(L, d->thickness);
    } else if (strcmp(prop, "Filled") == 0) {
        gEnvLua.pushboolean(L, d->filled ? 1 : 0);
    } else if (strcmp(prop, "Radius") == 0) {
        gEnvLua.pushnumber(L, d->radius);
    } else if (strcmp(prop, "NumSides") == 0) {
        gEnvLua.pushnumber(L, d->numSides);
    } else if (strcmp(prop, "Font") == 0) {
        gEnvLua.pushinteger(L, d->font);
    } else if (strcmp(prop, "Center") == 0) {
        gEnvLua.pushboolean(L, d->center ? 1 : 0);
    } else if (strcmp(prop, "Outline") == 0) {
        gEnvLua.pushboolean(L, d->outline ? 1 : 0);
    } else if (strcmp(prop, "Rounding") == 0) {
        gEnvLua.pushnumber(L, d->rounding);
    } else if (strcmp(prop, "Text") == 0) {
        gEnvLua.pushlstring(L, d->text.data(), d->text.size());
    } else if (strcmp(prop, "Data") == 0) {
        gEnvLua.pushlstring(L, d->imageData.data(), d->imageData.size());
    } else if (strcmp(prop, "Color") == 0) {
        pushColor3(L, d->colR, d->colG, d->colB);
    } else if (strcmp(prop, "OutlineColor") == 0) {
        pushColor3(L, d->outR, d->outG, d->outB);
    } else if (strcmp(prop, "Position") == 0) {
        pushVector2(L, d->posX, d->posY);
    } else if (strcmp(prop, "Size") == 0) {
        if (d->type == "Text") {
            gEnvLua.pushnumber(L, d->textSize);
        } else {
            pushVector2(L, d->sizeX, d->sizeY);
        }
    } else if (strcmp(prop, "From") == 0) {
        pushVector2(L, d->fromX, d->fromY);
    } else if (strcmp(prop, "To") == 0) {
        pushVector2(L, d->toX, d->toY);
    } else if (strcmp(prop, "PointA") == 0) {
        pushVector2(L, d->pointAX, d->pointAY);
    } else if (strcmp(prop, "PointB") == 0) {
        pushVector2(L, d->pointBX, d->pointBY);
    } else if (strcmp(prop, "PointC") == 0) {
        pushVector2(L, d->pointCX, d->pointCY);
    } else if (strcmp(prop, "PointD") == 0) {
        pushVector2(L, d->pointDX, d->pointDY);
    } else if (strcmp(prop, "TextBounds") == 0) {
        pushVector2(L, static_cast<double>(d->text.size()) * d->textSize * 0.6, d->textSize);
    } else {
        gEnvLua.pushnil(L);
    }
}

static void setDrawingPropertyValue(lua_State *L, DrawingObject *d, const char *prop, int valIdx) {
    if (!d || !prop) {
        return;
    }
    if (strcmp(prop, "Visible") == 0) {
        d->visible = gEnvLua.toboolean(L, valIdx) != 0;
    } else if (strcmp(prop, "ZIndex") == 0) {
        d->zIndex = gEnvLua.tointegerx(L, valIdx, nullptr);
    } else if (strcmp(prop, "Transparency") == 0) {
        d->transparency = gEnvLua.tonumberx(L, valIdx, nullptr);
    } else if (strcmp(prop, "Thickness") == 0) {
        d->thickness = gEnvLua.tonumberx(L, valIdx, nullptr);
    } else if (strcmp(prop, "Filled") == 0) {
        d->filled = gEnvLua.toboolean(L, valIdx) != 0;
    } else if (strcmp(prop, "Radius") == 0) {
        d->radius = gEnvLua.tonumberx(L, valIdx, nullptr);
    } else if (strcmp(prop, "NumSides") == 0) {
        d->numSides = gEnvLua.tonumberx(L, valIdx, nullptr);
    } else if (strcmp(prop, "Font") == 0) {
        d->font = gEnvLua.tointegerx(L, valIdx, nullptr);
    } else if (strcmp(prop, "Center") == 0) {
        d->center = gEnvLua.toboolean(L, valIdx) != 0;
    } else if (strcmp(prop, "Outline") == 0) {
        d->outline = gEnvLua.toboolean(L, valIdx) != 0;
    } else if (strcmp(prop, "Rounding") == 0) {
        d->rounding = gEnvLua.tonumberx(L, valIdx, nullptr);
    } else if (strcmp(prop, "Text") == 0) {
        size_t len = 0;
        const char *s = gEnvLua.tolstring(L, valIdx, &len);
        d->text.assign(s ? s : "", len);
    } else if (strcmp(prop, "Data") == 0) {
        size_t len = 0;
        const char *s = gEnvLua.tolstring(L, valIdx, &len);
        d->imageData.assign(s ? s : "", len);
    } else if (strcmp(prop, "Color") == 0) {
        readColor3(L, valIdx, d->colR, d->colG, d->colB);
    } else if (strcmp(prop, "OutlineColor") == 0) {
        readColor3(L, valIdx, d->outR, d->outG, d->outB);
    } else if (strcmp(prop, "Position") == 0) {
        readVector2(L, valIdx, d->posX, d->posY);
    } else if (strcmp(prop, "Size") == 0) {
        if (d->type == "Text" && gEnvLua.type(L, valIdx) == AETHERIC_LUA_TNUMBER) {
            d->textSize = gEnvLua.tonumberx(L, valIdx, nullptr);
        } else {
            readVector2(L, valIdx, d->sizeX, d->sizeY);
        }
    } else if (strcmp(prop, "From") == 0) {
        readVector2(L, valIdx, d->fromX, d->fromY);
    } else if (strcmp(prop, "To") == 0) {
        readVector2(L, valIdx, d->toX, d->toY);
    } else if (strcmp(prop, "PointA") == 0) {
        readVector2(L, valIdx, d->pointAX, d->pointAY);
    } else if (strcmp(prop, "PointB") == 0) {
        readVector2(L, valIdx, d->pointBX, d->pointBY);
    } else if (strcmp(prop, "PointC") == 0) {
        readVector2(L, valIdx, d->pointCX, d->pointCY);
    } else if (strcmp(prop, "PointD") == 0) {
        readVector2(L, valIdx, d->pointDX, d->pointDY);
    }
    gDrawingDirty = true;
}

static int l_drawing_index(lua_State *L) {
    DrawingObject *d = extractDrawingObj(L, 1);
    const char *key = gEnvLua.tolstring(L, 2, nullptr);
    if (!d || !key) {
        gEnvLua.pushnil(L);
        return 1;
    }
    gEnvLua.rawgetfield(L, 1, key);
    if (gEnvLua.type(L, -1) != AETHERIC_LUA_TNIL) {
        return 1;
    }
    gEnvLua.settop(L, -2);
    getDrawingPropertyValue(L, d, key);
    return 1;
}

static int l_drawing_newindex(lua_State *L) {
    DrawingObject *d = extractDrawingObj(L, 1);
    const char *key = gEnvLua.tolstring(L, 2, nullptr);
    if (d && key) {
        setDrawingPropertyValue(L, d, key, 3);
    }
    return 0;
}

static int l_drawing_remove(lua_State *L) {
    DrawingObject *d = extractDrawingObj(L, 1);
    if (!d) {
        return 0;
    }
    os_unfair_lock_lock(&gRobloxLock);
    gDrawings.erase(d->id);
    void *lref = d->layerRef;
    d->layerRef = nullptr;
    os_unfair_lock_unlock(&gRobloxLock);
    if (lref) {
        dispatch_async(dispatch_get_main_queue(), ^{
            CALayer *layer = (__bridge_transfer CALayer *)lref;
            [layer removeFromSuperlayer];
        });
    }
    delete d;
    gDrawingDirty = true;
    return 0;
}

static int l_drawing_new(lua_State *L) {
    const char *typeStr = gEnvLua.tolstring(L, 1, nullptr);
    if (!typeStr) {
        return envRaiseError(L, "Drawing.new expects shape type string");
    }
    auto *d = new DrawingObject();
    d->id = gNextDrawingId++;
    d->type = typeStr;

    os_unfair_lock_lock(&gRobloxLock);
    gDrawings[d->id] = d;
    os_unfair_lock_unlock(&gRobloxLock);

    gEnvLua.createtable(L, 0, 4);
    int objTbl = gEnvLua.gettop(L);
    gEnvLua.pushnumber(L, static_cast<double>(d->id));
    gEnvLua.rawsetfield(L, objTbl, "__ovr_drawing_id");
    envRegisterFunction(L, objTbl, "Remove", l_drawing_remove);
    envRegisterFunction(L, objTbl, "Destroy", l_drawing_remove);

    gEnvLua.createtable(L, 0, 2);
    envRegisterFunction(L, -1, "__index", l_drawing_index);
    envRegisterFunction(L, -1, "__newindex", l_drawing_newindex);
    gEnvLua.setmetatable(L, objTbl);
    gDrawingDirty = true;
    return 1;
}

static int l_getrenderproperty(lua_State *L) {
    DrawingObject *d = extractDrawingObj(L, 1);
    const char *prop = gEnvLua.tolstring(L, 2, nullptr);
    if (!d || !prop) {
        return envRaiseError(L, "getrenderproperty expects (DrawingObject, prop)");
    }
    getDrawingPropertyValue(L, d, prop);
    return 1;
}

static int l_setrenderproperty(lua_State *L) {
    DrawingObject *d = extractDrawingObj(L, 1);
    const char *prop = gEnvLua.tolstring(L, 2, nullptr);
    if (!d || !prop) {
        return envRaiseError(L, "setrenderproperty expects (DrawingObject, prop, val)");
    }
    setDrawingPropertyValue(L, d, prop, 3);
    return 0;
}

static int l_isrenderobj(lua_State *L) {
    gEnvLua.pushboolean(L, extractDrawingObj(L, 1) != nullptr ? 1 : 0);
    return 1;
}

static int l_cleardrawcache(lua_State *L) {
    (void)L;
    std::vector<void *> layers;
    std::vector<DrawingObject *> toFree;
    os_unfair_lock_lock(&gRobloxLock);
    for (auto &kv : gDrawings) {
        if (kv.second->layerRef) {
            layers.push_back(kv.second->layerRef);
            kv.second->layerRef = nullptr;
        }
        toFree.push_back(kv.second);
    }
    gDrawings.clear();
    os_unfair_lock_unlock(&gRobloxLock);
    for (DrawingObject *d : toFree) {
        delete d;
    }
    if (!layers.empty() || gDrawingRootLayer) {
        dispatch_async(dispatch_get_main_queue(), ^{
            for (void *lref : layers) {
                CALayer *layer = (__bridge_transfer CALayer *)lref;
                [layer removeFromSuperlayer];
            }
        });
    }
    return 0;
}

static int l_paint_connect(lua_State *L) {
    if (gEnvLua.type(L, 1) != AETHERIC_LUA_TTABLE || gEnvLua.type(L, 2) != AETHERIC_LUA_TFUNCTION) {
        return envRaiseError(L, "Connect expects callback");
    }
    gEnvLua.getfield(L, 1, "_listeners");
    int listIdx = gEnvLua.gettop(L);
    int slot = static_cast<int>(gEnvLua.objlen(L, listIdx)) + 1;

    gEnvLua.createtable(L, 0, 3);
    int connIdx = gEnvLua.gettop(L);
    gEnvLua.pushboolean(L, 1);
    gEnvLua.setfield(L, connIdx, "Connected");
    gEnvLua.pushvalue(L, 2);
    gEnvLua.setfield(L, connIdx, "_fn");
    gEnvLua.pushvalue(L, connIdx);
    gEnvLua.rawseti(L, listIdx, slot);
    gEnvLua.pushvalue(L, connIdx);
    envRegisterFunction(L, -1, "Disconnect", [](lua_State *L2) -> int {
        if (gEnvLua.type(L2, 1) == AETHERIC_LUA_TTABLE) {
            gEnvLua.pushboolean(L2, 0);
            gEnvLua.setfield(L2, 1, "Connected");
        }
        return 0;
    });
    gEnvLua.settop(L, connIdx);
    return 1;
}

static int l_drawingimmediate_getpaint(lua_State *L) {
    (void)L;
    gEnvLua.createtable(L, 0, 4);
    int sigIdx = gEnvLua.gettop(L);
    gEnvLua.createtable(L, 4, 0);
    gEnvLua.setfield(L, sigIdx, "_listeners");
    envRegisterFunction(L, sigIdx, "Connect", l_paint_connect);
    envRegisterFunction(L, sigIdx, "connect", l_paint_connect);
    gEnvLua.pushvalue(L, sigIdx);
    int ref = gEnvLua.ref(L, -1);
    gEnvLua.settop(L, -2);
    os_unfair_lock_lock(&gRobloxLock);
    gPaintSignals.push_back(ref);
    os_unfair_lock_unlock(&gRobloxLock);
    return 1;
}

static int l_bind_renderstep_hook(lua_State *L) {
    const char *name = gEnvLua.tolstring(L, 2, nullptr);
    int prio = gEnvLua.tointegerx(L, 3, nullptr);
    if (name && gEnvLua.type(L, 4) == AETHERIC_LUA_TFUNCTION) {
        gEnvLua.pushvalue(L, 4);
        int fnRef = gEnvLua.ref(L, -1);
        gEnvLua.settop(L, -2);
        int oldRef = 0;
        os_unfair_lock_lock(&gRobloxLock);
        bool updated = false;
        for (auto &b : gRenderStepBindings) {
            if (b.name == name) {
                oldRef = b.fnRef;
                b.priority = prio;
                b.fnRef = fnRef;
                updated = true;
                break;
            }
        }
        if (!updated) {
            gRenderStepBindings.push_back({std::string(name), prio, fnRef});
        }
        os_unfair_lock_unlock(&gRobloxLock);
        if (oldRef != 0) {
            gEnvLua.unref(L, oldRef);
        }
    }
    return 0;
}

static int l_unbind_renderstep_hook(lua_State *L) {
    const char *name = gEnvLua.tolstring(L, 2, nullptr);
    if (name) {
        int oldRef = 0;
        os_unfair_lock_lock(&gRobloxLock);
        for (auto it = gRenderStepBindings.begin(); it != gRenderStepBindings.end(); ++it) {
            if (it->name == name) {
                oldRef = it->fnRef;
                gRenderStepBindings.erase(it);
                break;
            }
        }
        os_unfair_lock_unlock(&gRobloxLock);
        if (oldRef != 0) {
            gEnvLua.unref(L, oldRef);
        }
    }
    return 0;
}

static int l_getrendersteppedlist(lua_State *L) {
    os_unfair_lock_lock(&gRobloxLock);
    std::vector<RenderStepBinding> copy = gRenderStepBindings;
    os_unfair_lock_unlock(&gRobloxLock);
    gEnvLua.createtable(L, static_cast<int>(copy.size()), 0);
    int outTbl = gEnvLua.gettop(L);
    for (size_t i = 0; i < copy.size(); i++) {
        gEnvLua.createtable(L, 0, 3);
        int entry = gEnvLua.gettop(L);
        gEnvLua.pushstring(L, copy[i].name.c_str());
        gEnvLua.setfield(L, entry, "Name");
        gEnvLua.pushinteger(L, copy[i].priority);
        gEnvLua.setfield(L, entry, "Priority");
        if (copy[i].fnRef) {
            gEnvLua.getref(L, copy[i].fnRef);
            gEnvLua.setfield(L, entry, "Function");
        }
        gEnvLua.rawseti(L, outTbl, static_cast<int>(i) + 1);
    }
    return 1;
}

static int l_noop(lua_State *L) {
    (void)L;
    return 0;
}

static int l_return_true(lua_State *L) {
    gEnvLua.pushboolean(L, 1);
    return 1;
}

static int l_return_false(lua_State *L) {
    gEnvLua.pushboolean(L, 0);
    return 1;
}

static int l_return_empty_str(lua_State *L) {
    gEnvLua.pushstring(L, "");
    return 1;
}

static int l_return_empty_table(lua_State *L) {
    gEnvLua.createtable(L, 0, 0);
    return 1;
}

static std::string sLastClipboard;
static std::vector<std::string> sTeleportQueue;

static int l_setclipboard(lua_State *L) {
    size_t len = 0;
    const char *s = gEnvLua.tolstring(L, 1, &len);
    if (s) {
        os_unfair_lock_lock(&gRobloxLock);
        sLastClipboard.assign(s, len);
        os_unfair_lock_unlock(&gRobloxLock);
        NSString *ns = [[NSString alloc] initWithBytes:s length:len encoding:NSUTF8StringEncoding];
        if (ns) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [UIPasteboard generalPasteboard].string = ns;
            });
        }
    }
    return 0;
}

static int l_getclipboard(lua_State *L) {
    std::string out;
    if ([NSThread isMainThread]) {
        NSString *s = [UIPasteboard generalPasteboard].string;
        if (s.length > 0 && s.UTF8String) out = s.UTF8String;
    } else {
        dispatch_semaphore_t sem = dispatch_semaphore_create(0);
        NSMutableArray<NSString *> *holder = [[NSMutableArray alloc] initWithCapacity:1];
        dispatch_async(dispatch_get_main_queue(), ^{
            NSString *s = [UIPasteboard generalPasteboard].string;
            if (s) [holder addObject:s];
            dispatch_semaphore_signal(sem);
        });
        if (dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC)) == 0 && holder.count > 0) {
            NSString *pb = holder[0];
            if (pb.length > 0 && pb.UTF8String) out = pb.UTF8String;
        }
    }
    if (out.empty()) {
        os_unfair_lock_lock(&gRobloxLock);
        out = sLastClipboard;
        os_unfair_lock_unlock(&gRobloxLock);
    }
    gEnvLua.pushlstring(L, out.data(), out.size());
    return 1;
}

static int l_queue_on_teleport(lua_State *L) {
    size_t len = 0;
    const char *s = gEnvLua.tolstring(L, 1, &len);
    if (!s) {
        return envRaiseError(L, "expected string");
    }
    os_unfair_lock_lock(&gRobloxLock);
    sTeleportQueue.emplace_back(s, len);
    os_unfair_lock_unlock(&gRobloxLock);
    return 0;
}

static int l_clearteleportqueue(lua_State *L) {
    (void)L;
    os_unfair_lock_lock(&gRobloxLock);
    sTeleportQueue.clear();
    os_unfair_lock_unlock(&gRobloxLock);
    return 0;
}

static int l_rconsole_log(lua_State *L) {
    size_t len = 0;
    const char *s = gEnvLua.tolstring(L, 1, &len);
    if (s && len > 0) {
        NSString *ns = [[NSString alloc] initWithBytes:s length:len encoding:NSUTF8StringEncoding];
        if (ns) [ModMenuManager appendLog:ns];
    }
    return 0;
}

static int l_getobjects(lua_State *L) {
    if (gEnvLua.type(L, 1) != AETHERIC_LUA_TSTRING) {
        return envRaiseError(L, "expected asset string");
    }
    size_t len = 0;
    const char *asset = gEnvLua.tolstring(L, 1, &len);
    if (!asset || len == 0) {
        gEnvLua.createtable(L, 0, 0);
        return 1;
    }
    static const char kGetObjSrc[] =
        "local id = ... "
        "local ok, obj = pcall(function() return game:GetService('InsertService'):LoadLocalAsset(id) end) "
        "if ok and obj then return {obj} end "
        "return {}";
    if (gEnvLua.compile_and_load(L, kGetObjSrc, sizeof(kGetObjSrc) - 1, "=getobjects") == 0) {
        gEnvLua.set_proto_caps(L, -1, &AETHERIC_FULL_CAPS);
        gEnvLua.pushlstring(L, asset, len);
        if (envSafePCall(L, 1, 1, 0) == 0 && gEnvLua.type(L, -1) == AETHERIC_LUA_TTABLE) {
            return 1;
        }
        gEnvLua.settop(L, -2);
    } else {
        gEnvLua.settop(L, -2);
    }
    gEnvLua.createtable(L, 0, 0);
    return 1;
}

static int l_isnetworkowner(lua_State *L) {
    void **instSp = extractInstanceShared(L, 1);
    if (!instSp || !instSp[0]) {
        return envRaiseError(L, "expected BasePart");
    }
    gEnvLua.pushboolean(L, 1);
    return 1;
}

static void installCClosureHook(lua_State *L, int targetIdx, lua_CFunction wrapper, const char *debugName, int *outOrigRef) {
    if (!outOrigRef || *outOrigRef != 0 || gEnvLua.type(L, targetIdx) != AETHERIC_LUA_TFUNCTION) {
        return;
    }
    int absTarget = targetIdx < 0 ? (gEnvLua.gettop(L) + targetIdx + 1) : targetIdx;
    int topBefore = gEnvLua.gettop(L);
    gEnvLua.getref(L, gGenvRef);
    gEnvLua.getfield(L, -1, "hookfunction");
    gEnvLua.remove(L, -2);
    if (gEnvLua.type(L, -1) != AETHERIC_LUA_TFUNCTION) {
        gEnvLua.settop(L, topBefore);
        return;
    }
    gEnvLua.pushvalue(L, absTarget);
    gEnvLua.pushcclosurek(L, wrapper, debugName, 0, hookForwardCont);
    if (envSafePCall(L, 2, 1, 0) == 0 && gEnvLua.type(L, -1) == AETHERIC_LUA_TFUNCTION) {
        *outOrigRef = gEnvLua.ref(L, -1);
    }
    gEnvLua.settop(L, topBefore);
}

static int safeGetFieldThunk(lua_State *L) {
    const char *k = gEnvLua.tolstring(L, 2, nullptr);
    if (!k) {
        gEnvLua.pushnil(L);
        return 1;
    }
    gEnvLua.getfield(L, 1, k);
    return 1;
}

static void safeGetField(lua_State *L, int idx, const char *key) {
    if (!L || !key || !gEnvLua.getfield || !gEnvLua.pushcclosurek || !gEnvLua.pushvalue || !gEnvLua.pushstring || !gEnvLua.settop) {
        if (L && gEnvLua.pushnil) gEnvLua.pushnil(L);
        return;
    }
    int absIdx = (idx < 0 && idx > -10000) ? (gEnvLua.gettop(L) + idx + 1) : idx;
    gEnvLua.pushcclosurek(L, safeGetFieldThunk, "aetheric_safe_getfield", 0, nullptr);
    gEnvLua.pushvalue(L, absIdx);
    gEnvLua.pushstring(L, key);
    if (envSafePCall(L, 2, 1, 0) != 0) {
        gEnvLua.settop(L, -2);
        gEnvLua.pushnil(L);
    }
}

static void installLazyLuaHooks(lua_State *L) {
    if (gLazyLuaHooksInstalled || gGenvRef == 0) {
        return;
    }
    int startTop = gEnvLua.gettop(L);

    safeGetField(L, AETHERIC_LUA_GLOBALSINDEX, "game");
    if (gEnvLua.type(L, -1) != AETHERIC_LUA_TUSERDATA) {
        gEnvLua.settop(L, startTop);
        return;
    }
    int gameIdx = gEnvLua.gettop(L);
    if (sRuntimeInstanceTag == 0 && gEnvLua.getuserdatatag) {
        int gt = gEnvLua.getuserdatatag(L, gameIdx);
        if (gt > 0) {
            sRuntimeInstanceTag = static_cast<uint32_t>(gt);
        }
    }

    void **gameSp = extractInstanceShared(L, gameIdx);
    sGameInstancePtr = (gameSp && gameSp[0]) ? gameSp[0] : nullptr;

    auto patchDirectOrHook = [&](int idx, lua_CFunction hookFn, const char *dname, lua_CFunction *outOrigC, int *outOrigRef) {
        if (gEnvLua.type(L, idx) != AETHERIC_LUA_TFUNCTION) {
            return;
        }
        auto *tv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, idx));
        uint8_t *cl = tv ? reinterpret_cast<uint8_t *>(tv->value) : nullptr;
        const auto *off = gEnvLua.offsets;
        if (cl && *reinterpret_cast<uint8_t *>(cl + off->closureIsC) &&
            *reinterpret_cast<uint8_t *>(cl + off->closureNupvalues) == 0) {
            lua_CFunction curF = *reinterpret_cast<lua_CFunction *>(cl + off->closureF);
            if (curF && curF != hookFn) {
                *outOrigC = curF;
                *reinterpret_cast<lua_CFunction *>(cl + off->closureF) = hookFn;
            }
            return;
        }
        installCClosureHook(L, idx, hookFn, dname, outOrigRef);
    };

    if (gEnvLua.getmetatable(L, gameIdx)) {
        int mtIdx = gEnvLua.gettop(L);
        safeGetField(L, mtIdx, "__index");
        patchDirectOrHook(-1, hook_onIndexLua, "index_hook", &sOrigIndexC, &sOrigIndexRef);
        gEnvLua.settop(L, mtIdx);

        safeGetField(L, mtIdx, "__newindex");
        patchDirectOrHook(-1, hook_onNewIndexLua, "newindex_hook", &sOrigNewIndexC, &sOrigNewIndexRef);
        gEnvLua.settop(L, mtIdx);

        safeGetField(L, mtIdx, "__namecall");
        if (gEnvLua.type(L, -1) == AETHERIC_LUA_TFUNCTION) {
            patchDirectOrHook(-1, hook_onNamecallLua, "namecall_hook", &sOrigNamecallC, &sOrigNamecallRef);
            if (sOrigNamecallC) {
                auto *ntv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -1));
                uint8_t *ncl = ntv ? reinterpret_cast<uint8_t *>(ntv->value) : nullptr;
                if (!gHttpForceSync && ncl && gEnvLua.offsets->closureCont) {
                    auto *cp = reinterpret_cast<lua_Continuation *>(ncl + gEnvLua.offsets->closureCont);
                    if (*cp != hookNamecallCont) {
                        sOrigNamecallCont = *cp;
                        *cp = hookNamecallCont;
                    }
                    sNamecallContOK = *cp == hookNamecallCont;
                }
            }
        } else {
            gEnvLua.settop(L, mtIdx);
            int wasRO = gEnvLua.getreadonly ? gEnvLua.getreadonly(L, mtIdx) : 0;
            if (wasRO && gEnvLua.setreadonly) {
                gEnvLua.setreadonly(L, mtIdx, 0);
            }
            gEnvLua.pushcclosurek(L, hook_onNamecallLua, "namecall_hook", 0, hookForwardCont);
            gEnvLua.rawsetfield(L, mtIdx, "__namecall");
            if (wasRO && gEnvLua.setreadonly) {
                gEnvLua.setreadonly(L, mtIdx, 1);
            }
        }
        gEnvLua.settop(L, gameIdx);
    }

    safeGetField(L, gameIdx, "Changed");
    if (gEnvLua.type(L, -1) == AETHERIC_LUA_TUSERDATA) {
        int sigIdx = gEnvLua.gettop(L);
        if (sRuntimeSignalTag == 0 && gEnvLua.getuserdatatag) {
            int st = gEnvLua.getuserdatatag(L, sigIdx);
            if (st > 0) {
                sRuntimeSignalTag = static_cast<uint32_t>(st);
            }
        }
        safeGetField(L, sigIdx, "Connect");
        patchDirectOrHook(-1, hook_luaSignalConnect, "connect_hook", &sOrigConnectC, &sOrigConnectRef);
        gEnvLua.settop(L, sigIdx);

        safeGetField(L, sigIdx, "Once");
        patchDirectOrHook(-1, hook_luaSignalOnce, "once_hook", &sOrigOnceC, &sOrigOnceRef);
        gEnvLua.settop(L, sigIdx);

        if (gEnvLua.getmetatable(L, sigIdx)) {
            int sigMtIdx = gEnvLua.gettop(L);
            safeGetField(L, sigMtIdx, "__namecall");
            if (gEnvLua.type(L, -1) == AETHERIC_LUA_TFUNCTION) {
                patchDirectOrHook(-1, hook_onSignalNamecallLua, "sig_namecall_hook", &sOrigSigNamecallC, &sOrigSigNamecallRef);
            } else {
                gEnvLua.settop(L, sigMtIdx);
                int wasRO = gEnvLua.getreadonly ? gEnvLua.getreadonly(L, sigMtIdx) : 0;
                if (wasRO && gEnvLua.setreadonly) {
                    gEnvLua.setreadonly(L, sigMtIdx, 0);
                }
                gEnvLua.pushcclosurek(L, hook_onSignalNamecallLua, "sig_namecall_hook", 0, hookForwardCont);
                gEnvLua.rawsetfield(L, sigMtIdx, "__namecall");
                if (wasRO && gEnvLua.setreadonly) {
                    gEnvLua.setreadonly(L, sigMtIdx, 1);
                }
            }
            gEnvLua.settop(L, sigIdx);
        }
    }
    gEnvLua.settop(L, gameIdx);

    gEnvLua.getfield(L, AETHERIC_LUA_GLOBALSINDEX, "require");
    if (gEnvLua.type(L, -1) == AETHERIC_LUA_TFUNCTION) {
        auto *tv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -1));
        uint8_t *cl = tv ? reinterpret_cast<uint8_t *>(tv->value) : nullptr;
        const auto *off = gEnvLua.offsets;
        if (cl && *reinterpret_cast<uint8_t *>(cl + off->closureIsC) &&
            *reinterpret_cast<uint8_t *>(cl + off->closureNupvalues) == 0) {
            lua_CFunction curF = *reinterpret_cast<lua_CFunction *>(cl + off->closureF);
            if (curF && curF != hook_requireLua) {
                sOrigRequireC = curF;
            }
        } else {
            sOrigRequireRef = gEnvLua.ref(L, -1);
        }
        gEnvLua.settop(L, -2);
        gEnvLua.getref(L, gGenvRef);
        if (gEnvLua.type(L, -1) == AETHERIC_LUA_TTABLE) {
            gEnvLua.pushcclosurek(L, hook_requireLua, "require", 0, requireCont);
            gEnvLua.setfield(L, -2, "require");
        }
        gEnvLua.settop(L, -2);
    } else {
        gEnvLua.settop(L, -2);
    }

    int ncTypeAfter = -1;
    if (gEnvLua.getmetatable(L, gameIdx)) {
        gEnvLua.getfield(L, -1, "__namecall");
        ncTypeAfter = gEnvLua.type(L, -1);
        gEnvLua.settop(L, gameIdx);
    }

    safeGetField(L, gameIdx, "Players");
    if (gEnvLua.type(L, -1) == AETHERIC_LUA_TUSERDATA) {
        safeGetField(L, -1, "LocalPlayer");
        if (gEnvLua.type(L, -1) == AETHERIC_LUA_TUSERDATA) {
            NSString *uname = nil;
            NSString *dname = nil;
            int64_t uid = 0;
            safeGetField(L, -1, "Name");
            if (gEnvLua.type(L, -1) == AETHERIC_LUA_TSTRING) {
                const char *s = gEnvLua.tolstring(L, -1, nullptr);
                if (s) uname = [NSString stringWithUTF8String:s];
            }
            gEnvLua.settop(L, -2);
            safeGetField(L, -1, "DisplayName");
            if (gEnvLua.type(L, -1) == AETHERIC_LUA_TSTRING) {
                const char *s = gEnvLua.tolstring(L, -1, nullptr);
                if (s) dname = [NSString stringWithUTF8String:s];
            }
            gEnvLua.settop(L, -2);
            safeGetField(L, -1, "UserId");
            if (gEnvLua.type(L, -1) == AETHERIC_LUA_TNUMBER) {
                uid = static_cast<int64_t>(gEnvLua.tonumberx(L, -1, nullptr));
            }
            gEnvLua.settop(L, -2);
            if (uid > 0 || uname.length > 0) {
                [AethericCrashReporter setRobloxAccount:uname displayName:dname userId:uid];
            }
        }
    }
    gEnvLua.settop(L, gameIdx);

    gEnvLua.settop(L, startTop);
    gLazyLuaHooksInstalled = true;
    [ModMenuManager appendLog:[NSString stringWithFormat:@"System: Instance hooks active (game=%p idx=%p nc=%p ncType=%d sigNc=%p conn=%p)", sGameInstancePtr, (void *)sOrigIndexC, (void *)sOrigNamecallC, ncTypeAfter, (void *)sOrigSigNamecallC, (void *)sOrigConnectC]];
}

static void renderDrawingsOnMainThread(void) {
    if (!gDrawingDirty) {
        return;
    }
    gDrawingDirty = false;
    os_unfair_lock_lock(&gRobloxLock);
    std::vector<DrawingObject> snapshot;
    snapshot.reserve(gDrawings.size());
    for (const auto &kv : gDrawings) {
        snapshot.push_back(*kv.second);
    }
    os_unfair_lock_unlock(&gRobloxLock);

    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *win = nil;
        UIWindow *fallback = nil;
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if ([scene isKindOfClass:[UIWindowScene class]]) {
                UIWindowScene *ws = (UIWindowScene *)scene;
                for (UIWindow *candidate in ws.windows) {
                    if (candidate.isHidden || candidate.windowLevel >= UIWindowLevelAlert) {
                        continue;
                    }
                    if (candidate.isKeyWindow || candidate.windowLevel == UIWindowLevelNormal) {
                        win = candidate;
                        break;
                    }
                    if (!fallback) {
                        fallback = candidate;
                    }
                }
            }
            if (win) {
                break;
            }
        }
        if (!win) {
            win = fallback;
        }
        if (!win) {
            return;
        }
        if (!gDrawingRootLayer) {
            gDrawingRootLayer = [CALayer layer];
            gDrawingRootLayer.frame = win.bounds;
            gDrawingRootLayer.zPosition = -10.0;
            [win.layer insertSublayer:gDrawingRootLayer atIndex:0];
        }
        gDrawingRootLayer.frame = win.bounds;
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        NSArray<CALayer *> *oldSub = [gDrawingRootLayer.sublayers copy];
        for (CALayer *l in oldSub) {
            [l removeFromSuperlayer];
        }
        for (const auto &d : snapshot) {
            if (!d.visible) {
                continue;
            }
            UIColor *col = [UIColor colorWithRed:d.colR green:d.colG blue:d.colB alpha:d.transparency];
            if (d.type == "Square") {
                CAShapeLayer *layer = [CAShapeLayer layer];
                layer.zPosition = d.zIndex;
                UIBezierPath *path = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(d.posX, d.posY, d.sizeX, d.sizeY) cornerRadius:d.rounding];
                layer.path = path.CGPath;
                if (d.filled) {
                    layer.fillColor = col.CGColor;
                    layer.strokeColor = nil;
                } else {
                    layer.fillColor = nil;
                    layer.strokeColor = col.CGColor;
                    layer.lineWidth = d.thickness;
                }
                [gDrawingRootLayer addSublayer:layer];
            } else if (d.type == "Circle") {
                CAShapeLayer *layer = [CAShapeLayer layer];
                layer.zPosition = d.zIndex;
                CGRect r = CGRectMake(d.posX - d.radius, d.posY - d.radius, d.radius * 2.0, d.radius * 2.0);
                layer.path = [UIBezierPath bezierPathWithOvalInRect:r].CGPath;
                if (d.filled) {
                    layer.fillColor = col.CGColor;
                    layer.strokeColor = nil;
                } else {
                    layer.fillColor = nil;
                    layer.strokeColor = col.CGColor;
                    layer.lineWidth = d.thickness;
                }
                [gDrawingRootLayer addSublayer:layer];
            } else if (d.type == "Line") {
                CAShapeLayer *layer = [CAShapeLayer layer];
                layer.zPosition = d.zIndex;
                UIBezierPath *path = [UIBezierPath bezierPath];
                [path moveToPoint:CGPointMake(d.fromX, d.fromY)];
                [path addLineToPoint:CGPointMake(d.toX, d.toY)];
                layer.path = path.CGPath;
                layer.strokeColor = col.CGColor;
                layer.lineWidth = d.thickness;
                [gDrawingRootLayer addSublayer:layer];
            } else if (d.type == "Triangle" || d.type == "Quad") {
                CAShapeLayer *layer = [CAShapeLayer layer];
                layer.zPosition = d.zIndex;
                UIBezierPath *path = [UIBezierPath bezierPath];
                [path moveToPoint:CGPointMake(d.pointAX, d.pointAY)];
                [path addLineToPoint:CGPointMake(d.pointBX, d.pointBY)];
                [path addLineToPoint:CGPointMake(d.pointCX, d.pointCY)];
                if (d.type == "Quad") {
                    [path addLineToPoint:CGPointMake(d.pointDX, d.pointDY)];
                }
                [path closePath];
                layer.path = path.CGPath;
                layer.fillColor = d.filled ? col.CGColor : nil;
                layer.strokeColor = d.filled ? nil : col.CGColor;
                layer.lineWidth = d.thickness;
                [gDrawingRootLayer addSublayer:layer];
            } else if (d.type == "Text") {
                CATextLayer *layer = [CATextLayer layer];
                layer.zPosition = d.zIndex;
                layer.string = [NSString stringWithUTF8String:d.text.c_str()] ?: @"";
                layer.fontSize = d.textSize > 0 ? d.textSize : 16.0;
                layer.foregroundColor = col.CGColor;
                layer.contentsScale = [UIScreen mainScreen].scale;
                layer.frame = CGRectMake(d.posX, d.posY, 600.0, 60.0);
                [gDrawingRootLayer addSublayer:layer];
            }
        }
        [CATransaction commit];
    });
}

static void pumpPaintSignals(lua_State *L) {
    os_unfair_lock_lock(&gRobloxLock);
    std::vector<int> sigs = gPaintSignals;
    os_unfair_lock_unlock(&gRobloxLock);
    if (sigs.empty()) {
        return;
    }
    int savedTop = gEnvLua.gettop(L);
    for (int sigRef : sigs) {
        gEnvLua.getref(L, sigRef);
        if (gEnvLua.type(L, -1) != AETHERIC_LUA_TTABLE) {
            gEnvLua.settop(L, -2);
            continue;
        }
        gEnvLua.getfield(L, -1, "_listeners");
        int listIdx = gEnvLua.gettop(L);
        if (gEnvLua.type(L, listIdx) == AETHERIC_LUA_TTABLE) {
            int n = static_cast<int>(gEnvLua.objlen(L, listIdx));
            for (int i = 1; i <= n; i++) {
                gEnvLua.rawgeti(L, listIdx, i);
                int connIdx = gEnvLua.gettop(L);
                if (gEnvLua.type(L, connIdx) == AETHERIC_LUA_TTABLE) {
                    gEnvLua.getfield(L, connIdx, "Connected");
                    bool ok = gEnvLua.toboolean(L, -1) != 0;
                    gEnvLua.settop(L, -2);
                    if (ok) {
                        gEnvLua.getfield(L, connIdx, "_fn");
                        if (gEnvLua.type(L, -1) == AETHERIC_LUA_TFUNCTION) {
                            envSafePCall(L, 0, 0, 0);
                        } else {
                            gEnvLua.settop(L, -2);
                        }
                    }
                }
                gEnvLua.settop(L, listIdx);
            }
        }
        gEnvLua.settop(L, savedTop);
    }
}

static const char *const kQueueTeleportAliases[] = {"queueonteleport", "queue_on_teleport", "syn.queue_on_teleport"};

}

void envPumpWebSocketQueue(lua_State *L);

std::vector<std::string> AethericDrainTeleportQueue(void) {
    os_unfair_lock_lock(&gRobloxLock);
    std::vector<std::string> out;
    out.swap(sTeleportQueue);
    os_unfair_lock_unlock(&gRobloxLock);
    return out;
}

void envRegisterRobloxAndDrawingLibs(lua_State *L, int envIdx) {
    gEnvLua.settop(L, envIdx);

    envRegisterFunction(L, envIdx, "cloneref", l_cloneref);
    envRegisterFunction(L, envIdx, "compareinstances", l_compareinstances);
    envRegisterFunction(L, envIdx, "getcallbackvalue", l_getcallbackvalue);
    envRegisterFunction(L, envIdx, "gethui", l_gethui);
    envRegisterFunction(L, envIdx, "getinstances", l_getinstances);
    envRegisterFunction(L, envIdx, "getnilinstances", l_getnilinstances);
    envRegisterFunction(L, envIdx, "getproperties", l_getproperties);
    envRegisterFunction(L, envIdx, "gethiddenproperties", l_gethiddenproperties);
    envRegisterFunction(L, envIdx, "isscriptable", l_isscriptable);
    envRegisterFunction(L, envIdx, "setscriptable", l_setscriptable);
    envRegisterFunction(L, envIdx, "gethiddenproperty", l_gethiddenproperty);
    envRegisterFunction(L, envIdx, "sethiddenproperty", l_sethiddenproperty);
    envRegisterFunction(L, envIdx, "firesignal", l_firesignal);
    envRegisterFunction(L, envIdx, "getconnections", l_getconnections);
    envRegisterFunction(L, envIdx, "getconnection", l_getconnection);
    envRegisterFunction(L, envIdx, "cansignalreplicate", l_cansignalreplicate);
    envRegisterFunction(L, envIdx, "getsignalarguments", l_getsignalarguments);
    envRegisterFunction(L, envIdx, "getsignalargumentsinfo", l_getsignalargumentsinfo);
    envRegisterFunction(L, envIdx, "getsignalwhitelist", l_getsignalwhitelist);
    envRegisterFunction(L, envIdx, "fireclickdetector", l_fireclickdetector);
    envRegisterFunction(L, envIdx, "fireproximityprompt", l_fireproximityprompt);
    envRegisterFunction(L, envIdx, "firetouchinterest", l_firetouchinterest);

    envRegisterFunction(L, envIdx, "getscriptbytecode", l_getscriptbytecode);
    envRegisterFunction(L, envIdx, "getscripthash", l_getscripthash);
    envRegisterFunction(L, envIdx, "getsenv", l_getsenv);
    envRegisterFunction(L, envIdx, "getscriptclosure", l_getscriptclosure);
    envRegisterFunction(L, envIdx, "getscriptfunction", l_getscriptclosure);
    envRegisterFunction(L, envIdx, "getscripts", l_getscripts);
    envRegisterFunction(L, envIdx, "getrunningscripts", l_getrunningscripts);
    envRegisterFunction(L, envIdx, "getloadedmodules", l_getloadedmodules);
    envRegisterFunction(L, envIdx, "getscriptfromthread", l_getscriptfromthread);
    envRegisterFunction(L, envIdx, "getscriptthread", l_getscriptthread);

    envRegisterFunction(L, envIdx, "getrendersteppedlist", l_getrendersteppedlist);
    envRegisterFunction(L, envIdx, "getfflag", l_getfflag);
    envRegisterFunction(L, envIdx, "getfflagtype", l_getfflagtype);
    envRegisterFunction(L, envIdx, "setfflag", l_setfflag);
    envRegisterFunction(L, envIdx, "getfpscap", l_getfpscap);
    envRegisterFunction(L, envIdx, "setfpscap", l_setfpscap);
    envRegisterFunction(L, envIdx, "getproximitypromptduration", l_getproximitypromptduration);
    envRegisterFunction(L, envIdx, "setproximitypromptduration", l_setproximitypromptduration);
    envRegisterFunction(L, envIdx, "getsimulationradius", l_getsimulationradius);
    envRegisterFunction(L, envIdx, "setsimulationradius", l_setsimulationradius);

    envEnsureSubtable(L, envIdx, "Drawing");
    int drawTbl = gEnvLua.gettop(L);
    envRegisterFunction(L, drawTbl, "new", l_drawing_new);
    envRegisterFunction(L, drawTbl, "clear", l_cleardrawcache);
    envEnsureSubtable(L, drawTbl, "Fonts");
    int fontsTbl = gEnvLua.gettop(L);
    gEnvLua.pushinteger(L, 0);
    gEnvLua.setfield(L, fontsTbl, "UI");
    gEnvLua.pushinteger(L, 1);
    gEnvLua.setfield(L, fontsTbl, "System");
    gEnvLua.pushinteger(L, 2);
    gEnvLua.setfield(L, fontsTbl, "Plex");
    gEnvLua.pushinteger(L, 3);
    gEnvLua.setfield(L, fontsTbl, "Monospace");
    gEnvLua.settop(L, envIdx);

    envRegisterFunction(L, envIdx, "getrenderproperty", l_getrenderproperty);
    envRegisterFunction(L, envIdx, "setrenderproperty", l_setrenderproperty);
    envRegisterFunction(L, envIdx, "isrenderobj", l_isrenderobj);
    envRegisterFunction(L, envIdx, "cleardrawcache", l_cleardrawcache);

    envEnsureSubtable(L, envIdx, "DrawingImmediate");
    int immTbl = gEnvLua.gettop(L);
    envRegisterFunction(L, immTbl, "GetPaint", l_drawingimmediate_getpaint);
    gEnvLua.settop(L, envIdx);

    envRegisterFunction(L, envIdx, "replicatesignal", l_noop);
    envRegisterFunction(L, envIdx, "rconsolecreate", l_noop);
    envRegisterFunction(L, envIdx, "rconsolesettitle", l_noop);
    envRegisterFunction(L, envIdx, "rconsolename", l_noop);
    envRegisterFunction(L, envIdx, "isluau", l_return_true);
    envRegisterFunction(L, envIdx, "rconsoleprint", l_rconsole_log);
    envRegisterFunction(L, envIdx, "rconsoleinfo", l_rconsole_log);
    envRegisterFunction(L, envIdx, "rconsolewarn", l_rconsole_log);
    envRegisterFunction(L, envIdx, "rconsoleerror", l_rconsole_log);
    envRegisterFunction(L, envIdx, "rconsoleclear", l_noop);
    envRegisterFunction(L, envIdx, "rconsoleinput", l_return_empty_str);
    envRegisterFunction(L, envIdx, "rconsoledestroy", l_noop);
    envRegisterFunction(L, envIdx, "isrbxactive", l_return_true);
    envRegisterFunction(L, envIdx, "consoleclear", l_noop);
    envRegisterFunction(L, envIdx, "consolecreate", l_noop);
    envRegisterFunction(L, envIdx, "consoledestroy", l_noop);
    envRegisterFunction(L, envIdx, "consoleinput", l_return_empty_str);
    envRegisterFunction(L, envIdx, "consoleprint", l_rconsole_log);
    envRegisterFunction(L, envIdx, "consolesettitle", l_noop);
    envRegisterFunction(L, envIdx, "isgameactive", l_return_true);
    envRegisterFunction(L, envIdx, "dumpstring", l_getscriptbytecode);
    envRegisterFunction(L, envIdx, "keypress", l_noop);
    envRegisterFunction(L, envIdx, "keyrelease", l_noop);
    envRegisterFunction(L, envIdx, "keytap", l_noop);
    envRegisterFunction(L, envIdx, "mouse1click", l_noop);
    envRegisterFunction(L, envIdx, "mouse1press", l_noop);
    envRegisterFunction(L, envIdx, "mouse1release", l_noop);
    envRegisterFunction(L, envIdx, "mouse2click", l_noop);
    envRegisterFunction(L, envIdx, "mouse2press", l_noop);
    envRegisterFunction(L, envIdx, "mouse2release", l_noop);
    envRegisterFunction(L, envIdx, "mousemoveabs", l_noop);
    envRegisterFunction(L, envIdx, "mousemoverel", l_noop);
    envRegisterFunction(L, envIdx, "mousescroll", l_noop);
    envRegisterFunction(L, envIdx, "setstackhidden", l_noop);
    envRegisterFunction(L, envIdx, "clearteleportqueue", l_clearteleportqueue);
    envRegisterFunction(L, envIdx, "decompile", l_return_empty_str);
    envRegisterFunction(L, envIdx, "getobjects", l_getobjects);
    envRegisterFunction(L, envIdx, "messagebox", l_noop);
    envRegisterAliases(L, kQueueTeleportAliases, 3, l_queue_on_teleport);
    envRegisterFunction(L, envIdx, "setclipboard", l_setclipboard);
    envRegisterFunction(L, envIdx, "toclipboard", l_setclipboard);
    envRegisterFunction(L, envIdx, "setrbxclipboard", l_setclipboard);
    envRegisterFunction(L, envIdx, "getclipboard", l_getclipboard);
    envRegisterFunction(L, envIdx, "fromclipboard", l_getclipboard);
    envRegisterFunction(L, envIdx, "getrbxclipboard", l_getclipboard);
    envRegisterFunction(L, envIdx, "getbspval", l_return_empty_str);
    envRegisterFunction(L, envIdx, "getpcd", l_return_empty_str);
    envRegisterFunction(L, envIdx, "isnetworkowner", l_isnetworkowner);

    envEnsureSubtable(L, envIdx, "cache");
    int cacheTbl = gEnvLua.gettop(L);
    envRegisterFunction(L, cacheTbl, "invalidate", l_cache_invalidate);
    envRegisterFunction(L, cacheTbl, "iscached", l_cache_iscached);
    envRegisterFunction(L, cacheTbl, "replace", l_cache_replace);

    gEnvLua.settop(L, envIdx);
}

void envEnsureLazyLuaHooks(lua_State *L) {
    installLazyLuaHooks(L);
}

static bool gRobloxLogConnected = false;
static int gRobloxLogWarmupFrames = 0;
static bool gAntiAfkConnected = false;
static int gAntiAfkPulseFrames = 0;
static void *sMsgTypeInfoPtr = nullptr;
static void *sMsgTypeWarnPtr = nullptr;
static void *sMsgTypeErrPtr = nullptr;

static const char *robloxLogTagForType(lua_State *L, int typeIdx) {
    if (gEnvLua.gettop(L) < typeIdx) {
        return "Output";
    }
    int t = gEnvLua.type(L, typeIdx);
    if (t == AETHERIC_LUA_TUSERDATA) {
        auto *tv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, typeIdx));
        void *ptr = tv ? reinterpret_cast<void *>(tv->value) : nullptr;
        if (ptr) {
            if (ptr == sMsgTypeErrPtr) return "Error";
            if (ptr == sMsgTypeWarnPtr) return "Warn";
            if (ptr == sMsgTypeInfoPtr) return "Info";
        }
        return "Output";
    }
    int val = -1;
    if (t == AETHERIC_LUA_TNUMBER) {
        val = gEnvLua.tointegerx(L, typeIdx, nullptr);
    }
    switch (val) {
        case 1: return "Info";
        case 2: return "Warn";
        case 3: return "Error";
        default: return "Output";
    }
}

static bool isRobloxEngineAssetNoise(const std::string &line) {
    if (line.find("PBR textures may not be visible") != std::string::npos) return true;
    if (line.find("Failed to load ") != std::string::npos &&
        (line.find("SurfaceAppearance") != std::string::npos || line.find("Workspace.") != std::string::npos ||
         line.find("rbxassetid://") != std::string::npos)) {
        return true;
    }
    if (line.find("Image failed to load") != std::string::npos) return true;
    return false;
}

static void recordRobloxLogEntry(lua_State *L, int msgIdx, int typeIdx) {
    size_t len = 0;
    const char *msg = gEnvLua.tolstring(L, msgIdx, &len);
    if (!msg) {
        return;
    }
    const char *tag = robloxLogTagForType(L, typeIdx);
    std::string rawLine(msg, len);
    NSString *nsMsg = [[NSString alloc] initWithBytes:msg length:len encoding:NSUTF8StringEncoding];
    if (nsMsg) {
        [ModMenuManager appendRobloxLog:[NSString stringWithFormat:@"[%s] %@", tag, nsMsg]];
        static int sMirrored = 0;
        if (sMirrored < 60 && (strcmp(tag, "Error") == 0 || strcmp(tag, "Warn") == 0) && !isRobloxEngineAssetNoise(rawLine)) {
            sMirrored++;
            [ModMenuManager appendLog:[NSString stringWithFormat:@"Roblox: [%s] %@", tag, nsMsg.length > 300 ? [nsMsg substringToIndex:300] : nsMsg]];
        }
        if (strcmp(tag, "Error") == 0 && [nsMsg hasPrefix:@"Aetheric:"]) {
            [AethericCrashReporter reportExecError:@"runtime" message:nsMsg];
        }
    }
}

static int robloxLogListener(lua_State *L) {
    if (gEnvLua.gettop(L) >= 1 && gEnvLua.type(L, 1) == AETHERIC_LUA_TSTRING) {
        recordRobloxLogEntry(L, 1, 2);
    }
    return 0;
}

static void ensureRobloxLogCapture(lua_State *L) {
    if (gRobloxLogConnected || !L || !gEnvLua.offsets) {
        return;
    }
    if (gRobloxLogWarmupFrames < 30) {
        gRobloxLogWarmupFrames++;
        return;
    }
    int savedTop = gEnvLua.gettop(L);
    lua_State *co = gEnvLua.newthread(L);
    if (!co) {
        gEnvLua.settop(L, savedTop);
        return;
    }
    const auto *off = gEnvLua.offsets;
    if (gEnvLua.set_identity) {
        gEnvLua.set_identity(co, 8);
    }
    uint8_t *extra = reinterpret_cast<uint8_t *>(gEnvLua.getthreaddata ? gEnvLua.getthreaddata(co) : nullptr);
    if (extra) {
        *reinterpret_cast<uint32_t *>(extra + off->extraIdentity) = 8;
        *reinterpret_cast<uint64_t *>(extra + off->extraCapabilities) = AETHERIC_FULL_CAPS;
        *reinterpret_cast<void **>(extra + off->extraScript) = nullptr;
        *reinterpret_cast<void **>(extra + off->extraScript + 8) = nullptr;
    }

    safeGetField(co, AETHERIC_LUA_GLOBALSINDEX, "Enum");
    if (gEnvLua.type(co, -1) == AETHERIC_LUA_TTABLE || gEnvLua.type(co, -1) == AETHERIC_LUA_TUSERDATA) {
        safeGetField(co, -1, "MessageType");
        if (gEnvLua.type(co, -1) == AETHERIC_LUA_TTABLE || gEnvLua.type(co, -1) == AETHERIC_LUA_TUSERDATA) {
            int mtEnumIdx = gEnvLua.gettop(co);
            auto captureEnumPtr = [&](const char *fieldName, void **outPtr) {
                safeGetField(co, mtEnumIdx, fieldName);
                if (gEnvLua.type(co, -1) == AETHERIC_LUA_TUSERDATA) {
                    auto *tv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(co, -1));
                    if (tv) {
                        *outPtr = reinterpret_cast<void *>(tv->value);
                    }
                }
                gEnvLua.settop(co, mtEnumIdx);
            };
            captureEnumPtr("MessageInfo", &sMsgTypeInfoPtr);
            captureEnumPtr("MessageWarning", &sMsgTypeWarnPtr);
            captureEnumPtr("MessageError", &sMsgTypeErrPtr);
        }
    }
    gEnvLua.settop(co, 0);

    safeGetField(co, AETHERIC_LUA_GLOBALSINDEX, "game");
    if (gEnvLua.type(co, -1) != AETHERIC_LUA_TUSERDATA) {
        gEnvLua.settop(co, 0);
        gEnvLua.settop(L, savedTop);
        return;
    }
    int gameIdx = gEnvLua.gettop(co);
    safeGetField(co, gameIdx, "GetService");
    if (gEnvLua.type(co, -1) != AETHERIC_LUA_TFUNCTION) {
        gEnvLua.settop(co, 0);
        gEnvLua.settop(L, savedTop);
        return;
    }
    gEnvLua.pushvalue(co, gameIdx);
    gEnvLua.pushstring(co, "LogService");
    if (envSafePCall(co, 2, 1, 0) != 0 || gEnvLua.type(co, -1) != AETHERIC_LUA_TUSERDATA) {
        gEnvLua.settop(co, 0);
        gEnvLua.settop(L, savedTop);
        return;
    }
    int lsIdx = gEnvLua.gettop(co);

    safeGetField(co, lsIdx, "MessageOut");
    if (gEnvLua.type(co, -1) == AETHERIC_LUA_TUSERDATA) {
        int sigIdx = gEnvLua.gettop(co);
        safeGetField(co, sigIdx, "Connect");
        if (gEnvLua.type(co, -1) == AETHERIC_LUA_TFUNCTION) {
            gEnvLua.pushvalue(co, sigIdx);
            gEnvLua.pushcclosurek(co, robloxLogListener, "aetheric_rbx_log", 0, nullptr);
            if (envSafePCall(co, 2, 1, 0) == 0) {
                gRobloxLogConnected = true;
            }
        }
    }

    gEnvLua.settop(co, 0);
    gEnvLua.settop(L, savedTop);
}

static bool isAntiAfkEnabled(void) {
    return false;
    NSDictionary *dict = [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"aetheric-menu-settings"];
    if (!dict || dict[@"antiAfk"] == nil) {
        return YES;
    }
    return [dict[@"antiAfk"] boolValue];
}

static void pulseVirtualUser(lua_State *L) {
    if (!L || !gEnvLua.offsets || !gEnvLua.newthread || !gEnvLua.getfield || !gEnvLua.pushstring ||
        !gEnvLua.pushvalue || !gEnvLua.settop || !gEnvLua.gettop || !gEnvLua.type) {
        return;
    }
    const auto *off = gEnvLua.offsets;
    int savedTop = gEnvLua.gettop(L);
    lua_State *co = gEnvLua.newthread(L);
    if (!co) {
        gEnvLua.settop(L, savedTop);
        return;
    }
    if (gEnvLua.set_identity) {
        gEnvLua.set_identity(co, 8);
    }
    if (gEnvLua.getthreaddata) {
        uint8_t *extra = reinterpret_cast<uint8_t *>(gEnvLua.getthreaddata(co));
        if (extra) {
            *reinterpret_cast<uint32_t *>(extra + off->extraIdentity) = 8;
            *reinterpret_cast<uint64_t *>(extra + off->extraCapabilities) = AETHERIC_FULL_CAPS;
            *reinterpret_cast<void **>(extra + off->extraScript) = nullptr;
            *reinterpret_cast<void **>(extra + off->extraScript + 8) = nullptr;
        }
    }
    safeGetField(co, AETHERIC_LUA_GLOBALSINDEX, "game");
    if (gEnvLua.type(co, -1) != AETHERIC_LUA_TUSERDATA) {
        gEnvLua.settop(co, 0);
        gEnvLua.settop(L, savedTop);
        return;
    }
    int gameIdx = gEnvLua.gettop(co);
    safeGetField(co, gameIdx, "GetService");
    if (gEnvLua.type(co, -1) != AETHERIC_LUA_TFUNCTION) {
        gEnvLua.settop(co, 0);
        gEnvLua.settop(L, savedTop);
        return;
    }
    gEnvLua.pushvalue(co, gameIdx);
    gEnvLua.pushstring(co, "VirtualUser");
    if (envSafePCall(co, 2, 1, 0) == 0 && gEnvLua.type(co, -1) == AETHERIC_LUA_TUSERDATA) {
        int vuIdx = gEnvLua.gettop(co);
        safeGetField(co, vuIdx, "CaptureController");
        if (gEnvLua.type(co, -1) == AETHERIC_LUA_TFUNCTION) {
            gEnvLua.pushvalue(co, vuIdx);
            envSafePCall(co, 1, 0, 0);
        }

        safeGetField(co, AETHERIC_LUA_GLOBALSINDEX, "Vector2");
        if (gEnvLua.type(co, -1) == AETHERIC_LUA_TTABLE) {
            safeGetField(co, -1, "new");
            if (gEnvLua.type(co, -1) == AETHERIC_LUA_TFUNCTION && envSafePCall(co, 0, 1, 0) == 0) {
                int vecIdx = gEnvLua.gettop(co);
                safeGetField(co, vuIdx, "ClickButton2");
                if (gEnvLua.type(co, -1) == AETHERIC_LUA_TFUNCTION) {
                    gEnvLua.pushvalue(co, vuIdx);
                    gEnvLua.pushvalue(co, vecIdx);
                    envSafePCall(co, 2, 0, 0);
                }
            }
        }
    }
    gEnvLua.settop(co, 0);
    gEnvLua.settop(L, savedTop);
}

static int antiAfkIdledListener(lua_State *L) {
    if (isAntiAfkEnabled()) {
        pulseVirtualUser(L);
    }
    return 0;
}

static void ensureAntiAfk(lua_State *L) {
    if (!L || !isAntiAfkEnabled()) {
        return;
    }
    if (gAntiAfkConnected) {
        gAntiAfkPulseFrames++;
        if (gAntiAfkPulseFrames >= 5400) {
            gAntiAfkPulseFrames = 0;
            pulseVirtualUser(L);
        }
        return;
    }
    if (gRobloxLogWarmupFrames < 60) {
        return;
    }
    if (!gEnvLua.newthread || !gEnvLua.gettop || !gEnvLua.settop || !gEnvLua.getfield ||
        !gEnvLua.pushvalue || !gEnvLua.pushstring || !gEnvLua.pushcclosurek || !gEnvLua.type) {
        return;
    }
    const auto *off = gEnvLua.offsets;
    int savedTop = gEnvLua.gettop(L);
    lua_State *co = gEnvLua.newthread(L);
    if (!co) {
        gEnvLua.settop(L, savedTop);
        return;
    }
    if (gEnvLua.set_identity) {
        gEnvLua.set_identity(co, 8);
    }
    if (gEnvLua.getthreaddata) {
        uint8_t *extra = reinterpret_cast<uint8_t *>(gEnvLua.getthreaddata(co));
        if (extra) {
            *reinterpret_cast<uint32_t *>(extra + off->extraIdentity) = 8;
            *reinterpret_cast<uint64_t *>(extra + off->extraCapabilities) = AETHERIC_FULL_CAPS;
            *reinterpret_cast<void **>(extra + off->extraScript) = nullptr;
            *reinterpret_cast<void **>(extra + off->extraScript + 8) = nullptr;
        }
    }
    safeGetField(co, AETHERIC_LUA_GLOBALSINDEX, "game");
    if (gEnvLua.type(co, -1) != AETHERIC_LUA_TUSERDATA) {
        gEnvLua.settop(co, 0);
        gEnvLua.settop(L, savedTop);
        return;
    }
    int gameIdx = gEnvLua.gettop(co);
    safeGetField(co, gameIdx, "GetService");
    if (gEnvLua.type(co, -1) != AETHERIC_LUA_TFUNCTION) {
        gEnvLua.settop(co, 0);
        gEnvLua.settop(L, savedTop);
        return;
    }
    gEnvLua.pushvalue(co, gameIdx);
    gEnvLua.pushstring(co, "Players");
    if (envSafePCall(co, 2, 1, 0) != 0 || gEnvLua.type(co, -1) != AETHERIC_LUA_TUSERDATA) {
        gEnvLua.settop(co, 0);
        gEnvLua.settop(L, savedTop);
        return;
    }
    safeGetField(co, -1, "LocalPlayer");
    if (gEnvLua.type(co, -1) != AETHERIC_LUA_TUSERDATA) {
        gEnvLua.settop(co, 0);
        gEnvLua.settop(L, savedTop);
        return;
    }
    safeGetField(co, -1, "Idled");
    if (gEnvLua.type(co, -1) == AETHERIC_LUA_TUSERDATA) {
        int sigIdx = gEnvLua.gettop(co);
        safeGetField(co, sigIdx, "Connect");
        if (gEnvLua.type(co, -1) == AETHERIC_LUA_TFUNCTION) {
            gEnvLua.pushvalue(co, sigIdx);
            gEnvLua.pushcclosurek(co, antiAfkIdledListener, "aetheric_anti_afk", 0, nullptr);
            if (envSafePCall(co, 2, 1, 0) == 0) {
                gAntiAfkConnected = true;
            }
        }
    }
    (void)off;
    gEnvLua.settop(co, 0);
    gEnvLua.settop(L, savedTop);
}

void envClearNamecallHttpYield(lua_State *L) {
    os_unfair_lock_lock(&gRobloxLock);
    gNamecallHttpYields.erase(L);
    os_unfair_lock_unlock(&gRobloxLock);
}

void envPumpNetworkingAndDrawingFrame(lua_State *L) {
    ensureRobloxLogCapture(L);
    ensureAntiAfk(L);
    envPumpWebSocketQueue(L);
    pumpPaintSignals(L);
    renderDrawingsOnMainThread();
}

void envResetRobloxAndDrawingState(void) {
    os_unfair_lock_lock(&gRobloxLock);
    gNamecallHttpYields.clear();
    os_unfair_lock_unlock(&gRobloxLock);
    gRobloxLogConnected = false;
    gRobloxLogWarmupFrames = 0;
    gAntiAfkConnected = false;
    gAntiAfkPulseFrames = 0;
    sMsgTypeInfoPtr = nullptr;
    sMsgTypeWarnPtr = nullptr;
    sMsgTypeErrPtr = nullptr;
    gLazyLuaHooksInstalled = false;
    sOrigRequireRef = 0;
    sOrigNewIndexRef = 0;
    sOrigIndexRef = 0;
    sOrigNamecallRef = 0;
    sOrigConnectRef = 0;
    sOrigOnceRef = 0;
    sOrigSigNamecallRef = 0;
    sOrigBindRef = 0;
    sOrigUnbindRef = 0;
    sGameInstancePtr = nullptr;
    sHttpServicePtr = nullptr;
    sRuntimeInstanceTag = 0;
    sRuntimeSignalTag = 0;
    os_unfair_lock_lock(&gRobloxLock);
    sRequireSavedIdentities.clear();
    gCallbackMap.clear();
    for (TrackedConnection *tc : gConnections) {
        delete tc;
    }
    gConnections.clear();
    gConnById.clear();
    gScriptBytecodeCache.clear();
    gScriptSourceOverrides.clear();
    gScriptableOverrides.clear();
    gDescClassKindCache.clear();
    gConnIdentities.clear();
    gHiddenPropTableRef = 0;
    gLoadedModulesSet.clear();
    gInvalidatedInstances.clear();
    gRenderStepBindings.clear();
    gPaintSignals.clear();
    for (auto &kv : gDrawings) {
        delete kv.second;
    }
    gDrawings.clear();
    os_unfair_lock_unlock(&gRobloxLock);
}

void AethericSetFpsCap(int32_t fps) {
    gCustomFpsCap.store(fps, std::memory_order_relaxed);
    const auto *off = gEnvLua.offsets;
    if (off && off->taskSchedulerTargetFpsPtr) {
        *reinterpret_cast<int32_t *>(envAtRva(off->taskSchedulerTargetFpsPtr)) = fps;
    }
}

int32_t AethericGetFpsCap(void) {
    return gCustomFpsCap.load(std::memory_order_relaxed);
}
