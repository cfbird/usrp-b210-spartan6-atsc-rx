`timescale 1ns/1ps
// Wrapper with real clock ratio.  Run 1 must equal the model.  Then disable and re-enable (RAMs keep old
// contents, as on hardware) and run the same input again: the receiver must recover and produce clean packets.
module tb_b210;
    reg radio_clk = 0, bus_clk = 0; always #23.229 radio_clk = ~radio_clk; always #5 bus_clk = ~bus_clk;
    reg rst = 1, en = 0; reg [31:0] rx = 0;
    wire [31:0] w; wire ws; wire [63:0] st;
    atsc_b210 u (.radio_clk(radio_clk), .radio_rst(rst), .enable(en), .rx(rx), .ts_word(w), .ts_strobe(ws), .status(st), .bus_clk(bus_clk), .bus_rst(rst));
    integer fi, fo, r, run = 1, n = 0; reg [31:0] vi;
    always @(posedge radio_clk) if (ws) begin $fwrite(fo, "%0d %02x %02x %02x %02x\n", run, w[23:16], w[31:24], w[7:0], w[15:8]); n = n + 1; end
    task play; begin
        fi = $fopen("vec/top_in.hex", "r");
        @(posedge radio_clk); en <= 1;
        repeat (20) @(posedge radio_clk);
        while (!$feof(fi)) begin r = $fscanf(fi, "%h\n", vi); if (r == 1) begin @(posedge radio_clk); rx <= vi; end end
        $fclose(fi);
    end endtask
    initial begin
        fo = $fopen("vec/b210_ts.txt", "w");
        repeat (20) @(posedge radio_clk); rst <= 0; repeat (20) @(posedge radio_clk);
        play; $display("run 1: %0d words, status %h", n, st);
        en <= 0; repeat (20000) @(posedge radio_clk);
        run = 2; n = 0; play; $display("run 2: %0d words, status %h", n, st);
        $finish;
    end
endmodule
