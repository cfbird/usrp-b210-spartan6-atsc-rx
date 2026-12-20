// Vectors for the sample-rate chain, taken from model/frontend.h.  gen_fe in.sc16 nsamples
#include <cstdio>
#include <cstdlib>
#include "../../model/frontend.h"
int main(int c, char** v) {
    Rrc rrc; Fpll pll; DcAgc agc; long n = atol(v[2]);
    FILE* cf = fopen("../../rtl/rrc_coef.vh", "w");                      // symmetric: 0..32
    for (int k = 0; k <= 32; k++) fprintf(cf, "            %d: coef = %d;\n", k, rrc.h[k]);
    fclose(cf);
    FILE* sf = fopen("sintab.hex", "w"); for (int i = 0; i < 4096; i++) fprintf(sf, "%04x\n", pll.sintab[i] & 0xffff); fclose(sf);
    FILE* f = fopen(v[1], "rb"); if (!f) { perror(v[1]); return 2; }
    FILE* fi = fopen("vec/in.hex", "w"); FILE* fr = fopen("vec/rrc.hex", "w"); FILE* fp = fopen("vec/pll.hex", "w"); FILE* fa = fopen("vec/agc.hex", "w");
    int16_t iq[2]; long k;
    for (k = 0; k < n && fread(iq, 4, 1, f) == 1; k++) {
        pll.narrow = k >= n / 2;                                          // exercise both loop widths
        int32_t i, q; rrc.step(iq[0], iq[1], i, q); int32_t p = pll.step(i, q), a = agc.step(p);
        fprintf(fi, "%x%04x%04x\n", pll.narrow ? 1 : 0, iq[0] & 0xffff, iq[1] & 0xffff);
        fprintf(fr, "%05x%05x\n", i & 0x3ffff, q & 0x3ffff); fprintf(fp, "%05x\n", p & 0x3ffff); fprintf(fa, "%04x\n", a & 0x1fff);
    }
    FILE* fc = fopen("vec/count.txt", "w"); fprintf(fc, "%ld\n", k);
    printf("samples %ld, final carrier offset %.0f Hz, agc gain %ld\n", k, (double)(int32_t)(pll.ftw - 0x20000000u) * 21524475.5 / 4294967296.0, (long)agc.gain);
}
