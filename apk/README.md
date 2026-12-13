# Aetheric Android (`apk/`)

Android port scaffold targeting `Roblox.apk` (`2.749.1427`, `arm64-v8a`).

## Verified `libroblox.so` (`2.749.1427`) Offsets
- `whsjVtable`: `0x64C59C0`
- `whsjScriptContext`: `0x1B0`
- `whsjStepSlot`: `9`
- `luaStateCi`: `0x38`, `luaStateGlobal`: `0x48`, `luaStateBase`: `0x58`, `luaStateTop`: `0x60`
- Luau C API: `luaPushValue` (`0x22256EC`), `luaSetField` (`0x22257C8`), `luaSetTop` (`0x2226330`), `luaPushCClosureK` (`0x2226908`), `luaPushString` (`0x2227570`), `luaPushInteger` (`0x222DD6C`), `luaPushBoolean` (`0x230EF3C`), `luaXMove` (`0x23AAF88`), `dbGetInfo` (`0x40A75F0`), `task.spawn` (`0x23AAE70`)

## Build Prerequisites
- **Android NDK** (for `android.toolchain.cmake` + bionic headers/libs)
- **Android SDK Build-Tools** (`zipalign`, `apksigner`) for aligning and signing `Roblox-Aetheric.apk`
