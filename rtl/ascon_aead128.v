`timescale 1ns/1ps
// Ascon-AEAD128 (NIST SP 800-232) encryption/decryption core.
//
// Data buses carry bytes in order, byte 0 in bits [127:120] (the order of a
// hex string). Internally the state uses the spec's little-endian 64-bit words.
//
// Protocol
//   1. Pulse start_i with key_i, nonce_i, decrypt_i, ad_empty_i (1 = no
//      associated data) and, for decryption, tag_i (expected tag).
//   2. If ad_empty_i = 0: send AD blocks (in_bytes_i = 1..16, all but the last
//      block full), in_last_i on the last block.
//   3. Send message blocks (plaintext to encrypt, ciphertext to decrypt), all
//      but the last full; the last block may hold 0..15 or 16 bytes. An empty
//      message is one block with in_bytes_i = 0 and in_last_i = 1.
//   A block is accepted when in_valid_i && in_ready_o.
//   Each message block produces out_valid_o for one cycle with out_data_o
//   (unused bytes zero). done_o pulses with tag_o and, for decryption, auth_ok_o.
//   For decryption the host must discard the output unless auth_ok_o = 1.
module ascon_aead128 #(
    parameter integer UNROLL = 1          // permutation rounds per cycle: 1, 2 or 4
) (
    input  wire         clk,
    input  wire         rst_n,
    // command
    input  wire         start_i,
    input  wire         decrypt_i,
    input  wire         ad_empty_i,
    input  wire [127:0] key_i,
    input  wire [127:0] nonce_i,
    input  wire [127:0] tag_i,
    // block input
    input  wire         in_valid_i,
    output wire         in_ready_o,
    input  wire [127:0] in_data_i,
    input  wire [4:0]   in_bytes_i,
    input  wire         in_last_i,
    // block output
    output reg          out_valid_o,
    output reg  [127:0] out_data_o,
    output reg  [4:0]   out_bytes_o,
    // completion
    output reg          done_o,
    output reg  [127:0] tag_o,
    output reg          auth_ok_o,
    output wire         busy_o
);
    localparam [63:0] IV = 64'h00001000808c0001;   // version 1, a=12, b=8, 128-bit tag, rate 16

    localparam [2:0] S_IDLE     = 3'd0,
                     S_INIT     = 3'd1,   // p12 after loading IV||K||N
                     S_AD_WAIT  = 3'd2,
                     S_AD_PERM  = 3'd3,
                     S_MSG_WAIT = 3'd4,
                     S_MSG_PERM = 3'd5,
                     S_FINAL    = 3'd6;   // p12 of finalization

    reg [2:0]   fsm;
    reg [127:0] key_w;                    // key as {K0, K1} little-endian words
    reg [127:0] tag_exp;
    reg         decrypt;
    reg         pad_pending;              // a padding-only block is still to be absorbed
    reg         ad_last;
    reg         ad_empty_q;

    // ---------------------------------------------------------------- helpers
    function [63:0] bswap64;
        input [63:0] v;
        bswap64 = {v[7:0], v[15:8], v[23:16], v[31:24], v[39:32], v[47:40], v[55:48], v[63:56]};
    endfunction
    // byte-ordered bus <-> {word0, word1} (the conversion is its own inverse)
    function [127:0] bw;
        input [127:0] v;
        bw = {bswap64(v[127:64]), bswap64(v[63:0])};
    endfunction
    // bus-domain mask with bytes 0..n-1 set
    function [127:0] mask_bus;
        input [4:0] n;
        integer i;
        begin
            mask_bus = 128'd0;
            for (i = 0; i < 16; i = i + 1)
                if (i < {27'd0, n}) mask_bus[127 - 8*i -: 8] = 8'hFF;
        end
    endfunction
    // bus-domain padding: byte n = 0x01 (none when n = 16)
    function [127:0] pad_bus;
        input [4:0] n;
        integer i;
        begin
            pad_bus = 128'd0;
            for (i = 0; i < 16; i = i + 1)
                if (i == {27'd0, n}) pad_bus[127 - 8*i -: 8] = 8'h01;
        end
    endfunction

    // ------------------------------------------------------------ permutation
    reg          p_load, p_start;
    reg  [3:0]   p_rounds;
    reg  [319:0] p_in;
    wire [319:0] S;
    wire         p_busy, p_done;
    wire         unused_p_busy = p_busy;   // the FSM tracks permutation state itself

    ascon_permutation #(.UNROLL(UNROLL)) u_perm (
        .clk(clk), .rst_n(rst_n),
        .load_i(p_load), .start_i(p_start), .rounds_i(p_rounds),
        .state_i(p_in), .state_o(S), .busy_o(p_busy), .done_o(p_done)
    );

    wire [127:0] rate = S[319:192];       // {x0, x1}
    wire [63:0]  x2 = S[191:128], x3 = S[127:64], x4 = S[63:0];

    wire accept = in_valid_i && in_ready_o;
    assign in_ready_o = (fsm == S_AD_WAIT) || (fsm == S_MSG_WAIT);
    assign busy_o     = (fsm != S_IDLE);

    // block arithmetic (combinational)
    wire [127:0] m_bus   = mask_bus(in_bytes_i);
    wire [127:0] d_w     = bw(in_data_i & m_bus);         // data, unused bytes cleared
    wire [127:0] m_w     = bw(m_bus);
    wire [127:0] pad_w   = bw(pad_bus(in_bytes_i));
    wire [127:0] pad0_w  = bw(pad_bus(5'd0));
    wire [127:0] out_w   = rate ^ d_w;                     // ciphertext (enc) / plaintext (dec)
    wire [127:0] msg_rate = decrypt ? ((rate & ~m_w) ^ d_w) : (rate ^ d_w);
    wire         last_partial = in_last_i && (in_bytes_i != 5'd16);
    wire [319:0] fin_key = {128'd0, key_w, 64'd0};         // x2 ^= K0, x3 ^= K1
    wire [319:0] dsep    = {256'd0, 64'h8000000000000000}; // x4 ^= 1 << 63

    // ------------------------------------------------------- control (comb)
    always @(*) begin
        p_load = 1'b0; p_start = 1'b0; p_rounds = 4'd8; p_in = S;
        case (fsm)
            S_IDLE: if (start_i) begin
                p_start = 1'b1; p_rounds = 4'd12;
                p_in = {IV, bw(key_i), bw(nonce_i)};
            end
            S_INIT: if (p_done) begin
                p_load = 1'b1;
                p_in = S ^ {192'd0, key_w} ^ (ad_empty_q ? dsep : 320'd0);
            end
            S_AD_WAIT: if (accept) begin
                p_start = 1'b1;
                p_in = {rate ^ d_w ^ ((in_bytes_i != 5'd16) ? pad_w : 128'd0), x2, x3, x4};
            end
            S_AD_PERM: if (p_done) begin
                if (pad_pending) begin
                    p_start = 1'b1;
                    p_in = {rate ^ pad0_w, x2, x3, x4};
                end else if (ad_last) begin
                    p_load = 1'b1;
                    p_in = S ^ dsep;
                end
            end
            S_MSG_WAIT: if (accept) begin
                p_start = 1'b1;
                if (last_partial) begin
                    p_rounds = 4'd12;
                    p_in = {msg_rate ^ pad_w, x2, x3, x4} ^ fin_key;
                end else begin
                    p_in = {msg_rate, x2, x3, x4};
                end
            end
            S_MSG_PERM: if (p_done && pad_pending) begin
                p_start = 1'b1; p_rounds = 4'd12;
                p_in = {rate ^ pad0_w, x2, x3, x4} ^ fin_key;
            end
            default: ;
        endcase
    end

    // ------------------------------------------------------ control (state)
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            fsm <= S_IDLE; key_w <= 128'd0; tag_exp <= 128'd0; decrypt <= 1'b0;
            ad_empty_q <= 1'b0; pad_pending <= 1'b0; ad_last <= 1'b0;
            out_valid_o <= 1'b0; out_data_o <= 128'd0; out_bytes_o <= 5'd0;
            done_o <= 1'b0; tag_o <= 128'd0; auth_ok_o <= 1'b0;
        end else begin
            out_valid_o <= 1'b0;
            done_o      <= 1'b0;
            case (fsm)
                S_IDLE: if (start_i) begin
                    key_w      <= bw(key_i);
                    tag_exp    <= tag_i;
                    decrypt    <= decrypt_i;
                    ad_empty_q <= ad_empty_i;
                    auth_ok_o  <= 1'b0;
                    fsm        <= S_INIT;
                end
                S_INIT: if (p_done)
                    fsm <= ad_empty_q ? S_MSG_WAIT : S_AD_WAIT;
                S_AD_WAIT: if (accept) begin
                    pad_pending <= in_last_i && (in_bytes_i == 5'd16);
                    ad_last     <= in_last_i;
                    fsm         <= S_AD_PERM;
                end
                S_AD_PERM: if (p_done) begin
                    if (pad_pending)  pad_pending <= 1'b0;
                    else              fsm <= ad_last ? S_MSG_WAIT : S_AD_WAIT;
                end
                S_MSG_WAIT: if (accept) begin
                    out_valid_o <= 1'b1;
                    out_data_o  <= bw(out_w) & m_bus;
                    out_bytes_o <= in_bytes_i;
                    pad_pending <= in_last_i && (in_bytes_i == 5'd16);
                    fsm         <= last_partial ? S_FINAL : S_MSG_PERM;
                end
                S_MSG_PERM: if (p_done) begin
                    if (pad_pending) begin
                        pad_pending <= 1'b0;
                        fsm         <= S_FINAL;
                    end else begin
                        fsm <= S_MSG_WAIT;
                    end
                end
                S_FINAL: if (p_done) begin
                    tag_o     <= bw({x3, x4} ^ key_w);
                    auth_ok_o <= decrypt && (bw({x3, x4} ^ key_w) == tag_exp);
                    done_o    <= 1'b1;
                    fsm       <= S_IDLE;
                end
                default: fsm <= S_IDLE;
            endcase
        end
    end
endmodule
