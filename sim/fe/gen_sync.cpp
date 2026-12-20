// Vectors for seg_sync + field_sync.  gen_sync in.sc16 nsamples
#include <cstdio>
#include <cstdlib>
#include "../../model/frontend.h"
#include "atsc_pnXXX_impl.h"
int main(int c, char** v) {
    Rrc rrc; Fpll pll; DcAgc agc; Sync sync; FieldSync fs; long n = atol(v[2]);
    fs.load(atsc_pn511, atsc_pn63);
    FILE* p = fopen("../../rtl/pn_init.vh", "w"); fprintf(p, "    initial begin\n");
    for (int i = 0; i < 511; i++) fprintf(p, "        pn511[%d] = %d;\n", i, atsc_pn511[i]);
    fprintf(p, "        pn511[511] = 0;\n");
    for (int i = 0; i < 63; i++) fprintf(p, "        pn63[%d] = %d;\n", i, atsc_pn63[i]);
    fprintf(p, "        pn63[63] = 0;\n    end\n"); fclose(p);
    FILE* f = fopen(v[1], "rb"); if (!f) { perror(v[1]); return 2; }
    FILE* fa = fopen("vec/sin.hex", "w"); FILE* fsg = fopen("vec/seg.hex", "w"); FILE* ff = fopen("vec/fs.hex", "w");
    long ns = 0, nf = 0, hits = 0;
    sync.emit = [&](const int32_t* s) {
        for (int i = 0; i < SEG; i++) fprintf(fsg, "%04x\n", s[i] & 0x1fff);
        ns++;
        int sn, fl; bool ok = fs.push(s, sn, fl);
        if (fs.found) { pll.narrow = true; hits++; }
        if (ok) { for (int i = 0; i < SEG; i++) fprintf(ff, "%07x\n", ((unsigned)(sn & 1023) << 15) | ((fl == 2) << 14) | (fs.found << 13) | (s[i] & 0x1fff)); nf++; }
    };
    int16_t iq[2]; long k;
    for (k = 0; k < n && fread(iq, 4, 1, f) == 1; k++) {
        int32_t i, q; rrc.step(iq[0], iq[1], i, q); int32_t a = agc.step(pll.step(i, q));
        fprintf(fa, "%04x\n", a & 0x1fff); sync.sample(a);
    }
    FILE* fc = fopen("vec/scount.txt", "w"); fprintf(fc, "%ld %ld %ld\n", k, ns, nf);
    printf("samples %ld, segments %ld, field syncs %ld, segments passed on %ld, timing %.0f ppm\n", k, ns, hits, nf, sync.integ / (2 * 4294.967296));
}
