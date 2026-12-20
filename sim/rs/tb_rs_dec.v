`timescale 1ns/1ps

module tb_rs_dec;
    reg        clk;
    reg        rst;
    reg        in_valid;
    reg        in_first;
    reg        in_tag;
    reg  [7:0] in_data;
    wire       out_valid;
    wire       out_first;
    wire       out_tag;
    wire       out_err;
    wire [7:0] out_data;

    rs_dec dut (
        .clk       (clk),
        .rst       (rst),
        .in_valid  (in_valid),
        .in_first  (in_first),
        .in_tag    (in_tag),
        .in_data   (in_data),
        .out_valid (out_valid),
        .out_first (out_first),
        .out_tag   (out_tag),
        .out_err   (out_err),
        .out_data  (out_data)
    );

    initial clk = 1'b0;
    always #5 clk = ~clk; // 100 MHz

    integer fd;
    integer rc;
    integer blk_idx;
    integer i;
    integer tag_v, gap_mode, exp_err;
    integer byte_tmp;
    reg [7:0] in_buf  [0:206];
    reg [7:0] exp_buf [0:186];

    integer err_cnt;
    integer out_cnt;
    integer cyc_after_in;
    integer last_out_cyc;
    integer max_lat;
    integer max_clean_lat;
    integer max_err_lat;
    integer gap_len;
    integer g;
    reg [31:0] prng;

    task tick;
        begin
            @(posedge clk);
            #1;
        end
    endtask

    task run_one_block;
        input integer b_idx;
        input integer b_tag;
        input integer b_gap_mode;
        input integer b_exp_err;
        begin
            // Feed 207 input bytes with requested gap pattern
            for (i = 0; i < 207; i = i + 1) begin
                in_valid = 1'b1;
                in_first = (i == 0) ? 1'b1 : 1'b0;
                // Deliberately toggle in_tag on non-first bytes to verify sampling only on in_first
                in_tag   = (i == 0) ? b_tag[0] : (~b_tag[0] ^ i[0]);
                in_data  = in_buf[i];
                tick;

                // Ensure no stray output during input reception
                if (out_valid) begin
                    $display("FAIL: blk %0d unexpected out_valid during input byte %0d", b_idx, i);
                    err_cnt = err_cnt + 1;
                end

                // Insert inter-byte gaps within the block (except after byte 206)
                if (i < 206) begin
                    if (b_gap_mode == 0)
                        gap_len = 0;
                    else if (b_gap_mode == 1)
                        gap_len = 3;
                    else if (b_gap_mode == 2) begin
                        prng = {prng[30:0], prng[31] ^ prng[21] ^ prng[1] ^ prng[0]};
                        gap_len = prng[3:0]; // 0..15 cycles
                    end else
                        gap_len = 37; // ~100 MHz / 2.69 MB/s realistic ATSC spacing
                    for (g = 0; g < gap_len; g = g + 1) begin
                        in_valid = 1'b0;
                        // Stray in_first / in_tag while in_valid=0 must be ignored
                        in_first = g[0];
                        in_tag   = ~b_tag[0];
                        in_data  = 8'h5a;
                        tick;
                        if (out_valid) begin
                            $display("FAIL: blk %0d unexpected out_valid during input gap", b_idx);
                            err_cnt = err_cnt + 1;
                        end
                    end
                end
            end

            // Deassert input and wait exactly 4000 clocks (contract minimum inter-block spacing)
            in_valid = 1'b0;
            in_first = 1'b0;
            in_tag   = 1'b0;
            in_data  = 8'h00;

            out_cnt      = 0;
            last_out_cyc = -1;

            for (cyc_after_in = 1; cyc_after_in <= 4000; cyc_after_in = cyc_after_in + 1) begin
                // Exercise stray in_first with in_valid=0 during processing
                in_first = (cyc_after_in == 50) ? 1'b1 : 1'b0;
                tick;
                if (out_valid) begin
                    if (out_cnt >= 187) begin
                        $display("FAIL: blk %0d extra output byte #%0d at cyc %0d", b_idx, out_cnt, cyc_after_in);
                        err_cnt = err_cnt + 1;
                    end else begin
                        if (out_first !== (out_cnt == 0 ? 1'b1 : 1'b0)) begin
                            $display("FAIL: blk %0d byte %0d out_first=%b exp=%b",
                                     b_idx, out_cnt, out_first, (out_cnt == 0));
                            err_cnt = err_cnt + 1;
                        end
                        if (out_tag !== b_tag[0]) begin
                            $display("FAIL: blk %0d byte %0d out_tag=%b exp=%b",
                                     b_idx, out_cnt, out_tag, b_tag[0]);
                            err_cnt = err_cnt + 1;
                        end
                        if (out_err !== b_exp_err[0]) begin
                            $display("FAIL: blk %0d byte %0d out_err=%b exp=%b",
                                     b_idx, out_cnt, out_err, b_exp_err[0]);
                            err_cnt = err_cnt + 1;
                        end
                        if (out_data !== exp_buf[out_cnt]) begin
                            if (err_cnt < 30)
                                $display("FAIL: blk %0d byte %0d out_data=0x%02x exp=0x%02x (err=%b)",
                                         b_idx, out_cnt, out_data, exp_buf[out_cnt], out_err);
                            err_cnt = err_cnt + 1;
                        end
                    end
                    out_cnt      = out_cnt + 1;
                    last_out_cyc = cyc_after_in;
                end
            end

            if (out_cnt != 187) begin
                $display("FAIL: blk %0d got %0d output bytes, expected 187", b_idx, out_cnt);
                err_cnt = err_cnt + 1;
            end
            if (last_out_cyc > 4000 || last_out_cyc < 0) begin
                $display("FAIL: blk %0d invalid latency %0d", b_idx, last_out_cyc);
                err_cnt = err_cnt + 1;
            end else begin
                if (last_out_cyc > max_lat) max_lat = last_out_cyc;
                if (b_exp_err == 0 && last_out_cyc > max_clean_lat) max_clean_lat = last_out_cyc;
                if (b_exp_err != 0 && last_out_cyc > max_err_lat)   max_err_lat   = last_out_cyc;
            end
        end
    endtask

    initial begin
        rst      = 1'b1;
        in_valid = 1'b0;
        in_first = 1'b0;
        in_tag   = 1'b0;
        in_data  = 8'h00;
        err_cnt  = 0;
        blk_idx  = 0;
        max_lat  = 0;
        max_clean_lat = 0;
        max_err_lat   = 0;
        prng     = 32'hdeadbeef;

        // Hold synchronous reset for 5 clocks
        repeat (5) tick;
        rst = 1'b0;
        repeat (2) tick;

        // Feed stray bytes before first in_first -> must be ignored
        for (i = 0; i < 10; i = i + 1) begin
            in_valid = 1'b1;
            in_first = 1'b0;
            in_data  = i[7:0];
            tick;
            if (out_valid) begin
                $display("FAIL: stray pre-first bytes caused out_valid");
                err_cnt = err_cnt + 1;
            end
        end
        in_valid = 1'b0;
        tick;

        fd = $fopen("vec/blocks.hex", "r");
        if (fd == 0) begin
            $display("FAIL: could not open vec/blocks.hex");
            $finish;
        end

        while (!$feof(fd)) begin
            rc = $fscanf(fd, "%d %d %d", tag_v, gap_mode, exp_err);
            if (rc == 3) begin
                for (i = 0; i < 207; i = i + 1) begin
                    rc = $fscanf(fd, "%x", byte_tmp);
                    in_buf[i] = byte_tmp[7:0];
                end
                for (i = 0; i < 187; i = i + 1) begin
                    rc = $fscanf(fd, "%x", byte_tmp);
                    exp_buf[i] = byte_tmp[7:0];
                end
                run_one_block(blk_idx, tag_v, gap_mode, exp_err);
                blk_idx = blk_idx + 1;
            end
        end
        $fclose(fd);

        // Mid-block reset recovery test: send 50 bytes, assert rst, then re-run last block
        for (i = 0; i < 50; i = i + 1) begin
            in_valid = 1'b1;
            in_first = (i == 0);
            in_tag   = 1'b1;
            in_data  = 8'hcc;
            tick;
        end
        in_valid = 1'b0;
        in_first = 1'b0;
        rst = 1'b1;
        repeat (3) tick;
        rst = 1'b0;
        tick;
        run_one_block(blk_idx, tag_v, 0, exp_err);
        blk_idx = blk_idx + 1;

        if (err_cnt == 0 && blk_idx > 0) begin
            $display("PASS: %0d blocks verified (max_lat=%0d, max_decodable_lat=%0d, max_uncorr_lat=%0d cycles <= 4000)",
                     blk_idx, max_lat, max_clean_lat, max_err_lat);
        end else begin
            $display("FAIL: %0d errors across %0d blocks", err_cnt, blk_idx);
        end
        $finish;
    end
endmodule
