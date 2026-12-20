// Field sync detector with flywheel; buffers one segment.  model/frontend.h FieldSync.
`timescale 1ns/1ps
module field_sync (
    input wire clk, rst, clr,
    input wire in_valid, in_sop, input wire signed [12:0] in_sym,
    output reg out_valid, out_sop, output reg signed [12:0] out_sym,
    output reg signed [9:0] out_segno,      // -1 = field sync segment
    output reg out_field2, out_found,
    output reg seg_done, seg_ok, fs_seen    // one pulse per input segment: was it passed on / real field sync
);
    wire clear = rst || clr;
    reg pn511 [0:511]; reg pn63 [0:63];
`include "pn_init.vh"
    (* ram_style = "block" *) reg signed [12:0] buff [0:2047];
    integer k;
    // synthesis translate_off
    initial for (k = 0; k < 2048; k = k + 1) buff[k] = 0;
    // synthesis translate_on
    reg wbank; reg [9:0] wa; reg [6:0] e511, e63;
    wire [9:0] idx = in_sop ? 10'd0 : wa;
    wire bit_s = !in_sym[12];
    wire [9:0] j511 = idx - 10'd4, j63 = idx - 10'd578;
    reg done;
    always @(posedge clk) begin
        done <= 1'b0;
        if (clear) wa <= 0;
        else if (in_valid) begin
            buff[{wbank, idx}] <= in_sym;
            wa <= idx + 1'b1;
            if (in_sop) begin e511 <= 0; e63 <= 0; end
            if (idx >= 10'd4 && idx <= 10'd514 && (bit_s ^ pn511[j511[8:0]]) && e511 != 7'd127) e511 <= e511 + 1'b1;
            if (idx >= 10'd578 && idx <= 10'd640 && (bit_s ^ pn63[j63[5:0]])) e63 <= e63 + 1'b1;
            if (idx == 10'd831) done <= 1'b1;
        end
    end
    // flywheel
    wire hit1 = e511 < 7'd90 && e63 <= 7'd16, hit2 = e511 < 7'd90 && e63 >= 7'd47, hit = hit1 || hit2;
    reg [1:0] field; reg signed [9:0] seg; reg [3:0] misses;
    reg start; reg rbank;
    wire expired = !hit && field != 0 && seg > 10'sd312;
    wire give_up = expired && misses >= 4'd4;
    wire [1:0] field_n = hit1 ? 2'd1 : hit2 ? 2'd2 : give_up ? 2'd0 : expired ? (2'd3 - field) : field;
    wire signed [9:0] seg_n = (hit || (expired && !give_up)) ? -10'sd1 : seg;
    always @(posedge clk) begin
        start <= 1'b0; seg_done <= 1'b0;
        if (clear) begin field <= 0; seg <= 0; misses <= 4'd15; seg_ok <= 0; fs_seen <= 0; wbank <= 0; end
        else if (done) begin
            wbank <= !wbank; rbank <= wbank; seg_done <= 1'b1; fs_seen <= hit;
            if (hit) misses <= 0; else if (expired && misses != 4'd15) misses <= misses + 1'b1;
            field <= field_n;
            if (field_n != 0) begin
                out_segno <= seg_n; out_field2 <= field_n == 2'd2; out_found <= hit;
                seg <= seg_n + 1'b1; start <= 1'b1; seg_ok <= 1'b1;
            end else begin seg_ok <= 1'b0; if (!give_up) seg <= seg_n; end
        end
    end
    // read-out, one symbol per 4 clocks
    reg run; reg [9:0] ra; reg [1:0] ph; reg signed [12:0] q; reg r1v, first;
    always @(posedge clk) if (run) q <= buff[{rbank, ra}];    // only the finished bank is ever read
    always @(posedge clk) begin
        r1v <= 1'b0; out_valid <= 1'b0; out_sop <= 1'b0;
        if (clear) run <= 0;
        else if (start) begin run <= 1; ra <= 0; ph <= 0; end
        else if (run) begin
            ph <= ph + 1'b1;
            if (ph == 2'd1) begin r1v <= 1'b1; first <= ra == 0; end
            if (ph == 2'd3) begin if (ra == 10'd831) run <= 0; else ra <= ra + 1'b1; end
        end
        if (r1v && !clear) begin out_valid <= 1'b1; out_sop <= first; out_sym <= q; end
    end
endmodule
