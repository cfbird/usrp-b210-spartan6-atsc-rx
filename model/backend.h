// Integer-only reference model of the ATSC back end (maps 1:1 to RTL).
// Conventions follow gr-dtv 3.10.12 so each stage can be compared bit-exactly.
#pragma once
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <vector>

constexpr int SEG = 832, DATA_SYMS = 828, RS_N = 207, RS_K = 187, NENC = 12;
constexpr int SOFT_FRAC = 5;                     // soft symbol = Q4.5 (10-bit signed)
struct PlInfo { uint16_t flags; int16_t segno; }; // same layout as gr::dtv::plinfo

inline int16_t to_soft(float x) {
    long v = __builtin_lroundf(x * (1 << SOFT_FRAC));
    return v > 511 ? 511 : v < -512 ? -512 : v;
}

// ---- 4-state trellis decoder with register-exchange traceback (depth 32) ----
struct Trellis {
    int32_t pm[4] = {0, 0, 0, 0};
    uint64_t tb[4] = {0, 0, 0, 0};
    int post = 0;
    uint8_t step(int soft) {
        static const int sent[4][4] = {{0,2,4,6},{0,2,4,6},{1,3,5,7},{1,3,5,7}};
        static const int prev[4][4] = {{0,2,0,2},{2,0,2,0},{1,3,1,3},{3,1,3,1}};
        int d[8];
        for (int i = 0; i < 8; i++) d[i] = std::abs(soft - ((2 * i - 7) * (1 << SOFT_FRAC)));
        int32_t npm[4]; uint64_t ntb[4]; int best = 0; int32_t bm = INT32_MAX;
        for (int s = 0; s < 4; s++) {
            int sym = 0; int32_t m = d[sent[s][0]] + pm[prev[s][0]];
            for (int k = 1; k < 4; k++) {
                int32_t c = d[sent[s][k]] + pm[prev[s][k]];
                if (c < m) { m = c; sym = k; }
            }
            npm[s] = m; ntb[s] = (uint64_t(sym) << 62) | (tb[prev[s][sym]] >> 2);
            if (m <= bm) { bm = m; best = s; }
        }
        for (int s = 0; s < 4; s++) { pm[s] = npm[s] - bm; tb[s] = ntb[s]; } // normalise
        int y2 = (tb[best] >> 1) & 1, x2 = y2 ^ post;
        post = y2;
        return (x2 << 1) | (tb[best] & 1);
    }
};

// ---- 12-way trellis de-multiplex ----
// Encoder for data symbol n (0..827) of segment s within a 12-segment block is
// (n + 4*s) mod 12; bytes are filled MSB dibit first.  `map` (built in the test
// from that rule) is checked against gr-dtv's generated tables.
struct TrellisMux {
    static constexpr int BLK = NENC * DATA_SYMS;   // dibits per 12 segments
    Trellis dec[NENC];
    struct Fifo { std::vector<uint8_t> m = std::vector<uint8_t>(DATA_SYMS - 31, 0); size_t p = 0;
        uint8_t stuff(uint8_t x) { uint8_t r = m[p]; m[p] = x; if (++p == m.size()) p = 0; return r; } } fifo[NENC];
    // soft: 12 segments of 832; out: 12 * 207 bytes (previous block, as gr-dtv)
    void block(const int16_t* soft, uint8_t* out, const unsigned (*syms)[DATA_SYMS],
               const unsigned (*dibits)[DATA_SYMS]) {
        memset(out, 0, NENC * RS_N);
        for (int e = 0; e < NENC; e++)
            for (int k = 0; k < DATA_SYMS; k++) {
                uint8_t v = fifo[e].stuff(dec[e].step(soft[syms[e][k]]));
                unsigned w = dibits[e][k];
                out[w >> 3] |= v << (w & 7);
            }
    }
};

// ---- 52-branch byte deinterleaver (M=4) plus 156-byte alignment delay ----
struct Deint {
    struct Fifo { std::vector<uint8_t> m; size_t p = 0;
        uint8_t stuff(uint8_t x) { if (m.empty()) return x; uint8_t r = m[p]; m[p] = x; if (++p == m.size()) p = 0; return r; } };
    Fifo br[52], align; int com = 0;
    Deint() { for (int i = 0; i < 52; i++) br[i].m.assign((51 - i) * 4, 0); align.m.assign(156, 0); }
    void seg(const uint8_t* in, uint8_t* out, bool first) {
        if (first) com = 0;
        for (int i = 0; i < RS_N; i++) {
            uint8_t v = br[com].stuff(in[i]); com = com == 51 ? 0 : com + 1;
            out[i] = align.stuff(v);
        }
    }
};

// ---- RS(207,187,t=10), GF(256) poly 0x11d, fcr=0, prim=alpha ----
struct RS {
    uint8_t ex[512], lg[256];
    RS() { int x = 1; for (int i = 0; i < 255; i++) { ex[i] = ex[i + 255] = x; lg[x] = i; x <<= 1; if (x & 256) x ^= 0x11d; } }
    uint8_t mul(uint8_t a, uint8_t b) const { return a && b ? ex[lg[a] + lg[b]] : 0; }
    uint8_t div(uint8_t a, uint8_t b) const { return a ? ex[lg[a] + 255 - lg[b]] : 0; }
    // corrects cw[207] in place; returns corrected count or -1 (uncorrectable)
    int decode(uint8_t* cw) const {
        uint8_t S[20], any = 0;
        for (int i = 0; i < 20; i++) { uint8_t s = 0; for (int j = 0; j < RS_N; j++) s = mul(s, ex[i]) ^ cw[j]; S[i] = s; any |= s; }
        if (!any) return 0;
        uint8_t C[21] = {1}, B[21] = {1}, b = 1; int L = 0, m = 1;           // Berlekamp-Massey
        for (int n = 0; n < 20; n++) {
            uint8_t d = S[n]; for (int i = 1; i <= L; i++) d ^= mul(C[i], S[n - i]);
            if (!d) { m++; continue; }
            uint8_t T[21]; memcpy(T, C, 21); uint8_t f = div(d, b);
            for (int i = 0; i + m < 21; i++) C[i + m] ^= mul(f, B[i]);
            if (2 * L <= n) { L = n + 1 - L; memcpy(B, T, 21); b = d; m = 1; } else m++;
        }
        if (L > 10) return -1;
        uint8_t W[20] = {0};                                                // omega = S*C mod x^20
        for (int i = 0; i < 20; i++) for (int j = 0; j <= L && j <= i; j++) W[i] ^= mul(S[i - j], C[j]);
        int pos[10]; uint8_t val[10]; int found = 0;
        for (int j = 0; j < RS_N; j++) {                                    // Chien + Forney
            int p = RS_N - 1 - j, inv = (255 - p) % 255;
            uint8_t v = 0; for (int i = 0; i <= L; i++) v ^= mul(C[i], ex[(inv * i) % 255]);
            if (v) continue;
            uint8_t num = 0, den = 0;
            for (int i = 0; i < 20; i++) num ^= mul(W[i], ex[(inv * i) % 255]);
            for (int i = 1; i <= L; i += 2) den ^= mul(C[i], ex[(inv * (i - 1)) % 255]);
            if (!den || found == 10) return -1;
            pos[found] = j; val[found++] = mul(ex[p], div(num, den));
        }
        if (found != L) return -1;
        for (int i = 0; i < found; i++) cw[pos[i]] ^= val[i];
        return found;
    }
};

// ---- derandomizer + TS packetiser ----
struct Derand {
    unsigned st = 0x018f;
    void pkt(const uint8_t* in, uint8_t* out, bool first, bool err) {
        static const unsigned tap[8] = {0x8000,0x2000,0x1000,0x200,0x20,0x10,0x8,0x4};
        if (first) st = 0x018f;
        out[0] = 0x47;
        for (int i = 0; i < RS_K; i++) {
            uint8_t o = 0; for (int b = 0; b < 8; b++) if (st & tap[b]) o |= 1 << b;
            out[i + 1] = in[i] ^ o;
            st = (st & 1) ? (((st ^ 0xa638) >> 1) | 0x8000) : (st >> 1);
        }
        out[1] = err ? out[1] | 0x80 : out[1] & 0x7f;
    }
};
