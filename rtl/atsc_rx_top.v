// ATSC 8VSB receiver: complex baseband at 2 samples/symbol (21.524476 MSps) -> MPEG-TS bytes.
// One 100 MHz clock.  in_valid must be >= 4 clocks apart (pace the clock-crossing FIFO accordingly).
// Behaviour = model/rx.cpp.
`timescale 1ns/1ps
module atsc_rx_top #(parameter WATCHDOG = 5 * 313 * 832 * 2) (
    input  wire               clk, rst,
    input  wire               in_valid,
    input  wire signed [15:0] in_i, in_q,
    output wire               ts_valid, ts_first,
    output wire [7:0]         ts_data,
    output wire               st_sync,      // segment sync locked
    output wire               st_field,     // field sync seen since the last restart
    output reg                st_restart    // pulse: acquisition restarted (no field sync for WATCHDOG samples)
);
    reg clr;
    // one reset register per block: a single net to every flip-flop does not meet 100 MHz
    (* equivalent_register_removal = "no", max_fanout = "64" *) reg rst_fe, rst_sym, rst_eq, rst_be;
    always @(posedge clk) begin rst_fe <= rst; rst_sym <= rst; rst_eq <= rst; rst_be <= rst; end
    // ---------- sample-rate chain ----------
    wire rvi, rvq, pv, av; wire signed [17:0] ri, rq, p; wire signed [12:0] a;
    rrc_fir u_rrci (.clk(clk), .rst(rst_fe), .in_valid(in_valid), .in_data(in_i), .out_valid(rvi), .out_data(ri));
    rrc_fir u_rrcq (.clk(clk), .rst(rst_fe), .in_valid(in_valid), .in_data(in_q), .out_valid(rvq), .out_data(rq));
    reg [31:0] fp_idx;                                   // index of the sample entering the carrier loop
    reg [31:0] narrow_at; reg armed;
    // latched: a ">=" compare on the free-running index would fall back to wide when it wraps (every 199 s)
    reg narrow_l;
    wire narrow = armed && (narrow_l || fp_idx == narrow_at);
    always @(posedge clk) if (rst || !armed) narrow_l <= 0; else if (narrow) narrow_l <= 1;
    always @(posedge clk) if (rst) fp_idx <= 0; else if (rvi) fp_idx <= fp_idx + 1'b1;
    fpll u_pll (.clk(clk), .rst(rst_fe), .clr(clr), .narrow(narrow), .in_valid(rvi), .in_i(ri), .in_q(rq), .out_valid(pv), .out_data(p));
    dcagc u_agc (.clk(clk), .rst(rst_fe), .clr(clr), .in_valid(pv), .in_data(p), .out_valid(av), .out_data(a));
    // ---------- symbol-rate chain ----------
    wire sv, ssop, fv, fsop, f2, found, seg_done, seg_ok, fs_seen; wire signed [12:0] s, fsym; wire signed [9:0] fsn;
    seg_sync u_sync (.clk(clk), .rst(rst_sym), .clr(clr), .in_valid(av), .in_data(a), .out_valid(sv), .out_sop(ssop), .out_data(s), .locked(st_sync));
    field_sync u_fs (.clk(clk), .rst(rst_sym), .clr(clr), .in_valid(sv), .in_sop(ssop), .in_sym(s),
                     .out_valid(fv), .out_sop(fsop), .out_sym(fsym), .out_segno(fsn), .out_field2(f2), .out_found(found),
                     .seg_done(seg_done), .seg_ok(seg_ok), .fs_seen(fs_seen));
    wire ev, esop; wire [8:0] esn; wire signed [9:0] esoft;
    equalizer u_eq (.clk(clk), .rst(rst_eq), .clr(clr), .in_valid(fv), .in_sop(fsop), .in_sym(fsym), .in_segno(fsn),
                    .in_field2(f2), .in_found(found), .out_valid(ev), .out_sop(esop), .out_segno(esn), .out_soft(esoft));
    // the back end realigns by itself at segment number 0 after any gap, so it is not cleared on restart
    atsc_backend u_be (.clk(clk), .rst(rst_be), .in_valid(ev), .in_sop(esop), .in_segno(esn), .in_soft(esoft),
                       .ts_valid(ts_valid), .ts_first(ts_first), .ts_data(ts_data));
    // ---------- loop control and watchdog ----------
    reg [31:0] nin, emit_idx, last_fs;
    wire [31:0] bound = emit_idx + 32'd2048;             // next multiple of 8192 after emit + 2048
    assign st_field = armed;
    always @(posedge clk) begin
        clr <= 1'b0; st_restart <= 1'b0;
        if (rst) begin nin <= 0; emit_idx <= 0; last_fs <= 0; armed <= 0; narrow_at <= 0; end
        else begin
            if (in_valid) nin <= nin + 1'b1;
            if (sv && ssop) emit_idx <= nin - 1'b1;
            if (seg_done && fs_seen) begin
                last_fs <= emit_idx;
                if (!armed) begin armed <= 1'b1; narrow_at <= {bound[31:13] + 1'b1, 13'd0}; end
            end else if (nin - last_fs > WATCHDOG) begin
                clr <= 1'b1; st_restart <= 1'b1; last_fs <= nin; armed <= 1'b0;
            end
        end
    end
endmodule
