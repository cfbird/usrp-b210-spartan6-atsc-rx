// One channel of the 65-tap symmetric matched filter, 9 DSPs folded by 4.  model/frontend.h Rrc.
// Input samples must be >= 4 clocks apart.
`timescale 1ns/1ps
module rrc_fir (
    input wire clk, rst,
    input wire in_valid, input wire signed [15:0] in_data,
    output reg out_valid, output reg signed [17:0] out_data
);
    reg signed [15:0] x [0:64];
    integer k;
    // synthesis translate_off
    initial for (k = 0; k < 65; k = k + 1) x[k] = 0;
    // synthesis translate_on
    always @(posedge clk)
        if (rst) for (k = 0; k < 65; k = k + 1) x[k] <= 16'sd0;   // history must not survive a reset
        else if (in_valid) begin
            x[0] <= in_data;
            for (k = 1; k < 65; k = k + 1) x[k] <= x[k-1];
        end
    reg [1:0] ph; reg run;
    always @(posedge clk) begin
        if (rst) begin run <= 0; ph <= 0; end
        else if (in_valid) begin run <= 1; ph <= 0; end
        else if (run) begin ph <= ph + 1'b1; if (ph == 2'd3) run <= 0; end
    end
    function signed [17:0] coef(input integer n);
        case (n)
`include "rrc_coef.vh"
            default: coef = 0;
        endcase
    endfunction
    // pipeline: operands -> pre-add -> multiply -> accumulate
    reg v1, v2, v3, l1, l2, l3, f1, f2, f3;
    wire first = run && ph == 0, last = run && ph == 3;
    always @(posedge clk) begin
        v1 <= run && !rst; f1 <= first; l1 <= last;
        v2 <= v1 && !rst;  f2 <= f1;    l2 <= l1;
        v3 <= v2 && !rst;  f3 <= f2;    l3 <= l2;
    end
    wire signed [39:0] acc [0:8];
    genvar u;
    generate for (u = 0; u < 9; u = u + 1) begin : mac
        wire [5:0] n = 4*u + ph;                 // tap index 0..35
        wire signed [15:0] a = n <= 6'd32 ? x[n] : 16'sd0;
        wire signed [15:0] b = n <  6'd32 ? x[64 - n] : 16'sd0;
        reg signed [17:0] c [0:3];
        initial begin c[0] = coef(4*u); c[1] = coef(4*u+1); c[2] = coef(4*u+2); c[3] = coef(4*u+3); end
        reg signed [15:0] ar, br; reg signed [16:0] pre; reg signed [17:0] cr, cr2; reg signed [34:0] m; reg signed [39:0] s;
        always @(posedge clk) begin
            ar <= a; br <= b; cr <= c[ph];
            pre <= ar + br; cr2 <= cr;
            m <= pre * cr2;
            if (v3) s <= f3 ? m : s + m;
        end
        assign acc[u] = s;
    end endgenerate
    // fabric adder tree, one level per clock (XST otherwise builds an unregistered DSP chain)
    reg d1, d2, d3, d4, d5;
    reg signed [39:0] h [0:8];
    (* use_dsp48 = "no" *) reg signed [39:0] t0, t1, t2, u0, total;
    reg signed [39:0] t2d;
    wire signed [39:0] rn = (total + 40'sd16384) >>> 15;
    integer j;
    always @(posedge clk) begin
        d1 <= v3 && l3 && !rst; d2 <= d1 && !rst; d3 <= d2 && !rst; d4 <= d3 && !rst; d5 <= d4 && !rst;
        if (d1) begin h[0] <= acc[0]; h[1] <= acc[1]; h[2] <= acc[2]; h[3] <= acc[3]; h[4] <= acc[4];
                      h[5] <= acc[5]; h[6] <= acc[6]; h[7] <= acc[7]; h[8] <= acc[8]; end
        t0 <= h[0] + h[1] + h[2]; t1 <= h[3] + h[4] + h[5]; t2 <= h[6] + h[7] + h[8];
        u0 <= t0 + t1; t2d <= t2;
        total <= u0 + t2d;
        out_valid <= d5 && !rst;
        if (d5) out_data <= rn > 40'sd131071 ? 18'sd131071 : rn < -40'sd131072 ? -18'sd131072 : rn[17:0];
    end
endmodule
