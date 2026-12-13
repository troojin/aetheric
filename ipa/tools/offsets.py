import argparse
import json
import os
import re
import struct
import sys

VERSIONS = {
    "2.748.1526": {
        "shortVersion": "2.748.1526",
        "taskSchedulerPtr": 0x64FFF20,
        "taskSchedulerMutex": 0x98,
        "taskSchedulerJobs": 0xD0,
        "mutexLock": 0x41ED308,
        "mutexUnlock": 0x41ED290,
        "whsjVtable": 0x60F2700,
        "whsjScriptContext": 0x1B0,
        "whsjIsNonLuaApp": 0x180,
        "whsjStepSlot": 9,
        "scriptContextState0": 0x3F8,
        "scriptContextStride": 0x2F0,
        "scriptContextParent": 0x60,
        "scriptContextOwner": 0xF8,
        "scriptContextThreadMap": 0x738,
        "dataModelType": 0x520,
        "dataModelSubType": 0x900,
        "dataModelInstanceOffset": 0x1F0,
        "scriptWeakThreadRef": 0x140,
        "stateUsesXor": True,
        "getSingleSurfaceApp": 0x138DB4,
        "singleSurfaceIsInGame": 0x138A4C,
        "scriptContextRunScript": 0x3AC8FBC,
        "luauLoad": 0x183E670,
        "opcodeTable": 0x54F46E0,
        "setProtoCapabilities": 0x3A8D5F8,
        "spawnCFunction": 0x3A6B294,
        "sandboxThread": 0x3ACF168,
        "taskSpawn": 0x3A72DE8,
        "luaMVisitGco": 0x183344C,
        "luaSNewLstr": 0x1835654,
        "luaFNewLclosure": 0x182B82C,
        "luaFNewCclosure": 0x182B94C,
        "luaFCopyProto": 0x182B518,
        "luaAToObject": 0x181AB5C,
        "luaXPush": 0x181ADE8,
        "luaXMove": 0x181AEB4,
        "luaNewThread": 0x181AF9C,
        "luaGetTop": 0x181B0A8,
        "luaSetTop": 0x181B0B8,
        "luaRemove": 0x181B1F8,
        "luaInsert": 0x181B288,
        "luaReplace": 0x181B33C,
        "luaPushValue": 0x181B478,
        "luaType": 0x181B554,
        "luaTypename": 0x181B5BC,
        "luaIsCFunction": 0x181B5E0,
        "luaIsLFunction": 0x181B658,
        "luaIsNumber": 0x181B6D0,
        "luaIsString": 0x181B750,
        "luaIsUserdata": 0x181B770,
        "luaToNumberX": 0x181B9A8,
        "luaToIntegerX": 0x181BA48,
        "luaToBoolean": 0x181BB88,
        "luaToLString": 0x181BC04,
        "luaObjLen": 0x181BFD0,
        "luaToCFunction": 0x181C078,
        "luaToUserdata": 0x181C0F0,
        "luaToUserdataTagged": 0x181C170,
        "luaPushNil": 0x181C3E4,
        "luaPushNumber": 0x181C450,
        "luaPushInteger": 0x181C4D4,
        "luaPushLString": 0x181C668,
        "luaPushString": 0x181C734,
        "luaPushVFString": 0x181C77C,
        "luaPushCClosureK": 0x181C85C,
        "luaPushBoolean": 0x181C9C4,
        "luaPushLightUserdata": 0x181CA48,
        "luaPushThread": 0x181CAD0,
        "luaGetTable": 0x181CB70,
        "luaGetField": 0x181CC14,
        "luaRawGetField": 0x181CD38,
        "luaRawGet": 0x181CE4C,
        "luaRawGetI": 0x181CEF4,
        "luaCreateTable": 0x181D0EC,
        "luaSetReadOnly": 0x181D1B8,
        "luaGetReadOnly": 0x181D230,
        "luaSetSafeEnv": 0x181D288,
        "luaGetMetatable": 0x181D2F8,
        "luaGetFenv": 0x181D43C,
        "luaSetTable": 0x181D54C,
        "luaSetField": 0x181D5D4,
        "luaRawSetField": 0x181D698,
        "luaRawSet": 0x181D79C,
        "luaRawSetI": 0x181D878,
        "luaRawSetPTagged": 0x181D958,
        "luaSetMetatable": 0x181DA48,
        "luaSetFenv": 0x181DB48,
        "luaCall": 0x181DC14,
        "luaPCall": 0x181DD20,
        "luaDCall": 0x182A654,
        "luaDCallYield": 0x182A4E4,
        "luaDPcall": 0x182AFE4,
        "luaFCall": 0x181DE10,
        "luaFNewProto": 0x182B494,
        "luaMNew": 0x1831B6C,
        "luaGetThreadData": 0x181E234,
        "luaSetThreadData": 0x181E23C,
        "luaNext": 0x181E4B8,
        "luaNewUserdataTaggedMetatable": 0x181E924,
        "luaGetUpvalue": 0x181EAC4,
        "luaSetUpvalue": 0x181EC6C,
        "luaRef": 0x181F028,
        "luaUnref": 0x181F144,
        "luaGetRef": 0,
        "luaGetUserdataTag": 0x181C1F8,
        "luaCloneFunction": 0x181F52C,
        "luaNamecallAtom": 0x181F940,
        "luaGetInfo": 0x1829774,
        "luaGetLocal": 0x182972C,
        "instanceTagPtr": 0x6279C98,
        "luaSignalTagPtr": 0x6279CA8,
        "taskSchedulerTargetFpsPtr": 0x62515C0,
        "taskSchedulerGetMaxFps": 0x27688E0,
        "flogRegistryPtr": 0x6501848,
        "flogLookupBool": 0x27AF9AC,
        "flogLookupInt": 0x27AF738,
        "luaSerializerDeserialize": 0x3A58AEC,
        "luaSerializerDecompress": 0x3A59190,
        "protectedStringGet": 0x27C2C8C,
        "contentIdResolvePath": 0xD48624,
        "toInstance": 0x39B498C,
        "pushInstance": 0x3A27774,
        "toLuaSignal": 0x39B49D4,
        "luaSignalConnect": 0x3A48AD0,
        "luaSignalOnce": 0x3A4928C,
        "luaSignalWait": 0x3A49454,
        "luaBridgeIndex": 0x3A27940,
        "luaBridgeNewIndex": 0x3A27AD8,
        "instanceOnIndex": 0x39B539C,
        "instanceOnNewIndex": 0x39B590C,
        "getInstancePropsMap": 0x39B38A8,
        "findPropertyDescriptor": 0x39B8960,
        "instanceDescriptorOffset": 0x18,
        "instanceReflectionOffset": 0xD8,
        "instanceChildrenOffset": 0x70,
        "propEntryKindOffset": 0x18,
        "propEntrySlotOffset": 0x1C,
        "propEntryFlagsOffset": 0x20,
        "luaStateStatus": 0x03,
        "luaStateBaseCi": 0x20,
        "luaStateNamecall": 0x28,
        "luaStateUserdata": 0x48,
        "luaStateGt": 0x50,
        "luaStateCi": 0x58,
        "luaStateGlobal": 0x68,
        "luaStateStack": 0x70,
        "luaStateBase": 0x78,
        "luaStateTop": 0x80,
        "callInfoFunc": 0x08,
        "callInfoStride": 0x30,
        "closureStacksize": 0x03,
        "closureNupvalues": 0x04,
        "closureIsC": 0x06,
        "closureEnv": 0x10,
        "closureDebugname": 0x18,
        "closureCont": 0x20,
        "closureF": 0x28,
        "closureCUpvals": 0x30,
        "closureP": 0x18,
        "closureLUprefs": 0x20,
        "protoP": 0x10,
        "protoSource": 0x40,
        "protoCodeEntry": 0x20,
        "protoCaps": 0x28,
        "protoDebugname": 0x18,
        "protoLocvars": 0x48,
        "protoUpvalues": 0x50,
        "protoK": 0x70,
        "protoCode": 0x78,
        "protoLineinfo": 0x88,
        "protoLinegaplog2": 0x9C,
        "protoLinedefined": 0xA8,
        "protoSizeCode": 0xAC,
        "protoSizeP": 0xB4,
        "protoSizeK": 0xB8,
        "protoSizeUpvalues": 0xBC,
        "protoNumparams": 0x04,
        "protoIsVararg": 0x05,
        "protoNups": 0x07,
        "tableLsizenode": 0x04,
        "tableReadonly": 0x05,
        "tableSafeenv": 0x06,
        "tableSizearray": 0x08,
        "tableMetatable": 0x10,
        "tableArray": 0x20,
        "tableNode": 0x28,
        "udataMetatable": 0x08,
        "upvalV": 0x08,
        "upvalValue": 0x10,
        "tstringData": 0x18,
        "extraShared": 0x18,
        "extraIdentity": 0x30,
        "extraCapabilities": 0x48,
        "extraScript": 0x68,
        "globalRegistry": 0x4C48,
    },
    "2.747.1486": {
        "shortVersion": "2.747.1486",
        "taskSchedulerPtr": 0x64A18A0,
        "taskSchedulerMutex": 0x98,
        "taskSchedulerJobs": 0xD0,
        "mutexLock": 0x41199A0,
        "mutexUnlock": 0x4119928,
        "whsjVtable": 0x60E0A38,
        "whsjScriptContext": 0x1B0,
        "whsjIsNonLuaApp": 0,
        "whsjStepSlot": 9,
        "scriptContextState0": 0x240,
        "scriptContextStride": 0x308,
        "scriptContextParent": 0x60,
        "scriptContextOwner": 0xF8,
        "scriptContextThreadMap": 0,
        "dataModelType": 0x520,
        "dataModelSubType": 0x900,
        "dataModelInstanceOffset": 0x1F0,
        "scriptWeakThreadRef": 0x140,
        "stateUsesXor": False,
        "getSingleSurfaceApp": 0,
        "singleSurfaceIsInGame": 0,
        "scriptContextRunScript": 0,
        "luauLoad": 0x1878C3C,
        "opcodeTable": 0x555B750,
        "setProtoCapabilities": 0x3AC9268,
        "spawnCFunction": 0x3AA6554,
        "sandboxThread": 0,
        "taskSpawn": 0,
        "luaMVisitGco": 0,
        "luaSNewLstr": 0,
        "luaFNewLclosure": 0,
        "luaFNewCclosure": 0,
        "luaFCopyProto": 0,
        "luaAToObject": 0,
        "luaXPush": 0,
        "luaXMove": 0,
        "luaNewThread": 0x1855294,
        "luaGetTop": 0x185539C,
        "luaSetTop": 0x18553AC,
        "luaRemove": 0,
        "luaInsert": 0,
        "luaReplace": 0,
        "luaPushValue": 0,
        "luaType": 0,
        "luaTypename": 0,
        "luaIsCFunction": 0,
        "luaIsLFunction": 0,
        "luaIsNumber": 0,
        "luaIsString": 0,
        "luaIsUserdata": 0,
        "luaToNumberX": 0,
        "luaToIntegerX": 0,
        "luaToBoolean": 0,
        "luaToLString": 0x1855EF8,
        "luaObjLen": 0,
        "luaToCFunction": 0,
        "luaToUserdata": 0,
        "luaToUserdataTagged": 0,
        "luaPushNil": 0,
        "luaPushNumber": 0,
        "luaPushInteger": 0,
        "luaPushLString": 0,
        "luaPushString": 0,
        "luaPushVFString": 0,
        "luaPushCClosureK": 0,
        "luaPushBoolean": 0,
        "luaPushLightUserdata": 0,
        "luaPushThread": 0,
        "luaGetTable": 0,
        "luaGetField": 0,
        "luaRawGetField": 0,
        "luaRawGet": 0,
        "luaRawGetI": 0,
        "luaCreateTable": 0,
        "luaSetReadOnly": 0,
        "luaGetReadOnly": 0,
        "luaSetSafeEnv": 0,
        "luaGetMetatable": 0,
        "luaGetFenv": 0,
        "luaSetTable": 0,
        "luaSetField": 0,
        "luaRawSetField": 0,
        "luaRawSet": 0,
        "luaRawSetI": 0,
        "luaRawSetPTagged": 0,
        "luaSetMetatable": 0,
        "luaSetFenv": 0,
        "luaCall": 0,
        "luaPCall": 0,
        "luaDCall": 0,
        "luaDCallYield": 0,
        "luaDPcall": 0,
        "luaFCall": 0,
        "luaFNewProto": 0,
        "luaMNew": 0,
        "luaGetThreadData": 0xCFFCF8,
        "luaSetThreadData": 0,
        "luaNext": 0,
        "luaNewUserdataTaggedMetatable": 0,
        "luaGetUpvalue": 0,
        "luaSetUpvalue": 0,
        "luaRef": 0,
        "luaUnref": 0,
        "luaGetRef": 0,
        "luaGetUserdataTag": 0,
        "luaCloneFunction": 0,
        "luaNamecallAtom": 0,
        "luaGetInfo": 0,
        "luaGetLocal": 0,
        "instanceTagPtr": 0,
        "luaSignalTagPtr": 0,
        "taskSchedulerTargetFpsPtr": 0,
        "taskSchedulerGetMaxFps": 0,
        "flogRegistryPtr": 0,
        "flogLookupBool": 0,
        "flogLookupInt": 0,
        "luaSerializerDeserialize": 0,
        "luaSerializerDecompress": 0,
        "protectedStringGet": 0,
        "contentIdResolvePath": 0,
        "toInstance": 0,
        "pushInstance": 0,
        "toLuaSignal": 0,
        "luaSignalConnect": 0,
        "luaSignalOnce": 0,
        "luaSignalWait": 0,
        "luaBridgeIndex": 0,
        "luaBridgeNewIndex": 0,
        "instanceOnIndex": 0,
        "instanceOnNewIndex": 0,
        "getInstancePropsMap": 0,
        "findPropertyDescriptor": 0,
        "instanceDescriptorOffset": 0x18,
        "instanceReflectionOffset": 0xD8,
        "instanceChildrenOffset": 0x70,
        "propEntryKindOffset": 0x18,
        "propEntrySlotOffset": 0x1C,
        "propEntryFlagsOffset": 0x20,
        "luaStateStatus": 0x03,
        "luaStateBaseCi": 0x20,
        "luaStateNamecall": 0x28,
        "luaStateUserdata": 0x48,
        "luaStateGt": 0x50,
        "luaStateCi": 0x58,
        "luaStateGlobal": 0x68,
        "luaStateStack": 0x70,
        "luaStateBase": 0x78,
        "luaStateTop": 0x80,
        "callInfoFunc": 0x08,
        "callInfoStride": 0x30,
        "closureStacksize": 0x03,
        "closureNupvalues": 0x04,
        "closureIsC": 0x06,
        "closureEnv": 0x10,
        "closureDebugname": 0x18,
        "closureCont": 0x20,
        "closureF": 0x28,
        "closureCUpvals": 0x30,
        "closureP": 0x18,
        "closureLUprefs": 0x20,
        "protoP": 0x10,
        "protoSource": 0x40,
        "protoCodeEntry": 0x20,
        "protoCaps": 0x28,
        "protoDebugname": 0x18,
        "protoLocvars": 0x48,
        "protoUpvalues": 0x50,
        "protoK": 0x70,
        "protoCode": 0x78,
        "protoLineinfo": 0x88,
        "protoLinegaplog2": 0x9C,
        "protoLinedefined": 0xA8,
        "protoSizeCode": 0xAC,
        "protoSizeP": 0xB4,
        "protoSizeK": 0xB8,
        "protoSizeUpvalues": 0xBC,
        "protoNumparams": 0x04,
        "protoIsVararg": 0x05,
        "protoNups": 0x07,
        "tableLsizenode": 0x04,
        "tableReadonly": 0x05,
        "tableSafeenv": 0x06,
        "tableSizearray": 0x08,
        "tableMetatable": 0x10,
        "tableArray": 0x20,
        "tableNode": 0x28,
        "udataMetatable": 0x08,
        "upvalV": 0x08,
        "upvalValue": 0x10,
        "tstringData": 0x18,
        "extraShared": 0x18,
        "extraIdentity": 0x30,
        "extraCapabilities": 0x48,
        "extraScript": 0x68,
        "globalRegistry": 0x4C48,
    },
}

FIELD_TYPES = [
    ("const char *", "shortVersion", "str"),
    ("uintptr_t", "taskSchedulerPtr", "hex"),
    ("uintptr_t", "taskSchedulerMutex", "hex"),
    ("uintptr_t", "taskSchedulerJobs", "hex"),
    ("uintptr_t", "mutexLock", "hex"),
    ("uintptr_t", "mutexUnlock", "hex"),
    ("uintptr_t", "whsjVtable", "hex"),
    ("uintptr_t", "whsjScriptContext", "hex"),
    ("uintptr_t", "whsjIsNonLuaApp", "hex"),
    ("size_t", "whsjStepSlot", "dec"),
    ("uintptr_t", "scriptContextState0", "hex"),
    ("uintptr_t", "scriptContextStride", "hex"),
    ("uintptr_t", "scriptContextParent", "hex"),
    ("uintptr_t", "scriptContextOwner", "hex"),
    ("uintptr_t", "scriptContextThreadMap", "hex"),
    ("uintptr_t", "dataModelType", "hex"),
    ("uintptr_t", "dataModelSubType", "hex"),
    ("uintptr_t", "dataModelInstanceOffset", "hex"),
    ("uintptr_t", "scriptWeakThreadRef", "hex"),
    ("bool", "stateUsesXor", "bool"),
    ("uintptr_t", "getSingleSurfaceApp", "hex"),
    ("uintptr_t", "singleSurfaceIsInGame", "hex"),
    ("uintptr_t", "scriptContextRunScript", "hex"),
    ("uintptr_t", "luauLoad", "hex"),
    ("uintptr_t", "opcodeTable", "hex"),
    ("uintptr_t", "setProtoCapabilities", "hex"),
    ("uintptr_t", "spawnCFunction", "hex"),
    ("uintptr_t", "sandboxThread", "hex"),
    ("uintptr_t", "taskSpawn", "hex"),
    ("uintptr_t", "luaMVisitGco", "hex"),
    ("uintptr_t", "luaSNewLstr", "hex"),
    ("uintptr_t", "luaFNewLclosure", "hex"),
    ("uintptr_t", "luaFNewCclosure", "hex"),
    ("uintptr_t", "luaFCopyProto", "hex"),
    ("uintptr_t", "luaAToObject", "hex"),
    ("uintptr_t", "luaXPush", "hex"),
    ("uintptr_t", "luaXMove", "hex"),
    ("uintptr_t", "luaNewThread", "hex"),
    ("uintptr_t", "luaGetTop", "hex"),
    ("uintptr_t", "luaSetTop", "hex"),
    ("uintptr_t", "luaRemove", "hex"),
    ("uintptr_t", "luaInsert", "hex"),
    ("uintptr_t", "luaReplace", "hex"),
    ("uintptr_t", "luaPushValue", "hex"),
    ("uintptr_t", "luaType", "hex"),
    ("uintptr_t", "luaTypename", "hex"),
    ("uintptr_t", "luaIsCFunction", "hex"),
    ("uintptr_t", "luaIsLFunction", "hex"),
    ("uintptr_t", "luaIsNumber", "hex"),
    ("uintptr_t", "luaIsString", "hex"),
    ("uintptr_t", "luaIsUserdata", "hex"),
    ("uintptr_t", "luaToNumberX", "hex"),
    ("uintptr_t", "luaToIntegerX", "hex"),
    ("uintptr_t", "luaToBoolean", "hex"),
    ("uintptr_t", "luaToLString", "hex"),
    ("uintptr_t", "luaObjLen", "hex"),
    ("uintptr_t", "luaToCFunction", "hex"),
    ("uintptr_t", "luaToUserdata", "hex"),
    ("uintptr_t", "luaToUserdataTagged", "hex"),
    ("uintptr_t", "luaPushNil", "hex"),
    ("uintptr_t", "luaPushNumber", "hex"),
    ("uintptr_t", "luaPushInteger", "hex"),
    ("uintptr_t", "luaPushLString", "hex"),
    ("uintptr_t", "luaPushString", "hex"),
    ("uintptr_t", "luaPushVFString", "hex"),
    ("uintptr_t", "luaPushCClosureK", "hex"),
    ("uintptr_t", "luaPushBoolean", "hex"),
    ("uintptr_t", "luaPushLightUserdata", "hex"),
    ("uintptr_t", "luaPushThread", "hex"),
    ("uintptr_t", "luaGetTable", "hex"),
    ("uintptr_t", "luaGetField", "hex"),
    ("uintptr_t", "luaRawGetField", "hex"),
    ("uintptr_t", "luaRawGet", "hex"),
    ("uintptr_t", "luaRawGetI", "hex"),
    ("uintptr_t", "luaCreateTable", "hex"),
    ("uintptr_t", "luaSetReadOnly", "hex"),
    ("uintptr_t", "luaGetReadOnly", "hex"),
    ("uintptr_t", "luaSetSafeEnv", "hex"),
    ("uintptr_t", "luaGetMetatable", "hex"),
    ("uintptr_t", "luaGetFenv", "hex"),
    ("uintptr_t", "luaSetTable", "hex"),
    ("uintptr_t", "luaSetField", "hex"),
    ("uintptr_t", "luaRawSetField", "hex"),
    ("uintptr_t", "luaRawSet", "hex"),
    ("uintptr_t", "luaRawSetI", "hex"),
    ("uintptr_t", "luaRawSetPTagged", "hex"),
    ("uintptr_t", "luaSetMetatable", "hex"),
    ("uintptr_t", "luaSetFenv", "hex"),
    ("uintptr_t", "luaCall", "hex"),
    ("uintptr_t", "luaPCall", "hex"),
    ("uintptr_t", "luaDCall", "hex"),
    ("uintptr_t", "luaDCallYield", "hex"),
    ("uintptr_t", "luaDPcall", "hex"),
    ("uintptr_t", "luaFCall", "hex"),
    ("uintptr_t", "luaFNewProto", "hex"),
    ("uintptr_t", "luaMNew", "hex"),
    ("uintptr_t", "luaGetThreadData", "hex"),
    ("uintptr_t", "luaSetThreadData", "hex"),
    ("uintptr_t", "luaNext", "hex"),
    ("uintptr_t", "luaNewUserdataTaggedMetatable", "hex"),
    ("uintptr_t", "luaGetUpvalue", "hex"),
    ("uintptr_t", "luaSetUpvalue", "hex"),
    ("uintptr_t", "luaRef", "hex"),
    ("uintptr_t", "luaUnref", "hex"),
    ("uintptr_t", "luaGetRef", "hex"),
    ("uintptr_t", "luaGetUserdataTag", "hex"),
    ("uintptr_t", "luaCloneFunction", "hex"),
    ("uintptr_t", "luaNamecallAtom", "hex"),
    ("uintptr_t", "luaGetInfo", "hex"),
    ("uintptr_t", "luaGetLocal", "hex"),
    ("uintptr_t", "instanceTagPtr", "hex"),
    ("uintptr_t", "luaSignalTagPtr", "hex"),
    ("uintptr_t", "taskSchedulerTargetFpsPtr", "hex"),
    ("uintptr_t", "taskSchedulerGetMaxFps", "hex"),
    ("uintptr_t", "flogRegistryPtr", "hex"),
    ("uintptr_t", "flogLookupBool", "hex"),
    ("uintptr_t", "flogLookupInt", "hex"),
    ("uintptr_t", "luaSerializerDeserialize", "hex"),
    ("uintptr_t", "luaSerializerDecompress", "hex"),
    ("uintptr_t", "protectedStringGet", "hex"),
    ("uintptr_t", "contentIdResolvePath", "hex"),
    ("uintptr_t", "toInstance", "hex"),
    ("uintptr_t", "pushInstance", "hex"),
    ("uintptr_t", "toLuaSignal", "hex"),
    ("uintptr_t", "luaSignalConnect", "hex"),
    ("uintptr_t", "luaSignalOnce", "hex"),
    ("uintptr_t", "luaSignalWait", "hex"),
    ("uintptr_t", "luaBridgeIndex", "hex"),
    ("uintptr_t", "luaBridgeNewIndex", "hex"),
    ("uintptr_t", "instanceOnIndex", "hex"),
    ("uintptr_t", "instanceOnNewIndex", "hex"),
    ("uintptr_t", "getInstancePropsMap", "hex"),
    ("uintptr_t", "findPropertyDescriptor", "hex"),
    ("uint32_t", "instanceDescriptorOffset", "hex"),
    ("uint32_t", "instanceReflectionOffset", "hex"),
    ("uint32_t", "instanceChildrenOffset", "hex"),
    ("uint32_t", "propEntryKindOffset", "hex"),
    ("uint32_t", "propEntrySlotOffset", "hex"),
    ("uint32_t", "propEntryFlagsOffset", "hex"),
    ("uint32_t", "luaStateStatus", "hex"),
    ("uint32_t", "luaStateBaseCi", "hex"),
    ("uint32_t", "luaStateNamecall", "hex"),
    ("uint32_t", "luaStateUserdata", "hex"),
    ("uint32_t", "luaStateGt", "hex"),
    ("uint32_t", "luaStateCi", "hex"),
    ("uint32_t", "luaStateGlobal", "hex"),
    ("uint32_t", "luaStateStack", "hex"),
    ("uint32_t", "luaStateBase", "hex"),
    ("uint32_t", "luaStateTop", "hex"),
    ("uint32_t", "callInfoFunc", "hex"),
    ("uint32_t", "callInfoStride", "hex"),
    ("uint32_t", "closureStacksize", "hex"),
    ("uint32_t", "closureNupvalues", "hex"),
    ("uint32_t", "closureIsC", "hex"),
    ("uint32_t", "closureEnv", "hex"),
    ("uint32_t", "closureDebugname", "hex"),
    ("uint32_t", "closureCont", "hex"),
    ("uint32_t", "closureF", "hex"),
    ("uint32_t", "closureCUpvals", "hex"),
    ("uint32_t", "closureP", "hex"),
    ("uint32_t", "closureLUprefs", "hex"),
    ("uint32_t", "protoP", "hex"),
    ("uint32_t", "protoSource", "hex"),
    ("uint32_t", "protoCodeEntry", "hex"),
    ("uint32_t", "protoCaps", "hex"),
    ("uint32_t", "protoDebugname", "hex"),
    ("uint32_t", "protoLocvars", "hex"),
    ("uint32_t", "protoUpvalues", "hex"),
    ("uint32_t", "protoK", "hex"),
    ("uint32_t", "protoCode", "hex"),
    ("uint32_t", "protoLineinfo", "hex"),
    ("uint32_t", "protoLinegaplog2", "hex"),
    ("uint32_t", "protoLinedefined", "hex"),
    ("uint32_t", "protoSizeCode", "hex"),
    ("uint32_t", "protoSizeP", "hex"),
    ("uint32_t", "protoSizeK", "hex"),
    ("uint32_t", "protoSizeUpvalues", "hex"),
    ("uint32_t", "protoNumparams", "hex"),
    ("uint32_t", "protoIsVararg", "hex"),
    ("uint32_t", "protoNups", "hex"),
    ("uint32_t", "tableLsizenode", "hex"),
    ("uint32_t", "tableReadonly", "hex"),
    ("uint32_t", "tableSafeenv", "hex"),
    ("uint32_t", "tableSizearray", "hex"),
    ("uint32_t", "tableMetatable", "hex"),
    ("uint32_t", "tableArray", "hex"),
    ("uint32_t", "tableNode", "hex"),
    ("uint32_t", "udataMetatable", "hex"),
    ("uint32_t", "upvalV", "hex"),
    ("uint32_t", "upvalValue", "hex"),
    ("uint32_t", "tstringData", "hex"),
    ("uint32_t", "extraShared", "hex"),
    ("uint32_t", "extraIdentity", "hex"),
    ("uint32_t", "extraCapabilities", "hex"),
    ("uint32_t", "extraScript", "hex"),
    ("uint32_t", "globalRegistry", "hex"),
]


def format_val(val, kind):
    if kind == "str":
        return f'"{val}"'
    if kind == "bool":
        return "true" if val else "false"
    if kind == "dec":
        return str(int(val))
    return f"0x{int(val):X}"


def generate_header(out_path):
    lines = [
        "#pragma once",
        "#include <stddef.h>",
        "#include <stdint.h>",
        "#include <string.h>",
        "",
        "namespace AethericOffsets {",
        "",
        "struct VersionOffsets {",
    ]
    for ctype, name, _ in FIELD_TYPES:
        lines.append(f"    {ctype} {name};")
    lines.append("};")
    lines.append("")

    const_names = []
    for ver, data in VERSIONS.items():
        ident = "kOffsets" + re.sub(r"[^0-9]", "", "".join(ver.split(".")[:2]))
        const_names.append(ident)
        lines.append(f"static constexpr VersionOffsets {ident} = {{")
        for _, name, kind in FIELD_TYPES:
            lines.append(f"    {format_val(data[name], kind)},")
        lines.append("};")
        lines.append("")

    lines.append("inline const VersionOffsets *findOffsetsForVersion(const char *shortVersion) {")
    lines.append("    if (shortVersion != nullptr) {")
    lines.append('        if (strncmp(shortVersion, "2.748.", 6) == 0) return &kOffsets2748;')
    lines.append('        if (strncmp(shortVersion, "2.747.", 6) == 0) return &kOffsets2747;')
    lines.append("    }")
    lines.append("    return &kOffsets2748;")
    lines.append("}")
    lines.append("")
    lines.append("}")
    os.makedirs(os.path.dirname(out_path), exist_ok=True)
    with open(out_path, "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(lines) + "\n")


def parse_macho(data):
    magic = struct.unpack_from("<I", data, 0)[0]
    if magic == 0xBEBAFECA:
        count = struct.unpack_from(">I", data, 4)[0]
        for i in range(count):
            cputype, _, offset, size, _ = struct.unpack_from(">IIIII", data, 8 + i * 20)
            if cputype == 0x0100000C:
                data = data[offset:offset + size]
                break
    ncmds = struct.unpack_from("<I", data, 16)[0]
    off = 32
    segs = []
    sections = []
    exports = {}
    for _ in range(ncmds):
        cmd, cmdsize = struct.unpack_from("<II", data, off)
        if cmd == 0x19:
            segname = data[off + 8:off + 24].split(b"\x00", 1)[0].decode("latin1")
            vmaddr, vmsize, fileoff, filesize, _, _, nsects, _ = struct.unpack_from("<QQQQIIII", data, off + 24)
            segs.append((segname, vmaddr, vmsize, fileoff, filesize))
            so = off + 72
            for _ in range(nsects):
                sname = data[so:so + 16].split(b"\x00", 1)[0].decode("latin1")
                gname = data[so + 16:so + 32].split(b"\x00", 1)[0].decode("latin1")
                addr, size, foff = struct.unpack_from("<QQI", data, so + 32)
                sections.append((gname, sname, addr, size, foff))
                so += 80
        elif cmd == 0x80000033:
            trie_off, trie_sz = struct.unpack_from("<II", data, off + 8)
            exports = parse_export_trie(data, trie_off, trie_sz)
        off += cmdsize
    return data, segs, sections, exports


def parse_uleb(buf, idx):
    val = 0
    shift = 0
    while True:
        b = buf[idx]
        idx += 1
        val |= (b & 0x7F) << shift
        if (b & 0x80) == 0:
            break
        shift += 7
    return val, idx


def parse_export_trie(data, base, size):
    out = {}
    trie = data[base:base + size]
    stack = [(0, "")]
    while stack:
        pos, prefix = stack.pop()
        if pos >= len(trie):
            continue
        term_len, p = parse_uleb(trie, pos)
        if term_len != 0:
            flags, p2 = parse_uleb(trie, p)
            if (flags & 0x18) == 0:
                addr, _ = parse_uleb(trie, p2)
                out[prefix] = addr
        child_pos = p + term_len
        if child_pos >= len(trie):
            continue
        nchildren = trie[child_pos]
        cp = child_pos + 1
        for _ in range(nchildren):
            end = trie.find(b"\x00", cp)
            edge = trie[cp:end].decode("utf-8", "replace")
            off, cp = parse_uleb(trie, end + 1)
            stack.append((off, prefix + edge))
    return out


def find_cstring_vas(data, segs, target):
    vas = []
    pos = 0
    while True:
        pos = data.find(target, pos)
        if pos == -1:
            break
        for _, vm, vs, fo, fs in segs:
            if fo <= pos < fo + fs:
                vas.append(vm + (pos - fo))
        pos += 1
    return vas


def find_adrp_add_xrefs(data, sections, target_vas):
    pages = {va & ~0xFFF for va in target_vas}
    hits = {va: [] for va in target_vas}
    for gname, sname, tva, tsz, tfo in sections:
        if gname == "__TEXT" and sname == "__text":
            words = struct.unpack_from(f"<{tsz // 4}I", data, tfo)
            for i, w in enumerate(words):
                if (w & 0x9F000000) == 0x90000000:
                    pc = tva + i * 4
                    imm = (((w >> 5) & 0x7FFFF) << 2) | ((w >> 29) & 3)
                    if imm & (1 << 20):
                        imm -= (1 << 21)
                    page = (pc & ~0xFFF) + (imm << 12)
                    if page in pages:
                        rd = w & 0x1F
                        for j in range(1, min(10, len(words) - i)):
                            w2 = words[i + j]
                            if (w2 & 0xFFC00000) == 0x91000000 and ((w2 >> 5) & 0x1F) == rd:
                                va = page + ((w2 >> 10) & 0xFFF)
                                if va in hits:
                                    hits[va].append(pc)
                                break
    return hits


def scan_binary(binary_path):
    with open(binary_path, "rb") as f:
        raw = f.read()
    data, segs, sections, exports = parse_macho(raw)
    report = {}
    for sym in (
        "__ZN16SingleSurfaceApp19getSingleSurfaceAppEv",
        "__ZNK16SingleSurfaceApp8isInGameEv",
    ):
        if sym in exports:
            report[sym] = hex(exports[sym])
    strings = [
        b"WaitingHybridScriptsJob\x00",
        b"TaskSchedulerTargetFps\x00",
        b"GetFastFlag\x00",
        b"[FLog::ScriptContext] Running script %p\x00",
        b"getRodeoThumbnailPath\x00",
    ]
    all_vas = []
    str_map = {}
    for s in strings:
        vas = find_cstring_vas(data, segs, s)
        str_map[s[:-1].decode("utf-8", "replace")] = [hex(v) for v in vas]
        all_vas.extend(vas)
    xrefs = find_adrp_add_xrefs(data, sections, all_vas)
    report["strings"] = str_map
    report["xrefs"] = {hex(k): [hex(x) for x in v[:6]] for k, v in xrefs.items() if v}
    print(json.dumps(report, indent=2))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--write", action="store_true")
    parser.add_argument("--scan", metavar="ROBLOXLIB")
    parser.add_argument("--version", default="2.748.1526")
    parser.add_argument("--out", default=os.path.join(os.path.dirname(__file__), "..", "src", "config", "Offsets.h"))
    args = parser.parse_args()
    if args.scan:
        scan_binary(args.scan)
        return
    if args.write or len(sys.argv) == 1:
        out_path = os.path.abspath(args.out)
        generate_header(out_path)
        print(f"Wrote {out_path}")


if __name__ == "__main__":
    main()
