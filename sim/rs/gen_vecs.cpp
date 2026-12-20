// Generates RS(207,187,t=10) test vectors from model/backend.h struct RS.
// Outputs sim/rs/vec/blocks.hex (one line per block):
//   tag gap_mode exp_err <207 input bytes> <187 expected output bytes>
#include <cstdio>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <vector>
#include "../../model/backend.h"

static uint32_t rng_state = 0x12345678u;
static uint32_t xorshift32() {
    uint32_t x = rng_state;
    x ^= x << 13;
    x ^= x >> 17;
    x ^= x << 5;
    rng_state = x;
    return x;
}

// Systematic RS(207, 187) encoder matching struct RS (poly 0x11d, fcr=0, prim=alpha)
static void rs_encode(const RS& rs, const uint8_t* msg, uint8_t* cw) {
    uint8_t g[21] = {0};
    g[0] = 1;
    for (int i = 0; i < 20; i++) {
        uint8_t root = rs.ex[i];
        for (int j = i + 1; j >= 1; j--)
            g[j] = g[j - 1] ^ rs.mul(g[j], root);
        g[0] = rs.mul(g[0], root);
    }
    memcpy(cw, msg, RS_K);
    uint8_t rem[20] = {0};
    for (int i = 0; i < RS_K; i++) {
        uint8_t fb = msg[i] ^ rem[19];
        for (int j = 19; j >= 1; j--)
            rem[j] = rem[j - 1] ^ rs.mul(fb, g[j]);
        rem[0] = rs.mul(fb, g[0]);
    }
    for (int i = 0; i < 20; i++)
        cw[RS_K + i] = rem[19 - i];
}

// Construct a 207-byte block (with given data[0..186]) whose syndromes equal target_S[0..19]
// by solving the 20x20 Vandermonde system over GF(256) for parity bytes cw[187..206].
static void make_cw_with_syndromes(const RS& rs, const uint8_t* msg, const uint8_t* target_S, uint8_t* cw) {
    rs_encode(rs, msg, cw); // valid codeword has S = 0
    // Adding delta[k] at position RS_N-1-k (k=0..19, i.e. parity bytes) adds
    // sum_{k=0..19} delta[k] * alpha^(i*k) to S[i].
    uint8_t A[20][21];
    for (int i = 0; i < 20; i++) {
        for (int k = 0; k < 20; k++)
            A[i][k] = rs.ex[(i * k) % 255];
        A[i][20] = target_S[i];
    }
    // Gauss-Jordan over GF(256)
    for (int col = 0; col < 20; col++) {
        int piv = col;
        while (piv < 20 && A[piv][col] == 0) piv++;
        if (piv != col)
            for (int c = 0; c <= 20; c++) std::swap(A[col][c], A[piv][c]);
        uint8_t inv = rs.div(1, A[col][col]);
        for (int c = col; c <= 20; c++) A[col][c] = rs.mul(A[col][c], inv);
        for (int r = 0; r < 20; r++) {
            if (r == col || A[r][col] == 0) continue;
            uint8_t f = A[r][col];
            for (int c = col; c <= 20; c++) A[r][c] ^= rs.mul(f, A[col][c]);
        }
    }
    for (int k = 0; k < 20; k++)
        cw[RS_N - 1 - k] ^= A[k][20];
}

struct Block {
    int tag;
    int gap_mode; // 0=back-to-back, 1=fixed-3, 2=random(0..15), 3=fixed-37
    int exp_err;
    uint8_t in[RS_N];
    uint8_t out[RS_K];
};

static Block make_block(const RS& rs, const uint8_t* cw_in, int tag, int gap_mode) {
    Block b;
    b.tag = tag;
    b.gap_mode = gap_mode;
    memcpy(b.in, cw_in, RS_N);
    uint8_t work[RS_N];
    memcpy(work, cw_in, RS_N);
    int r = rs.decode(work);
    if (r < 0) {
        b.exp_err = 1;
        memcpy(b.out, cw_in, RS_K); // uncorrected passthrough
    } else {
        b.exp_err = 0;
        memcpy(b.out, work, RS_K);
    }
    return b;
}

static void random_msg(uint8_t* msg) {
    for (int i = 0; i < RS_K; i++) msg[i] = xorshift32() & 0xff;
}

static void inject_n_errors(uint8_t* cw, int nerr, int lo, int hi) {
    bool used[RS_N] = {false};
    int placed = 0;
    while (placed < nerr) {
        int p = lo + (int)(xorshift32() % (uint32_t)(hi - lo + 1));
        if (used[p]) continue;
        used[p] = true;
        uint8_t e = (xorshift32() % 255u) + 1u;
        cw[p] ^= e;
        placed++;
    }
}

int main(int argc, char** argv) {
    const char* out_path = (argc > 1) ? argv[1] : "vec/blocks.hex";
    RS rs;
    std::vector<Block> blocks;
    uint8_t msg[RS_K], cw[RS_N];

    // 1. Clean blocks (0 errors): all-zero, all-FF, random (back-to-back & gapped)
    memset(msg, 0x00, RS_K); rs_encode(rs, msg, cw);
    blocks.push_back(make_block(rs, cw, 0, 0));
    memset(msg, 0xff, RS_K); rs_encode(rs, msg, cw);
    blocks.push_back(make_block(rs, cw, 1, 1));
    for (int k = 0; k < 4; k++) {
        random_msg(msg); rs_encode(rs, msg, cw);
        blocks.push_back(make_block(rs, cw, k & 1, k % 4));
    }

    // 2. 1..10 errors: mixed positions, parity-only, boundary, burst
    for (int e = 1; e <= 10; e++) {
        for (int rep = 0; rep < 3; rep++) {
            random_msg(msg); rs_encode(rs, msg, cw);
            inject_n_errors(cw, e, 0, RS_N - 1);
            blocks.push_back(make_block(rs, cw, (e + rep) & 1, (e + rep) % 4));
        }
        // Parity-only errors (187..206)
        random_msg(msg); rs_encode(rs, msg, cw);
        inject_n_errors(cw, e, RS_K, RS_N - 1);
        blocks.push_back(make_block(rs, cw, e & 1, 0));
    }

    // Boundary errors (10 errors spanning 0, 1, 185, 186, 187, 188, 204, 205, 206)
    {
        random_msg(msg); rs_encode(rs, msg, cw);
        int bpos[10] = {0, 1, 93, 185, 186, 187, 188, 204, 205, 206};
        for (int k = 0; k < 10; k++) cw[bpos[k]] ^= (uint8_t)(0x37 + k * 19);
        blocks.push_back(make_block(rs, cw, 1, 0));
    }
    // 10-byte consecutive bursts at start, middle, data/parity straddle, end
    for (int start : {0, 100, 182, 197}) {
        random_msg(msg); rs_encode(rs, msg, cw);
        for (int k = 0; k < 10; k++) cw[start + k] ^= (uint8_t)(0xa5 ^ (k + 1));
        blocks.push_back(make_block(rs, cw, start & 1, 2));
    }

    // 3. 11+ errors: 11, 12, 13, 15, 20, 40, 100 errors + pure random garbage
    int errs[] = {11, 11, 11, 12, 12, 13, 15, 20, 40, 100};
    for (size_t idx = 0; idx < sizeof(errs) / sizeof(errs[0]); idx++) {
        random_msg(msg); rs_encode(rs, msg, cw);
        inject_n_errors(cw, errs[idx], 0, RS_N - 1);
        blocks.push_back(make_block(rs, cw, (int)(idx & 1), (int)(idx % 4)));
    }
    for (int k = 0; k < 8; k++) {
        for (int i = 0; i < RS_N; i++) cw[i] = xorshift32() & 0xff;
        blocks.push_back(make_block(rs, cw, k & 1, k % 4));
    }

    // 4. Constructed 11-error miscorrection (weight-21 codeword flipped at 11 positions -> distance 10 from 0)
    {
        uint8_t w21_msg[RS_K] = {0};
        uint8_t w21_cw[RS_N];
        w21_msg[0] = 0x55;
        rs_encode(rs, w21_msg, w21_cw); // weight 21 (pos 0 + 20 parity bytes)
        random_msg(msg); rs_encode(rs, msg, cw);
        // Add 11 of the 21 nonzero bytes of w21_cw to cw -> distance 10 from (cw ^ w21_cw)
        int flipped = 0;
        for (int j = 0; j < RS_N && flipped < 11; j++) {
            if (w21_cw[j]) { cw[j] ^= w21_cw[j]; flipped++; }
        }
        Block b = make_block(rs, cw, 1, 0);
        if (b.exp_err != 0) { fprintf(stderr, "Expected 11-error miscorrection!\n"); return 1; }
        blocks.push_back(b);
    }

    // 5. Constructed den == 0 corner case: double root at alpha^(-p) -> C(x) = 1 + a^2 x^2 (C[1]=0)
    {
        int p = 50; // position j = 206 - 50 = 156 (in range 0..206)
        uint8_t a = rs.ex[p];
        uint8_t S_t[20];
        S_t[0] = 0x11;
        S_t[1] = 0x73; // != a * S_t[0] so L = 2, C(x) = 1 + a^2 x^2
        uint8_t a2 = rs.mul(a, a);
        for (int i = 2; i < 20; i++) S_t[i] = rs.mul(a2, S_t[i - 2]);
        random_msg(msg);
        make_cw_with_syndromes(rs, msg, S_t, cw);
        Block b = make_block(rs, cw, 0, 1);
        if (b.exp_err != 1) { fprintf(stderr, "Expected den==0 uncorrectable!\n"); return 1; }
        blocks.push_back(b);
    }

    // 6. Constructed shortened-region root (L=1, root at p=230 > 206 -> found=0 != L=1)
    {
        uint8_t a = rs.ex[230]; // outside 0..206
        uint8_t S_t[20];
        S_t[0] = 0x42;
        for (int i = 1; i < 20; i++) S_t[i] = rs.mul(S_t[i - 1], a);
        random_msg(msg);
        make_cw_with_syndromes(rs, msg, S_t, cw);
        Block b = make_block(rs, cw, 1, 2);
        if (b.exp_err != 1) { fprintf(stderr, "Expected shortened-region uncorrectable!\n"); return 1; }
        blocks.push_back(b);
    }

    // 7. Random 11-error shortened-root / L<=10 uncorrectables
    int found_short_root = 0;
    for (int tries = 0; tries < 50000 && found_short_root < 3; tries++) {
        random_msg(msg); rs_encode(rs, msg, cw);
        inject_n_errors(cw, 11, 0, RS_N - 1);
        uint8_t work[RS_N]; memcpy(work, cw, RS_N);
        if (rs.decode(work) < 0) {
            uint8_t S[20];
            for (int i = 0; i < 20; i++) {
                uint8_t s = 0;
                for (int j = 0; j < RS_N; j++) s = rs.mul(s, rs.ex[i]) ^ cw[j];
                S[i] = s;
            }
            uint8_t C[21] = {1}, B[21] = {1}, b = 1; int L = 0, m = 1;
            for (int n = 0; n < 20; n++) {
                uint8_t d = S[n]; for (int i = 1; i <= L; i++) d ^= rs.mul(C[i], S[n - i]);
                if (!d) { m++; continue; }
                uint8_t T[21]; memcpy(T, C, 21); uint8_t f = rs.div(d, b);
                for (int i = 0; i + m < 21; i++) C[i + m] ^= rs.mul(f, B[i]);
                if (2 * L <= n) { L = n + 1 - L; memcpy(B, T, 21); b = d; m = 1; } else m++;
            }
            if (L <= 10) {
                blocks.push_back(make_block(rs, cw, found_short_root & 1, 2));
                found_short_root++;
            }
        }
    }

    FILE* fp = fopen(out_path, "w");
    if (!fp) { perror("fopen"); return 1; }
    for (const auto& b : blocks) {
        fprintf(fp, "%d %d %d", b.tag, b.gap_mode, b.exp_err);
        for (int i = 0; i < RS_N; i++) fprintf(fp, " %02x", b.in[i]);
        for (int i = 0; i < RS_K; i++) fprintf(fp, " %02x", b.out[i]);
        fprintf(fp, "\n");
    }
    fclose(fp);

    int n_clean = 0, n_err = 0;
    for (const auto& b : blocks) { if (b.exp_err) n_err++; else n_clean++; }
    printf("Generated %zu blocks (%d decodable, %d uncorrectable; edge cases: miscorr=1, den0=1, short_root=%d) -> %s\n",
           blocks.size(), n_clean, n_err, 1 + found_short_root, out_path);
    return 0;
}
