// Derandomiser (Galois LFSR, preload 0x018F) + 188-byte TS packetiser with TEI.  model/backend.h Derand.
`timescale 1ns/1ps
module derand (
    input  wire       clk, rst,
    input  wire       in_valid, in_first,
    input  wire       in_tag,             // reset the LFSR: first segment of a field
    input  wire       in_err,             // uncorrectable
    input  wire [7:0] in_data,
    output reg        out_valid, out_first,
    output reg  [7:0] out_data
);
    reg  [15:0] lfsr;
    wire [15:0] st = (in_first && in_tag) ? 16'h018f : lfsr;
    wire [7:0]  pr = {st[2], st[3], st[4], st[5], st[9], st[12], st[13], st[15]};
    wire [15:0] nx = st[0] ? (((st ^ 16'ha638) >> 1) | 16'h8000) : (st >> 1);
    wire [7:0]  x  = in_data ^ pr;
    wire [7:0]  xt = in_first ? {in_err, x[6:0]} : x;

    reg [8:0] q [0:15];                   // {first, byte}; absorbs the inserted sync byte
    reg [3:0] wp, rp;
    reg       synced;
    wire      have = wp != rp;
    always @(posedge clk) begin
        out_valid <= 1'b0; out_first <= 1'b0;
        if (rst) begin wp <= 0; rp <= 0; synced <= 0; lfsr <= 16'h018f; end
        else begin
            if (in_valid) begin q[wp] <= {in_first, xt}; wp <= wp + 1'b1; lfsr <= nx; end
            if (have) begin
                out_valid <= 1'b1;
                if (q[rp][8] && !synced) begin out_data <= 8'h47; out_first <= 1'b1; synced <= 1'b1; end
                else begin out_data <= q[rp][7:0]; rp <= rp + 1'b1; synced <= 1'b0; end
            end
        end
    end
endmodule
