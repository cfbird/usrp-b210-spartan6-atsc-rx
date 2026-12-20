// 12-way ATSC trellis decoder (register exchange, depth 32) + 797-deep branch FIFOs + output reorder.
// Bit-exact with model/backend.h TrellisMux.  Symbols must be >= 8 clocks apart.
`timescale 1ns/1ps
module trellis_dec #(parameter BYTE_CLKS = 6, parameter GAP_CLKS = 5000) (
    input  wire              clk, rst,
    input  wire              in_valid,
    input  wire              in_sop,          // symbol 0 of a segment (segment sync)
    input  wire [8:0]        in_segno,        // data segment number 0..311, sampled with in_sop
    input  wire signed [9:0] in_soft,         // Q4.5
    output reg               out_valid,
    output reg               out_first,       // byte 0 of a 207-byte segment
    output reg  [8:0]        out_segno,
    output reg  [7:0]        out_data
);
    // inputs are registered so front-end routing does not eat into the bookkeeping logic
    reg iv_r, sop_r; reg [8:0] segno_r; reg signed [9:0] soft_r;
    always @(posedge clk) begin iv_r <= in_valid && !rst; sop_r <= in_sop; segno_r <= in_segno; soft_r <= in_soft; end

    // ---------------- position bookkeeping ----------------
    // A missed/short segment or a segno jump loses alignment: drop everything until segment number 0.
    reg       aligned;
    reg [8:0] next_sn;
    reg [9:0]  idx;                            // symbol in segment
    reg [3:0]  seg;                            // segment in 12-segment block
    reg [3:0]  enc;                            // trellis encoder of the current data symbol
    reg [3:0]  r12;  reg [1:0] lane;           // position within a 48-dibit chunk
    reg [3:0]  e0;                             // encoder of the chunk's first dibit
    reg [11:0] base;                           // 12 * chunk
    reg        have_prev, bank;
    reg [8:0]  cur_sn [0:11], prev_sn [0:11], rd_sn [0:11];

    wire       sop_ok  = sop_r && aligned && segno_r == next_sn && idx == 10'd831;
    wire       restart = iv_r && sop_r && segno_r == 9'd0 && !sop_ok;   // start of stream or recovery
    wire       resync  = restart || (iv_r && sop_r && segno_r == 9'd0 && seg != 4'd0);
    wire       is_data = iv_r && !sop_r && aligned && idx >= 10'd3 && idx <= 10'd830;   // idx = previous symbol
    wire [3:0] seg_now = resync ? 4'd0 : seg;
    wire       first_of_chunk = (r12 == 0 && lane == 0);
    wire [3:0] e0_now  = first_of_chunk ? enc : e0;
    wire [4:0] diff    = {1'b0, enc} + 5'd12 - {1'b0, e0_now};
    wire [3:0] slot    = diff >= 5'd12 ? diff - 5'd12 : diff[3:0];
    wire       last_data = is_data && idx == 10'd830;           // this symbol is index 831

    // stage 0 registers
    reg                v0, v1, v2, v3, v4, v5;
    reg signed [9:0]   soft0;
    reg [3:0]          e_s0, e_s1, e_s2, e_s3, e_s4;
    reg [11:0]         byte0, byte1, byte2, byte3, byte4, byte5, byte6;
    reg [1:0]          lane0, lane1, lane2, lane3, lane4, lane5, lane6;
    reg                blk_end0, blk_end1, blk_end2, blk_end3, blk_end4, blk_end5, blk_end6;
    reg                block_done;

    integer i;
    always @(posedge clk) begin
        v0 <= 1'b0; blk_end0 <= 1'b0;
        if (rst) begin
            idx <= 0; seg <= 0; enc <= 0; r12 <= 0; lane <= 0; base <= 0; e0 <= 0; aligned <= 0; next_sn <= 0;
        end else if (iv_r) begin
            if (sop_r) begin
                aligned <= sop_ok || segno_r == 9'd0;
                next_sn <= segno_r == 9'd311 ? 9'd0 : segno_r + 1'b1;
                idx <= 0;
                cur_sn[seg_now] <= segno_r;
                seg <= seg_now;
                enc <= (seg_now == 0 || seg_now == 3 || seg_now == 6 || seg_now == 9) ? 4'd0 :
                       (seg_now == 1 || seg_now == 4 || seg_now == 7 || seg_now == 10) ? 4'd4 : 4'd8;
                if (seg_now == 0) begin r12 <= 0; lane <= 0; base <= 0; end
            end else begin
                if (idx != 10'd1023) idx <= idx + 1'b1;
                if (is_data) begin
                    v0 <= 1'b1; soft0 <= soft_r; e_s0 <= enc;
                    byte0 <= base + {8'd0, slot}; lane0 <= lane; e0 <= e0_now;
                    enc <= enc == 4'd11 ? 4'd0 : enc + 1'b1;
                    if (r12 == 4'd11) begin
                        r12 <= 0; lane <= lane + 1'b1;
                        if (lane == 2'd3) base <= base + 12'd12;
                    end else r12 <= r12 + 1'b1;
                    if (last_data) begin
                        blk_end0 <= (seg == 4'd11);
                        seg <= seg == 4'd11 ? 4'd0 : seg + 1'b1;
                    end
                end
            end
        end
    end

    // ---------------- add-compare-select ----------------
    // state word: {post, tb3, tb2, tb1, tb0, pm3, pm2, pm1, pm0}; normalised metrics stay below 1472 (12 bits)
    (* ram_style = "distributed" *) reg [304:0] smem [0:11];
    // synthesis translate_off   (FPGA RAM powers up zero)
    initial for (i = 0; i < 12; i = i + 1) smem[i] = 305'd0;
    // synthesis translate_on
    reg [304:0] st1, st2, st3;

    function [9:0] dist(input signed [9:0] s, input integer lvl);
        reg signed [11:0] d;
        begin d = s - $signed(lvl[11:0]); dist = d < 0 ? -d : d; end
    endfunction
    reg [9:0] d0, d1, d2, d3, d4, d5, d6, d7;
    always @(posedge clk) begin
        v1 <= v0 && !rst; e_s1 <= e_s0; byte1 <= byte0; lane1 <= lane0; blk_end1 <= blk_end0;
        st1 <= smem[e_s0];
        d0 <= dist(soft0, -224); d1 <= dist(soft0, -160); d2 <= dist(soft0, -96); d3 <= dist(soft0, -32);
        d4 <= dist(soft0,  32);  d5 <= dist(soft0,  96);  d6 <= dist(soft0, 160); d7 <= dist(soft0, 224);
    end

    wire [11:0] pm0 = st1[0 +: 12], pm1 = st1[12 +: 12], pm2 = st1[24 +: 12], pm3 = st1[36 +: 12];
    // {symbol[1:0], metric[11:0]}; strict "<" keeps the lowest symbol on ties
    function [13:0] acs(input [11:0] c0, input [11:0] c1, input [11:0] c2, input [11:0] c3);
        reg [13:0] a, b;
        begin
            a = (c1 < c0) ? {2'd1, c1} : {2'd0, c0};
            b = (c3 < c2) ? {2'd3, c3} : {2'd2, c2};
            acs = (b[11:0] < a[11:0]) ? b : a;
        end
    endfunction
    reg [13:0] a0, a1, a2, a3;
    always @(posedge clk) begin
        v2 <= v1 && !rst; e_s2 <= e_s1; byte2 <= byte1; lane2 <= lane1; blk_end2 <= blk_end1; st2 <= st1;
        a0 <= acs(pm0 + d0, pm2 + d2, pm0 + d4, pm2 + d6);
        a1 <= acs(pm2 + d0, pm0 + d2, pm2 + d4, pm0 + d6);
        a2 <= acs(pm1 + d1, pm3 + d3, pm1 + d5, pm3 + d7);
        a3 <= acs(pm3 + d1, pm1 + d3, pm3 + d5, pm1 + d7);
    end

    // predecessor of state s via symbol k
    function [63:0] ptb(input [304:0] st, input [1:0] p);
        case (p) 2'd0: ptb = st[48 +: 64]; 2'd1: ptb = st[112 +: 64]; 2'd2: ptb = st[176 +: 64]; default: ptb = st[240 +: 64]; endcase
    endfunction
    wire [1:0] p0 = a0[12] ? 2'd2 : 2'd0, p1 = a1[12] ? 2'd0 : 2'd2,
               p2 = a2[12] ? 2'd3 : 2'd1, p3 = a3[12] ? 2'd1 : 2'd3;
    wire [63:0] o0 = ptb(st2, p0), o1 = ptb(st2, p1), o2 = ptb(st2, p2), o3 = ptb(st2, p3);
    // best state: "<=" so the highest state wins ties
    wire        s01 = a1[11:0] <= a0[11:0], s23 = a3[11:0] <= a2[11:0];
    wire [11:0] m01 = s01 ? a1[11:0] : a0[11:0], m23 = s23 ? a3[11:0] : a2[11:0];
    wire        hi  = m23 <= m01;

    reg [63:0] n0, n1, n2, n3;
    reg [11:0] bm;
    reg [1:0]  best;
    reg        post3;
    always @(posedge clk) begin
        v3 <= v2 && !rst; e_s3 <= e_s2; byte3 <= byte2; lane3 <= lane2; blk_end3 <= blk_end2;
        n0 <= {a0[13:12], o0[63:2]}; n1 <= {a1[13:12], o1[63:2]};
        n2 <= {a2[13:12], o2[63:2]}; n3 <= {a3[13:12], o3[63:2]};
        bm <= hi ? m23 : m01;
        best <= hi ? {1'b1, s23} : {1'b0, s01};
        post3 <= st2[304];
        st3 <= {257'd0, a3[11:0], a2[11:0], a1[11:0], a0[11:0]};   // metrics before normalising
    end

    wire [63:0] nb = best == 0 ? n0 : best == 1 ? n1 : best == 2 ? n2 : n3;
    wire        y2 = nb[1];
    reg  [1:0]  dibit4;
    always @(posedge clk) begin
        v4 <= v3 && !rst; e_s4 <= e_s3; byte4 <= byte3; lane4 <= lane3; blk_end4 <= blk_end3;
        if (v3) begin
            smem[e_s3] <= {y2, n3, n2, n1, n0,
                           st3[36 +: 12] - bm, st3[24 +: 12] - bm, st3[12 +: 12] - bm, st3[0 +: 12] - bm};
            dibit4 <= {y2 ^ post3, nb[0]};
        end
    end

    // ---------------- per-encoder FIFO (797) : read old, write new ----------------
    (* ram_style = "block" *) reg [1:0] fmem [0:12*1024-1];
    // synthesis translate_off   (FPGA RAM powers up zero)
    initial for (i = 0; i < 12*1024; i = i + 1) fmem[i] = 2'd0;
    // synthesis translate_on
    reg [9:0] fptr [0:11];
    // synthesis translate_off   (FPGA RAM powers up zero)
    initial for (i = 0; i < 12; i = i + 1) fptr[i] = 10'd0;
    // synthesis translate_on
    reg [1:0] fq;
    wire [13:0] faddr = {e_s4, fptr[e_s4]};
    always @(posedge clk) begin
        v5 <= v4 && !rst; byte5 <= byte4; lane5 <= lane4; blk_end5 <= blk_end4;
        if (v4) begin
            fq <= fmem[faddr];
            fmem[faddr] <= dibit4;
            fptr[e_s4] <= fptr[e_s4] == 10'd796 ? 10'd0 : fptr[e_s4] + 1'b1;
        end
    end

    // ---------------- reorder buffer: one 2-bit RAM per dibit lane ----------------
    reg         bank6;
    reg  [12:0] raddr;
    wire [7:0]  rq;
    always @(posedge clk) begin
        block_done <= 1'b0;
        if (rst) bank <= 1'b0;
        else if (v5 && blk_end5) begin bank <= ~bank; block_done <= 1'b1; bank6 <= bank; end
    end
    genvar g;
    generate for (g = 0; g < 4; g = g + 1) begin : lanes
        (* ram_style = "block" *) reg [1:0] m [0:8191];
        reg [1:0] q;
        always @(posedge clk) begin
            if (v5 && lane5 == g) m[{bank, byte5}] <= fq;
            if (busy) q <= m[raddr];   // never read the bank being written
        end
        assign rq[7 - 2*g -: 2] = q;        // lane 0 = bits 7:6
    end endgenerate

    // segment numbers: the data leaving now belongs to the previous block
    always @(posedge clk) begin
        if (rst || resync) have_prev <= 1'b0;
        else if (v0 && blk_end0) begin
            have_prev <= 1'b1;
            for (i = 0; i < 12; i = i + 1) begin prev_sn[i] <= cur_sn[i]; if (have_prev) rd_sn[i] <= prev_sn[i]; end
        end
    end
    reg emit_ok;
    always @(posedge clk) if (v0 && blk_end0) emit_ok <= have_prev;

    // ---------------- paced read-out ----------------
    reg         busy;
    reg [7:0]   col;  reg [3:0] rseg;
    reg [13:0]  wait_cnt;
    reg         rd1; reg first1; reg [8:0] sn1;
    always @(posedge clk) begin
        rd1 <= 1'b0; out_valid <= 1'b0; out_first <= 1'b0;
        if (rst) begin busy <= 1'b0; wait_cnt <= 0; raddr <= 13'h1000; end
        else if (block_done && emit_ok) begin
            busy <= 1'b1; col <= 0; rseg <= 0; wait_cnt <= 0; raddr <= {bank6, 12'd0};
        end else if (busy) begin
            if (wait_cnt != 0) wait_cnt <= wait_cnt - 1'b1;
            else begin
                rd1 <= 1'b1; first1 <= (col == 0); sn1 <= rd_sn[rseg];
                if (col == 8'd206) begin
                    col <= 0; wait_cnt <= GAP_CLKS;
                    if (rseg == 4'd11) busy <= 1'b0; else rseg <= rseg + 1'b1;
                end else begin col <= col + 1'b1; wait_cnt <= BYTE_CLKS - 1; end
            end
        end
        if (rd1 && !rst) begin
            out_valid <= 1'b1; out_first <= first1; out_segno <= sn1; out_data <= rq;
            raddr <= raddr + 1'b1;
        end
    end
endmodule
