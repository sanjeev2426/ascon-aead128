`timescale 1ns/1ps
// Ascon permutation p^a / p^b with UNROLL rounds per clock cycle.
// UNROLL must divide both 12 and 8: 1, 2 or 4.
// state_o is the only copy of the 320-bit Ascon state.
// load_i  : state_o <= state_i (no rounds), used for XORs between permutations.
// start_i : state_o <= state_i, then run rounds_i (12 or 8) rounds; done_o pulses
//           for one cycle when state_o holds the result.
// Latency = rounds / UNROLL cycles.
module ascon_permutation #(
    parameter integer UNROLL = 1
) (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         load_i,
    input  wire         start_i,
    input  wire [3:0]   rounds_i,
    input  wire [319:0] state_i,
    output reg  [319:0] state_o,
    output wire         busy_o,
    output reg          done_o
);
    initial begin
        if (UNROLL != 1 && UNROLL != 2 && UNROLL != 4) begin
            $display("ascon_permutation: UNROLL must be 1, 2 or 4");
            $finish;
        end
    end

    reg        busy;
    reg [3:0]  round_idx;               // index i of the next round, 12-rounds .. 11
    assign busy_o = busy;

    // Round constant for round index i (Ascon spec): ((0xF - i) << 4) | i
    function [7:0] rc;
        input [3:0] i;
        rc = {4'hF - i, i};
    endfunction

    wire [319:0] stage [0:UNROLL];
    assign stage[0] = state_o;
    genvar g;
    generate
        for (g = 0; g < UNROLL; g = g + 1) begin : g_rounds
            ascon_round u_round (
                .state_i          (stage[g]),
                .round_constant_i (rc(round_idx + g[3:0])),
                .state_o          (stage[g + 1])
            );
        end
    endgenerate

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            busy      <= 1'b0;
            round_idx <= 4'd0;
            state_o   <= 320'd0;
            done_o    <= 1'b0;
        end else begin
            done_o <= 1'b0;
            if (start_i && !busy) begin
                state_o   <= state_i;
                round_idx <= 4'd12 - rounds_i;
                busy      <= 1'b1;
            end else if (load_i && !busy) begin
                state_o   <= state_i;
            end else if (busy) begin
                state_o <= stage[UNROLL];
                if (round_idx + UNROLL[3:0] == 4'd12) begin
                    busy   <= 1'b0;
                    done_o <= 1'b1;
                end else begin
                    round_idx <= round_idx + UNROLL[3:0];
                end
            end
        end
    end
endmodule
