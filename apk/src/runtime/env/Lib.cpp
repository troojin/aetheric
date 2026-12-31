#include "runtime/env/Internal.h"
#include "crash/CrashReporter.h"
#include "fs/VirtualFS.h"
#include "network/Networking.h"
#include "ui/MenuView.h"

#include <arpa/inet.h>
#include <ctype.h>
#include <fcntl.h>
#include <math.h>
#include <netdb.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <algorithm>
#include <atomic>
#include <map>
#include <memory>
#include <mutex>
#include <thread>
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

void sha256Raw(const uint8_t *data, size_t len, uint8_t out[32], bool is224 = false) {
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
    if (is224) {
        const uint32_t iv[8] = {0xc1059ed8,0x367cd507,0x3070dd17,0xf70e5939,0xffc00b31,0x68581511,0x64f98fa7,0xbefa4fa4};
        memcpy(h, iv, sizeof(h));
    }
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

void sha1Raw(const uint8_t *data, size_t len, uint8_t out[20]) {
    uint32_t h[5] = {0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0};
    size_t padded = ((len + 9 + 63) / 64) * 64;
    std::vector<uint8_t> msg(padded, 0);
    if (len > 0) memcpy(msg.data(), data, len);
    msg[len] = 0x80;
    uint64_t bits = static_cast<uint64_t>(len) * 8ULL;
    for (int i = 0; i < 8; i++) msg[padded - 1 - i] = static_cast<uint8_t>((bits >> (i * 8)) & 0xff);
    auto rotl = [](uint32_t x, int n) { return (x << n) | (x >> (32 - n)); };
    for (size_t c = 0; c < padded; c += 64) {
        uint32_t w[80];
        for (int i = 0; i < 16; i++) {
            w[i] = (uint32_t(msg[c + i * 4]) << 24) | (uint32_t(msg[c + i * 4 + 1]) << 16) |
                   (uint32_t(msg[c + i * 4 + 2]) << 8) | uint32_t(msg[c + i * 4 + 3]);
        }
        for (int i = 16; i < 80; i++) w[i] = rotl(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1);
        uint32_t a = h[0], b = h[1], cc = h[2], d = h[3], e = h[4];
        for (int i = 0; i < 80; i++) {
            uint32_t f, k;
            if (i < 20) { f = (b & cc) | ((~b) & d); k = 0x5A827999; }
            else if (i < 40) { f = b ^ cc ^ d; k = 0x6ED9EBA1; }
            else if (i < 60) { f = (b & cc) | (b & d) | (cc & d); k = 0x8F1BBCDC; }
            else { f = b ^ cc ^ d; k = 0xCA62C1D6; }
            uint32_t t = rotl(a, 5) + f + e + k + w[i];
            e = d; d = cc; cc = rotl(b, 30); b = a; a = t;
        }
        h[0] += a; h[1] += b; h[2] += cc; h[3] += d; h[4] += e;
    }
    for (int i = 0; i < 5; i++) {
        out[i * 4] = uint8_t(h[i] >> 24); out[i * 4 + 1] = uint8_t(h[i] >> 16);
        out[i * 4 + 2] = uint8_t(h[i] >> 8); out[i * 4 + 3] = uint8_t(h[i]);
    }
}

void md5Raw(const uint8_t *data, size_t len, uint8_t out[16]) {
    static const int S[64] = {
        7,12,17,22,7,12,17,22,7,12,17,22,7,12,17,22,
        5,9,14,20,5,9,14,20,5,9,14,20,5,9,14,20,
        4,11,16,23,4,11,16,23,4,11,16,23,4,11,16,23,
        6,10,15,21,6,10,15,21,6,10,15,21,6,10,15,21
    };
    uint32_t K[64];
    for (int i = 0; i < 64; i++) K[i] = static_cast<uint32_t>(fabs(sin(static_cast<double>(i + 1))) * 4294967296.0);
    uint32_t h[4] = {0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476};
    size_t padded = ((len + 9 + 63) / 64) * 64;
    std::vector<uint8_t> msg(padded, 0);
    if (len > 0) memcpy(msg.data(), data, len);
    msg[len] = 0x80;
    uint64_t bits = static_cast<uint64_t>(len) * 8ULL;
    for (int i = 0; i < 8; i++) msg[padded - 8 + i] = static_cast<uint8_t>((bits >> (i * 8)) & 0xff);
    for (size_t c = 0; c < padded; c += 64) {
        uint32_t m[16];
        for (int i = 0; i < 16; i++) {
            m[i] = uint32_t(msg[c + i * 4]) | (uint32_t(msg[c + i * 4 + 1]) << 8) |
                   (uint32_t(msg[c + i * 4 + 2]) << 16) | (uint32_t(msg[c + i * 4 + 3]) << 24);
        }
        uint32_t a = h[0], b = h[1], cc = h[2], d = h[3];
        for (int i = 0; i < 64; i++) {
            uint32_t f;
            int g;
            if (i < 16) { f = (b & cc) | ((~b) & d); g = i; }
            else if (i < 32) { f = (d & b) | ((~d) & cc); g = (5 * i + 1) % 16; }
            else if (i < 48) { f = b ^ cc ^ d; g = (3 * i + 5) % 16; }
            else { f = cc ^ (b | (~d)); g = (7 * i) % 16; }
            uint32_t t = d;
            d = cc;
            cc = b;
            uint32_t x = a + f + K[i] + m[g];
            b = b + ((x << S[i]) | (x >> (32 - S[i])));
            a = t;
        }
        h[0] += a; h[1] += b; h[2] += cc; h[3] += d;
    }
    for (int i = 0; i < 4; i++) {
        out[i * 4] = uint8_t(h[i]); out[i * 4 + 1] = uint8_t(h[i] >> 8);
        out[i * 4 + 2] = uint8_t(h[i] >> 16); out[i * 4 + 3] = uint8_t(h[i] >> 24);
    }
}

void keccakF(uint64_t st[25]) {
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

void sha3Raw(const uint8_t *data, size_t len, uint8_t *out, size_t outLen) {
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

size_t digestOf(const std::string &algo, const uint8_t *data, size_t len, uint8_t out[64], size_t *block) {
    size_t b = 64;
    size_t n = 0;
    if (algo == "sha256") { sha256Raw(data, len, out); n = 32; }
    else if (algo == "sha224") { sha256Raw(data, len, out, true); n = 28; }
    else if (algo == "sha1") { sha1Raw(data, len, out); n = 20; }
    else if (algo == "md5") { md5Raw(data, len, out); n = 16; }
    else if (algo == "sha384") { sha512Raw(data, len, out, true); n = 48; b = 128; }
    else if (algo == "sha512") { sha512Raw(data, len, out, false); n = 64; b = 128; }
    else if (algo == "sha3224") { sha3Raw(data, len, out, 28); n = 28; b = 144; }
    else if (algo == "sha3256") { sha3Raw(data, len, out, 32); n = 32; b = 136; }
    else if (algo == "sha3384") { sha3Raw(data, len, out, 48); n = 48; b = 104; }
    else if (algo == "sha3512") { sha3Raw(data, len, out, 64); n = 64; b = 72; }
    if (block) *block = b;
    return n;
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
    size_t dlen = digestOf(algo, reinterpret_cast<const uint8_t *>(data), len, digest, nullptr);
    if (!dlen) return envRaiseError(L, "unsupported hash algorithm");
    std::string hex = bytesToHex(digest, dlen);
    gEnvLua.pushlstring(L, hex.data(), hex.size());
    return 1;
}

int l_crypt_hmac(lua_State *L) {
    size_t keyLen = 0, dataLen = 0;
    const char *key = gEnvLua.tolstring(L, 1, &keyLen);
    const char *data = gEnvLua.tolstring(L, 2, &dataLen);
    const char *algoRaw = gEnvLua.gettop(L) >= 3 ? gEnvLua.tolstring(L, 3, nullptr) : "sha256";
    if (!key || !data) return envRaiseError(L, "crypt.hmac expects (key, data, algorithm?)");
    std::string algo = normalizeAlgo(algoRaw);
    uint8_t probe[64];
    size_t block = 64;
    size_t dlen = digestOf(algo, nullptr, 0, probe, &block);
    if (!dlen) return envRaiseError(L, "unsupported hmac algorithm");
    std::vector<uint8_t> k(block, 0);
    if (keyLen > block) digestOf(algo, reinterpret_cast<const uint8_t *>(key), keyLen, k.data(), nullptr);
    else if (keyLen > 0) memcpy(k.data(), key, keyLen);
    std::vector<uint8_t> inner(block + dataLen);
    for (size_t i = 0; i < block; i++) inner[i] = k[i] ^ 0x36;
    if (dataLen > 0) memcpy(inner.data() + block, data, dataLen);
    uint8_t ih[64];
    digestOf(algo, inner.data(), inner.size(), ih, nullptr);
    std::vector<uint8_t> outer(block + dlen);
    for (size_t i = 0; i < block; i++) outer[i] = k[i] ^ 0x5c;
    memcpy(outer.data() + block, ih, dlen);
    uint8_t res[64];
    digestOf(algo, outer.data(), outer.size(), res, nullptr);
    std::string out = base64EncodeBytes(res, dlen);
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
    return envCompileAndLoadYieldable(L, content.data(), content.size(), chunk.c_str(), false);
}

int l_dofile(lua_State *L) {
    std::string rel = workspaceRel(L, 1);
    if (rel.empty()) return envRaiseError(L, "loadfile expects path");
    std::string content;
    if (!AethericVirtualFS::shared().readData(rel, content)) {
        return envRaiseError(L, "file does not exist");
    }
    if (!gEnvLua.compile_and_load) {
        return envRaiseError(L, "compiler unavailable");
    }
    std::string chunk = "@" + rel;
    if (gEnvLua.compile_and_load(L, content.data(), content.size(), chunk.c_str()) != 0) {
        const char *msg = gEnvLua.tolstring(L, -1, nullptr);
        return envRaiseError(L, msg ? msg : "dofile compile error");
    }
    if (gEnvLua.set_proto_caps) {
        uint64_t caps = AETHERIC_FULL_CAPS;
        gEnvLua.set_proto_caps(L, -1, &caps);
    }
    if (gEnvLua.getref && gGenvRef != 0) {
        gEnvLua.getref(L, gGenvRef);
        gEnvLua.setfenv(L, -2);
    }
    gEnvLua.call(L, 0, AETHERIC_LUA_MULTRET);
    return gEnvLua.gettop(L);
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

std::string regexPattern(lua_State *L, int idx) {
    gEnvLua.getfield(L, idx, "__pattern");
    size_t n = 0;
    const char *s = gEnvLua.tolstring(L, -1, &n);
    std::string out = s ? std::string(s, n) : "";
    gEnvLua.settop(L, -2);
    return out;
}

int l_regex_escape(lua_State *L) {
    size_t n = 0;
    const char *s = gEnvLua.tolstring(L, 1, &n);
    if (!s) return envRaiseError(L, "expected string");
    std::string out;
    for (size_t i = 0; i < n; i++) {
        if (strchr("\\^$.|?*+()[]{}-/", s[i])) out.push_back('\\');
        out.push_back(s[i]);
    }
    gEnvLua.pushlstring(L, out.data(), out.size());
    return 1;
}

int l_regex_match(lua_State *L) {
    size_t n = 0;
    const char *s = gEnvLua.tolstring(L, 2, &n);
    if (!s) {
        gEnvLua.pushnil(L);
        return 1;
    }
    try {
        std::regex rx(regexPattern(L, 1));
        std::string in(s, n);
        std::smatch m;
        if (!std::regex_search(in, m, rx)) {
            gEnvLua.pushnil(L);
            return 1;
        }
        std::string r = m.str(0);
        gEnvLua.pushlstring(L, r.data(), r.size());
    } catch (...) {
        gEnvLua.pushnil(L);
    }
    return 1;
}

int l_regex_matchmany(lua_State *L) {
    size_t n = 0;
    const char *s = gEnvLua.tolstring(L, 2, &n);
    gEnvLua.createtable(L, 0, 0);
    int t = gEnvLua.gettop(L);
    if (!s) return 1;
    try {
        std::regex rx(regexPattern(L, 1));
        std::string in(s, n);
        int i = 0;
        for (auto it = std::sregex_iterator(in.begin(), in.end(), rx); it != std::sregex_iterator(); ++it) {
            std::string r = it->str(0);
            gEnvLua.pushlstring(L, r.data(), r.size());
            gEnvLua.rawseti(L, t, ++i);
        }
    } catch (...) {
    }
    return 1;
}

int l_regex_replace(lua_State *L) {
    size_t n = 0, rn = 0;
    const char *s = gEnvLua.tolstring(L, 2, &n);
    const char *rep = gEnvLua.tolstring(L, 3, &rn);
    if (!s || !rep) return envRaiseError(L, "Regex:Replace expects (input, replacement)");
    try {
        std::regex rx(regexPattern(L, 1));
        std::string r = std::regex_replace(std::string(s, n), rx, std::string(rep, rn));
        gEnvLua.pushlstring(L, r.data(), r.size());
    } catch (...) {
        return envRaiseError(L, "regex replace failed");
    }
    return 1;
}

int l_regex_new(lua_State *L) {
    size_t n = 0;
    const char *p = gEnvLua.tolstring(L, 1, &n);
    if (!p) return envRaiseError(L, "Regex.new expects a pattern string");
    try {
        std::regex probe(std::string(p, n));
    } catch (...) {
        return envRaiseError(L, "invalid regex");
    }
    gEnvLua.createtable(L, 0, 4);
    int o = gEnvLua.gettop(L);
    gEnvLua.pushlstring(L, p, n);
    gEnvLua.setfield(L, o, "__pattern");
    envRegisterFunction(L, o, "Match", l_regex_match);
    envRegisterFunction(L, o, "MatchMany", l_regex_matchmany);
    envRegisterFunction(L, o, "Replace", l_regex_replace);
    return 1;
}

struct WsConn {
    int fd = -1;
    bool tls = false;
    jobject sock = nullptr;
    jobject in = nullptr;
    jobject out = nullptr;
    std::mutex sendLock;
    bool ready = false;
    std::atomic<bool> closed{false};
    std::vector<std::pair<std::string, bool>> pending;
};

struct WsQueuedEvent {
    uint64_t wsId;
    int kind;
    std::string payload;
};

struct WsInstanceState {
    std::shared_ptr<WsConn> conn;
    int msgSignalRef = 0;
    int closeSignalRef = 0;
    int errorSignalRef = 0;
};

std::vector<WsQueuedEvent> gWsEvents;
std::unordered_map<uint64_t, WsInstanceState> gWsInstances;
uint64_t gNextWsId = 1;

JNIEnv *wsEnv(bool &att) {
    att = false;
    JavaVM *vm = AethericNetworking::javaVM();
    if (!vm) return nullptr;
    JNIEnv *env = nullptr;
    if (vm->GetEnv(reinterpret_cast<void **>(&env), JNI_VERSION_1_6) == JNI_OK) return env;
    if (vm->AttachCurrentThread(&env, nullptr) == JNI_OK) {
        att = true;
        return env;
    }
    return nullptr;
}

void wsDetach(bool att) {
    JavaVM *vm = AethericNetworking::javaVM();
    if (att && vm) vm->DetachCurrentThread();
}

bool jclear(JNIEnv *env) {
    if (!env->ExceptionCheck()) return false;
    env->ExceptionClear();
    return true;
}

bool wsTlsOpen(WsConn &c, JNIEnv *env, const std::string &host, int port) {
    jclass fc = env->FindClass("javax/net/ssl/SSLSocketFactory");
    jmethodID gd = fc ? env->GetStaticMethodID(fc, "getDefault", "()Ljavax/net/SocketFactory;") : nullptr;
    jobject fac = gd ? env->CallStaticObjectMethod(fc, gd) : nullptr;
    if (jclear(env) || !fac) return false;
    jclass sfc = env->FindClass("javax/net/SocketFactory");
    jmethodID cs = sfc ? env->GetMethodID(sfc, "createSocket", "(Ljava/lang/String;I)Ljava/net/Socket;") : nullptr;
    jstring jh = env->NewStringUTF(host.c_str());
    jobject s = cs ? env->CallObjectMethod(fac, cs, jh, static_cast<jint>(port)) : nullptr;
    if (jclear(env) || !s) return false;
    jclass sc = env->GetObjectClass(s);
    jmethodID gi = env->GetMethodID(sc, "getInputStream", "()Ljava/io/InputStream;");
    jmethodID go = env->GetMethodID(sc, "getOutputStream", "()Ljava/io/OutputStream;");
    jobject i = env->CallObjectMethod(s, gi);
    jobject o = env->CallObjectMethod(s, go);
    if (jclear(env) || !i || !o) return false;
    c.sock = env->NewGlobalRef(s);
    c.in = env->NewGlobalRef(i);
    c.out = env->NewGlobalRef(o);
    c.tls = true;
    return true;
}

bool wsPlainOpen(WsConn &c, const std::string &host, int port) {
    struct addrinfo hints {};
    hints.ai_socktype = SOCK_STREAM;
    struct addrinfo *res = nullptr;
    if (getaddrinfo(host.c_str(), std::to_string(port).c_str(), &hints, &res) != 0 || !res) return false;
    int fd = -1;
    for (struct addrinfo *p = res; p; p = p->ai_next) {
        fd = socket(p->ai_family, p->ai_socktype, p->ai_protocol);
        if (fd < 0) continue;
        struct timeval tv {15, 0};
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
        if (connect(fd, p->ai_addr, p->ai_addrlen) == 0) break;
        close(fd);
        fd = -1;
    }
    freeaddrinfo(res);
    if (fd < 0) return false;
    c.fd = fd;
    return true;
}

bool wsWriteRaw(WsConn &c, JNIEnv *env, const uint8_t *p, size_t n) {
    if (!c.tls) {
        size_t o = 0;
        while (o < n) {
            ssize_t r = send(c.fd, p + o, n - o, MSG_NOSIGNAL);
            if (r <= 0) return false;
            o += static_cast<size_t>(r);
        }
        return true;
    }
    if (!env) return false;
    jclass oc = env->FindClass("java/io/OutputStream");
    jmethodID w = env->GetMethodID(oc, "write", "([BII)V");
    jmethodID f = env->GetMethodID(oc, "flush", "()V");
    jbyteArray arr = env->NewByteArray(static_cast<jsize>(n));
    env->SetByteArrayRegion(arr, 0, static_cast<jsize>(n), reinterpret_cast<const jbyte *>(p));
    env->CallVoidMethod(c.out, w, arr, 0, static_cast<jint>(n));
    bool ok = !jclear(env);
    if (ok) {
        env->CallVoidMethod(c.out, f);
        ok = !jclear(env);
    }
    env->DeleteLocalRef(arr);
    env->DeleteLocalRef(oc);
    return ok;
}

bool wsWrite(WsConn &c, const uint8_t *p, size_t n) {
    std::lock_guard<std::mutex> g(c.sendLock);
    if (!c.tls) return wsWriteRaw(c, nullptr, p, n);
    bool att = false;
    JNIEnv *env = wsEnv(att);
    bool ok = wsWriteRaw(c, env, p, n);
    wsDetach(att);
    return ok;
}

bool wsReadExact(WsConn &c, JNIEnv *env, uint8_t *p, size_t n) {
    size_t o = 0;
    while (o < n) {
        if (!c.tls) {
            ssize_t r = recv(c.fd, p + o, n - o, 0);
            if (r <= 0) return false;
            o += static_cast<size_t>(r);
        } else {
            jclass ic = env->FindClass("java/io/InputStream");
            jmethodID rd = env->GetMethodID(ic, "read", "([BII)I");
            jbyteArray arr = env->NewByteArray(static_cast<jsize>(n - o));
            jint r = env->CallIntMethod(c.in, rd, arr, 0, static_cast<jint>(n - o));
            bool bad = jclear(env) || r <= 0;
            if (!bad) env->GetByteArrayRegion(arr, 0, r, reinterpret_cast<jbyte *>(p + o));
            env->DeleteLocalRef(arr);
            env->DeleteLocalRef(ic);
            if (bad) return false;
            o += static_cast<size_t>(r);
        }
    }
    return true;
}

std::vector<uint8_t> wsFrame(uint8_t op, const uint8_t *p, size_t n) {
    std::vector<uint8_t> f;
    f.push_back(static_cast<uint8_t>(0x80 | op));
    if (n < 126) {
        f.push_back(static_cast<uint8_t>(0x80 | n));
    } else if (n < 65536) {
        f.push_back(0x80 | 126);
        f.push_back(static_cast<uint8_t>(n >> 8));
        f.push_back(static_cast<uint8_t>(n & 0xff));
    } else {
        f.push_back(0x80 | 127);
        for (int i = 7; i >= 0; i--) f.push_back(static_cast<uint8_t>((static_cast<uint64_t>(n) >> (i * 8)) & 0xff));
    }
    uint8_t mask[4];
    randomBytes(mask, 4);
    f.insert(f.end(), mask, mask + 4);
    for (size_t i = 0; i < n; i++) f.push_back(p[i] ^ mask[i % 4]);
    return f;
}

void wsShutdown(WsConn &c) {
    if (!c.tls) {
        if (c.fd >= 0) shutdown(c.fd, SHUT_RDWR);
        return;
    }
    bool att = false;
    JNIEnv *env = wsEnv(att);
    if (env && c.sock) {
        jclass sc = env->GetObjectClass(c.sock);
        jmethodID cl = env->GetMethodID(sc, "close", "()V");
        env->CallVoidMethod(c.sock, cl);
        jclear(env);
        env->DeleteLocalRef(sc);
    }
    wsDetach(att);
}

void wsPush(uint64_t id, int kind, const std::string &payload) {
    std::lock_guard<std::mutex> g(gWsLock);
    gWsEvents.push_back({id, kind, payload});
}

void wsRun(std::shared_ptr<WsConn> c, uint64_t id, std::string url, std::map<std::string, std::string> headers) {
    bool att = false;
    JNIEnv *env = wsEnv(att);
    bool wss = url.rfind("wss://", 0) == 0;
    std::string rest = url.substr(url.find("://") + 3);
    size_t slash = rest.find('/');
    std::string hostPort = slash == std::string::npos ? rest : rest.substr(0, slash);
    std::string path = slash == std::string::npos ? "/" : rest.substr(slash);
    std::string host = hostPort;
    int port = wss ? 443 : 80;
    size_t colon = hostPort.rfind(':');
    if (colon != std::string::npos && hostPort.find(']') == std::string::npos) {
        host = hostPort.substr(0, colon);
        port = atoi(hostPort.c_str() + colon + 1);
    }
    bool opened = wss ? (env && wsTlsOpen(*c, env, host, port)) : wsPlainOpen(*c, host, port);
    bool ok = false;
    std::string failReason = "WebSocket connection failed";
    if (opened) {
        uint8_t key[16];
        randomBytes(key, 16);
        std::string req = "GET " + path + " HTTP/1.1\r\nHost: " + hostPort + "\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: " +
                          base64EncodeBytes(key, 16) + "\r\nSec-WebSocket-Version: 13\r\n";
        for (const auto &kv : headers) {
            std::string k = kv.first;
            std::transform(k.begin(), k.end(), k.begin(), [](unsigned char ch) { return static_cast<char>(tolower(ch)); });
            if (k == "host" || k == "upgrade" || k == "connection" || k.rfind("sec-websocket", 0) == 0 || k == "content-length") continue;
            req += kv.first + ": " + kv.second + "\r\n";
        }
        req += "\r\n";
        std::string head;
        {
            std::lock_guard<std::mutex> g(c->sendLock);
            ok = wsWriteRaw(*c, env, reinterpret_cast<const uint8_t *>(req.data()), req.size());
        }
        while (ok && head.size() < 16384 && (head.size() < 4 || head.compare(head.size() - 4, 4, "\r\n\r\n") != 0)) {
            uint8_t b;
            if (!wsReadExact(*c, env, &b, 1)) {
                ok = false;
                failReason = "WebSocket handshake EOF";
                break;
            }
            head.push_back(static_cast<char>(b));
        }
        if (ok && head.find(" 101") == std::string::npos) {
            ok = false;
            size_t crlf = head.find("\r\n");
            failReason = "WebSocket handshake rejected: " + (crlf == std::string::npos ? head : head.substr(0, crlf));
        }
    }
    if (!ok) {
        wsPush(id, 2, failReason);
    }
    if (ok) {
        std::vector<std::pair<std::string, bool>> pend;
        {
            std::lock_guard<std::mutex> g(c->sendLock);
            c->ready = true;
            pend.swap(c->pending);
        }
        for (const auto &m : pend) {
            auto fr = wsFrame(m.second ? 2 : 1, reinterpret_cast<const uint8_t *>(m.first.data()), m.first.size());
            wsWrite(*c, fr.data(), fr.size());
        }
        std::string msg;
        while (!c->closed.load()) {
            uint8_t h[2];
            if (!wsReadExact(*c, env, h, 2)) break;
            uint8_t op = h[0] & 0x0f;
            bool fin = (h[0] & 0x80) != 0;
            bool masked = (h[1] & 0x80) != 0;
            uint64_t len = h[1] & 0x7f;
            if (len == 126) {
                uint8_t e[2];
                if (!wsReadExact(*c, env, e, 2)) break;
                len = (uint64_t(e[0]) << 8) | e[1];
            } else if (len == 127) {
                uint8_t e[8];
                if (!wsReadExact(*c, env, e, 8)) break;
                len = 0;
                for (int i = 0; i < 8; i++) len = (len << 8) | e[i];
            }
            uint8_t mk[4] = {0, 0, 0, 0};
            if (masked && !wsReadExact(*c, env, mk, 4)) break;
            if (len > (64ULL << 20)) break;
            std::vector<uint8_t> pl(static_cast<size_t>(len));
            if (len > 0 && !wsReadExact(*c, env, pl.data(), pl.size())) break;
            if (masked) for (size_t i = 0; i < pl.size(); i++) pl[i] ^= mk[i % 4];
            if (op == 0x8) break;
            if (op == 0x9) {
                auto fr = wsFrame(0xA, pl.data(), pl.size());
                wsWrite(*c, fr.data(), fr.size());
                continue;
            }
            if (op == 0xA) continue;
            msg.append(reinterpret_cast<const char *>(pl.data()), pl.size());
            if (fin) {
                wsPush(id, 0, msg);
                msg.clear();
            }
        }
    }
    c->closed.store(true);
    if (c->tls && env) {
        if (c->sock) {
            jclass sc = env->GetObjectClass(c->sock);
            jmethodID cl = env->GetMethodID(sc, "close", "()V");
            env->CallVoidMethod(c->sock, cl);
            jclear(env);
            env->DeleteLocalRef(sc);
            env->DeleteGlobalRef(c->sock);
        }
        if (c->in) env->DeleteGlobalRef(c->in);
        if (c->out) env->DeleteGlobalRef(c->out);
        c->sock = c->in = c->out = nullptr;
    } else if (c->fd >= 0) {
        close(c->fd);
        c->fd = -1;
    }
    wsPush(id, 1, "");
    wsDetach(att);
}

int wsSignalConnectImpl(lua_State *L, bool once) {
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
    envRegisterFunction(L, connIdx, "Disconnect", [](lua_State *L2) -> int {
        if (gEnvLua.type(L2, 1) == AETHERIC_LUA_TTABLE) {
            gEnvLua.pushboolean(L2, 0);
            gEnvLua.setfield(L2, 1, "Connected");
        }
        return 0;
    });
    gEnvLua.settop(L, connIdx);
    return 1;
}

int l_ws_signal_connect(lua_State *L) {
    return wsSignalConnectImpl(L, false);
}

int l_ws_signal_once(lua_State *L) {
    return wsSignalConnectImpl(L, true);
}

void createLuaSignalObject(lua_State *L) {
    gEnvLua.createtable(L, 0, 5);
    int sigIdx = gEnvLua.gettop(L);
    gEnvLua.createtable(L, 4, 0);
    gEnvLua.setfield(L, sigIdx, "_listeners");
    envRegisterFunction(L, sigIdx, "Connect", l_ws_signal_connect);
    envRegisterFunction(L, sigIdx, "connect", l_ws_signal_connect);
    envRegisterFunction(L, sigIdx, "Once", l_ws_signal_once);
    envRegisterFunction(L, sigIdx, "once", l_ws_signal_once);
}

std::shared_ptr<WsConn> wsFind(lua_State *L) {
    if (gEnvLua.type(L, 1) != AETHERIC_LUA_TTABLE) return nullptr;
    gEnvLua.getfield(L, 1, "__ovr_ws_id");
    uint64_t id = static_cast<uint64_t>(gEnvLua.tonumberx(L, -1, nullptr));
    gEnvLua.settop(L, -2);
    std::lock_guard<std::mutex> g(gWsLock);
    auto it = gWsInstances.find(id);
    return it == gWsInstances.end() ? nullptr : it->second.conn;
}

int l_ws_send(lua_State *L) {
    auto c = wsFind(L);
    if (!c) return envRaiseError(L, "expected WebSocket object");
    size_t len = 0;
    const char *msg = gEnvLua.tolstring(L, 2, &len);
    if (!msg) return envRaiseError(L, "Send expects a string");
    bool bin = gEnvLua.toboolean(L, 3) != 0;
    if (c->closed.load()) return 0;
    {
        std::lock_guard<std::mutex> g(c->sendLock);
        if (!c->ready) {
            c->pending.emplace_back(std::string(msg, len), bin);
            return 0;
        }
    }
    auto fr = wsFrame(bin ? 2 : 1, reinterpret_cast<const uint8_t *>(msg), len);
    wsWrite(*c, fr.data(), fr.size());
    return 0;
}

int l_ws_close(lua_State *L) {
    auto c = wsFind(L);
    if (!c || c->closed.exchange(true)) return 0;
    auto fr = wsFrame(0x8, nullptr, 0);
    wsWrite(*c, fr.data(), fr.size());
    wsShutdown(*c);
    return 0;
}

static bool equalsIgnoreCaseStr(const std::string &a, const std::string &b) {
    if (a.size() != b.size()) return false;
    for (size_t i = 0; i < a.size(); i++) {
        if (tolower(static_cast<unsigned char>(a[i])) != tolower(static_cast<unsigned char>(b[i]))) return false;
    }
    return true;
}

static void setHeaderCaseInsensitive(std::map<std::string, std::string> &headers, const std::string &key, const std::string &value) {
    if (key.empty()) return;
    for (auto it = headers.begin(); it != headers.end();) {
        if (equalsIgnoreCaseStr(it->first, key) && it->first != key) {
            it = headers.erase(it);
        } else {
            ++it;
        }
    }
    headers[key] = value;
}

static std::string findHeaderCaseInsensitive(const std::map<std::string, std::string> &headers, const std::string &key) {
    for (const auto &kv : headers) {
        if (equalsIgnoreCaseStr(kv.first, key)) return kv.second;
    }
    return "";
}

static void mergeHeadersTable(lua_State *L, int tblIdx, std::map<std::string, std::string> &headers) {
    if (gEnvLua.type(L, tblIdx) != AETHERIC_LUA_TTABLE) return;
    gEnvLua.pushnil(L);
    while (gEnvLua.next(L, tblIdx) != 0) {
        if (gEnvLua.type(L, -2) == AETHERIC_LUA_TSTRING && gEnvLua.type(L, -1) == AETHERIC_LUA_TSTRING) {
            size_t kl = 0, vl = 0;
            const char *k = gEnvLua.tolstring(L, -2, &kl);
            const char *v = gEnvLua.tolstring(L, -1, &vl);
            if (k && v) setHeaderCaseInsensitive(headers, std::string(k, kl), std::string(v, vl));
        }
        gEnvLua.settop(L, -2);
    }
}

static std::map<std::string, std::string> buildSessionHttpHeaders(lua_State *L, const std::string &url);

int l_websocket_connect(lua_State *L) {
    size_t len = 0;
    const char *u = gEnvLua.tolstring(L, 1, &len);
    if (!u) return envRaiseError(L, "WebSocket.connect expects a url string");
    std::string url(u, len);
    if (url.rfind("ws://", 0) != 0 && url.rfind("wss://", 0) != 0) {
        return envRaiseError(L, "WebSocket url must start with ws:// or wss://");
    }
    std::map<std::string, std::string> hdr = buildSessionHttpHeaders(L, url);
    if (gEnvLua.gettop(L) >= 2 && gEnvLua.type(L, 2) == AETHERIC_LUA_TTABLE) {
        mergeHeadersTable(L, 2, hdr);
    }
    uint64_t id;
    auto conn = std::make_shared<WsConn>();
    {
        std::lock_guard<std::mutex> g(gWsLock);
        id = gNextWsId++;
    }
    gEnvLua.createtable(L, 0, 8);
    int wsTbl = gEnvLua.gettop(L);
    gEnvLua.pushnumber(L, static_cast<double>(id));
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
    {
        std::lock_guard<std::mutex> g(gWsLock);
        WsInstanceState st;
        st.conn = conn;
        st.msgSignalRef = msgRef;
        st.closeSignalRef = closeRef;
        st.errorSignalRef = errRef;
        gWsInstances[id] = st;
    }
    std::thread(wsRun, conn, id, url, hdr).detach();
    gEnvLua.settop(L, wsTbl);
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
        headers["User-Agent"] = "Aetheric/3.00";
        headers["Aetheric-Fingerprint"] = envPersistentHWID();
    }
    return headers;
}

struct HttpJob {
    std::string url;
    std::string method;
    std::string body;
    std::map<std::string, std::string> headers;
    int kind = 0;
};

struct PendingHttp {
    bool done = false;
    HttpJob job;
    AethericHTTPResponse resp;
    std::chrono::steady_clock::time_point t0;
};

std::mutex gHttpLock;
std::unordered_map<int, PendingHttp> gHttpPending;
int gHttpNextId = 1;
int gHttpWaitRef = 0;

void getTableFieldAny(lua_State *L, int tblIdx, const char *k1, const char *k2) {
    gEnvLua.getfield(L, tblIdx, k1);
    if (gEnvLua.type(L, -1) == AETHERIC_LUA_TNIL && k2) {
        gEnvLua.settop(L, -2);
        gEnvLua.getfield(L, tblIdx, k2);
    }
}

std::string upperMethodStr(std::string m) {
    for (char &c : m) {
        if (c >= 'a' && c <= 'z') c = static_cast<char>(c - 'a' + 'A');
    }
    return m.empty() ? "GET" : m;
}

bool parseRequestJobAt(lua_State *L, int tblIdx, HttpJob &j) {
    j.kind = 0;
    if (gEnvLua.type(L, tblIdx) != AETHERIC_LUA_TTABLE) {
        envRaiseError(L, "request expects options table");
        return false;
    }
    getTableFieldAny(L, tblIdx, "Url", "url");
    size_t ulen = 0;
    const char *u = (gEnvLua.type(L, -1) == AETHERIC_LUA_TSTRING) ? gEnvLua.tolstring(L, -1, &ulen) : nullptr;
    if (!u) {
        gEnvLua.settop(L, -2);
        envRaiseError(L, "request missing Url");
        return false;
    }
    j.url.assign(u, ulen);
    gEnvLua.settop(L, -2);

    j.method = "GET";
    getTableFieldAny(L, tblIdx, "Method", "method");
    if (gEnvLua.type(L, -1) == AETHERIC_LUA_TSTRING) {
        size_t mlen = 0;
        const char *m = gEnvLua.tolstring(L, -1, &mlen);
        if (m && mlen > 0) j.method = upperMethodStr(std::string(m, mlen));
    }
    gEnvLua.settop(L, -2);

    j.headers = buildSessionHttpHeaders(L, j.url);
    getTableFieldAny(L, tblIdx, "Headers", "headers");
    if (gEnvLua.type(L, -1) == AETHERIC_LUA_TTABLE) {
        mergeHeadersTable(L, gEnvLua.gettop(L), j.headers);
    }
    gEnvLua.settop(L, -2);

    getTableFieldAny(L, tblIdx, "Cookies", "cookies");
    if (gEnvLua.type(L, -1) == AETHERIC_LUA_TTABLE) {
        int cIdx = gEnvLua.gettop(L);
        std::string joined;
        gEnvLua.pushnil(L);
        while (gEnvLua.next(L, cIdx) != 0) {
            if (gEnvLua.type(L, -2) == AETHERIC_LUA_TSTRING && gEnvLua.type(L, -1) == AETHERIC_LUA_TSTRING) {
                size_t kl = 0, vl = 0;
                const char *k = gEnvLua.tolstring(L, -2, &kl);
                const char *v = gEnvLua.tolstring(L, -1, &vl);
                if (k && v) {
                    if (!joined.empty()) joined += "; ";
                    joined += std::string(k, kl) + "=" + std::string(v, vl);
                }
            }
            gEnvLua.settop(L, -2);
        }
        if (!joined.empty()) {
            std::string existing = findHeaderCaseInsensitive(j.headers, "Cookie");
            setHeaderCaseInsensitive(j.headers, "Cookie", existing.empty() ? joined : (existing + "; " + joined));
        }
    }
    gEnvLua.settop(L, -2);

    getTableFieldAny(L, tblIdx, "Body", "body");
    if (gEnvLua.type(L, -1) == AETHERIC_LUA_TSTRING) {
        size_t blen = 0;
        const char *b = gEnvLua.tolstring(L, -1, &blen);
        if (b) j.body.assign(b, blen);
    }
    gEnvLua.settop(L, -2);
    return true;
}

bool parseRequestJob(lua_State *L, HttpJob &j) {
    return parseRequestJobAt(L, 1, j);
}

std::string resolveHttpContentType(lua_State *L, int idx) {
    int t = gEnvLua.type(L, idx);
    if (t == AETHERIC_LUA_TSTRING) {
        size_t len = 0;
        const char *s = gEnvLua.tolstring(L, idx, &len);
        if (s && len > 0) return std::string(s, len);
    } else if (t == AETHERIC_LUA_TUSERDATA) {
        int saved = gEnvLua.gettop(L);
        gEnvLua.getfield(L, idx, "Name");
        std::string name;
        if (gEnvLua.type(L, -1) == AETHERIC_LUA_TSTRING) {
            const char *ns = gEnvLua.tolstring(L, -1, nullptr);
            if (ns) name = ns;
        }
        gEnvLua.settop(L, saved);
        if (name == "ApplicationUrlEncoded") return "application/x-www-form-urlencoded";
        if (name == "TextPlain") return "text/plain";
        if (name == "TextXml") return "text/xml";
        if (name == "ApplicationXml") return "application/xml";
    }
    return "application/json";
}

bool parseGetJob(lua_State *L, HttpJob &j) {
    int urlIdx = (gEnvLua.type(L, 1) == AETHERIC_LUA_TSTRING) ? 1 : 2;
    size_t ulen = 0;
    const char *u = (gEnvLua.type(L, urlIdx) == AETHERIC_LUA_TSTRING) ? gEnvLua.tolstring(L, urlIdx, &ulen) : nullptr;
    if (!u) {
        envRaiseError(L, "httpget expects url");
        return false;
    }
    j.kind = 1;
    j.url.assign(u, ulen);
    j.method = "GET";
    j.headers = buildSessionHttpHeaders(L, j.url);
    return true;
}

bool parsePostJob(lua_State *L, HttpJob &j) {
    int urlIdx = (gEnvLua.type(L, 1) == AETHERIC_LUA_TSTRING) ? 1 : 2;
    size_t ulen = 0, blen = 0;
    const char *u = (gEnvLua.type(L, urlIdx) == AETHERIC_LUA_TSTRING) ? gEnvLua.tolstring(L, urlIdx, &ulen) : nullptr;
    const char *b = (gEnvLua.type(L, urlIdx + 1) == AETHERIC_LUA_TSTRING) ? gEnvLua.tolstring(L, urlIdx + 1, &blen) : nullptr;
    if (!u) {
        envRaiseError(L, "httppost expects url");
        return false;
    }
    j.kind = 2;
    j.url.assign(u, ulen);
    j.method = "POST";
    j.headers = buildSessionHttpHeaders(L, j.url);
    setHeaderCaseInsensitive(j.headers, "Content-Type", resolveHttpContentType(L, urlIdx + 2));
    if (b) j.body.assign(b, blen);
    return true;
}

void pushRequestResult(lua_State *L, const AethericHTTPResponse &resp) {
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
}

const char *httpFailMsg(const HttpJob &j) {
    return j.kind == 2 ? "HTTP POST failed" : "HTTP request failed";
}

static std::string extractHttpHost(const std::string &url) {
    size_t hs = url.find("://");
    std::string dh = url.substr(hs == std::string::npos ? 0 : hs + 3);
    size_t slash = dh.find('/');
    return slash == std::string::npos ? dh : dh.substr(0, slash);
}

int l_http_poll(lua_State *L) {
    int ok = 0;
    int id = gEnvLua.tointegerx(L, 1, &ok);
    int state = 0;
    HttpJob j;
    AethericHTTPResponse resp;
    std::chrono::steady_clock::time_point t0;
    {
        std::lock_guard<std::mutex> lock(gHttpLock);
        auto it = gHttpPending.find(id);
        if (it == gHttpPending.end()) {
            state = 0;
        } else if (!it->second.done) {
            state = 1;
        } else {
            state = 2;
            j = std::move(it->second.job);
            resp = std::move(it->second.resp);
            t0 = it->second.t0;
            gHttpPending.erase(it);
        }
    }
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
        int ms = static_cast<int>(std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now() - t0).count());
        ModMenuManager::appendLog("Debug: http< " + j.method + " " + extractHttpHost(j.url) + " ok=" + std::to_string((int)resp.success) +
                                  " code=" + std::to_string((int)resp.statusCode) + " len=" + std::to_string(resp.body.size()) + " ms=" + std::to_string(ms));
    }
    if (j.kind == 0) {
        gEnvLua.pushinteger(L, 1);
        pushRequestResult(L, resp);
        return 2;
    }
    if (!resp.success) {
        envClearNamecallHttpYield(L);
        gEnvLua.pushinteger(L, 2);
        gEnvLua.pushstring(L, httpFailMsg(j));
        return 2;
    }
    gEnvLua.pushinteger(L, 1);
    gEnvLua.pushlstring(L, resp.body.data(), resp.body.size());
    return 2;
}

void prepareHttpWait(lua_State *L) {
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

int startHttpJob(const HttpJob &j) {
    int id;
    {
        std::lock_guard<std::mutex> lock(gHttpLock);
        if (gHttpPending.size() > 512) {
            for (auto it = gHttpPending.begin(); it != gHttpPending.end();) {
                it = it->second.done ? gHttpPending.erase(it) : std::next(it);
            }
        }
        id = gHttpNextId++;
        gHttpPending[id].job = j;
        gHttpPending[id].t0 = std::chrono::steady_clock::now();
    }
    std::thread([id, j]() {
        AethericHTTPResponse r = AethericNetworking::performRequest(j.url, j.method, j.headers, j.body);
        std::lock_guard<std::mutex> lock(gHttpLock);
        auto it = gHttpPending.find(id);
        if (it != gHttpPending.end()) {
            it->second.resp = std::move(r);
            it->second.done = true;
        }
    }).detach();
    return id;
}

int runHttpJob(lua_State *L, const HttpJob &j) {
    if (!gHttpForceSync && envCanYield(L)) {
        if (gHttpWaitRef == 0) prepareHttpWait(L);
        if (gHttpWaitRef != 0) {
            int id = startHttpJob(j);
            gEnvLua.settop(L, 0);
            gEnvLua.getref(L, gHttpWaitRef);
            gEnvLua.pushinteger(L, id);
            void *fn = gEnvLua.toobject(L, 1);
            gEnvLua.luaD_call(L, fn, AETHERIC_LUA_MULTRET, 1);
            const auto *off = gEnvLua.offsets;
            uint8_t st = *reinterpret_cast<uint8_t *>(reinterpret_cast<uint8_t *>(L) + off->luaStateStatus);
            if (st == AETHERIC_LUA_YIELD || st == AETHERIC_LUA_BREAK || st == AETHERIC_LUA_BREAK_ALT) return -1;
            return gEnvLua.gettop(L);
        }
    }
    size_t hs = j.url.find("://");
    std::string dh = j.url.substr(hs == std::string::npos ? 0 : hs + 3);
    dh = dh.substr(0, dh.find('/'));
    ModMenuManager::appendLog("Debug: http> " + j.method + " " + dh);
    auto t0 = std::chrono::steady_clock::now();
    AethericHTTPResponse resp = AethericNetworking::performRequest(j.url, j.method, j.headers, j.body);
    ModMenuManager::appendLog("Debug: http< " + dh + " ok=" + std::to_string((int)resp.success) + " code=" + std::to_string((int)resp.statusCode) + " ms=" + std::to_string((int)std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now() - t0).count()));
    if (j.kind == 0) {
        pushRequestResult(L, resp);
        return 1;
    }
    if (!resp.success) return envRaiseError(L, httpFailMsg(j));
    gEnvLua.pushlstring(L, resp.body.data(), resp.body.size());
    return 1;
}

int l_request(lua_State *L) {
    HttpJob j;
    if (!parseRequestJob(L, j)) return 0;
    return runHttpJob(L, j);
}

int l_identifyexecutor(lua_State *L) {
    gEnvLua.pushstring(L, "Aetheric");
    gEnvLua.pushstring(L, "3.00");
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

const char *const kB64EncAliases[] = {"base64encode", "base64_encode", "crypt.base64encode", "crypt.base64.encode", "crypt.base64_encode", "base64.encode"};
const char *const kB64DecAliases[] = {"base64decode", "base64_decode", "crypt.base64decode", "crypt.base64.decode", "crypt.base64_decode", "base64.decode"};
const char *const kLz4CompAliases[] = {"lz4compress", "crypt.lz4compress"};
const char *const kLz4DecompAliases[] = {"lz4decompress", "crypt.lz4decompress"};
const char *const kRequestAliases[] = {"request", "http_request", "http.request", "syn.request"};
const char *const kHttpGetAliases[] = {"httpget", "http_get", "http.get", "HttpGet", "HttpGetAsync"};
const char *const kHttpPostAliases[] = {"httppost", "http_post", "http.post", "HttpPost", "HttpPostAsync"};
const char *const kWsConnectAliases[] = {"WebSocket.connect", "websocket.connect", "syn.websocket.connect"};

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
    ModMenuManager::appendLog(std::string("Debug: ") + tag + " r=" + std::to_string(r) + " top=" + std::to_string(n) + " type=" + std::to_string(t) + " len=" + std::to_string(l));
}

int envHttpGetImpl(lua_State *L) {
    HttpJob j;
    if (!parseGetJob(L, j)) return 0;
    int r = runHttpJob(L, j);
    envDbg(L, "httpget", r);
    return r;
}

int envHttpPostImpl(lua_State *L) {
    HttpJob j;
    if (!parsePostJob(L, j)) return 0;
    return runHttpJob(L, j);
}

int envHttpServiceGetImpl(lua_State *L) {
    if (gEnvLua.type(L, 2) != AETHERIC_LUA_TSTRING) {
        return envRaiseError(L, "HttpService:GetAsync expects a url string");
    }
    size_t ulen = 0;
    const char *u = gEnvLua.tolstring(L, 2, &ulen);
    HttpJob j;
    j.kind = 1;
    j.url.assign(u, ulen);
    j.method = "GET";
    j.headers = buildSessionHttpHeaders(L, j.url);
    if (gEnvLua.gettop(L) >= 4 && gEnvLua.type(L, 4) == AETHERIC_LUA_TTABLE) {
        mergeHeadersTable(L, 4, j.headers);
    }
    return runHttpJob(L, j);
}

int envHttpServicePostImpl(lua_State *L) {
    if (gEnvLua.type(L, 2) != AETHERIC_LUA_TSTRING) {
        return envRaiseError(L, "HttpService:PostAsync expects a url string");
    }
    size_t ulen = 0, blen = 0;
    const char *u = gEnvLua.tolstring(L, 2, &ulen);
    const char *b = (gEnvLua.type(L, 3) == AETHERIC_LUA_TSTRING) ? gEnvLua.tolstring(L, 3, &blen) : nullptr;
    HttpJob j;
    j.kind = 2;
    j.url.assign(u, ulen);
    j.method = "POST";
    j.headers = buildSessionHttpHeaders(L, j.url);
    setHeaderCaseInsensitive(j.headers, "Content-Type", resolveHttpContentType(L, 4));
    if (b) j.body.assign(b, blen);
    if (gEnvLua.gettop(L) >= 6 && gEnvLua.type(L, 6) == AETHERIC_LUA_TTABLE) {
        mergeHeadersTable(L, 6, j.headers);
    }
    return runHttpJob(L, j);
}

int envHttpServiceRequestImpl(lua_State *L) {
    HttpJob j;
    if (!parseRequestJobAt(L, 2, j)) return 0;
    return runHttpJob(L, j);
}

void envRegisterCryptAndCodecLibs(lua_State *L, int envIdx) {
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
    envEnsureSubtable(L, envIdx, "Regex");
    int rxTbl = gEnvLua.gettop(L);
    envRegisterFunction(L, rxTbl, "Escape", l_regex_escape);
    envRegisterFunction(L, rxTbl, "new", l_regex_new);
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
    envRegisterFunction(L, envIdx, "loadfile", l_loadfile, envCompileCont);
    envRegisterFunction(L, envIdx, "dofile", l_dofile);
    envRegisterFunction(L, envIdx, "getcustomasset", l_getcustomasset);
    envRegisterFunction(L, envIdx, "getsynasset", l_getcustomasset);
    envRegisterFunction(L, envIdx, "identifyexecutor", l_identifyexecutor);
    envRegisterFunction(L, envIdx, "getexecutorname", l_getexecutorname);
    envRegisterFunction(L, envIdx, "gethwid", l_gethwid);
    envRegisterAliases(L, kRequestAliases, sizeof(kRequestAliases) / sizeof(kRequestAliases[0]), l_request, envHttpCont);
    envRegisterAliases(L, kHttpGetAliases, sizeof(kHttpGetAliases) / sizeof(kHttpGetAliases[0]), envHttpGetImpl, envHttpCont);
    envRegisterAliases(L, kHttpPostAliases, sizeof(kHttpPostAliases) / sizeof(kHttpPostAliases[0]), envHttpPostImpl, envHttpCont);
    envRegisterAliases(L, kWsConnectAliases, sizeof(kWsConnectAliases) / sizeof(kWsConnectAliases[0]), l_websocket_connect);
    gEnvLua.settop(L, envIdx);
}

void envInstallEngineHooks(void) {
}

void envPumpWebSocketQueue(lua_State *L) {
    std::vector<WsQueuedEvent> events;
    {
        std::lock_guard<std::mutex> g(gWsLock);
        if (gWsEvents.empty()) return;
        events.swap(gWsEvents);
    }
    int savedTop = gEnvLua.gettop(L);
    for (const auto &ev : events) {
        int sigRef = 0;
        {
            std::lock_guard<std::mutex> g(gWsLock);
            auto it = gWsInstances.find(ev.wsId);
            if (it != gWsInstances.end()) {
                sigRef = (ev.kind == 1) ? it->second.closeSignalRef : (ev.kind == 2 ? it->second.errorSignalRef : it->second.msgSignalRef);
            }
        }
        if (sigRef == 0) continue;
        gEnvLua.getref(L, sigRef);
        if (gEnvLua.type(L, -1) != AETHERIC_LUA_TTABLE) {
            gEnvLua.settop(L, savedTop);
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
                    bool on = gEnvLua.toboolean(L, -1) != 0;
                    gEnvLua.settop(L, -2);
                    if (on) {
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
    {
        std::lock_guard<std::mutex> lock(gHttpLock);
        gHttpPending.clear();
    }
    gHttpWaitRef = 0;
    {
        std::lock_guard<std::mutex> lock(gAssetLock);
        gCustomAssetMap.clear();
    }
    std::vector<std::shared_ptr<WsConn>> conns;
    {
        std::lock_guard<std::mutex> g(gWsLock);
        for (auto &kv : gWsInstances) conns.push_back(kv.second.conn);
        gWsInstances.clear();
        gWsEvents.clear();
    }
    for (auto &c : conns) {
        if (!c->closed.exchange(true)) wsShutdown(*c);
    }
}
