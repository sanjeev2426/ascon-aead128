`timescale 1ns/1ps
// Runs every vector of the official Ascon-AEAD128 KAT file through the core:
//   1. encrypt  : ciphertext and tag must match the KAT
//   2. decrypt  : plaintext must match and auth_ok must be 1
//   3. tampered : decrypt with one tag bit flipped, auth_ok must be 0
// Also checks out_bytes and that unused output bytes are zero.
// Plusargs: +VEC=<file> (default vectors/kat_vectors.txt)
module tb_ascon_kat;
`ifndef UNROLL
`define UNROLL 1
`endif
    reg clk = 0, rst_n = 0;
    always #5 clk = ~clk;

    reg          start, decrypt, ad_empty;
    reg  [127:0] key, nonce, tag_in;
    reg          in_valid, in_last;
    reg  [127:0] in_data;
    reg  [4:0]   in_bytes;
    wire         in_ready, out_valid, done, auth_ok, busy;
    wire [127:0] out_data, tag_out;
    wire [4:0]   out_bytes;

    ascon_aead128 #(.UNROLL(`UNROLL)) dut (
        .clk(clk), .rst_n(rst_n),
        .start_i(start), .decrypt_i(decrypt), .ad_empty_i(ad_empty),
        .key_i(key), .nonce_i(nonce), .tag_i(tag_in),
        .in_valid_i(in_valid), .in_ready_o(in_ready), .in_data_i(in_data),
        .in_bytes_i(in_bytes), .in_last_i(in_last),
        .out_valid_o(out_valid), .out_data_o(out_data), .out_bytes_o(out_bytes),
        .done_o(done), .tag_o(tag_out), .auth_ok_o(auth_ok), .busy_o(busy)
    );

    integer fd, rc, adlen, ptlen, nvec, errors, cycles_total;
    reg [127:0] k, n, tag_kat;
    reg [255:0] ad, pt, ct;
    reg [255:0] got;                  // collected message output
    integer     got_bytes;
    reg [127:0] tag_got;
    reg         auth_got;

    // collect output blocks
    always @(posedge clk) begin
        if (out_valid) begin
            if (got_bytes + out_bytes > 32) begin
                $display("ERROR output overflow"); errors = errors + 1;
            end
            got[255 - 8*got_bytes -: 128] = out_data;
            got_bytes = got_bytes + out_bytes;
        end
    end

    function [127:0] block;            // 16-byte block j of a 32-byte field
        input [255:0] f; input integer j;
        block = f[255 - 128*j -: 128];
    endfunction

    task send_stream(input [255:0] data, input integer len, input allow_empty);
        integer j, nblk, nb;
        begin
            nblk = (len == 0) ? (allow_empty ? 1 : 0) : (len + 15) / 16;
            for (j = 0; j < nblk; j = j + 1) begin
                nb = (len - 16*j > 16) ? 16 : (len - 16*j);
                @(negedge clk);
                in_valid = 1; in_data = block(data, j); in_bytes = nb[4:0];
                in_last = (j == nblk - 1);
                @(posedge clk);
                while (!in_ready) @(posedge clk);
                @(negedge clk);
                in_valid = 0; in_data = 128'hx; in_last = 0;
            end
        end
    endtask

    task run(input dec, input [127:0] tag_expected, input [255:0] msg, output integer cyc);
        integer t0;
        begin
            got = 256'd0; got_bytes = 0; auth_got = 1'bx; tag_got = 128'hx;
            @(negedge clk);
            start = 1; decrypt = dec; ad_empty = (adlen == 0);
            key = k; nonce = n; tag_in = tag_expected;
            t0 = $time;
            @(negedge clk); start = 0;
            if (adlen > 0) send_stream(ad, adlen, 0);
            send_stream(msg, ptlen, 1);
            @(posedge done); #1;
            tag_got = tag_out; auth_got = auth_ok;
            @(negedge clk);
            cyc = ($time - t0) / 10;
        end
    endtask

    function [255:0] keep;             // keep the first len bytes of a 32-byte field
        input [255:0] f; input integer len;
        integer i;
        begin
            keep = 256'd0;
            for (i = 0; i < 32; i = i + 1) if (i < len) keep[255 - 8*i -: 8] = f[255 - 8*i -: 8];
        end
    endfunction

    integer c;
    reg [8*256-1:0] vecfile;
    initial begin
        if (!$value$plusargs("VEC=%s", vecfile)) vecfile = "vectors/kat_vectors.txt";
        start = 0; in_valid = 0; in_last = 0; in_data = 0; in_bytes = 0;
        decrypt = 0; ad_empty = 0; key = 0; nonce = 0; tag_in = 0;
        errors = 0; nvec = 0; cycles_total = 0;
        repeat (3) @(posedge clk); rst_n = 1;

        fd = $fopen(vecfile, "r");
        if (fd == 0) begin $display("ERROR cannot open %0s", vecfile); $finish; end
        while (!$feof(fd)) begin
            rc = $fscanf(fd, "%d %d %h %h %h %h %h %h\n", adlen, ptlen, k, n, ad, pt, ct, tag_kat);
            if (rc != 8) begin
                if (rc > 0) begin $display("ERROR bad vector line"); errors = errors + 1; end
            end else begin
                nvec = nvec + 1;
                // 1. encrypt
                run(1'b0, 128'd0, pt, c); cycles_total = cycles_total + c;
                if (got_bytes != ptlen || keep(got, 32) !== keep(ct, ptlen) || tag_got !== tag_kat) begin
                    errors = errors + 1;
                    if (errors < 10) $display("FAIL enc vec %0d ad=%0d pt=%0d ct=%h tag=%h (exp %h %h)",
                                              nvec, adlen, ptlen, got, tag_got, ct, tag_kat);
                end
                // 2. decrypt
                run(1'b1, tag_kat, ct, c);
                if (got_bytes != ptlen || keep(got, 32) !== keep(pt, ptlen) || auth_got !== 1'b1) begin
                    errors = errors + 1;
                    if (errors < 10) $display("FAIL dec vec %0d ad=%0d pt=%0d auth=%b", nvec, adlen, ptlen, auth_got);
                end
                // 3. tampered tag must be rejected
                run(1'b1, tag_kat ^ (128'd1 << (nvec % 128)), ct, c);
                if (auth_got !== 1'b0) begin
                    errors = errors + 1;
                    if (errors < 10) $display("FAIL tamper vec %0d accepted", nvec);
                end
            end
        end
        $fclose(fd);
        $display("UNROLL=%0d vectors=%0d checks=%0d errors=%0d avg_enc_cycles=%0d",
                 `UNROLL, nvec, 3*nvec, errors, cycles_total / (nvec > 0 ? nvec : 1));
        if (errors == 0 && nvec > 0) $display("KAT PASS");
        else                         $display("KAT FAIL");
        $finish;
    end
endmodule
