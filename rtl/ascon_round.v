`timescale 1ns/1ps

module ascon_round (
    input  wire [319:0] state_i,
    input  wire [7:0]   round_constant_i,
    output wire [319:0] state_o
);

    wire [63:0] x0_i = state_i[319:256];
    wire [63:0] x1_i = state_i[255:192];
    wire [63:0] x2_i = state_i[191:128] ^ {56'h00000000000000, round_constant_i};
    wire [63:0] x3_i = state_i[127:64];
    wire [63:0] x4_i = state_i[63:0];

    wire [63:0] s0;
    wire [63:0] s1;
    wire [63:0] s2;
    wire [63:0] s3;
    wire [63:0] s4;

    wire [63:0] y0;
    wire [63:0] y1;
    wire [63:0] y2;
    wire [63:0] y3;
    wire [63:0] y4;

    assign s0 = (x4_i & x1_i) ^ x3_i ^ (x2_i & x1_i) ^ x2_i ^ (x1_i & x0_i) ^ x1_i ^ x0_i;
    assign s1 = x4_i ^ (x3_i & x2_i) ^ (x3_i & x1_i) ^ x3_i ^ (x2_i & x1_i) ^ x2_i ^ x1_i ^ x0_i;
    assign s2 = (x4_i & x3_i) ^ x4_i ^ x2_i ^ x1_i ^ 64'hffffffffffffffff;
    assign s3 = (x4_i & x0_i) ^ x4_i ^ (x3_i & x0_i) ^ x3_i ^ x2_i ^ x1_i ^ x0_i;
    assign s4 = (x4_i & x1_i) ^ x4_i ^ x3_i ^ (x1_i & x0_i) ^ x1_i;

    assign y0 = s0 ^ rotr64(s0, 19) ^ rotr64(s0, 28);
    assign y1 = s1 ^ rotr64(s1, 61) ^ rotr64(s1, 39);
    assign y2 = s2 ^ rotr64(s2, 1)  ^ rotr64(s2, 6);
    assign y3 = s3 ^ rotr64(s3, 10) ^ rotr64(s3, 17);
    assign y4 = s4 ^ rotr64(s4, 7)  ^ rotr64(s4, 41);

    assign state_o = {y0, y1, y2, y3, y4};

    function [63:0] rotr64;
        input [63:0] value;
        input integer amount;
        begin
            rotr64 = (value >> amount) | (value << (64 - amount));
        end
    endfunction

endmodule

