#pragma once
#include <stddef.h>
#include <stdint.h>
#include <string.h>

namespace AethericOffsets {

struct VersionOffsets {
    const char *shortVersion;
    uintptr_t taskSchedulerPtr;
    uintptr_t taskSchedulerMutex;
    uintptr_t taskSchedulerJobs;
    uintptr_t mutexLock;
    uintptr_t mutexUnlock;
    uintptr_t whsjVtable;
    uintptr_t whsjScriptContext;
    uintptr_t whsjIsNonLuaApp;
    size_t whsjStepSlot;
    uintptr_t scriptContextState0;
    uintptr_t scriptContextStride;
    uintptr_t scriptContextParent;
    uintptr_t scriptContextOwner;
    uintptr_t scriptContextThreadMap;
    uintptr_t dataModelType;
    uintptr_t dataModelSubType;
    uintptr_t dataModelInstanceOffset;
    uintptr_t scriptWeakThreadRef;
    bool stateUsesXor;
    uintptr_t getSingleSurfaceApp;
    uintptr_t singleSurfaceIsInGame;
    uintptr_t scriptContextRunScript;
    uintptr_t luauLoad;
    uintptr_t opcodeTable;
    uintptr_t setProtoCapabilities;
    uintptr_t spawnCFunction;
    uintptr_t sandboxThread;
    uintptr_t taskSpawn;
    uintptr_t luaMVisitGco;
    uintptr_t luaSNewLstr;
    uintptr_t luaFNewLclosure;
    uintptr_t luaFNewCclosure;
    uintptr_t luaFCopyProto;
    uintptr_t luaAToObject;
    uintptr_t luaXPush;
    uintptr_t luaXMove;
    uintptr_t luaNewThread;
    uintptr_t luaGetTop;
    uintptr_t luaSetTop;
    uintptr_t luaRemove;
    uintptr_t luaInsert;
    uintptr_t luaReplace;
    uintptr_t luaPushValue;
    uintptr_t luaType;
    uintptr_t luaTypename;
    uintptr_t luaIsCFunction;
    uintptr_t luaIsLFunction;
    uintptr_t luaIsNumber;
    uintptr_t luaIsString;
    uintptr_t luaIsUserdata;
    uintptr_t luaToNumberX;
    uintptr_t luaToIntegerX;
    uintptr_t luaToBoolean;
    uintptr_t luaToLString;
    uintptr_t luaObjLen;
    uintptr_t luaToCFunction;
    uintptr_t luaToUserdata;
    uintptr_t luaToUserdataTagged;
    uintptr_t luaPushNil;
    uintptr_t luaPushNumber;
    uintptr_t luaPushInteger;
    uintptr_t luaPushLString;
    uintptr_t luaPushString;
    uintptr_t luaPushVFString;
    uintptr_t luaPushCClosureK;
    uintptr_t luaPushBoolean;
    uintptr_t luaPushLightUserdata;
    uintptr_t luaPushThread;
    uintptr_t luaGetTable;
    uintptr_t luaGetField;
    uintptr_t luaRawGetField;
    uintptr_t luaRawGet;
    uintptr_t luaRawGetI;
    uintptr_t luaCreateTable;
    uintptr_t luaSetReadOnly;
    uintptr_t luaGetReadOnly;
    uintptr_t luaSetSafeEnv;
    uintptr_t luaGetMetatable;
    uintptr_t luaGetFenv;
    uintptr_t luaSetTable;
    uintptr_t luaSetField;
    uintptr_t luaRawSetField;
    uintptr_t luaRawSet;
    uintptr_t luaRawSetI;
    uintptr_t luaRawSetPTagged;
    uintptr_t luaSetMetatable;
    uintptr_t luaSetFenv;
    uintptr_t luaCall;
    uintptr_t luaPCall;
    uintptr_t luaDCall;
    uintptr_t luaDCallYield;
    uintptr_t luaDPcall;
    uintptr_t luaFCall;
    uintptr_t luaFNewProto;
    uintptr_t luaMNew;
    uintptr_t luaGetThreadData;
    uintptr_t luaHNew;
    uintptr_t luaSetThreadData;
    uintptr_t luaNext;
    uintptr_t luaNewUserdataTaggedMetatable;
    uintptr_t luaGetUpvalue;
    uintptr_t luaSetUpvalue;
    uintptr_t luaRef;
    uintptr_t luaUnref;
    uintptr_t luaGetRef;
    uintptr_t luaGetUserdataTag;
    uintptr_t luaCloneFunction;
    uintptr_t luaNamecallAtom;
    uintptr_t luaGetInfo;
    uintptr_t luaGetLocal;
    uintptr_t instanceTagPtr;
    uintptr_t luaSignalTagPtr;
    uintptr_t taskSchedulerTargetFpsPtr;
    uintptr_t taskSchedulerGetMaxFps;
    uintptr_t flogRegistryPtr;
    uintptr_t flogLookupBool;
    uintptr_t flogLookupInt;
    uintptr_t luaSerializerDeserialize;
    uintptr_t luaSerializerDecompress;
    uintptr_t robloxDelete;
    uintptr_t protectedStringGet;
    uintptr_t contentIdResolvePath;
    uintptr_t toInstance;
    uintptr_t pushInstance;
    uintptr_t toLuaSignal;
    uintptr_t luaSignalConnect;
    uintptr_t luaSignalOnce;
    uintptr_t luaSignalWait;
    uintptr_t luaBridgeIndex;
    uintptr_t luaBridgeNewIndex;
    uintptr_t instanceOnIndex;
    uintptr_t instanceOnNewIndex;
    uintptr_t getInstancePropsMap;
    uintptr_t findPropertyDescriptor;
    uint32_t instanceDescriptorOffset;
    uint32_t instanceReflectionOffset;
    uint32_t instanceChildrenOffset;
    uint32_t propEntryKindOffset;
    uint32_t propEntrySlotOffset;
    uint32_t propEntryFlagsOffset;
    uint32_t luaStateStatus;
    uint32_t luaStateBaseCi;
    uint32_t luaStateNamecall;
    uint32_t luaStateUserdata;
    uint32_t luaStateGt;
    uint32_t luaStateCi;
    uint32_t luaStateGlobal;
    uint32_t luaStateStack;
    uint32_t luaStateBase;
    uint32_t luaStateTop;
    uint32_t callInfoFunc;
    uint32_t callInfoStride;
    uint32_t closureStacksize;
    uint32_t closureNupvalues;
    uint32_t closureIsC;
    uint32_t closureEnv;
    uint32_t closureDebugname;
    uint32_t closureCont;
    uint32_t closureF;
    uint32_t closureCUpvals;
    uint32_t closureP;
    uint32_t closureLUprefs;
    uint32_t protoP;
    uint32_t protoSource;
    uint32_t protoCodeEntry;
    uint32_t protoCaps;
    uint32_t protoDebugname;
    uint32_t protoLocvars;
    uint32_t protoUpvalues;
    uint32_t protoK;
    uint32_t protoCode;
    uint32_t protoLineinfo;
    uint32_t protoLinegaplog2;
    uint32_t protoLinedefined;
    uint32_t protoSizeCode;
    uint32_t protoSizeP;
    uint32_t protoSizeK;
    uint32_t protoSizeUpvalues;
    uint32_t protoNumparams;
    uint32_t protoIsVararg;
    uint32_t protoNups;
    uint32_t tableLsizenode;
    uint32_t tableReadonly;
    uint32_t tableSafeenv;
    uint32_t tableSizearray;
    uint32_t tableMetatable;
    uint32_t tableArray;
    uint32_t tableNode;
    uint32_t udataMetatable;
    uint32_t upvalV;
    uint32_t upvalValue;
    uint32_t tstringData;
    uint32_t extraShared;
    uint32_t extraIdentity;
    uint32_t extraCapabilities;
    uint32_t extraScript;
    uint32_t globalRegistry;
    uint32_t protoFlags;
    uint32_t protoAbslineinfo;
    uint32_t protoSizeLineinfo;
    uint32_t protoMaxstacksize;
    uint32_t luaStateActivememcat;
    uint32_t globalGcThreshold;
    uint32_t globalGcStopped;
    uintptr_t luaError;
};

static constexpr VersionOffsets kOffsets2749 = {
    "2.749.1427",
    0,
    0,
    0,
    0,
    0,
    0x64C69C0,
    0x1B0,
    0x180,
    9,
    0xBD8,
    0,
    0x60,
    0,
    0,
    0,
    0,
    0x1F0,
    0,
    false,
    0,
    0,
    0,
    0x30DD460,
    0,
    0,
    0x23ABBF8,
    0x23050D4,
    0x23ABBF8,
    0,
    0x2225F0C,
    0x2308A90,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    0x2227330,
    0x2227528,
    0x30D9688,
    0x23053F4,
    0x22266EC,
    0x22272C8,
    0x2227E80,
    0x30D8AB0,
    0x30D9DFC,
    0,
    0,
    0x30D8B28,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    0x2228CC4,
    0x22287A8,
    0,
    0x2227154,
    0x2228570,
    0x30D8E54,
    0x2227908,
    0,
    0,
    0,
    0x2227220,
    0x30D979C,
    0,
    0,
    0x230A3D8,
    0x22273D4,
    0,
    0,
    0x2227F88,
    0,
    0,
    0x22267C8,
    0x22274A0,
    0,
    0,
    0,
    0,
    0x22282F0,
    0x30D8FFC,
    0,
    0,
    0x23258CC,
    0,
    0x2225658,
    0,
    0x2308574,
    0x222587C,
    0x1F688E4,
    0x222595C,
    0,
    0x30D94F0,
    0,
    0,
    0,
    0x2230E70,
    0,
    0x30D9D50,
    0,
    0,
    0,
    0x230D9E4,
    0,
    0x696DB80,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    0x3,
    0x70,
    0x80,
    0x10,
    0x78,
    0x38,
    0x48,
    0x50,
    0x58,
    0x60,
    0x8,
    0x30,
    0x4,
    0x6,
    0x3,
    0x10,
    0x28,
    0x20,
    0x18,
    0x20,
    0x18,
    0x20,
    0x58,
    0x8,
    0,
    0x18,
    0x88,
    0,
    0x68,
    0x10,
    0x60,
    0x70,
    0x1,
    0x98,
    0x68,
    0x78,
    0x48,
    0xC8,
    0x2,
    0x3,
    0x5,
    0x7,
    0x4,
    0x6,
    0x8,
    0x10,
    0x20,
    0x18,
    0x8,
    0x8,
    0x10,
    0x18,
    0x18,
    0x40,
    0x38,
    0x78,
    0x618,
    0x7,
    0x70,
    0xAC,
    0x3,
    0x4,
    0x0,
    0x45,
    0,
};

static constexpr VersionOffsets kOffsets2751 = {
    "2.751.1608",
    0x7242BA0,
    0,
    0,
    0,
    0,
    0x681BC50,
    0x1B0,
    0x180,
    9,
    0x3E8,
    0x320,
    0x60,
    0,
    0,
    0x550,
    0x554,
    0x1F0,
    0x140,
    true,
    0,
    0,
    0x238C564,
    0x2391680,
    0x83D340,
    0x2392F48,
    0x238F908,
    0,
    0x242FDBC,
    0x320C3E8,
    0x22B7348,
    0x2392C8C,
    0x22B8EBC,
    0x320E30C,
    0x22B92C4,
    0,
    0x2430150,
    0x238F060,
    0x2397D08,
    0x22B8764,
    0x22B8964,
    0x242E204,
    0x238F790,
    0x22B7B10,
    0x22B86F8,
    0x320A17C,
    0x320A1A0,
    0x239AF88,
    0x2396934,
    0,
    0x320A21C,
    0x23F4304,
    0x23969E4,
    0x2397F60,
    0x2396AE4,
    0x23FA558,
    0,
    0x23FA238,
    0x239B350,
    0x22BA124,
    0x22B9C08,
    0x22C01CC,
    0x22B8580,
    0x22B99D0,
    0,
    0x22B8D4C,
    0x239900C,
    0x22BFAC8,
    0x22C222C,
    0x239102C,
    0x22B89F8,
    0x239B11C,
    0x22B864C,
    0x23936E4,
    0x22B880C,
    0x22B93D0,
    0x23F3608,
    0x2390560,
    0x22B984C,
    0x239B004,
    0x22B88D8,
    0x22B7BF0,
    0x320A608,
    0x22BFB50,
    0x2409024,
    0x22C1A64,
    0x22B9748,
    0x320A710,
    0x242E2BC,
    0x23F8968,
    0x23AEB30,
    0x23AEB38,
    0x2392938,
    0x320A844,
    0x2392704,
    0x22B6CB0,
    0x2000258,
    0x22B6D90,
    0x22B7668,
    0x320AC0C,
    0x22BFDE0,
    0x320AEC0,
    0x320B090,
    0x22C22C8,
    0x24A852C,
    0,
    0x320A4F0,
    0x23F7A54,
    0,
    0x320CC24,
    0x320CD28,
    0x6D3CA20,
    0x6D3B340,
    0,
    0,
    0x7242BA0,
    0,
    0,
    0,
    0x42ED640,
    0x1C47984,
    0,
    0,
    0x23F5EF4,
    0x22C1598,
    0x23FF3E8,
    0x23FF14C,
    0,
    0x42E5550,
    0,
    0,
    0,
    0,
    0,
    0x2397798,
    0x18,
    0x1E0,
    0x70,
    0x8,
    0,
    0x38,
    0x3,
    0x80,
    0x68,
    0x10,
    0x70,
    0x40,
    0x20,
    0x38,
    0x30,
    0x18,
    0x8,
    0x30,
    0x3,
    0x6,
    0x5,
    0x10,
    0x18,
    0x20,
    0x28,
    0x30,
    0x18,
    0x20,
    0x18,
    0x68,
    0x58,
    0x70,
    0x40,
    0x78,
    0x88,
    0x48,
    0x50,
    0x20,
    0xBC,
    0xA0,
    0xB0,
    0xB4,
    0xA4,
    0xB8,
    0x7,
    0x3,
    0x5,
    0x4,
    0x6,
    0x3,
    0x8,
    0x10,
    0x28,
    0x20,
    0x8,
    0x8,
    0x10,
    0x18,
    0x28,
    0x58,
    0x80,
    0x90,
    0x620,
    0x6,
    0x30,
    0xA8,
    0x4,
    0x4,
    0x0,
    0x10,
    0x320A0E8,
};

static constexpr VersionOffsets kOffsets2750 = {
    "2.750.2046",
    0,
    0,
    0,
    0,
    0,
    0x66ADA58,
    0x1B0,
    0x180,
    9,
    0x470,
    0x320,
    0x60,
    0,
    0,
    0x550,
    0x554,
    0x1F0,
    0x28,
    false,
    0,
    0,
    0,
    0x2356308,
    0x82ADA8,
    0x2358A80,
    0x23FFE48,
    0x4196BA4,
    0x23FFE48,
    0x31BA3EC,
    0x227595C,
    0x23578A0,
    0,
    0,
    0x22778B8,
    0x2358E4C,
    0x23F6AB4,
    0x2353B34,
    0x235D984,
    0x2276D68,
    0x2276F64,
    0x23F4B6C,
    0x2354250,
    0x227611C,
    0x2276CFC,
    0x31B81D0,
    0x31B81F4,
    0x2360CD0,
    0x235C5A4,
    0,
    0x31B8270,
    0x23BA8B8,
    0x235C654,
    0x235DBDC,
    0x235C754,
    0x23C0B10,
    0,
    0x23C07F0,
    0x2361090,
    0x2278700,
    0x22781EC,
    0x227E790,
    0x2276B88,
    0x2277FB4,
    0,
    0x2277348,
    0x235EC88,
    0,
    0x22807E8,
    0x2355CB4,
    0x2276FF8,
    0x2360E60,
    0x2276C50,
    0x2359214,
    0x2276E10,
    0x22779C4,
    0x23B9BA4,
    0x23551F0,
    0x2277E34,
    0x2360D4C,
    0x2276ED8,
    0x22761F8,
    0x31B865C,
    0x227E124,
    0x23CF934,
    0,
    0x2277D30,
    0x31B8764,
    0x23F4C24,
    0x23BEF10,
    0x2374804,
    0,
    0x23575BC,
    0x31B8898,
    0x235738C,
    0x22752D0,
    0x20AEACC,
    0x22753B0,
    0x21AE098,
    0x23C0BBC,
    0x227E3B4,
    0x31B8F08,
    0x31B90D4,
    0x2280884,
    0x246ECAC,
    0,
    0x31B8544,
    0x23BE000,
    0,
    0x235C8A8,
    0,
    0x6C02240,
    0x6C00AF8,
    0x6A9C4C0,
    0,
    0x6B2EE78,
    0,
    0,
    0,
    0x4137088,
    0x1C07D84,
    0,
    0,
    0x23BC4A4,
    0x227FB50,
    0x23C59B4,
    0x23C5718,
    0x412E920,
    0x412EE58,
    0,
    0,
    0,
    0,
    0,
    0x235D414,
    0x18,
    0x1E0,
    0x70,
    0x8,
    0,
    0x38,
    0x3,
    0x50,
    0x8,
    0x60,
    0x68,
    0x30,
    0x18,
    0x40,
    0x20,
    0x38,
    0x10,
    0x30,
    0x4,
    0x5,
    0x3,
    0x10,
    0x18,
    0x20,
    0x28,
    0x30,
    0x18,
    0x20,
    0x90,
    0x8,
    0x80,
    0x28,
    0x48,
    0x40,
    0x78,
    0x60,
    0x68,
    0x10,
    0xA4,
    0xB0,
    0xB4,
    0x9C,
    0xA8,
    0xA0,
    0x4,
    0x5,
    0x6,
    0x4,
    0x6,
    0x5,
    0x8,
    0x28,
    0x18,
    0x10,
    0x8,
    0x8,
    0x10,
    0x18,
    0x18,
    0x78,
    0x40,
    0x68,
    0x4C48,
    0x7,
    0x70,
    0xAC,
    0x3,
    0x6,
    0x38,
    0x28,
    0x31B8140,
};

inline const VersionOffsets *findOffsetsForVersion(const char *shortVersion) {
    if (shortVersion && strncmp(shortVersion, "2.751.", 6) == 0) {
        return &kOffsets2751;
    }
    if (shortVersion && strncmp(shortVersion, "2.750.", 6) == 0) {
        return &kOffsets2750;
    }
    if (shortVersion && strncmp(shortVersion, "2.749.", 6) == 0) {
        return &kOffsets2749;
    }
    return &kOffsets2751;
}

}
