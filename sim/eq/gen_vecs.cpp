// Runs the model/frontend.h + model/rx.cpp front end on captures/ch15_2sps.sc16
// and dumps bit-exact equalizer input segments and expected outputs for ISim.
// Covers >= 3 full fields + a clr restart + post-clr field + flywheel (in_found=0) check.
#include <cstdio>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <cmath>
#include <vector>
#include "../../model/frontend.h"
#include "atsc_pnXXX_impl.h"

struct InSeg {
    int clr_before;
    int segno;   // -1 or 0..311
    int field2;  // 0 or 1
    int found;   // 0 or 1
    int32_t sym[SEG];
};

struct OutSeg {
    int segno;   // 0..311
    int16_t soft[SEG];
};

int main(int argc, char** argv) {
    const char* in_path = (argc > 1) ? argv[1] : "../../captures/ch15_2sps.sc16";
    int n_fields_pre  = (argc > 2) ? atoi(argv[2]) : 3;
    int n_segs_post   = (argc > 3) ? atoi(argv[3]) : 35; // post-clr segments (includes field sync + data)

    FILE* f = fopen(in_path, "rb");
    if (!f) { perror(in_path); return 2; }

    Rrc rrc; Fpll pll; DcAgc agc; Sync sync; FieldSync fs; Equalizer eq;
    fs.load(atsc_pn511, atsc_pn63);

    // Collect raw front-end segments first (exact rx.cpp logic)
    std::vector<InSeg> raw_segs;
    long nsamp = 0, last_fs = 0;
    const long WATCHDOG = 5L * 313 * SEG * 2;
    int field_sync_seen = 0;
    bool done_collect = false;

    sync.emit = [&](const int32_t* s) {
        if (done_collect) return;
        int sn, fl;
        bool ok = fs.push(s, sn, fl);
        if (ok && fs.found) { last_fs = nsamp; pll.narrow = true; }
        if (ok) {
            InSeg seg;
            seg.clr_before = 0;
            seg.segno  = sn;
            seg.field2 = (fl == 2) ? 1 : 0;
            seg.found  = fs.found ? 1 : 0;
            memcpy(seg.sym, s, SEG * sizeof(int32_t));
            raw_segs.push_back(seg);
            if (sn < 0) field_sync_seen++;
            // Collect n_fields_pre full fields + extra field for clr + post-clr
            if (field_sync_seen >= n_fields_pre + 2 && sn >= n_segs_post + 5)
                done_collect = true;
        }
    };

    auto restart_fe = [&] {
        pll.ftw = 0x20000000u; pll.pi = pll.pq = pll.pacc = pll.qacc = 0;
        memset(pll.dly, 0, sizeof(pll.dly)); pll.narrow = false; agc = DcAgc();
        auto em = sync.emit; sync = Sync(); sync.emit = em;
        fs.field = 0; fs.seg = 0;
    };

    int16_t iq[2 * 4096];
    size_t got;
    while (!done_collect && (got = fread(iq, 4, 4096, f)) > 0) {
        for (size_t k = 0; k < got && !done_collect; k++) {
            int32_t i, q;
            rrc.step(iq[2 * k], iq[2 * k + 1], i, q);
            sync.sample(agc.step(pll.step(i, q)));
            if (++nsamp - last_fs > WATCHDOG) { restart_fe(); last_fs = nsamp; }
        }
    }
    fclose(f);

    if (raw_segs.empty()) { fprintf(stderr, "No segments collected!\n"); return 2; }

    // Find the index of the (n_fields_pre + 1)-th field sync to insert a clr restart right before it,
    // and also mark one subsequent field sync with found=0 (if none occurred naturally) to test flywheel path.
    int fs_idx = 0;
    size_t clr_pos = 0;
    for (size_t i = 0; i < raw_segs.size(); i++) {
        if (raw_segs[i].segno < 0) {
            fs_idx++;
            if (fs_idx == n_fields_pre + 1) {
                clr_pos = i;
                break;
            }
        }
    }
    if (clr_pos == 0) { fprintf(stderr, "Not enough fields collected (%d)\n", fs_idx); return 2; }

    // Build final test sequence:
    //  [0 .. clr_pos - 1] : >= 3 full fields (all data segments + field syncs)
    //  plus 1 flywheel field-sync (found=0) right at clr_pos - 1? No, keep real capture intact for 3 full fields,
    //  then issue clr_before=1 at clr_pos, followed by n_segs_post segments (field sync + data),
    //  plus one flywheel (found=0) field-sync + 2 data segments to exercise pfound=0!
    std::vector<InSeg> test_in;
    for (size_t i = 0; i < clr_pos; i++) test_in.push_back(raw_segs[i]);
    for (size_t i = clr_pos; i < raw_segs.size() && (int)(i - clr_pos) < n_segs_post; i++) {
        InSeg s = raw_segs[i];
        if (i == clr_pos) s.clr_before = 1;
        test_in.push_back(s);
    }
    // Append a flywheel field-sync (in_found=0, field2=1) + 2 lookahead/data segments from raw_segs
    if (clr_pos + 3 < raw_segs.size()) {
        InSeg fw = raw_segs[clr_pos];
        fw.clr_before = 0;
        fw.segno = -1;
        fw.field2 = 1;
        fw.found = 0; // flywheel!
        test_in.push_back(fw);
        InSeg d1 = raw_segs[clr_pos + 1]; d1.clr_before = 0; test_in.push_back(d1);
        InSeg d2 = raw_segs[clr_pos + 2]; d2.clr_before = 0; test_in.push_back(d2);
    }

    // Now run EXACT Equalizer + rx.cpp segment logic on test_in and record expected outputs
    eq.reset();
    bool have = false, pfound = false;
    int psn = 0, pfld = 1;
    int64_t max_abs_w = 0, max_abs_b = 0;
    std::vector<OutSeg> test_out;

    auto train_ref = [&](int j) {
        int bit = j < 4 ? (j == 0 || j == 3) : j < 515 ? atsc_pn511[j - 4]
                  : atsc_pn63[(j - 515) % 63] ^ (pfld == 2 && j >= 578 && j < 641);
        return (bit ? 5 : -5) * 128;
    };

    for (const auto& s : test_in) {
        if (s.clr_before) {
            eq.reset();
            have = false;
        }
        int32_t* x = eq.buf.data();
        if (have) {
            memcpy(x + eq.PAST + SEG, s.sym, eq.FUT * 4);
            int32_t out[SEG];
            if (psn < 0 && pfound) {
                std::vector<int32_t> d0 = eq.d;
                for (int p = 0; p < eq.passes; p++) {
                    eq.d = d0;
                    for (int j = 0; j < 704; j++) {
                        int32_t y = eq.filt(x + j), r = train_ref(j), e = y - r;
                        eq.adapt(x + j, e, eq.mu_train);
                        eq.push(r);
                    }
                }
                eq.d = d0;
            }
            for (int j = 0; j < SEG; j++) {
                int32_t y = eq.filt(x + j);
                bool known = j < 4 || (psn < 0 && j < 704);
                int32_t ref = known ? train_ref(j) : Equalizer::slice(y);
                if (!known && eq.mu_dd >= 0) {
                    int32_t e = y - ref;
                    e = e > 128 ? 128 : e < -128 ? -128 : e;
                    eq.adapt(x + j, e, eq.mu_dd);
                }
                out[j] = y;
                eq.push(ref);
            }
            for (int k = 0; k < eq.NF; k++) max_abs_w = std::max(max_abs_w, (int64_t)std::llabs(eq.w[k]));
            for (int k = 0; k < eq.NB; k++) max_abs_b = std::max(max_abs_b, (int64_t)std::llabs(eq.b[k]));

            if (psn >= 0) {
                OutSeg os;
                os.segno = psn;
                for (int j = 0; j < SEG; j++)
                    os.soft[j] = (int16_t)sat(rnd(out[j], 7 - SOFT_FRAC), 10);
                test_out.push_back(os);
            }
            memmove(x, x + SEG, eq.PAST * 4);
        }
        memcpy(x + eq.PAST, s.sym, SEG * 4);
        psn = s.segno;
        pfld = s.field2 ? 2 : 1;
        pfound = (s.found != 0);
        have = true;
    }

    // Write hex vector files under vec/
    FILE* fin  = fopen("vec/in_segs.hex", "w");
    FILE* fout = fopen("vec/exp_out.hex", "w");
    FILE* fcnt = fopen("vec/count.txt", "w");
    if (!fin || !fout || !fcnt) { perror("vec"); return 2; }

    for (const auto& s : test_in) {
        // Header word: {clr_before[0], found[0], field2[0], segno[9:0]} -> 13 bits in hex
        uint32_t hdr = ((uint32_t)(s.clr_before & 1) << 12) |
                       ((uint32_t)(s.found & 1) << 11) |
                       ((uint32_t)(s.field2 & 1) << 10) |
                       ((uint32_t)(s.segno & 0x3ff));
        fprintf(fin, "%04x\n", hdr);
        for (int j = 0; j < SEG; j++)
            fprintf(fin, "%04x\n", (uint32_t)(s.sym[j] & 0x1fff));
    }
    for (const auto& os : test_out) {
        fprintf(fout, "%03x\n", (uint32_t)(os.segno & 0x1ff));
        for (int j = 0; j < SEG; j++)
            fprintf(fout, "%03x\n", (uint32_t)(os.soft[j] & 0x3ff));
    }
    fprintf(fcnt, "%zu %zu\n", test_in.size(), test_out.size());
    fclose(fin); fclose(fout); fclose(fcnt);

    printf("Dumped %zu input segments (%d pre-clr fields + clr + %d post-clr + flywheel) -> %zu expected output segments\n",
           test_in.size(), n_fields_pre, n_segs_post, test_out.size());
    printf("Max |w| = %lld (%.3f * 2^30), Max |b| = %lld (%.3f * 2^30)\n",
           (long long)max_abs_w, (double)max_abs_w / (double)(1LL << 30),
           (long long)max_abs_b, (double)max_abs_b / (double)(1LL << 30));
    return 0;
}
