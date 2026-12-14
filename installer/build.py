import os
import zipfile

ROOT = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(ROOT, "src")
OUT_LOCAL = os.path.join(ROOT, "install.sh")
OUT_DOWNLOADS = r"C:\Users\pierr\Downloads\install.sh"

for out_path in (OUT_LOCAL, OUT_DOWNLOADS):
    with zipfile.ZipFile(out_path, "w", compression=zipfile.ZIP_DEFLATED) as zout:
        for dirpath, _, filenames in os.walk(SRC):
            for fname in sorted(filenames):
                full = os.path.join(dirpath, fname)
                rel = os.path.relpath(full, SRC).replace("\\", "/")
                zout.write(full, rel)
    print("Built", out_path, os.path.getsize(out_path))
