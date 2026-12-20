// Integer reference model of the ATSC front end at 2 samples/symbol.
#pragma once
#include <cstdint>
#include <cmath>
#include <vector>
#include <functional>
#include <cstdlib>
#include <cstring>
#include <algorithm>
#include "backend.h"

static inline int32_t sat(int64_t v, int bits) {
    int64_t m = (int64_t(1) << (bits - 1)) - 1;
    return v > m ? m : v < -m - 1 ? -m - 1 : v;
}
static inline int32_t rnd(int64_t v, int s) { return int32_t((v + (int64_t(1) << (s - 1))) >> s); }

// Complex matched / channel filter: real symmetric RRC, 18-bit taps, same on I and Q.
struct Rrc {
    static constexpr int N = 65;             // 65 taps measured equal to 129
    int32_t h[N]; int16_t di[N] = {0}, dq[N] = {0}; int p = 0;
    Rrc() {
        const double a = 0.1152, T = 4.0; double f[N], sum = 0;   // half-symbol-rate RRC: T = 4 samples
        for (int i = 0; i < N; i++) {
            double t = (i - N / 2) / T, v;
            if (i == N / 2) v = 1 - a + 4 * a / M_PI;
            else if (std::fabs(std::fabs(4 * a * t) - 1) < 1e-9)
                v = a / std::sqrt(2.0) * ((1 + 2 / M_PI) * std::sin(M_PI / (4 * a)) + (1 - 2 / M_PI) * std::cos(M_PI / (4 * a)));
            else v = (std::sin(M_PI * t * (1 - a)) + 4 * a * t * std::cos(M_PI * t * (1 + a))) / (M_PI * t * (1 - std::pow(4 * a * t, 2)));
            v *= 0.54 - 0.46 * std::cos(2 * M_PI * i / (N - 1)); f[i] = v; sum += v;
        }
        for (int i = 0; i < N; i++) h[i] = lround(f[i] / sum * 131071);
    }
    void step(int16_t i, int16_t q, int32_t& oi, int32_t& oq) {
        di[p] = i; dq[p] = q; p = (p + 1) % N;
        int64_t ai = 0, aq = 0;
        for (int k = 0, j = p; k < N; k++) { ai += int64_t(h[k]) * di[j]; aq += int64_t(h[k]) * dq[j]; j = j == N - 1 ? 0 : j + 1; }
        oi = sat(rnd(ai, 15), 18); oq = sat(rnd(aq, 15), 18);          // 2 extra fraction bits
    }
};

// atan2 by 14-step CORDIC (vectoring), result in turns * 2^16.  Exactly what the RTL does.
static inline int32_t cordic_atan2(int64_t yy, int64_t xx) {
    static const int32_t A[14] = {524288, 309505, 163534, 83012, 41667, 20854, 10430, 5215, 2608, 1304, 652, 326, 163, 81}; // turns*2^22
    int64_t m = std::llabs(xx) > std::llabs(yy) ? std::llabs(xx) : std::llabs(yy);
    int sh = 0; while (m >= (int64_t(1) << 20)) { m >>= 1; sh++; }          // normalise to 21 bits
    while (m && m < (int64_t(1) << 19)) { m <<= 1; sh--; }
    int32_t x = int32_t(sh >= 0 ? xx >> sh : xx * (int64_t(1) << -sh)), y = int32_t(sh >= 0 ? yy >> sh : yy * (int64_t(1) << -sh));
    int32_t z = 0;
    if (x < 0) { z = y >= 0 ? (1 << 21) : -(1 << 21); x = -x; y = -y; }
    for (int i = 0; i < 14; i++) {
        int32_t dx = x >> i, dy = y >> i;
        if (y >= 0) { x += dy; y -= dx; z += A[i]; } else { x -= dy; y += dx; z -= A[i]; }
    }
    return (z + 32) >> 6;
}

// Carrier loop on the pilot.  Output is the real (I) arm only.
struct Fpll {
    int16_t sintab[4096]; uint32_t ph = 0, ftw = 0x20000000u;         // +fsym/4 at fs = 2*fsym
    int64_t pi = 0, pq = 0, pacc = 0, qacc = 0; int32_t err = 0; bool narrow = false; int32_t dly[8] = {0}; int dp = 0;
    Fpll() { for (int i = 0; i < 4096; i++) sintab[i] = lround(32767 * std::sin(2 * M_PI * i / 4096.0)); }
    int32_t step(int32_t i, int32_t q) {
        int32_t s = sintab[ph >> 20], c = sintab[((ph >> 20) + 1024) & 4095];
        int32_t mi = sat(rnd(int64_t(i) * c - int64_t(q) * s, 15), 18);
        int32_t mq = sat(rnd(int64_t(i) * s + int64_t(q) * c, 15), 18);
        // gear shift: wide for acquisition, narrow once field sync is seen (less data noise on the carrier)
        const int ps = narrow ? 9 : 7;
        pacc += (int64_t(mi) * (1 << (12 - ps))) - (pacc >> ps); qacc += (int64_t(mq) * (1 << (12 - ps))) - (qacc >> ps);
        pi = pacc >> 5; pq = qacc >> 5;                               // gain 2^7, as before
        // phase error in turns*2^16 (CORDIC in RTL), clamped to +/- quarter turn
        // CORDIC + pipeline latency: the loop applies the error measured 8 samples ago
        const int32_t now = cordic_atan2(pq, pi);
        err = dly[dp]; dly[dp] = now; dp = (dp + 1) & 7;
        err = err > 16384 ? 16384 : err < -16384 ? -16384 : err;
        ftw -= narrow ? err >> 6 : err >> 2;            // integral
        int32_t off = int32_t(ftw - 0x20000000u);                     // clamp to +/-100 kHz
        const int32_t LIM = 19954000;
        if (off > LIM) ftw = 0x20000000u + LIM; else if (off < -LIM) ftw = 0x20000000u - LIM;
        ph += ftw - (uint32_t)(err * (1 << (narrow ? 6 : 8)));  // proportional
        return mi;
    }
};

struct DcAgc {                       // remove pilot DC, scale so mean |y| = 4.0 (Q.7)
    int64_t dc = 0; int64_t gain = int64_t(1) << 20, pend = 0;   // Q.16
    int32_t step(int32_t x) {
        dc += x - (dc >> 12);
        int32_t y = sat(x - int32_t(dc >> 12), 18);
        int32_t o = sat(rnd(int64_t(y) * gain, 16), 13);              // Q5.7
        const int64_t nd = ((4 << 7) - std::abs(o)) * (gain >> 16 ? gain >> 16 : 1) >> 6;
        gain += pend; pend = nd;        // one sample late: gives the RTL multiplier a full pipeline
        if (gain < 256) gain = 256; if (gain > (int64_t(1) << 30)) gain = int64_t(1) << 30;
        return o;
    }
};

// Cubic (Farrow) interpolator + segment-sync timing loop.  2 sps in, 832-symbol segments out.
struct Sync {
    int32_t x[4] = {0}; uint32_t mu = 0; int skip = 1; int64_t integ = 0; int32_t adj = 0;
    int32_t mem[SEG] = {0}, data[SEG] = {0}; int8_t corr[SEG]; int counter = 0, symidx = 0, sr = 0; bool locked = false;
    std::function<void(const int32_t*)> emit;
    int32_t adjq[4] = {0}; int qp = 0;
    int unlocked = 0, step = 0;            // acquisition sweep over nominal sample-clock offset
    static constexpr int PPM30 = 257700;   // 30 ppm of 2 samples/symbol, in 2^-32 sample units
    Sync() { memset(corr, -16, sizeof(corr)); }
    void sample(int32_t in) {
        x[0] = x[1]; x[1] = x[2]; x[2] = x[3]; x[3] = in;
        if (--skip > 0) return;
        int32_t m = mu >> 17;                                          // Catmull-Rom between x[1], x[2]
        int32_t c3 = (3 * (x[1] - x[2]) + x[3] - x[0]);
        int32_t c2 = (2 * x[0] - 5 * x[1] + 4 * x[2] - x[3]);
        int32_t c1 = x[2] - x[0];
        int32_t t = rnd(int64_t(c3) * m, 15) + c2;
        t = rnd(int64_t(t) * m, 15) + c1;
        int32_t y = sat((rnd(int64_t(t) * m, 15) >> 1) + x[1], 13);
        // the loop's correction reaches the interpolator four output symbols later (RTL pipeline)
        int64_t next = int64_t(mu) + adjq[qp]; adjq[qp] = adj; qp = (qp + 1) & 3;
        skip = 2 + int(next >> 32);
        mu = uint32_t(next);
        symbol(y);
    }
    void symbol(int32_t y) {
        mem[counter] = y;
        sr = ((y >= 0) << 3) | (sr >> 1);
        int v = corr[counter] + (sr == 0x9 ? 2 : -1);
        corr[counter] = v < -16 ? -16 : v > 15 ? 15 : v;
        if (++symidx >= SEG) symidx = 0;
        if (++counter >= SEG) {
            int best = corr[0], bi = 0;
            for (int i = 1; i < SEG; i++) if (corr[i] > best) { best = corr[i]; bi = i; }
            locked = best >= 5;
            // early/late on the two middle symbols of +5 -5 -5 +5 (bi = last one)
            int32_t e = mem[(bi + SEG - 2) % SEG] - mem[(bi + SEG - 1) % SEG];
            if (locked) {
                unlocked = 0;
                integ = sat(integ + e * 16, 26);           // integ in adj units, +/-3900 ppm range
                adj = sat(integ + (int64_t(e) * 64), 26);
            } else {
                if (++unlocked >= 40) {                                // try the next offset: 0,+30,-30,+60,...
                    unlocked = 0; step = (step + 1) % 9;
                    integ = ((step + 1) / 2) * PPM30 * (step & 1 ? 1 : -1);
                    memset(corr, -16, sizeof(corr));
                }
                adj = integ;
            }
            symidx = 2 - bi; if (symidx < 0) symidx += SEG;
            counter = 0;
        }
        if (locked) { data[symidx] = y; if (symidx == SEG - 1) emit(data); }
    }
};

// Field sync detector: sign correlation against PN511 then PN63.
struct FieldSync {
    uint8_t pn511[511], pn63[63]; int field = 0, seg = 0;
    void load(const unsigned char* a, const unsigned char* b) { memcpy(pn511, a, 511); memcpy(pn63, b, 63); } // ROMs in RTL
    int since = 0, misses = 99; bool found = false;    // flywheel over missed field syncs
    // returns true if `s` is a segment of the current field; segno -1 marks field sync
    bool push(const int32_t* s, int& segno, int& fld) {
        int e = 0, lim = 90; for (int j = 0; j < 511 && e < lim; j++) e += (s[4 + j] >= 0) ^ pn511[j];
        found = false;
        if (e < lim) {
            int e2 = 0; for (int j = 0; j < 63; j++) e2 += (s[578 + j] >= 0) ^ pn63[j];
            if (e2 <= 16) { field = 1; seg = -1; found = true; } else if (e2 >= 47) { field = 2; seg = -1; found = true; }
        }
        if (found) misses = 0;
        else if (field && seg > 312) {                  // expected here but not seen
            if (++misses > 4) { field = 0; return false; }
            field = 3 - field; seg = -1;
        }
        if (!field) return false;
        segno = seg; fld = field; ++seg;
        return true;
    }
};

// T-spaced LMS equaliser: NF feed-forward taps (FUT of them ahead of the cursor) + NB decision-feedback taps.
struct Equalizer {
    int NF = 128, FUT = 80, NB = 192, PAST = NF - 1 - FUT;
    int mu_train = 2, mu_dd = 1, passes = 2;
    std::vector<int64_t> w, b;                     // Q.30 accumulators; filters use the top 18 bits (Q2.16)
    std::vector<int32_t> d;                        // decision history, d[0] = previous symbol
    std::vector<int32_t> buf;                      // [PAST history][segment][FUT look-ahead]
    Equalizer() : w(NF), b(NB), d(NB), buf(SEG + NF + SEG) { reset(); }
    void reset() {
        std::fill(w.begin(), w.end(), 0); std::fill(b.begin(), b.end(), 0); std::fill(d.begin(), d.end(), 0);
        std::fill(buf.begin(), buf.end(), 0); w[PAST] = int64_t(1) << 30; pg = 0;
    }
    static int32_t slice(int32_t y) { int32_t lv = ((y + 1024) >> 8) * 2 - 7; return (lv > 7 ? 7 : lv < -7 ? -7 : lv) * 128; }
    int32_t filt(const int32_t* x) const {
        int64_t a = 0;
        for (int k = 0; k < NF; k++) a += int64_t(x[k]) * sat(w[k] >> 14, 18);
        for (int k = 0; k < NB; k++) a += int64_t(d[k]) * sat(b[k] >> 14, 18);
        return sat(rnd(a, 16), 13);
    }
    // one symbol: filter, adapt toward `ref`, push `ref` (the known or decided symbol) into the feedback line
    // Delayed LMS: hardware runs filter and update side by side, so the update for symbol n is applied
    // after the filtering of symbol n+1, using the data vectors of symbol n.
    std::vector<int32_t> px, pd; int64_t pg = 0;
    void apply() {
        if (!pg) return;
        for (int k = 0; k < NF; k++) w[k] -= pg * px[k];
        for (int k = 0; k < NB; k++) b[k] -= pg * pd[k];
        pg = 0;
    }
    void adapt(const int32_t* x, int32_t e, int sh) {
        apply();
        pg = int64_t(e) * (int64_t(1) << sh);
        px.assign(x, x + NF); pd = d;
    }
    void push(int32_t ref) { std::memmove(d.data() + 1, d.data(), (NB - 1) * 4); d[0] = ref; }
};
