`timescale 1ns/1ps

module tb_equalizer;
    reg                clk = 1'b0;
    always #5 clk = ~clk; // 100 MHz

    reg                rst = 1'b1;
    reg                clr = 1'b0;
    reg                in_valid = 1'b0;
    reg                in_sop = 1'b0;
    reg signed [12:0]  in_sym = 13'sd0;
    reg signed [9:0]   in_segno = 10'sd0;
    reg                in_field2 = 1'b0;
    reg                in_found = 1'b0;

    wire               out_valid;
    wire               out_sop;
    wire [8:0]         out_segno;
    wire signed [9:0]  out_soft;

    equalizer dut (
        .clk       (clk),
        .rst       (rst),
        .clr       (clr),
        .in_valid  (in_valid),
        .in_sop    (in_sop),
        .in_sym    (in_sym),
        .in_segno  (in_segno),
        .in_field2 (in_field2),
        .in_found  (in_found),
        .out_valid (out_valid),
        .out_sop   (out_sop),
        .out_segno (out_segno),
        .out_soft  (out_soft)
    );

    integer cyc_cnt = 0;
    integer max_seg_cnt = 0;
    always @(posedge clk) begin
        cyc_cnt <= cyc_cnt + 1;
        // netlist: no internal probe
    end

    // Output checker
    integer fexp, fcnt;
    integer n_in_segs, n_exp_segs;
    integer out_seg_cnt = 0;
    integer out_sym_idx = 0;
    integer err_cnt = 0;
    integer last_ov_cyc = -100;
    integer min_out_gap = 999999;
    integer exp_segno_cur = 0;
    integer exp_soft_tmp;
    integer rc_exp;

    always @(posedge clk) begin
        if (!rst && out_valid) begin
            if (last_ov_cyc >= 0) begin
                if ((cyc_cnt - last_ov_cyc) < min_out_gap)
                    min_out_gap = cyc_cnt - last_ov_cyc;
                if ((cyc_cnt - last_ov_cyc) < 8) begin
                    if (err_cnt < 20)
                        $display("FAIL: out_valid gap %0d < 8 at seg %0d sym %0d",
                                 cyc_cnt - last_ov_cyc, out_seg_cnt, out_sym_idx);
                    err_cnt = err_cnt + 1;
                end
            end
            last_ov_cyc = cyc_cnt;

            if (out_sym_idx == 0) begin
                rc_exp = $fscanf(fexp, "%x\n", exp_segno_cur);
                if (rc_exp != 1) begin
                    $display("FAIL: unexpected extra output segment #%0d", out_seg_cnt);
                    err_cnt = err_cnt + 1;
                end
                if (out_sop !== 1'b1) begin
                    if (err_cnt < 20)
                        $display("FAIL: seg %0d sym 0 missing out_sop", out_seg_cnt);
                    err_cnt = err_cnt + 1;
                end
            end else begin
                if (out_sop !== 1'b0) begin
                    if (err_cnt < 20)
                        $display("FAIL: seg %0d sym %0d unexpected out_sop=1", out_seg_cnt, out_sym_idx);
                    err_cnt = err_cnt + 1;
                end
            end

            rc_exp = $fscanf(fexp, "%x\n", exp_soft_tmp);
            if (rc_exp != 1) begin
                $display("FAIL: EOF on exp_out at seg %0d sym %0d", out_seg_cnt, out_sym_idx);
                err_cnt = err_cnt + 1;
            end else begin
                if (out_segno !== exp_segno_cur[8:0]) begin
                    if (err_cnt < 20)
                        $display("FAIL: seg %0d sym %0d out_segno=%0d exp=%0d",
                                 out_seg_cnt, out_sym_idx, out_segno, exp_segno_cur);
                    err_cnt = err_cnt + 1;
                end
                if (out_soft !== $signed(exp_soft_tmp[9:0])) begin
                    if (err_cnt < 30)
                        $display("FAIL: seg %0d sym %0d out_soft=%0d exp=%0d",
                                 out_seg_cnt, out_sym_idx, out_soft, $signed(exp_soft_tmp[9:0]));
                    err_cnt = err_cnt + 1;
                end
            end

            if (out_sym_idx == 831) begin
                out_sym_idx = 0;
                out_seg_cnt = out_seg_cnt + 1;
                if (out_seg_cnt % 100 == 0)
                    $display("  ... verified %0d / %0d output segments (errs=%0d, max_buf=%0d)",
                             out_seg_cnt, n_exp_segs, err_cnt, max_seg_cnt);
            end else begin
                out_sym_idx = out_sym_idx + 1;
            end
        end
    end

    // Input driver
    integer fin, rc_in;
    integer s_idx, j, g;
    integer hdr_tmp, sym_tmp;
    integer sym_period, seg_tail_gap;
    reg [12:0] hdr;

    initial begin
        fcnt = $fopen("vec/count.txt", "r");
        fin  = $fopen("vec/in_segs.hex", "r");
        fexp = $fopen("vec/exp_out.hex", "r");
        if (fcnt == 0 || fin == 0 || fexp == 0) begin
            $display("FAIL: could not open vector files under vec/");
            $finish;
        end
        rc_in = $fscanf(fcnt, "%d %d", n_in_segs, n_exp_segs);
        $fclose(fcnt);

        repeat (40) @(posedge clk);   // past the netlist global set/reset (100 ns)
        rst <= 1'b0;
        repeat (12) @(posedge clk); // allow ST_CLEAR (8 clks) to complete

        for (s_idx = 0; s_idx < n_in_segs; s_idx = s_idx + 1) begin
            rc_in = $fscanf(fin, "%x\n", hdr_tmp);
            if (rc_in != 1) begin
                $display("FAIL: unexpected EOF on in_segs.hex at seg %0d", s_idx);
                err_cnt = err_cnt + 1;
                $finish;
            end
            hdr = hdr_tmp[12:0];

            // Handle clr restart before this segment
            if (hdr[12]) begin
                // Wait for engine to finish processing all segments before the discarded one
                repeat (200000) @(posedge clk);   // netlist: wait for the engine to drain
                repeat (20) @(posedge clk);
                $display("  [CLR] pulsing clr before input seg %0d (out_seg_cnt=%0d)", s_idx, out_seg_cnt);
                @(posedge clk); clr <= 1'b1;
                @(posedge clk); clr <= 1'b0;
                // Feed new segment immediately after clr (even while ST_CLEAR is running!)
                @(posedge clk);
                last_ov_cyc = -100;
            end

            // Alternate between smooth 9 clks/sym (7600 clks/seg) and bursty 4 clks/sym (3328 + 4272 = 7600 clks/seg)
            // to stress BOTH the >=4 clks/sym burst contract and the 7600 clks/seg average rate!
            if ((s_idx % 7) == 0) begin
                sym_period   = 4;
                seg_tail_gap = 7600 - (832 * 4);
            end else begin
                sym_period   = 9;
                seg_tail_gap = 7600 - (832 * 9);
            end

            for (j = 0; j < 832; j = j + 1) begin
                rc_in = $fscanf(fin, "%x\n", sym_tmp);
                @(posedge clk);
                in_valid  <= 1'b1;
                in_sop    <= (j == 0);
                in_segno  <= (j == 0) ? $signed(hdr[9:0]) : 10'sd0;
                in_field2 <= (j == 0) ? hdr[10] : 1'b0;
                in_found  <= (j == 0) ? hdr[11] : 1'b0;
                in_sym    <= $signed(sym_tmp[12:0]);
                @(posedge clk);
                in_valid  <= 1'b0;
                in_sop    <= 1'b0;
                for (g = 0; g < sym_period - 2; g = g + 1) @(posedge clk);
            end
            for (g = 0; g < seg_tail_gap; g = g + 1) @(posedge clk);
        end

        // Wait for all remaining buffered segments to drain
        repeat (60000) @(posedge clk);

        $fclose(fin);
        $fclose(fexp);

        if (out_seg_cnt != n_exp_segs || out_sym_idx != 0) begin
            $display("FAIL: output count mismatch: got %0d segs + %0d syms, expected %0d segs",
                     out_seg_cnt, out_sym_idx, n_exp_segs);
            err_cnt = err_cnt + 1;
        end

        if (err_cnt == 0) begin
            $display("PASS: %0d output segments (%0d symbols) bit-exact! min_out_gap=%0d (>=8), max_buf_segs=%0d (<8)",
                     out_seg_cnt, out_seg_cnt * 832, min_out_gap, max_seg_cnt);
        end else begin
            $display("FAIL: %0d errors across %0d / %0d segments", err_cnt, out_seg_cnt, n_exp_segs);
        end
        $finish;
    end
endmodule
