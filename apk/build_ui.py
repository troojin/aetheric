import glob
import os
import shutil
import subprocess
import sys
import tempfile
import zipfile

root = os.path.dirname(os.path.abspath(__file__))
sdk = os.path.join(os.environ["LOCALAPPDATA"], "Android", "Sdk")
jar = sorted(glob.glob(os.path.join(sdk, "platforms", "android-*", "android.jar")))[-1]
d8 = sorted(glob.glob(os.path.join(sdk, "build-tools", "*", "d8.bat")))[-1]
srcs = glob.glob(os.path.join(root, "java", "**", "*.java"), recursive=True)
tmp = tempfile.mkdtemp()
cls = os.path.join(tmp, "classes")
os.makedirs(cls)
subprocess.check_call(["javac", "--release", "8", "-nowarn", "-cp", jar, "-d", cls] + srcs)
files = glob.glob(os.path.join(cls, "**", "*.class"), recursive=True)
classes_jar = os.path.join(tmp, "classes.jar")
with zipfile.ZipFile(classes_jar, "w", compression=zipfile.ZIP_STORED) as zf:
    for f in files:
        zf.write(f, os.path.relpath(f, cls))
subprocess.check_call([d8, "--min-api", "21", "--lib", jar, "--output", tmp, classes_jar], shell=True)
dex = open(os.path.join(tmp, "classes.dex"), "rb").read()


def arr(name, data):
    lines = []
    for i in range(0, len(data), 16):
        lines.append("    " + ", ".join("0x%02x" % b for b in data[i : i + 16]) + ",")
    return "static const unsigned char %s[%d] = {\n%s\n};\nstatic const size_t %sLen = %d;\n" % (name, len(data), "\n".join(lines), name, len(data))


head = "#pragma once\n#include <cstddef>\n#include <cstdint>\n\n"
open(os.path.join(root, "src", "ui", "BridgeDex.h"), "w", newline="\n").write(head + arr("kAethericBridgeDex", dex))
html = open(os.path.join(root, "..", "ipa", "preview", "aetheric-preview.html"), "rb").read()
open(os.path.join(root, "src", "ui", "MenuHtml.h"), "w", newline="\n").write(head + arr("kAethericMenuHtml", html))
shutil.rmtree(tmp)
print("dex", len(dex), "html", len(html))
