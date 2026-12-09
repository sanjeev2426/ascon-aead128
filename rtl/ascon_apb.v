`timescale 1ns/1ps
// AMBA APB (v2, no wait states) register interface for ascon_aead128.
// 128-bit values are four 32-bit registers, word 0 = bytes 0..3 (most significant).
//
//  Offset  Name       Access  Fields
//  0x00    CTRL       W       [0] START (self-clearing) [1] DECRYPT [2] AD_EMPTY
//  0x04    STATUS     R/W1C   [0] BUSY [1] IN_READY [2] OUT_VALID [3] DONE [4] AUTH_OK
//                             OUT_VALID and DONE are sticky; write 1 to clear
//  0x10-1C KEY0..3    W
//  0x20-2C NONCE0..3  W
//  0x30-3C TAGIN0..3  W       expected tag for decryption
//  0x40-4C DIN0..3    W       next input block
//  0x50    DIN_CTRL   W       [4:0] BYTES (0..16) [8] LAST; the write pushes DIN to the core
//  0x60-6C DOUT0..3   R       last output block (unused bytes zero)
//  0x70    DOUT_BYTES R       [4:0] bytes in DOUT
//  0x80-8C TAG0..3    R       computed tag
// PSLVERR: unmapped address, START while busy, or DIN_CTRL write when IN_READY = 0.
module ascon_apb #(
    parameter integer UNROLL = 1
) (
    input  wire        PCLK,
    input  wire        PRESETn,
    input  wire        PSEL,
    input  wire        PENABLE,
    input  wire        PWRITE,
    input  wire [7:0]  PADDR,
    input  wire [31:0] PWDATA,
    output reg  [31:0] PRDATA,
    output wire        PREADY,
    output wire        PSLVERR,
    output wire        irq_o              // DONE (level)
);
    reg  [127:0] key, nonce, tag_in, din;
    reg  [127:0] dout, tag_r;
    reg  [4:0]   dout_bytes;
    reg          decrypt, ad_empty, out_sticky, done_sticky, auth_r;
    reg          start_p, push_p, push_last;
    reg  [4:0]   push_bytes;

    wire         in_ready, out_valid, done, auth_ok, busy;
    wire [127:0] out_data, tag_out;
    wire [4:0]   out_bytes;

    ascon_aead128 #(.UNROLL(UNROLL)) u_core (
        .clk(PCLK), .rst_n(PRESETn),
        .start_i(start_p), .decrypt_i(decrypt), .ad_empty_i(ad_empty),
        .key_i(key), .nonce_i(nonce), .tag_i(tag_in),
        .in_valid_i(push_p), .in_ready_o(in_ready), .in_data_i(din),
        .in_bytes_i(push_bytes), .in_last_i(push_last),
        .out_valid_o(out_valid), .out_data_o(out_data), .out_bytes_o(out_bytes),
        .done_o(done), .tag_o(tag_out), .auth_ok_o(auth_ok), .busy_o(busy)
    );

    wire access = PSEL && PENABLE;
    wire wr = access && PWRITE;
    wire rd = access && !PWRITE;
    wire [1:0] w = PADDR[3:2];                 // word select inside a 128-bit group

    function mapped;
        input [7:0] a;
        mapped = (a == 8'h00) || (a == 8'h04) || (a[7:4] >= 4'h1 && a[7:4] <= 4'h4) ||
                 (a == 8'h50) || (a[7:4] == 4'h6) || (a == 8'h70) || (a[7:4] == 4'h8);
    endfunction

    wire err_map   = !mapped(PADDR) || (PADDR[1:0] != 2'b00);
    wire err_start = wr && (PADDR == 8'h00) && PWDATA[0] && busy;
    wire err_push  = wr && (PADDR == 8'h50) && !in_ready;
    assign PSLVERR = access && (err_map || err_start || err_push);
    assign PREADY  = 1'b1;
    assign irq_o   = done_sticky;

    function [127:0] set_word;
        input [127:0] v; input [1:0] idx; input [31:0] d;
        begin
            set_word = v;
            set_word[127 - 32*idx -: 32] = d;
        end
    endfunction

    always @(posedge PCLK or negedge PRESETn) begin
        if (!PRESETn) begin
            key <= 0; nonce <= 0; tag_in <= 0; din <= 0;
            decrypt <= 0; ad_empty <= 0; start_p <= 0; push_p <= 0;
            push_last <= 0; push_bytes <= 0;
            dout <= 0; dout_bytes <= 0; tag_r <= 0; auth_r <= 0;
            out_sticky <= 0; done_sticky <= 0;
        end else begin
            start_p <= 1'b0;
            push_p  <= 1'b0;
            if (wr && !PSLVERR) begin
                case (PADDR[7:4])
                    4'h0: if (PADDR[3:2] == 2'd0) begin
                              decrypt  <= PWDATA[1];
                              ad_empty <= PWDATA[2];
                              if (PWDATA[0]) begin
                                  start_p     <= 1'b1;
                                  done_sticky <= 1'b0;
                                  out_sticky  <= 1'b0;
                              end
                          end else if (PADDR[3:2] == 2'd1) begin
                              if (PWDATA[2]) out_sticky  <= 1'b0;
                              if (PWDATA[3]) done_sticky <= 1'b0;
                          end
                    4'h1: key    <= set_word(key, w, PWDATA);
                    4'h2: nonce  <= set_word(nonce, w, PWDATA);
                    4'h3: tag_in <= set_word(tag_in, w, PWDATA);
                    4'h4: din    <= set_word(din, w, PWDATA);
                    4'h5: begin
                              push_p     <= 1'b1;
                              push_bytes <= (PWDATA[4:0] > 5'd16) ? 5'd16 : PWDATA[4:0];
                              push_last  <= PWDATA[8];
                          end
                    default: ;
                endcase
            end
            if (out_valid) begin
                dout <= out_data; dout_bytes <= out_bytes; out_sticky <= 1'b1;
            end
            if (done) begin
                tag_r <= tag_out; auth_r <= auth_ok; done_sticky <= 1'b1;
            end
        end
    end

    // A pushed block is presented to the core for one cycle; in_ready is checked
    // at the DIN_CTRL write, and the core holds in_ready until it accepts.
    always @(*) begin
        PRDATA = 32'd0;
        if (rd) begin
            case (PADDR[7:4])
                4'h0: if (PADDR[3:2] == 2'd1)
                          PRDATA = {27'd0, auth_r, done_sticky, out_sticky, in_ready, busy};
                4'h6: PRDATA = dout[127 - 32*w -: 32];
                4'h7: PRDATA = {27'd0, dout_bytes};
                4'h8: PRDATA = tag_r[127 - 32*w -: 32];
                default: PRDATA = 32'd0;
            endcase
        end
    end
endmodule
