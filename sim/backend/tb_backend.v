`timescale 1ns/1ps
`ifndef CLKS_PER_SYM
`define CLKS_PER_SYM 9
`endif
// Drives the back end with model vectors and compares every stage.  NO_RS: feed derand from model RS output.
module tb_backend;
    reg clk = 0; always #5 clk = ~clk;
    reg rst = 1, iv = 0, sop = 0; reg [8:0] sn = 0; reg signed [9:0] soft = 0;
    integer fs, fv, fd, ft, r, x, nsym = 0, ev = 0, ed = 0, et = 0, cv = 0, cd = 0, ct = 0, k = 0, fc, nsymx, nseg;
`ifdef NO_RS
    wire tv, tf, dv, df, dt; wire [8:0] tsn; wire [7:0] td, dd, tsd; wire tsv, tsf;
    trellis_dec u_tr (.clk(clk), .rst(rst), .in_valid(iv), .in_sop(sop), .in_segno(sn), .in_soft(soft),
                      .out_valid(tv), .out_first(tf), .out_segno(tsn), .out_data(td));
    deint u_di (.clk(clk), .rst(rst), .in_valid(tv), .in_first(tf), .in_segno(tsn), .in_data(td),
                .out_valid(dv), .out_first(df), .out_tag(dt), .out_data(dd));
    integer fr, rr, rx, ri; reg rv = 0, rf = 0, rtg = 0, rer = 0; reg [7:0] rdat = 0;
    derand u_de (.clk(clk), .rst(rst), .in_valid(rv), .in_first(rf), .in_tag(rtg), .in_err(rer), .in_data(rdat),
                 .out_valid(tsv), .out_first(tsf), .out_data(tsd));
    initial begin
        fr = $fopen("vec/rs.hex", "r"); #200;
        while (!$feof(fr)) begin
            for (ri = 0; ri < 187; ri = ri + 1) begin
                rr = $fscanf(fr, "%h\n", rx);
                if (rr == 1) begin @(posedge clk); rv <= 1; rf <= (ri == 0); rtg <= rx[9]; rer <= rx[8]; rdat <= rx[7:0]; end
            end
            @(posedge clk); rv <= 0; rf <= 0; repeat (20) @(posedge clk);
        end
    end
`else
    wire tsv, tsf; wire [7:0] tsd;
    atsc_backend u (.clk(clk), .rst(rst), .in_valid(iv), .in_sop(sop), .in_segno(sn), .in_soft(soft),
                    .ts_valid(tsv), .ts_first(tsf), .ts_data(tsd));
    wire tv = u.tv, dv = u.dv, tf = u.tf, df = u.df; wire [7:0] td = u.td, dd = u.dd;
`endif
    always @(posedge clk) begin
        if (tv) begin if (tf !== (cv % 207 == 0)) ef = ef + 1; r = $fscanf(fv, "%h\n", x); if (r != 1 || x[7:0] !== td) begin ev = ev + 1; if (ev < 40) $display("VIT mismatch seg %0d byte %0d got %h exp %h", cv/207, cv%207, td, x[7:0]); end cv = cv + 1; end
        if (dv) begin if (df !== (cd % 207 == 0)) ef = ef + 1; r = $fscanf(fd, "%h\n", x); if (r != 1 || x[7:0] !== dd) begin ed = ed + 1; if (ed < 5) $display("DEI mismatch byte %0d got %h exp %h", cd, dd, x[7:0]); end cd = cd + 1; end
        if (tsv) begin if (tsf !== (ct % 188 == 0)) ef = ef + 1; r = $fscanf(ft, "%h\n", x); if (r != 1 || x[7:0] !== tsd) begin et = et + 1; if (et < 5) $display("TS mismatch byte %0d got %h exp %h", ct, tsd, x[7:0]); end ct = ct + 1; end
    end
    reg [19:0] vx;
    integer ef = 0;                                   // framing: first-byte strobes every 207 / 188 bytes
    integer w;
    initial begin
        fs = $fopen("vec/soft.hex", "r"); fv = $fopen("vec/vit.hex", "r"); fd = $fopen("vec/dei.hex", "r"); ft = $fopen("vec/ts.hex", "r");
        fc = $fopen("vec/count.txt", "r"); r = $fscanf(fc, "%d %d", nsymx, nseg);
        repeat (10) @(posedge clk); rst <= 0; repeat (5) @(posedge clk);
        while (!$feof(fs)) begin
            r = $fscanf(fs, "%h\n", vx);
            if (r == 1) begin
                @(posedge clk); iv <= 1; sop <= (k == 0); sn <= vx[18:10]; soft <= vx[9:0];
                @(posedge clk); iv <= 0; sop <= 0;
                repeat (`CLKS_PER_SYM - 2) @(posedge clk);
                if (vx[0] === 1'bx) begin $display("bad vector"); $finish; end
                k = (k == 831) ? 0 : k + 1; nsym = nsym + 1;
                if (nsym % 83200 == 0) $display("  ... %0d segments in, ts bytes %0d, errors %0d/%0d/%0d", nsym/832, ct, ev, ed, et);
            end
        end
        repeat (200000) @(posedge clk);
        $display("vit %0d bytes %0d errors | dei %0d bytes %0d errors | ts %0d bytes %0d errors | expected %0d segments", cv, ev, cd, ed, ct, et, nseg);
        $display("framing errors %0d", ef);
        if (ef == 0 && ev == 0 && ed == 0 && et == 0 && cv == nseg*207 && cd == nseg*207 && ct == nseg*188) $display("RESULT: PASS");
        else $display("RESULT: FAIL");
        $finish;
    end
endmodule
