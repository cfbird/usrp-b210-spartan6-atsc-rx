// Cubic interpolator + segment sync + timing loop: 2 samples/symbol in, 832-symbol segments out.
// model/frontend.h Sync.  Samples >= 4 clocks apart.  Output symbols are 4 clocks apart.
`timescale 1ns/1ps
module seg_sync (
    input wire clk, rst, clr,
    input wire in_valid, input wire signed [12:0] in_data,
    output reg out_valid, out_sop, output reg signed [12:0] out_data,
    output reg locked
);
    wire clear = rst || clr;
    // ---------------- interpolator ----------------
    reg signed [12:0] x0, x1, x2, x3;                    // x3 newest
    reg signed [2:0]  skip; reg [31:0] mu;
    // timing corrections queue: symbol processing pushes, the interpolator pops (5 behind)
    reg signed [25:0] aq [0:7]; reg [2:0] awp, arp; reg [3:0] afill;
    reg [2:0] nf;                                        // outputs since clear, saturating at 5
    wire signed [25:0] adj_h = nf == 3'd5 ? aq[arp] : 26'sd0;    // the first 5 use zero even before the preload finishes
    wire signed [33:0] next = $signed({2'b00, mu}) + $signed({{8{adj_h[25]}}, adj_h});
    wire fire = in_valid && skip <= 3'sd1;
    reg f0;
    always @(posedge clk) begin
        f0 <= fire && !clear;
        if (clear) nf <= 0; else if (fire && nf != 3'd5) nf <= nf + 1'b1;
        if (clear) begin skip <= 3'sd1; mu <= 0; arp <= 0; x1 <= 0; x2 <= 0; x3 <= 0; end
        else if (in_valid) begin
            x0 <= x1; x1 <= x2; x2 <= x3; x3 <= in_data;
            if (fire) begin skip <= 3'sd2 + $signed({next[33], next[33:32]}); mu <= next[31:0]; arp <= arp + 1'b1; end
            else skip <= skip - 3'sd1;
        end
    end
    reg [14:0] m0;
    always @(posedge clk) if (fire) m0 <= mu[31:17];
    // x0..x3 are stable here: the next sample is >= 4 clocks away
    // explicit sign extension throughout: ISim zero-extends the implicit "wire signed wide = narrow" form
    wire signed [17:0] e0 = {{5{x0[12]}}, x0}, e1 = {{5{x1[12]}}, x1}, e2 = {{5{x2[12]}}, x2}, e3 = {{5{x3[12]}}, x3};
    reg f1, f2, f3, f4, f5, f6;
    reg signed [17:0] c3, c2, c1, xa; reg [14:0] m1;
    always @(posedge clk) begin
        f1 <= f0 && !clear;
        if (f0) begin
            c3 <= ((e1 - e2) <<< 1) + (e1 - e2) + e3 - e0;
            c2 <= (e0 <<< 1) - ((e1 <<< 2) + e1) + (e2 <<< 2) - e3;
            c1 <= e2 - e0; xa <= e1; m1 <= m0;
        end
    end
    // two symbols can be in the pipeline at once (4 clocks apart), so each value travels with its symbol
    wire signed [15:0] ms = $signed({1'b0, m1});
    reg signed [15:0] ms2, ms3, ms4, ms5; reg signed [17:0] c2a, c1a, c1b, c1c, xa1, xa2, xa3, xa4, xa5, xa6;
    reg signed [33:0] p1, p2, p3; reg signed [19:0] t1, t2;
    wire signed [33:0] r1 = (p1 + 34'sd16384) >>> 15, r2 = (p2 + 34'sd16384) >>> 15, r3 = (p3 + 34'sd16384) >>> 15;
    always @(posedge clk) begin
        f2 <= f1 && !clear; p1 <= c3 * ms;                  ms2 <= ms;  c2a <= c2; c1a <= c1; xa1 <= xa;
        f3 <= f2 && !clear; t1 <= $signed(r1[19:0]) + c2a;  ms3 <= ms2; c1b <= c1a; xa2 <= xa1;
        f4 <= f3 && !clear; p2 <= t1 * ms3;                 ms4 <= ms3; c1c <= c1b; xa3 <= xa2;
        f5 <= f4 && !clear; t2 <= $signed(r2[19:0]) + c1c;  ms5 <= ms4; xa4 <= xa3;
        f6 <= f5 && !clear; p3 <= t2 * ms5;                 xa5 <= xa4;
    end
    wire signed [33:0] ysum = (r3 >>> 1) + xa5;
    wire signed [12:0] y_w = ysum > 34'sd4095 ? 13'sd4095 : ysum < -34'sd4096 ? -13'sd4096 : ysum[12:0];

    // ---------------- symbol processing ----------------
    reg signed [12:0] yq [0:3]; reg [1:0] ywp, yrp;
    always @(posedge clk) begin
        if (clear) ywp <= 0;
        else if (f6) begin yq[ywp] <= y_w; ywp <= ywp + 1'b1; end
    end
    (* ram_style = "block" *) reg signed [12:0] mem [0:1023];
    (* ram_style = "block" *) reg signed [12:0] data [0:1023];
    (* ram_style = "distributed" *) reg [5:0] corr [0:831];
    integer k;
    // synthesis translate_off
    initial begin for (k = 0; k < 1024; k = k + 1) begin mem[k] = 0; data[k] = 0; end end
    // synthesis translate_on
    // synthesis translate_off
    initial for (k = 0; k < 832; k = k + 1) corr[k] = 0;
    // synthesis translate_on
    localparam signed [25:0] PPM30 = 26'sd257700;
    reg fresh;                        // first pass after a clear: entries are old, read them as -16
    reg [3:0] st; reg signed [12:0] y; reg [9:0] counter, symidx, bi; reg signed [5:0] best;
    reg [3:0] sr; reg signed [25:0] integ, adj; reg [5:0] unlocked; reg [3:0] step;
    reg signed [12:0] mq; reg [9:0] maddr; reg signed [13:0] err;
    wire [5:0] cr = corr[counter];
    wire signed [5:0] cval = fresh ? -6'sd16 : $signed(cr);
    wire [3:0] sr_n = {!y[12], sr[3:1]};
    wire signed [6:0] cnext = $signed({cval[5], cval}) + (sr_n == 4'h9 ? 7'sd2 : -7'sd1);
    wire signed [5:0] csat = cnext < -7'sd16 ? -6'sd16 : cnext > 7'sd15 ? 6'sd15 : cnext[5:0];
    function [9:0] back(input [9:0] a, input [9:0] n);    // (a - n) mod 832
        back = a >= n ? a - n : a + 10'd832 - n;
    endfunction
    function signed [25:0] sat26(input signed [27:0] v);
        sat26 = v > 28'sd33554431 ? 26'sd33554431 : v < -28'sd33554432 ? -26'sd33554432 : v[25:0];
    endfunction
    wire signed [27:0] integ_w = {{2{integ[25]}}, integ}, err_w = {{14{err[13]}}, err};
    wire [3:0] step_n = step == 4'd8 ? 4'd0 : step + 1'b1;
    wire signed [25:0] mag = $signed({1'b0, {1'b0, step_n} + 5'd1} >> 1) * PPM30;
    reg emit;
    reg run; reg [9:0] ra; reg [1:0] ph; reg signed [12:0] dq; reg r1v; reg first;
    // ONE write port statement for the correction queue (two branches, one constant, mis-synthesise in XST)
    wire aq_push = !clear && st == 4'd8 && !(run && ph == 2'd0 && symidx == ra);
    wire aq_fill = !clear && afill != 4'd5;
    always @(posedge clk) if (aq_fill || aq_push) aq[aq_fill ? afill[2:0] : awp] <= aq_fill ? 26'sd0 : adj;
    always @(posedge clk) if (st != 4'd1) mq <= mem[maddr];   // never read in the write cycle (block RAM collision)
    always @(posedge clk) begin
        emit <= 1'b0;
        if (clear) begin
            st <= 0; yrp <= 0; counter <= 0; symidx <= 0; bi <= 0; best <= 0; sr <= 0; integ <= 0; adj <= 0;
            unlocked <= 0; step <= 0; locked <= 0; awp <= 3'd5; afill <= 0;
            fresh <= 1'b1;
        end else begin
            if (afill != 4'd5) afill <= afill + 1'b1;
            case (st)
                4'd0: if (yrp != ywp) begin y <= yq[yrp]; yrp <= yrp + 1'b1; st <= 4'd1; end
                4'd1: begin
                    mem[counter] <= y; sr <= sr_n; corr[counter] <= csat;
                    if (counter == 0 || csat > best) begin best <= csat; bi <= counter; end
                    symidx <= symidx == 10'd831 ? 10'd0 : symidx + 1'b1;
                    if (counter == 10'd831) begin counter <= 0; fresh <= 1'b0; st <= 4'd2; end
                    else begin counter <= counter + 1'b1; st <= 4'd8; end
                end
                4'd2: begin locked <= best >= 6'sd5; maddr <= back(bi, 10'd2); st <= 4'd3; end
                4'd3: begin maddr <= back(bi, 10'd1); st <= 4'd4; end
                4'd4: begin err <= mq; st <= 4'd5; end                      // mem[bi-2]
                4'd5: begin err <= err - mq; st <= 4'd6; end                // - mem[bi-1]
                4'd6: begin
                    if (locked) begin
                        unlocked <= 0;
                        integ <= sat26(integ_w + (err_w <<< 4));
                        adj   <= sat26($signed(sat26(integ_w + (err_w <<< 4))) + (err_w <<< 6));
                        st <= 4'd7;
                    end else if (unlocked >= 6'd39) begin
                        unlocked <= 0; step <= step_n; fresh <= 1'b1;
                        integ <= step_n[0] ? mag : -mag; adj <= step_n[0] ? mag : -mag;
                        st <= 4'd7;
                    end else begin unlocked <= unlocked + 1'b1; adj <= integ; st <= 4'd7; end
                end
                4'd7: begin symidx <= bi <= 10'd2 ? 10'd2 - bi : 10'd834 - bi; st <= 4'd8; end
                4'd8: if (!(run && ph == 2'd0 && symidx == ra)) begin   // else wait a clock: reader gets the old value
                    if (locked) begin data[symidx] <= y; if (symidx == 10'd831) emit <= 1'b1; end
                    awp <= awp + 1'b1; st <= 4'd0;
                end
                default: st <= 4'd0;
            endcase
        end
    end

    // ---------------- segment read-out ----------------
    always @(posedge clk) if (run && ph == 2'd0) dq <= data[ra];
    always @(posedge clk) begin
        r1v <= 1'b0; out_valid <= 1'b0; out_sop <= 1'b0;
        if (clear) run <= 0;
        else if (emit) begin run <= 1; ra <= 0; ph <= 0; end
        else if (run) begin
            ph <= ph + 1'b1;
            if (ph == 2'd1) begin r1v <= 1'b1; first <= ra == 0; end
            if (ph == 2'd3) begin if (ra == 10'd831) run <= 0; else ra <= ra + 1'b1; end
        end
        if (r1v && !clear) begin out_valid <= 1'b1; out_sop <= first; out_data <= dq; end
    end
endmodule
