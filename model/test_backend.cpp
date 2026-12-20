// Compare each back-end stage against gr-dtv dumps.  Exit 0 only if all pass.
#include <cstdio>
#include <string>
#include <random>
#include "backend.h"
#include "atsc_viterbi_mux.h"   // gr-dtv generated tables, used only to check our rule

template <class T> std::vector<T> load(const std::string& p) {
    FILE* f = fopen(p.c_str(), "rb"); if (!f) { perror(p.c_str()); exit(2); }
    fseek(f, 0, SEEK_END); long n = ftell(f); rewind(f);
    std::vector<T> v(n / sizeof(T)); if (fread(v.data(), sizeof(T), v.size(), f) != v.size()) exit(2);
    fclose(f); return v;
}
static unsigned S[12][DATA_SYMS], D[12][DATA_SYMS];

static void build_map() {          // closed-form trellis multiplex (what RTL implements)
    int n[12] = {0};
    for (int s = 0; s < 12; s++)
        for (int k = 0; k < DATA_SYMS; k++) {
            int e = (k + 4 * s) % 12, i = n[e]++;
            S[e][i] = s * SEG + 4 + k;
        }
    for (int e = 0; e < 12; e++) n[e] = 0;   // output placement: byte = 12*chunk + (enc - enc_at_chunk_start) mod 12
    auto enc = [](int t) { return (t % DATA_SYMS + 4 * (t / DATA_SYMS)) % 12; };
    for (int t = 0; t < 12 * DATA_SYMS; t++) {
        int e = enc(t), c = t / 48, byte = 12 * c + (e - enc(48 * c) + 12) % 12;
        D[e][n[e]++] = byte * 8 + 6 - 2 * ((t / 12) % 4);
    }
}

int main(int argc, char** argv) {
    std::string d = argc > 1 ? argv[1] : "../captures/stages";
    auto eq = load<float>(d + "/eq.bin"); auto eqpl = load<PlInfo>(d + "/eq_pl.bin");
    auto gvit = load<uint8_t>(d + "/vit.bin"), gdei = load<uint8_t>(d + "/dei.bin"), grsd = load<uint8_t>(d + "/rsd.bin"), gder = load<uint8_t>(d + "/der.bin");
    auto vitpl = load<PlInfo>(d + "/vit_pl.bin"), rspl = load<PlInfo>(d + "/rsd_pl.bin");
    build_map();
    int bad_map = 0;
    for (int e = 0; e < 12; e++) for (int k = 0; k < DATA_SYMS; k++) bad_map += (S[e][k] != enco_which_syms[e][k]) + (D[e][k] != enco_which_dibits[e][k]);
    printf("trellis mux rules vs gr tables: %d mismatches\n", bad_map);

    size_t nseg = gder.size() / 188;
    std::vector<int16_t> soft(12 * SEG);
    std::vector<uint8_t> vit(nseg * RS_N), dei(nseg * RS_N), ts(nseg * 188);
    TrellisMux tm; Deint di; RS rs; Derand dr;
    for (size_t b = 0; b + 12 <= nseg; b += 12) {
        for (size_t i = 0; i < soft.size(); i++) soft[i] = to_soft(eq[b * SEG + i]);
        tm.block(soft.data(), &vit[b * RS_N], S, D);
    }
    long err_pkts = 0, corr = 0, vit_bad = 0, dei_bad = 0, ts_cmp = 0, ts_diff = 0, gold_err = 0, only_ours = 0;
    size_t settled = 0;                   // first segment where gr-dtv stops flagging errors
    for (size_t i = 0; i < nseg; i++) if (gder[i * 188 + 1] & 0x80) settled = i + 1;
    for (size_t i = 0; i < nseg; i++) {
        di.seg(&vit[i * RS_N], &dei[i * RS_N], (vitpl[i].segno == 0));
        uint8_t cw[RS_N]; memcpy(cw, &dei[i * RS_N], RS_N);
        int r = rs.decode(cw); if (r > 0 && i >= settled) corr += r;
        dr.pkt(cw, &ts[i * 188], rspl[i].segno == 0, r < 0);
        bool ge = gder[i * 188 + 1] & 0x80;
        if (i >= settled) {
            vit_bad += memcmp(&vit[i * RS_N], &gvit[i * RS_N], RS_N) != 0;
            dei_bad += memcmp(&dei[i * RS_N], &gdei[i * RS_N], RS_N) != 0;
            ts_cmp++; ts_diff += memcmp(&ts[i * 188], &gder[i * 188], 188) != 0; err_pkts += r < 0;
        } else { gold_err += ge; only_ours += (r < 0) && !ge; }
    }
    printf("segments %zu, gr-dtv settled at %zu\n", nseg, settled);
    printf("after settling: trellis segs differing %ld, deint segs differing %ld, TS packets differing %ld/%ld, uncorrectable %ld, RS bytes corrected %ld\n",
           vit_bad, dei_bad, ts_diff, ts_cmp, err_pkts, corr);
    printf("before settling: gr-dtv flagged %ld, ours flagged where gr did not %ld\n", gold_err, only_ours);

    // RS error-injection test on real codewords
    std::mt19937 g(1); long okfix = 0, ok11 = 0, N = 2000;
    for (long t = 0; t < N; t++) {
        uint8_t ref[RS_N]; size_t i = settled + t % (nseg - settled);
        memcpy(ref, &dei[i * RS_N], RS_N); rs.decode(ref);
        for (int ne : {1 + int(t % 10), 11}) {
            uint8_t c[RS_N]; memcpy(c, ref, RS_N); bool used[RS_N] = {0};
            for (int k = 0; k < ne; ) { int p = g() % RS_N; if (used[p]) continue; used[p] = 1; c[p] ^= 1 + g() % 255; k++; }
            int r = rs.decode(c);
            if (ne <= 10) okfix += r == ne && !memcmp(c, ref, RS_N); else ok11 += r < 0;
        }
    }
    printf("RS injection: 1..10 errors fixed %ld/%ld, 11 errors flagged %ld/%ld\n", okfix, N, ok11, N);
    FILE* f = fopen((d + "/model_backend.ts").c_str(), "wb"); if (!f) { perror("model_backend.ts"); return 2; } fwrite(ts.data(), 1, ts.size(), f); fclose(f);
    // pre-RS stages may differ slightly (fixed-point soft symbols); more than 2% of segments means a real fault
    return bad_map || ts_diff || err_pkts || okfix != N || ok11 != N || vit_bad * 50 > ts_cmp || dei_bad * 50 > ts_cmp
           || ts_cmp < (long)nseg / 3;
}
