`timescale 1ns/1ps
// seg_sync -> field_sync against model vectors; samples 4 or 5 clocks apart.
module tb_sync;
    reg clk = 0; always #5 clk = ~clk;
    reg rst = 1, iv = 0; reg signed [12:0] a = 0;
    wire sv, ssop, lk, fv, fsop, f2, ffound, sd, sok, seen; wire signed [12:0] s, fsym; wire signed [9:0] sn;
    seg_sync u_s (.clk(clk), .rst(rst), .clr(1'b0), .in_valid(iv), .in_data(a), .out_valid(sv), .out_sop(ssop), .out_data(s), .locked(lk));
    field_sync u_f (.clk(clk), .rst(rst), .clr(1'b0), .in_valid(sv), .in_sop(ssop), .in_sym(s), .out_valid(fv), .out_sop(fsop), .out_sym(fsym),
                    .out_segno(sn), .out_field2(f2), .out_found(ffound), .seg_done(sd), .seg_ok(sok), .fs_seen(seen));
    integer fa, fg, ff, fc, r, n, ns, nf, k, cs = 0, cf = 0, es = 0, ef = 0;
    reg [15:0] va, vs; reg [27:0] vf;
    always @(posedge clk) begin
        if (sv) begin r = $fscanf(fg, "%h\n", vs); if (r != 1 || vs[12:0] !== s[12:0] || ssop !== (cs % 832 == 0)) begin es = es + 1; if (es < 6) $display("SEG mismatch seg %0d sym %0d got %h exp %h", cs/832, cs%832, s, vs[12:0]); end cs = cs + 1; end
        if (fv) begin r = $fscanf(ff, "%h\n", vf); if (r != 1 || vf[12:0] !== fsym[12:0] || vf[24:15] !== sn[9:0] || vf[14] !== f2 || vf[13] !== ffound || fsop !== (cf % 832 == 0)) begin ef = ef + 1; if (ef < 6) $display("FS mismatch seg %0d sym %0d segno %0d exp %h got %h", cf/832, cf%832, sn, vf, fsym); end cf = cf + 1; end
    end
    initial begin
        fa = $fopen("vec/sin.hex", "r"); fg = $fopen("vec/seg.hex", "r"); ff = $fopen("vec/fs.hex", "r");
        fc = $fopen("vec/scount.txt", "r"); r = $fscanf(fc, "%d %d %d", n, ns, nf);
        repeat (20) @(posedge clk); rst <= 0; repeat (20) @(posedge clk);
        for (k = 0; k < n; k = k + 1) begin
            r = $fscanf(fa, "%h\n", va);
            @(posedge clk); iv <= 1; a <= va[12:0];
            @(posedge clk); iv <= 0;
            repeat (2) @(posedge clk);
            if (k % 3 == 0) @(posedge clk);
        end
        repeat (10000) @(posedge clk);
        $display("seg %0d/%0d symbols wrong (exp %0d) | field %0d/%0d wrong (exp %0d)", es, cs, ns*832, ef, cf, nf*832);
        if (es == 0 && ef == 0 && cs == ns*832 && cf == nf*832 && ns > 0 && nf > 0) $display("RESULT: PASS"); else $display("RESULT: FAIL");
        $finish;
    end
endmodule
