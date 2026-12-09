`timescale 1ns/1ps
// Drives the official KAT vectors through the APB register interface
// (encrypt and decrypt for every vector), plus PSLVERR checks.
module tb_ascon_apb;
`ifndef UNROLL
`define UNROLL 1
`endif
    reg PCLK = 0, PRESETn = 0;
    always #5 PCLK = ~PCLK;
    reg        PSEL = 0, PENABLE = 0, PWRITE = 0;
    reg  [7:0] PADDR = 0;
    reg [31:0] PWDATA = 0;
    wire [31:0] PRDATA;
    wire PREADY, PSLVERR, irq;

    ascon_apb #(.UNROLL(`UNROLL)) dut (.PCLK(PCLK), .PRESETn(PRESETn), .PSEL(PSEL), .PENABLE(PENABLE),
        .PWRITE(PWRITE), .PADDR(PADDR), .PWDATA(PWDATA), .PRDATA(PRDATA), .PREADY(PREADY),
        .PSLVERR(PSLVERR), .irq_o(irq));

    reg last_err;
    task apb_write(input [7:0] a, input [31:0] d);
        begin
            @(negedge PCLK); PSEL = 1; PWRITE = 1; PADDR = a; PWDATA = d; PENABLE = 0;
            @(negedge PCLK); PENABLE = 1;
            @(posedge PCLK); #1 last_err = PSLVERR;
            @(negedge PCLK); PSEL = 0; PENABLE = 0;
        end
    endtask
    task apb_read(input [7:0] a, output [31:0] d);
        begin
            @(negedge PCLK); PSEL = 1; PWRITE = 0; PADDR = a; PENABLE = 0;
            @(negedge PCLK); PENABLE = 1;
            @(posedge PCLK); #1 d = PRDATA; last_err = PSLVERR;
            @(negedge PCLK); PSEL = 0; PENABLE = 0;
        end
    endtask
    task write128(input [7:0] base, input [127:0] v);
        integer i;
        for (i = 0; i < 4; i = i + 1) apb_write(base + 4*i, v[127 - 32*i -: 32]);
    endtask
    task read128(input [7:0] base, output [127:0] v);
        integer i; reg [31:0] d;
        for (i = 0; i < 4; i = i + 1) begin apb_read(base + 4*i, d); v[127 - 32*i -: 32] = d; end
    endtask
    task wait_status(input integer bit_idx);
        reg [31:0] st;
        begin
            st = 0;
            while (!st[bit_idx]) apb_read(8'h04, st);
        end
    endtask

    integer fd, rc, adlen, ptlen, nvec, errors;
    reg [127:0] k, n, tag_kat, blk, tag_got;
    reg [255:0] ad, pt, ct, got;
    reg [31:0]  st;

    task stream(input [255:0] data, input integer len, input allow_empty, input collect);
        integer j, nblk, nb, ob;
        begin
            nblk = (len == 0) ? (allow_empty ? 1 : 0) : (len + 15) / 16;
            for (j = 0; j < nblk; j = j + 1) begin
                nb = (len - 16*j > 16) ? 16 : (len - 16*j);
                wait_status(1);                                   // IN_READY
                write128(8'h40, data[255 - 128*j -: 128]);
                apb_write(8'h50, {23'd0, (j == nblk - 1), 3'd0, nb[4:0]});
                if (last_err) begin errors = errors + 1; $display("FAIL push PSLVERR"); end
                if (collect && nb > 0) begin
                    wait_status(2);                               // OUT_VALID
                    read128(8'h60, blk);
                    apb_read(8'h70, st); ob = st[4:0];
                    if (ob != nb) begin errors = errors + 1; $display("FAIL out bytes"); end
                    got[255 - 128*j -: 128] = blk;
                    apb_write(8'h04, 32'h4);                      // clear OUT_VALID
                end
            end
        end
    endtask

    function [255:0] keep;
        input [255:0] f; input integer len;
        integer i;
        begin
            keep = 0;
            for (i = 0; i < 32; i = i + 1) if (i < len) keep[255 - 8*i -: 8] = f[255 - 8*i -: 8];
        end
    endfunction

    task op(input dec, input [255:0] msg);
        begin
            got = 0;
            write128(8'h10, k); write128(8'h20, n); write128(8'h30, tag_kat);
            apb_write(8'h00, {29'd0, (adlen == 0), dec, 1'b1});
            if (adlen > 0) stream(ad, adlen, 0, 0);
            stream(msg, ptlen, 1, 1);
            wait_status(3);                                       // DONE
            read128(8'h80, tag_got);
            apb_read(8'h04, st);
        end
    endtask

    reg [8*256-1:0] vecfile;
    integer stride;
    initial begin
        if (!$value$plusargs("VEC=%s", vecfile)) vecfile = "vectors/kat_vectors.txt";
        if (!$value$plusargs("STRIDE=%d", stride)) stride = 1;
        errors = 0; nvec = 0;
        repeat (3) @(posedge PCLK); PRESETn = 1;

        // PSLVERR checks
        apb_read(8'h44, st);  if (!(last_err === 1'b0)) begin errors = errors + 1; $display("FAIL map read"); end
        apb_read(8'hF0, st);  if (last_err !== 1'b1) begin errors = errors + 1; $display("FAIL unmapped ok"); end
        apb_write(8'h50, 32'h10); if (last_err !== 1'b1) begin errors = errors + 1; $display("FAIL push idle ok"); end

        fd = $fopen(vecfile, "r");
        while (!$feof(fd)) begin
            rc = $fscanf(fd, "%d %d %h %h %h %h %h %h\n", adlen, ptlen, k, n, ad, pt, ct, tag_kat);
            if (rc == 8) begin
                nvec = nvec + 1;
                if ((nvec - 1) % stride == 0) begin
                    op(1'b0, pt);
                    if (keep(got, 32) !== keep(ct, ptlen) || tag_got !== tag_kat) begin
                        errors = errors + 1; $display("FAIL apb enc vec %0d", nvec);
                    end
                    op(1'b1, ct);
                    if (keep(got, 32) !== keep(pt, ptlen) || st[4] !== 1'b1) begin
                        errors = errors + 1; $display("FAIL apb dec vec %0d", nvec);
                    end
                    if (nvec == 1) begin   // START while busy must error
                        apb_write(8'h00, 32'h5);
                        apb_write(8'h00, 32'h5);
                        if (last_err !== 1'b1) begin errors = errors + 1; $display("FAIL start busy"); end
                        stream(pt, ptlen, 1, 1); wait_status(3);
                    end
                end
            end
        end
        $fclose(fd);
        $display("APB UNROLL=%0d vectors_run=%0d errors=%0d", `UNROLL, (nvec + stride - 1) / stride, errors);
        if (errors == 0) $display("APB PASS"); else $display("APB FAIL");
        $finish;
    end
endmodule
