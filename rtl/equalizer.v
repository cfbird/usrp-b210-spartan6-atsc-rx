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
    reg [2:0]  drain_cnt;  // 0..6 drain cycles at end of pass
    reg [1:0]  pass_phase; // 0 = train pass 0, 1 = train pass 1, 2 = main pass

    assign seg_consume = (state == ST_PASS_NEXT) && (pass_phase == 2'd2);

    reg signed [9:0] cur_segno;
    reg              cur_field2;
    reg              pre_zero_d1;

    wire cur_in_train = (pass_phase != 2'd2);
    wire [9:0] pass_last_j = cur_in_train ? 10'd703 : 10'd831;
    wire cur_known    = cur_in_train || (sym_j < 10'd4) || (cur_segno[9] && (sym_j < 10'd704));
    wire cur_do_adapt = cur_in_train || !cur_known;
    wire first_sym    = (sym_j == 10'd0);

    // Virtual address mapping v in [0..958] -> (slot, offset) in in_buf
    wire [9:0]  v_addr    = (state == ST_PRELOAD) ? {2'd0, pre_cnt} : (sym_j + 10'd128);
    wire [2:0]  slot_prev = rd_slot - 3'd1;
    wire [2:0]  slot_next = rd_slot + 3'd1;
    wire        v_is_past = (v_addr < 10'd47);
    wire        v_is_cur  = (v_addr >= 10'd47) && (v_addr < 10'd879);

    always @(*) begin
        in_buf_re = 1'b0;
        if (state == ST_PRELOAD && pre_cnt < 8'd128)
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
    // Shift registers: x_win[0..127] (13-bit) & d_win/d0_win[0..191] (4-bit)
    // ------------------------------------------------------------------------
    reg signed [12:0] x_win  [0:127];
    reg signed [3:0]  d_win  [0:191];
    reg signed [3:0]  d0_win [0:191];

    integer ii;

    // ------------------------------------------------------------------------
    // Delayed LMS state & update controller
    // ------------------------------------------------------------------------
    reg signed [15:0] pg_pend;
    reg               pbank_pend;
    reg               pbank_wr;

    reg               upd_run;
    reg        [2:0]  upd_u;
    reg signed [15:0] upd_pg;
    reg               upd_bank;
    reg               upd_wr_en;
    reg        [2:0]  upd_wr_u;

    wire upd_start = (state == ST_RUN) && (cyc == 3'd5) && cur_do_adapt && (pg_pend != 16'sd0);

    wire w_wr_en = (state == ST_CLEAR) || upd_wr_en;
    wire [2:0] w_wr_addr = (state == ST_CLEAR) ? clr_u : upd_wr_u;
    wire is_clear = (state == ST_CLEAR);

    // Filter pipeline valid / control strobes
    reg m_vld, m_first, m_last;
    reg add1_vld, add2_vld, add3_vld, res_vld, res_d1, res_d2;

    // Metadata travelling from cyc==7 (T+7) -> T+12 (res_vld)
    reg p1_known, p1_in_train, p1_do_adapt, p1_pbank_wr, p1_emit_out, p1_is_sym0, p1_train_bit;
    reg p2_known, p2_in_train, p2_do_adapt, p2_pbank_wr, p2_emit_out, p2_is_sym0, p2_train_bit;
    reg p3_known, p3_in_train, p3_do_adapt, p3_pbank_wr, p3_emit_out, p3_is_sym0, p3_train_bit;
    reg p4_known, p4_in_train, p4_do_adapt, p4_pbank_wr, p4_emit_out, p4_is_sym0, p4_train_bit;
    reg p5_known, p5_in_train, p5_do_adapt, p5_pbank_wr, p5_emit_out, p5_is_sym0, p5_train_bit;

    reg signed [3:0] ref_lv_r;

    // ------------------------------------------------------------------------
    // 16 Feed-Forward Lanes (NF = 128 = 16 x 8) -> 16 filter + 16 update DSPs
    // ------------------------------------------------------------------------
    wire signed [39:0] ff_sum [0:15];
    wire run_active = (state == ST_RUN);
    wire px_we = run_active && cur_do_adapt;

    genvar g;
    generate
        for (g = 0; g < 16; g = g + 1) begin : gen_ff
            (* ram_style = "distributed" *) reg signed [35:0] w_ram  [0:7];
            (* ram_style = "distributed" *) reg signed [12:0] px_ram [0:15];

            // Filter path (MREG + PREG -> 1 DSP48A1)
            wire signed [35:0] w_filt_q = w_ram[cyc];
            wire signed [17:0] tap_w    = sat18(w_filt_q[35:14]);
            reg  signed [12:0] x_mux;
            always @(*) begin
                case (cyc)
                    3'd0: x_mux = x_win[8*g + 0];
                    3'd1: x_mux = x_win[8*g + 1];
                    3'd2: x_mux = x_win[8*g + 2];
                    3'd3: x_mux = x_win[8*g + 3];
                    3'd4: x_mux = x_win[8*g + 4];
                    3'd5: x_mux = x_win[8*g + 5];
                    3'd6: x_mux = x_win[8*g + 6];
                    default: x_mux = x_win[8*g + 7];
                endcase
            end

            (* use_dsp48 = "yes" *) reg signed [30:0] fm_r;
            (* use_dsp48 = "yes" *) reg signed [39:0] fp_r;

            always @(posedge clk) begin
                if (run_active)
                    fm_r <= x_mux * tap_w;
                if (m_vld) begin
                    if (m_first)
                        fp_r <= {{9{fm_r[30]}}, fm_r};
                    else
                        fp_r <= fp_r + {{9{fm_r[30]}}, fm_r};
                end
            end
            assign ff_sum[g] = fp_r;

            // Update path (MREG + C-M -> 1 DSP48A1)
            wire signed [12:0] px_rd_q = px_ram[{upd_bank, upd_u}];
            wire signed [35:0] w_upd_q = w_ram[upd_u];

            (* use_dsp48 = "yes" *) reg signed [28:0] um_r;
            reg signed [35:0] uc_r;
            wire signed [35:0] w_sub = uc_r - {{7{um_r[28]}}, um_r};
            wire signed [35:0] w_init_val = ((g == 5) && (clr_u == 3'd7)) ? 36'sd1073741824 : 36'sd0;

            always @(posedge clk) begin
                if (px_we)
                    px_ram[{pbank_wr, cyc}] <= x_mux;
                if (upd_run) begin
                    um_r <= upd_pg * px_rd_q;
                    uc_r <= w_upd_q;
                end
                if (w_wr_en)
                    w_ram[w_wr_addr] <= is_clear ? w_init_val : w_sub;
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
            (* ram_style = "distributed" *) reg signed [35:0] b_ram  [0:7];
            (* ram_style = "distributed" *) reg signed [3:0]  pd_ram [0:15];

            wire signed [35:0] b_filt_q = b_ram[cyc];
            wire signed [17:0] tap_b    = sat18(b_filt_q[35:14]);
            reg  signed [3:0]  d_mux;
            always @(*) begin
                case (cyc)
                    3'd0: d_mux = first_sym ? d_win[8*g + 7] : d_win[8*g + 6];
                    3'd1: d_mux = first_sym ? d_win[8*g + 6] : d_win[8*g + 5];
                    3'd2: d_mux = first_sym ? d_win[8*g + 5] : d_win[8*g + 4];
                    3'd3: d_mux = first_sym ? d_win[8*g + 4] : d_win[8*g + 3];
                    3'd4: d_mux = first_sym ? d_win[8*g + 3] : d_win[8*g + 2];
                    3'd5: d_mux = first_sym ? d_win[8*g + 2] : d_win[8*g + 1];
                    3'd6: d_mux = first_sym ? d_win[8*g + 1] : d_win[8*g + 0];
                    default: d_mux = d_win[8*g + 0]; // shifted by cyc==6->7 when !first_sym
                endcase
            end

            (* use_dsp48 = "yes" *) reg signed [21:0] bm_r;
            (* use_dsp48 = "yes" *) reg signed [32:0] bp_r;

            always @(posedge clk) begin
                if (run_active)
                    bm_r <= d_mux * tap_b;
                if (m_vld) begin
                    if (m_first)
                        bp_r <= {{11{bm_r[21]}}, bm_r};
                    else
                        bp_r <= bp_r + {{11{bm_r[21]}}, bm_r};
                end
            end
            // Multiply accumulated FB sum by 128 (<< 7)
            assign fb_sum[g] = {bp_r, 7'd0};

            // Update path: b[k] -= pg * (pd_lv << 7)
            wire signed [3:0]  pd_rd_q  = pd_ram[{upd_bank, upd_u}];
            wire signed [10:0] pd_q57   = {pd_rd_q, 7'd0};
            wire signed [35:0] b_upd_q  = b_ram[upd_u];

            (* use_dsp48 = "yes" *) reg signed [26:0] bum_r;
            reg signed [35:0] buc_r;
            wire signed [35:0] b_sub = buc_r - {{9{bum_r[26]}}, bum_r};

            always @(posedge clk) begin
                if (px_we)
                    pd_ram[{pbank_wr, cyc}] <= d_mux;
                if (upd_run) begin
                    bum_r <= upd_pg * pd_q57;
                    buc_r <= b_upd_q;
                end
                if (w_wr_en)
                    b_ram[w_wr_addr] <= is_clear ? 36'sd0 : b_sub;
            end
        end
    endgenerate

    // ------------------------------------------------------------------------
    // 3-Stage Registered Adder Tree (40 lanes -> 10 -> 3 -> 1)
    // ------------------------------------------------------------------------
    reg signed [39:0] s1_ff [0:3];
    reg signed [39:0] s1_fb [0:5];
    reg signed [39:0] s2_0, s2_1, s2_2;
    reg signed [39:0] a_reg;

    always @(posedge clk) begin
        // Stage 1 (T + 9)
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

        // Stage 2 (T + 10)
        s2_0 <= s1_ff[0] + s1_ff[1] + s1_ff[2] + s1_ff[3];
        s2_1 <= s1_fb[0] + s1_fb[1] + s1_fb[2];
        s2_2 <= s1_fb[3] + s1_fb[4] + s1_fb[5];

        // Stage 3 (T + 11)
        a_reg <= s2_0 + s2_1 + s2_2;
    end

    // ------------------------------------------------------------------------
    // Slicer, error, pg_new, and output rounding (combinational from a_reg)
    // ------------------------------------------------------------------------
    wire signed [39:0] a_plus_half = a_reg + 40'sd32768;
    wire signed [23:0] y_rnd       = a_plus_half[39:16];
    wire signed [12:0] y_val       = sat13(y_rnd);

    wire signed [3:0]  train_lv    = p5_train_bit ? 4'sd5 : -4'sd5;
    wire signed [3:0]  ref_lv      = p5_known ? train_lv : slice_lv(y_val);
    wire signed [12:0] ref_q57     = {ref_lv[3], ref_lv[3], ref_lv, 7'd0};

    wire signed [13:0] err_raw     = $signed({y_val[12], y_val}) - $signed({ref_q57[12], ref_q57});
    wire signed [13:0] err_dd      = (err_raw > 14'sd128) ? 14'sd128 :
                                     (err_raw < -14'sd128) ? -14'sd128 : err_raw;
    wire signed [15:0] pg_new      = p5_in_train ? {err_raw, 2'b00} : {{1{err_dd[13]}}, err_dd, 1'b0};

    wire signed [13:0] soft_plus   = $signed({y_val[12], y_val}) + 14'sd2;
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
            pbank_wr    <= 1'b0;
            upd_run     <= 1'b0;
            upd_u       <= 3'd0;
            upd_pg      <= 16'sd0;
            upd_bank    <= 1'b0;
            upd_wr_en   <= 1'b0;
            upd_wr_u    <= 3'd0;

            m_vld       <= 1'b0;
            m_first     <= 1'b0;
            m_last      <= 1'b0;
            add1_vld    <= 1'b0;
            add2_vld    <= 1'b0;
            add3_vld    <= 1'b0;
            res_vld     <= 1'b0;
            res_d1      <= 1'b0;
            res_d2      <= 1'b0;

            ref_lv_r    <= 4'sd0;
            out_valid   <= 1'b0;
            out_sop     <= 1'b0;
            out_segno   <= 9'd0;
            out_soft    <= 10'sd0;

            for (ii = 0; ii < 192; ii = ii + 1) begin
                d_win[ii]  <= 4'sd0;
                d0_win[ii] <= 4'sd0;
            end
        end else begin
            // Defaults
            out_valid   <= 1'b0;
            out_sop     <= 1'b0;

            // Pipeline advance
            m_vld    <= run_active;
            m_first  <= run_active && (cyc == 3'd0);
            m_last   <= run_active && (cyc == 3'd7);
            add1_vld <= m_last;
            add2_vld <= add1_vld;
            add3_vld <= add2_vld;
            res_vld  <= add3_vld;
            res_d1   <= res_vld;
            res_d2   <= res_d1;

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

            // Result capture (T + 12)
            if (res_vld) begin
                ref_lv_r <= ref_lv;
                if (p5_do_adapt) begin
                    pg_pend    <= pg_new;
                    pbank_pend <= p5_pbank_wr;
                end
                if (p5_emit_out) begin
                    out_valid <= 1'b1;
                    out_sop   <= p5_is_sym0;
                    out_segno <= cur_segno[8:0];
                    out_soft  <= soft_out;
                end
            end

            // Decision shift register push (T + 14 = T_{j+1} + 6)
            if (res_d2) begin
                d_win[0] <= ref_lv_r;
                for (ii = 1; ii < 192; ii = ii + 1)
                    d_win[ii] <= d_win[ii - 1];
            end

            // Update engine control (fully registered: upd_start at cyc==5 latches u=0 for cyc==6..13)
            upd_wr_en <= upd_run;
            upd_wr_u  <= upd_u;
            if (upd_start) begin
                upd_run  <= 1'b1;
                upd_u    <= 3'd0;
                upd_pg   <= pg_pend;
                upd_bank <= pbank_pend;
            end else if (upd_run) begin
                if (upd_u == 3'd7)
                    upd_run <= 1'b0;
                else
                    upd_u <= upd_u + 3'd1;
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
                            for (ii = 0; ii < 192; ii = ii + 1)
                                d0_win[ii] <= d_win[ii];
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
                    if (pre_cnt > 8'd0) begin
                        for (ii = 0; ii < 127; ii = ii + 1)
                            x_win[ii] <= x_win[ii + 1];
                        x_win[127] <= pre_zero_d1 ? 13'sd0 : in_buf_q;
                    end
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
                            for (ii = 0; ii < 127; ii = ii + 1)
                                x_win[ii] <= x_win[ii + 1];
                            x_win[127] <= in_buf_q;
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
                        for (ii = 0; ii < 192; ii = ii + 1)
                            d_win[ii] <= d0_win[ii];
                        pass_phase  <= 2'd1;
                        pre_cnt     <= 8'd0;
                        pre_zero_d1 <= 1'b0;
                        state       <= ST_PRELOAD;
                    end else if (pass_phase == 2'd1) begin
                        for (ii = 0; ii < 192; ii = ii + 1)
                            d_win[ii] <= d0_win[ii];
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
