import os

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
html_path = os.path.join(root, "preview", "aetheric-preview.html")
out_path = os.path.join(root, "src", "ui", "MenuHTML.h")

with open(html_path, "rb") as f:
    data = f.read()

hex_bytes = ", ".join(f"0x{b:02x}" for b in data)
content = (
    "#pragma once\n"
    "#include <stddef.h>\n"
    f"static const unsigned char kMenuHtml[] = {{ {hex_bytes} }};\n"
    f"static const size_t kMenuHtmlLen = {len(data)};\n"
)

with open(out_path, "w", encoding="utf-8") as f:
    f.write(content)
