// ============================================================================
// Module: rs_dec
// ATSC A/53 RS(207, 187, t=10) decoder over GF(256), p(x) = 0x11d,
// fcr = 0, prim = alpha (0x02), shortened by 48 from RS(255, 235).
// Matches model/backend.h struct RS byte-for-byte (including uncorrectable
// detection and uncorrected passthrough).
//
// Verilog-2001, single clock, synchronous active-high reset, Spartan-6 /
// ISE 14.7 XST-synthesisable, synchronous-read inferred BRAM, 0 DSP48.
// ============================================================================
`timescale 1ns/1ps

module rs_dec (
    input  wire       clk,
    input  wire       rst,
    input  wire       in_valid,
    input  wire       in_first,
    input  wire       in_tag,
    input  wire [7:0] in_data,
    output reg        out_valid,
    output reg        out_first,
    output reg        out_tag,
    output reg        out_err,
    output reg  [7:0] out_data
);

    // ------------------------------------------------------------------------
    // GF(256) arithmetic helpers (p(x) = x^8 + x^4 + x^3 + x^2 + 1 = 0x11d)
    // ------------------------------------------------------------------------
    function [7:0] gf_mul;
        input [7:0] a;
        input [7:0] b;
        reg [7:0] p;
        reg [7:0] aa;
        integer k;
        begin
            p  = 8'd0;
            aa = a;
            for (k = 0; k < 8; k = k + 1) begin
                if (b[k])
                    p = p ^ aa;
                if (aa[7])
                    aa = {aa[6:0], 1'b0} ^ 8'h1d;
                else
                    aa = {aa[6:0], 1'b0};
            end
            gf_mul = p;
        end
    endfunction

    function [7:0] alpha_pow;
        input integer i;
        begin
            case (i)
                0:  alpha_pow = 8'h01;
                1:  alpha_pow = 8'h02;
                2:  alpha_pow = 8'h04;
                3:  alpha_pow = 8'h08;
                4:  alpha_pow = 8'h10;
                5:  alpha_pow = 8'h20;
                6:  alpha_pow = 8'h40;
                7:  alpha_pow = 8'h80;
                8:  alpha_pow = 8'h1d;
                9:  alpha_pow = 8'h3a;
                10: alpha_pow = 8'h74;
                11: alpha_pow = 8'he8;
                12: alpha_pow = 8'hcd;
                13: alpha_pow = 8'h87;
                14: alpha_pow = 8'h13;
                15: alpha_pow = 8'h26;
                16: alpha_pow = 8'h4c;
                17: alpha_pow = 8'h98;
                18: alpha_pow = 8'h2d;
                19: alpha_pow = 8'h5a;
                default: alpha_pow = 8'h01;
            endcase
        end
    endfunction

    // alpha^((49 * i) mod 255) for Chien search start at j=0 (p=206, inv=49)
    function [7:0] alpha_49_pow;
        input [3:0] i;
        begin
            case (i)
                4'd0:  alpha_49_pow = 8'h01;
                4'd1:  alpha_49_pow = 8'h8c;
                4'd2:  alpha_49_pow = 8'h43;
                4'd3:  alpha_49_pow = 8'h29;
                4'd4:  alpha_49_pow = 8'hc8;
                4'd5:  alpha_49_pow = 8'he9;
                4'd6:  alpha_49_pow = 8'h35;
                4'd7:  alpha_49_pow = 8'hfe;
                4'd8:  alpha_49_pow = 8'h9e;
                4'd9:  alpha_49_pow = 8'h6e;
                4'd10: alpha_49_pow = 8'heb;
                default: alpha_49_pow = 8'h00;
            endcase
        end
    endfunction

    function [7:0] gf_inv_lut;
        input [7:0] a;
        begin
            case (a)
                8'h00: gf_inv_lut = 8'h00; 8'h01: gf_inv_lut = 8'h01; 8'h02: gf_inv_lut = 8'h8e; 8'h03: gf_inv_lut = 8'hf4;
                8'h04: gf_inv_lut = 8'h47; 8'h05: gf_inv_lut = 8'ha7; 8'h06: gf_inv_lut = 8'h7a; 8'h07: gf_inv_lut = 8'hba;
                8'h08: gf_inv_lut = 8'had; 8'h09: gf_inv_lut = 8'h9d; 8'h0a: gf_inv_lut = 8'hdd; 8'h0b: gf_inv_lut = 8'h98;
                8'h0c: gf_inv_lut = 8'h3d; 8'h0d: gf_inv_lut = 8'haa; 8'h0e: gf_inv_lut = 8'h5d; 8'h0f: gf_inv_lut = 8'h96;
                8'h10: gf_inv_lut = 8'hd8; 8'h11: gf_inv_lut = 8'h72; 8'h12: gf_inv_lut = 8'hc0; 8'h13: gf_inv_lut = 8'h58;
                8'h14: gf_inv_lut = 8'he0; 8'h15: gf_inv_lut = 8'h3e; 8'h16: gf_inv_lut = 8'h4c; 8'h17: gf_inv_lut = 8'h66;
                8'h18: gf_inv_lut = 8'h90; 8'h19: gf_inv_lut = 8'hde; 8'h1a: gf_inv_lut = 8'h55; 8'h1b: gf_inv_lut = 8'h80;
                8'h1c: gf_inv_lut = 8'ha0; 8'h1d: gf_inv_lut = 8'h83; 8'h1e: gf_inv_lut = 8'h4b; 8'h1f: gf_inv_lut = 8'h2a;
                8'h20: gf_inv_lut = 8'h6c; 8'h21: gf_inv_lut = 8'hed; 8'h22: gf_inv_lut = 8'h39; 8'h23: gf_inv_lut = 8'h51;
                8'h24: gf_inv_lut = 8'h60; 8'h25: gf_inv_lut = 8'h56; 8'h26: gf_inv_lut = 8'h2c; 8'h27: gf_inv_lut = 8'h8a;
                8'h28: gf_inv_lut = 8'h70; 8'h29: gf_inv_lut = 8'hd0; 8'h2a: gf_inv_lut = 8'h1f; 8'h2b: gf_inv_lut = 8'h4a;
                8'h2c: gf_inv_lut = 8'h26; 8'h2d: gf_inv_lut = 8'h8b; 8'h2e: gf_inv_lut = 8'h33; 8'h2f: gf_inv_lut = 8'h6e;
                8'h30: gf_inv_lut = 8'h48; 8'h31: gf_inv_lut = 8'h89; 8'h32: gf_inv_lut = 8'h6f; 8'h33: gf_inv_lut = 8'h2e;
                8'h34: gf_inv_lut = 8'ha4; 8'h35: gf_inv_lut = 8'hc3; 8'h36: gf_inv_lut = 8'h40; 8'h37: gf_inv_lut = 8'h5e;
                8'h38: gf_inv_lut = 8'h50; 8'h39: gf_inv_lut = 8'h22; 8'h3a: gf_inv_lut = 8'hcf; 8'h3b: gf_inv_lut = 8'ha9;
                8'h3c: gf_inv_lut = 8'hab; 8'h3d: gf_inv_lut = 8'h0c; 8'h3e: gf_inv_lut = 8'h15; 8'h3f: gf_inv_lut = 8'he1;
                8'h40: gf_inv_lut = 8'h36; 8'h41: gf_inv_lut = 8'h5f; 8'h42: gf_inv_lut = 8'hf8; 8'h43: gf_inv_lut = 8'hd5;
                8'h44: gf_inv_lut = 8'h92; 8'h45: gf_inv_lut = 8'h4e; 8'h46: gf_inv_lut = 8'ha6; 8'h47: gf_inv_lut = 8'h04;
                8'h48: gf_inv_lut = 8'h30; 8'h49: gf_inv_lut = 8'h88; 8'h4a: gf_inv_lut = 8'h2b; 8'h4b: gf_inv_lut = 8'h1e;
                8'h4c: gf_inv_lut = 8'h16; 8'h4d: gf_inv_lut = 8'h67; 8'h4e: gf_inv_lut = 8'h45; 8'h4f: gf_inv_lut = 8'h93;
                8'h50: gf_inv_lut = 8'h38; 8'h51: gf_inv_lut = 8'h23; 8'h52: gf_inv_lut = 8'h68; 8'h53: gf_inv_lut = 8'h8c;
                8'h54: gf_inv_lut = 8'h81; 8'h55: gf_inv_lut = 8'h1a; 8'h56: gf_inv_lut = 8'h25; 8'h57: gf_inv_lut = 8'h61;
                8'h58: gf_inv_lut = 8'h13; 8'h59: gf_inv_lut = 8'hc1; 8'h5a: gf_inv_lut = 8'hcb; 8'h5b: gf_inv_lut = 8'h63;
                8'h5c: gf_inv_lut = 8'h97; 8'h5d: gf_inv_lut = 8'h0e; 8'h5e: gf_inv_lut = 8'h37; 8'h5f: gf_inv_lut = 8'h41;
                8'h60: gf_inv_lut = 8'h24; 8'h61: gf_inv_lut = 8'h57; 8'h62: gf_inv_lut = 8'hca; 8'h63: gf_inv_lut = 8'h5b;
                8'h64: gf_inv_lut = 8'hb9; 8'h65: gf_inv_lut = 8'hc4; 8'h66: gf_inv_lut = 8'h17; 8'h67: gf_inv_lut = 8'h4d;
                8'h68: gf_inv_lut = 8'h52; 8'h69: gf_inv_lut = 8'h8d; 8'h6a: gf_inv_lut = 8'hef; 8'h6b: gf_inv_lut = 8'hb3;
                8'h6c: gf_inv_lut = 8'h20; 8'h6d: gf_inv_lut = 8'hec; 8'h6e: gf_inv_lut = 8'h2f; 8'h6f: gf_inv_lut = 8'h32;
                8'h70: gf_inv_lut = 8'h28; 8'h71: gf_inv_lut = 8'hd1; 8'h72: gf_inv_lut = 8'h11; 8'h73: gf_inv_lut = 8'hd9;
                8'h74: gf_inv_lut = 8'he9; 8'h75: gf_inv_lut = 8'hfb; 8'h76: gf_inv_lut = 8'hda; 8'h77: gf_inv_lut = 8'h79;
                8'h78: gf_inv_lut = 8'hdb; 8'h79: gf_inv_lut = 8'h77; 8'h7a: gf_inv_lut = 8'h06; 8'h7b: gf_inv_lut = 8'hbb;
                8'h7c: gf_inv_lut = 8'h84; 8'h7d: gf_inv_lut = 8'hcd; 8'h7e: gf_inv_lut = 8'hfe; 8'h7f: gf_inv_lut = 8'hfc;
                8'h80: gf_inv_lut = 8'h1b; 8'h81: gf_inv_lut = 8'h54; 8'h82: gf_inv_lut = 8'ha1; 8'h83: gf_inv_lut = 8'h1d;
                8'h84: gf_inv_lut = 8'h7c; 8'h85: gf_inv_lut = 8'hcc; 8'h86: gf_inv_lut = 8'he4; 8'h87: gf_inv_lut = 8'hb0;
                8'h88: gf_inv_lut = 8'h49; 8'h89: gf_inv_lut = 8'h31; 8'h8a: gf_inv_lut = 8'h27; 8'h8b: gf_inv_lut = 8'h2d;
                8'h8c: gf_inv_lut = 8'h53; 8'h8d: gf_inv_lut = 8'h69; 8'h8e: gf_inv_lut = 8'h02; 8'h8f: gf_inv_lut = 8'hf5;
                8'h90: gf_inv_lut = 8'h18; 8'h91: gf_inv_lut = 8'hdf; 8'h92: gf_inv_lut = 8'h44; 8'h93: gf_inv_lut = 8'h4f;
                8'h94: gf_inv_lut = 8'h9b; 8'h95: gf_inv_lut = 8'hbc; 8'h96: gf_inv_lut = 8'h0f; 8'h97: gf_inv_lut = 8'h5c;
                8'h98: gf_inv_lut = 8'h0b; 8'h99: gf_inv_lut = 8'hdc; 8'h9a: gf_inv_lut = 8'hbd; 8'h9b: gf_inv_lut = 8'h94;
                8'h9c: gf_inv_lut = 8'hac; 8'h9d: gf_inv_lut = 8'h09; 8'h9e: gf_inv_lut = 8'hc7; 8'h9f: gf_inv_lut = 8'ha2;
                8'ha0: gf_inv_lut = 8'h1c; 8'ha1: gf_inv_lut = 8'h82; 8'ha2: gf_inv_lut = 8'h9f; 8'ha3: gf_inv_lut = 8'hc6;
                8'ha4: gf_inv_lut = 8'h34; 8'ha5: gf_inv_lut = 8'hc2; 8'ha6: gf_inv_lut = 8'h46; 8'ha7: gf_inv_lut = 8'h05;
                8'ha8: gf_inv_lut = 8'hce; 8'ha9: gf_inv_lut = 8'h3b; 8'haa: gf_inv_lut = 8'h0d; 8'hab: gf_inv_lut = 8'h3c;
                8'hac: gf_inv_lut = 8'h9c; 8'had: gf_inv_lut = 8'h08; 8'hae: gf_inv_lut = 8'hbe; 8'haf: gf_inv_lut = 8'hb7;
                8'hb0: gf_inv_lut = 8'h87; 8'hb1: gf_inv_lut = 8'he5; 8'hb2: gf_inv_lut = 8'hee; 8'hb3: gf_inv_lut = 8'h6b;
                8'hb4: gf_inv_lut = 8'heb; 8'hb5: gf_inv_lut = 8'hf2; 8'hb6: gf_inv_lut = 8'hbf; 8'hb7: gf_inv_lut = 8'haf;
                8'hb8: gf_inv_lut = 8'hc5; 8'hb9: gf_inv_lut = 8'h64; 8'hba: gf_inv_lut = 8'h07; 8'hbb: gf_inv_lut = 8'h7b;
                8'hbc: gf_inv_lut = 8'h95; 8'hbd: gf_inv_lut = 8'h9a; 8'hbe: gf_inv_lut = 8'hae; 8'hbf: gf_inv_lut = 8'hb6;
                8'hc0: gf_inv_lut = 8'h12; 8'hc1: gf_inv_lut = 8'h59; 8'hc2: gf_inv_lut = 8'ha5; 8'hc3: gf_inv_lut = 8'h35;
                8'hc4: gf_inv_lut = 8'h65; 8'hc5: gf_inv_lut = 8'hb8; 8'hc6: gf_inv_lut = 8'ha3; 8'hc7: gf_inv_lut = 8'h9e;
                8'hc8: gf_inv_lut = 8'hd2; 8'hc9: gf_inv_lut = 8'hf7; 8'hca: gf_inv_lut = 8'h62; 8'hcb: gf_inv_lut = 8'h5a;
                8'hcc: gf_inv_lut = 8'h85; 8'hcd: gf_inv_lut = 8'h7d; 8'hce: gf_inv_lut = 8'ha8; 8'hcf: gf_inv_lut = 8'h3a;
                8'hd0: gf_inv_lut = 8'h29; 8'hd1: gf_inv_lut = 8'h71; 8'hd2: gf_inv_lut = 8'hc8; 8'hd3: gf_inv_lut = 8'hf6;
                8'hd4: gf_inv_lut = 8'hf9; 8'hd5: gf_inv_lut = 8'h43; 8'hd6: gf_inv_lut = 8'hd7; 8'hd7: gf_inv_lut = 8'hd6;
                8'hd8: gf_inv_lut = 8'h10; 8'hd9: gf_inv_lut = 8'h73; 8'hda: gf_inv_lut = 8'h76; 8'hdb: gf_inv_lut = 8'h78;
                8'hdc: gf_inv_lut = 8'h99; 8'hdd: gf_inv_lut = 8'h0a; 8'hde: gf_inv_lut = 8'h19; 8'hdf: gf_inv_lut = 8'h91;
                8'he0: gf_inv_lut = 8'h14; 8'he1: gf_inv_lut = 8'h3f; 8'he2: gf_inv_lut = 8'he6; 8'he3: gf_inv_lut = 8'hf0;
                8'he4: gf_inv_lut = 8'h86; 8'he5: gf_inv_lut = 8'hb1; 8'he6: gf_inv_lut = 8'he2; 8'he7: gf_inv_lut = 8'hf1;
                8'he8: gf_inv_lut = 8'hfa; 8'he9: gf_inv_lut = 8'h74; 8'hea: gf_inv_lut = 8'hf3; 8'heb: gf_inv_lut = 8'hb4;
                8'hec: gf_inv_lut = 8'h6d; 8'hed: gf_inv_lut = 8'h21; 8'hee: gf_inv_lut = 8'hb2; 8'hef: gf_inv_lut = 8'h6a;
                8'hf0: gf_inv_lut = 8'he3; 8'hf1: gf_inv_lut = 8'he7; 8'hf2: gf_inv_lut = 8'hb5; 8'hf3: gf_inv_lut = 8'hea;
                8'hf4: gf_inv_lut = 8'h03; 8'hf5: gf_inv_lut = 8'h8f; 8'hf6: gf_inv_lut = 8'hd3; 8'hf7: gf_inv_lut = 8'hc9;
                8'hf8: gf_inv_lut = 8'h42; 8'hf9: gf_inv_lut = 8'hd4; 8'hfa: gf_inv_lut = 8'he8; 8'hfb: gf_inv_lut = 8'h75;
                8'hfc: gf_inv_lut = 8'h7f; 8'hfd: gf_inv_lut = 8'hff; 8'hfe: gf_inv_lut = 8'h7e; 8'hff: gf_inv_lut = 8'hfd;
            endcase
        end
    endfunction

    // ------------------------------------------------------------------------
    // FSM states
    // ------------------------------------------------------------------------
    localparam [4:0]
        ST_IDLE       = 5'd0,
        ST_RECV       = 5'd1,
        ST_SYND_CHK   = 5'd2,
        ST_BM_DISC    = 5'd3,
        ST_BM_INV     = 5'd4,
        ST_BM_UPD     = 5'd5,
        ST_BM_DONE    = 5'd6,
        ST_OMEGA      = 5'd7,
        ST_CHIEN_INIT = 5'd8,
        ST_CHIEN      = 5'd9,
        ST_FORNEY_NUM = 5'd10,
        ST_FORNEY_VAL = 5'd11,
        ST_CHIEN_DONE = 5'd12,
        ST_PATCH_RD   = 5'd13,
        ST_PATCH_WR   = 5'd14,
        ST_OUT_PRE    = 5'd15,
        ST_OUT        = 5'd16;

    reg [4:0] state;
    reg       mul_phase; // 0 = fetch operands into mul_a_r/mul_b_r, 1 = consume mul_p

    // ------------------------------------------------------------------------
    // Codeword data RAM (187 bytes stored in 256x8 synchronous-read BRAM)
    // ------------------------------------------------------------------------
    (* ram_style = "block" *) reg [7:0] cw_ram [0:255];
    reg  [7:0] cw_rd_data;
    reg        cw_we;
    reg  [7:0] cw_addr;
    reg  [7:0] cw_wdata;

    always @(posedge clk) begin
        if (cw_we)
            cw_ram[cw_addr] <= cw_wdata;
        cw_rd_data <= cw_ram[cw_addr];
    end

    // ------------------------------------------------------------------------
    // Internal arrays & registers
    // ------------------------------------------------------------------------
    reg [7:0] S   [0:19];
    reg [7:0] C   [0:20];
    reg [7:0] B   [0:20];
    reg [7:0] T   [0:20];
    reg [7:0] W   [0:19];
    reg [7:0] ce  [0:10];
    reg [7:0] pos [0:15];
    reg [7:0] val [0:15];

    reg [7:0] in_cnt;
    reg       tag_reg;
    reg       err_reg;

    reg [4:0] L;
    reg [4:0] m;
    reg [7:0] bm_b;
    reg [7:0] bm_d;
    reg [7:0] bm_f;
    reg [4:0] bm_n;
    reg [4:0] idx;
    reg [4:0] idx2;

    reg [7:0] x_inv;
    reg [7:0] ch_j;
    reg [3:0] found;
    reg [7:0] fn_num;
    reg [7:0] fn_den;

    reg [3:0] patch_idx;
    reg [7:0] out_idx;

    // Registered GF(256) multiplier inputs & staged read operands
    reg  [7:0] mul_a_r;
    reg  [7:0] mul_b_r;
    reg  [7:0] acc_old_r;
    wire [7:0] mul_p = gf_mul(mul_a_r, mul_b_r);

    // Registered GF(256) inverse ROM
    reg [7:0] inv_addr;
    reg [7:0] inv_q;

    always @(*) begin
        if (state == ST_BM_DISC || state == ST_BM_INV)     // held through the settle cycle of ST_BM_INV
            inv_addr = bm_b;
        else
            inv_addr = fn_den;
    end

    always @(posedge clk) begin
        inv_q <= gf_inv_lut(inv_addr);
    end

    // ------------------------------------------------------------------------
    // Shared array read muxes (1 per array for minimal LUTs & clean timing)
    // ------------------------------------------------------------------------
    wire [4:0] bm_s_idx   = bm_n - idx;
    wire [4:0] bm_upd_pos = idx + m;
    wire [4:0] om_s_idx   = idx - idx2;
    wire [4:0] bm_n_plus1 = bm_n + 5'd1;

    reg  [4:0] s_rd_addr;
    reg  [4:0] c_rd_addr;
    reg  [4:0] w_rd_addr;

    always @(*) begin
        case (state)
            ST_BM_DISC: s_rd_addr = (idx <= L) ? bm_s_idx : bm_n_plus1;
            ST_BM_UPD:  s_rd_addr = bm_n_plus1;
            ST_OMEGA:   s_rd_addr = om_s_idx;
            default:    s_rd_addr = 5'd0;
        endcase
    end

    always @(*) begin
        case (state)
            ST_BM_DISC:    c_rd_addr = idx;
            ST_BM_UPD:     c_rd_addr = bm_upd_pos;
            ST_OMEGA:      c_rd_addr = idx2;
            ST_CHIEN_INIT: c_rd_addr = idx;
            default:       c_rd_addr = 5'd0;
        endcase
    end

    always @(*) begin
        case (state)
            ST_OMEGA:      w_rd_addr = idx;
            ST_FORNEY_NUM: w_rd_addr = idx;
            default:       w_rd_addr = 5'd0;
        endcase
    end

    // Timing: address selection and array read are separate clocks.  The arithmetic states run every other
    // clock ("go"), so the registered addresses always belong to the current state and counters.
    reg [4:0] s_rd_q, c_rd_q, w_rd_q, b_rd_q;
    always @(posedge clk) begin s_rd_q <= s_rd_addr; c_rd_q <= c_rd_addr; w_rd_q <= w_rd_addr; b_rd_q <= idx; end
    wire [7:0] s_rd_val = S[s_rd_q];
    wire [7:0] c_rd_val = C[c_rd_q];
    wire [7:0] b_rd_val = B[b_rd_q];
    wire [7:0] w_rd_val = W[w_rd_q];

    wire slow = state == ST_BM_DISC || state == ST_BM_INV || state == ST_BM_UPD || state == ST_OMEGA ||
                state == ST_CHIEN_INIT || state == ST_FORNEY_NUM || state == ST_FORNEY_VAL;
    reg  tick;
    wire go = !slow || tick;
    always @(posedge clk) tick <= !rst && slow && !tick;

    // Combinational status vectors
    wire [7:0] any_synd_vec =
        S[0]  | S[1]  | S[2]  | S[3]  | S[4]  |
        S[5]  | S[6]  | S[7]  | S[8]  | S[9]  |
        S[10] | S[11] | S[12] | S[13] | S[14] |
        S[15] | S[16] | S[17] | S[18] | S[19];
    wire any_synd = |any_synd_vec;

    wire [7:0] ch_v =
        ce[0] ^ ce[1] ^ ce[2] ^ ce[3] ^ ce[4] ^
        ce[5] ^ ce[6] ^ ce[7] ^ ce[8] ^ ce[9] ^ ce[10];

    wire [7:0] ch_den_scaled =
        ce[1] ^ ce[3] ^ ce[5] ^ ce[7] ^ ce[9];

    // Codeword RAM control mux
    always @(*) begin
        cw_we    = 1'b0;
        cw_addr  = 8'd0;
        cw_wdata = 8'd0;
        if ((state == ST_IDLE || state == ST_RECV) && in_valid && in_first) begin
            cw_we    = 1'b1;
            cw_addr  = 8'd0;
            cw_wdata = in_data;
        end else if (state == ST_RECV && in_valid && (in_cnt < 8'd187)) begin
            cw_we    = 1'b1;
            cw_addr  = in_cnt;
            cw_wdata = in_data;
        end else if (state == ST_PATCH_RD) begin
            cw_we    = 1'b0;
            cw_addr  = pos[patch_idx];
        end else if (state == ST_PATCH_WR) begin
            cw_we    = 1'b1;
            cw_addr  = pos[patch_idx];
            cw_wdata = cw_rd_data ^ val[patch_idx];
        end else if (state == ST_OUT_PRE) begin
            cw_we    = 1'b0;
            cw_addr  = 8'd0;
        end else if (state == ST_OUT) begin
            cw_we    = 1'b0;
            cw_addr  = out_idx + 8'd1;
        end
    end

    wire chien_step = ((state == ST_CHIEN) && (ch_v != 8'd0)) ||
                      ((state == ST_FORNEY_VAL) && mul_phase && go);

    // ------------------------------------------------------------------------
    // Main sequential FSM
    // ------------------------------------------------------------------------
    integer i;

    always @(posedge clk) begin
        if (rst) begin
            state     <= ST_IDLE;
            mul_phase <= 1'b0;
            in_cnt    <= 8'd0;
            tag_reg   <= 1'b0;
            err_reg   <= 1'b0;
            L         <= 5'd0;
            m         <= 5'd1;
            bm_b      <= 8'd1;
            bm_d      <= 8'd0;
            bm_f      <= 8'd0;
            bm_n      <= 5'd0;
            idx       <= 5'd0;
            idx2      <= 5'd0;
            x_inv     <= 8'd1;
            ch_j      <= 8'd0;
            found     <= 4'd0;
            fn_num    <= 8'd0;
            fn_den    <= 8'd0;
            patch_idx <= 4'd0;
            out_idx   <= 8'd0;
            mul_a_r   <= 8'd0;
            mul_b_r   <= 8'd0;
            acc_old_r <= 8'd0;
            out_valid <= 1'b0;
            out_first <= 1'b0;
            out_tag   <= 1'b0;
            out_err   <= 1'b0;
            out_data  <= 8'd0;
        end else begin
            // Default output strobe deassertion
            out_valid <= 1'b0;
            out_first <= 1'b0;

            // Advance Chien running terms when stepping to next symbol position
            if (chien_step) begin
                for (i = 1; i <= 10; i = i + 1)
                    ce[i] <= gf_mul(ce[i], alpha_pow(i));
                x_inv <= gf_mul(x_inv, 8'h02);
            end

            if (go) case (state)
                ST_IDLE: begin
                    mul_phase <= 1'b0;
                    if (in_valid && in_first) begin
                        tag_reg <= in_tag;
                        for (i = 0; i < 20; i = i + 1)
                            S[i] <= in_data;
                        in_cnt <= 8'd1;
                        state  <= ST_RECV;
                    end
                end

                ST_RECV: begin
                    if (in_valid) begin
                        if (in_first) begin
                            tag_reg <= in_tag;
                            for (i = 0; i < 20; i = i + 1)
                                S[i] <= in_data;
                            in_cnt <= 8'd1;
                        end else begin
                            for (i = 0; i < 20; i = i + 1)
                                S[i] <= gf_mul(S[i], alpha_pow(i)) ^ in_data;
                            if (in_cnt == 8'd206) begin
                                state <= ST_SYND_CHK;
                            end else begin
                                in_cnt <= in_cnt + 8'd1;
                            end
                        end
                    end
                end

                ST_SYND_CHK: begin
                    if (!any_synd) begin
                        err_reg <= 1'b0;
                        state   <= ST_OUT_PRE;
                    end else begin
                        C[0] <= 8'd1;
                        B[0] <= 8'd1;
                        for (i = 1; i < 21; i = i + 1) begin
                            C[i] <= 8'd0;
                            B[i] <= 8'd0;
                        end
                        bm_b      <= 8'd1;
                        L         <= 5'd0;
                        m         <= 5'd1;
                        bm_n      <= 5'd0;
                        bm_d      <= S[0];
                        idx       <= 5'd1;
                        mul_phase <= 1'b0;
                        state     <= ST_BM_DISC;
                    end
                end

                ST_BM_DISC: begin
                    if (idx <= L) begin
                        if (!mul_phase) begin
                            mul_a_r   <= c_rd_val;
                            mul_b_r   <= s_rd_val;
                            mul_phase <= 1'b1;
                        end else begin
                            bm_d      <= bm_d ^ mul_p;
                            idx       <= idx + 5'd1;
                            mul_phase <= 1'b0;
                        end
                    end else begin
                        mul_phase <= 1'b0;
                        if (bm_d == 8'd0) begin
                            m <= m + 5'd1;
                            if (bm_n == 5'd19) begin
                                state <= ST_BM_DONE;
                            end else begin
                                bm_n <= bm_n_plus1;
                                bm_d <= s_rd_val;
                                idx  <= 5'd1;
                            end
                        end else begin
                            for (i = 0; i < 21; i = i + 1)
                                T[i] <= C[i];
                            state <= ST_BM_INV;
                        end
                    end
                end

                ST_BM_INV: begin
                    if (!mul_phase) begin
                        mul_a_r   <= bm_d;
                        mul_b_r   <= inv_q;
                        mul_phase <= 1'b1;
                    end else begin
                        bm_f      <= mul_p;
                        idx       <= 5'd0;
                        mul_phase <= 1'b0;
                        state     <= ST_BM_UPD;
                    end
                end

                ST_BM_UPD: begin
                    if (!mul_phase) begin
                        mul_a_r   <= bm_f;
                        mul_b_r   <= b_rd_val;
                        acc_old_r <= c_rd_val;
                        mul_phase <= 1'b1;
                    end else begin
                        C[bm_upd_pos] <= acc_old_r ^ mul_p;
                        mul_phase     <= 1'b0;
                        if (bm_upd_pos == 5'd20) begin
                            if ({L, 1'b0} <= {1'b0, bm_n}) begin
                                L    <= bm_n_plus1 - L;
                                for (i = 0; i < 21; i = i + 1)
                                    B[i] <= T[i];
                                bm_b <= bm_d;
                                m    <= 5'd1;
                            end else begin
                                m <= m + 5'd1;
                            end
                            if (bm_n == 5'd19) begin
                                state <= ST_BM_DONE;
                            end else begin
                                bm_n  <= bm_n_plus1;
                                bm_d  <= s_rd_val;
                                idx   <= 5'd1;
                                state <= ST_BM_DISC;
                            end
                        end else begin
                            idx <= idx + 5'd1;
                        end
                    end
                end

                ST_BM_DONE: begin
                    mul_phase <= 1'b0;
                    if (L > 5'd10) begin
                        err_reg <= 1'b1;
                        state   <= ST_OUT_PRE;
                    end else begin
                        for (i = 0; i < 20; i = i + 1)
                            W[i] <= 8'd0;
                        idx   <= 5'd0;
                        idx2  <= 5'd0;
                        state <= ST_OMEGA;
                    end
                end

                ST_OMEGA: begin
                    if (!mul_phase) begin
                        mul_a_r   <= s_rd_val;
                        mul_b_r   <= c_rd_val;
                        acc_old_r <= w_rd_val;
                        mul_phase <= 1'b1;
                    end else begin
                        W[idx]    <= acc_old_r ^ mul_p;
                        mul_phase <= 1'b0;
                        if ((idx2 == L) || (idx2 == idx)) begin
                            if (idx == 5'd19) begin
                                idx   <= 5'd0;
                                state <= ST_CHIEN_INIT;
                            end else begin
                                idx  <= idx + 5'd1;
                                idx2 <= 5'd0;
                            end
                        end else begin
                            idx2 <= idx2 + 5'd1;
                        end
                    end
                end

                ST_CHIEN_INIT: begin
                    if (!mul_phase) begin
                        mul_a_r   <= c_rd_val;
                        mul_b_r   <= alpha_49_pow(idx[3:0]);
                        mul_phase <= 1'b1;
                    end else begin
                        ce[idx[3:0]] <= (idx <= L) ? mul_p : 8'd0;
                        mul_phase    <= 1'b0;
                        if (idx == 5'd10) begin
                            ch_j  <= 8'd0;
                            x_inv <= 8'h8c; // alpha^49
                            found <= 4'd0;
                            state <= ST_CHIEN;
                        end else begin
                            idx <= idx + 5'd1;
                        end
                    end
                end

                ST_CHIEN: begin
                    mul_phase <= 1'b0;
                    if (ch_v != 8'd0) begin
                        if (ch_j == 8'd206) begin
                            state <= ST_CHIEN_DONE;
                        end else begin
                            ch_j <= ch_j + 8'd1;
                        end
                    end else begin
                        if ((ch_den_scaled == 8'd0) || (found == 4'd10)) begin
                            err_reg <= 1'b1;
                            state   <= ST_OUT_PRE;
                        end else begin
                            fn_den <= ch_den_scaled;
                            fn_num <= W[19];
                            idx    <= 5'd18;
                            state  <= ST_FORNEY_NUM;
                        end
                    end
                end

                ST_FORNEY_NUM: begin
                    if (!mul_phase) begin
                        mul_a_r   <= fn_num;
                        mul_b_r   <= x_inv;
                        acc_old_r <= w_rd_val;
                        mul_phase <= 1'b1;
                    end else begin
                        fn_num    <= mul_p ^ acc_old_r;
                        mul_phase <= 1'b0;
                        if (idx == 5'd0) begin
                            state <= ST_FORNEY_VAL;
                        end else begin
                            idx <= idx - 5'd1;
                        end
                    end
                end

                ST_FORNEY_VAL: begin
                    if (!mul_phase) begin
                        mul_a_r   <= fn_num;
                        mul_b_r   <= inv_q;
                        mul_phase <= 1'b1;
                    end else begin
                        pos[found] <= ch_j;
                        val[found] <= mul_p;
                        found      <= found + 4'd1;
                        mul_phase  <= 1'b0;
                        if (ch_j == 8'd206) begin
                            state <= ST_CHIEN_DONE;
                        end else begin
                            ch_j  <= ch_j + 8'd1;
                            state <= ST_CHIEN;
                        end
                    end
                end

                ST_CHIEN_DONE: begin
                    if ({1'b0, found} != L) begin
                        err_reg <= 1'b1;
                        state   <= ST_OUT_PRE;
                    end else begin
                        err_reg <= 1'b0;
                        if (found == 4'd0) begin
                            state <= ST_OUT_PRE;
                        end else begin
                            patch_idx <= 4'd0;
                            state     <= ST_PATCH_RD;
                        end
                    end
                end

                ST_PATCH_RD: begin
                    if (pos[patch_idx] < 8'd187) begin
                        state <= ST_PATCH_WR;
                    end else begin
                        if ((patch_idx + 4'd1) == found) begin
                            state <= ST_OUT_PRE;
                        end else begin
                            patch_idx <= patch_idx + 4'd1;
                        end
                    end
                end

                ST_PATCH_WR: begin
                    if ((patch_idx + 4'd1) == found) begin
                        state <= ST_OUT_PRE;
                    end else begin
                        patch_idx <= patch_idx + 4'd1;
                        state     <= ST_PATCH_RD;
                    end
                end

                ST_OUT_PRE: begin
                    out_idx <= 8'd0;
                    state   <= ST_OUT;
                end

                ST_OUT: begin
                    out_valid <= 1'b1;
                    out_first <= (out_idx == 8'd0);
                    out_tag   <= tag_reg;
                    out_err   <= err_reg;
                    out_data  <= cw_rd_data;
                    if (out_idx == 8'd186) begin
                        state <= ST_IDLE;
                    end else begin
                        out_idx <= out_idx + 8'd1;
                    end
                end

                default: begin
                    state <= ST_IDLE;
                end
            endcase
        end
    end

endmodule
