import os
import plistlib
import shutil
import sys
import tempfile
import zipfile
import lief


def inject_ipa(ipa_path, dylib_path, substrate_framework, output_path):
    with tempfile.TemporaryDirectory() as tmp:
        with zipfile.ZipFile(ipa_path, "r") as zf:
            zf.extractall(tmp)

        payload_dir = os.path.join(tmp, "Payload")
        app_dirs = [d for d in os.listdir(payload_dir) if d.endswith(".app")]
        if not app_dirs:
            raise RuntimeError("No .app bundle found inside Payload/")

        app_dir = os.path.join(payload_dir, app_dirs[0])
        plist_path = os.path.join(app_dir, "Info.plist")
        with open(plist_path, "rb") as f:
            info = plistlib.load(f)

        bg_modes = info.get("UIBackgroundModes")
        if not isinstance(bg_modes, list):
            bg_modes = []
        if "audio" not in bg_modes:
            bg_modes.append("audio")
            info["UIBackgroundModes"] = bg_modes
            with open(plist_path, "wb") as f:
                plistlib.dump(info, f)

        exe_name = info["CFBundleExecutable"]
        exe_path = os.path.join(app_dir, exe_name)

        frameworks_dir = os.path.join(app_dir, "Frameworks")
        os.makedirs(frameworks_dir, exist_ok=True)

        shutil.copy2(dylib_path, os.path.join(frameworks_dir, "ModMenu.dylib"))

        dst_substrate = os.path.join(frameworks_dir, "CydiaSubstrate.framework")
        if os.path.exists(dst_substrate):
            shutil.rmtree(dst_substrate)

        fat = lief.MachO.parse(exe_path)
        if fat is None:
            raise RuntimeError("Failed to parse Mach-O executable")

        load_name = "@executable_path/Frameworks/ModMenu.dylib"
        for binary in fat:
            existing = [lib.name for lib in binary.libraries]
            if load_name not in existing:
                binary.add_library(load_name)
        fat.write(exe_path)

        with zipfile.ZipFile(output_path, "w", zipfile.ZIP_DEFLATED) as zout:
            for root_dir, dirs, files in os.walk(tmp):
                for file in files:
                    full_path = os.path.join(root_dir, file)
                    rel_path = os.path.relpath(full_path, tmp).replace("\\", "/")
                    zout.write(full_path, rel_path)


if __name__ == "__main__":
    if len(sys.argv) < 2:
        print("Usage: python inject.py <input.ipa> [output.ipa]")
        sys.exit(1)

    script_dir = os.path.dirname(os.path.abspath(__file__))
    in_ipa = os.path.abspath(sys.argv[1])
    out_ipa = (
        os.path.abspath(sys.argv[2])
        if len(sys.argv) >= 3
        else os.path.splitext(in_ipa)[0] + "-Aetheric.ipa"
    )
    dylib = os.path.join(script_dir, "ModMenu.dylib")
    substrate = os.path.join(script_dir, "toolchain", "CydiaSubstrate.framework")

    inject_ipa(in_ipa, dylib, substrate, out_ipa)
    print(f"Created: {out_ipa}")
