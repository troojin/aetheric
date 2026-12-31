import argparse
import json
import os
import re
import sys
import tempfile
import types
import zipfile

here = os.path.dirname(os.path.abspath(__file__))
root = os.path.dirname(here)
src = open(os.path.join(here, "offsets_sig.py"), encoding="utf8").read().split("p = argparse.ArgumentParser()")[0]
sig = types.ModuleType("sig")
exec(src, sig.__dict__)

PLAT = {
    "ios": ("Payload/Roblox.app/Frameworks/RobloxLib.framework/RobloxLib", os.path.join(root, "ipa", "src", "config", "Offsets.h")),
    "apk": ("lib/arm64-v8a/libroblox.so", os.path.join(root, "apk", "src", "config", "Offsets.h")),
}

CHECKS = {
    "luaType": [r"ldr w0, \[x\d+, #0xc\]"],
    "luaIsCFunction": [r"cmp w\d+, #7", r"ldrb w\d+, \[x\d+, #ISC\]"],
    "luaIsLFunction": [r"cmp w\d+, #7", r"ldrb w\d+, \[x\d+, #ISC\]"],
    "luaToNumberX": [r"ldr d0, \[x\d+\]", r"str w\d+, \[x\d+\]"],
    "luaToIntegerX": [r"fcvtzs w0, d0", r"str w\d+, \[x\d+\]"],
    "luaPushLightUserdata": [r"mov w\d+, #2$"],
    "luaPushNumber": [r"mov w\d+, #3$"],
    "luaPushInteger": [r"mov w\d+, #3$"],
    "luaPushLString": [r"mov w\d+, #5$"],
    "luaCreateTable": [r"mov w\d+, #6$"],
    "luaPushCClosureK": [r"mov w\d+, #7$"],
    "luaPushThread": [r"mov w\d+, #9$"],
}


def extract(container, member, out):
    z = zipfile.ZipFile(container)
    open(out, "wb").write(z.read(member))


def tables(header):
    return re.findall(r"static constexpr VersionOffsets (\w+) = \{\s*\"([\d.]+)\"", header)


def newest(header):
    t = tables(header)
    return max(t, key=lambda x: tuple(int(p) for p in x[1].split(".")))


def verify(binary, header_text, table):
    from capstone import Cs, CS_ARCH_ARM64, CS_MODE_ARM
    d, segs = sig.load_image(binary)
    cs = Cs(CS_ARCH_ARM64, CS_MODE_ARM)
    vals = dict(sig.parse_table(header_text, table))
    bad = []
    for name, need in CHECKS.items():
        v = vals.get(name)
        if not v or not re.fullmatch(r"0x[0-9A-Fa-f]+", v) or int(v, 16) == 0:
            bad.append((name, "unset"))
            continue
        r = int(v, 16)
        o = sig.rva_to_off(segs, r)
        if o is None:
            bad.append((name, "outside image"))
            continue
        text = []
        for i in cs.disasm(d[o:o + 480], r):
            text.append(i.mnemonic + " " + i.op_str)
            if i.mnemonic == "ret":
                break
        blob = "\n".join(text)
        isc = vals.get("closureIsC", "0x3")
        isc = (lambda v: str(v) if v < 10 else hex(v))(int(isc, 16)) if re.fullmatch(r"0x[0-9A-Fa-f]+", isc) else "3"
        need = [n.replace("#ISC", "#" + isc) for n in need]
        miss = [n for n in need if not re.search(n, blob, re.M)]
        if miss:
            bad.append((name, "missing " + " | ".join(miss)))
    return bad


def main():
    p = argparse.ArgumentParser()
    p.add_argument("platform", choices=list(PLAT))
    p.add_argument("old", help="old ipa/apk the newest table was made for")
    p.add_argument("new", help="new ipa/apk")
    p.add_argument("--version", required=True, help="new short version like 2.751.1234")
    p.add_argument("--no-verify", action="store_true")
    a = p.parse_args()

    member, header_path = PLAT[a.platform]
    work = tempfile.mkdtemp(prefix="aeth_off_")
    ob = os.path.join(work, "old.bin")
    nb = os.path.join(work, "new.bin")
    extract(a.old, member, ob)
    extract(a.new, member, nb)

    header = open(header_path, encoding="utf8", newline="").read()
    text = header.replace("\r\n", "\n")
    base, bver = newest(text)
    major = a.version.split(".")
    new_name = "kOffsets" + major[0][-1] + major[1]
    if new_name in [t[0] for t in tables(text)]:
        sys.exit("%s already exists in %s" % (new_name, header_path))

    res_path = os.path.join(work, "map.json")
    sig.cmd_anchored(types.SimpleNamespace(old=ob, header=header_path, table=base, new=nb, out=res_path, verify=True))
    sig.cmd_patch(types.SimpleNamespace(header=header_path, base=base, new=new_name, result=res_path, version=a.version))

    text2 = open(header_path, encoding="utf8", newline="").read()
    nl = "\r\n" if "\r\n" in text2 else "\n"
    t2 = text2.replace("\r\n", "\n")
    key = "        if (strncmp(shortVersion, "
    k = t2.index(key)
    pre = "%s.%s." % (a.version.split(".")[0], a.version.split(".")[1])
    t2 = t2[:k] + '        if (strncmp(shortVersion, "%s", %d) == 0) return &%s;\n' % (pre, len(pre), new_name) + t2[k:]
    t2 = t2.replace("    return &" + base + ";\n}", "    return &" + new_name + ";\n}")
    open(header_path, "w", encoding="utf8", newline="").write(t2.replace("\n", nl))

    found = json.load(open(res_path))["found"]
    allv = sig.parse_table(t2, new_name)
    unset = [n for n, v in allv if v in ("0x0", "0") and n not in found]
    print("table %s written to %s" % (new_name, header_path))
    print("mapped:", len(found), " still zero (fill by hand):", ", ".join(unset) if unset else "none")

    if not a.no_verify:
        try:
            bad = verify(nb, t2, new_name)
        except ImportError:
            print("capstone missing, skipped shape checks (pip install capstone)")
            bad = []
        if bad:
            print("SHAPE CHECK FAILED (wrong or shifted offsets, fix these before building):")
            for n, why in bad:
                print("  ", n, why)
        else:
            print("shape checks passed")
    print("work dir:", work)


main()
