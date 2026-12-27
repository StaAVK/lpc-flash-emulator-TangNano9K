`timescale 1ns / 1ps
// tb_psram_top - smoke test of top_psram_test as a whole: PLL, UART commands and replies, one write and one read pass.
module tb_psram_top;
    localparam real BIT = 1.0e9 / 3.0e6;     // 3 Mbaud instead of 115200, to keep the simulation short
    logic clk = 0;
    always #18.5185 clk = ~clk;
    GSR GSR (.GSRI(1'b1));

    logic        to_fpga = 1;
    wire         from_fpga;
    wire  [5:0]  led;
    wire  [1:0]  ck, ck_n, cs_n, reset_n, rwds;
    wire  [15:0] dq;
    real         t_ckd = 6.0;
    int          bad = 0;

    top_psram_test #(.UART_INC(24'd1864135)) dut (
        .clk(clk), .uart_rx(to_fpga), .uart_tx(from_fpga), .led(led),
        .O_psram_ck(ck), .O_psram_ck_n(ck_n), .O_psram_cs_n(cs_n), .O_psram_reset_n(reset_n),
        .IO_psram_rwds(rwds), .IO_psram_dq(dq));
    hyperram_model u_mem (.t_ckd(t_ckd), .ck(ck[0]), .ck_n(ck_n[0]), .cs_n(cs_n[0]), .reset_n(reset_n[0]),
                          .rwds(rwds[0]), .dq(dq[7:0]));

    logic [191:0] got;                       // the last 24 bytes received
    int           got_n = 0;
    initial begin
        logic [7:0] b;
        forever begin
            @(negedge from_fpga);
            #(BIT * 0.5);
            for (int i = 0; i < 8; i++) begin #(BIT); b[i] = from_fpga; end
            #(BIT);
            got = {got[183:0], b};
            got_n++;
        end
    end

    task command(input logic [7:0] flags, input logic [7:0] size, output logic [191:0] reply);
        logic [63:0] f;
        f = {8'hA5, flags, 8'd4, size, 8'd0, 16'hBEEF, 8'h5A};
        got_n = 0;
        for (int k = 0; k < 8; k++) begin
            to_fpga = 0; #(BIT);
            for (int i = 0; i < 8; i++) begin to_fpga = f[56 + i]; #(BIT); end
            to_fpga = 1; #(BIT);
            f = f << 8;
        end
        fork
            wait (got_n == 24);
            #2000000;
        join_any
        if (got_n != 24) begin bad++; $display("FAIL: %0d reply bytes", got_n); end
        reply = got;
    endtask

    logic [191:0] r;
    initial begin
        #1000;
        command(8'h80, 8'd0, r);             // phase 90 degrees, rd_half = 0
        command(8'h00, 8'd8, r);             // write 256 words
        command(8'h02, 8'd8, r);             // read them
        $display("errors %0d, slow %0d, timeouts %0d, latency %0d..%0d", r[183:152], r[151:120], r[119:88], r[55:48], r[47:40]);
        if (r[191:184] != 8'h5A || r[183:152] != 0 || r[119:88] != 0 || r[55:48] != 12) begin bad++; $display("FAIL: reply %h", r); end
        bad += u_mem.errors;
        if (bad == 0) $display("PASS: top_psram_test");
        $finish;
    end
endmodule
