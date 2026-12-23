import argparse
import json
import os
import re
import struct
import sys
import zipfile

SIG_LEN = int(os.environ.get("SIG_LEN", "40"))
MIN_RUN = 12

TYPES = r"(?:uintptr_t|uint32_t|uint64_t|int|size_t|bool|const\s+char\s*\*)"


def load_image(path):
    d = open(path, "rb").read()
    if d[:4] == b"\x7fELF":
        phoff = struct.unpack_from("<Q", d, 0x20)[0]
        phentsize, phnum = struct.unpack_from("<HH", d, 0x36)
        segs = []
        for i in range(phnum):
            t, fl, off, va, pa, fsz, msz, al = struct.unpack_from("<IIQQQQQQ", d, phoff + i * phentsize)
            if t == 1:
                segs.append((va, off, fsz, bool(fl & 1)))
        return d, segs
    if struct.unpack_from("<I", d, 0)[0] == 0xFEEDFACF:
        ncmds = struct.unpack_from("<I", d, 16)[0]
        p = 32
        segs = []
        for _ in range(ncmds):
            cmd, sz = struct.unpack_from("<II", d, p)
            if cmd == 0x19:
                name = d[p + 8:p + 24].split(b"\0")[0]
                va, vsz, off, fsz = struct.unpack_from("<QQQQ", d, p + 24)
                init = struct.unpack_from("<I", d, p + 60)[0]
                segs.append((va, off, fsz, bool(init & 4) or name == b"__TEXT"))
            p += sz
        return d, segs
    raise SystemExit("unsupported binary")


def rva_to_off(segs, rva):
    for va, off, fsz, x in segs:
        if va <= rva < va + fsz:
            return off + rva - va
    return None


def off_to_rva(segs, o):
    for va, off, fsz, x in segs:
        if off <= o < off + fsz:
            return va + o - off
    return None


def is_exec(segs, rva):
    for va, off, fsz, x in segs:
        if va <= rva < va + fsz:
            return x
    return False


def mask_words(d, o, n):
    ws = list(struct.unpack_from("<%dI" % n, d, o))
    out = []
    for i, w in enumerate(ws):
        m = 0xFFFFFFFF
        top6 = w >> 26
        if top6 in (0x05, 0x25):
            m = 0xFC000000
        elif (w & 0x9F000000) in (0x90000000, 0x10000000):
            m = 0x9F00001F
        elif (w & 0x3B000000) == 0x18000000:
            m = 0xFF00001F
        elif (w & 0xFF000010) == 0x54000000:
            m = 0xFF00001F
        elif (w & 0x7E000000) == 0x34000000:
            m = 0xFF00001F
        elif (w & 0x7E000000) == 0x36000000:
            m = 0xFFF8001F
        elif (w & 0xFFC00000) == 0x91000000 and i > 0 and (ws[i - 1] & 0x9F000000) == 0x90000000:
            m = 0xFFC003FF
        elif (w & 0x3B000000) == 0x39000000 and i > 0 and (ws[i - 1] & 0x9F000000) == 0x90000000:
            m = 0xFFC003FF
        out.append((w & m, m))
    return out


def sig_bytes(words):
    pat = b"".join(struct.pack("<I", v) for v, m in words)
    msk = b"".join(struct.pack("<I", m) for v, m in words)
    return pat, msk


def best_anchor(pat, msk):
    best = (0, 0)
    i = 0
    n = len(pat)
    while i < n:
        if msk[i] == 0xFF:
            j = i
            while j < n and msk[j] == 0xFF:
                j += 1
            if j - i > best[1] - best[0]:
                best = (i, j)
            i = j
        else:
            i += 1
    return best


def parse_table(header, table):
    st = header[header.index("struct VersionOffsets"):]
    st = st[:st.index("};")]
    names = re.findall(r"^\s*" + TYPES + r"\s*(\w+);", st, re.M)
    i = header.index(table + " = {")
    body = header[header.index("{", i) + 1:header.index("};", i)]
    body = re.sub(r"//[^\n]*", "", body)
    vals = [v.strip() for v in body.split(",") if v.strip()]
    if len(names) != len(vals):
        raise SystemExit("field/value count mismatch %d/%d" % (len(names), len(vals)))
    return list(zip(names, vals))


def cmd_gen(a):
    d, segs = load_image(a.binary)
    header = open(a.header, encoding="utf8").read()
    out = {}
    skipped = []
    for name, v in parse_table(header, a.table):
        if not re.fullmatch(r"0x[0-9A-Fa-f]+", v):
            continue
        rva = int(v, 16)
        o = rva_to_off(segs, rva)
        if rva < 0x10000 or o is None or not is_exec(segs, rva) or rva & 3:
            continue
        words = mask_words(d, o, SIG_LEN)
        pat, msk = sig_bytes(words)
        out[name] = {"rva": rva, "pat": pat.hex(), "mask": msk.hex()}
    json.dump(out, open(a.out, "w"), indent=1)
    print("signatures:", len(out))


def find_all(d, rs, re_, pat, msk, a, b):
    anchor = pat[a:b]
    hits = []
    pos = rs
    while True:
        k = d.find(anchor, pos, re_)
        if k < 0:
            break
        s = k - a
        pos = k + 1
        if s < rs or s & 3 or s + len(pat) > len(d):
            continue
        ok = True
        for t in range(0, len(pat), 4):
            w = struct.unpack_from("<I", d, s + t)[0]
            m = struct.unpack_from("<I", msk, t)[0]
            if (w & m) != struct.unpack_from("<I", pat, t)[0]:
                ok = False
                break
        if ok:
            hits.append(s)
    return hits


def cmd_find(a):
    d, segs = load_image(a.binary)
    sigs = json.load(open(a.sigs))
    xs = [(off, off + fsz) for va, off, fsz, x in segs if x]
    res = {}
    for name, s in sigs.items():
        pat = bytes.fromhex(s["pat"])
        msk = bytes.fromhex(s["mask"])
        pw = struct.unpack("<%dI" % (len(pat) // 4), pat)
        mw = struct.unpack("<%dI" % (len(msk) // 4), msk)
        a0, b0 = best_anchor(pat, msk)
        hits = []
        if b0 - a0 >= MIN_RUN:
            for rs, re_ in xs:
                hits += find_all(d, rs, re_, pat, msk, a0, b0)
        hits = sorted(set(hits))
        res[name] = [off_to_rva(segs, h) for h in hits]
    ok = {k: v[0] for k, v in res.items() if len(v) == 1}
    amb = {k: v for k, v in res.items() if len(v) > 1}
    miss = [k for k, v in res.items() if not v]
    moved = {k: (sigs[k]["rva"], v) for k, v in ok.items() if v != sigs[k]["rva"]}
    print("found %d  ambiguous %d  missing %d  moved %d  of %d" % (len(ok), len(amb), len(miss), len(moved), len(sigs)))
    if amb:
        print("ambiguous:", ", ".join(sorted(amb)))
    if miss:
        print("missing:", ", ".join(sorted(miss)))
    if a.out:
        json.dump({"found": {k: hex(v) for k, v in ok.items()}, "ambiguous": {k: [hex(x) for x in v] for k, v in amb.items()}, "missing": miss}, open(a.out, "w"), indent=1)


def cmd_patch(a):
    res = json.load(open(a.result))["found"]
    header = open(a.header, encoding="utf8", newline="").read()
    nl = "\r\n" if "\r\n" in header else "\n"
    src = header.replace("\r\n", "\n")
    names = [n for n, v in parse_table(src, a.base)]
    i = src.index(a.base + " = {")
    j = src.index("};", i)
    body = src[src.index("{", i) + 1:j]
    lines = body.split("\n")
    idx = 0
    out = []
    for ln in lines:
        code = re.sub(r"//.*", "", ln)
        parts = [p for p in code.split(",") if p.strip()]
        if parts and idx < len(names):
            for p in parts:
                n = names[idx]
                if n in res and re.fullmatch(r"\s*0x[0-9A-Fa-f]+\s*", p):
                    ln = ln.replace(p.strip(), res[n].upper().replace("0X", "0x"), 1)
                idx += 1
        elif parts:
            idx += len(parts)
        out.append(ln)
    new_body = "\n".join(out)
    block = "static constexpr VersionOffsets " + a.new + " = {" + new_body + "};\n\n"
    if a.version:
        block = block.replace(re.search(r'"[0-9.]+"', block).group(0), '"%s"' % a.version, 1)
    k = src.index("static constexpr VersionOffsets " + a.base)
    src = src[:k] + block + src[k:]
    open(a.header, "w", encoding="utf8", newline="").write(src.replace("\n", nl))
    print("added", a.new)


def cmd_extract(a):
    z = zipfile.ZipFile(a.container)
    os.makedirs(os.path.dirname(os.path.abspath(a.out)), exist_ok=True)
    open(a.out, "wb").write(z.read(a.member))
    print("wrote", a.out)


p = argparse.ArgumentParser()
sp = p.add_subparsers(dest="c", required=True)
g = sp.add_parser("gen")
g.add_argument("binary")
g.add_argument("header")
g.add_argument("table")
g.add_argument("out")
g.set_defaults(f=cmd_gen)
f = sp.add_parser("find")
f.add_argument("binary")
f.add_argument("sigs")
f.add_argument("--out")
f.set_defaults(f=cmd_find)
pt = sp.add_parser("patch")
pt.add_argument("header")
pt.add_argument("base")
pt.add_argument("new")
pt.add_argument("result")
pt.add_argument("--version")
pt.set_defaults(f=cmd_patch)
e = sp.add_parser("extract")
e.add_argument("container")
e.add_argument("member")
e.add_argument("out")
e.set_defaults(f=cmd_extract)
a = p.parse_args()
a.f(a)
