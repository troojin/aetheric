#include "runtime/env/Internal.h"
#import "crash/CrashReporter.h"
#import "ui/MenuView.h"

#import <CommonCrypto/CommonCryptor.h>
#import <CommonCrypto/CommonDigest.h>
#import <CommonCrypto/CommonHMAC.h>
#import <Foundation/Foundation.h>
#import <Security/Security.h>

#include "fs/VirtualFS.h"
#include "runtime/network/Networking.h"

#include <ctype.h>
#include <os/lock.h>
#include <stdint.h>
#include <string.h>
#include <algorithm>
#include <string>
#include <unordered_map>
#include <vector>

namespace {

static os_unfair_lock gWsLock = OS_UNFAIR_LOCK_INIT;
static os_unfair_lock gAssetLock = OS_UNFAIR_LOCK_INIT;
static std::unordered_map<std::string, std::string> gCustomAssetMap;

static std::string base64EncodeBytes(const uint8_t *data, size_t len) {
    NSData *nsData = [NSData dataWithBytes:data length:len];
    NSString *b64 = [nsData base64EncodedStringWithOptions:0];
    return b64 ? std::string(b64.UTF8String) : std::string();
}

static bool base64DecodeString(const char *str, size_t len, std::vector<uint8_t> &out) {
    NSString *ns = [[NSString alloc] initWithBytes:str length:len encoding:NSUTF8StringEncoding];
    if (!ns) {
        return false;
    }
    NSData *decoded = [[NSData alloc] initWithBase64EncodedString:ns options:NSDataBase64DecodingIgnoreUnknownCharacters];
    if (!decoded) {
        return false;
    }
    const uint8_t *bytes = static_cast<const uint8_t *>(decoded.bytes);
    out.assign(bytes, bytes + decoded.length);
    return true;
}

static int l_base64encode(lua_State *L) {
    size_t len = 0;
    const char *s = gEnvLua.tolstring(L, 1, &len);
    if (!s) {
        return envRaiseError(L, "expected string");
    }
    std::string out = base64EncodeBytes(reinterpret_cast<const uint8_t *>(s), len);
    gEnvLua.pushlstring(L, out.data(), out.size());
    return 1;
}

static int l_base64decode(lua_State *L) {
    size_t len = 0;
    const char *s = gEnvLua.tolstring(L, 1, &len);
    if (!s) {
        return envRaiseError(L, "expected string");
    }
    std::vector<uint8_t> out;
    if (!base64DecodeString(s, len, out)) {
        return envRaiseError(L, "invalid base64 input");
    }
    gEnvLua.pushlstring(L, reinterpret_cast<const char *>(out.data()), out.size());
    return 1;
}

static std::vector<uint8_t> lz4BlockCompress(const uint8_t *src, size_t srcLen) {
    std::vector<uint8_t> dst;
    if (srcLen == 0) {
        return dst;
    }
    static constexpr size_t kHashBits = 14;
    static constexpr size_t kHashSize = 1u << kHashBits;
    static constexpr size_t kMinMatch = 4;
    static constexpr size_t kLastLiterals = 5;
    static constexpr size_t kMFLimit = 12;

    std::vector<uint32_t> hashTable(kHashSize, 0);
    auto hash4 = [](const uint8_t *p) -> uint32_t {
        uint32_t v;
        memcpy(&v, p, 4);
        return (v * 2654435761U) >> (32 - kHashBits);
    };

    auto emitLen = [&dst](size_t len) {
        while (len >= 255) {
            dst.push_back(255);
            len -= 255;
        }
        dst.push_back(static_cast<uint8_t>(len));
    };

    size_t ip = 0;
    size_t anchor = 0;
    size_t limit = (srcLen > kMFLimit) ? (srcLen - kMFLimit) : 0;
    if (srcLen >= kMFLimit + 1) {
        ip = 1;
        while (ip < limit) {
            uint32_t h = hash4(src + ip);
            size_t ref = hashTable[h];
            hashTable[h] = static_cast<uint32_t>(ip);
            size_t offset = ip - ref;
            if (offset == 0 || offset > 65535 || memcmp(src + ref, src + ip, kMinMatch) != 0) {
                ip++;
                continue;
            }
            size_t matchLen = kMinMatch;
            size_t maxMatchEnd = srcLen - kLastLiterals;
            while (ip + matchLen < maxMatchEnd && src[ref + matchLen] == src[ip + matchLen]) {
                matchLen++;
            }
            size_t litLen = ip - anchor;
            size_t tokIdx = dst.size();
            uint8_t litTok = litLen >= 15 ? 15 : static_cast<uint8_t>(litLen);
            size_t mlSub = matchLen - kMinMatch;
            uint8_t mlTok = mlSub >= 15 ? 15 : static_cast<uint8_t>(mlSub);
            dst.push_back(static_cast<uint8_t>((litTok << 4) | mlTok));
            (void)tokIdx;
            if (litLen >= 15) {
                emitLen(litLen - 15);
            }
            if (litLen > 0) {
                dst.insert(dst.end(), src + anchor, src + anchor + litLen);
            }
            dst.push_back(static_cast<uint8_t>(offset & 0xFF));
            dst.push_back(static_cast<uint8_t>((offset >> 8) & 0xFF));
            if (mlSub >= 15) {
                emitLen(mlSub - 15);
            }
            ip += matchLen;
            anchor = ip;
        }
    }

    size_t lastLits = srcLen - anchor;
    uint8_t lastTok = static_cast<uint8_t>((lastLits >= 15 ? 15 : lastLits) << 4);
    dst.push_back(lastTok);
    if (lastLits >= 15) {
        emitLen(lastLits - 15);
    }
    dst.insert(dst.end(), src + anchor, src + srcLen);
    return dst;
}

static bool lz4BlockDecompress(const uint8_t *src, size_t srcLen, size_t origLen, std::vector<uint8_t> &dst) {
    dst.resize(origLen);
    size_t ip = 0;
    size_t op = 0;
    while (ip < srcLen) {
        uint8_t token = src[ip++];
        size_t litLen = token >> 4;
        if (litLen == 15) {
            uint8_t b = 255;
            while (ip < srcLen && b == 255) {
                b = src[ip++];
                litLen += b;
            }
        }
        if (ip + litLen > srcLen || op + litLen > origLen) {
            return false;
        }
        if (litLen > 0) {
            memcpy(dst.data() + op, src + ip, litLen);
            ip += litLen;
            op += litLen;
        }
        if (ip >= srcLen) {
            break;
        }
        if (ip + 2 > srcLen) {
            return false;
        }
        uint16_t offset = static_cast<uint16_t>(src[ip]) | (static_cast<uint16_t>(src[ip + 1]) << 8);
        ip += 2;
        if (offset == 0 || offset > op) {
            return false;
        }
        size_t matchLen = (token & 0x0F) + 4;
        if ((token & 0x0F) == 15) {
            uint8_t b = 255;
            while (ip < srcLen && b == 255) {
                b = src[ip++];
                matchLen += b;
            }
        }
        if (op + matchLen > origLen) {
            return false;
        }
        for (size_t i = 0; i < matchLen; i++) {
            dst[op] = dst[op - offset];
            op++;
        }
    }
    return op == origLen;
}

static int l_lz4compress(lua_State *L) {
    size_t len = 0;
    const char *s = gEnvLua.tolstring(L, 1, &len);
    if (!s) {
        return envRaiseError(L, "expected string");
    }
    std::vector<uint8_t> comp = lz4BlockCompress(reinterpret_cast<const uint8_t *>(s), len);
    gEnvLua.pushlstring(L, reinterpret_cast<const char *>(comp.data()), comp.size());
    return 1;
}

static int l_lz4decompress(lua_State *L) {
    size_t len = 0;
    const char *s = gEnvLua.tolstring(L, 1, &len);
    int isnum = 0;
    int origSize = gEnvLua.tointegerx(L, 2, &isnum);
    if (!s || !isnum || origSize < 0) {
        return envRaiseError(L, "lz4decompress expects (data, size)");
    }
    std::vector<uint8_t> out;
    if (!lz4BlockDecompress(reinterpret_cast<const uint8_t *>(s), len, static_cast<size_t>(origSize), out)) {
        return envRaiseError(L, "lz4 decompression failed");
    }
    gEnvLua.pushlstring(L, reinterpret_cast<const char *>(out.data()), out.size());
    return 1;
}

static bool parseAesMode(const char *modeStr, CCMode &ccMode, CCOptions &ccOpts, bool &isStreamMode) {
    std::string m = modeStr ? modeStr : "CBC";
    std::transform(m.begin(), m.end(), m.begin(), [](unsigned char c) { return static_cast<char>(toupper(c)); });
    isStreamMode = false;
    ccOpts = kCCOptionPKCS7Padding;
    if (m == "CBC") {
        ccMode = kCCModeCBC;
        return true;
    }
    if (m == "ECB") {
        ccMode = kCCModeECB;
        ccOpts = kCCOptionPKCS7Padding | kCCOptionECBMode;
        return true;
    }
    if (m == "CFB") {
        ccMode = kCCModeCFB;
        ccOpts = 0;
        isStreamMode = true;
        return true;
    }
    if (m == "OFB") {
        ccMode = kCCModeOFB;
        ccOpts = 0;
        isStreamMode = true;
        return true;
    }
    if (m == "CTR") {
        ccMode = kCCModeCTR;
        ccOpts = 0;
        isStreamMode = true;
        return true;
    }
    return false;
}

static int runAesCrypt(lua_State *L, CCOperation op) {
    size_t inLen = 0, keyLen = 0, ivLen = 0;
    const char *inPtr = gEnvLua.tolstring(L, 1, &inLen);
    const char *keyB64 = gEnvLua.tolstring(L, 2, &keyLen);
    if (!inPtr || !keyB64) {
        return envRaiseError(L, "expected (data, key)");
    }
    std::vector<uint8_t> keyBytes;
    if (!base64DecodeString(keyB64, keyLen, keyBytes)) {
        return envRaiseError(L, "invalid base64 key");
    }
    if (keyBytes.size() != kCCKeySizeAES128 && keyBytes.size() != kCCKeySizeAES192 && keyBytes.size() != kCCKeySizeAES256) {
        keyBytes.resize(kCCKeySizeAES256, 0);
    }

    std::vector<uint8_t> ivBytes;
    if (gEnvLua.gettop(L) >= 3 && gEnvLua.type(L, 3) == AETHERIC_LUA_TSTRING) {
        const char *ivB64 = gEnvLua.tolstring(L, 3, &ivLen);
        if (!base64DecodeString(ivB64, ivLen, ivBytes)) {
            return envRaiseError(L, "invalid base64 iv");
        }
    } else if (op == kCCEncrypt) {
        ivBytes.resize(kCCBlockSizeAES128);
        (void)SecRandomCopyBytes(kSecRandomDefault, ivBytes.size(), ivBytes.data());
    } else {
        ivBytes.assign(kCCBlockSizeAES128, 0);
    }
    if (ivBytes.size() != kCCBlockSizeAES128) {
        ivBytes.resize(kCCBlockSizeAES128, 0);
    }

    const char *modeStr = (gEnvLua.gettop(L) >= 4 && gEnvLua.type(L, 4) == AETHERIC_LUA_TSTRING)
        ? gEnvLua.tolstring(L, 4, nullptr)
        : "CBC";
    CCMode ccMode = kCCModeCBC;
    CCOptions ccOpts = kCCOptionPKCS7Padding;
    bool isStream = false;
    if (!parseAesMode(modeStr, ccMode, ccOpts, isStream)) {
        return envRaiseError(L, "unsupported AES mode");
    }

    std::vector<uint8_t> inputBytes;
    if (op == kCCEncrypt) {
        inputBytes.assign(reinterpret_cast<const uint8_t *>(inPtr), reinterpret_cast<const uint8_t *>(inPtr) + inLen);
    } else {
        if (!base64DecodeString(inPtr, inLen, inputBytes)) {
            return envRaiseError(L, "invalid base64 ciphertext");
        }
    }

    CCCryptorRef cryptor = nullptr;
    CCPadding pad = isStream ? ccNoPadding : ccPKCS7Padding;
    CCCryptorStatus st = CCCryptorCreateWithMode(
        op,
        ccMode,
        kCCAlgorithmAES,
        pad,
        ccMode == kCCModeECB ? nullptr : ivBytes.data(),
        keyBytes.data(),
        keyBytes.size(),
        nullptr,
        0,
        0,
        ccMode == kCCModeCTR ? kCCModeOptionCTR_BE : 0,
        &cryptor
    );
    if (st != kCCSuccess || !cryptor) {
        return envRaiseError(L, "crypt initialization failed");
    }

    size_t cap = inputBytes.size() + kCCBlockSizeAES128 * 2;
    std::vector<uint8_t> out(cap);
    size_t moved = 0;
    st = CCCryptorUpdate(cryptor, inputBytes.data(), inputBytes.size(), out.data(), cap, &moved);
    size_t fin = 0;
    if (st == kCCSuccess) {
        st = CCCryptorFinal(cryptor, out.data() + moved, cap - moved, &fin);
    }
    CCCryptorRelease(cryptor);
    if (st != kCCSuccess) {
        return envRaiseError(L, "crypt operation failed");
    }
    out.resize(moved + fin);

    if (op == kCCEncrypt) {
        std::string cipherB64 = base64EncodeBytes(out.data(), out.size());
        std::string ivB64 = base64EncodeBytes(ivBytes.data(), ivBytes.size());
        gEnvLua.pushlstring(L, cipherB64.data(), cipherB64.size());
        gEnvLua.pushlstring(L, ivB64.data(), ivB64.size());
        return 2;
    }
    gEnvLua.pushlstring(L, reinterpret_cast<const char *>(out.data()), out.size());
    return 1;
}

static int l_crypt_encrypt(lua_State *L) {
    return runAesCrypt(L, kCCEncrypt);
}

static int l_crypt_decrypt(lua_State *L) {
    return runAesCrypt(L, kCCDecrypt);
}

static std::string normalizeAlgo(const char *raw) {
    std::string a = raw ? raw : "sha256";
    std::string out;
    for (unsigned char c : a) {
        if (isalnum(c)) {
            out.push_back(static_cast<char>(tolower(c)));
        }
    }
    return out;
}

static std::string digestToHex(const uint8_t *bytes, size_t len) {
    static const char kHex[] = "0123456789abcdef";
    std::string out;
    out.reserve(len * 2);
    for (size_t i = 0; i < len; i++) {
        out.push_back(kHex[(bytes[i] >> 4) & 0xf]);
        out.push_back(kHex[bytes[i] & 0xf]);
    }
    return out;
}

static void keccakF(uint64_t st[25]) {
    static const uint64_t RC[24] = {
        0x0000000000000001ULL,0x0000000000008082ULL,0x800000000000808aULL,0x8000000080008000ULL,
        0x000000000000808bULL,0x0000000080000001ULL,0x8000000080008081ULL,0x8000000000008009ULL,
        0x000000000000008aULL,0x0000000000000088ULL,0x0000000080008009ULL,0x000000008000000aULL,
        0x000000008000808bULL,0x800000000000008bULL,0x8000000000008089ULL,0x8000000000008003ULL,
        0x8000000000008002ULL,0x8000000000000080ULL,0x000000000000800aULL,0x800000008000000aULL,
        0x8000000080008081ULL,0x8000000000008080ULL,0x0000000080000001ULL,0x8000000080008008ULL
    };
    static const int rotc[24] = {1,3,6,10,15,21,28,36,45,55,2,14,27,41,56,8,25,43,62,18,39,61,20,44};
    static const int piln[24] = {10,7,11,17,18,3,5,16,8,21,24,4,15,23,19,13,12,2,20,14,22,9,6,1};
    auto rotl = [](uint64_t x, int n) { return (x << n) | (x >> (64 - n)); };
    for (int r = 0; r < 24; r++) {
        uint64_t bc[5];
        for (int i = 0; i < 5; i++) bc[i] = st[i] ^ st[i + 5] ^ st[i + 10] ^ st[i + 15] ^ st[i + 20];
        for (int i = 0; i < 5; i++) {
            uint64_t t = bc[(i + 4) % 5] ^ rotl(bc[(i + 1) % 5], 1);
            for (int j = 0; j < 25; j += 5) st[j + i] ^= t;
        }
        uint64_t t = st[1];
        for (int i = 0; i < 24; i++) {
            int j = piln[i];
            uint64_t tmp = st[j];
            st[j] = rotl(t, rotc[i]);
            t = tmp;
        }
        for (int j = 0; j < 25; j += 5) {
            for (int i = 0; i < 5; i++) bc[i] = st[j + i];
            for (int i = 0; i < 5; i++) st[j + i] ^= (~bc[(i + 1) % 5]) & bc[(i + 2) % 5];
        }
        st[0] ^= RC[r];
    }
}

static void sha3Raw(const uint8_t *data, size_t len, uint8_t *out, size_t outLen) {
    size_t rate = 200 - 2 * outLen;
    uint64_t st[25] = {0};
    std::vector<uint8_t> msg(data, data + len);
    msg.push_back(0x06);
    while (msg.size() % rate != 0) msg.push_back(0);
    msg.back() |= 0x80;
    for (size_t off = 0; off < msg.size(); off += rate) {
        for (size_t i = 0; i < rate / 8; i++) {
            uint64_t v = 0;
            for (int b = 0; b < 8; b++) v |= uint64_t(msg[off + i * 8 + b]) << (b * 8);
            st[i] ^= v;
        }
        keccakF(st);
    }
    for (size_t i = 0; i < outLen; i++) out[i] = static_cast<uint8_t>((st[i / 8] >> ((i % 8) * 8)) & 0xff);
}

static int l_crypt_hash(lua_State *L) {
    size_t len = 0;
    const char *data = gEnvLua.tolstring(L, 1, &len);
    const char *algoRaw = gEnvLua.gettop(L) >= 2 ? gEnvLua.tolstring(L, 2, nullptr) : "sha256";
    if (!data) {
        return envRaiseError(L, "expected string");
    }
    std::string algo = normalizeAlgo(algoRaw);
    uint8_t digest[CC_SHA512_DIGEST_LENGTH];
    size_t dlen = 0;
    if (algo == "sha256") {
        CC_SHA256(data, static_cast<CC_LONG>(len), digest);
        dlen = CC_SHA256_DIGEST_LENGTH;
    } else if (algo == "sha384") {
        CC_SHA384(data, static_cast<CC_LONG>(len), digest);
        dlen = CC_SHA384_DIGEST_LENGTH;
    } else if (algo == "sha512") {
        CC_SHA512(data, static_cast<CC_LONG>(len), digest);
        dlen = CC_SHA512_DIGEST_LENGTH;
    } else if (algo == "sha1") {
        CC_SHA1(data, static_cast<CC_LONG>(len), digest);
        dlen = CC_SHA1_DIGEST_LENGTH;
    } else if (algo == "sha224") {
        CC_SHA224(data, static_cast<CC_LONG>(len), digest);
        dlen = CC_SHA224_DIGEST_LENGTH;
    } else if (algo == "md5") {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        CC_MD5(data, static_cast<CC_LONG>(len), digest);
#pragma clang diagnostic pop
        dlen = CC_MD5_DIGEST_LENGTH;
    } else if (algo == "sha3224" || algo == "sha3256" || algo == "sha3384" || algo == "sha3512") {
        dlen = algo == "sha3224" ? 28 : algo == "sha3256" ? 32 : algo == "sha3384" ? 48 : 64;
        sha3Raw(reinterpret_cast<const uint8_t *>(data), len, digest, dlen);
    } else {
        return envRaiseError(L, "unsupported hash algorithm");
    }
    std::string hex = digestToHex(digest, dlen);
    gEnvLua.pushlstring(L, hex.data(), hex.size());
    return 1;
}

static int l_crypt_hmac(lua_State *L) {
    size_t keyLen = 0, dataLen = 0;
    const char *key = gEnvLua.tolstring(L, 1, &keyLen);
    const char *data = gEnvLua.tolstring(L, 2, &dataLen);
    const char *algoRaw = gEnvLua.gettop(L) >= 3 ? gEnvLua.tolstring(L, 3, nullptr) : "sha256";
    if (!key || !data) {
        return envRaiseError(L, "crypt.hmac expects (key, data, algorithm?)");
    }
    std::string algo = normalizeAlgo(algoRaw);
    CCHmacAlgorithm hmacAlg = kCCHmacAlgSHA256;
    size_t dlen = CC_SHA256_DIGEST_LENGTH;
    if (algo == "sha256") {
        hmacAlg = kCCHmacAlgSHA256;
        dlen = CC_SHA256_DIGEST_LENGTH;
    } else if (algo == "sha384") {
        hmacAlg = kCCHmacAlgSHA384;
        dlen = CC_SHA384_DIGEST_LENGTH;
    } else if (algo == "sha512") {
        hmacAlg = kCCHmacAlgSHA512;
        dlen = CC_SHA512_DIGEST_LENGTH;
    } else if (algo == "sha1") {
        hmacAlg = kCCHmacAlgSHA1;
        dlen = CC_SHA1_DIGEST_LENGTH;
    } else if (algo == "md5") {
        hmacAlg = kCCHmacAlgMD5;
        dlen = CC_MD5_DIGEST_LENGTH;
    } else {
        return envRaiseError(L, "unsupported hmac algorithm");
    }
    uint8_t digest[CC_SHA512_DIGEST_LENGTH];
    CCHmac(hmacAlg, key, keyLen, data, dataLen, digest);
    std::string out = base64EncodeBytes(digest, dlen);
    gEnvLua.pushlstring(L, out.data(), out.size());
    return 1;
}

static int l_crypt_generatebytes(lua_State *L) {
    int isnum = 0;
    int count = gEnvLua.tointegerx(L, 1, &isnum);
    if (!isnum || count < 0 || count > 1048576) {
        return envRaiseError(L, "invalid byte count");
    }
    std::vector<uint8_t> buf(static_cast<size_t>(count));
    if (count > 0) {
        (void)SecRandomCopyBytes(kSecRandomDefault, buf.size(), buf.data());
    }
    std::string b64 = base64EncodeBytes(buf.data(), buf.size());
    gEnvLua.pushlstring(L, b64.data(), b64.size());
    return 1;
}

static int l_crypt_generatekey(lua_State *L) {
    uint8_t buf[32];
    (void)SecRandomCopyBytes(kSecRandomDefault, sizeof(buf), buf);
    std::string b64 = base64EncodeBytes(buf, sizeof(buf));
    gEnvLua.pushlstring(L, b64.data(), b64.size());
    return 1;
}

static int l_crypt_random(lua_State *L) {
    int isnum = 0;
    int count = gEnvLua.tointegerx(L, 1, &isnum);
    if (!isnum || count < 0 || count > 1048576) {
        return envRaiseError(L, "invalid random byte count");
    }
    std::vector<uint8_t> buf(static_cast<size_t>(count));
    if (count > 0) {
        (void)SecRandomCopyBytes(kSecRandomDefault, buf.size(), buf.data());
    }
    gEnvLua.pushlstring(L, reinterpret_cast<const char *>(buf.data()), buf.size());
    return 1;
}

struct RegexBox {
    CFTypeRef patternRef;
};

static NSRegularExpression *extractRegex(lua_State *L, int idx) {
    gEnvLua.getfield(L, idx, "__ovr_regex");
    auto *box = reinterpret_cast<RegexBox *>(gEnvLua.touserdata(L, -1));
    gEnvLua.settop(L, -2);
    return box ? (__bridge NSRegularExpression *)box->patternRef : nil;
}

static int l_regex_gc(lua_State *L) {
    gEnvLua.getfield(L, 1, "__ovr_regex");
    auto *box = reinterpret_cast<RegexBox *>(gEnvLua.touserdata(L, -1));
    gEnvLua.settop(L, -2);
    if (box && box->patternRef) {
        CFRelease(box->patternRef);
        box->patternRef = nullptr;
    }
    return 0;
}

static int l_regex_escape(lua_State *L) {
    size_t len = 0;
    const char *s = gEnvLua.tolstring(L, 1, &len);
    if (!s) {
        return envRaiseError(L, "expected string");
    }
    NSString *ns = [[NSString alloc] initWithBytes:s length:len encoding:NSUTF8StringEncoding];
    NSString *escaped = [NSRegularExpression escapedPatternForString:ns ?: @""];
    const char *utf8 = escaped.UTF8String ?: "";
    gEnvLua.pushstring(L, utf8);
    return 1;
}

static int l_regex_match(lua_State *L) {
    NSRegularExpression *rx = extractRegex(L, 1);
    size_t len = 0;
    const char *s = gEnvLua.tolstring(L, 2, &len);
    if (!rx || !s) {
        gEnvLua.pushnil(L);
        return 1;
    }
    NSString *input = [[NSString alloc] initWithBytes:s length:len encoding:NSUTF8StringEncoding];
    if (!input) {
        gEnvLua.pushnil(L);
        return 1;
    }
    NSTextCheckingResult *m = [rx firstMatchInString:input options:0 range:NSMakeRange(0, input.length)];
    if (!m || m.range.location == NSNotFound) {
        gEnvLua.pushnil(L);
        return 1;
    }
    NSString *sub = [input substringWithRange:m.range];
    gEnvLua.pushstring(L, sub.UTF8String ?: "");
    return 1;
}

static int l_regex_matchmany(lua_State *L) {
    NSRegularExpression *rx = extractRegex(L, 1);
    size_t len = 0;
    const char *s = gEnvLua.tolstring(L, 2, &len);
    if (!rx || !s) {
        gEnvLua.createtable(L, 0, 0);
        return 1;
    }
    NSString *input = [[NSString alloc] initWithBytes:s length:len encoding:NSUTF8StringEncoding];
    NSArray<NSTextCheckingResult *> *matches = [rx matchesInString:input ?: @"" options:0 range:NSMakeRange(0, input.length)];
    gEnvLua.createtable(L, static_cast<int>(matches.count), 0);
    int tblIdx = gEnvLua.gettop(L);
    int i = 0;
    for (NSTextCheckingResult *m in matches) {
        if (m.range.location == NSNotFound) {
            continue;
        }
        NSString *sub = [input substringWithRange:m.range];
        gEnvLua.pushstring(L, sub.UTF8String ?: "");
        gEnvLua.rawseti(L, tblIdx, ++i);
    }
    return 1;
}

static int l_regex_replace(lua_State *L) {
    NSRegularExpression *rx = extractRegex(L, 1);
    size_t l1 = 0, l2 = 0;
    const char *s = gEnvLua.tolstring(L, 2, &l1);
    const char *rep = gEnvLua.tolstring(L, 3, &l2);
    if (!rx || !s || !rep) {
        return envRaiseError(L, "Regex:Replace expects (input, replacement)");
    }
    NSString *input = [[NSString alloc] initWithBytes:s length:l1 encoding:NSUTF8StringEncoding];
    NSString *templ = [[NSString alloc] initWithBytes:rep length:l2 encoding:NSUTF8StringEncoding];
    NSString *res = [rx stringByReplacingMatchesInString:input ?: @"" options:0 range:NSMakeRange(0, input.length) withTemplate:templ ?: @""];
    gEnvLua.pushstring(L, res.UTF8String ?: "");
    return 1;
}

static int l_regex_new(lua_State *L) {
    size_t len = 0;
    const char *pat = gEnvLua.tolstring(L, 1, &len);
    if (!pat) {
        return envRaiseError(L, "Regex.new expects a pattern string");
    }
    NSString *nsPat = [[NSString alloc] initWithBytes:pat length:len encoding:NSUTF8StringEncoding];
    NSError *err = nil;
    NSRegularExpression *rx = [NSRegularExpression regularExpressionWithPattern:nsPat ?: @"" options:0 error:&err];
    if (!rx) {
        return envRaiseError(L, err.localizedDescription.UTF8String ?: "invalid regex");
    }
    gEnvLua.createtable(L, 0, 4);
    int objIdx = gEnvLua.gettop(L);
    auto *box = reinterpret_cast<RegexBox *>(gEnvLua.newuserdatataggedwithmetatable(L, sizeof(RegexBox), 0));
    box->patternRef = CFBridgingRetain(rx);
    gEnvLua.setfield(L, objIdx, "__ovr_regex");
    envRegisterFunction(L, objIdx, "Match", l_regex_match);
    envRegisterFunction(L, objIdx, "MatchMany", l_regex_matchmany);
    envRegisterFunction(L, objIdx, "Replace", l_regex_replace);
    gEnvLua.createtable(L, 0, 1);
    envRegisterFunction(L, -1, "__gc", l_regex_gc);
    gEnvLua.setmetatable(L, objIdx);
    return 1;
}

static NSString *luaStringToRelPath(lua_State *L, int idx) {
    size_t len = 0;
    const char *s = gEnvLua.tolstring(L, idx, &len);
    if (!s) {
        return nil;
    }
    NSString *raw = [[NSString alloc] initWithBytes:s length:len encoding:NSUTF8StringEncoding];
    if (!raw) {
        raw = [[NSString alloc] initWithBytes:s length:len encoding:NSISOLatin1StringEncoding];
    }
    return [raw stringByReplacingOccurrencesOfString:@"\\" withString:@"/"];
}

static int l_writefile(lua_State *L) {
    NSString *rel = luaStringToRelPath(L, 1);
    size_t len = 0;
    const char *bytes = gEnvLua.tolstring(L, 2, &len);
    if (!rel || !bytes) {
        return envRaiseError(L, "writefile expects (path, data)");
    }
    NSData *data = [NSData dataWithBytes:bytes length:len];
    NSError *err = nil;
    if (![[AethericVirtualFS shared] writeWorkspaceFile:rel data:data error:&err]) {
        return envRaiseError(L, err.localizedDescription.UTF8String ?: "writefile failed");
    }
    return 0;
}

static int l_readfile(lua_State *L) {
    NSString *rel = luaStringToRelPath(L, 1);
    if (!rel) {
        return envRaiseError(L, "readfile expects a path");
    }
    NSError *err = nil;
    NSData *data = [[AethericVirtualFS shared] readWorkspaceFile:rel error:&err];
    if (!data) {
        return envRaiseError(L, err.localizedDescription.UTF8String ?: "file does not exist");
    }
    gEnvLua.pushlstring(L, static_cast<const char *>(data.bytes), data.length);
    return 1;
}

static int l_appendfile(lua_State *L) {
    NSString *rel = luaStringToRelPath(L, 1);
    size_t len = 0;
    const char *bytes = gEnvLua.tolstring(L, 2, &len);
    if (!rel || !bytes) {
        return envRaiseError(L, "appendfile expects (path, data)");
    }
    NSData *data = [NSData dataWithBytes:bytes length:len];
    NSError *err = nil;
    if (![[AethericVirtualFS shared] appendWorkspaceFile:rel data:data error:&err]) {
        return envRaiseError(L, err.localizedDescription.UTF8String ?: "appendfile failed");
    }
    return 0;
}

static int l_delfile(lua_State *L) {
    NSString *rel = luaStringToRelPath(L, 1);
    if (!rel) {
        return envRaiseError(L, "delfile expects a path");
    }
    NSError *err = nil;
    if (![[AethericVirtualFS shared] deleteWorkspaceFile:rel error:&err]) {
        return envRaiseError(L, err.localizedDescription.UTF8String ?: "delfile failed");
    }
    return 0;
}

static int l_isfile(lua_State *L) {
    NSString *rel = luaStringToRelPath(L, 1);
    BOOL ok = rel ? [[AethericVirtualFS shared] isFileAtWorkspacePath:rel] : NO;
    gEnvLua.pushboolean(L, ok ? 1 : 0);
    return 1;
}

static int l_makefolder(lua_State *L) {
    NSString *rel = luaStringToRelPath(L, 1);
    if (!rel) {
        return envRaiseError(L, "makefolder expects a path");
    }
    NSError *err = nil;
    if (![[AethericVirtualFS shared] makeWorkspaceFolder:rel error:&err]) {
        return envRaiseError(L, err.localizedDescription.UTF8String ?: "makefolder failed");
    }
    return 0;
}

static int l_isfolder(lua_State *L) {
    NSString *rel = luaStringToRelPath(L, 1);
    BOOL ok = rel ? [[AethericVirtualFS shared] isFolderAtWorkspacePath:rel] : NO;
    gEnvLua.pushboolean(L, ok ? 1 : 0);
    return 1;
}

static int l_delfolder(lua_State *L) {
    NSString *rel = luaStringToRelPath(L, 1);
    if (!rel) {
        return envRaiseError(L, "delfolder expects a path");
    }
    NSError *err = nil;
    if (![[AethericVirtualFS shared] deleteWorkspaceFolder:rel error:&err]) {
        return envRaiseError(L, err.localizedDescription.UTF8String ?: "delfolder failed");
    }
    return 0;
}

static int l_listfiles(lua_State *L) {
    NSString *rel = luaStringToRelPath(L, 1);
    NSArray<NSString *> *items = [[AethericVirtualFS shared] listWorkspacePath:rel ?: @""];
    gEnvLua.createtable(L, static_cast<int>(items.count), 0);
    int tblIdx = gEnvLua.gettop(L);
    int idx = 0;
    for (NSString *entry in items) {
        gEnvLua.pushstring(L, entry.UTF8String ?: "");
        gEnvLua.rawseti(L, tblIdx, ++idx);
    }
    return 1;
}

static int l_loadfile(lua_State *L) {
    NSString *rel = luaStringToRelPath(L, 1);
    if (!rel) {
        return envRaiseError(L, "loadfile expects a path");
    }
    NSError *err = nil;
    NSData *data = [[AethericVirtualFS shared] readWorkspaceFile:rel error:&err];
    if (!data) {
        return envRaiseError(L, err.localizedDescription.UTF8String ?: "file does not exist");
    }
    std::string chunkName = "@" + std::string(rel.UTF8String ?: "loadfile");
    return envCompileAndLoadYieldable(L, static_cast<const char *>(data.bytes), data.length, chunkName.c_str(), false);
}

static int l_dofile(lua_State *L) {
    NSString *rel = luaStringToRelPath(L, 1);
    if (!rel) {
        return envRaiseError(L, "loadfile expects a path");
    }
    NSError *err = nil;
    NSData *data = [[AethericVirtualFS shared] readWorkspaceFile:rel error:&err];
    if (!data) {
        return envRaiseError(L, err.localizedDescription.UTF8String ?: "file does not exist");
    }
    std::string chunkName = "@" + std::string(rel.UTF8String ?: "loadfile");
    if (gEnvLua.compile_and_load(L, static_cast<const char *>(data.bytes), data.length, chunkName.c_str()) != 0) {
        const char *msg = gEnvLua.tolstring(L, -1, nullptr);
        return envRaiseError(L, msg ? msg : "dofile compile error");
    }
    gEnvLua.set_proto_caps(L, -1, &AETHERIC_FULL_CAPS);
    auto *tv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -1));
    if (tv && tv->tt == AETHERIC_LUA_TFUNCTION) {
        envMarkExecutorClosure(reinterpret_cast<void *>(tv->value));
    }
    if (gEnvLua.getref && gGenvRef != 0) {
        gEnvLua.getref(L, gGenvRef);
        gEnvLua.setfenv(L, -2);
    }
    gEnvLua.call(L, 0, AETHERIC_LUA_MULTRET);
    return gEnvLua.gettop(L);
}

static int l_getcustomasset(lua_State *L) {
    NSString *rel = luaStringToRelPath(L, 1);
    if (!rel) {
        return envRaiseError(L, "getcustomasset expects a path");
    }
    NSString *fullPath = [[AethericVirtualFS shared] resolveWorkspacePath:rel];
    if (!fullPath || ![[AethericVirtualFS shared] isFileAtWorkspacePath:rel]) {
        return envRaiseError(L, "custom asset file does not exist");
    }
    NSString *cleanRel = rel;
    while ([cleanRel hasPrefix:@"/"]) {
        cleanRel = [cleanRel substringFromIndex:1];
    }
    std::string key = cleanRel.UTF8String ?: "asset";
    std::string disk = fullPath.UTF8String ?: "";
    os_unfair_lock_lock(&gAssetLock);
    gCustomAssetMap[key] = disk;
    os_unfair_lock_unlock(&gAssetLock);

    std::string uri = "rbxasset://aetheric_custom/" + key;
    gEnvLua.pushlstring(L, uri.data(), uri.size());
    return 1;
}

static bool isLuarmorHost(NSString *urlStr) {
    NSURL *u = [NSURL URLWithString:urlStr ?: @""];
    NSString *host = u.host.lowercaseString;
    if (!host || host.length == 0) {
        return false;
    }
    return [host isEqualToString:@"luarmor.net"] || [host hasSuffix:@".luarmor.net"];
}

static NSString *fallbackSessionUuid(void) {
    static NSString *cached = nil;
    if (!cached) {
        cached = [[NSUUID UUID] UUIDString];
    }
    return cached;
}

static void readGameSessionIds(lua_State *L, NSString * __autoreleasing *outGameId, int64_t *outPlaceId) {
    NSString *jobId = nil;
    int64_t placeId = 0;
    int savedTop = gEnvLua.gettop(L);
    gEnvLua.getfield(L, AETHERIC_LUA_GLOBALSINDEX, "game");
    if (gEnvLua.type(L, -1) == AETHERIC_LUA_TUSERDATA || gEnvLua.type(L, -1) == AETHERIC_LUA_TTABLE) {
        int gameIdx = gEnvLua.gettop(L);
        gEnvLua.getfield(L, gameIdx, "JobId");
        if (gEnvLua.type(L, -1) == AETHERIC_LUA_TSTRING) {
            const char *js = gEnvLua.tolstring(L, -1, nullptr);
            if (js && js[0] != '\0') {
                jobId = [NSString stringWithUTF8String:js];
            }
        }
        gEnvLua.settop(L, gameIdx);
        gEnvLua.getfield(L, gameIdx, "PlaceId");
        if (gEnvLua.type(L, -1) == AETHERIC_LUA_TNUMBER) {
            placeId = static_cast<int64_t>(gEnvLua.tonumberx(L, -1, nullptr));
        }
    }
    gEnvLua.settop(L, savedTop);
    if (!jobId || jobId.length == 0) {
        jobId = fallbackSessionUuid();
    }
    if (outGameId) *outGameId = jobId;
    if (outPlaceId) *outPlaceId = placeId;
}

static NSMutableDictionary<NSString *, NSString *> *buildSessionHttpHeaders(lua_State *L, NSString *urlStr) {
    NSString *gameId = nil;
    int64_t placeId = 0;
    readGameSessionIds(L, &gameId, &placeId);
    NSString *sessionJson = [NSString stringWithFormat:@"{\"GameId\":\"%@\",\"PlaceId\":%lld}", gameId, placeId];
    NSMutableDictionary<NSString *, NSString *> *headers = [NSMutableDictionary dictionary];
    headers[@"Roblox-Game-Id"] = gameId;
    headers[@"Roblox-Session-Id"] = sessionJson;
    if (isLuarmorHost(urlStr)) {
        headers[@"User-Agent"] = @"Seliware/1.0";
        headers[@"Seliware-Fingerprint"] = envPersistentHWID();
    } else {
        headers[@"User-Agent"] = @"Aetheric/3.00";
        headers[@"Aetheric-Fingerprint"] = envPersistentHWID();
    }
    return headers;
}

static void setHeaderCaseInsensitive(NSMutableDictionary<NSString *, NSString *> *headers, NSString *key, NSString *value) {
    if (!headers || !key || !value) {
        return;
    }
    NSString *existingMatch = nil;
    for (NSString *existing in headers) {
        if ([existing caseInsensitiveCompare:key] == NSOrderedSame) {
            existingMatch = existing;
            break;
        }
    }
    if (existingMatch && ![existingMatch isEqualToString:key]) {
        [headers removeObjectForKey:existingMatch];
    }
    headers[key] = value;
}

struct HttpJob {
    NSString *url;
    NSString *method;
    NSDictionary<NSString *, NSString *> *headers;
    NSData *bodyData;
    int kind;
};

struct PendingHttp {
    bool done;
    HttpJob job;
    AethericHTTPResponse *resp;
    CFAbsoluteTime t0;
};

static os_unfair_lock gHttpLock = OS_UNFAIR_LOCK_INIT;
static std::unordered_map<int, PendingHttp> gHttpPending;
static int gHttpNextId = 1;
static int gHttpWaitRef = 0;

static void getTableFieldAny(lua_State *L, int tblIdx, const char *k1, const char *k2) {
    gEnvLua.getfield(L, tblIdx, k1);
    if (gEnvLua.type(L, -1) == AETHERIC_LUA_TNIL && k2) {
        gEnvLua.settop(L, -2);
        gEnvLua.getfield(L, tblIdx, k2);
    }
}

static void mergeHeadersTable(lua_State *L, int tblIdx, NSMutableDictionary<NSString *, NSString *> *headers) {
    if (gEnvLua.type(L, tblIdx) != AETHERIC_LUA_TTABLE) {
        return;
    }
    gEnvLua.pushnil(L);
    while (gEnvLua.next(L, tblIdx) != 0) {
        if (gEnvLua.type(L, -2) == AETHERIC_LUA_TSTRING && gEnvLua.type(L, -1) == AETHERIC_LUA_TSTRING) {
            size_t kLen = 0, vLen = 0;
            const char *k = gEnvLua.tolstring(L, -2, &kLen);
            const char *v = gEnvLua.tolstring(L, -1, &vLen);
            if (k && v) {
                NSString *hk = [[NSString alloc] initWithBytes:k length:kLen encoding:NSUTF8StringEncoding];
                NSString *hv = [[NSString alloc] initWithBytes:v length:vLen encoding:NSUTF8StringEncoding];
                if (hk && hv) {
                    setHeaderCaseInsensitive(headers, hk, hv);
                }
            }
        }
        gEnvLua.settop(L, -2);
    }
}

static NSString *resolveHttpContentType(lua_State *L, int idx) {
    int t = gEnvLua.type(L, idx);
    if (t == AETHERIC_LUA_TSTRING) {
        size_t len = 0;
        const char *s = gEnvLua.tolstring(L, idx, &len);
        if (s && len > 0) {
            NSString *str = [[NSString alloc] initWithBytes:s length:len encoding:NSUTF8StringEncoding];
            if (str) return str;
        }
    } else if (t == AETHERIC_LUA_TUSERDATA) {
        int saved = gEnvLua.gettop(L);
        gEnvLua.getfield(L, idx, "Name");
        NSString *name = nil;
        if (gEnvLua.type(L, -1) == AETHERIC_LUA_TSTRING) {
            const char *ns = gEnvLua.tolstring(L, -1, nullptr);
            if (ns) name = [NSString stringWithUTF8String:ns];
        }
        gEnvLua.settop(L, saved);
        if ([name isEqualToString:@"ApplicationUrlEncoded"]) return @"application/x-www-form-urlencoded";
        if ([name isEqualToString:@"TextPlain"]) return @"text/plain";
        if ([name isEqualToString:@"TextXml"]) return @"text/xml";
        if ([name isEqualToString:@"ApplicationXml"]) return @"application/xml";
    }
    return @"application/json";
}

static bool parseRequestJobAt(lua_State *L, int tblIdx, HttpJob &j) {
    j.kind = 0;
    if (gEnvLua.type(L, tblIdx) != AETHERIC_LUA_TTABLE) {
        envRaiseError(L, "request expects an options table");
        return false;
    }
    getTableFieldAny(L, tblIdx, "Url", "url");
    size_t urlLen = 0;
    const char *urlC = (gEnvLua.type(L, -1) == AETHERIC_LUA_TSTRING) ? gEnvLua.tolstring(L, -1, &urlLen) : nullptr;
    if (!urlC) {
        gEnvLua.settop(L, -2);
        envRaiseError(L, "request missing Url");
        return false;
    }
    NSString *urlStr = [[NSString alloc] initWithBytes:urlC length:urlLen encoding:NSUTF8StringEncoding];
    gEnvLua.settop(L, -2);
    if (!urlStr) {
        envRaiseError(L, "request invalid Url encoding");
        return false;
    }

    NSString *method = @"GET";
    getTableFieldAny(L, tblIdx, "Method", "method");
    if (gEnvLua.type(L, -1) == AETHERIC_LUA_TSTRING) {
        size_t mLen = 0;
        const char *mC = gEnvLua.tolstring(L, -1, &mLen);
        if (mC && mLen > 0) {
            NSString *parsed = [[NSString alloc] initWithBytes:mC length:mLen encoding:NSUTF8StringEncoding];
            if (parsed.length > 0) {
                method = parsed.uppercaseString;
            }
        }
    }
    gEnvLua.settop(L, -2);

    NSMutableDictionary<NSString *, NSString *> *headers = buildSessionHttpHeaders(L, urlStr);
    getTableFieldAny(L, tblIdx, "Headers", "headers");
    if (gEnvLua.type(L, -1) == AETHERIC_LUA_TTABLE) {
        mergeHeadersTable(L, gEnvLua.gettop(L), headers);
    }
    gEnvLua.settop(L, -2);

    getTableFieldAny(L, tblIdx, "Cookies", "cookies");
    if (gEnvLua.type(L, -1) == AETHERIC_LUA_TTABLE) {
        int cIdx = gEnvLua.gettop(L);
        NSMutableArray<NSString *> *parts = [NSMutableArray array];
        gEnvLua.pushnil(L);
        while (gEnvLua.next(L, cIdx) != 0) {
            if (gEnvLua.type(L, -2) == AETHERIC_LUA_TSTRING && gEnvLua.type(L, -1) == AETHERIC_LUA_TSTRING) {
                const char *k = gEnvLua.tolstring(L, -2, nullptr);
                const char *v = gEnvLua.tolstring(L, -1, nullptr);
                if (k && v) [parts addObject:[NSString stringWithFormat:@"%s=%s", k, v]];
            }
            gEnvLua.settop(L, -2);
        }
        if (parts.count) {
            NSString *old = nil;
            for (NSString *hk in headers) {
                if ([hk caseInsensitiveCompare:@"Cookie"] == NSOrderedSame) {
                    old = headers[hk];
                    break;
                }
            }
            NSString *joined = [parts componentsJoinedByString:@"; "];
            setHeaderCaseInsensitive(headers, @"Cookie", old.length ? [NSString stringWithFormat:@"%@; %@", old, joined] : joined);
        }
    }
    gEnvLua.settop(L, -2);

    NSData *bodyData = nil;
    getTableFieldAny(L, tblIdx, "Body", "body");
    if (gEnvLua.type(L, -1) == AETHERIC_LUA_TSTRING) {
        size_t bLen = 0;
        const char *bC = gEnvLua.tolstring(L, -1, &bLen);
        if (bC) {
            bodyData = [NSData dataWithBytes:bC length:bLen];
        }
    }
    gEnvLua.settop(L, -2);

    j.url = urlStr;
    j.method = method;
    j.headers = headers;
    j.bodyData = bodyData;
    return true;
}

static bool parseRequestJob(lua_State *L, HttpJob &j) {
    return parseRequestJobAt(L, 1, j);
}

static bool parseGetJob(lua_State *L, HttpJob &j) {
    int urlIdx = (gEnvLua.type(L, 1) == AETHERIC_LUA_TSTRING) ? 1 : 2;
    size_t len = 0;
    const char *urlC = (gEnvLua.type(L, urlIdx) == AETHERIC_LUA_TSTRING) ? gEnvLua.tolstring(L, urlIdx, &len) : nullptr;
    if (!urlC) {
        envRaiseError(L, "HttpGet expects a url string");
        return false;
    }
    NSString *url = [[NSString alloc] initWithBytes:urlC length:len encoding:NSUTF8StringEncoding];
    j.kind = 1;
    j.url = url;
    j.method = @"GET";
    j.headers = buildSessionHttpHeaders(L, url);
    j.bodyData = nil;
    return true;
}

static bool parsePostJob(lua_State *L, HttpJob &j) {
    int urlIdx = (gEnvLua.type(L, 1) == AETHERIC_LUA_TSTRING) ? 1 : 2;
    size_t ulen = 0;
    const char *urlC = (gEnvLua.type(L, urlIdx) == AETHERIC_LUA_TSTRING) ? gEnvLua.tolstring(L, urlIdx, &ulen) : nullptr;
    if (!urlC) {
        envRaiseError(L, "HttpPost expects a url string");
        return false;
    }
    NSString *url = [[NSString alloc] initWithBytes:urlC length:ulen encoding:NSUTF8StringEncoding];
    NSData *bodyData = [NSData data];
    if (gEnvLua.type(L, urlIdx + 1) == AETHERIC_LUA_TSTRING) {
        size_t blen = 0;
        const char *bc = gEnvLua.tolstring(L, urlIdx + 1, &blen);
        if (bc) {
            bodyData = [NSData dataWithBytes:bc length:blen];
        }
    }
    NSString *ctype = resolveHttpContentType(L, urlIdx + 2);
    NSMutableDictionary<NSString *, NSString *> *headers = buildSessionHttpHeaders(L, url);
    setHeaderCaseInsensitive(headers, @"Content-Type", ctype);
    j.kind = 2;
    j.url = url;
    j.method = @"POST";
    j.headers = headers;
    j.bodyData = bodyData;
    return true;
}

static void pushRequestResult(lua_State *L, AethericHTTPResponse *resp) {
    gEnvLua.createtable(L, 0, 5);
    int resIdx = gEnvLua.gettop(L);
    gEnvLua.pushboolean(L, resp.success ? 1 : 0);
    gEnvLua.setfield(L, resIdx, "Success");
    gEnvLua.pushinteger(L, static_cast<int>(resp.statusCode));
    gEnvLua.setfield(L, resIdx, "StatusCode");
    gEnvLua.pushstring(L, resp.statusMessage.UTF8String ?: "");
    gEnvLua.setfield(L, resIdx, "StatusMessage");
    NSData *respData = resp.rawBody.length ? resp.rawBody : [resp.body dataUsingEncoding:NSUTF8StringEncoding];
    if (respData && respData.length > 0) {
        gEnvLua.pushlstring(L, static_cast<const char *>(respData.bytes), respData.length);
    } else {
        gEnvLua.pushstring(L, resp.body.UTF8String ?: "");
    }
    gEnvLua.setfield(L, resIdx, "Body");

    gEnvLua.createtable(L, 0, static_cast<int>(resp.headers.count));
    int rhIdx = gEnvLua.gettop(L);
    for (NSString *k in resp.headers) {
        NSString *v = resp.headers[k];
        const char *ks = k.UTF8String;
        if (!ks) continue;
        gEnvLua.pushstring(L, v.UTF8String ?: "");
        gEnvLua.setfield(L, rhIdx, ks);
    }
    gEnvLua.setfield(L, resIdx, "Headers");
}

static void pushBodyResult(lua_State *L, AethericHTTPResponse *resp) {
    NSData *bodyData = resp.rawBody.length ? resp.rawBody : [resp.body dataUsingEncoding:NSUTF8StringEncoding];
    if (bodyData && bodyData.length > 0) {
        gEnvLua.pushlstring(L, static_cast<const char *>(bodyData.bytes), bodyData.length);
    } else {
        gEnvLua.pushstring(L, resp.body.UTF8String ?: "");
    }
}

static void logHttpFailure(const HttpJob &j, AethericHTTPResponse *resp) {
    NSString *what = (j.kind == 2) ? @"HttpPost" : @"HttpGet";
    [ModMenuManager appendLog:[NSString stringWithFormat:@"Error: %@ failed (status %ld) for %@", what, (long)resp.statusCode, j.url ?: @""]];
}

static int l_http_poll(lua_State *L) {
    int ok = 0;
    int id = gEnvLua.tointegerx(L, 1, &ok);
    int state = 0;
    HttpJob j{};
    AethericHTTPResponse *resp = nil;
    CFAbsoluteTime t0 = 0;
    os_unfair_lock_lock(&gHttpLock);
    auto it = gHttpPending.find(id);
    if (it == gHttpPending.end()) {
        state = 0;
    } else if (!it->second.done) {
        state = 1;
    } else {
        state = 2;
        j = it->second.job;
        resp = it->second.resp;
        t0 = it->second.t0;
        gHttpPending.erase(it);
    }
    os_unfair_lock_unlock(&gHttpLock);
    if (state == 1) {
        gEnvLua.pushinteger(L, 0);
        return 1;
    }
    if (state == 0) {
        envClearNamecallHttpYield(L);
        gEnvLua.pushinteger(L, 2);
        gEnvLua.pushstring(L, "HTTP request lost");
        return 2;
    }
    if (j.kind == 0 || !resp.success) {
        NSString *dh = [NSURL URLWithString:j.url].host ?: @"?";
        NSUInteger rlen = resp.rawBody.length ? resp.rawBody.length : resp.body.length;
        int ms = static_cast<int>((CFAbsoluteTimeGetCurrent() - t0) * 1000.0);
        [ModMenuManager appendLog:[NSString stringWithFormat:@"Debug: http< %@ %@ ok=%d code=%d len=%zu ms=%d", j.method, dh, (int)resp.success, (int)resp.statusCode, (size_t)rlen, ms]];
    }
    if (j.kind == 0) {
        gEnvLua.pushinteger(L, 1);
        pushRequestResult(L, resp);
        return 2;
    }
    if (!resp.success) {
        envClearNamecallHttpYield(L);
        logHttpFailure(j, resp);
        gEnvLua.pushinteger(L, 2);
        gEnvLua.pushstring(L, "HTTP request failed");
        return 2;
    }
    gEnvLua.pushinteger(L, 1);
    pushBodyResult(L, resp);
    return 2;
}

static void prepareHttpWait(lua_State *L) {
    static const char kSrc[] =
        "local poll = ... "
        "local w = (task and task.wait) or wait "
        "if type(w) ~= \"function\" then return nil end "
        "return function(id) "
        "while true do "
        "local st, v = poll(id) "
        "if st == 1 then return v end "
        "if st == 2 then error(v, 0) end "
        "w() "
        "end "
        "end";
    int savedTop = gEnvLua.gettop(L);
    if (gEnvLua.compile_and_load(L, kSrc, sizeof(kSrc) - 1, "=httpwait") != 0) {
        gEnvLua.settop(L, savedTop);
        return;
    }
    gEnvLua.set_proto_caps(L, -1, &AETHERIC_FULL_CAPS);
    if (gRenvRef != 0 && gEnvLua.getref && gEnvLua.setfenv) {
        gEnvLua.getref(L, gRenvRef);
        if (gEnvLua.type(L, -1) == AETHERIC_LUA_TTABLE) {
            gEnvLua.setfenv(L, -2);
        } else {
            gEnvLua.settop(L, -2);
        }
    }
    gEnvLua.pushcclosurek(L, l_http_poll, "poll", 0, nullptr);
    if (gGenvRef != 0 && gEnvLua.getref) {
        gEnvLua.getref(L, gGenvRef);
        auto *gv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -1));
        auto *pv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -2));
        if (gv && gv->tt == AETHERIC_LUA_TTABLE && pv && pv->tt == AETHERIC_LUA_TFUNCTION && gEnvLua.offsets) {
            *reinterpret_cast<void **>(reinterpret_cast<uint8_t *>(pv->value) + gEnvLua.offsets->closureEnv) = reinterpret_cast<void *>(gv->value);
        }
        gEnvLua.settop(L, -2);
    }
    if (envSafePCall(L, 1, 1, 0) != 0) {
        gEnvLua.settop(L, savedTop);
        return;
    }
    auto *tv = reinterpret_cast<AethericTValue *>(gEnvLua.toobject(L, -1));
    if (tv && tv->tt == AETHERIC_LUA_TFUNCTION) {
        envMarkExecutorClosure(reinterpret_cast<void *>(tv->value));
        gHttpWaitRef = gEnvLua.ref(L, -1);
    }
    gEnvLua.settop(L, savedTop);
}

static int startHttpJob(HttpJob j) {
    int id;
    os_unfair_lock_lock(&gHttpLock);
    if (gHttpPending.size() > 512) {
        for (auto it = gHttpPending.begin(); it != gHttpPending.end();) {
            it = it->second.done ? gHttpPending.erase(it) : std::next(it);
        }
    }
    id = gHttpNextId++;
    gHttpPending[id] = PendingHttp{false, j, nil, CFAbsoluteTimeGetCurrent()};
    os_unfair_lock_unlock(&gHttpLock);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        AethericHTTPResponse *r = [AethericNetworking performRequestWithURL:j.url method:j.method headers:j.headers bodyData:j.bodyData];
        os_unfair_lock_lock(&gHttpLock);
        auto it = gHttpPending.find(id);
        if (it != gHttpPending.end()) {
            it->second.done = true;
            it->second.resp = r;
        }
        os_unfair_lock_unlock(&gHttpLock);
    });
    return id;
}

static int httpCont(lua_State *L, int status) {
    (void)status;
    return gEnvLua.gettop(L);
}

static int runHttpJob(lua_State *L, HttpJob &j) {
    if (!gHttpForceSync && envCanYield(L)) {
        if (gHttpWaitRef == 0) {
            prepareHttpWait(L);
        }
        if (gHttpWaitRef != 0) {
            int id = startHttpJob(j);
            gEnvLua.settop(L, 0);
            gEnvLua.getref(L, gHttpWaitRef);
            gEnvLua.pushinteger(L, id);
            void *fn = gEnvLua.toobject(L, 1);
            gEnvLua.luaD_call(L, fn, AETHERIC_LUA_MULTRET, 1);
            const auto *off = gEnvLua.offsets;
            uint8_t st = *reinterpret_cast<uint8_t *>(reinterpret_cast<uint8_t *>(L) + off->luaStateStatus);
            if (st == AETHERIC_LUA_YIELD || st == AETHERIC_LUA_BREAK || st == AETHERIC_LUA_BREAK_ALT) {
                return -1;
            }
            return gEnvLua.gettop(L);
        }
    }
    NSString *dh = [NSURL URLWithString:j.url].host ?: @"?";
    [ModMenuManager appendLog:[NSString stringWithFormat:@"Debug: http> %@ %@", j.method, dh]];
    CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
    AethericHTTPResponse *resp = [AethericNetworking performRequestWithURL:j.url method:j.method headers:j.headers bodyData:j.bodyData];
    [ModMenuManager appendLog:[NSString stringWithFormat:@"Debug: http< %@ ok=%d code=%d ms=%d", dh, (int)resp.success, (int)resp.statusCode, (int)((CFAbsoluteTimeGetCurrent() - t0) * 1000)]];
    if (j.kind == 0) {
        pushRequestResult(L, resp);
        return 1;
    }
    if (!resp.success) {
        logHttpFailure(j, resp);
        return envRaiseError(L, "HTTP request failed");
    }
    pushBodyResult(L, resp);
    return 1;
}

static int l_request(lua_State *L) {
    HttpJob j{};
    if (!parseRequestJob(L, j)) {
        return 0;
    }
    return runHttpJob(L, j);
}

static int l_httpget(lua_State *L) {
    HttpJob j{};
    if (!parseGetJob(L, j)) {
        return 0;
    }
    return runHttpJob(L, j);
}

static int l_httppost(lua_State *L) {
    HttpJob j{};
    if (!parsePostJob(L, j)) {
        return 0;
    }
    return runHttpJob(L, j);
}

struct WsQueuedEvent {
    uint64_t wsId;
    int kind;
    std::string payload;
};

struct WsInstanceState {
    uint64_t wsId = 0;
    void *clientRef = nullptr;
    int msgSignalRef = 0;
    int closeSignalRef = 0;
    int errorSignalRef = 0;
};

static std::vector<WsQueuedEvent> gWsEvents;
static std::unordered_map<uint64_t, WsInstanceState> gWsInstances;
static uint64_t gNextWsId = 1;

static int wsSignalConnectImpl(lua_State *L, bool once) {
    if (gEnvLua.type(L, 1) != AETHERIC_LUA_TTABLE || gEnvLua.type(L, 2) != AETHERIC_LUA_TFUNCTION) {
        return envRaiseError(L, "Connect expects (signal, callback)");
    }
    gEnvLua.getfield(L, 1, "_listeners");
    int listIdx = gEnvLua.gettop(L);
    int slot = static_cast<int>(gEnvLua.objlen(L, listIdx)) + 1;

    gEnvLua.createtable(L, 0, 4);
    int connIdx = gEnvLua.gettop(L);
    gEnvLua.pushboolean(L, 1);
    gEnvLua.setfield(L, connIdx, "Connected");
    gEnvLua.pushboolean(L, once ? 1 : 0);
    gEnvLua.setfield(L, connIdx, "_once");
    gEnvLua.pushvalue(L, 2);
    gEnvLua.setfield(L, connIdx, "_fn");

    gEnvLua.pushvalue(L, connIdx);
    gEnvLua.rawseti(L, listIdx, slot);

    gEnvLua.pushvalue(L, connIdx);
    envRegisterFunction(L, -1, "Disconnect", [](lua_State *L2) -> int {
        if (gEnvLua.type(L2, 1) == AETHERIC_LUA_TTABLE) {
            gEnvLua.pushboolean(L2, 0);
            gEnvLua.setfield(L2, 1, "Connected");
        }
        return 0;
    });
    gEnvLua.settop(L, connIdx);
    return 1;
}

static int l_ws_signal_connect(lua_State *L) {
    return wsSignalConnectImpl(L, false);
}

static int l_ws_signal_once(lua_State *L) {
    return wsSignalConnectImpl(L, true);
}

static void createLuaSignalObject(lua_State *L) {
    gEnvLua.createtable(L, 0, 5);
    int sigIdx = gEnvLua.gettop(L);
    gEnvLua.createtable(L, 4, 0);
    gEnvLua.setfield(L, sigIdx, "_listeners");
    envRegisterFunction(L, sigIdx, "Connect", l_ws_signal_connect);
    envRegisterFunction(L, sigIdx, "connect", l_ws_signal_connect);
    envRegisterFunction(L, sigIdx, "Once", l_ws_signal_once);
    envRegisterFunction(L, sigIdx, "once", l_ws_signal_once);
}

static int l_ws_send(lua_State *L) {
    if (gEnvLua.type(L, 1) != AETHERIC_LUA_TTABLE) {
        return envRaiseError(L, "expected WebSocket object");
    }
    gEnvLua.getfield(L, 1, "__ovr_ws_id");
    uint64_t wsId = static_cast<uint64_t>(gEnvLua.tonumberx(L, -1, nullptr));
    gEnvLua.settop(L, -2);
    size_t len = 0;
    const char *msg = gEnvLua.tolstring(L, 2, &len);
    if (!msg) {
        return envRaiseError(L, "Send expects a string");
    }
    NSString *nsMsg = [[NSString alloc] initWithBytes:msg length:len encoding:NSUTF8StringEncoding];
    os_unfair_lock_lock(&gWsLock);
    auto it = gWsInstances.find(wsId);
    AethericWebSocketClient *client = (it != gWsInstances.end() && it->second.clientRef)
        ? (__bridge AethericWebSocketClient *)it->second.clientRef
        : nil;
    os_unfair_lock_unlock(&gWsLock);
    if (client) {
        [client sendText:nsMsg ?: @""];
    }
    return 0;
}

static int l_ws_close(lua_State *L) {
    if (gEnvLua.type(L, 1) != AETHERIC_LUA_TTABLE) {
        return 0;
    }
    gEnvLua.getfield(L, 1, "__ovr_ws_id");
    uint64_t wsId = static_cast<uint64_t>(gEnvLua.tonumberx(L, -1, nullptr));
    gEnvLua.settop(L, -2);
    os_unfair_lock_lock(&gWsLock);
    auto it = gWsInstances.find(wsId);
    AethericWebSocketClient *client = (it != gWsInstances.end() && it->second.clientRef)
        ? (__bridge AethericWebSocketClient *)it->second.clientRef
        : nil;
    os_unfair_lock_unlock(&gWsLock);
    if (client) {
        [client close];
    }
    return 0;
}

static int l_websocket_connect(lua_State *L) {
    size_t len = 0;
    const char *urlC = gEnvLua.tolstring(L, 1, &len);
    if (!urlC) {
        return envRaiseError(L, "WebSocket.connect expects a url string");
    }
    NSString *url = [[NSString alloc] initWithBytes:urlC length:len encoding:NSUTF8StringEncoding];
    NSMutableDictionary<NSString *, NSString *> *wsHeaders = buildSessionHttpHeaders(L, url);
    if (gEnvLua.gettop(L) >= 2 && gEnvLua.type(L, 2) == AETHERIC_LUA_TTABLE) {
        gEnvLua.pushnil(L);
        while (gEnvLua.next(L, 2) != 0) {
            if (gEnvLua.type(L, -2) == AETHERIC_LUA_TSTRING && gEnvLua.type(L, -1) == AETHERIC_LUA_TSTRING) {
                size_t kLen = 0, vLen = 0;
                const char *k = gEnvLua.tolstring(L, -2, &kLen);
                const char *v = gEnvLua.tolstring(L, -1, &vLen);
                if (k && v) {
                    NSString *hk = [[NSString alloc] initWithBytes:k length:kLen encoding:NSUTF8StringEncoding];
                    NSString *hv = [[NSString alloc] initWithBytes:v length:vLen encoding:NSUTF8StringEncoding];
                    if (hk && hv) {
                        setHeaderCaseInsensitive(wsHeaders, hk, hv);
                    }
                }
            }
            gEnvLua.settop(L, -2);
        }
    }
    AethericWebSocketClient *client = [AethericWebSocketClient connectToURLString:url headers:wsHeaders];
    if (!client) {
        return envRaiseError(L, "WebSocket connection failed");
    }

    uint64_t wsId = gNextWsId++;
    gEnvLua.createtable(L, 0, 8);
    int wsTbl = gEnvLua.gettop(L);
    gEnvLua.pushnumber(L, static_cast<double>(wsId));
    gEnvLua.setfield(L, wsTbl, "__ovr_ws_id");
    envRegisterFunction(L, wsTbl, "Send", l_ws_send);
    envRegisterFunction(L, wsTbl, "send", l_ws_send);
    envRegisterFunction(L, wsTbl, "Close", l_ws_close);
    envRegisterFunction(L, wsTbl, "close", l_ws_close);

    createLuaSignalObject(L);
    gEnvLua.pushvalue(L, -1);
    int msgRef = gEnvLua.ref(L, -1);
    gEnvLua.settop(L, -2);
    gEnvLua.setfield(L, wsTbl, "OnMessage");

    createLuaSignalObject(L);
    gEnvLua.pushvalue(L, -1);
    int closeRef = gEnvLua.ref(L, -1);
    gEnvLua.settop(L, -2);
    gEnvLua.setfield(L, wsTbl, "OnClose");

    createLuaSignalObject(L);
    gEnvLua.pushvalue(L, -1);
    int errRef = gEnvLua.ref(L, -1);
    gEnvLua.settop(L, -2);
    gEnvLua.setfield(L, wsTbl, "OnError");

    WsInstanceState st;
    st.wsId = wsId;
    st.clientRef = const_cast<void *>(CFBridgingRetain(client));
    st.msgSignalRef = msgRef;
    st.closeSignalRef = closeRef;
    st.errorSignalRef = errRef;

    os_unfair_lock_lock(&gWsLock);
    gWsInstances[wsId] = st;
    os_unfair_lock_unlock(&gWsLock);

    client.onMessage = ^(NSString *message) {
        const char *u8 = message.UTF8String ?: "";
        os_unfair_lock_lock(&gWsLock);
        gWsEvents.push_back({wsId, 0, std::string(u8)});
        os_unfair_lock_unlock(&gWsLock);
    };
    client.onClose = ^{
        os_unfair_lock_lock(&gWsLock);
        gWsEvents.push_back({wsId, 1, std::string()});
        os_unfair_lock_unlock(&gWsLock);
    };
    client.onError = ^(NSString *errorMsg) {
        const char *u8 = errorMsg.UTF8String ?: "WebSocket error";
        os_unfair_lock_lock(&gWsLock);
        gWsEvents.push_back({wsId, 2, std::string(u8)});
        os_unfair_lock_unlock(&gWsLock);
    };

    gEnvLua.settop(L, wsTbl);
    return 1;
}

static const char *const kB64EncAliases[] = {
    "base64encode",
    "base64_encode",
    "base64.encode",
    "crypt.base64encode",
    "crypt.base64.encode",
    "crypt.base64_encode",
};

static const char *const kB64DecAliases[] = {
    "base64decode",
    "base64_decode",
    "base64.decode",
    "crypt.base64decode",
    "crypt.base64.decode",
    "crypt.base64_decode",
};

static const char *const kLz4CompAliases[] = {"lz4compress", "crypt.lz4compress"};
static const char *const kLz4DecompAliases[] = {"lz4decompress", "crypt.lz4decompress"};
static const char *const kRequestAliases[] = {"request", "http_request", "http.request", "syn.request"};
static const char *const kHttpGetAliases[] = {"httpget", "http_get", "http.get", "HttpGet", "HttpGetAsync"};
static const char *const kHttpPostAliases[] = {"httppost", "http_post", "http.post", "HttpPost", "HttpPostAsync"};
static const char *const kWsConnectAliases[] = {"WebSocket.connect", "websocket.connect", "syn.websocket.connect"};

}

void envRegisterCryptAndCodecLibs(lua_State *L, int envIdx) {
    gEnvLua.settop(L, envIdx);
    envRegisterAliases(L, kB64EncAliases, sizeof(kB64EncAliases) / sizeof(kB64EncAliases[0]), l_base64encode);
    envRegisterAliases(L, kB64DecAliases, sizeof(kB64DecAliases) / sizeof(kB64DecAliases[0]), l_base64decode);
    envRegisterAliases(L, kLz4CompAliases, 2, l_lz4compress);
    envRegisterAliases(L, kLz4DecompAliases, 2, l_lz4decompress);

    envEnsureSubtable(L, envIdx, "crypt");
    int cryptTbl = gEnvLua.gettop(L);
    envRegisterFunction(L, cryptTbl, "encrypt", l_crypt_encrypt);
    envRegisterFunction(L, cryptTbl, "decrypt", l_crypt_decrypt);
    envRegisterFunction(L, cryptTbl, "hash", l_crypt_hash);
    envRegisterFunction(L, cryptTbl, "hmac", l_crypt_hmac);
    envRegisterFunction(L, cryptTbl, "generatebytes", l_crypt_generatebytes);
    envRegisterFunction(L, cryptTbl, "generatekey", l_crypt_generatekey);
    envRegisterFunction(L, cryptTbl, "random", l_crypt_random);
    gEnvLua.settop(L, envIdx);

    envEnsureSubtable(L, envIdx, "Regex");
    int regexTbl = gEnvLua.gettop(L);
    envRegisterFunction(L, regexTbl, "Escape", l_regex_escape);
    envRegisterFunction(L, regexTbl, "new", l_regex_new);
    gEnvLua.settop(L, envIdx);
}

void envRegisterFilesystemAndNetworkLibs(lua_State *L, int envIdx) {
    gEnvLua.settop(L, envIdx);
    envRegisterFunction(L, envIdx, "writefile", l_writefile);
    envRegisterFunction(L, envIdx, "readfile", l_readfile);
    envRegisterFunction(L, envIdx, "appendfile", l_appendfile);
    envRegisterFunction(L, envIdx, "delfile", l_delfile);
    envRegisterFunction(L, envIdx, "isfile", l_isfile);
    envRegisterFunction(L, envIdx, "makefolder", l_makefolder);
    envRegisterFunction(L, envIdx, "isfolder", l_isfolder);
    envRegisterFunction(L, envIdx, "delfolder", l_delfolder);
    envRegisterFunction(L, envIdx, "listfiles", l_listfiles);
    envRegisterFunction(L, envIdx, "loadfile", l_loadfile, envCompileCont);
    envRegisterFunction(L, envIdx, "dofile", l_dofile);
    envRegisterFunction(L, envIdx, "getcustomasset", l_getcustomasset);
    envRegisterFunction(L, envIdx, "getsynasset", l_getcustomasset);

    envRegisterAliases(L, kRequestAliases, sizeof(kRequestAliases) / sizeof(kRequestAliases[0]), l_request, httpCont);
    envRegisterAliases(L, kHttpGetAliases, sizeof(kHttpGetAliases) / sizeof(kHttpGetAliases[0]), l_httpget, httpCont);
    envRegisterAliases(L, kHttpPostAliases, sizeof(kHttpPostAliases) / sizeof(kHttpPostAliases[0]), l_httppost, httpCont);
    envRegisterAliases(L, kWsConnectAliases, sizeof(kWsConnectAliases) / sizeof(kWsConnectAliases[0]), l_websocket_connect);
    gEnvLua.settop(L, envIdx);
}

int envHttpCont(lua_State *L, int status) {
    (void)status;
    return gEnvLua.gettop(L);
}

bool gHttpForceSync = false;

void envDbg(lua_State *L, const char *tag, int r) {
    int n = gEnvLua.gettop(L);
    int t = n > 0 ? gEnvLua.type(L, -1) : -1;
    size_t l = 0;
    if (t == AETHERIC_LUA_TSTRING) gEnvLua.tolstring(L, -1, &l);
    [ModMenuManager appendLog:[NSString stringWithFormat:@"Debug: %s r=%d top=%d type=%d len=%zu", tag, r, n, t, l]];
}

int envHttpGetImpl(lua_State *L) {
    [AethericCrashReporter setBreadcrumb:"lua:httpget"];
    int r = l_httpget(L);
    envDbg(L, "httpget", r);
    return r;
}

int envHttpPostImpl(lua_State *L) {
    return l_httppost(L);
}

int envHttpServiceGetImpl(lua_State *L) {
    if (gEnvLua.type(L, 2) != AETHERIC_LUA_TSTRING) {
        return envRaiseError(L, "HttpService:GetAsync expects a url string");
    }
    size_t ulen = 0;
    const char *u = gEnvLua.tolstring(L, 2, &ulen);
    NSString *url = [[NSString alloc] initWithBytes:u length:ulen encoding:NSUTF8StringEncoding];
    NSMutableDictionary<NSString *, NSString *> *headers = buildSessionHttpHeaders(L, url);
    if (gEnvLua.gettop(L) >= 4 && gEnvLua.type(L, 4) == AETHERIC_LUA_TTABLE) {
        mergeHeadersTable(L, 4, headers);
    }
    HttpJob j{};
    j.kind = 1;
    j.url = url;
    j.method = @"GET";
    j.headers = headers;
    j.bodyData = nil;
    return runHttpJob(L, j);
}

int envHttpServicePostImpl(lua_State *L) {
    if (gEnvLua.type(L, 2) != AETHERIC_LUA_TSTRING) {
        return envRaiseError(L, "HttpService:PostAsync expects a url string");
    }
    size_t ulen = 0, blen = 0;
    const char *u = gEnvLua.tolstring(L, 2, &ulen);
    const char *b = (gEnvLua.type(L, 3) == AETHERIC_LUA_TSTRING) ? gEnvLua.tolstring(L, 3, &blen) : nullptr;
    NSString *url = [[NSString alloc] initWithBytes:u length:ulen encoding:NSUTF8StringEncoding];
    NSMutableDictionary<NSString *, NSString *> *headers = buildSessionHttpHeaders(L, url);
    setHeaderCaseInsensitive(headers, @"Content-Type", resolveHttpContentType(L, 4));
    if (gEnvLua.gettop(L) >= 6 && gEnvLua.type(L, 6) == AETHERIC_LUA_TTABLE) {
        mergeHeadersTable(L, 6, headers);
    }
    HttpJob j{};
    j.kind = 2;
    j.url = url;
    j.method = @"POST";
    j.headers = headers;
    j.bodyData = b ? [NSData dataWithBytes:b length:blen] : [NSData data];
    return runHttpJob(L, j);
}

int envHttpServiceRequestImpl(lua_State *L) {
    HttpJob j{};
    if (!parseRequestJobAt(L, 2, j)) {
        return 0;
    }
    return runHttpJob(L, j);
}

void envInstallEngineHooks(void) {
}

void envPumpWebSocketQueue(lua_State *L) {
    std::vector<WsQueuedEvent> events;
    os_unfair_lock_lock(&gWsLock);
    if (!gWsEvents.empty()) {
        events.swap(gWsEvents);
    }
    os_unfair_lock_unlock(&gWsLock);
    if (events.empty()) {
        return;
    }

    int savedTop = gEnvLua.gettop(L);
    for (const auto &ev : events) {
        int sigRef = 0;
        os_unfair_lock_lock(&gWsLock);
        auto it = gWsInstances.find(ev.wsId);
        if (it != gWsInstances.end()) {
            sigRef = (ev.kind == 1) ? it->second.closeSignalRef : (ev.kind == 2 ? it->second.errorSignalRef : it->second.msgSignalRef);
        }
        os_unfair_lock_unlock(&gWsLock);
        if (sigRef == 0) {
            continue;
        }

        gEnvLua.getref(L, sigRef);
        if (gEnvLua.type(L, -1) != AETHERIC_LUA_TTABLE) {
            gEnvLua.settop(L, -2);
            continue;
        }
        gEnvLua.getfield(L, -1, "_listeners");
        int listIdx = gEnvLua.gettop(L);
        if (gEnvLua.type(L, listIdx) == AETHERIC_LUA_TTABLE) {
            int n = static_cast<int>(gEnvLua.objlen(L, listIdx));
            for (int i = 1; i <= n; i++) {
                gEnvLua.rawgeti(L, listIdx, i);
                int connIdx = gEnvLua.gettop(L);
                if (gEnvLua.type(L, connIdx) == AETHERIC_LUA_TTABLE) {
                    gEnvLua.getfield(L, connIdx, "Connected");
                    bool connected = gEnvLua.toboolean(L, -1) != 0;
                    gEnvLua.settop(L, -2);
                    if (connected) {
                        gEnvLua.getfield(L, connIdx, "_once");
                        bool isOnce = gEnvLua.toboolean(L, -1) != 0;
                        gEnvLua.settop(L, -2);
                        if (isOnce) {
                            gEnvLua.pushboolean(L, 0);
                            gEnvLua.setfield(L, connIdx, "Connected");
                        }
                        gEnvLua.getfield(L, connIdx, "_fn");
                        if (gEnvLua.type(L, -1) == AETHERIC_LUA_TFUNCTION) {
                            int nargs = 0;
                            if (ev.kind != 1) {
                                gEnvLua.pushlstring(L, ev.payload.data(), ev.payload.size());
                                nargs = 1;
                            }
                            envSafePCall(L, nargs, 0, 0);
                        } else {
                            gEnvLua.settop(L, -2);
                        }
                    }
                }
                gEnvLua.settop(L, listIdx);
            }
        }
        gEnvLua.settop(L, savedTop);
    }
}

void envResetLibState(void) {
    os_unfair_lock_lock(&gHttpLock);
    gHttpPending.clear();
    os_unfair_lock_unlock(&gHttpLock);
    gHttpWaitRef = 0;
    os_unfair_lock_lock(&gWsLock);
    for (auto &kv : gWsInstances) {
        if (kv.second.clientRef) {
            AethericWebSocketClient *c = (__bridge_transfer AethericWebSocketClient *)kv.second.clientRef;
            [c close];
        }
    }
    gWsInstances.clear();
    gWsEvents.clear();
    os_unfair_lock_unlock(&gWsLock);
}
