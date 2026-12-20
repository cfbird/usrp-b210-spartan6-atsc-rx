// Pilot DC removal and AGC to mean |y| = 4.0 (Q5.7).  model/frontend.h DcAgc.  Samples >= 4 clocks apart.
`timescale 1ns/1ps
module dcagc (
    input wire clk, rst, clr,
    input wire in_valid, input wire signed [17:0] in_data,
    output reg out_valid, output reg signed [12:0] out_data
);
    wire clear = rst || clr;
    reg signed [31:0] dc; reg signed [31:0] gain, pend;
    wire signed [31:0] dc_n = dc + in_data - (dc >>> 12);
    reg v1, v2, v3, v4; reg signed [17:0] y;
    wire signed [31:0] dn_s = $signed(dc_n) >>> 12;
    wire signed [31:0] yw = $signed(in_data) - dn_s;
    always @(posedge clk) begin
        v1 <= in_valid && !clear;
        if (clear) dc <= 0;
        else if (in_valid) begin dc <= dc_n; y <= yw > 32'sd131071 ? 18'sd131071 : yw < -32'sd131072 ? -18'sd131072 : yw[17:0]; end
    end
    // gain[31:0] is positive: split into two 18x18 multiplies
    reg signed [35:0] mlo, mhi; reg signed [50:0] prod;
    always @(posedge clk) begin
        v2 <= v1 && !clear; mlo <= y * $signed({1'b0, gain[16:0]}); mhi <= y * $signed({3'b000, gain[31:17]});
        v3 <= v2 && !clear; prod <= $signed({mhi[33:0], 17'd0}) + $signed({{15{mlo[35]}}, mlo});
    end
    wire signed [50:0] pr = (prod + 51'sd32768) >>> 16;
    wire signed [12:0] o = pr > 51'sd4095 ? 13'sd4095 : pr < -51'sd4096 ? -13'sd4096 : pr[12:0];
    reg signed [13:0] diff; reg signed [15:0] g16;
    wire signed [13:0] ow = {o[12], o};
    wire signed [13:0] ao = ow < 0 ? -ow : ow;
    always @(posedge clk) begin
        v4 <= v3 && !clear;
        out_valid <= v3 && !clear;
        if (v3) begin out_data <= o; diff <= 14'sd512 - ao; g16 <= gain[31:16] != 0 ? $signed(gain[31:16]) : 16'sd1; end
    end
    wire signed [29:0] dg = diff * g16;
    wire signed [31:0] dgs = $signed({{2{dg[29]}}, dg}) >>> 6;
    wire signed [31:0] gsum = gain + pend;
    always @(posedge clk) begin
        if (clear) begin gain <= 32'sd1048576; pend <= 0; end
        else if (v4) begin
            gain <= gsum < 32'sd256 ? 32'sd256 : gsum > 32'sd1073741824 ? 32'sd1073741824 : gsum;
            pend <= dgs;
        end
    end
endmodule
