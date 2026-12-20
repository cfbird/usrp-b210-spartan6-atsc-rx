// 52-branch convolutional byte deinterleaver (M=4) + 156-byte alignment delay.  model/backend.h Deint.
// Input bytes must be >= 6 clocks apart.
`timescale 1ns/1ps
module deint (
    input  wire       clk, rst,
    input  wire       in_valid, in_first,
    input  wire [8:0] in_segno,
    input  wire [7:0] in_data,
    output reg        out_valid, out_first,
    output reg        out_tag,            // this segment is number 0 after the deinterleaver delay
    output reg  [7:0] out_data
);
    (* ram_style = "block" *) reg [7:0] br [0:8191];
    (* ram_style = "block" *) reg [7:0] al [0:255];
    reg [7:0] ptr [0:51];
    integer i;
    // synthesis translate_off   (FPGA RAM powers up zero)
    initial begin
        for (i = 0; i < 8192; i = i + 1) br[i] = 8'd0;
        for (i = 0; i < 256; i = i + 1) al[i] = 8'd0;
        for (i = 0; i < 52; i = i + 1) ptr[i] = 8'd0;
    end
    // synthesis translate_on

    reg [5:0]  com;
    reg [12:0] base;                      // start of branch `com`
    reg [7:0]  depth;                     // (51 - com) * 4
    wire       restart = in_first && in_segno == 9'd0;
    reg        v0, v1, v2, v3, f0, f1, f2, f3;
    reg [5:0]  c0;  reg [12:0] b0;  reg [7:0] dp0, dp1, din0, din1, p0;
    reg [12:0] a0;  reg [7:0] brq, alq, v2d;
    reg [7:0]  ap;
    reg        tag_hold;

    always @(posedge clk) begin
        v0 <= in_valid && !rst; f0 <= in_first;
        if (rst) begin com <= 0; base <= 0; depth <= 8'd204; end
        else if (in_valid) begin
            c0 <= restart ? 6'd0 : com; b0 <= restart ? 13'd0 : base; dp0 <= restart ? 8'd204 : depth;
            din0 <= in_data;
            if (restart) begin com <= 6'd1; base <= 13'd204; depth <= 8'd200; end
            else if (com == 6'd51) begin com <= 0; base <= 0; depth <= 8'd204; end
            else begin com <= com + 1'b1; base <= base + depth; depth <= depth - 8'd4; end
        end
        if (in_valid && in_first) tag_hold <= (in_segno == 9'd52);   // (segno - 52) mod 312 == 0
    end

    always @(posedge clk) begin                      // branch address
        v1 <= v0 && !rst; f1 <= f0; din1 <= din0; dp1 <= dp0;
        p0 <= ptr[c0]; a0 <= b0 + ptr[c0];
        if (v0 && dp0 != 0) ptr[c0] <= (ptr[c0] == dp0 - 1'b1) ? 8'd0 : ptr[c0] + 1'b1;
    end
    always @(posedge clk) begin                      // branch read-first
        v2 <= v1 && !rst; f2 <= f1; v2d <= din1;
        if (v1 && dp1 != 0) begin brq <= br[a0]; br[a0] <= din1; end
    end
    reg pass2;
    always @(posedge clk) pass2 <= (dp1 == 0);
    wire [7:0] stage = pass2 ? v2d : brq;
    always @(posedge clk) begin                      // alignment delay, read-first
        v3 <= v2 && !rst; f3 <= f2;
        if (rst) ap <= 0;
        else if (v2) ap <= ap == 8'd155 ? 8'd0 : ap + 1'b1;
    end
    always @(posedge clk) if (v2) begin alq <= al[ap]; al[ap] <= stage; end   // own block so XST infers BRAM
    always @(posedge clk) begin
        out_valid <= v3 && !rst; out_first <= v3 && f3 && !rst; out_data <= alq;
        if (v3 && f3) out_tag <= tag_hold;
    end
endmodule
