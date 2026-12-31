#pragma once
#include <algorithm>
#include <ctype.h>
#include <string>
#include <vector>
#include "Rewrite.h"
#include "Luau/Allocator.h"
#include "Luau/Ast.h"
#include "Luau/Parser.h"

struct AethLoopFinder : Luau::AstVisitor {
    std::vector<std::pair<Luau::Position, bool>> at;
    bool visit(Luau::AstStatWhile *n) override {
        at.push_back({n->body->location.begin, true});
        return true;
    }
    bool visit(Luau::AstStatRepeat *n) override {
        at.push_back({n->body->location.begin, false});
        return true;
    }
    bool visit(Luau::AstStatFor *n) override {
        at.push_back({n->body->location.begin, true});
        return true;
    }
    bool visit(Luau::AstStatForIn *n) override {
        at.push_back({n->body->location.begin, true});
        return true;
    }
};

inline bool aethShouldInstrument(const char *src, size_t len) {
    if (!src || len <= 16384) return false;
    size_t lines = 1;
    size_t curLine = 0;
    size_t maxLine = 0;
    for (size_t i = 0; i < len; i++) {
        if (src[i] == '\n') {
            lines++;
            if (curLine > maxLine) maxLine = curLine;
            curLine = 0;
        } else {
            curLine++;
        }
        if (i + 4 <= len && src[i] == 'L' && src[i + 1] == 'P' && src[i + 2] == 'H' && src[i + 3] == '_') {
            return false;
        }
    }
    if (curLine > maxLine) maxLine = curLine;
    if (maxLine > 8192) return false;
    if (len / lines > 180) return false;
    return true;
}

inline bool aethInstrument(const char *src, size_t len, std::string &out) {
    if (!aethShouldInstrument(src, len)) return false;
    Luau::Allocator al;
    Luau::AstNameTable nm(al);
    Luau::ParseOptions po;
    Luau::ParseResult pr = Luau::Parser::parse(src, len, nm, al, po);
    if (!pr.errors.empty() || !pr.root) return false;
    AethLoopFinder f;
    pr.root->visit(&f);
    if (f.at.empty() || f.at.size() > 256) return false;
    std::vector<size_t> ls;
    ls.push_back(0);
    for (size_t i = 0; i < len; i++) {
        if (src[i] == '\n') ls.push_back(i + 1);
    }
    std::vector<size_t> offs;
    for (auto &it : f.at) {
        auto &p = it.first;
        if (p.line >= ls.size()) return false;
        size_t o = ls[p.line] + p.column;
        if (o > len) return false;
        if (it.second && o + 2 <= len && src[o] == 'd' && src[o + 1] == 'o' && (o + 2 == len || !aethIdChar(src[o + 2]))) o += 2;
        offs.push_back(o);
    }
    std::sort(offs.begin(), offs.end());
    offs.erase(std::unique(offs.begin(), offs.end()), offs.end());
    const char *head = "local __aeth_n=0 ";
    const char *ins = " __aeth_n+=1 if __aeth_n>8192 then __aeth_n=0 if __aeth_y then __aeth_y() end end ";
    out.clear();
    out.reserve(len + offs.size() * 64 + 32);
    out += head;
    size_t last = 0;
    for (size_t o : offs) {
        out.append(src + last, o - last);
        out += ins;
        last = o;
    }
    out.append(src + last, len - last);
    return !out.empty();
}
