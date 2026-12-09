`timescale 1ns/1ps
// Measures steady-state cycles per 16-byte message block with a host that
// presents a new block as soon as in_ready is high (8 full blocks, no AD).
module tb_ascon_throughput;
`ifndef UNROLL
`define UNROLL 1
`endif
    reg clk = 0, rst_n = 0;  always #5 clk = ~clk;
    reg start = 0, in_valid = 0, in_last = 0;
    wire in_ready, out_valid, done, auth_ok, busy;
    wire [127:0] out_data, tag;  wire [4:0] out_bytes;
    ascon_aead128 #(.UNROLL(`UNROLL)) dut (.clk(clk), .rst_n(rst_n), .start_i(start), .decrypt_i(1'b0),
        .ad_empty_i(1'b1), .key_i(128'h0), .nonce_i(128'h0), .tag_i(128'h0), .in_valid_i(in_valid),
        .in_ready_o(in_ready), .in_data_i(128'h0), .in_bytes_i(5'd16), .in_last_i(in_last),
        .out_valid_o(out_valid), .out_data_o(out_data), .out_bytes_o(out_bytes), .done_o(done),
        .tag_o(tag), .auth_ok_o(auth_ok), .busy_o(busy));
    integer nacc = 0, t_first = 0, t_last = 0;
    always @(posedge clk) if (in_valid && in_ready) begin
        if (nacc == 0) t_first = $time; t_last = $time; nacc = nacc + 1;
        in_last <= (nacc == 6);
        if (nacc == 7) in_valid <= 0;
    end
    initial begin
        repeat (2) @(posedge clk); rst_n = 1;
        @(negedge clk) start = 1; @(negedge clk) start = 0;
        @(negedge clk) in_valid = 1;
        @(posedge done);
        $display("UNROLL=%0d cycles_per_block=%0d", `UNROLL, (t_last - t_first) / 10 / (nacc - 1));
        $finish;
    end
endmodule
