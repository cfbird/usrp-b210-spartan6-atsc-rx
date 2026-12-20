`timescale 1ns/1ps
// Equalised soft symbols -> MPEG-TS bytes.
module atsc_backend (
    input  wire              clk, rst,
    input  wire              in_valid, in_sop,
    input  wire [8:0]        in_segno,
    input  wire signed [9:0] in_soft,
    output wire              ts_valid, ts_first,
    output wire [7:0]        ts_data
);
    wire tv, tf, dv, df, dt; wire [8:0] tsn; wire [7:0] td, dd;
    wire rv, rf, rt, re;     wire [7:0] rd;
    trellis_dec u_tr (.clk(clk), .rst(rst), .in_valid(in_valid), .in_sop(in_sop), .in_segno(in_segno), .in_soft(in_soft),
                      .out_valid(tv), .out_first(tf), .out_segno(tsn), .out_data(td));
    deint u_di (.clk(clk), .rst(rst), .in_valid(tv), .in_first(tf), .in_segno(tsn), .in_data(td),
                .out_valid(dv), .out_first(df), .out_tag(dt), .out_data(dd));
    rs_dec u_rs (.clk(clk), .rst(rst), .in_valid(dv), .in_first(df), .in_tag(dt), .in_data(dd),
                 .out_valid(rv), .out_first(rf), .out_tag(rt), .out_err(re), .out_data(rd));
    derand u_de (.clk(clk), .rst(rst), .in_valid(rv), .in_first(rf), .in_tag(rt), .in_err(re), .in_data(rd),
                 .out_valid(ts_valid), .out_first(ts_first), .out_data(ts_data));
endmodule
