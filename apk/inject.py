import glob
import os
import shutil
import struct
import subprocess
import sys
import tempfile
import zipfile


def _decode_u8_len(buf, pos):
    v = buf[pos]
    if v & 0x80:
        return ((v & 0x7F) << 8) | buf[pos + 1], pos + 2
    return v, pos + 1


def _encode_u8_len(val):
    if val >= 0x80:
        return bytes([0x80 | ((val >> 8) & 0x7F), val & 0xFF])
    return bytes([val])


def _decode_u16_len(buf, pos):
    v = struct.unpack_from("<H", buf, pos)[0]
    if v & 0x8000:
        lo = struct.unpack_from("<H", buf, pos + 2)[0]
        return ((v & 0x7FFF) << 16) | lo, pos + 4
    return v, pos + 2


def _encode_u16_len(val):
    if val >= 0x8000:
        return struct.pack("<HH", 0x8000 | ((val >> 16) & 0x7FFF), val & 0xFFFF)
    return struct.pack("<H", val)


def patch_axml_package(data, old_pkg, new_pkg, extra_replacements=None):
    res_type, res_hdr_size, _ = struct.unpack_from("<HHI", data, 0)
    if res_type != 0x0003 or res_hdr_size != 8:
        raise RuntimeError("Invalid AndroidManifest.xml AXML header")

    sp_type, sp_hdr_size, sp_chunk_size, str_count, style_count, flags, strings_start, styles_start = struct.unpack_from("<HHIIIIII", data, 8)
    if sp_type != 0x0001:
        raise RuntimeError("Invalid AXML string pool chunk")

    is_utf8 = bool(flags & 0x100)
    offsets_pos = 8 + sp_hdr_size
    str_offsets = list(struct.unpack_from(f"<{str_count}I", data, offsets_pos))
    style_offsets_bytes = data[offsets_pos + 4 * str_count : offsets_pos + 4 * str_count + 4 * style_count]

    strings_base = 8 + strings_start
    strings = []
    for off in str_offsets:
        p = strings_base + off
        if is_utf8:
            _, p = _decode_u8_len(data, p)
            byte_len, p = _decode_u8_len(data, p)
            strings.append(data[p : p + byte_len].decode("utf-8", errors="replace"))
        else:
            char_len, p = _decode_u16_len(data, p)
            strings.append(data[p : p + char_len * 2].decode("utf-16-le", errors="replace"))

    exact_or_suffixes = set()
    if old_pkg and new_pkg:
        exact_or_suffixes = {
            old_pkg,
            old_pkg + ".permission.CONFIGURATION",
            old_pkg + ".DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION",
            old_pkg + ".androidx-startup",
            old_pkg + ".ShellConfigurationProvider",
            old_pkg + ".fileprovider",
            old_pkg + ".persona.provider",
            old_pkg + ".firebaseinitprovider",
            old_pkg + ".gmasdk.isolate.init",
            old_pkg + ".personasdk.isolate.init",
            old_pkg + ".calling",
        }
    rep_map = dict(extra_replacements or {})

    patched = []
    for s in strings:
        if s in rep_map:
            patched.append(rep_map[s])
        elif s in exact_or_suffixes:
            patched.append(new_pkg + s[len(old_pkg):])
        else:
            patched.append(s)

    new_str_offsets = []
    new_str_blob = bytearray()
    for s in patched:
        new_str_offsets.append(len(new_str_blob))
        if is_utf8:
            raw = s.encode("utf-8")
            new_str_blob.extend(_encode_u8_len(len(s)))
            new_str_blob.extend(_encode_u8_len(len(raw)))
            new_str_blob.extend(raw)
            new_str_blob.append(0)
        else:
            raw = s.encode("utf-16-le")
            new_str_blob.extend(_encode_u16_len(len(raw) // 2))
            new_str_blob.extend(raw)
            new_str_blob.extend(b"\x00\x00")

    while len(new_str_blob) % 4 != 0:
        new_str_blob.append(0)

    styles_blob = data[8 + styles_start : 8 + sp_chunk_size] if style_count > 0 and styles_start > 0 else b""
    new_strings_start = sp_hdr_size + 4 * str_count + 4 * style_count
    new_styles_start = (new_strings_start + len(new_str_blob)) if style_count > 0 and styles_start > 0 else 0
    new_sp_chunk_size = new_strings_start + len(new_str_blob) + len(styles_blob)

    rest = data[8 + sp_chunk_size:]
    new_total_size = 8 + new_sp_chunk_size + len(rest)

    out = bytearray()
    out.extend(struct.pack("<HHI", res_type, res_hdr_size, new_total_size))
    out.extend(struct.pack("<HHIIIIII", sp_type, sp_hdr_size, new_sp_chunk_size, str_count, style_count, flags, new_strings_start, new_styles_start))
    out.extend(struct.pack(f"<{str_count}I", *new_str_offsets))
    out.extend(style_offsets_bytes)
    out.extend(new_str_blob)
    out.extend(styles_blob)
    out.extend(rest)
    return bytes(out)


def patch_resources_arsc_package(data, old_pkg, new_pkg):
    if len(data) < 12:
        return data
    tbl_type, tbl_hdr_size, tbl_size = struct.unpack_from("<HHI", data, 0)
    if tbl_type != 0x0002:
        return data
    old_u16 = old_pkg.encode("utf-16-le")
    new_u16 = new_pkg.encode("utf-16-le")
    if len(new_u16) >= 256:
        raise RuntimeError("New package name exceeds 128 UTF-16 chars")
    out = bytearray(data)
    pos = tbl_hdr_size
    while pos + 8 <= len(out):
        ctype, chdr_size, csize = struct.unpack_from("<HHI", out, pos)
        if csize < 8 or pos + csize > len(out):
            break
        if ctype == 0x0200 and chdr_size >= 284 and pos + 268 <= len(out):
            name_off = pos + 12
            raw_name = bytes(out[name_off : name_off + 256])
            if raw_name.startswith(old_u16 + b"\x00\x00"):
                out[name_off : name_off + 256] = new_u16.ljust(256, b"\x00")
        pos += csize
    return bytes(out)


def patch_elf_needed_inplace(so_path, lib_name):
    with open(so_path, "rb") as f:
        data = bytearray(f.read())

    if data[:4] != b"\x7fELF" or data[4] != 2 or data[5] != 1:
        raise RuntimeError("Expected 64-bit little-endian ELF")

    e_phoff = struct.unpack_from("<Q", data, 32)[0]
    e_phentsize, e_phnum = struct.unpack_from("<HH", data, 54)
    e_shoff = struct.unpack_from("<Q", data, 40)[0]
    e_shentsize, e_shnum, e_shstrndx = struct.unpack_from("<HHH", data, 58)

    dyn_off = None
    dyn_size = None
    load_segs = []
    for i in range(e_phnum):
        p = e_phoff + i * e_phentsize
        p_type, p_flags, p_offset, p_vaddr, _, p_filesz, p_memsz, _ = struct.unpack_from("<IIQQQQQQ", data, p)
        if p_type == 1:
            load_segs.append((p_offset, p_vaddr, p_filesz))
        elif p_type == 2:
            dyn_off = p_offset
            dyn_size = p_filesz

    if dyn_off is None:
        raise RuntimeError("PT_DYNAMIC not found")

    def vaddr_to_off(va):
        for off, v, sz in load_segs:
            if v <= va < v + sz:
                return off + (va - v)
        raise RuntimeError(f"Cannot map vaddr {hex(va)}")

    strtab_va = None
    strsz = None
    needed_offsets = []
    soname_pos = None
    flags1_pos = None
    strsz_pos = None

    for off in range(dyn_off, dyn_off + dyn_size, 16):
        d_tag, d_val = struct.unpack_from("<qQ", data, off)
        if d_tag == 0:
            break
        elif d_tag == 1:
            needed_offsets.append(d_val)
        elif d_tag == 5:
            strtab_va = d_val
        elif d_tag == 10:
            strsz = d_val
            strsz_pos = off
        elif d_tag == 14:
            soname_pos = off
        elif d_tag == 0x6FFFFFFB:
            flags1_pos = off

    if strtab_va is None or strsz is None or strsz_pos is None:
        raise RuntimeError("Missing DT_STRTAB or DT_STRSZ")

    strtab_off = vaddr_to_off(strtab_va)
    for noff in needed_offsets:
        end = data.find(b"\x00", strtab_off + noff)
        if data[strtab_off + noff : end].decode("utf-8", errors="ignore") == lib_name:
            return

    lib_bytes = lib_name.encode("utf-8") + b"\x00"
    shstr_off = struct.unpack_from("<Q", data, e_shoff + e_shstrndx * e_shentsize + 24)[0]

    rela_plt_end = None
    rodata_start = None
    for i in range(e_shnum):
        s = e_shoff + i * e_shentsize
        sh_name, _, _, sh_addr, sh_offset, sh_size = struct.unpack_from("<IIQQQQ", data, s)
        nend = data.find(b"\x00", shstr_off + sh_name)
        sname = data[shstr_off + sh_name : nend].decode("utf-8", errors="ignore")
        if sname == ".rela.plt":
            rela_plt_end = sh_offset + sh_size
        elif sname == ".rodata":
            rodata_start = sh_offset

    if not rela_plt_end or not rodata_start or rodata_start - rela_plt_end < len(lib_bytes):
        raise RuntimeError("Insufficient zero padding after .rela.plt for DT_NEEDED string")

    pad_off = (rela_plt_end + 7) & ~7
    if pad_off + len(lib_bytes) > rodata_start or any(b != 0 for b in data[pad_off : pad_off + len(lib_bytes)]):
        raise RuntimeError("Padding after .rela.plt is not empty")

    target_slot = flags1_pos if flags1_pos is not None else soname_pos
    if target_slot is None:
        raise RuntimeError("No replaceable .dynamic slot found")

    data[pad_off : pad_off + len(lib_bytes)] = lib_bytes
    new_str_offset = pad_off - strtab_off
    new_strsz = (pad_off + len(lib_bytes)) - strtab_off
    struct.pack_into("<Q", data, strsz_pos + 8, new_strsz)
    struct.pack_into("<qQ", data, target_slot, 1, new_str_offset)

    with open(so_path, "wb") as f:
        f.write(data)


def find_sdk_tool(name):
    found = shutil.which(name)
    if found:
        return found
    local_app = os.environ.get("LOCALAPPDATA", "")
    sdk_root = os.environ.get("ANDROID_SDK_ROOT") or os.environ.get("ANDROID_HOME") or os.path.join(local_app, "Android", "Sdk")
    if sdk_root and os.path.isdir(sdk_root):
        candidates = sorted(glob.glob(os.path.join(sdk_root, "build-tools", "*", f"{name}*")), reverse=True)
        for c in candidates:
            if os.path.isfile(c) and c.lower().endswith((".exe", ".bat", "")):
                return c
    return None


def find_javac():
    found = shutil.which("javac")
    if found:
        return found
    candidates = [
        r"C:\Program Files\Android\Android Studio\jbr\bin\javac.exe",
        r"C:\Program Files\Android\Android Studio\jre\bin\javac.exe",
    ]
    for c in candidates:
        if os.path.isfile(c):
            return c
    return None


def find_android_jar():
    local_app = os.environ.get("LOCALAPPDATA", "")
    sdk_root = os.environ.get("ANDROID_SDK_ROOT") or os.environ.get("ANDROID_HOME") or os.path.join(local_app, "Android", "Sdk")
    if sdk_root and os.path.isdir(sdk_root):
        candidates = sorted(glob.glob(os.path.join(sdk_root, "platforms", "android-*", "android.jar")), reverse=True)
        for c in candidates:
            if os.path.isfile(c):
                return c
    return None


def build_loader_dex(work_dir):
    javac = find_javac()
    d8 = find_sdk_tool("d8")
    android_jar = find_android_jar()
    if not javac or not d8 or not android_jar:
        raise RuntimeError(f"Missing DEX build tools (javac={javac}, d8={d8}, android_jar={android_jar})")

    stub_src = os.path.join(work_dir, "stub_src", "androidx", "core", "app")
    app_src = os.path.join(work_dir, "app_src", "androidx", "core", "app")
    stub_cls = os.path.join(work_dir, "stub_cls")
    app_cls = os.path.join(work_dir, "app_cls")
    dex_out = os.path.join(work_dir, "dex_out")
    for d in (stub_src, app_src, stub_cls, app_cls, dex_out):
        os.makedirs(d, exist_ok=True)

    stub_java = os.path.join(stub_src, "CoreComponentFactory.java")
    with open(stub_java, "w", encoding="utf-8") as f:
        f.write(
            "package androidx.core.app;\n"
            "import android.app.AppComponentFactory;\n"
            "public class CoreComponentFactory extends AppComponentFactory {}\n"
        )

    app_java = os.path.join(app_src, "AethericAppFactory.java")
    with open(app_java, "w", encoding="utf-8") as f:
        f.write(
            "package androidx.core.app;\n"
            "public class AethericAppFactory extends CoreComponentFactory {\n"
            "    static {\n"
            "        try {\n"
            "            System.loadLibrary(\"aetheric\");\n"
            "        } catch (Throwable t) {\n"
            "            android.util.Log.e(\"Aetheric\", \"loadLibrary aetheric failed\", t);\n"
            "        }\n"
            "    }\n"
            "}\n"
        )

    subprocess.run(
        [javac, "--release", "8", "-cp", android_jar, "-d", stub_cls, stub_java],
        check=True,
    )
    cp = android_jar + os.pathsep + stub_cls
    subprocess.run(
        [javac, "--release", "8", "-cp", cp, "-d", app_cls, app_java],
        check=True,
    )
    class_file = os.path.join(app_cls, "androidx", "core", "app", "AethericAppFactory.class")
    subprocess.run(
        [d8, "--release", "--min-api", "26", "--lib", android_jar, "--output", dex_out, class_file],
        check=True,
    )
    dex_path = os.path.join(dex_out, "classes.dex")
    if not os.path.isfile(dex_path):
        raise RuntimeError("d8 did not produce classes.dex")
    return dex_path


def find_keytool():
    found = shutil.which("keytool")
    if found:
        return found
    candidates = [
        r"C:\Program Files\Android\Android Studio\jbr\bin\keytool.exe",
        r"C:\Program Files\Android\Android Studio\jre\bin\keytool.exe",
    ]
    for c in candidates:
        if os.path.isfile(c):
            return c
    return None


def ensure_keystore(keystore_path):
    if os.path.isfile(keystore_path):
        return True
    keytool = find_keytool()
    if not keytool:
        return False
    subprocess.run([
        keytool, "-genkeypair", "-v",
        "-keystore", keystore_path,
        "-storepass", "android",
        "-alias", "androiddebugkey",
        "-keypass", "android",
        "-keyalg", "RSA",
        "-keysize", "2048",
        "-validity", "10000",
        "-dname", "CN=Android Debug,O=Android,C=US",
    ], check=True)
    return os.path.isfile(keystore_path)


def inject_apk(apk_path, so_path, output_path, keep_package=False):
    with tempfile.TemporaryDirectory() as tmp:
        orig_compress = {}
        with zipfile.ZipFile(apk_path, "r") as zf:
            for info in zf.infolist():
                orig_compress[info.filename.replace("\\", "/")] = info.compress_type
            zf.extractall(tmp)

        lib_dir = os.path.join(tmp, "lib", "arm64-v8a")
        if not os.path.isdir(lib_dir):
            raise RuntimeError("lib/arm64-v8a directory not found in APK")

        roblox_so = os.path.join(lib_dir, "libroblox.so")
        if not os.path.isfile(roblox_so):
            raise RuntimeError("lib/arm64-v8a/libroblox.so not found in APK")

        shutil.copy2(so_path, os.path.join(lib_dir, "libaetheric.so"))

        with tempfile.TemporaryDirectory() as dex_work:
            loader_dex = build_loader_dex(dex_work)
            dex_idx = 2
            while os.path.isfile(os.path.join(tmp, f"classes{dex_idx}.dex")):
                dex_idx += 1
            shutil.copy2(loader_dex, os.path.join(tmp, f"classes{dex_idx}.dex"))

        manifest_path = os.path.join(tmp, "AndroidManifest.xml")
        factory_map = {
            "androidx.core.app.CoreComponentFactory": "androidx.core.app.AethericAppFactory",
        }
        if os.path.isfile(manifest_path):
            with open(manifest_path, "rb") as mf:
                manifest_bytes = mf.read()
            if keep_package:
                patched_manifest = patch_axml_package(manifest_bytes, "", "", extra_replacements=factory_map)
            else:
                patched_manifest = patch_axml_package(manifest_bytes, "com.roblox.client", "com.troojin.aetheric.apk", extra_replacements=factory_map)
            with open(manifest_path, "wb") as mf:
                mf.write(patched_manifest)

        if not keep_package:
            arsc_path = os.path.join(tmp, "resources.arsc")
            if os.path.isfile(arsc_path):
                with open(arsc_path, "rb") as af:
                    arsc_bytes = af.read()
                patched_arsc = patch_resources_arsc_package(arsc_bytes, "com.roblox.client", "com.troojin.aetheric.apk")
                with open(arsc_path, "wb") as af:
                    af.write(patched_arsc)

        lib_root = os.path.join(tmp, "lib")
        if os.path.isdir(lib_root):
            for entry in os.listdir(lib_root):
                if entry != "arm64-v8a":
                    abi_dir = os.path.join(lib_root, entry)
                    if os.path.isdir(abi_dir):
                        shutil.rmtree(abi_dir)

        unaligned = output_path + ".unaligned.apk"
        with zipfile.ZipFile(unaligned, "w", zipfile.ZIP_DEFLATED, compresslevel=1) as zout:
            for root_dir, _, files in os.walk(tmp):
                for file in files:
                    full_path = os.path.join(root_dir, file)
                    rel_path = os.path.relpath(full_path, tmp).replace("\\", "/")
                    if rel_path.startswith("META-INF/") and rel_path.upper().endswith((".SF", ".RSA", ".DSA", ".EC", "MANIFEST.MF")):
                        continue
                    if rel_path.endswith((".so", ".arsc")) or rel_path.startswith("assets/"):
                        compress = zipfile.ZIP_STORED
                    else:
                        compress = orig_compress.get(rel_path, zipfile.ZIP_DEFLATED)
                    zout.write(full_path, rel_path, compress_type=compress)

        zipalign = find_sdk_tool("zipalign")
        apksigner = find_sdk_tool("apksigner")
        if zipalign and apksigner:
            subprocess.run([zipalign, "-P", "16", "-f", "4", unaligned, output_path], check=True)
            os.remove(unaligned)
            keystore = os.path.join(os.path.dirname(os.path.abspath(__file__)), "debug.keystore")
            if ensure_keystore(keystore):
                subprocess.run([
                    apksigner, "sign",
                    "--ks", keystore,
                    "--ks-pass", "pass:android",
                    "--key-pass", "pass:android",
                    "--v1-signing-enabled", "true",
                    "--v2-signing-enabled", "true",
                    "--v3-signing-enabled", "true",
                    output_path,
                ], check=True)
        else:
            shutil.move(unaligned, output_path)


if __name__ == "__main__":
    args = [a for a in sys.argv[1:] if a != "--keep-package"]
    keep_pkg = "--keep-package" in sys.argv[1:]
    if len(args) < 1:
        print("Usage: python inject.py <input.apk> [output.apk] [--keep-package]")
        sys.exit(1)

    script_dir = os.path.dirname(os.path.abspath(__file__))
    in_apk = os.path.abspath(args[0])
    out_apk = (
        os.path.abspath(args[1])
        if len(args) >= 2
        else os.path.join(os.path.dirname(in_apk), "Roblox-Aetheric.apk")
    )
    so_file = os.path.join(script_dir, "libaetheric.so")
    if not os.path.isfile(so_file):
        raise RuntimeError(f"Missing {so_file}; run build.ps1 first")

    inject_apk(in_apk, so_file, out_apk, keep_package=keep_pkg)
    print(f"Created: {out_apk}")
