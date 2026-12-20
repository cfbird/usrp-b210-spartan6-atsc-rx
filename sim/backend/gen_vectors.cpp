// gen_vectors <stage_dir> <first_seg> <nseg> [drop_at]  : stimulus + expected bytes from model/backend.h
#include <cstdio>
#include <cstdlib>
#include <string>
#include "../../model/backend.h"
int main(int c, char** v) {
    std::string d = v[1]; long first = atol(v[2]), n = atol(v[3]), drop = c > 4 ? atol(v[4]) : -1;
    FILE* fe = fopen((d + "/eq.bin").c_str(), "rb"); FILE* fp = fopen((d + "/eq_pl.bin").c_str(), "rb");
    if (!fe || !fp) { perror("stages"); return 2; }
    fseek(fe, first * SEG * 4, SEEK_SET); fseek(fp, first * 4, SEEK_SET);
    static unsigned S[12][DATA_SYMS], D[12][DATA_SYMS]; int cnt[12] = {0};
    auto enc = [](int t) { return (t % DATA_SYMS + 4 * (t / DATA_SYMS)) % 12; };
    for (int t = 0; t < 12 * DATA_SYMS; t++) {
        int e = enc(t), ch = t / 48, i = cnt[e]++;
        S[e][i] = t / DATA_SYMS * SEG + 4 + t % DATA_SYMS;
        D[e][i] = (12 * ch + (e - enc(48 * ch) + 12) % 12) * 8 + 6 - 2 * ((t / 12) % 4);
    }
    FILE* fs = fopen("vec/soft.hex", "w"); FILE* fv = fopen("vec/vit.hex", "w"); FILE* fd = fopen("vec/dei.hex", "w");
    FILE* fr = fopen("vec/rs.hex", "w"); FILE* ft = fopen("vec/ts.hex", "w");
    TrellisMux tm; Deint di; RS rs; Derand dr;
    std::vector<int16_t> soft(12 * SEG); std::vector<uint8_t> vit(12 * RS_N); int nblk = 0, nos[12], prev[12]; bool hp = false;
    long nsym = 0, nv = 0, nrs = 0, bad = 0, fixed = 0, total = 0;
    for (long s = 0; s < n; s++) {
        float x[SEG]; PlInfo pl; if (fread(x, 4, SEG, fe) != SEG || fread(&pl, 4, 1, fp) != 1) break;
        if (s == drop) { for (int k = 0; k < 7; k++) { if (fread(x, 4, SEG, fe) != SEG || fread(&pl, 4, 1, fp) != 1) return 2; } // skip to next field
            while (pl.segno != 0) if (fread(x, 4, SEG, fe) != SEG || fread(&pl, 4, 1, fp) != 1) return 2; }
        if (pl.segno == 0 && nblk) {     // lost field: hardware has already decoded the partial block, so do the same
            for (int q = 0; q < nblk * DATA_SYMS; q++) {
                int e = enc(q);
                tm.fifo[e].stuff(tm.dec[e].step(soft[q / DATA_SYMS * SEG + 4 + q % DATA_SYMS]));
            }
            nblk = 0; hp = false;
        }
        for (int i = 0; i < SEG; i++) { soft[nblk * SEG + i] = to_soft(x[i]); fprintf(fs, "%05x\n", (unsigned)(pl.segno << 10) | (soft[nblk * SEG + i] & 1023)); nsym++; }
        nos[nblk] = pl.segno;
        if (++nblk < 12) continue;
        nblk = 0;
        tm.block(soft.data(), vit.data(), S, D);
        if (hp) for (int q = 0; q < 12; q++) {
            int sn = prev[q]; uint8_t dei[RS_N], ts[188];
            for (int i = 0; i < RS_N; i++) fprintf(fv, "%02x\n", vit[q * RS_N + i]);
            di.seg(&vit[q * RS_N], dei, sn == 0);
            for (int i = 0; i < RS_N; i++) fprintf(fd, "%02x\n", dei[i]);
            int rsn = ((sn - 52) % 312 + 312) % 312;
            int r = rs.decode(dei); bad += r < 0; if (r > 0) fixed += r;
            for (int i = 0; i < RS_K; i++) fprintf(fr, "%03x\n", ((rsn == 0) << 9) | ((r < 0) << 8) | dei[i]);
            dr.pkt(dei, ts, rsn == 0, r < 0);
            for (int i = 0; i < 188; i++) fprintf(ft, "%02x\n", ts[i]);
            total++;
        }
        for (int q = 0; q < 12; q++) prev[q] = nos[q]; hp = true;
    }
    printf("symbols %ld, expected segments %ld, uncorrectable %ld, bytes corrected %ld\n", nsym, total, bad, fixed);
    FILE* fc = fopen("vec/count.txt", "w"); fprintf(fc, "%ld %ld\n", nsym, total);
    return 0;
}
