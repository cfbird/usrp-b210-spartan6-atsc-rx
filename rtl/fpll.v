// Pilot carrier loop, real output.  model/frontend.h Fpll (CORDIC phase detector, loop delay 8 samples).
// Samples >= 4 clocks apart.
`timescale 1ns/1ps
module fpll (
    input wire clk, rst, clr,
    input wire narrow,                                   // narrow loop once field sync is seen
    input wire in_valid, input wire signed [17:0] in_i, in_q,
    output reg out_valid, output reg signed [17:0] out_data
);
    reg signed [15:0] sintab [0:4095];
`include "sintab_init.vh"
    reg [31:0] ph, ftw;
    reg signed [15:0] sn, cs; reg signed [17:0] i0, q0;
    // error delay line: CORDIC results queue up, each input sample consumes one (8 zeros preloaded)
    reg signed [15:0] eq_ [0:15]; reg [3:0] ewp, erp;
    reg [3:0] ffill;
    reg [3:0] nc;                                        // samples consumed since clear, saturating at 8
    wire signed [15:0] err_q = nc == 4'd8 ? eq_[erp] : 16'sd0;   // the first 8 use zero even before the queue is preloaded
    wire signed [15:0] err = err_q > 16'sd16384 ? 16'sd16384 : err_q < -16'sd16384 ? -16'sd16384 : err_q;   // +/- quarter turn
    wire signed [31:0] err32 = {{16{err[15]}}, err};
    // shifts are done in their own signed wires: inside an unsigned expression >>> would shift in zeros
    wire signed [31:0] ki = narrow ? (err32 >>> 6) : (err32 >>> 2);
    wire signed [31:0] kp = narrow ? (err32 <<< 6) : (err32 <<< 8);
    wire [11:0] sa = ph[31:20], ca = ph[31:20] + 12'd1024;
    reg zv;  reg signed [15:0] zout;                     // CORDIC result
    wire clear = rst || clr;
    reg v0, v1, v2, v3, n0, n1, n2;                      // n*: loop width travels with its sample
    always @(posedge clk) begin
        v0 <= in_valid && !clear;
        if (in_valid) begin sn <= sintab[sa]; n0 <= narrow; end
        if (in_valid) begin cs <= sintab[ca]; i0 <= in_i; q0 <= in_q; end
    end
    integer k;
    // loop update over three clocks (the next sample is at least four away)
    reg u1, u2, u3; reg signed [31:0] ki_r, kp_r; reg [31:0] ftw_i;
    wire signed [31:0] off = ftw_i - 32'h2000_0000;
    wire [31:0] ftw_c = off > 32'sd19954000 ? 32'h2000_0000 + 32'd19954000 : off < -32'sd19954000 ? 32'h2000_0000 - 32'd19954000 : ftw_i;
    always @(posedge clk) begin
        u1 <= in_valid && !clear; u2 <= u1 && !clear; u3 <= u2 && !clear;
        if (in_valid) begin ki_r <= ki; kp_r <= kp; end
        if (u1) ftw_i <= ftw - ki_r;
        if (clear) nc <= 0; else if (in_valid && nc != 4'd8) nc <= nc + 1'b1;
        if (clear) begin ph <= 0; ftw <= 32'h2000_0000; erp <= 0; end
        else begin
            if (in_valid) erp <= erp + 1'b1;
            if (u2) ftw <= ftw_c;
            if (u3) ph <= ph + ftw - kp_r;
        end
    end
    // preload eight zeros after a clear (1 per clock), then CORDIC results
    // ONE write statement with muxed data: with two (constant in one branch) XST built a RAM that only stored zeros
    wire filling = ffill != 4'd8;
    wire qwe = !clear && (filling || zv);
    wire signed [15:0] qd = filling ? 16'sd0 : zout;
    always @(posedge clk) if (qwe) eq_[ewp] <= qd;
    always @(posedge clk) begin
        if (clear) begin ewp <= 0; ffill <= 0; end
        else if (qwe) begin ewp <= ewp + 1'b1; if (filling) ffill <= ffill + 1'b1; end
    end
    // complex mix
    reg signed [33:0] m1, m2, m3, m4;
    always @(posedge clk) begin v1 <= v0 && !clear; n1 <= n0; m1 <= i0 * cs; m2 <= q0 * sn; m3 <= i0 * sn; m4 <= q0 * cs; end
    wire signed [34:0] di = m1 - m2, dq = m3 + m4;
    wire signed [34:0] ri = (di + 35'sd16384) >>> 15, rq = (dq + 35'sd16384) >>> 15;
    function signed [17:0] sat18(input signed [34:0] v);
        sat18 = v > 35'sd131071 ? 18'sd131071 : v < -35'sd131072 ? -18'sd131072 : v[17:0];
    endfunction
    reg signed [17:0] mi, mq;
    always @(posedge clk) begin v2 <= v1 && !clear; n2 <= n1; mi <= sat18(ri); mq <= sat18(rq); end
    // pilot filter
    reg signed [35:0] pacc, qacc;
    // explicit sign extension: ISim zero-extended the implicit form
    wire signed [35:0] min_w = {{13{mi[17]}}, mi, 5'd0}, min_n = {{15{mi[17]}}, mi, 3'd0};
    wire signed [35:0] mqn_w = {{13{mq[17]}}, mq, 5'd0}, mqn_n = {{15{mq[17]}}, mq, 3'd0};
    wire signed [35:0] pl_w = pacc >>> 7, pl_n = pacc >>> 9, ql_w = qacc >>> 7, ql_n = qacc >>> 9;
    wire signed [35:0] pinc = n2 ? min_n - pl_n : min_w - pl_w;
    wire signed [35:0] qinc = n2 ? mqn_n - ql_n : mqn_w - ql_w;
    always @(posedge clk) begin
        v3 <= v2 && !clear;
        out_valid <= v2 && !clear; if (v2) out_data <= mi;
        if (clear) begin pacc <= 0; qacc <= 0; end
        else if (v2) begin pacc <= pacc + pinc; qacc <= qacc + qinc; end
    end
    wire signed [30:0] pi = pacc >>> 5, pq = qacc >>> 5;
    // CORDIC: normalise to 20 bits, then 14 vectoring iterations
    wire [30:0] api = pi < 0 ? -pi : pi, apq = pq < 0 ? -pq : pq;
    wire [30:0] mx = api > apq ? api : apq;
    reg v4; reg signed [30:0] pir, pqr; reg [30:0] mxr;
    always @(posedge clk) begin v4 <= v3 && !clear; pir <= pi; pqr <= pq; mxr <= mx; end
    reg [4:0] msb;
    always @* begin msb = 5'd19; for (k = 0; k < 31; k = k + 1) if (mxr[k]) msb = k; end
    wire signed [30:0] xs = msb >= 19 ? pir >>> (msb - 19) : pir <<< (19 - msb);
    wire signed [30:0] ys = msb >= 19 ? pqr >>> (msb - 19) : pqr <<< (19 - msb);
    function signed [23:0] atab(input integer n);
        case (n) 0: atab = 524288; 1: atab = 309505; 2: atab = 163534; 3: atab = 83012; 4: atab = 41667; 5: atab = 20854;
            6: atab = 10430; 7: atab = 5215; 8: atab = 2608; 9: atab = 1304; 10: atab = 652; 11: atab = 326; 12: atab = 163;
            default: atab = 81; endcase
    endfunction
    reg signed [22:0] cx [0:14], cy [0:14]; reg signed [23:0] cz [0:14]; reg [14:0] cv;
    wire signed [22:0] x0 = xs[22:0], y0 = ys[22:0];
    always @(posedge clk) begin
        cv[0] <= v4 && !clear;
        if (x0 < 0) begin cx[0] <= -x0; cy[0] <= -y0; cz[0] <= y0 >= 0 ? 24'sd2097152 : -24'sd2097152; end
        else        begin cx[0] <= x0;  cy[0] <= y0;  cz[0] <= 24'sd0; end
    end
    genvar g;
    generate for (g = 0; g < 14; g = g + 1) begin : rot
        always @(posedge clk) begin
            cv[g+1] <= cv[g] && !clear;
            if (cy[g] >= 0) begin cx[g+1] <= cx[g] + (cy[g] >>> g); cy[g+1] <= cy[g] - (cx[g] >>> g); cz[g+1] <= cz[g] + atab(g); end
            else            begin cx[g+1] <= cx[g] - (cy[g] >>> g); cy[g+1] <= cy[g] + (cx[g] >>> g); cz[g+1] <= cz[g] - atab(g); end
        end
    end endgenerate
    wire signed [23:0] zr = (cz[14] + 24'sd32) >>> 6;
    always @(posedge clk) begin zv <= cv[14] && !clear; zout <= zr[15:0]; end
endmodule
