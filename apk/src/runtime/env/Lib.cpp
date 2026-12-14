#include "runtime/env/Internal.h"
#include "fs/VirtualFS.h"
#include "network/Networking.h"
#include "ui/MenuView.h"

#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <map>
#include <string>
#include <vector>

namespace {

static const char kB64[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

std::string b64Encode(const uint8_t *in, size_t len) {
    std::string out;
    out.reserve(((len + 2) / 3) * 4);
    for (size_t i = 0; i < len; i += 3) {
        uint32_t v = static_cast<uint32_t>(in[i]) << 16;
        if (i + 1 < len) v |= static_cast<uint32_t>(in[i + 1]) << 8;
        if (i + 2 < len) v |= static_cast<uint32_t>(in[i + 2]);
        out.push_back(kB64[(v >> 18) & 0x3F]);
        out.push_back(kB64[(v >> 12) & 0x3F]);
        out.push_back((i + 1 < len) ? kB64[(v >> 6) & 0x3F] : '=');
        out.push_back((i + 2 < len) ? kB64[v & 0x3F] : '=');
    }
    return out;
}

std::string b64Decode(const char *in, size_t len) {
    int T[256];
    for (int i = 0; i < 256; i++) T[i] = -1;
    for (int i = 0; i < 64; i++) T[static_cast<uint8_t>(kB64[i])] = i;
    std::string out;
    int val = 0, valb = -8;
    for (size_t i = 0; i < len; i++) {
        uint8_t c = static_cast<uint8_t>(in[i]);
        if (T[c] == -1) {
            if (c == '=') break;
            continue;
        }
        val = (val << 6) + T[c];
        valb += 6;
        if (valb >= 0) {
            out.push_back(static_cast<char>((val >> valb) & 0xFF));
            valb -= 8;
        }
    }
    return out;
}

int l_base64encode(lua_State *L) {
    size_t len = 0;
    const char *s = gEnvLua.tolstring(L, 1, &len);
    if (!s) return envRaiseError(L, "expected string");
    std::string enc = b64Encode(reinterpret_cast<const uint8_t *>(s), len);
    gEnvLua.pushlstring(L, enc.data(), enc.size());
    return 1;
}

int l_base64decode(lua_State *L) {
    size_t len = 0;
    const char *s = gEnvLua.tolstring(L, 1, &len);
    if (!s) return envRaiseError(L, "expected string");
    std::string dec = b64Decode(s, len);
    gEnvLua.pushlstring(L, dec.data(), dec.size());
    return 1;
}

int l_writefile(lua_State *L) {
    size_t plen = 0, dlen = 0;
    const char *p = gEnvLua.tolstring(L, 1, &plen);
    const char *d = gEnvLua.tolstring(L, 2, &dlen);
    if (!p || !d) return envRaiseError(L, "expected (path, data)");
    std::string err;
    if (!AethericVirtualFS::shared().writeData(std::string(d, dlen), std::string("workspace/") + std::string(p, plen), &err)) {
        return envRaiseError(L, err.c_str());
    }
    return 0;
}

int l_readfile(lua_State *L) {
    size_t plen = 0;
    const char *p = gEnvLua.tolstring(L, 1, &plen);
    if (!p) return envRaiseError(L, "expected path");
    std::string data;
    if (!AethericVirtualFS::shared().readData(std::string("workspace/") + std::string(p, plen), data)) {
        return envRaiseError(L, "file not found");
    }
    gEnvLua.pushlstring(L, data.data(), data.size());
    return 1;
}

int l_appendfile(lua_State *L) {
    size_t plen = 0, dlen = 0;
    const char *p = gEnvLua.tolstring(L, 1, &plen);
    const char *d = gEnvLua.tolstring(L, 2, &dlen);
    if (!p || !d) return envRaiseError(L, "expected (path, data)");
    AethericVirtualFS::shared().appendData(std::string(d, dlen), std::string("workspace/") + std::string(p, plen));
    return 0;
}

int l_delfile(lua_State *L) {
    size_t plen = 0;
    const char *p = gEnvLua.tolstring(L, 1, &plen);
    if (!p) return envRaiseError(L, "expected path");
    AethericVirtualFS::shared().deleteFile(std::string("workspace/") + std::string(p, plen));
    return 0;
}

int l_isfile(lua_State *L) {
    size_t plen = 0;
    const char *p = gEnvLua.tolstring(L, 1, &plen);
    gEnvLua.pushboolean(L, (p && AethericVirtualFS::shared().isFile(std::string("workspace/") + std::string(p, plen))) ? 1 : 0);
    return 1;
}

int l_makefolder(lua_State *L) {
    size_t plen = 0;
    const char *p = gEnvLua.tolstring(L, 1, &plen);
    if (!p) return envRaiseError(L, "expected path");
    AethericVirtualFS::shared().makeFolder(std::string("workspace/") + std::string(p, plen));
    return 0;
}

int l_isfolder(lua_State *L) {
    size_t plen = 0;
    const char *p = gEnvLua.tolstring(L, 1, &plen);
    gEnvLua.pushboolean(L, (p && AethericVirtualFS::shared().isFolder(std::string("workspace/") + std::string(p, plen))) ? 1 : 0);
    return 1;
}

int l_delfolder(lua_State *L) {
    size_t plen = 0;
    const char *p = gEnvLua.tolstring(L, 1, &plen);
    if (!p) return envRaiseError(L, "expected path");
    AethericVirtualFS::shared().deleteFolder(std::string("workspace/") + std::string(p, plen));
    return 0;
}

int l_listfiles(lua_State *L) {
    size_t plen = 0;
    const char *p = gEnvLua.tolstring(L, 1, &plen);
    std::string rel = p ? (std::string("workspace/") + std::string(p, plen)) : "workspace";
    auto files = AethericVirtualFS::shared().listFiles(rel);
    gEnvLua.createtable(L, static_cast<int>(files.size()), 0);
    int tbl = gEnvLua.gettop(L);
    for (size_t i = 0; i < files.size(); i++) {
        std::string item = files[i];
        if (item.rfind("workspace/", 0) == 0) item = item.substr(10);
        gEnvLua.pushlstring(L, item.data(), item.size());
        gEnvLua.rawseti(L, tbl, static_cast<int>(i) + 1);
    }
    return 1;
}

int l_request(lua_State *L) {
    if (gEnvLua.type(L, 1) != AETHERIC_LUA_TTABLE) return envRaiseError(L, "request expects options table");
    gEnvLua.getfield(L, 1, "Url");
    const char *url = gEnvLua.tolstring(L, -1, nullptr);
    std::string urlStr = url ? url : "";
    gEnvLua.settop(L, -2);
    std::string method = "GET";
    gEnvLua.getfield(L, 1, "Method");
    const char *m = gEnvLua.tolstring(L, -1, nullptr);
    if (m) method = m;
    gEnvLua.settop(L, -2);
    std::string body;
    gEnvLua.getfield(L, 1, "Body");
    size_t blen = 0;
    const char *b = gEnvLua.tolstring(L, -1, &blen);
    if (b) body.assign(b, blen);
    gEnvLua.settop(L, -2);

    AethericHTTPResponse resp = AethericNetworking::performRequest(urlStr, method, {}, body);
    gEnvLua.createtable(L, 0, 5);
    int out = gEnvLua.gettop(L);
    gEnvLua.pushboolean(L, resp.success ? 1 : 0);
    gEnvLua.setfield(L, out, "Success");
    gEnvLua.pushinteger(L, static_cast<int>(resp.statusCode));
    gEnvLua.setfield(L, out, "StatusCode");
    gEnvLua.pushstring(L, resp.statusMessage.c_str());
    gEnvLua.setfield(L, out, "StatusMessage");
    gEnvLua.pushlstring(L, resp.body.data(), resp.body.size());
    gEnvLua.setfield(L, out, "Body");
    return 1;
}

}

std::string envHashSHA256Hex(const uint8_t *bytes, size_t len) {
    (void)bytes;
    (void)len;
    return "";
}

std::string envPersistentHWID(void) {
    return "android-aetheric-device";
}

std::string envAssetRootDirectory(void) {
    return AethericVirtualFS::shared().workspacePath();
}

int envHttpGetImpl(lua_State *L) {
    int idx = (gEnvLua.gettop(L) >= 2 && gEnvLua.type(L, 2) == AETHERIC_LUA_TSTRING) ? 2 : 1;
    const char *url = gEnvLua.tolstring(L, idx, nullptr);
    if (!url) return envRaiseError(L, "HttpGet expects URL string");
    AethericHTTPResponse resp = AethericNetworking::performRequest(url, "GET", {}, "");
    gEnvLua.pushlstring(L, resp.body.data(), resp.body.size());
    return 1;
}

int envHttpPostImpl(lua_State *L) {
    int urlIdx = (gEnvLua.gettop(L) >= 2 && gEnvLua.type(L, 2) == AETHERIC_LUA_TSTRING) ? 2 : 1;
    const char *url = gEnvLua.tolstring(L, urlIdx, nullptr);
    if (!url) return envRaiseError(L, "HttpPost expects URL string");
    size_t blen = 0;
    const char *b = gEnvLua.tolstring(L, urlIdx + 1, &blen);
    AethericHTTPResponse resp = AethericNetworking::performRequest(url, "POST", {}, b ? std::string(b, blen) : "");
    gEnvLua.pushlstring(L, resp.body.data(), resp.body.size());
    return 1;
}

void envRegisterCryptAndCodecLibs(lua_State *L, int envIdx) {
    envRegisterFunction(L, envIdx, "base64encode", l_base64encode);
    envRegisterFunction(L, envIdx, "base64decode", l_base64decode);
    envEnsureSubtable(L, envIdx, "crypt");
    int cryptTbl = gEnvLua.gettop(L);
    envRegisterFunction(L, cryptTbl, "base64encode", l_base64encode);
    envRegisterFunction(L, cryptTbl, "base64decode", l_base64decode);
    gEnvLua.settop(L, envIdx);
}

void envRegisterFilesystemAndNetworkLibs(lua_State *L, int envIdx) {
    envRegisterFunction(L, envIdx, "writefile", l_writefile);
    envRegisterFunction(L, envIdx, "readfile", l_readfile);
    envRegisterFunction(L, envIdx, "appendfile", l_appendfile);
    envRegisterFunction(L, envIdx, "delfile", l_delfile);
    envRegisterFunction(L, envIdx, "isfile", l_isfile);
    envRegisterFunction(L, envIdx, "makefolder", l_makefolder);
    envRegisterFunction(L, envIdx, "isfolder", l_isfolder);
    envRegisterFunction(L, envIdx, "delfolder", l_delfolder);
    envRegisterFunction(L, envIdx, "listfiles", l_listfiles);
    envRegisterFunction(L, envIdx, "request", l_request);
    envRegisterFunction(L, envIdx, "http_request", l_request);
    envRegisterFunction(L, envIdx, "httpget", envHttpGetImpl);
    envRegisterFunction(L, envIdx, "httppost", envHttpPostImpl);
}

void envResetLibState(void) {
}
