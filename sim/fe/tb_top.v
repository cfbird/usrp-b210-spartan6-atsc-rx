`timescale 1ns/1ps
// Whole receiver against the model: IQ in, TS out.  The RTL lags the model, so its output must be a prefix.
module tb_top;
    reg clk = 0; always #5 clk = ~clk;
    reg rst = 1, iv = 0; reg signed [15:0] ii = 0, iq = 0;
    wire tv, tf, lk, fld, rs; wire [7:0] td;
    atsc_rx_top u (.clk(clk), .rst(rst), .in_valid(iv), .in_i(ii), .in_q(iq), .ts_valid(tv), .ts_first(tf), .ts_data(td),
                   .st_sync(lk), .st_field(fld), .st_restart(rs));
    integer fi, ft, fo, r, k = 0, n = 0, et = 0, ef = 0, npk = 0, x, restarts = 0;
    reg [31:0] vi;
    always @(posedge clk) begin
        if (rs) restarts = restarts + 1;
        if (tv) begin
            r = $fscanf(ft, "%h\n", x);
            if (r != 1 || x[7:0] !== td) begin et = et + 1; if (et < 6) $display("TS mismatch byte %0d got %h exp %h", n, td, x[7:0]); end
            if (tf !== (n % 188 == 0)) ef = ef + 1;
            $fwrite(fo, "%02x\n", td); n = n + 1;
        end
    end
    initial begin
        fi = $fopen("vec/top_in.hex", "r"); ft = $fopen("vec/top_ts.hex", "r"); fo = $fopen("vec/rtl_ts.hex", "w");
        repeat (20) @(posedge clk); rst <= 0; repeat (20) @(posedge clk);
        while (!$feof(fi)) begin
            r = $fscanf(fi, "%h\n", vi);
            if (r == 1) begin
                @(posedge clk); iv <= 1; ii <= vi[31:16]; iq <= vi[15:0];
                @(posedge clk); iv <= 0;                       // 4 or 5 clocks per sample: 4.65 average
                repeat (2) @(posedge clk);
                if (k % 20 < 13) @(posedge clk);
                k = k + 1;
                if (k % 250000 == 0) $display("  ... %0d samples, sync %b field %b, TS packets %0d, errors %0d", k, lk, fld, n / 188, et);
            end
        end
        repeat (100000) @(posedge clk);
        $display("TS %0d bytes (%0d packets), %0d wrong, framing errors %0d, restarts %0d", n, n / 188, et, ef, restarts);
        $finish;
    end
endmodule
