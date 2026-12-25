# Updating offsets after a Roblox update

Download the new Roblox ipa/apk, then one command does everything (offsets, build, inject, verify):

    python tools/roblox_update.py --ipa <new.ipa> --apk <new.apk>

It reads the version from the file, maps the offsets from the last build (remembered in `tools/last_roblox.json`),
runs the shape checks, builds, injects and verifies. Output goes next to the new file as `Roblox-Aetheric.ipa/.apk`.
It stops with a message if the shape checks fail. Upload to the CDN and commit yourself after.
Use `--ipa-version` / `--apk-version` if it cant read the version, `--old-ipa` / `--old-apk` to pick another base build.

An unknown Roblox version on iOS no longer falls back to the newest table, it says "not supported yet" instead of crashing.

The manual steps it runs, one platform at a time:

One command per platform. Needs `pip install capstone`.

    python tools/update_offsets.py ios <old roblox.ipa> <new roblox.ipa> --version 2.751.1234
    python tools/update_offsets.py apk <old roblox.apk> <new roblox.apk> --version 2.751.1234

It extracts RobloxLib / libroblox.so (arm64) from both, maps every offset in the newest table
of `ipa/src/config/Offsets.h` or `apk/src/config/Offsets.h` onto the new binary
(`offsets_sig.py anchored`, round trip verified), writes a new `kOffsetsNNNN` table, and adds it to
`findOffsetsForVersion`.

Then it runs shape checks on the Lua API offsets (type tags, tonumberx/tointegerx, iscfunction...).
If it prints SHAPE CHECK FAILED, those offsets are wrong even though they mapped, fix them first.
This is the check that would have caught luaToNumberX pointing at lua_rawequal.

Offsets listed under "still zero" were never mapped (getInstancePropsMap, findPropertyDescriptor on
current builds) and have to be found by hand. Anything that stays zero disables that feature only.

Then build: iOS `bash b.sh` + `python ipa/inject.py`, Android `apk/build.ps1` + `python apk/inject.py`.
