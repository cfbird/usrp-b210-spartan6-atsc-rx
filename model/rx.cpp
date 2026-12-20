// Full integer-model receiver: sc16 @ 2*fsym -> MPEG-TS.
#include <cstdio>
#include <string>
#include <cstdlib>
#include "frontend.h"
#include "atsc_pnXXX_impl.h"

int main(int argc, char** argv) {
    if (argc < 3) { fprintf(stderr, "rx in.sc16 out.ts [mu_train] [mu_dd|-1]\n"); return 2; }
    FILE* f = fopen(argv[1], "rb"); FILE* o = fopen(argv[2], "wb"); if (!f || !o) { perror("open"); return 2; }
    Rrc rrc; Fpll pll; DcAgc agc; Sync sync; FieldSync fs; Equalizer eq;
    if (argc > 3) eq.mu_train = atoi(argv[3]); if (argc > 4) eq.mu_dd = atoi(argv[4]);
    fs.load(atsc_pn511, atsc_pn63);

    // trellis multiplex rule
    static unsigned S[12][DATA_SYMS], D[12][DATA_SYMS]; int n[12] = {0};
    auto enc = [](int t) { return (t % DATA_SYMS + 4 * (t / DATA_SYMS)) % 12; };
    for (int t = 0; t < 12 * DATA_SYMS; t++) {
        int e = enc(t), c = t / 48, i = n[e]++;
        S[e][i] = t / DATA_SYMS * SEG + 4 + t % DATA_SYMS;
        D[e][i] = (12 * c + (e - enc(48 * c) + 12) % 12) * 8 + 6 - 2 * ((t / 12) % 4);
    }
    TrellisMux tm; Deint di; RS rs; Derand dr;
    std::vector<int16_t> soft(12 * SEG); std::vector<uint8_t> vit(12 * RS_N); int nblk = 0; std::vector<int> nos(12), nos_prev(12, -99);
    long pk = 0, bad = 0, fields = 0; double sqe = 0; long nsq = 0;

    auto trellis_in = [&](const int32_t* y, int segno) {
        if (segno == 0 && nblk) { nblk = 0; std::fill(nos_prev.begin(), nos_prev.end(), -99); }
        for (int i = 0; i < SEG; i++) soft[nblk * SEG + i] = sat(rnd(y[i], 7 - SOFT_FRAC), 10);
        nos[nblk] = segno;
        if (++nblk < 12) return;
        nblk = 0;
        tm.block(soft.data(), vit.data(), S, D);
        for (int s = 0; s < 12; s++) {                  // vit output is one block old
            int sn = nos_prev[s]; if (sn == -99) continue;
            uint8_t dei[RS_N]; di.seg(&vit[s * RS_N], dei, sn == 0);
            int rsn = ((sn - 52) % 312 + 312) % 312;    // segment number after deinterleaver delay
            int r = rs.decode(dei); uint8_t ts[188]; dr.pkt(dei, ts, rsn == 0, r < 0);
            fwrite(ts, 1, 188, o); pk++; bad += r < 0;
        }
        nos_prev = nos;
    };

    // equaliser runs one segment behind so it has context on both sides
    bool have = false, pfound = false; int psn = 0, pfld = 0; long nsamp = 0, last_fs = 0, narrow_at = 0;
    auto train_ref = [&](int j) {                       // known field sync symbols (+/-5)
        int bit = j < 4 ? (j == 0 || j == 3) : j < 515 ? atsc_pn511[j - 4]
                  : atsc_pn63[(j - 515) % 63] ^ (pfld == 2 && j >= 578 && j < 641);
        return (bit ? 5 : -5) * 128;
    };
    sync.emit = [&](const int32_t* s) {
        int sn, fl; bool ok = fs.push(s, sn, fl);
        // hardware learns of the field sync a few hundred samples later, so both switch on a fixed sample boundary
        if (ok && fs.found) { last_fs = nsamp; if (!narrow_at) narrow_at = ((nsamp + 2048) / 8192 + 1) * 8192; }
        int32_t* x = eq.buf.data();
        if (ok) {                                       // lost field flywheel keeps segments coming
            if (have) {
                memcpy(x + eq.PAST + SEG, s, eq.FUT * 4);
                int32_t out[SEG];
                if (psn < 0 && pfound) {                // train on the stored field sync, several passes
                    fields++;
                    std::vector<int32_t> d0 = eq.d;
                    for (int p = 0; p < eq.passes; p++) {
                        eq.d = d0; sqe = 0; nsq = 0;
                        for (int j = 0; j < 704; j++) {
                            int32_t y = eq.filt(x + j), r = train_ref(j), e = y - r;
                            sqe += double(e) * e; nsq++;
                            eq.adapt(x + j, e, eq.mu_train); eq.push(r);
                        }
                    }
                    eq.d = d0;
                }
                for (int j = 0; j < SEG; j++) {
                    int32_t y = eq.filt(x + j);
                    bool known = j < 4 || (psn < 0 && j < 704);
                    int32_t ref = known ? train_ref(j) : Equalizer::slice(y);
                    if (!known && eq.mu_dd >= 0) { int32_t e = y - ref; e = e > 128 ? 128 : e < -128 ? -128 : e; eq.adapt(x + j, e, eq.mu_dd); }
                    out[j] = y; eq.push(ref);
                }
                if (psn >= 0) trellis_in(out, psn);
                if (psn < 0 && fields % 8 == 1) fprintf(stderr, "field %ld: train SNR %.1f dB, ftw err %.0f Hz, timing %.0f ppm, pkts %ld bad %ld\n", fields,
                    10 * log10(21.0 * 128 * 128 * nsq / (sqe + 1)), (double)(int32_t)(pll.ftw - 0x20000000u) * 21524475.5 / 4294967296.0,
                    sync.integ / (2 * 4294.967296), pk, bad);
                memmove(x, x + SEG, eq.PAST * 4);
            }
            memcpy(x + eq.PAST, s, SEG * 4); psn = sn; pfld = fl; pfound = fs.found; have = true;
        } else have = false;
    };

    // acquisition watchdog: no field sync for 5 fields -> start over
    auto restart = [&] {
        pll.ftw = 0x20000000u; pll.pi = pll.pq = pll.pacc = pll.qacc = 0; memset(pll.dly, 0, sizeof(pll.dly)); pll.narrow = false; agc = DcAgc(); 
        auto em = sync.emit; sync = Sync(); sync.emit = em;
        fs.field = 0; fs.seg = 0; eq.reset(); have = false; narrow_at = 0;
        nblk = 0; std::fill(nos_prev.begin(), nos_prev.end(), -99);
    };
    const long WATCHDOG = 5L * 313 * SEG * 2;
    int16_t iq[2 * 4096]; size_t got;
    while ((got = fread(iq, 4, 4096, f)) > 0)
        for (size_t k = 0; k < got; k++) {
            if (narrow_at && nsamp >= narrow_at) pll.narrow = true;
            int32_t i, q; rrc.step(iq[2 * k], iq[2 * k + 1], i, q);
            sync.sample(agc.step(pll.step(i, q)));
            if (++nsamp - last_fs > WATCHDOG) { restart(); last_fs = nsamp; }
        }
    fclose(f); fclose(o);
    fprintf(stderr, "packets %ld, uncorrectable %ld (%.2f%%)\n", pk, bad, pk ? 100.0 * bad / pk : 0);
    return 0;
}
