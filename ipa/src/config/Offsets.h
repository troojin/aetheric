#pragma once
#include <stddef.h>
#include <stdint.h>
#include <string.h>

namespace AethericOffsets {

struct VersionOffsets {
    const char * shortVersion;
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
    uintptr_t robloxDelete;
    uintptr_t luaError;
};

static constexpr VersionOffsets kOffsets2751 = {
    "2.751.1608",
    0x68C5920,
    0x98,
    0xD0,
    0x44306A0,
    0x4430668,
    0x63B5CF0,
    0x1B0,
    0x180,
    9,
    0x3E8,
    0x320,
    0x60,
    0xF8,
    0x738,
    0x550,
    0x980,
    0x1F0,
    0x140,
    true,
    0x159768,
    0x159400,
    0x2512034,
    0x20DFFBC,
    0x52172C8,
    0x24D3B60,
    0x2523800,
    0x25183A4,
    0x24B0FB0,
    0x20D4770,
    0x20D6FB0,
    0x20CD2A8,
    0x20CD3C8,
    0x20CCF94,
    0x20BC76C,
    0x20BCACC,
    0x20BCA00,
    0x20BCBB8,
    0x20BCCC4,
    0x20BCCD8,
    0x20BCE1C,
    0x20BCEB0,
    0x20BCF68,
    0x20BD0A8,
    0x20BD188,
    0x20BD1FC,
    0x20BD220,
    0x20BD29C,
    0x20BD318,
    0x20BD39C,
    0x20BD3BC,
    0x20BD608,
    0x20BD6AC,
    0x20BD7F4,
    0x20BD874,
    0x20BDC54,
    0x20BDD00,
    0x20BDD7C,
    0x20BDE00,
    0x20BE088,
    0x20BE0F4,
    0x20BE178,
    0x20BE30C,
    0x20BE3D8,
    0x20BE420,
    0x20BE500,
    0x20BE668,
    0x20BE6EC,
    0x20BE774,
    0x20BE810,
    0x20BE8B8,
    0x20BE9E0,
    0x20BEAF8,
    0x20BEBA4,
    0x20BEDA4,
    0x20BEE70,
    0x20BEEEC,
    0x20BEF48,
    0x20BEFBC,
    0x20BF104,
    0x20BF218,
    0x20BF2A4,
    0x20BF36C,
    0x20BF474,
    0x20BF554,
    0x20BF638,
    0x20BF72C,
    0x20BF830,
    0x20BF900,
    0x20BFA0C,
    0x20CBF80,
    0x20CBE10,
    0x20CC9DC,
    0x20BFAF8,
    0x20CCF04,
    0x20D3480,
    0x248EF0,
    0x4BB4C8,
    0x20C0170,
    0x20C05E8,
    0x20C0784,
    0x20C0930,
    0x20C0CF0,
    0x20C0E10,
    0x0,
    0x20BDE8C,
    0x20C11F8,
    0x20BDB80,
    0x20CA41C,
    0x20CA520,
    0x65EBA60,
    0x65EB5F0,
    0x0,
    0x0,
    0x68C7318,
    0x2CC0840,
    0x2CC05CC,
    0x0,
    0x2496318,
    0x2CD80BC,
    0x0,
    0x2474478,
    0x2479014,
    0x23E6F44,
    0x24861E0,
    0x248677C,
    0x2486944,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x18,
    0xD8,
    0x70,
    0x18,
    0x1C,
    0x20,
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
    0x4E8B5E8,
    0x20BC90C,
};

static constexpr VersionOffsets kOffsets2750 = {
    "2.750.2040",
    0x67D37A0,
    0x98,
    0xD0,
    0x438A1A0,
    0x438A128,
    0x62ABD60,
    0x1B0,
    0x180,
    9,
    0x470,
    0x320,
    0x60,
    0xF8,
    0x738,
    0x550,
    0x980,
    0x1F0,
    0x140,
    false,
    0x154CFC,
    0x154994,
    0x23DC5B8,
    0x18D2930,
    0x4FA9240,
    0x2412804,
    0x23E9694,
    0x2456C54,
    0x23F5664,
    0x18C72C4,
    0x18C999C,
    0x18BFE38,
    0x18BFF5C,
    0x18BFB1C,
    0x18AF530,
    0x18AF884,
    0x18AF7BC,
    0x18AF96C,
    0x18AFA78,
    0x18AFA8C,
    0x18AFBD0,
    0x18AFC64,
    0x18AFD1C,
    0x18AFE58,
    0x18AFF34,
    0x18AFFA8,
    0x18AFFCC,
    0x18B0048,
    0x18B00C4,
    0x18B0148,
    0x18B0168,
    0x18B03B4,
    0x18B0458,
    0x18B05A0,
    0x18B0620,
    0x18B0774,
    0x18B099C,
    0x18B0AAC,
    0x18B0BAC,
    0x18B0E34,
    0x18B0E9C,
    0x18B0F1C,
    0x18B10A4,
    0x18B116C,
    0x18B11B4,
    0x18B1294,
    0x18B13F8,
    0x18B1478,
    0x18B14FC,
    0x18B1598,
    0x18B1640,
    0x18B1764,
    0x18B1878,
    0x18B1924,
    0x18B1B1C,
    0x18B1BE4,
    0x18B1C60,
    0x18B1CBC,
    0x18B1D30,
    0x18B1E74,
    0x18B1F84,
    0x18B2010,
    0x18B20D8,
    0x18B21E0,
    0x18B22C0,
    0x18B23A4,
    0x18B2498,
    0x18B259C,
    0x18B266C,
    0x18B2770,
    0x18BEC8C,
    0x18BEB1C,
    0x18BF608,
    0x18B2858,
    0x18BFA9C,
    0x18C5FD4,
    0x18B2C80,
    0x17EBA18,
    0x18B2ED4,
    0x18B333C,
    0x18B34D4,
    0x18B367C,
    0x18B3A3C,
    0x18B3B5C,
    0x0,
    0x18B0C38,
    0x18B3F44,
    0x18B092C,
    0x18BD410,
    0x18BD230,
    0x64F5F58,
    0x64F5AD0,
    0x0,
    0x0,
    0x67D5140,
    0x2BD81AC,
    0x2BD7F38,
    0x0,
    0x23DBA24,
    0x2BEF82C,
    0x0,
    0x23B9CAC,
    0x23BE994,
    0x232DE00,
    0x23CB7D4,
    0x23CBF90,
    0x23CC158,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x18,
    0xD8,
    0x70,
    0x18,
    0x1C,
    0x20,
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
    0x620,
    0x7,
    0x70,
    0xAC,
    0x3,
    0x6,
    0x30,
    0x28,
    0x2BE6E0C,
    0x18AF6CC,
};

static constexpr VersionOffsets kOffsets2748 = {
    "2.748.1526",
    0x64FFF20,
    0x98,
    0xD0,
    0x41ED308,
    0x41ED290,
    0x60F2700,
    0x1B0,
    0x180,
    9,
    0x3F8,
    0x2F0,
    0x60,
    0xF8,
    0x738,
    0x520,
    0x900,
    0x1F0,
    0x140,
    true,
    0x138DB4,
    0x138A4C,
    0x3AC8FBC,
    0x183E670,
    0x54F46E0,
    0x3A8D5F8,
    0x3A6B294,
    0x3ACF168,
    0x3A72DE8,
    0x183344C,
    0x1835654,
    0x182B82C,
    0x182B94C,
    0x182B518,
    0x181AB5C,
    0x181ADE8,
    0x181AEB4,
    0x181AF9C,
    0x181B0A8,
    0x181B0B8,
    0x181B1F8,
    0x181B288,
    0x181B33C,
    0x181B478,
    0x181B554,
    0x181B5BC,
    0x181B5E0,
    0x181B658,
    0x181B6D0,
    0x181B750,
    0x181B770,
    0x181B9A8,
    0x181BA48,
    0x181BB88,
    0x181BC04,
    0x181BFD0,
    0x181C078,
    0x181C0F0,
    0x181C170,
    0x181C3E4,
    0x181C450,
    0x181C4D4,
    0x181C668,
    0x181C734,
    0x181C77C,
    0x181C85C,
    0x181C9C4,
    0x181CA48,
    0x181CAD0,
    0x181CB70,
    0x181CC14,
    0x181CD38,
    0x181CE4C,
    0x181CEF4,
    0x181D0EC,
    0x181D1B8,
    0x181D230,
    0x181D288,
    0x181D2F8,
    0x181D43C,
    0x181D54C,
    0x181D5D4,
    0x181D698,
    0x181D79C,
    0x181D878,
    0x181D958,
    0x181DA48,
    0x181DB48,
    0x181DC14,
    0x181DD20,
    0x182A654,
    0x182A4E4,
    0x182AFE4,
    0x181DE10,
    0x182B494,
    0x1831B6C,
    0x181E234,
    0x181E23C,
    0x181E4B8,
    0x181E924,
    0x181EAC4,
    0x181EC6C,
    0x181F028,
    0x181F144,
    0x0,
    0x181C1F8,
    0x181F52C,
    0x181F940,
    0x1829774,
    0x182972C,
    0x6279CA8,
    0x6279C98,
    0x62515C0,
    0x27688E0,
    0x6501848,
    0x27AF9AC,
    0x27AF738,
    0x3A58AEC,
    0x3A59190,
    0x27C2C8C,
    0xD48624,
    0x39B498C,
    0x3A27774,
    0x39B49D4,
    0x3A48AD0,
    0x3A4928C,
    0x3A49454,
    0x3A27940,
    0x3A27AD8,
    0x39B539C,
    0x39B590C,
    0x39B38A8,
    0x39B8960,
    0x18,
    0xD8,
    0x70,
    0x18,
    0x1C,
    0x20,
    0x3,
    0x20,
    0x28,
    0x48,
    0x50,
    0x58,
    0x68,
    0x70,
    0x78,
    0x80,
    0x8,
    0x30,
    0x3,
    0x4,
    0x6,
    0x10,
    0x18,
    0x20,
    0x28,
    0x30,
    0x18,
    0x20,
    0x10,
    0x40,
    0x20,
    0x28,
    0x18,
    0x48,
    0x50,
    0x70,
    0x78,
    0x88,
    0x9C,
    0xA8,
    0xAC,
    0xB4,
    0xB8,
    0xBC,
    0x4,
    0x5,
    0x7,
    0x4,
    0x5,
    0x6,
    0x8,
    0x10,
    0x20,
    0x28,
    0x8,
    0x8,
    0x10,
    0x18,
    0x18,
    0x30,
    0x48,
    0x68,
    0x4C48,
    0x6,
    0x8,
    0xA0,
    0x3,
    0x4,
    0x30,
    0x59,
    0x0,
    0x0,
};

static constexpr VersionOffsets kOffsets2747 = {
    "2.747.1486",
    0x64A18A0,
    0x98,
    0xD0,
    0x41199A0,
    0x4119928,
    0x60E0A38,
    0x1B0,
    0x0,
    9,
    0x240,
    0x308,
    0x60,
    0xF8,
    0x0,
    0x520,
    0x900,
    0x1F0,
    0x140,
    false,
    0x0,
    0x0,
    0x0,
    0x1878C3C,
    0x555B750,
    0x3AC9268,
    0x3AA6554,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x1855294,
    0x185539C,
    0x18553AC,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x1855EF8,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0xCFFCF8,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x0,
    0x18,
    0xD8,
    0x70,
    0x18,
    0x1C,
    0x20,
    0x3,
    0x20,
    0x28,
    0x48,
    0x50,
    0x58,
    0x68,
    0x70,
    0x78,
    0x80,
    0x8,
    0x30,
    0x3,
    0x4,
    0x6,
    0x10,
    0x18,
    0x20,
    0x28,
    0x30,
    0x18,
    0x20,
    0x10,
    0x40,
    0x20,
    0x28,
    0x18,
    0x48,
    0x50,
    0x70,
    0x78,
    0x88,
    0x9C,
    0xA8,
    0xAC,
    0xB4,
    0xB8,
    0xBC,
    0x4,
    0x5,
    0x7,
    0x4,
    0x5,
    0x6,
    0x8,
    0x10,
    0x20,
    0x28,
    0x8,
    0x8,
    0x10,
    0x18,
    0x18,
    0x30,
    0x48,
    0x68,
    0x4C48,
    0x6,
    0x8,
    0xA0,
    0x3,
    0x4,
    0x30,
    0x59,
    0x0,
    0x0,
};


inline const VersionOffsets *findOffsetsForVersion(const char *shortVersion) {
    if (shortVersion != nullptr) {
        if (strncmp(shortVersion, "2.751.", 6) == 0) return &kOffsets2751;
        if (strncmp(shortVersion, "2.750.", 6) == 0) return &kOffsets2750;
        if (strncmp(shortVersion, "2.748.", 6) == 0) return &kOffsets2748;
        if (strncmp(shortVersion, "2.747.", 6) == 0) return &kOffsets2747;
    }
    return nullptr;
}

}
