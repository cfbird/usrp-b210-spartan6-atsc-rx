// ATSC receiver as a drop-in next to the B200 radio: raw samples in (radio_clk), TS words out (radio_clk),
// processing on bus_clk (100 MHz).  enable=0 holds the receiver in reset.
`timescale 1ns/1ps
module atsc_b210 (
    input  wire        radio_clk, radio_rst,
    input  wire        enable,                  // radio_clk domain (user register 0, bit 0)
    input  wire [31:0] rx,                      // {I, Q} one sample per radio_clk (21.524476 MHz)
    output wire [31:0] ts_word,                 // host sees the bytes in stream order with otw/cpu sc16
    output wire        ts_strobe,
    output reg  [63:0] status,                  // radio_clk domain, see host/atsc_b210_rx.cpp
    input  wire        bus_clk, bus_rst
);
    (* ASYNC_REG = "TRUE" *) reg en1 = 0, en2 = 0;
    always @(posedge bus_clk) begin en1 <= enable; en2 <= en1; end
    reg [4:0] rcnt = 5'h1f;                      // hold reset for 16+ clocks after every disable
    always @(posedge bus_clk) if (bus_rst || !en2) rcnt <= 5'h1f; else if (rcnt != 0) rcnt <= rcnt - 1'b1;
    wire hold = rcnt != 0;                       // no samples until 8 clocks after the block resets release
    (* max_fanout = "64" *) reg core_rst = 1;
    always @(posedge bus_clk) core_rst <= rcnt > 5'd8;

    // ---------- samples: radio -> bus, at most one every 4 bus clocks ----------
    wire in_full, in_empty; wire [31:0] in_data;
    reg [1:0] pace = 0;
    wire take = pace == 0 && !in_empty;
    async_fifo #(.W(32), .A(5)) u_in (.wclk(radio_clk), .wrst(radio_rst), .wen(enable), .wdata(rx), .full(in_full),
                                      .rclk(bus_clk), .rrst(bus_rst), .ren(take), .rdata(in_data), .empty(in_empty));
    reg iv = 0; reg signed [15:0] ii = 0, iq = 0;
    always @(posedge bus_clk) begin
        iv <= take && !hold && !core_rst;
        if (take) begin ii <= in_data[31:16]; iq <= in_data[15:0]; end
        pace <= take ? 2'd3 : pace != 0 ? pace - 1'b1 : 2'd0;
    end

    wire tsv, tsf, st_sync, st_field, st_restart; wire [7:0] tsd;
    atsc_rx_top u_rx (.clk(bus_clk), .rst(core_rst), .in_valid(iv), .in_i(ii), .in_q(iq),
                      .ts_valid(tsv), .ts_first(tsf), .ts_data(tsd),
                      .st_sync(st_sync), .st_field(st_field), .st_restart(st_restart));

    // ---------- bytes -> words, packet aligned (188 = 47 x 4) ----------
    reg [1:0] bc = 0; reg [23:0] sh = 0; reg wen = 0; reg [31:0] word = 0; reg started = 0;
    reg [23:0] pkts = 0; reg [15:0] bad = 0; reg [7:0] restarts = 0; reg hdr = 0; reg [7:0] drops = 0;
    wire out_full, out_empty; wire [31:0] out_data;
    always @(posedge bus_clk) begin
        wen <= 0;
        if (core_rst) begin bc <= 0; started <= 0; pkts <= 0; bad <= 0; restarts <= 0; drops <= 0; hdr <= 0; end
        else begin
            if (st_restart) restarts <= restarts + 1'b1;
            if (tsv && (started || tsf)) begin
                started <= 1;
                sh <= {sh[15:0], tsd};
                bc <= tsf ? 2'd1 : bc + 1'b1;
                // sc16 host memory order is w[23:16], w[31:24], w[7:0], w[15:8]
                if (bc == 2'd3 && !tsf) begin wen <= 1; word <= {sh[15:8], sh[23:16], tsd, sh[7:0]}; end
            end
            if (tsv) begin hdr <= tsf; if (hdr) begin pkts <= pkts + 1'b1; if (tsd[7]) bad <= bad + 1'b1; end end
            if (wen && out_full && drops != 8'hff) drops <= drops + 1'b1;
        end
    end
    async_fifo #(.W(32), .A(9)) u_out (.wclk(bus_clk), .wrst(bus_rst), .wen(wen), .wdata(word), .full(out_full),
                                       .rclk(radio_clk), .rrst(radio_rst), .ren(ts_strobe), .rdata(out_data), .empty(out_empty));
    reg gap = 0;
    always @(posedge radio_clk) gap <= ts_strobe;
    assign ts_strobe = !out_empty && !gap;       // words are dropped here when the host is not streaming
    assign ts_word = out_data;

    // ---------- status: snapshot in bus domain, handed over with a toggle ----------
    reg [15:0] tick = 0; reg tog = 0; reg [63:0] snap = 0;
    always @(posedge bus_clk) begin
        tick <= tick + 1'b1;
        if (tick == 0) begin snap <= {8'hA7, drops[5:0], st_field, st_sync, restarts, bad, pkts}; tog <= !tog; end
    end
    (* ASYNC_REG = "TRUE" *) reg t1 = 0, t2 = 0; reg t3 = 0;
    always @(posedge radio_clk) begin t1 <= tog; t2 <= t1; t3 <= t2; if (t2 != t3) status <= snap; end
endmodule
