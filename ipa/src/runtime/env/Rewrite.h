#pragma once
#include <ctype.h>
#include <string>

inline bool aethIdChar(char c) {
    return isalnum(static_cast<unsigned char>(c)) || c == '_';
}

inline bool aethRewriteGetObjects(const char *s, size_t n, std::string &out) {
    std::string src(s, n);
    size_t pos = src.find("GetObjects");
    if (pos == std::string::npos) return false;
    out.clear();
    size_t last = 0;
    bool changed = false;
    while (pos != std::string::npos) {
        size_t end = pos + 10;
        size_t a = end;
        while (a < n && (src[a] == ' ' || src[a] == '\t')) a++;
        size_t b = pos;
        while (b > 0 && (src[b - 1] == ' ' || src[b - 1] == '\t')) b--;
        if (a < n && src[a] == '(' && b > 0 && src[b - 1] == ':') {
            size_t c = b - 1;
            while (c > 0 && (src[c - 1] == ' ' || src[c - 1] == '\t')) c--;
            if (c >= 4 && src.compare(c - 4, 4, "game") == 0 && (c == 4 || !(aethIdChar(src[c - 5]) || src[c - 5] == '.' || src[c - 5] == ':'))) {
                out.append(src, last, c - 4 - last);
                out += "__aeth_go(";
                last = a + 1;
                changed = true;
                pos = src.find("GetObjects", a + 1);
                continue;
            }
        }
        pos = src.find("GetObjects", end);
    }
    if (!changed) return false;
    out.append(src, last, std::string::npos);
    return true;
}
