// Dual-clock FIFO, distributed RAM, gray-coded pointers, first-word fall-through.
`timescale 1ns/1ps
module async_fifo #(parameter W = 32, parameter A = 5) (
    input  wire         wclk, wrst, wen,
    input  wire [W-1:0] wdata,
    output wire         full,
    input  wire         rclk, rrst, ren,
    output wire [W-1:0] rdata,
    output wire         empty
);
    (* ram_style = "distributed" *) reg [W-1:0] m [0:(1<<A)-1];
    reg [A:0] wb = 0, wg = 0, rb = 0, rg = 0;
    (* ASYNC_REG = "TRUE" *) reg [A:0] wg_r1 = 0, wg_r2 = 0, rg_w1 = 0, rg_w2 = 0;
    wire [A:0] wb_n = wb + 1'b1, rb_n = rb + 1'b1;
    assign full  = wg == {~rg_w2[A:A-1], rg_w2[A-2:0]};
    assign empty = rg == wg_r2;
    assign rdata = m[rb[A-1:0]];
    always @(posedge wclk) begin
        rg_w1 <= rg; rg_w2 <= rg_w1;
        if (wrst) begin wb <= 0; wg <= 0; end
        else if (wen && !full) begin m[wb[A-1:0]] <= wdata; wb <= wb_n; wg <= wb_n ^ (wb_n >> 1); end
    end
    always @(posedge rclk) begin
        wg_r1 <= wg; wg_r2 <= wg_r1;
        if (rrst) begin rb <= 0; rg <= 0; end
        else if (ren && !empty) begin rb <= rb_n; rg <= rb_n ^ (rb_n >> 1); end
    end
endmodule
