# Override

Native iOS `UIKit` overlay tweak (`ModMenu.dylib`) built with LLVM for `arm64`, with an automated `.ipa` injector for sideloading on stock iOS.

## Structure

- [src/Tweak.mm](src/Tweak.mm) — Entry point constructor (`initModMenu`).
- `src/config/` — [Offsets.h](src/config/Offsets.h)
- `src/hooks/` — [Hooks.h](src/hooks/Hooks.h), [Hooks.mm](src/hooks/Hooks.mm)
- `src/fs/` — [VirtualFS.h](src/fs/VirtualFS.h), [VirtualFS.mm](src/fs/VirtualFS.mm)
- `src/menu/` — [OverrideMenu.h](src/menu/OverrideMenu.h), [OverrideMenu.mm](src/menu/OverrideMenu.mm)
- `src/runtime/`
  - `bridge/` — `OverrideLuaAPI.h`, `ScriptBridge.h`, `ScriptBridge.mm`
  - `env/` — `OverrideEnvAPI.h`, `OverrideEnvInternal.h`, `OverrideEnvAPI.mm`, `OverrideEnvLib.mm`, `OverrideEnvRoblox.mm`
  - `network/` — `OverrideNetworking.h`, `OverrideNetworking.mm`
- `src/ui/` — [ModMenuView.h](src/ui/ModMenuView.h), [ModMenuView.mm](src/ui/ModMenuView.mm)
- `preview/` — [override-preview.html](preview/override-preview.html)
- `tools/` — [offsets.py](tools/offsets.py)
- [build.bat](build.bat) / [build.ps1](build.ps1) / [inject.py](inject.py) — Windows LLVM build and `.ipa` injection pipeline.

## Building & Injecting on Windows

```powershell
.\build.bat "C:\path\to\app.ipa"
```

This compiles `ModMenu.dylib`, copies `ModMenu.dylib` and `CydiaSubstrate.framework` into `Payload/<App>.app/Frameworks/`, adds `LC_LOAD_DYLIB`, and outputs `<app>-Override.ipa`.
