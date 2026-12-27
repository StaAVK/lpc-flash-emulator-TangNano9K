`timescale 1ns / 1ps
// tb_lpc_selftest - smoke test of top_lpc_selftest: starts it as tools/lpc_selftest.py does and checks the report.
module tb_lpc_selftest;
    localparam int LOG2 = 9;                 // the first 512 bytes of the image
    logic clk = 0;
    always #18.5185 clk = ~clk;
    GSR GSR (.GSRI(1'b1));

    wire        to_fpga, from_fpga;
    wire  [5:0] led;
    wire  [1:0] ck, ck_n, cs_n, reset_n, rwds;
    wire [15:0] dq;
    real        t_ckd = 6.0;
    top_lpc_selftest #(.BAUD(8_100_000), .SIZE_LOG2(LOG2), .T_PROG_US(1), .T_ERASE_US(20)) dut (
        .clk(clk), .uart_rx(to_fpga), .uart_tx(from_fpga), .led(led),
        .O_psram_ck(ck), .O_psram_ck_n(ck_n), .O_psram_cs_n(cs_n), .O_psram_reset_n(reset_n),
        .IO_psram_rwds(rwds), .IO_psram_dq(dq));
    hyperram_model u_mem (
        .t_ckd(t_ckd), .ck(ck[0]), .ck_n(ck_n[0]), .cs_n(cs_n[0]), .reset_n(reset_n[0]), .rwds(rwds[0]), .dq(dq[7:0]));
    uart_pc_model #(.BAUD(8.1e6)) pc (.to_fpga(to_fpga), .from_fpga(from_fpga));

    logic [7:0]   img [0:(1<<LOG2)-1], want;
    logic [151:0] rep, sums;                 // the 19 bytes of the report; what it must be
    logic [31:0]  a = 0, b = 0, c = 0, d = 0;
    logic [18:0]  lfsr = 1;
    logic [15:0]  word;
    int           bad = 0, n = 0;
    initial begin
        for (int i = 0; i < (1 << 18); i++) u_mem.mem[i] = 16'h0000;
        for (int i = 0; i < (1 << LOG2); i++) begin
            img[i] = $urandom;
            if (i[0]) u_mem.mem[i >> 1][15:8] = img[i]; else u_mem.mem[i >> 1][7:0] = img[i];
        end
        for (int i = 0; i < (1 << LOG2); i++) begin
            a += img[i];                       b += a;        // in ascending order
            c += img[lfsr % (1 << LOG2)];      d += c;        // in the order of the shift register
            lfsr = {lfsr[17:0], lfsr[18] ^ lfsr[17] ^ lfsr[16] ^ lfsr[13]};
        end

        wait (dut.u_emu.u_mem.ready); #20000;
        pc.simple({"M", 8'h85}, 2, 8'h06, 1, "M");
        while (n < 200) begin                                 // until all the POST codes are in the log
            #20000 n++;
            pc.get_status();
            if ({pc.rx[1], pc.rx[2]} == 16'(1 + 2 + 19)) break;      // the start, erase, program and POST codes
        end
        for (int i = 0; i < 19; i++) begin
            pc.rx_n = 0; pc.send("L"); pc.send(8'd0); pc.send(8'(3 + i)); pc.answer(8, "L");
            rep = {rep[143:0], pc.rx[4]};
            if (pc.rx[5] !== 8'h29) begin bad++; $display("FAIL: log entry %0d is not a POST code: flags %h", 3 + i, pc.rx[5]); end
        end
        $display("report: %h", rep);
        sums = {8'd0, rep[143:136], 8'd0, a, b, c, d};
        if (rep !== sums) begin bad++; $display("FAIL: want:  %h", sums); end
        if (rep[143:136] < 4 || rep[143:136] > 6) begin bad++; $display("FAIL: %0d clocks of SYNC", rep[143:136]); end
        for (int i = 0; i < 260; i++) begin
            word = u_mem.mem[18'h10000 + (i >> 1)];
            want = (i < 256) ? 8'(7 * i + 3) : 8'hFF;
            if (word[8*i[0] +: 8] !== want) begin
                bad++;
                if (bad < 9) $display("FAIL: flash byte %0d: %h, expected %h", i, word[8*i[0] +: 8], want);
            end
        end
        bad += pc.errors + u_mem.errors;
        if (bad == 0) $display("PASS: tb_lpc_selftest");
        else $display("FAIL: %0d problems", bad);
        $finish;
    end
    initial begin #10_000_000; $display("FAIL: the test hung"); $finish; end      // it takes 3 ms
endmodule
