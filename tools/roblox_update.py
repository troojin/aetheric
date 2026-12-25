import argparse
import json
import os
import plistlib
import re
import subprocess
import sys
import zipfile

here = os.path.dirname(os.path.abspath(__file__))
root = os.path.dirname(here)
state_path = os.path.join(here, "last_roblox.json")
state = json.load(open(state_path)) if os.path.exists(state_path) else {}


def run(cmd, cwd=root):
    print(">", " ".join(cmd))
    r = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True)
    out = r.stdout + r.stderr
    return r.returncode, out


def version_of(path, plat):
    if plat == "ios":
        z = zipfile.ZipFile(path)
        n = [x for x in z.namelist() if x.endswith(".app/Info.plist") and x.count("/") == 2][0]
        return plistlib.loads(z.read(n))["CFBundleShortVersionString"]
    m = re.search(r"(\d+\.\d{3}\.\d+)", os.path.basename(path))
    if m:
        return m.group(1)
    data = zipfile.ZipFile(path).read("AndroidManifest.xml")
    m = re.search(rb"(2\x00\.\x00(?:\d\x00){3}\.\x00(?:\d\x00)+)", data)
    return m.group(1).decode("utf-16le") if m else None


def has_table(header, ver):
    major = ver.split(".")
    name = "kOffsets" + major[0][-1] + major[1]
    text = open(header, encoding="utf8").read()
    return name in text


def do(plat, new, old, ver_arg):
    ver = ver_arg or version_of(new, plat)
    if not ver:
        sys.exit("cant read the version from %s, pass --%s-version" % (new, plat))
    header = os.path.join(root, "ipa" if plat == "ios" else "apk", "src", "config", "Offsets.h")
    print("== %s %s" % (plat, ver))
    if has_table(header, ver):
        print("table for this version already exists, skipping the offset mapping")
    else:
        old = old or state.get(plat)
        if not old or not os.path.exists(old):
            sys.exit("need the old %s the newest table was made for, pass --old-%s" % (plat, plat))
        code, out = run([sys.executable, os.path.join(here, "update_offsets.py"), plat, old, new, "--version", ver])
        print(out)
        if code or "SHAPE CHECK FAILED" in out:
            sys.exit("offsets are wrong, fix the ones listed above by hand then run again")
    if plat == "ios":
        code, out = run(["bash", os.path.join(root, "ipa", "build.sh")])
        if "BUILD_OK" not in out:
            print(out[-3000:])
            sys.exit("ios build failed")
        dest = os.path.join(os.path.dirname(new), "Roblox-Aetheric.ipa")
        code, out = run([sys.executable, os.path.join(root, "ipa", "inject.py"), new, dest])
        print(out[-300:])
        code, out = run([sys.executable, os.path.join(root, "ipa", "tools", "verify_ipa.py"), dest])
        print(out[-300:])
    else:
        code, out = run(["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", "build.ps1"], os.path.join(root, "apk"))
        if code or "Built:" not in out:
            print(out[-3000:])
            sys.exit("android build failed")
        dest = os.path.join(os.path.dirname(new), "Roblox-Aetheric.apk")
        code, out = run([sys.executable, os.path.join(root, "apk", "inject.py"), new, dest])
        print(out[-300:])
    state[plat] = new
    json.dump(state, open(state_path, "w"), indent=1)
    print("done: %s" % dest)


p = argparse.ArgumentParser()
p.add_argument("--ipa")
p.add_argument("--apk")
p.add_argument("--old-ipa")
p.add_argument("--old-apk")
p.add_argument("--ipa-version")
p.add_argument("--apk-version")
a = p.parse_args()
if not a.ipa and not a.apk:
    sys.exit("give --ipa and/or --apk")
if a.ipa:
    do("ios", a.ipa, a.old_ipa, a.ipa_version)
if a.apk:
    do("apk", a.apk, a.old_apk, a.apk_version)
