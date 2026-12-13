#pragma once

#include <stdint.h>
#include <string.h>

namespace AethericOffsets {

struct VersionOffsets {
    const char *shortVersion;
    uintptr_t whsjVtable;
    uintptr_t whsjScriptContext;
    uint32_t whsjStepSlot;
    uintptr_t luaPushValue;
    uintptr_t luaSetField;
    uintptr_t luaSetTop;
    uintptr_t luaPushCClosureK;
    uintptr_t luaPushString;
    uintptr_t luaPushInteger;
    uintptr_t luaPushBoolean;
    uintptr_t luaXMove;
    uintptr_t dbGetInfo;
    uintptr_t taskSpawnRef;
    uint32_t luaStateCi;
    uint32_t luaStateGlobal;
    uint32_t luaStateBase;
    uint32_t luaStateTop;
};

static constexpr VersionOffsets kOffsets2749 = {
    "2.749.1427",
    0x64C59C0,
    0x1B0,
    9,
    0x22256EC,
    0x22257C8,
    0x2226330,
    0x2226908,
    0x2227570,
    0x222DD6C,
    0x230EF3C,
    0x23AAF88,
    0x40A75F0,
    0x23AAE70,
    0x38,
    0x48,
    0x58,
    0x60,
};

inline const VersionOffsets *findOffsetsForVersion(const char *shortVersion) {
    if (shortVersion && strncmp(shortVersion, "2.749.", 6) == 0) {
        return &kOffsets2749;
    }
    return &kOffsets2749;
}

}
