import os
import shutil
import subprocess
import sys
import tempfile
import zipfile
import lief


def inject_apk(apk_path, so_path, output_path):
    with tempfile.TemporaryDirectory() as tmp:
        with zipfile.ZipFile(apk_path, "r") as zf:
            zf.extractall(tmp)

        lib_dir = os.path.join(tmp, "lib", "arm64-v8a")
        if not os.path.isdir(lib_dir):
            raise RuntimeError("lib/arm64-v8a directory not found in APK")

        roblox_so = os.path.join(lib_dir, "libroblox.so")
        if not os.path.isfile(roblox_so):
            raise RuntimeError("lib/arm64-v8a/libroblox.so not found in APK")

        shutil.copy2(so_path, os.path.join(lib_dir, "libaetheric.so"))

        elf = lief.ELF.parse(roblox_so)
        if elf is None:
            raise RuntimeError("Failed to parse libroblox.so")
        if "libaetheric.so" not in [lib.name for lib in elf.libraries]:
            elf.add_library("libaetheric.so")
        elf.write(roblox_so)

        unaligned = output_path + ".unaligned.apk"
        with zipfile.ZipFile(unaligned, "w", zipfile.ZIP_DEFLATED) as zout:
            for root_dir, _, files in os.walk(tmp):
                for file in files:
                    full_path = os.path.join(root_dir, file)
                    rel_path = os.path.relpath(full_path, tmp).replace("\\", "/")
                    compress = zipfile.ZIP_STORED if rel_path.endswith((".so", ".arsc")) else zipfile.ZIP_DEFLATED
                    zout.write(full_path, rel_path, compress_type=compress)

        zipalign = shutil.which("zipalign")
        apksigner = shutil.which("apksigner")
        if zipalign and apksigner:
            subprocess.run([zipalign, "-f", "4", unaligned, output_path], check=True)
            os.remove(unaligned)
            keystore = os.path.join(os.path.dirname(os.path.abspath(__file__)), "debug.keystore")
            if os.path.isfile(keystore):
                subprocess.run([
                    apksigner, "sign",
                    "--ks", keystore,
                    "--ks-pass", "pass:android",
                    "--key-pass", "pass:android",
                    output_path,
                ], check=True)
        else:
            shutil.move(unaligned, output_path)


if __name__ == "__main__":
    if len(sys.argv) < 2:
        print("Usage: python inject.py <input.apk> [output.apk]")
        sys.exit(1)

    script_dir = os.path.dirname(os.path.abspath(__file__))
    in_apk = os.path.abspath(sys.argv[1])
    out_apk = (
        os.path.abspath(sys.argv[2])
        if len(sys.argv) >= 3
        else os.path.join(os.path.dirname(in_apk), "Roblox-Aetheric.apk")
    )
    so_file = os.path.join(script_dir, "libaetheric.so")
    if not os.path.isfile(so_file):
        raise RuntimeError(f"Missing {so_file}; run build.ps1 first")

    inject_apk(in_apk, so_file, out_apk)
    print(f"Created: {out_apk}")
