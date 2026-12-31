import plistlib
import struct
import sys
import zipfile

LC_LOAD_DYLIB = 0xC
LC_LOAD_WEAK_DYLIB = 0x80000018
LC_ID_DYLIB = 0xD


def dylibs(blob):
    if blob[:4] != b"\xcf\xfa\xed\xfe":
        return None
    n = struct.unpack_from("<I", blob, 16)[0]
    off = 32
    out = []
    for _ in range(n):
        cmd, size = struct.unpack_from("<II", blob, off)
        if cmd in (LC_LOAD_DYLIB, LC_LOAD_WEAK_DYLIB):
            no = struct.unpack_from("<I", blob, off + 8)[0]
            out.append(blob[off + no:off + size].split(b"\0")[0].decode())
        off += size
    return out


def main(path):
    z = zipfile.ZipFile(path)
    names = z.namelist()
    app = next(n.split("/")[1] for n in names if n.startswith("Payload/") and n.count("/") >= 2)
    base = f"Payload/{app}/"
    info = plistlib.loads(z.read(base + "Info.plist"))
    rows = []

    def check(label, ok, detail=""):
        rows.append(ok)
        print(("PASS " if ok else "FAIL ") + label + (f"  {detail}" if detail else ""))

    exe = info.get("CFBundleExecutable", "")
    check("bundle id is com.troojin.aetheric.ios", info.get("CFBundleIdentifier") == "com.troojin.aetheric.ios", info.get("CFBundleIdentifier", ""))
    check("display name is Aetheric", info.get("CFBundleDisplayName") == "Aetheric")
    schemes = [s for t in info.get("CFBundleURLTypes", []) for s in t.get("CFBundleURLSchemes", [])]
    check("aetheric:// url scheme registered", "aetheric" in schemes, ",".join(schemes))
    check("audio background mode", "audio" in info.get("UIBackgroundModes", []))
    dy = base + "Frameworks/troojinfromohio.dylib"
    check("troojinfromohio.dylib bundled", dy in names)
    if dy in names:
        d = z.read(dy)
        check("troojinfromohio.dylib is arm64 mach-o", d[:4] == b"\xcf\xfa\xed\xfe" and struct.unpack_from("<I", d, 4)[0] == 0x0100000C)
        for s in (b"auth/exchange", b"mode=app&ticket=", b"tryLoginExchange"):
            check(f"dylib contains {s.decode()}", s in d)
    main_bin = z.read(base + exe)
    refs = dylibs(main_bin)
    if refs is None:
        check("main executable is thin arm64 mach-o", False, "fat or unknown header")
    else:
        check("main executable loads troojinfromohio.dylib", any("troojinfromohio" in r for r in refs))
    check("embedded.mobileprovision absent or present (info only)", True, "present" if base + "embedded.mobileprovision" in names else "absent, needs re-sign")
    print()
    print("OK" if all(rows) else "PROBLEMS FOUND")
    return 0 if all(rows) else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
