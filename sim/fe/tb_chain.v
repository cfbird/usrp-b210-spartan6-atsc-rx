`timescale 1ns/1ps
// rrc (I,Q) -> fpll -> dcagc against model vectors; samples 4 or 5 clocks apart.
module tb_chain;
    reg clk = 0; always #5 clk = ~clk;
    reg rst = 1, iv = 0, nar = 0; reg signed [15:0] ii = 0, iq = 0;
    wire rv, rvq, pv, av; wire signed [17:0] ri, rq, p; wire signed [12:0] a;
    // the narrow flag must reach fpll with its own sample: delay it by the filter latency
    reg narq [0:63]; integer wn = 0, rn = 0;
    rrc_fir u_i (.clk(clk), .rst(rst), .in_valid(iv), .in_data(ii), .out_valid(rv), .out_data(ri));
    rrc_fir u_q (.clk(clk), .rst(rst), .in_valid(iv), .in_data(iq), .out_valid(rvq), .out_data(rq));
    fpll u_p (.clk(clk), .rst(rst), .clr(1'b0), .narrow(narq[rn]), .in_valid(rv), .in_i(ri), .in_q(rq), .out_valid(pv), .out_data(p));
    dcagc u_a (.clk(clk), .rst(rst), .clr(1'b0), .in_valid(pv), .in_data(p), .out_valid(av), .out_data(a));
    always @(posedge clk) if (rv) rn <= (rn + 1) % 64;
    integer fi, fr, fp, fa, fc, r, n, k, nr = 0, np = 0, na = 0, er = 0, ep = 0, ea = 0;
    reg [35:0] vi; reg [39:0] vr; reg [19:0] vp; reg [15:0] va;
    always @(posedge clk) begin
        if (rv) begin r = $fscanf(fr, "%h\n", vr); if (r != 1 || vr[37:20] !== ri[17:0] || vr[17:0] !== rq[17:0]) er = er + 1; nr = nr + 1; end
        if (pv) begin r = $fscanf(fp, "%h\n", vp); if (r != 1 || vp[17:0] !== p[17:0]) begin ep = ep + 1; if (ep < 4) $display("PLL mismatch sample %0d got %h exp %h", np, p, vp[17:0]); end np = np + 1; end
        if (av) begin r = $fscanf(fa, "%h\n", va); if (r != 1 || va[12:0] !== a[12:0]) begin ea = ea + 1; if (ea < 4) $display("AGC mismatch sample %0d got %h exp %h", na, a, va[12:0]); end na = na + 1; end
    end
    initial begin
        fi = $fopen("vec/in.hex", "r"); fr = $fopen("vec/rrc.hex", "r"); fp = $fopen("vec/pll.hex", "r"); fa = $fopen("vec/agc.hex", "r");
        fc = $fopen("vec/count.txt", "r"); r = $fscanf(fc, "%d", n);
        repeat (20) @(posedge clk); rst <= 0; repeat (20) @(posedge clk);
        for (k = 0; k < n; k = k + 1) begin
            r = $fscanf(fi, "%h\n", vi);
            @(posedge clk); iv <= 1; ii <= vi[31:16]; iq <= vi[15:0]; narq[wn] <= vi[32]; wn = (wn + 1) % 64;
            @(posedge clk); iv <= 0;
            repeat (2) @(posedge clk);
            if (k % 3 == 0) @(posedge clk);
        end
        repeat (200) @(posedge clk);
        $display("rrc %0d/%0d errors | pll %0d/%0d errors | agc %0d/%0d errors", er, nr, ep, np, ea, na);
        if (er == 0 && ep == 0 && ea == 0 && nr == n && np == n && na == n) $display("RESULT: PASS"); else $display("RESULT: FAIL");
        $finish;
    end
endmodule
