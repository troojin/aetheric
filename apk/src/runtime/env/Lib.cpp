#include "runtime/env/Internal.h"
#include "crash/CrashReporter.h"
#include "fs/VirtualFS.h"
#include "network/Networking.h"
#include "ui/MenuView.h"

#include <ctype.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <algorithm>
#include <mutex>
#include <regex>
#include <string>
#include <unordered_map>
#include <vector>

namespace {

std::mutex gWsLock;
std::mutex gAssetLock;
std::unordered_map<std::string, std::string> gCustomAssetMap;

static const char kB64[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

std::string base64EncodeBytes(const uint8_t *data, size_t len) {
    std::string out;
    out.reserve(((len + 2) / 3) * 4);
    for (size_t i = 0; i < len; i += 3) {
        uint32_t v = static_cast<uint32_t>(data[i]) << 16;
        if (i + 1 < len) v |= static_cast<uint32_t>(data[i + 1]) << 8;
        if (i + 2 < len) v |= static_cast<uint32_t>(data[i + 2]);
        out.push_back(kB64[(v >> 18) & 0x3F]);
        out.push_back(kB64[(v >> 12) & 0x3F]);
        out.push_back((i + 1 < len) ? kB64[(v >> 6) & 0x3F] : '=');
        out.push_back((i + 2 < len) ? kB64[v & 0x3F] : '=');
    }
    return out;
}

bool base64DecodeString(const char *str, size_t len, std::vector<uint8_t> &out) {
    if (!str) return false;
    int T[256];
    for (int i = 0; i < 256; i++) T[i] = -1;
    for (int i = 0; i < 64; i++) T[static_cast<uint8_t>(kB64[i])] = i;
    out.clear();
    int val = 0, valb = -8;
    for (size_t i = 0; i < len; i++) {
        uint8_t c = static_cast<uint8_t>(str[i]);
        if (T[c] == -1) {
            if (c == '=') break;
            if (isspace(c)) continue;
            return false;
        }
        val = (val << 6) + T[c];
        valb += 6;
        if (valb >= 0) {
            out.push_back(static_cast<uint8_t>((val >> valb) & 0xFF));
            valb -= 8;
        }
    }
    return true;
}

std::string bytesToHex(const uint8_t *bytes, size_t len) {
    static const char kHex[] = "0123456789abcdef";
    std::string out;
    out.reserve(len * 2);
    for (size_t i = 0; i < len; i++) {
        out.push_back(kHex[(bytes[i] >> 4) & 0xf]);
        out.push_back(kHex[bytes[i] & 0xf]);
    }
    return out;
}

void randomBytes(uint8_t *dst, size_t n) {
    int fd = open("/dev/urandom", O_RDONLY);
    if (fd >= 0) {
        size_t got = 0;
        while (got < n) {
            ssize_t r = read(fd, dst + got, n - got);
            if (r <= 0) break;
            got += static_cast<size_t>(r);
        }
        close(fd);
        if (got == n) return;
    }
    for (size_t i = 0; i < n; i++) {
        dst[i] = static_cast<uint8_t>(rand() & 0xff);
    }
}

void sha256Raw(const uint8_t *data, size_t len, uint8_t out[32]) {
    static const uint32_t K[64] = {
        0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,
        0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,
        0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,
        0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,
        0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,
        0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,
        0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,
        0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2
    };
    uint32_t h[8] = {0x6a09e667,0xbb67ae85,0x3c6ef372,0xa54ff53a,0x510e527f,0x9b05688c,0x1f83d9ab,0x5be0cd19};
    size_t padded = ((len + 9 + 63) / 64) * 64;
    std::vector<uint8_t> msg(padded, 0);
    if (len > 0) memcpy(msg.data(), data, len);
    msg[len] = 0x80;
    uint64_t bitLen = static_cast<uint64_t>(len) * 8ULL;
    for (int i = 0; i < 8; i++) msg[padded - 1 - i] = static_cast<uint8_t>((bitLen >> (i * 8)) & 0xff);
    auto rotr = [](uint32_t x, uint32_t n) { return (x >> n) | (x << (32 - n)); };
    for (size_t chunk = 0; chunk < padded; chunk += 64) {
        uint32_t w[64];
        for (int i = 0; i < 16; i++) {
            w[i] = (uint32_t(msg[chunk + i * 4]) << 24) | (uint32_t(msg[chunk + i * 4 + 1]) << 16) |
                   (uint32_t(msg[chunk + i * 4 + 2]) << 8) | uint32_t(msg[chunk + i * 4 + 3]);
        }
        for (int i = 16; i < 64; i++) {
            uint32_t s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3);
            uint32_t s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10);
            w[i] = w[i - 16] + s0 + w[i - 7] + s1;
        }
        uint32_t a=h[0], b=h[1], c=h[2], d=h[3], e=h[4], f=h[5], g=h[6], hh=h[7];
        for (int i = 0; i < 64; i++) {
            uint32_t S1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25);
            uint32_t ch = (e & f) ^ ((~e) & g);
            uint32_t t1 = hh + S1 + ch + K[i] + w[i];
            uint32_t S0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22);
            uint32_t maj = (a & b) ^ (a & c) ^ (b & c);
            uint32_t t2 = S0 + maj;
            hh=g; g=f; f=e; e=d+t1; d=c; c=b; b=a; a=t1+t2;
        }
        h[0]+=a; h[1]+=b; h[2]+=c; h[3]+=d; h[4]+=e; h[5]+=f; h[6]+=g; h[7]+=hh;
    }
    for (int i = 0; i < 8; i++) {
        out[i*4] = uint8_t(h[i]>>24); out[i*4+1] = uint8_t(h[i]>>16);
        out[i*4+2] = uint8_t(h[i]>>8); out[i*4+3] = uint8_t(h[i]);
    }
}

void sha512Raw(const uint8_t *data, size_t len, uint8_t out[64], bool is384) {
    static const uint64_t K[80] = {
        0x428a2f98d728ae22ULL,0x7137449123ef65cdULL,0xb5c0fbcfec4d3b2fULL,0xe9b5dba58189dbbcULL,
        0x3956c25bf348b538ULL,0x59f111f1b605d019ULL,0x923f82a4af194f9bULL,0xab1c5ed5da6d8118ULL,
        0xd807aa98a3030242ULL,0x12835b0145706fbeULL,0x243185be4ee4b28cULL,0x550c7dc3d5ffb4e2ULL,
        0x72be5d74f27b896fULL,0x80deb1fe3b1696b1ULL,0x9bdc06a725c71235ULL,0xc19bf174cf692694ULL,
        0xe49b69c19ef14ad2ULL,0xefbe4786384f25e3ULL,0x0fc19dc68b8cd5b5ULL,0x240ca1cc77ac9c65ULL,
        0x2de92c6f592b0275ULL,0x4a7484aa6ea6e483ULL,0x5cb0a9dcbd41fbd4ULL,0x76f988da831153b5ULL,
        0x983e5152ee66dfabULL,0xa831c66d2db43210ULL,0xb00327c898fb213fULL,0xbf597fc7beef0ee4ULL,
        0xc6e00bf33da88fc2ULL,0xd5a79147930aa725ULL,0x06ca6351e003826fULL,0x142929670a0e6e70ULL,
        0x27b70a8546d22ffcULL,0x2e1b21385c26c926ULL,0x4d2c6dfc5ac42aedULL,0x53380d139d95b3dfULL,
        0x650a73548baf63deULL,0x766a0abb3c77b2a8ULL,0x81c2c92e47edaee6ULL,0x92722c851482353bULL,
        0xa2bfe8a14cf10364ULL,0xa81a664bbc423001ULL,0xc24b8b70d0f89791ULL,0xc76c51a30654be30ULL,
        0xd192e819d6ef5218ULL,0xd69906245565a910ULL,0xf40e35855771202aULL,0x106aa07032bbd1b8ULL,
        0x19a4c116b8d2d0c8ULL,0x1e376c085141ab53ULL,0x2748774cdf8eeb99ULL,0x34b0bcb5e19b48a8ULL,
        0x391c0cb3c5c95a63ULL,0x4ed8aa4ae3418acbULL,0x5b9cca4f7763e373ULL,0x682e6ff3d6b2b8a3ULL,
        0x748f82ee5defb2fcULL,0x78a5636f43172f60ULL,0x84c87814a1f0ab72ULL,0x8cc702081a6439ecULL,
        0x90befffa23631e28ULL,0xa4506cebde82bde9ULL,0xbef9a3f7b2c67915ULL,0xc67178f2e372532bULL,
        0xca273eceea26619cULL,0xd186b8c721c0c207ULL,0xeada7dd6cde0eb1eULL,0xf57d4f7fee6ed178ULL,
        0x06f067aa72176fbaULL,0x0a637dc5a2c898a6ULL,0x113f9804bef90daeULL,0x1b710b35131c471bULL,
        0x28db77f523047d84ULL,0x32caab7b40c72493ULL,0x3c9ebe0a15c9bebcULL,0x431d67c49c100d4cULL,
        0x4cc5d4becb3e42b6ULL,0x597f299cfc657e2aULL,0x5fcb6fab3ad6faecULL,0x6c44198c4a475817ULL
    };
    uint64_t h[8];
    if (is384) {
        uint64_t iv[8] = {0xcbbb9d5dc1059ed8ULL,0x629a292a367cd507ULL,0x9159015a3070dd17ULL,0x152fecd8f70e5939ULL,
                          0x67332667ffc00b31ULL,0x8eb44a8768581511ULL,0xdb0c2e0d64f98fa7ULL,0x47b5481dbefa4fa4ULL};
        memcpy(h, iv, sizeof(h));
    } else {
        uint64_t iv[8] = {0x6a09e667f3bcc908ULL,0xbb67ae8584caa73bULL,0x3c6ef372fe94f82bULL,0xa54ff53a5f1d36f1ULL,
                          0x510e527fade682d1ULL,0x9b05688c2b3e6c1fULL,0x1f83d9abfb41bd6bULL,0x5be0cd19137e2179ULL};
        memcpy(h, iv, sizeof(h));
    }
    size_t padded = ((len + 17 + 127) / 128) * 128;
    std::vector<uint8_t> msg(padded, 0);
    if (len > 0) memcpy(msg.data(), data, len);
    msg[len] = 0x80;
    uint64_t bitLen = static_cast<uint64_t>(len) * 8ULL;
    for (int i = 0; i < 8; i++) msg[padded - 1 - i] = static_cast<uint8_t>((bitLen >> (i * 8)) & 0xff);
    auto rotr = [](uint64_t x, uint32_t n) { return (x >> n) | (x << (64 - n)); };
    for (size_t chunk = 0; chunk < padded; chunk += 128) {
        uint64_t w[80];
        for (int i = 0; i < 16; i++) {
            w[i] = 0;
            for (int b = 0; b < 8; b++) w[i] = (w[i] << 8) | msg[chunk + i * 8 + b];
        }
        for (int i = 16; i < 80; i++) {
            uint64_t s0 = rotr(w[i-15], 1) ^ rotr(w[i-15], 8) ^ (w[i-15] >> 7);
            uint64_t s1 = rotr(w[i-2], 19) ^ rotr(w[i-2], 61) ^ (w[i-2] >> 6);
            w[i] = w[i-16] + s0 + w[i-7] + s1;
        }
        uint64_t a=h[0],b=h[1],c=h[2],d=h[3],e=h[4],f=h[5],g=h[6],hh=h[7];
        for (int i = 0; i < 80; i++) {
            uint64_t S1 = rotr(e, 14) ^ rotr(e, 18) ^ rotr(e, 41);
            uint64_t ch = (e & f) ^ ((~e) & g);
            uint64_t t1 = hh + S1 + ch + K[i] + w[i];
            uint64_t S0 = rotr(a, 28) ^ rotr(a, 34) ^ rotr(a, 39);
            uint64_t maj = (a & b) ^ (a & c) ^ (b & c);
            uint64_t t2 = S0 + maj;
            hh=g; g=f; f=e; e=d+t1; d=c; c=b; b=a; a=t1+t2;
        }
        h[0]+=a; h[1]+=b; h[2]+=c; h[3]+=d; h[4]+=e; h[5]+=f; h[6]+=g; h[7]+=hh;
    }
    for (int i = 0; i < 8; i++) {
        for (int b = 0; b < 8; b++) {
            out[i*8 + b] = static_cast<uint8_t>((h[i] >> ((7 - b) * 8)) & 0xff);
        }
    }
}

void hmacSha256(const uint8_t *key, size_t keyLen, const uint8_t *data, size_t dataLen, uint8_t out[32]) {
    uint8_t kPad[64];
    memset(kPad, 0, sizeof(kPad));
    if (keyLen > 64) {
        sha256Raw(key, keyLen, kPad);
    } else if (keyLen > 0) {
        memcpy(kPad, key, keyLen);
    }
    std::vector<uint8_t> inner(64 + dataLen);
    for (int i = 0; i < 64; i++) inner[i] = kPad[i] ^ 0x36;
    if (dataLen > 0) memcpy(inner.data() + 64, data, dataLen);
    uint8_t ihash[32];
    sha256Raw(inner.data(), inner.size(), ihash);
    uint8_t outer[64 + 32];
    for (int i = 0; i < 64; i++) outer[i] = kPad[i] ^ 0x5c;
    memcpy(outer + 64, ihash, 32);
    sha256Raw(outer, sizeof(outer), out);
}

static const uint8_t kSbox[256] = {
    0x63,0x7c,0x77,0x7b,0xf2,0x6b,0x6f,0xc5,0x30,0x01,0x67,0x2b,0xfe,0xd7,0xab,0x76,
    0xca,0x82,0xc9,0x7d,0xfa,0x59,0x47,0xf0,0xad,0xd4,0xa2,0xaf,0x9c,0xa4,0x72,0xc0,
    0xb7,0xfd,0x93,0x26,0x36,0x3f,0xf7,0xcc,0x34,0xa5,0xe5,0xf1,0x71,0xd8,0x31,0x15,
    0x04,0xc7,0x23,0xc3,0x18,0x96,0x05,0x9a,0x07,0x12,0x80,0xe2,0xeb,0x27,0xb2,0x75,
    0x09,0x83,0x2c,0x1a,0x1b,0x6e,0x5a,0xa0,0x52,0x3b,0xd6,0xb3,0x29,0xe3,0x2f,0x84,
    0x53,0xd1,0x00,0xed,0x20,0xfc,0xb1,0x5b,0x6a,0xcb,0xbe,0x39,0x4a,0x4c,0x58,0xcf,
    0xd0,0xef,0xaa,0xfb,0x43,0x4d,0x33,0x85,0x45,0xf9,0x02,0x7f,0x50,0x3c,0x9f,0xa8,
    0x51,0xa3,0x40,0x8f,0x92,0x9d,0x38,0xf5,0xbc,0xb6,0xda,0x21,0x10,0xff,0xf3,0xd2,
    0xcd,0x0c,0x13,0xec,0x5f,0x97,0x44,0x17,0xc4,0xa7,0x7e,0x3d,0x64,0x5d,0x19,0x73,
    0x60,0x81,0x4f,0xdc,0x22,0x2a,0x90,0x88,0x46,0xee,0xb8,0x14,0xde,0x5e,0x0b,0xdb,
    0xe0,0x32,0x3a,0x0a,0x49,0x06,0x24,0x5c,0xc2,0xd3,0xac,0x62,0x91,0x95,0xe4,0x79,
    0xe7,0xc8,0x37,0x6d,0x8d,0xd5,0x4e,0xa9,0x6c,0x56,0xf4,0xea,0x65,0x7a,0xae,0x08,
    0xba,0x78,0x25,0x2e,0x1c,0xa6,0xb4,0xc6,0xe8,0xdd,0x74,0x1f,0x4b,0xbd,0x8b,0x8a,
    0x70,0x3e,0xb5,0x66,0x48,0x03,0xf6,0x0e,0x61,0x35,0x57,0xb9,0x86,0xc1,0x1d,0x9e,
    0xe1,0xf8,0x98,0x11,0x69,0xd9,0x8e,0x94,0x9b,0x1e,0x87,0xe9,0xce,0x55,0x28,0xdf,
    0x8c,0xa1,0x89,0x0d,0xbf,0xe6,0x42,0x68,0x41,0x99,0x2d,0x0f,0xb0,0x54,0xbb,0x16
};

static const uint8_t kInvSbox[256] = {
    0x52,0x09,0x6a,0xd5,0x30,0x36,0xa5,0x38,0xbf,0x40,0xa3,0x9e,0x81,0xf3,0xd7,0xfb,
    0x7c,0xe3,0x39,0x82,0x9b,0x2f,0xff,0x87,0x34,0x8e,0x43,0x44,0xc4,0xde,0xe9,0xcb,
    0x54,0x7b,0x94,0x32,0xa6,0xc2,0x23,0x3d,0xee,0x4c,0x95,0x0b,0x42,0xfa,0xc3,0x4e,
    0x08,0x2e,0xa1,0x66,0x28,0xd9,0x24,0xb2,0x76,0x5b,0xa2,0x49,0x6d,0x8b,0xd1,0x25,
    0x72,0xf8,0xf6,0x64,0x86,0x68,0x98,0x16,0xd4,0xa4,0x5c,0xcc,0x5d,0x65,0xb6,0x92,
    0x6c,0x70,0x48,0x50,0xfd,0xed,0xb9,0xda,0x5e,0x15,0x46,0x57,0xa7,0x8d,0x9d,0x84,
    0x90,0xd8,0xab,0x00,0x8c,0xbc,0xd3,0x0a,0xf7,0xe4,0x58,0x05,0xb8,0xb3,0x45,0x06,
    0xd0,0x2c,0x1e,0x8f,0xca,0x3f,0x0f,0x02,0xc1,0xaf,0xbd,0x03,0x01,0x13,0x8a,0x6b,
    0x3a,0x91,0x11,0x41,0x4f,0x67,0xdc,0xea,0x97,0xf2,0xcf,0xce,0xf0,0xb4,0xe6,0x73,
    0x96,0xac,0x74,0x22,0xe7,0xad,0x35,0x85,0xe2,0xf9,0x37,0xe8,0x1c,0x75,0xdf,0x6e,
    0x47,0xf1,0x1a,0x71,0x1d,0x29,0xc5,0x89,0x6f,0xb7,0x62,0x0e,0xaa,0x18,0xbe,0x1b,
    0xfc,0x56,0x3e,0x4b,0xc6,0xd2,0x79,0x20,0x9a,0xdb,0xc0,0xfe,0x78,0xcd,0x5a,0xf4,
    0x1f,0xdd,0xa8,0x33,0x88,0x07,0xc7,0x31,0xb1,0x12,0x10,0x59,0x27,0x80,0xec,0x5f,
    0x60,0x51,0x7f,0xa9,0x19,0xb5,0x4a,0x0d,0x2d,0xe5,0x7a,0x9f,0x93,0xc9,0x9c,0xef,
    0xa0,0xe0,0x3b,0x4d,0xae,0x2a,0xf5,0xb0,0xc8,0xeb,0xbb,0x3c,0x83,0x53,0x99,0x61,
    0x17,0x2b,0x04,0x7e,0xba,0x77,0xd6,0x26,0xe1,0x69,0x14,0x63,0x55,0x21,0x0c,0x7d
};

uint8_t xtime(uint8_t x) { return static_cast<uint8_t>((x << 1) ^ (((x >> 7) & 1) * 0x1b)); }

uint8_t gmul(uint8_t a, uint8_t b) {
    uint8_t p = 0;
    for (int i = 0; i < 8; i++) {
        if (b & 1) p ^= a;
        a = xtime(a);
        b >>= 1;
    }
    return p;
}

struct AesCtx {
    uint8_t rk[240];
    int nr;
};

void aesInit(AesCtx &ctx, const uint8_t *key, size_t keyLen) {
    static const uint8_t rcon[11] = {0x8d,0x01,0x02,0x04,0x08,0x10,0x20,0x40,0x80,0x1b,0x36};
    int nk = (keyLen == 16) ? 4 : (keyLen == 24 ? 6 : 8);
    ctx.nr = nk + 6;
    memcpy(ctx.rk, key, nk * 4);
    for (int i = nk; i < 4 * (ctx.nr + 1); i++) {
        uint8_t temp[4];
        memcpy(temp, &ctx.rk[(i - 1) * 4], 4);
        if (i % nk == 0) {
            uint8_t t = temp[0];
            temp[0] = kSbox[temp[1]] ^ rcon[i / nk];
            temp[1] = kSbox[temp[2]];
            temp[2] = kSbox[temp[3]];
            temp[3] = kSbox[t];
        } else if (nk > 6 && i % nk == 4) {
            for (int j = 0; j < 4; j++) temp[j] = kSbox[temp[j]];
        }
        for (int j = 0; j < 4; j++) ctx.rk[i * 4 + j] = ctx.rk[(i - nk) * 4 + j] ^ temp[j];
    }
}

void aesEncryptBlock(const AesCtx &ctx, const uint8_t in[16], uint8_t out[16]) {
    uint8_t s[16];
    for (int i = 0; i < 16; i++) s[i] = in[i] ^ ctx.rk[i];
    for (int r = 1; r <= ctx.nr; r++) {
        for (int i = 0; i < 16; i++) s[i] = kSbox[s[i]];
        uint8_t t = s[1]; s[1]=s[5]; s[5]=s[9]; s[9]=s[13]; s[13]=t;
        t=s[2]; s[2]=s[10]; s[10]=t; t=s[6]; s[6]=s[14]; s[14]=t;
        t=s[15]; s[15]=s[11]; s[11]=s[7]; s[7]=s[3]; s[3]=t;
        if (r < ctx.nr) {
            for (int c = 0; c < 4; c++) {
                int i = c * 4;
                uint8_t a=s[i], b=s[i+1], cc=s[i+2], d=s[i+3];
                s[i]   = gmul(a,2) ^ gmul(b,3) ^ cc ^ d;
                s[i+1] = a ^ gmul(b,2) ^ gmul(cc,3) ^ d;
                s[i+2] = a ^ b ^ gmul(cc,2) ^ gmul(d,3);
                s[i+3] = gmul(a,3) ^ b ^ cc ^ gmul(d,2);
            }
        }
        for (int i = 0; i < 16; i++) s[i] ^= ctx.rk[r * 16 + i];
    }
    memcpy(out, s, 16);
}

void aesDecryptBlock(const AesCtx &ctx, const uint8_t in[16], uint8_t out[16]) {
    uint8_t s[16];
    for (int i = 0; i < 16; i++) s[i] = in[i] ^ ctx.rk[ctx.nr * 16 + i];
    for (int r = ctx.nr - 1; r >= 0; r--) {
        uint8_t t = s[13]; s[13]=s[9]; s[9]=s[5]; s[5]=s[1]; s[1]=t;
        t=s[2]; s[2]=s[10]; s[10]=t; t=s[6]; s[6]=s[14]; s[14]=t;
        t=s[3]; s[3]=s[7]; s[7]=s[11]; s[11]=s[15]; s[15]=t;
        for (int i = 0; i < 16; i++) s[i] = kInvSbox[s[i]];
        for (int i = 0; i < 16; i++) s[i] ^= ctx.rk[r * 16 + i];
        if (r > 0) {
            for (int c = 0; c < 4; c++) {
                int i = c * 4;
                uint8_t a=s[i], b=s[i+1], cc=s[i+2], d=s[i+3];
                s[i]   = gmul(a,14) ^ gmul(b,11) ^ gmul(cc,13) ^ gmul(d,9);
                s[i+1] = gmul(a,9)  ^ gmul(b,14) ^ gmul(cc,11) ^ gmul(d,13);
                s[i+2] = gmul(a,13) ^ gmul(b,9)  ^ gmul(cc,14) ^ gmul(d,11);
                s[i+3] = gmul(a,11) ^ gmul(b,13) ^ gmul(cc,9)  ^ gmul(d,14);
            }
        }
    }
    memcpy(out, s, 16);
}

int l_base64encode(lua_State *L) {
    size_t len = 0;
    const char *s = gEnvLua.tolstring(L, 1, &len);
    if (!s) return envRaiseError(L, "expected string");
    std::string out = base64EncodeBytes(reinterpret_cast<const uint8_t *>(s), len);
    gEnvLua.pushlstring(L, out.data(), out.size());
    return 1;
}

int l_base64decode(lua_State *L) {
    size_t len = 0;
    const char *s = gEnvLua.tolstring(L, 1, &len);
    if (!s) return envRaiseError(L, "expected string");
    std::vector<uint8_t> out;
    if (!base64DecodeString(s, len, out)) return envRaiseError(L, "invalid base64 input");
    gEnvLua.pushlstring(L, reinterpret_cast<const char *>(out.data()), out.size());
    return 1;
}

std::vector<uint8_t> lz4BlockCompress(const uint8_t *src, size_t srcLen) {
    std::vector<uint8_t> dst;
    if (srcLen == 0) return dst;
    static constexpr size_t kHashBits = 14;
    static constexpr size_t kHashSize = 1u << kHashBits;
    std::vector<uint32_t> hashTable(kHashSize, 0);
    auto hash4 = [](const uint8_t *p) -> uint32_t {
        uint32_t v;
        memcpy(&v, p, 4);
        return (v * 2654435761U) >> (32 - kHashBits);
    };
    size_t ip = 0, anchor = 0;
    while (ip + 12 < srcLen) {
        uint32_t h = hash4(src + ip);
        size_t matchPos = hashTable[h];
        hashTable[h] = static_cast<uint32_t>(ip);
        if (ip > matchPos && (ip - matchPos) <= 65535 && memcmp(src + matchPos, src + ip, 4) == 0) {
            size_t litLen = ip - anchor;
            size_t tokenPos = dst.size();
            dst.push_back(0);
            if (litLen >= 15) {
                dst[tokenPos] = 0xF0;
                size_t rem = litLen - 15;
                while (rem >= 255) { dst.push_back(255); rem -= 255; }
                dst.push_back(static_cast<uint8_t>(rem));
            } else {
                dst[tokenPos] = static_cast<uint8_t>(litLen << 4);
            }
            if (litLen > 0) dst.insert(dst.end(), src + anchor, src + anchor + litLen);
            uint16_t offset = static_cast<uint16_t>(ip - matchPos);
            dst.push_back(static_cast<uint8_t>(offset & 0xff));
            dst.push_back(static_cast<uint8_t>((offset >> 8) & 0xff));
            size_t matchLen = 4;
            while (ip + matchLen < srcLen - 5 && src[matchPos + matchLen] == src[ip + matchLen]) matchLen++;
            size_t encMatch = matchLen - 4;
            if (encMatch >= 15) {
                dst[tokenPos] |= 0x0F;
                size_t rem = encMatch - 15;
                while (rem >= 255) { dst.push_back(255); rem -= 255; }
                dst.push_back(static_cast<uint8_t>(rem));
            } else {
                dst[tokenPos] |= static_cast<uint8_t>(encMatch);
            }
            ip += matchLen;
            anchor = ip;
            continue;
        }
        ip++;
    }
    size_t lastLit = srcLen - anchor;
    if (lastLit >= 15) {
        dst.push_back(0xF0);
        size_t rem = lastLit - 15;
        while (rem >= 255) { dst.push_back(255); rem -= 255; }
        dst.push_back(static_cast<uint8_t>(rem));
    } else {
        dst.push_back(static_cast<uint8_t>(lastLit << 4));
    }
    dst.insert(dst.end(), src + anchor, src + srcLen);
    return dst;
}

bool lz4BlockDecompress(const uint8_t *src, size_t srcLen, size_t origLen, std::vector<uint8_t> &dst) {
    dst.resize(origLen);
    size_t ip = 0, op = 0;
    while (ip < srcLen) {
        uint8_t token = src[ip++];
        size_t litLen = (token >> 4) & 0x0F;
        if (litLen == 15) {
            uint8_t b = 255;
            while (ip < srcLen && b == 255) { b = src[ip++]; litLen += b; }
        }
        if (ip + litLen > srcLen || op + litLen > origLen) return false;
        memcpy(dst.data() + op, src + ip, litLen);
        ip += litLen;
        op += litLen;
        if (ip >= srcLen) break;
        if (ip + 2 > srcLen) return false;
        uint16_t offset = static_cast<uint16_t>(src[ip]) | (static_cast<uint16_t>(src[ip + 1]) << 8);
        ip += 2;
        if (offset == 0 || offset > op) return false;
        size_t matchLen = (token & 0x0F) + 4;
        if ((token & 0x0F) == 15) {
            uint8_t b = 255;
            while (ip < srcLen && b == 255) { b = src[ip++]; matchLen += b; }
        }
        if (op + matchLen > origLen) return false;
        for (size_t i = 0; i < matchLen; i++) {
            dst[op] = dst[op - offset];
            op++;
        }
    }
    return op == origLen;
}

int l_lz4compress(lua_State *L) {
    size_t len = 0;
    const char *s = gEnvLua.tolstring(L, 1, &len);
    if (!s) return envRaiseError(L, "expected string");
    std::vector<uint8_t> comp = lz4BlockCompress(reinterpret_cast<const uint8_t *>(s), len);
    gEnvLua.pushlstring(L, reinterpret_cast<const char *>(comp.data()), comp.size());
    return 1;
}

int l_lz4decompress(lua_State *L) {
    size_t len = 0;
    const char *s = gEnvLua.tolstring(L, 1, &len);
    int isnum = 0;
    int origSize = gEnvLua.tointegerx(L, 2, &isnum);
    if (!s || !isnum || origSize < 0) return envRaiseError(L, "lz4decompress expects (data, size)");
    std::vector<uint8_t> out;
    if (!lz4BlockDecompress(reinterpret_cast<const uint8_t *>(s), len, static_cast<size_t>(origSize), out)) {
        return envRaiseError(L, "lz4 decompression failed");
    }
    gEnvLua.pushlstring(L, reinterpret_cast<const char *>(out.data()), out.size());
    return 1;
}

int runAesCrypt(lua_State *L, bool encrypt) {
    size_t inLen = 0, keyLen = 0, ivLen = 0;
    const char *inPtr = gEnvLua.tolstring(L, 1, &inLen);
    const char *keyB64 = gEnvLua.tolstring(L, 2, &keyLen);
    if (!inPtr || !keyB64) return envRaiseError(L, "expected (data, key)");
    std::vector<uint8_t> keyBytes;
    if (!base64DecodeString(keyB64, keyLen, keyBytes)) return envRaiseError(L, "invalid base64 key");
    if (keyBytes.size() != 16 && keyBytes.size() != 24 && keyBytes.size() != 32) {
        keyBytes.resize(32, 0);
    }

    std::vector<uint8_t> ivBytes;
    if (gEnvLua.gettop(L) >= 3 && gEnvLua.type(L, 3) == AETHERIC_LUA_TSTRING) {
        const char *ivB64 = gEnvLua.tolstring(L, 3, &ivLen);
        if (!base64DecodeString(ivB64, ivLen, ivBytes)) return envRaiseError(L, "invalid base64 iv");
    } else if (encrypt) {
        ivBytes.resize(16);
        randomBytes(ivBytes.data(), 16);
    } else {
        ivBytes.assign(16, 0);
    }
    if (ivBytes.size() != 16) ivBytes.resize(16, 0);

    const char *modeRaw = (gEnvLua.gettop(L) >= 4 && gEnvLua.type(L, 4) == AETHERIC_LUA_TSTRING)
        ? gEnvLua.tolstring(L, 4, nullptr) : "CBC";
    std::string mode = modeRaw ? modeRaw : "CBC";
    std::transform(mode.begin(), mode.end(), mode.begin(), [](unsigned char c) { return static_cast<char>(toupper(c)); });

    std::vector<uint8_t> input;
    if (encrypt) {
        input.assign(reinterpret_cast<const uint8_t *>(inPtr), reinterpret_cast<const uint8_t *>(inPtr) + inLen);
    } else {
        if (!base64DecodeString(inPtr, inLen, input)) return envRaiseError(L, "invalid base64 ciphertext");
    }

    AesCtx ctx {};
    aesInit(ctx, keyBytes.data(), keyBytes.size());
    std::vector<uint8_t> out;

    if (mode == "CBC" || mode == "ECB") {
        if (encrypt) {
            uint8_t pad = static_cast<uint8_t>(16 - (input.size() % 16));
            input.insert(input.end(), pad, pad);
            out.resize(input.size());
            uint8_t prev[16];
            memcpy(prev, ivBytes.data(), 16);
            for (size_t i = 0; i < input.size(); i += 16) {
                uint8_t blk[16];
                for (int j = 0; j < 16; j++) blk[j] = (mode == "CBC") ? (input[i + j] ^ prev[j]) : input[i + j];
                aesEncryptBlock(ctx, blk, out.data() + i);
                memcpy(prev, out.data() + i, 16);
            }
        } else {
            if (input.empty() || (input.size() % 16) != 0) return envRaiseError(L, "invalid ciphertext length");
            out.resize(input.size());
            uint8_t prev[16];
            memcpy(prev, ivBytes.data(), 16);
            for (size_t i = 0; i < input.size(); i += 16) {
                uint8_t blk[16];
                aesDecryptBlock(ctx, input.data() + i, blk);
                for (int j = 0; j < 16; j++) out[i + j] = (mode == "CBC") ? (blk[j] ^ prev[j]) : blk[j];
                memcpy(prev, input.data() + i, 16);
            }
            uint8_t pad = out.back();
            if (pad == 0 || pad > 16) return envRaiseError(L, "invalid padding");
            out.resize(out.size() - pad);
        }
    } else if (mode == "CTR" || mode == "OFB" || mode == "CFB") {
        out.resize(input.size());
        uint8_t state[16], ks[16];
        memcpy(state, ivBytes.data(), 16);
        for (size_t i = 0; i < input.size(); i += 16) {
            aesEncryptBlock(ctx, state, ks);
            size_t chunk = std::min<size_t>(16, input.size() - i);
            for (size_t j = 0; j < chunk; j++) out[i + j] = input[i + j] ^ ks[j];
            if (mode == "CTR") {
                for (int k = 15; k >= 0; k--) {
                    if (++state[k] != 0) break;
                }
            } else if (mode == "OFB") {
                memcpy(state, ks, 16);
            } else {
                memcpy(state, encrypt ? (out.data() + i) : (input.data() + i), chunk);
            }
        }
    } else {
        return envRaiseError(L, "unsupported AES mode");
    }

    if (encrypt) {
        std::string cB64 = base64EncodeBytes(out.data(), out.size());
        std::string iB64 = base64EncodeBytes(ivBytes.data(), ivBytes.size());
        gEnvLua.pushlstring(L, cB64.data(), cB64.size());
        gEnvLua.pushlstring(L, iB64.data(), iB64.size());
        return 2;
    }
    gEnvLua.pushlstring(L, reinterpret_cast<const char *>(out.data()), out.size());
    return 1;
}

int l_crypt_encrypt(lua_State *L) { return runAesCrypt(L, true); }
int l_crypt_decrypt(lua_State *L) { return runAesCrypt(L, false); }

std::string normalizeAlgo(const char *raw) {
    std::string a = raw ? raw : "sha256";
    std::string out;
    for (unsigned char c : a) {
        if (isalnum(c)) out.push_back(static_cast<char>(tolower(c)));
    }
    return out;
}

int l_crypt_hash(lua_State *L) {
    size_t len = 0;
    const char *data = gEnvLua.tolstring(L, 1, &len);
    const char *algoRaw = gEnvLua.gettop(L) >= 2 ? gEnvLua.tolstring(L, 2, nullptr) : "sha256";
    if (!data) return envRaiseError(L, "expected string");
    std::string algo = normalizeAlgo(algoRaw);
    uint8_t digest[64];
    size_t dlen = 32;
    if (algo == "sha256") {
        sha256Raw(reinterpret_cast<const uint8_t *>(data), len, digest);
        dlen = 32;
    } else if (algo == "sha384") {
        sha512Raw(reinterpret_cast<const uint8_t *>(data), len, digest, true);
        dlen = 48;
    } else if (algo == "sha512") {
        sha512Raw(reinterpret_cast<const uint8_t *>(data), len, digest, false);
        dlen = 64;
    } else {
        return envRaiseError(L, "unsupported hash algorithm");
    }
    std::string hex = bytesToHex(digest, dlen);
    gEnvLua.pushlstring(L, hex.data(), hex.size());
    return 1;
}

int l_crypt_hmac(lua_State *L) {
    size_t keyLen = 0, dataLen = 0;
    const char *key = gEnvLua.tolstring(L, 1, &keyLen);
    const char *data = gEnvLua.tolstring(L, 2, &dataLen);
    if (!key || !data) return envRaiseError(L, "crypt.hmac expects (key, data)");
    uint8_t digest[32];
    hmacSha256(reinterpret_cast<const uint8_t *>(key), keyLen, reinterpret_cast<const uint8_t *>(data), dataLen, digest);
    std::string out = base64EncodeBytes(digest, 32);
    gEnvLua.pushlstring(L, out.data(), out.size());
    return 1;
}

int l_crypt_generatebytes(lua_State *L) {
    int isnum = 0;
    int count = gEnvLua.tointegerx(L, 1, &isnum);
    if (!isnum || count < 0 || count > 1048576) return envRaiseError(L, "invalid byte count");
    std::vector<uint8_t> buf(static_cast<size_t>(count));
    if (count > 0) randomBytes(buf.data(), buf.size());
    std::string b64 = base64EncodeBytes(buf.data(), buf.size());
    gEnvLua.pushlstring(L, b64.data(), b64.size());
    return 1;
}

int l_crypt_generatekey(lua_State *L) {
    uint8_t buf[32];
    randomBytes(buf, sizeof(buf));
    std::string b64 = base64EncodeBytes(buf, sizeof(buf));
    gEnvLua.pushlstring(L, b64.data(), b64.size());
    return 1;
}

int l_crypt_random(lua_State *L) {
    int isnum = 0;
    int count = gEnvLua.tointegerx(L, 1, &isnum);
    if (!isnum || count < 0 || count > 1048576) return envRaiseError(L, "invalid random byte count");
    std::vector<uint8_t> buf(static_cast<size_t>(count));
    if (count > 0) randomBytes(buf.data(), buf.size());
    gEnvLua.pushlstring(L, reinterpret_cast<const char *>(buf.data()), buf.size());
    return 1;
}

std::string workspaceRel(lua_State *L, int idx) {
    size_t len = 0;
    const char *s = gEnvLua.tolstring(L, idx, &len);
    if (!s || len == 0) return "";
    std::string rel(s, len);
    while (!rel.empty() && (rel.front() == '/' || rel.front() == '\\')) rel.erase(rel.begin());
    return "workspace/" + rel;
}

int l_writefile(lua_State *L) {
    std::string rel = workspaceRel(L, 1);
    size_t dlen = 0;
    const char *d = gEnvLua.tolstring(L, 2, &dlen);
    if (rel.empty() || !d) return envRaiseError(L, "writefile expects (path, data)");
    std::string err;
    if (!AethericVirtualFS::shared().writeData(std::string(d, dlen), rel, &err)) {
        return envRaiseError(L, err.c_str());
    }
    return 0;
}

int l_readfile(lua_State *L) {
    std::string rel = workspaceRel(L, 1);
    if (rel.empty()) return envRaiseError(L, "readfile expects path");
    std::string out;
    if (!AethericVirtualFS::shared().readData(rel, out)) {
        return envRaiseError(L, "file does not exist");
    }
    gEnvLua.pushlstring(L, out.data(), out.size());
    return 1;
}

int l_appendfile(lua_State *L) {
    std::string rel = workspaceRel(L, 1);
    size_t dlen = 0;
    const char *d = gEnvLua.tolstring(L, 2, &dlen);
    if (rel.empty() || !d) return envRaiseError(L, "appendfile expects (path, data)");
    std::string err;
    if (!AethericVirtualFS::shared().appendData(std::string(d, dlen), rel, &err)) {
        return envRaiseError(L, err.c_str());
    }
    return 0;
}

int l_delfile(lua_State *L) {
    std::string rel = workspaceRel(L, 1);
    if (rel.empty()) return envRaiseError(L, "delfile expects path");
    std::string err;
    if (!AethericVirtualFS::shared().deleteFile(rel, &err)) {
        return envRaiseError(L, err.c_str());
    }
    return 0;
}

int l_isfile(lua_State *L) {
    std::string rel = workspaceRel(L, 1);
    gEnvLua.pushboolean(L, (!rel.empty() && AethericVirtualFS::shared().isFile(rel)) ? 1 : 0);
    return 1;
}

int l_makefolder(lua_State *L) {
    std::string rel = workspaceRel(L, 1);
    if (rel.empty()) return envRaiseError(L, "makefolder expects path");
    std::string err;
    if (!AethericVirtualFS::shared().makeFolder(rel, &err)) {
        return envRaiseError(L, err.c_str());
    }
    return 0;
}

int l_isfolder(lua_State *L) {
    std::string rel = workspaceRel(L, 1);
    gEnvLua.pushboolean(L, (!rel.empty() && AethericVirtualFS::shared().isFolder(rel)) ? 1 : 0);
    return 1;
}

int l_delfolder(lua_State *L) {
    std::string rel = workspaceRel(L, 1);
    if (rel.empty()) return envRaiseError(L, "delfolder expects path");
    std::string err;
    if (!AethericVirtualFS::shared().deleteFolder(rel, &err)) {
        return envRaiseError(L, err.c_str());
    }
    return 0;
}

int l_listfiles(lua_State *L) {
    std::string rel = workspaceRel(L, 1);
    if (rel.empty()) rel = "workspace";
    auto items = AethericVirtualFS::shared().listFiles(rel);
    gEnvLua.createtable(L, static_cast<int>(items.size()), 0);
    int tblIdx = gEnvLua.gettop(L);
    for (size_t i = 0; i < items.size(); i++) {
        std::string item = items[i];
        if (item.rfind("workspace/", 0) == 0) item = item.substr(10);
        gEnvLua.pushlstring(L, item.data(), item.size());
        gEnvLua.rawseti(L, tblIdx, static_cast<int>(i + 1));
    }
    return 1;
}

int l_loadfile(lua_State *L) {
    std::string rel = workspaceRel(L, 1);
    if (rel.empty()) return envRaiseError(L, "loadfile expects path");
    std::string content;
    if (!AethericVirtualFS::shared().readData(rel, content)) {
        gEnvLua.pushnil(L);
        gEnvLua.pushstring(L, "file does not exist");
        return 2;
    }
    if (!gEnvLua.compile_and_load) {
        return envRaiseError(L, "compiler unavailable");
    }
    std::string chunk = "@" + rel;
    if (gEnvLua.compile_and_load(L, content.data(), content.size(), chunk.c_str()) != 0) {
        gEnvLua.pushnil(L);
        gEnvLua.insert(L, -2);
        return 2;
    }
    if (gEnvLua.set_proto_caps) {
        uint64_t caps = AETHERIC_FULL_CAPS;
        gEnvLua.set_proto_caps(L, -1, &caps);
    }
    return 1;
}

int l_getcustomasset(lua_State *L) {
    std::string rel = workspaceRel(L, 1);
    if (rel.empty() || !AethericVirtualFS::shared().isFile(rel)) {
        return envRaiseError(L, "custom asset file does not exist");
    }
    std::string clean = rel.rfind("workspace/", 0) == 0 ? rel.substr(10) : rel;
    {
        std::lock_guard<std::mutex> lock(gAssetLock);
        gCustomAssetMap[clean] = AethericVirtualFS::shared().workspacePath() + "/" + clean;
    }
    std::string uri = "rbxasset://aetheric_custom/" + clean;
    gEnvLua.pushlstring(L, uri.data(), uri.size());
    return 1;
}

static bool isLuarmorUrl(const std::string &url) {
    size_t schemeEnd = url.find("://");
    size_t hostStart = (schemeEnd == std::string::npos) ? 0 : (schemeEnd + 3);
    size_t hostEnd = url.find_first_of(":/?#", hostStart);
    std::string host = url.substr(hostStart, hostEnd == std::string::npos ? std::string::npos : (hostEnd - hostStart));
    for (char &ch : host) {
        if (ch >= 'A' && ch <= 'Z') {
            ch = static_cast<char>(ch - 'A' + 'a');
        }
    }
    if (host == "luarmor.net") {
        return true;
    }
    const std::string suffix = ".luarmor.net";
    return host.size() > suffix.size() && host.compare(host.size() - suffix.size(), suffix.size(), suffix) == 0;
}

static std::string fallbackSessionUuid(void) {
    static std::string cached;
    if (cached.empty()) {
        uint8_t rnd[16];
        randomBytes(rnd, sizeof(rnd));
        rnd[6] = (rnd[6] & 0x0f) | 0x40;
        rnd[8] = (rnd[8] & 0x3f) | 0x80;
        static const char hex[] = "0123456789abcdef";
        for (size_t i = 0; i < sizeof(rnd); i++) {
            if (i == 4 || i == 6 || i == 8 || i == 10) cached.push_back('-');
            cached.push_back(hex[(rnd[i] >> 4) & 0xf]);
            cached.push_back(hex[rnd[i] & 0xf]);
        }
    }
    return cached;
}

static void readGameSessionIds(lua_State *L, std::string &outGameId, int64_t &outPlaceId) {
    outGameId.clear();
    outPlaceId = 0;
    int savedTop = gEnvLua.gettop(L);
    gEnvLua.getfield(L, AETHERIC_LUA_GLOBALSINDEX, "game");
    if (gEnvLua.type(L, -1) == AETHERIC_LUA_TUSERDATA || gEnvLua.type(L, -1) == AETHERIC_LUA_TTABLE) {
        int gameIdx = gEnvLua.gettop(L);
        gEnvLua.getfield(L, gameIdx, "JobId");
        if (gEnvLua.type(L, -1) == AETHERIC_LUA_TSTRING) {
            const char *js = gEnvLua.tolstring(L, -1, nullptr);
            if (js && js[0] != '\0') {
                outGameId = js;
            }
        }
        gEnvLua.settop(L, gameIdx);
        gEnvLua.getfield(L, gameIdx, "PlaceId");
        if (gEnvLua.type(L, -1) == AETHERIC_LUA_TNUMBER) {
            outPlaceId = static_cast<int64_t>(gEnvLua.tonumberx(L, -1, nullptr));
        }
    }
    gEnvLua.settop(L, savedTop);
    if (outGameId.empty()) {
        outGameId = fallbackSessionUuid();
    }
}

static std::map<std::string, std::string> buildSessionHttpHeaders(lua_State *L, const std::string &url) {
    std::string gameId;
    int64_t placeId = 0;
    readGameSessionIds(L, gameId, placeId);
    std::string sessionJson = "{\"GameId\":\"" + gameId + "\",\"PlaceId\":" + std::to_string(placeId) + "}";
    std::map<std::string, std::string> headers;
    headers["Roblox-Game-Id"] = gameId;
    headers["Roblox-Session-Id"] = sessionJson;
    if (isLuarmorUrl(url)) {
        headers["User-Agent"] = "Seliware/1.0";
        headers["Seliware-Fingerprint"] = envPersistentHWID();
    } else {
        headers["User-Agent"] = "Aetheric/1.01";
        headers["Aetheric-Fingerprint"] = envPersistentHWID();
    }
    return headers;
}

int l_request(lua_State *L) {
    if (gEnvLua.type(L, 1) != AETHERIC_LUA_TTABLE) return envRaiseError(L, "request expects options table");
    gEnvLua.getfield(L, 1, "Url");
    if (gEnvLua.type(L, -1) != AETHERIC_LUA_TSTRING) {
        gEnvLua.settop(L, -2);
        gEnvLua.getfield(L, 1, "url");
    }
    size_t ulen = 0;
    const char *u = gEnvLua.tolstring(L, -1, &ulen);
    if (!u) return envRaiseError(L, "request missing Url");
    std::string url(u, ulen);
    gEnvLua.settop(L, -2);

    std::string method = "GET";
    gEnvLua.getfield(L, 1, "Method");
    if (gEnvLua.type(L, -1) == AETHERIC_LUA_TSTRING) {
        const char *m = gEnvLua.tolstring(L, -1, nullptr);
        if (m) method = m;
    }
    gEnvLua.settop(L, -2);

    std::map<std::string, std::string> headers = buildSessionHttpHeaders(L, url);
    gEnvLua.getfield(L, 1, "Headers");
    if (gEnvLua.type(L, -1) == AETHERIC_LUA_TTABLE) {
        int hIdx = gEnvLua.gettop(L);
        gEnvLua.pushnil(L);
        while (gEnvLua.next(L, hIdx) != 0) {
            if (gEnvLua.type(L, -2) == AETHERIC_LUA_TSTRING && gEnvLua.type(L, -1) == AETHERIC_LUA_TSTRING) {
                const char *k = gEnvLua.tolstring(L, -2, nullptr);
                const char *v = gEnvLua.tolstring(L, -1, nullptr);
                if (k && v) headers[k] = v;
            }
            gEnvLua.settop(L, -2);
        }
    }
    gEnvLua.settop(L, -2);

    std::string body;
    gEnvLua.getfield(L, 1, "Body");
    if (gEnvLua.type(L, -1) == AETHERIC_LUA_TSTRING) {
        size_t blen = 0;
        const char *b = gEnvLua.tolstring(L, -1, &blen);
        if (b) body.assign(b, blen);
    }
    gEnvLua.settop(L, -2);

    AethericHTTPResponse resp = AethericNetworking::performRequest(url, method, headers, body);
    gEnvLua.createtable(L, 0, 5);
    int resIdx = gEnvLua.gettop(L);
    gEnvLua.pushboolean(L, resp.success ? 1 : 0);
    gEnvLua.setfield(L, resIdx, "Success");
    gEnvLua.pushinteger(L, resp.statusCode);
    gEnvLua.setfield(L, resIdx, "StatusCode");
    gEnvLua.pushstring(L, resp.statusMessage.c_str());
    gEnvLua.setfield(L, resIdx, "StatusMessage");
    gEnvLua.pushlstring(L, resp.body.data(), resp.body.size());
    gEnvLua.setfield(L, resIdx, "Body");
    gEnvLua.createtable(L, 0, static_cast<int>(resp.headers.size()));
    int rhIdx = gEnvLua.gettop(L);
    for (const auto &kv : resp.headers) {
        if (kv.first.empty()) continue;
        gEnvLua.pushlstring(L, kv.second.data(), kv.second.size());
        gEnvLua.setfield(L, rhIdx, kv.first.c_str());
    }
    gEnvLua.setfield(L, resIdx, "Headers");
    return 1;
}

int l_identifyexecutor(lua_State *L) {
    gEnvLua.pushstring(L, "Aetheric");
    gEnvLua.pushstring(L, "1.01");
    return 2;
}

int l_getexecutorname(lua_State *L) {
    gEnvLua.pushstring(L, "Aetheric");
    return 1;
}

int l_gethwid(lua_State *L) {
    std::string hwid = envPersistentHWID();
    gEnvLua.pushlstring(L, hwid.data(), hwid.size());
    return 1;
}

const char *const kB64EncAliases[] = {"base64encode", "base64_encode", "crypt.base64encode", "crypt.base64.encode", "base64.encode"};
const char *const kB64DecAliases[] = {"base64decode", "base64_decode", "crypt.base64decode", "crypt.base64.decode", "base64.decode"};
const char *const kLz4CompAliases[] = {"lz4compress", "crypt.lz4compress"};
const char *const kLz4DecompAliases[] = {"lz4decompress", "crypt.lz4decompress"};
const char *const kRequestAliases[] = {"request", "http_request", "http.request", "syn.request"};
const char *const kHttpGetAliases[] = {"httpget", "HttpGet", "HttpGetAsync"};
const char *const kHttpPostAliases[] = {"httppost", "HttpPost", "HttpPostAsync"};

}

std::string envHashSHA256Hex(const uint8_t *bytes, size_t len) {
    uint8_t digest[32];
    sha256Raw(bytes, len, digest);
    return bytesToHex(digest, 32);
}

std::string envHashSHA384Hex(const uint8_t *bytes, size_t len) {
    uint8_t digest[64];
    sha512Raw(bytes, len, digest, true);
    return bytesToHex(digest, 48);
}

std::string envPersistentHWID(void) {
    static std::string cached;
    if (!cached.empty()) return cached;
    std::string stored;
    if (AethericVirtualFS::shared().readData("workspace/.aetheric_hwid", stored) && stored.size() >= 16) {
        cached = stored;
        return cached;
    }
    uint8_t rnd[16];
    randomBytes(rnd, sizeof(rnd));
    cached = envHashSHA256Hex(rnd, sizeof(rnd));
    AethericVirtualFS::shared().writeData(cached, "workspace/.aetheric_hwid", nullptr);
    return cached;
}

std::string envAssetRootDirectory(void) {
    return AethericVirtualFS::shared().workspacePath();
}

int envHttpGetImpl(lua_State *L) {
    int urlIdx = (gEnvLua.type(L, 1) == AETHERIC_LUA_TSTRING) ? 1 : 2;
    size_t ulen = 0;
    const char *u = (gEnvLua.type(L, urlIdx) == AETHERIC_LUA_TSTRING) ? gEnvLua.tolstring(L, urlIdx, &ulen) : nullptr;
    if (!u) return envRaiseError(L, "httpget expects url");
    std::string url(u, ulen);
    std::map<std::string, std::string> headers = buildSessionHttpHeaders(L, url);
    AethericHTTPResponse resp = AethericNetworking::performRequest(url, "GET", headers, "");
    if (!resp.success) return envRaiseError(L, "HTTP request failed");
    gEnvLua.pushlstring(L, resp.body.data(), resp.body.size());
    return 1;
}

int envHttpPostImpl(lua_State *L) {
    int urlIdx = (gEnvLua.type(L, 1) == AETHERIC_LUA_TSTRING) ? 1 : 2;
    size_t ulen = 0, blen = 0;
    const char *u = (gEnvLua.type(L, urlIdx) == AETHERIC_LUA_TSTRING) ? gEnvLua.tolstring(L, urlIdx, &ulen) : nullptr;
    const char *b = (gEnvLua.type(L, urlIdx + 1) == AETHERIC_LUA_TSTRING) ? gEnvLua.tolstring(L, urlIdx + 1, &blen) : nullptr;
    if (!u) return envRaiseError(L, "httppost expects url");
    std::string url(u, ulen);
    std::map<std::string, std::string> headers = buildSessionHttpHeaders(L, url);
    headers["Content-Type"] = "application/json";
    AethericHTTPResponse resp = AethericNetworking::performRequest(
        url, "POST", headers, b ? std::string(b, blen) : "");
    if (!resp.success) return envRaiseError(L, "HTTP POST failed");
    gEnvLua.pushlstring(L, resp.body.data(), resp.body.size());
    return 1;
}

void envRegisterCryptAndCodecLibs(lua_State *L, int envIdx) {
    envEnsureSubtable(L, envIdx, "crypt");
    envRegisterAliases(L, kB64EncAliases, sizeof(kB64EncAliases) / sizeof(kB64EncAliases[0]), l_base64encode);
    envRegisterAliases(L, kB64DecAliases, sizeof(kB64DecAliases) / sizeof(kB64DecAliases[0]), l_base64decode);
    envRegisterAliases(L, kLz4CompAliases, sizeof(kLz4CompAliases) / sizeof(kLz4CompAliases[0]), l_lz4compress);
    envRegisterAliases(L, kLz4DecompAliases, sizeof(kLz4DecompAliases) / sizeof(kLz4DecompAliases[0]), l_lz4decompress);
    static const char *const kEnc[] = {"crypt.encrypt"};
    static const char *const kDec[] = {"crypt.decrypt"};
    static const char *const kHash[] = {"crypt.hash"};
    static const char *const kHmac[] = {"crypt.hmac"};
    static const char *const kGenB[] = {"crypt.generatebytes"};
    static const char *const kGenK[] = {"crypt.generatekey"};
    static const char *const kRand[] = {"crypt.random"};
    envRegisterAliases(L, kEnc, 1, l_crypt_encrypt);
    envRegisterAliases(L, kDec, 1, l_crypt_decrypt);
    envRegisterAliases(L, kHash, 1, l_crypt_hash);
    envRegisterAliases(L, kHmac, 1, l_crypt_hmac);
    envRegisterAliases(L, kGenB, 1, l_crypt_generatebytes);
    envRegisterAliases(L, kGenK, 1, l_crypt_generatekey);
    envRegisterAliases(L, kRand, 1, l_crypt_random);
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
    envRegisterFunction(L, envIdx, "loadfile", l_loadfile);
    envRegisterFunction(L, envIdx, "getcustomasset", l_getcustomasset);
    envRegisterFunction(L, envIdx, "getsynasset", l_getcustomasset);
    envRegisterFunction(L, envIdx, "identifyexecutor", l_identifyexecutor);
    envRegisterFunction(L, envIdx, "getexecutorname", l_getexecutorname);
    envRegisterFunction(L, envIdx, "gethwid", l_gethwid);
    envRegisterAliases(L, kRequestAliases, sizeof(kRequestAliases) / sizeof(kRequestAliases[0]), l_request);
    envRegisterAliases(L, kHttpGetAliases, sizeof(kHttpGetAliases) / sizeof(kHttpGetAliases[0]), envHttpGetImpl);
    envRegisterAliases(L, kHttpPostAliases, sizeof(kHttpPostAliases) / sizeof(kHttpPostAliases[0]), envHttpPostImpl);
    gEnvLua.settop(L, envIdx);
}

void envInstallEngineHooks(void) {
}

void envPumpWebSocketQueue(lua_State *L) {
    (void)L;
}

void envResetLibState(void) {
    std::lock_guard<std::mutex> lock(gAssetLock);
    gCustomAssetMap.clear();
}
