// ============================================================================
// Module: equalizer
// Bit-exact RTL implementation of model/frontend.h struct Equalizer +
// model/rx.cpp segment handling:
//   - NF = 128 feed-forward taps (FUT = 80 lookahead, PAST = 47 history)
//   - NB = 192 decision-feedback taps (4-bit signed levels * 128)
//   - Delayed LMS by 1 adapt call (mu_train = 2^2, mu_dd = 2^1, 2 train passes)
//   - 8x time-folded across 40 parallel lanes (16 FF + 24 FB) = 80 DSP48A1
//   - Exact 8 clocks/symbol steady-state throughput (data seg: 6,794 clocks,
//     field-sync seg w/ 2 train passes: 18,334 clocks, drains deficit in 14
//     data segments; 8-segment BRAM ring buffer never overflows).
//
// Verilog-2001, single clk (100 MHz), synchronous active-high rst & clr,
// ISE 14.7 XST-synthesisable for Spartan-6 XC6SLX150-3.
// ============================================================================
`timescale 1ns/1ps

module equalizer (
    input  wire               clk,
    input  wire               rst,
    input  wire               clr,
    input  wire               in_valid,
    input  wire               in_sop,
    input  wire signed [12:0] in_sym,
    input  wire signed [9:0]  in_segno,
    input  wire               in_field2,
    input  wire               in_found,
    output reg                out_valid,
    output reg                out_sop,
    output reg  [8:0]         out_segno,
    output reg  signed [9:0]  out_soft
);

    // 704-bit Field 1 training reference (j = 0..703, bit j = +5 if 1 else -5)
    // Generated directly from ref/gnuradio/gr-dtv/lib/atsc/atsc_pnXXX_impl.h
    localparam [703:0] TRAIN_REF_F1 = 704'h17946107eacdda4e_2f28c20fd59bb49c_5e51841fab37693b_8090360b43b89935_6bf78310a63d48fb_21ac5e9c7493b69b_75b3da8df2c2e8e7_252deec669577f30_2a0fc208c328af3e_284f1a25cdcacbeb_87911667553fe809;

    // ------------------------------------------------------------------------
    // Helper functions
    // ------------------------------------------------------------------------
    function signed [17:0] sat18;
        input signed [21:0] v;
        begin
            if (v > 22'sd131071)
                sat18 = 18'sd131071;
            else if (v < -22'sd131072)
                sat18 = -18'sd131072;
            else
                sat18 = v[17:0];
        end
    endfunction

    function signed [12:0] sat13;
        input signed [23:0] v;
        begin
            if (v > 24'sd4095)
                sat13 = 13'sd4095;
            else if (v < -24'sd4096)
                sat13 = -13'sd4096;
            else
                sat13 = v[12:0];
        end
    endfunction

    function signed [9:0] sat10;
        input signed [13:0] v;
        begin
            if (v > 14'sd511)
                sat10 = 10'sd511;
            else if (v < -14'sd512)
                sat10 = -10'sd512;
            else
                sat10 = v[9:0];
        end
    endfunction

    // Matches Equalizer::slice(y) -> level in {-7,-5,-3,-1,+1,+3,+5,+7} (ref = lv * 128)
    function signed [3:0] slice_lv;
        input signed [12:0] y;
        begin
            if      (y < -13'sd768) slice_lv = -4'sd7;
            else if (y < -13'sd512) slice_lv = -4'sd5;
            else if (y < -13'sd256) slice_lv = -4'sd3;
            else if (y <  13'sd0)   slice_lv = -4'sd1;
            else if (y <  13'sd256) slice_lv =  4'sd1;
            else if (y <  13'sd512) slice_lv =  4'sd3;
            else if (y <  13'sd768) slice_lv =  4'sd5;
            else                    slice_lv =  4'sd7;
        end
    endfunction

    // ------------------------------------------------------------------------
    // Input 8-segment circular BRAM buffer (8 x 1024 x 13-bit = 8192 x 13)
    // Port A: write-only from input stream; Port B: read-only from engine
    // ------------------------------------------------------------------------
    (* ram_style = "block" *) reg signed [12:0] in_buf [0:8191];
    reg  signed [12:0] in_buf_q;
    wire               in_buf_we;
    wire        [12:0] in_buf_waddr;
    reg                in_buf_re;
    reg         [12:0] in_buf_raddr;

    always @(posedge clk) begin
        if (in_buf_we)
            in_buf[in_buf_waddr] <= in_sym;
    end
    always @(posedge clk) begin
        if (in_buf_re)
            in_buf_q <= in_buf[in_buf_raddr];
    end

    reg        [2:0]  wr_slot;
    reg        [9:0]  wr_idx;
    reg               wr_active;
    reg signed [9:0]  slot_segno  [0:7];
    reg               slot_field2 [0:7];
    reg               slot_found  [0:7];

    reg        [2:0]  rd_slot;
    reg        [3:0]  seg_cnt;     // number of complete segments buffered
    reg               have_past;   // true after first segment processed since rst/clr

    wire wr_seg_done = in_valid && !in_sop && wr_active && (wr_idx == 10'd831);
    wire seg_consume;

    assign in_buf_we    = !rst && !clr && in_valid && (in_sop || wr_active);
    assign in_buf_waddr = in_sop ? {wr_slot, 10'd0} : {wr_slot, wr_idx};

    always @(posedge clk) begin
        if (rst || clr) begin
            wr_slot   <= 3'd0;
            wr_idx    <= 10'd0;
            wr_active <= 1'b0;
            seg_cnt   <= 4'd0;
        end else begin
            if (in_valid) begin
                if (in_sop) begin
                    slot_segno[wr_slot]  <= in_segno;
                    slot_field2[wr_slot] <= in_field2;
                    slot_found[wr_slot]  <= in_found;
                    wr_idx               <= 10'd1;
                    wr_active            <= 1'b1;
                end else if (wr_active) begin
                    if (wr_idx == 10'd831) begin
                        wr_slot   <= wr_slot + 3'd1;
                        wr_active <= 1'b0;
                        wr_idx    <= 10'd0;
                    end else begin
                        wr_idx <= wr_idx + 10'd1;
                    end
                end
            end
            case ({wr_seg_done, seg_consume})
                2'b10: seg_cnt <= seg_cnt + 4'd1;
                2'b01: seg_cnt <= seg_cnt - 4'd1;
                default: ;
            endcase
        end
    end

    // ------------------------------------------------------------------------
    // Engine FSM
    // ------------------------------------------------------------------------
    localparam [2:0]
        ST_CLEAR     = 3'd0,
        ST_IDLE      = 3'd1,
        ST_PRELOAD   = 3'd2,
        ST_RUN       = 3'd3,
        ST_DRAIN     = 3'd4,
        ST_PASS_NEXT = 3'd5;

    reg [2:0]  state;
    reg [2:0]  clr_u;
    reg [7:0]  pre_cnt;    // 0..128 (128 reads + 1 cycle BRAM latency)
    reg [9:0]  sym_j;      // 0..831 (or 0..703 in training)
    reg [2:0]  cyc;        // 0..7 MAC cycle within symbol
    reg [2:0]  drain_cnt;  // 0..7 drain cycles at end of pass
    reg [1:0]  pass_phase; // 0 = train pass 0, 1 = train pass 1, 2 = main pass

    assign seg_consume = (state == ST_PASS_NEXT) && (pass_phase == 2'd2);

    reg signed [9:0] cur_segno;
    reg              cur_field2;
    reg              pre_zero_d1;

    wire cur_in_train = (pass_phase != 2'd2);
    wire [9:0] pass_last_j = cur_in_train ? 10'd703 : 10'd831;
    wire cur_known    = cur_in_train || (sym_j < 10'd4) || (cur_segno[9] && (sym_j < 10'd704));
    wire cur_do_adapt = cur_in_train || !cur_known;

    // Virtual address mapping v in [0..958] -> (slot, offset) in in_buf
    // Slot-disjointness guarantee: rd_slot starts only when seg_cnt >= 2, and
    // max queue growth across a 2-pass field-sync burst is 3 slots, so
    // wr_slot in {rd_slot+2..rd_slot+5} is always disjoint from {slot_prev, rd_slot, slot_next}.
    wire [9:0]  v_addr    = (state == ST_PRELOAD) ? {2'd0, pre_cnt} : (sym_j + 10'd128);
    wire [2:0]  slot_prev = rd_slot - 3'd1;
    wire [2:0]  slot_next = rd_slot + 3'd1;
    wire        v_is_past = (v_addr < 10'd47);
    wire        v_is_cur  = (v_addr >= 10'd47) && (v_addr < 10'd879);

    always @(*) begin
        in_buf_re = 1'b0;
        if (state == ST_PRELOAD && pre_cnt < 8'd128 && (have_past || !v_is_past))
            in_buf_re = 1'b1;
        else if (state == ST_RUN && cyc == 3'd5 && sym_j < pass_last_j)
            in_buf_re = 1'b1;

        if (v_is_past)
            in_buf_raddr = {slot_prev, v_addr + 10'd785};
        else if (v_is_cur)
            in_buf_raddr = {rd_slot, v_addr - 10'd47};
        else
            in_buf_raddr = {slot_next, v_addr - 10'd879};
    end

    // ------------------------------------------------------------------------
    // Inter-lane shift chain wires (x_lane[0:7] and d_lane/d0_lane[0:7] live
    // locally inside each generate lane so every array has a single driver)
    // ------------------------------------------------------------------------
    wire signed [12:0] ff_x_head [0:16];
    wire signed [3:0]  fb_d_tail [0:24];

    // ------------------------------------------------------------------------
    // Delayed LMS state, filter pipeline strobes, and low-fanout control wires
    // ------------------------------------------------------------------------
    reg signed [15:0] pg_pend;
    reg               pbank_pend;
    reg               pg_valid;

    // Filter pipeline strobes (1 extra cycle for DSP48A1 AREG=1/BREG=1)
    // T+0..7: AREG/BREG -> T+1..8: MREG (a_last) -> T+2..9: PREG (m_last)
    // -> T+10: s1 (add1_vld) -> T+11: s2 (add2_vld) -> T+12: y_val_r (add3_vld)
    // -> T+13: res_vld (slicer/pg_new/out_valid) -> T+14: d_shift_l (d_lane shift)
    reg a_last, m_last;
    reg add1_vld, add2_vld, add3_vld, res_vld;

    // Metadata travelling from cyc==7 (T+7) -> T+13 (res_vld)
    reg p1_known, p1_in_train, p1_do_adapt, p1_pbank_wr, p1_emit_out, p1_is_sym0, p1_train_bit;
    reg p2_known, p2_in_train, p2_do_adapt, p2_pbank_wr, p2_emit_out, p2_is_sym0, p2_train_bit;
    reg p3_known, p3_in_train, p3_do_adapt, p3_pbank_wr, p3_emit_out, p3_is_sym0, p3_train_bit;
    reg p4_known, p4_in_train, p4_do_adapt, p4_pbank_wr, p4_emit_out, p4_is_sym0, p4_train_bit;
    reg p5_known, p5_in_train, p5_do_adapt, p5_pbank_wr, p5_emit_out, p5_is_sym0, p5_train_bit;
    reg p6_known, p6_in_train, p6_do_adapt, p6_pbank_wr, p6_emit_out, p6_is_sym0, p6_train_bit;

    reg               pbank_wr;
    reg signed [3:0]  ref_lv_r;

    assign ff_x_head[16] = pre_zero_d1 ? 13'sd0 : in_buf_q;
    assign fb_d_tail[0]  = ref_lv_r;

    // Forward declarations for slicer/error outputs used by upd_start at T_j+5
    wire signed [15:0] pg_new;
    wire               use_new_pg = res_vld && p6_do_adapt;
    wire signed [15:0] pg_eff     = use_new_pg ? pg_new      : pg_pend;
    wire               pbank_eff  = use_new_pg ? p6_pbank_wr : pbank_pend;
    // upd_start uses 1-bit pg_valid (no dependency on y_val_r / pg_eff data!)
    wire               upd_start  = (state == ST_RUN) && (cyc == 3'd5) && cur_do_adapt && (pg_valid || use_new_pg);

    // Next-cycle lookahead flags for per-lane replicated registers (eliminates
    // high-fanout nets on cyc / first_sym / upd_u / w_wr_addr / d_win / x_win)
    wire run_active     = (state == ST_RUN);
    wire run_next       = (!rst && !clr) &&
                          ((state == ST_PRELOAD && pre_cnt == 8'd128) ||
                           (state == ST_RUN && !(cyc == 3'd7 && sym_j == pass_last_j)));
    wire first_sym_next = (!rst && !clr) &&
                          ((state == ST_PRELOAD && pre_cnt == 8'd128) ||
                           (state == ST_RUN && sym_j == 10'd0 && cyc != 3'd7));
    wire clear_next     = (rst || clr) || (state == ST_CLEAR && clr_u != 3'd7);
    wire x_shift_next   = (!rst && !clr) &&
                          ((state == ST_PRELOAD && pre_cnt < 8'd128) ||
                           (state == ST_RUN && cyc == 3'd6 && sym_j < pass_last_j));
    wire d_shift_next   = (!rst && !clr) && res_vld;
    wire d_save_next    = (!rst && !clr) && (state == ST_IDLE) && (seg_cnt >= 4'd2) &&
                          slot_segno[rd_slot][9] && slot_found[rd_slot];
    wire d_restore_next = (!rst && !clr) && (state == ST_DRAIN) && (drain_cnt == 3'd7) &&
                          (pass_phase != 2'd2);
    wire px_we_next     = (!rst && !clr) && (
                            (state == ST_PRELOAD && pre_cnt == 8'd128 && cur_in_train) ||
                            (state == ST_RUN && (
                                (cyc != 3'd7) ? cur_do_adapt :
                                (sym_j < pass_last_j) && (
                                    cur_in_train ||
                                    ((sym_j + 10'd1 >= 10'd4) && !(cur_segno[9] && (sym_j + 10'd1 < 10'd704)))
                                )
                            ))
                          );
    wire pbank_wr_next  = (rst || clr) ? 1'b0 :
                          (state == ST_RUN && cyc == 3'd7 && cur_do_adapt) ? ~pbank_wr : pbank_wr;

    // Group-replicated upd_pg kept in fabric (use_dsp48="no" + keep="true" on
    // output wires prevents XST from absorbing upd_pg into distant DSP48A1 BREGs,
    // balancing both y_val_r->upd_pg and upd_pg->DSP48A1:MREG under ~6.5 ns).
    (* equivalent_register_removal = "no" *) (* use_dsp48 = "no" *) reg signed [15:0] upd_pg_ff [0:3];
    (* equivalent_register_removal = "no" *) (* use_dsp48 = "no" *) reg signed [15:0] upd_pg_fb [0:5];
    integer gg;
    always @(posedge clk) begin
        if (rst || clr) begin
            for (gg = 0; gg < 4; gg = gg + 1) upd_pg_ff[gg] <= 16'sd0;
            for (gg = 0; gg < 6; gg = gg + 1) upd_pg_fb[gg] <= 16'sd0;
        end else if (upd_start) begin
            for (gg = 0; gg < 4; gg = gg + 1) upd_pg_ff[gg] <= pg_eff;
            for (gg = 0; gg < 6; gg = gg + 1) upd_pg_fb[gg] <= pg_eff;
        end
    end

    // ------------------------------------------------------------------------
    // 16 Feed-Forward Lanes (NF = 128 = 16 x 8) -> 16 filter + 16 update DSPs
    // Distributed RAM collision guarantees (proven per cycle):
    //   w_ram:  w_wr_addr = (cyc+1)%8 != cyc (filter rd) and != upd_u (upd rd)
    //   px_ram: WR {pbank_wr,cyc} vs RD {upd_bank,upd_u}: diff bank at cyc=6,7;
    //           same bank at cyc=0..5 has upd_u = cyc+2 != cyc.
    // ------------------------------------------------------------------------
    wire signed [39:0] ff_sum [0:15];

    genvar g;
    generate
        for (g = 0; g < 16; g = g + 1) begin : gen_ff
            (* equivalent_register_removal = "no" *) reg [2:0] cyc_l;
            (* equivalent_register_removal = "no" *) reg       a_vld_l, a_first_l, m_vld_l, m_first_l;
            (* equivalent_register_removal = "no" *) reg       px_we_l, pbank_wr_l, x_shift_l;
            (* equivalent_register_removal = "no" *) reg       upd_run_l, upd_bank_l, upd_wr_en_l;
            (* equivalent_register_removal = "no" *) reg [2:0] upd_u_l, upd_wr_u_l;
            (* equivalent_register_removal = "no" *) reg       is_clear_l;
            (* equivalent_register_removal = "no" *) reg [2:0] clr_u_l;

            reg signed [12:0] x_lane [0:7];
            assign ff_x_head[g] = x_lane[0];

            integer kk;
            always @(posedge clk) begin
                if (rst || clr) begin
                    cyc_l       <= 3'd0;
                    a_vld_l     <= 1'b0;
                    a_first_l   <= 1'b0;
                    m_vld_l     <= 1'b0;
                    m_first_l   <= 1'b0;
                    px_we_l     <= 1'b0;
                    pbank_wr_l  <= 1'b0;
                    x_shift_l   <= 1'b0;
                    upd_run_l   <= 1'b0;
                    upd_u_l     <= 3'd0;
                    upd_bank_l  <= 1'b0;
                    upd_wr_en_l <= 1'b0;
                    upd_wr_u_l  <= 3'd0;
                    is_clear_l  <= 1'b1;
                    clr_u_l     <= 3'd0;
                end else begin
                    cyc_l       <= run_next ? (run_active ? (cyc_l + 3'd1) : 3'd0) : 3'd0;
                    a_vld_l     <= run_active;
                    a_first_l   <= run_active && (cyc_l == 3'd0);
                    m_vld_l     <= a_vld_l;
                    m_first_l   <= a_first_l;
                    px_we_l     <= px_we_next;
                    pbank_wr_l  <= pbank_wr_next;
                    x_shift_l   <= x_shift_next;

                    is_clear_l  <= clear_next;
                    clr_u_l     <= is_clear_l ? (clr_u_l + 3'd1) : 3'd0;

                    upd_wr_en_l <= upd_run_l;
                    upd_wr_u_l  <= upd_u_l;
                    if (upd_start) begin
                        upd_run_l  <= 1'b1;
                        upd_u_l    <= 3'd0;
                        upd_bank_l <= pbank_eff;
                    end else if (upd_run_l) begin
                        if (upd_u_l == 3'd7)
                            upd_run_l <= 1'b0;
                        else
                            upd_u_l <= upd_u_l + 3'd1;
                    end

                    if (x_shift_l) begin
                        for (kk = 0; kk < 7; kk = kk + 1)
                            x_lane[kk] <= x_lane[kk + 1];
                        x_lane[7] <= ff_x_head[g + 1];
                    end
                end
            end

            wire       w_wr_en_l   = is_clear_l || upd_wr_en_l;
            wire [2:0] w_wr_addr_l = is_clear_l ? clr_u_l : upd_wr_u_l;

            (* ram_style = "distributed" *) reg signed [35:0] w_ram  [0:7];
            (* ram_style = "distributed" *) reg signed [12:0] px_ram [0:15];

            // Filter path (AREG + BREG + MREG + PREG -> 1 DSP48A1)
            wire signed [35:0] w_filt_q = w_ram[cyc_l];
            wire signed [17:0] tap_w    = sat18(w_filt_q[35:14]);
            reg  signed [12:0] x_mux;
            always @(*) begin
                case (cyc_l)
                    3'd0: x_mux = x_lane[0];
                    3'd1: x_mux = x_lane[1];
                    3'd2: x_mux = x_lane[2];
                    3'd3: x_mux = x_lane[3];
                    3'd4: x_mux = x_lane[4];
                    3'd5: x_mux = x_lane[5];
                    3'd6: x_mux = x_lane[6];
                    default: x_mux = x_lane[7];
                endcase
            end

            (* use_dsp48 = "yes" *) reg signed [12:0] fa_r;
            (* use_dsp48 = "yes" *) reg signed [17:0] fb_r;
            (* use_dsp48 = "yes" *) reg signed [30:0] fm_r;
            (* use_dsp48 = "yes" *) reg signed [39:0] fp_r;

            always @(posedge clk) begin
                fa_r <= x_mux;
                fb_r <= tap_w;
                fm_r <= fa_r * fb_r;
                if (m_vld_l) begin
                    if (m_first_l)
                        fp_r <= {{9{fm_r[30]}}, fm_r};
                    else
                        fp_r <= fp_r + {{9{fm_r[30]}}, fm_r};
                end
            end
            assign ff_sum[g] = fp_r;

            // Update path (MREG + C-M -> 1 DSP48A1; keep upd_pg in fabric)
            wire signed [12:0] px_rd_q = px_ram[{upd_bank_l, upd_u_l}];
            wire signed [35:0] w_upd_q = w_ram[upd_u_l];
            (* keep = "true" *) wire signed [15:0] pg_in_w = upd_pg_ff[g >> 2];

            (* use_dsp48 = "yes" *) reg signed [28:0] um_r;
            reg signed [35:0] uc_r;
            wire signed [35:0] w_sub = uc_r - {{7{um_r[28]}}, um_r};
            wire signed [35:0] w_init_val = ((g == 5) && (clr_u_l == 3'd7)) ? 36'sd1073741824 : 36'sd0;

            always @(posedge clk) begin
                if (px_we_l)
                    px_ram[{pbank_wr_l, cyc_l}] <= x_mux;
                if (upd_run_l) begin
                    um_r <= pg_in_w * px_rd_q;
                    uc_r <= w_upd_q;
                end
                if (w_wr_en_l)
                    w_ram[w_wr_addr_l] <= is_clear_l ? w_init_val : w_sub;
            end
        end
    endgenerate

    // ------------------------------------------------------------------------
    // 24 Decision-Feedback Lanes (NB = 192 = 24 x 8) -> 24 filter + 24 update DSPs
    // Tap k = 8*g + (7 - cyc), so k=0 (d[0]) sits at g=0, cyc=7.
    // ------------------------------------------------------------------------
    wire signed [39:0] fb_sum [0:23];

    generate
        for (g = 0; g < 24; g = g + 1) begin : gen_fb
            (* equivalent_register_removal = "no" *) reg [2:0] cyc_l;
            (* equivalent_register_removal = "no" *) reg       first_sym_l;
            (* equivalent_register_removal = "no" *) reg       a_vld_l, a_first_l, m_vld_l, m_first_l;
            (* equivalent_register_removal = "no" *) reg       px_we_l, pbank_wr_l;
            (* equivalent_register_removal = "no" *) reg       d_shift_l, d_save_l, d_restore_l;
            (* equivalent_register_removal = "no" *) reg       upd_run_l, upd_bank_l, upd_wr_en_l;
            (* equivalent_register_removal = "no" *) reg [2:0] upd_u_l, upd_wr_u_l;
            (* equivalent_register_removal = "no" *) reg       is_clear_l;
            (* equivalent_register_removal = "no" *) reg [2:0] clr_u_l;

            reg signed [3:0] d_lane  [0:7];
            reg signed [3:0] d0_lane [0:7];
            assign fb_d_tail[g + 1] = d_lane[7];

            integer kk;
            always @(posedge clk) begin
                if (rst || clr) begin
                    cyc_l       <= 3'd0;
                    first_sym_l <= 1'b0;
                    a_vld_l     <= 1'b0;
                    a_first_l   <= 1'b0;
                    m_vld_l     <= 1'b0;
                    m_first_l   <= 1'b0;
                    px_we_l     <= 1'b0;
                    pbank_wr_l  <= 1'b0;
                    d_shift_l   <= 1'b0;
                    d_save_l    <= 1'b0;
                    d_restore_l <= 1'b0;
                    upd_run_l   <= 1'b0;
                    upd_u_l     <= 3'd0;
                    upd_bank_l  <= 1'b0;
                    upd_wr_en_l <= 1'b0;
                    upd_wr_u_l  <= 3'd0;
                    is_clear_l  <= 1'b1;
                    clr_u_l     <= 3'd0;
                    for (kk = 0; kk < 8; kk = kk + 1) begin
                        d_lane[kk]  <= 4'sd0;
                        d0_lane[kk] <= 4'sd0;
                    end
                end else begin
                    cyc_l       <= run_next ? (run_active ? (cyc_l + 3'd1) : 3'd0) : 3'd0;
                    first_sym_l <= first_sym_next;
                    a_vld_l     <= run_active;
                    a_first_l   <= run_active && (cyc_l == 3'd0);
                    m_vld_l     <= a_vld_l;
                    m_first_l   <= a_first_l;
                    px_we_l     <= px_we_next;
                    pbank_wr_l  <= pbank_wr_next;
                    d_shift_l   <= d_shift_next;
                    d_save_l    <= d_save_next;
                    d_restore_l <= d_restore_next;

                    is_clear_l  <= clear_next;
                    clr_u_l     <= is_clear_l ? (clr_u_l + 3'd1) : 3'd0;

                    upd_wr_en_l <= upd_run_l;
                    upd_wr_u_l  <= upd_u_l;
                    if (upd_start) begin
                        upd_run_l  <= 1'b1;
                        upd_u_l    <= 3'd0;
                        upd_bank_l <= pbank_eff;
                    end else if (upd_run_l) begin
                        if (upd_u_l == 3'd7)
                            upd_run_l <= 1'b0;
                        else
                            upd_u_l <= upd_u_l + 3'd1;
                    end

                    if (d_save_l) begin
                        for (kk = 0; kk < 8; kk = kk + 1)
                            d0_lane[kk] <= d_lane[kk];
                    end
                    if (d_restore_l) begin
                        for (kk = 0; kk < 8; kk = kk + 1)
                            d_lane[kk] <= d0_lane[kk];
                    end else if (d_shift_l) begin
                        d_lane[0] <= fb_d_tail[g];
                        for (kk = 1; kk < 8; kk = kk + 1)
                            d_lane[kk] <= d_lane[kk - 1];
                    end
                end
            end

            wire       w_wr_en_l   = is_clear_l || upd_wr_en_l;
            wire [2:0] w_wr_addr_l = is_clear_l ? clr_u_l : upd_wr_u_l;

            (* ram_style = "distributed" *) reg signed [35:0] b_ram  [0:7];
            (* ram_style = "distributed" *) reg signed [3:0]  pd_ram [0:15];

            // Filter path (AREG + BREG + MREG + PREG -> 1 DSP48A1)
            wire signed [35:0] b_filt_q = b_ram[cyc_l];
            wire signed [17:0] tap_b    = sat18(b_filt_q[35:14]);
            reg  signed [3:0]  d_mux;
            always @(*) begin
                case (cyc_l)
                    3'd0: d_mux = first_sym_l ? d_lane[7] : d_lane[6];
                    3'd1: d_mux = first_sym_l ? d_lane[6] : d_lane[5];
                    3'd2: d_mux = first_sym_l ? d_lane[5] : d_lane[4];
                    3'd3: d_mux = first_sym_l ? d_lane[4] : d_lane[3];
                    3'd4: d_mux = first_sym_l ? d_lane[3] : d_lane[2];
                    3'd5: d_mux = first_sym_l ? d_lane[2] : d_lane[1];
                    3'd6: d_mux = first_sym_l ? d_lane[1] : d_lane[0];
                    default: d_mux = d_lane[0]; // shifted by cyc==6->7 when !first_sym
                endcase
            end

            (* use_dsp48 = "yes" *) reg signed [3:0]  ba_r;
            (* use_dsp48 = "yes" *) reg signed [17:0] bb_r;
            (* use_dsp48 = "yes" *) reg signed [21:0] bm_r;
            (* use_dsp48 = "yes" *) reg signed [32:0] bp_r;

            always @(posedge clk) begin
                ba_r <= d_mux;
                bb_r <= tap_b;
                bm_r <= ba_r * bb_r;
                if (m_vld_l) begin
                    if (m_first_l)
                        bp_r <= {{11{bm_r[21]}}, bm_r};
                    else
                        bp_r <= bp_r + {{11{bm_r[21]}}, bm_r};
                end
            end
            // Multiply accumulated FB sum by 128 (<< 7)
            assign fb_sum[g] = {bp_r, 7'd0};

            // Update path: b[k] -= pg * (pd_lv << 7); keep upd_pg in fabric
            wire signed [3:0]  pd_rd_q  = pd_ram[{upd_bank_l, upd_u_l}];
            wire signed [10:0] pd_q57   = {pd_rd_q, 7'd0};
            wire signed [35:0] b_upd_q  = b_ram[upd_u_l];
            (* keep = "true" *) wire signed [15:0] pg_in_w = upd_pg_fb[g >> 2];

            (* use_dsp48 = "yes" *) reg signed [26:0] bum_r;
            reg signed [35:0] buc_r;
            wire signed [35:0] b_sub = buc_r - {{9{bum_r[26]}}, bum_r};

            always @(posedge clk) begin
                if (px_we_l)
                    pd_ram[{pbank_wr_l, cyc_l}] <= d_mux;
                if (upd_run_l) begin
                    bum_r <= pg_in_w * pd_q57;
                    buc_r <= b_upd_q;
                end
                if (w_wr_en_l)
                    b_ram[w_wr_addr_l] <= is_clear_l ? 36'sd0 : b_sub;
            end
        end
    endgenerate

    // ------------------------------------------------------------------------
    // 3-Stage Registered Adder Tree (40 lanes -> 10 -> 3 -> 1, +32768 & sat13)
    // ------------------------------------------------------------------------
    reg signed [39:0] s1_ff [0:3];
    reg signed [39:0] s1_fb [0:5];
    reg signed [39:0] s2_0, s2_1, s2_2;
    reg signed [12:0] y_val_r;

    wire signed [39:0] a_sum = s2_0 + s2_1 + s2_2 + 40'sd32768;

    always @(posedge clk) begin
        // Stage 1 (T + 10)
        s1_ff[0] <= ff_sum[0]  + ff_sum[1]  + ff_sum[2]  + ff_sum[3];
        s1_ff[1] <= ff_sum[4]  + ff_sum[5]  + ff_sum[6]  + ff_sum[7];
        s1_ff[2] <= ff_sum[8]  + ff_sum[9]  + ff_sum[10] + ff_sum[11];
        s1_ff[3] <= ff_sum[12] + ff_sum[13] + ff_sum[14] + ff_sum[15];

        s1_fb[0] <= fb_sum[0]  + fb_sum[1]  + fb_sum[2]  + fb_sum[3];
        s1_fb[1] <= fb_sum[4]  + fb_sum[5]  + fb_sum[6]  + fb_sum[7];
        s1_fb[2] <= fb_sum[8]  + fb_sum[9]  + fb_sum[10] + fb_sum[11];
        s1_fb[3] <= fb_sum[12] + fb_sum[13] + fb_sum[14] + fb_sum[15];
        s1_fb[4] <= fb_sum[16] + fb_sum[17] + fb_sum[18] + fb_sum[19];
        s1_fb[5] <= fb_sum[20] + fb_sum[21] + fb_sum[22] + fb_sum[23];

        // Stage 2 (T + 11)
        s2_0 <= s1_ff[0] + s1_ff[1] + s1_ff[2] + s1_ff[3];
        s2_1 <= s1_fb[0] + s1_fb[1] + s1_fb[2];
        s2_2 <= s1_fb[3] + s1_fb[4] + s1_fb[5];

        // Stage 3 (T + 12): fold +32768 rounding and sat13 into y_val_r
        y_val_r <= sat13(a_sum[39:16]);
    end

    // ------------------------------------------------------------------------
    // Slicer, error, pg_new, and output rounding (combinational from y_val_r)
    // ------------------------------------------------------------------------
    wire signed [3:0]  train_lv    = p6_train_bit ? 4'sd5 : -4'sd5;
    wire signed [3:0]  ref_lv      = p6_known ? train_lv : slice_lv(y_val_r);
    // ref_q57 = ref_lv << 7, so lower 7 bits of err_raw equal y_val_r[6:0] directly
    wire signed [6:0]  err_hi      = $signed({y_val_r[12], y_val_r[12:7]}) - $signed({{3{ref_lv[3]}}, ref_lv});
    wire signed [13:0] err_raw     = {err_hi, y_val_r[6:0]};
    wire signed [13:0] err_dd      = (err_raw > 14'sd128) ? 14'sd128 :
                                     (err_raw < -14'sd128) ? -14'sd128 : err_raw;
    assign             pg_new      = p6_in_train ? {err_raw, 2'b00} : {{1{err_dd[13]}}, err_dd, 1'b0};

    wire signed [13:0] soft_plus   = $signed({y_val_r[12], y_val_r}) + 14'sd2;
    wire signed [13:0] soft_rnd    = {{2{soft_plus[13]}}, soft_plus[13:2]};
    wire signed [9:0]  soft_out    = sat10(soft_rnd);

    // ------------------------------------------------------------------------
    // Main Sequential Control
    // ------------------------------------------------------------------------
    always @(posedge clk) begin
        if (rst || clr) begin
            state       <= ST_CLEAR;
            clr_u       <= 3'd0;
            pre_cnt     <= 8'd0;
            sym_j       <= 10'd0;
            cyc         <= 3'd0;
            drain_cnt   <= 3'd0;
            pass_phase  <= 2'd2;
            rd_slot     <= 3'd0;
            have_past   <= 1'b0;
            cur_segno   <= 10'sd0;
            cur_field2  <= 1'b0;
            pre_zero_d1 <= 1'b0;

            pg_pend     <= 16'sd0;
            pbank_pend  <= 1'b0;
            pg_valid    <= 1'b0;
            pbank_wr    <= 1'b0;

            a_last      <= 1'b0;
            m_last      <= 1'b0;
            add1_vld    <= 1'b0;
            add2_vld    <= 1'b0;
            add3_vld    <= 1'b0;
            res_vld     <= 1'b0;

            ref_lv_r    <= 4'sd0;
            out_valid   <= 1'b0;
            out_sop     <= 1'b0;
            out_segno   <= 9'd0;
            out_soft    <= 10'sd0;
        end else begin
            // Defaults
            out_valid   <= 1'b0;
            out_sop     <= 1'b0;

            // Pipeline advance
            a_last   <= run_active && (cyc == 3'd7);
            m_last   <= a_last;
            add1_vld <= m_last;
            add2_vld <= add1_vld;
            add3_vld <= add2_vld;
            res_vld  <= add3_vld;

            if (run_active && (cyc == 3'd7)) begin
                p1_known     <= cur_known;
                p1_in_train  <= cur_in_train;
                p1_do_adapt  <= cur_do_adapt;
                p1_pbank_wr  <= pbank_wr;
                p1_emit_out  <= (!cur_in_train) && (!cur_segno[9]);
                p1_is_sym0   <= (sym_j == 10'd0);
                p1_train_bit <= (sym_j < 10'd704) ?
                                (TRAIN_REF_F1[sym_j] ^ (cur_field2 && (sym_j >= 10'd578) && (sym_j < 10'd641))) : 1'b0;
            end
            p2_known <= p1_known; p2_in_train <= p1_in_train; p2_do_adapt <= p1_do_adapt;
            p2_pbank_wr <= p1_pbank_wr; p2_emit_out <= p1_emit_out; p2_is_sym0 <= p1_is_sym0; p2_train_bit <= p1_train_bit;
            p3_known <= p2_known; p3_in_train <= p2_in_train; p3_do_adapt <= p2_do_adapt;
            p3_pbank_wr <= p2_pbank_wr; p3_emit_out <= p2_emit_out; p3_is_sym0 <= p2_is_sym0; p3_train_bit <= p2_train_bit;
            p4_known <= p3_known; p4_in_train <= p3_in_train; p4_do_adapt <= p3_do_adapt;
            p4_pbank_wr <= p3_pbank_wr; p4_emit_out <= p3_emit_out; p4_is_sym0 <= p3_is_sym0; p4_train_bit <= p3_train_bit;
            p5_known <= p4_known; p5_in_train <= p4_in_train; p5_do_adapt <= p4_do_adapt;
            p5_pbank_wr <= p4_pbank_wr; p5_emit_out <= p4_emit_out; p5_is_sym0 <= p4_is_sym0; p5_train_bit <= p4_train_bit;
            p6_known <= p5_known; p6_in_train <= p5_in_train; p6_do_adapt <= p5_do_adapt;
            p6_pbank_wr <= p5_pbank_wr; p6_emit_out <= p5_emit_out; p6_is_sym0 <= p5_is_sym0; p6_train_bit <= p5_train_bit;

            // Result capture (T + 13 = T_{j+1} + 5)
            if (res_vld) begin
                ref_lv_r <= ref_lv;
                if (p6_emit_out) begin
                    out_valid <= 1'b1;
                    out_sop   <= p6_is_sym0;
                    out_segno <= cur_segno[8:0];
                    out_soft  <= soft_out;
                end
            end

            // Pending gradient update: if upd_start consumed pg_eff right now, clear pg_valid;
            // otherwise if res_vld produced a new adapting gradient, save it for the next adapt.
            if (upd_start) begin
                pg_pend  <= 16'sd0;
                pg_valid <= 1'b0;
            end else if (use_new_pg) begin
                pg_pend    <= pg_new;
                pbank_pend <= p6_pbank_wr;
                pg_valid   <= 1'b1;
            end

            // Main FSM
            case (state)
                ST_CLEAR: begin
                    if (clr_u == 3'd7) begin
                        state <= ST_IDLE;
                    end else begin
                        clr_u <= clr_u + 3'd1;
                    end
                end

                ST_IDLE: begin
                    if (seg_cnt >= 4'd2) begin
                        cur_segno  <= slot_segno[rd_slot];
                        cur_field2 <= slot_field2[rd_slot];
                        if (slot_segno[rd_slot][9] && slot_found[rd_slot]) begin
                            pass_phase <= 2'd0;
                        end else begin
                            pass_phase <= 2'd2;
                        end
                        pre_cnt     <= 8'd0;
                        pre_zero_d1 <= 1'b0;
                        state       <= ST_PRELOAD;
                    end
                end

                ST_PRELOAD: begin
                    pre_zero_d1 <= (!have_past) && (pre_cnt < 8'd47);
                    if (pre_cnt == 8'd128) begin
                        sym_j <= 10'd0;
                        cyc   <= 3'd0;
                        state <= ST_RUN;
                    end else begin
                        pre_cnt <= pre_cnt + 8'd1;
                    end
                end

                ST_RUN: begin
                    if (cyc == 3'd7) begin
                        if (cur_do_adapt)
                            pbank_wr <= ~pbank_wr;
                        if (sym_j < pass_last_j) begin
                            sym_j <= sym_j + 10'd1;
                            cyc   <= 3'd0;
                        end else begin
                            drain_cnt <= 3'd0;
                            state     <= ST_DRAIN;
                        end
                    end else begin
                        cyc <= cyc + 3'd1;
                    end
                end

                ST_DRAIN: begin
                    if (drain_cnt == 3'd7) begin
                        state <= ST_PASS_NEXT;
                    end else begin
                        drain_cnt <= drain_cnt + 3'd1;
                    end
                end

                ST_PASS_NEXT: begin
                    if (pass_phase == 2'd0) begin
                        pass_phase  <= 2'd1;
                        pre_cnt     <= 8'd0;
                        pre_zero_d1 <= 1'b0;
                        state       <= ST_PRELOAD;
                    end else if (pass_phase == 2'd1) begin
                        pass_phase  <= 2'd2;
                        pre_cnt     <= 8'd0;
                        pre_zero_d1 <= 1'b0;
                        state       <= ST_PRELOAD;
                    end else begin
                        rd_slot     <= rd_slot + 3'd1;
                        have_past   <= 1'b1;
                        state       <= ST_IDLE;
                    end
                end

                default: state <= ST_IDLE;
            endcase
        end
    end

endmodule
