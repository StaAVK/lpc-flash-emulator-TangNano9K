`timescale 1ns / 1ps
// tb_lpc_top - the whole emulator: the PC loads the image over the UART, the motherboard reads it over LPC, both at
// the same time, with flash program and erase operations and with frequent refresh collisions in the PSRAM.
// Three independent parts, which can run at the same time: sim.sh tb_lpc_top +part=1 (PC commands, reads, log, resets),
// +part=2 (reads during PC traffic) and +part=3 (flash writes). Without the argument all of them run.
// The motherboard model gives up after 8 clocks of SYNC, so an access that takes too long is an error.
module tb_lpc_top;
    logic clk = 0;
    always #18.5185 clk = ~clk;
    GSR GSR (.GSRI(1'b1));

    logic lclk = 0, lclk_on = 1, lreset_n = 1;
    real  t_lclk = 30.0;
    always begin #(t_lclk / 2); if (lclk_on) lclk = ~lclk; end
    // LCLK at the pin of the FPGA: later than at the host by the skew of the motherboard and the delay of the clock
    // tree, which is not simulated. The LAD lines induce up to two spikes on it, 5-15 ns after the rising edge (up to
    // 20 ns on a real board, but the nets of the FPGA also make the time of lclk_filter 4 ns longer than here).
    logic lclk_late = 0, spike = 0;
    always @(lclk) lclk_late <= #5.4 lclk;
    int  spikes = 0;
    bit  spikes_on = 1;
    always @(posedge lclk_late) if (spikes_on && $urandom_range(1)) begin
        #($urandom_range(80, 50) / 10.0) spike = 1; #($urandom_range(30, 5) / 10.0) spike = 0; spikes++;
        if ($urandom_range(1)) begin #($urandom_range(15, 5) / 10.0) spike = 1; #($urandom_range(25, 5) / 10.0) spike = 0; end
    end

    wire        to_fpga, from_fpga, lframe_n;
    wire  [5:0] led;
    tri1  [3:0] lad;
    wire  [1:0] ck, ck_n, cs_n, reset_n, rwds;
    wire [15:0] dq;
    real        t_ckd = 6.0;

    top_lpc #(.BAUD(8_100_000), .RX_TO_BITS(12), .T_PROG_US(4), .T_ERASE_US(60), .T_CHIP_US(100)) dut (
        .clk(clk), .uart_rx(to_fpga), .uart_tx(from_fpga), .led(led),
        .lpc_lclk(lclk_late ^ spike), .lpc_lreset_n(lreset_n), .lpc_lframe_n(lframe_n), .lpc_lad(lad),
        .O_psram_ck(ck), .O_psram_ck_n(ck_n), .O_psram_cs_n(cs_n), .O_psram_reset_n(reset_n),
        .IO_psram_rwds(rwds), .IO_psram_dq(dq));
    hyperram_model #(.REFRESH_ONE_IN(4)) u_mem (
        .t_ckd(t_ckd), .ck(ck[0]), .ck_n(ck_n[0]), .cs_n(cs_n[0]), .reset_n(reset_n[0]), .rwds(rwds[0]), .dq(dq[7:0]));
    uart_pc_model #(.BAUD(8.1e6)) pc (.to_fpga(to_fpga), .from_fpga(from_fpga));
    lpc_host_model host (.lclk(lclk), .lframe_n(lframe_n), .lad(lad));

    always @(negedge lclk) if (host.oe && !dut.lad_z) begin host.fail("LAD conflict"); end

    // ---- what the image must contain ----
    localparam int SIZE = 1 << 19;
    logic [7:0] shadow [0:SIZE-1];
    function automatic logic [31:0] lpc(input int a); return 32'hFFF8_0000 + a; endfunction

    task automatic pc_write(input int a, input int n);
        logic [7:0] d;
        pc.rx_n = 0;
        pc.header("W", a, n);
        for (int i = 0; i < n; i++) begin
            d = $urandom;
            shadow[(a + i) % SIZE] = d;
            pc.send(d);
        end
        pc.answer(1, "W");
        if (pc.rx_n == 1 && pc.rx[0] !== 8'h06) pc.fail("W: no ACK");
    endtask
    task automatic pc_check(input int a, input int n, input string what);
        automatic int wrong = 0;
        pc.rx_n = 0;
        pc.header("R", a, n);
        pc.answer(n, what);
        if (pc.rx_n == n) for (int i = 0; i < n; i++) if (pc.rx[i] !== shadow[(a + i) % SIZE]) wrong++;
        if (wrong != 0) pc.fail($sformatf("%s: R %h, %0d wrong bytes of %0d", what, a, wrong, n));
    endtask
    task automatic lpc_check(input int a, input string what); host.expect_byte(lpc(a), shadow[a], what); endtask
    task automatic mode(input logic [7:0] m);
        pc.simple({"M", m}, 2, 8'h06, 1, "M");
        host.idle(6);
    endtask
    task automatic log_count(output int k); pc.get_status(); k = {pc.rx[1], pc.rx[2]}; endtask
    task automatic log_check(input int k, input logic [31:0] a, input logic [7:0] d, input logic [7:0] f, input string what);
        pc.simple({"L", 16'(k)}, 3, {a, d, f, 16'(k)}, 8, what);
    endtask

    int bad = 0;
    task automatic part(input string name);
        $display("%8.1f us: %s", $realtime / 1000.0, name);
    endtask

    initial begin
        int only, n, a, k, r;
        logic [7:0] d; bit ok, part1, part2, part3;
        for (int i = 0; i < SIZE; i += 2) begin              // some old contents
            shadow[i] = $urandom; shadow[i + 1] = $urandom;
            u_mem.mem[i / 2] = {shadow[i + 1], shadow[i]};
        end
        if (!$value$plusargs("part=%d", only)) only = 0;
        part1 = (only == 0) || (only == 1);
        part2 = (only == 0) || (only == 2);
        part3 = (only == 0) || (only == 3);
        wait (dut.u_emu.u_mem.ready); #20000;                 // the PSRAM is ready, LCLK has been recognised

        if (part1) begin
        part("PC commands");
        pc.simple("P", 1, 8'hA5, 1, "P");
        pc.simple(8'h00, 1, 8'h15, 1, "unknown command");
        pc.simple({"R", 40'h0}, 6, 8'h15, 1, "R of 0 bytes");
        pc.simple({"W", 40'h0, "P"}, 7, 16'h15A5, 2, "W of 0 bytes");
        pc_write(32'h7FFF0, 16);
        pc_write(32'h10001, 300);
        pc_check(32'h0FFF0, 330, "after W");
        pc_write(32'h7FFFE, 5);                              // wraps past the end
        pc_check(32'h7FFFD, 7, "wrap");
        pc.header("W", 32'h20000, 100);                      // broken off after 3 bytes
        for (int i = 0; i < 3; i++) begin pc.send(8'(8'hE0 + i)); shadow[32'h20000 + i] = 8'(8'hE0 + i); end
        #150000;
        pc.simple("P", 1, 8'hA5, 1, "P after a broken-off W");
        pc_check(32'h20000, 8, "broken-off W");

        part("passive mode");
        host.silent(32'hFFFF_FFF0, 4'b0100, "passive mode");
        end
        mode(8'h01);

        if (part1) begin
        part("LPC reads");
        for (int i = 0; i < 64; i++) lpc_check(32'h7FFC0 + i, "sequential");
        for (int i = 0; i < 300; i++) begin
            if (i % 50 == 0) t_lclk = 30.0 + 0.7 * (i / 50);
            lpc_check($urandom % SIZE, "random");
        end
        t_lclk = 30.0;
        host.show_hist();

        part("the line buffer follows the writes of the PC");
        for (int i = 0; i < 40; i++) begin
            a = 32'h30000 + 5 * i;
            lpc_check(a, "before W");
            pc_write(a & ~3, 4);
            lpc_check(a, "after W");
        end

        end
        if (part2) begin
        part("PC traffic during LPC reads");
        host.clear_hist();
        fork
            begin
                pc_write(32'h40000, 1500);
                pc_check(32'h40000, 1500, "during LPC reads");
                pc_check(32'h3FF00, 400, "during LPC reads");
            end
            for (int i = 0; i < 3000; i++) begin
                a = $urandom % 32'h40000;
                lpc_check(a, "during PC traffic");
                if (i % 4 == 0) lpc_check(a ^ 1, "during PC traffic, same line");
                if (i % 7 == 0) host.idle($urandom_range(9));
            end
        join
        host.show_hist();

        end
        if (part1) begin
        part("aborted cycles");
        for (int i = 0; i < 60; i++) begin
            host.abort_ph = $urandom_range(20, 9);
            host.read(lpc($urandom % SIZE), d, ok);
            host.abort_ph = -1;
            lpc_check($urandom % SIZE, "after an abort");
        end

        end
        if (part3) begin
        part("flash: byte program");
        for (int i = 0; i < 6; i++) begin
            a = 32'h60010 + 7 * i;
            d = $urandom;
            lpc_check(a, "before program");
            host.program_byte(lpc(a), d);
            shadow[a] &= d;
            host.poll(lpc(a), n);
            if (n < 1) host.fail("byte program: never busy");
            lpc_check(a, "after program");
            lpc_check(a ^ 1, "the neighbour");
        end

        part("flash: sector erase, the PC reads and writes meanwhile");
        host.erase(lpc(32'h74123), 8'h30);
        fork
            begin pc_write(32'h50000, 200); pc_check(32'h50000, 200, "during erase"); end
            begin
                host.read(lpc(32'h74000), d, ok);
                if (d[7] !== 1'b0) host.fail("erase: DQ7 = 1");
                host.poll(lpc(32'h74000), n);
            end
        join
        for (int i = 32'h74000; i < 32'h75000; i++) shadow[i] = 8'hFF;
        lpc_check(32'h73FFF, "before the sector");
        lpc_check(32'h74000, "sector");
        lpc_check(32'h74FFF, "sector");
        lpc_check(32'h75000, "after the sector");
        pc_check(32'h73FF0, 32, "start of the sector");
        pc_check(32'h74FF0, 32, "end of the sector");

        part("flash: broken sequence, block erase in fast mode");
        host.put(32'hFFFF_5555, 8'hAA); host.put(32'hFFFF_2AAA, 8'h54); host.put(32'hFFFF_5555, 8'hA0);
        host.put(lpc(32'h60010), 8'h00);
        lpc_check(32'h60010, "broken sequence");
        mode(8'h09);
        host.erase(lpc(32'h18000), 8'h50);
        host.poll(lpc(32'h10000), n);
        for (int i = 32'h10000; i < 32'h20000; i++) shadow[i] = 8'hFF;
        pc_check(32'h0FFF0, 32, "start of the block");
        pc_check(32'h1FFF0, 32, "end of the block");
        pc.simple("F", 1, 32'h46_0008_02, 4, "F");
        pc_write(32'h60010, 4);
        pc.simple("F", 1, 32'h46_0008_00, 4, "F: a write of the PC clears the flag");
        end
        if (part1) begin
        part("log and status");
        mode(8'h05);                                         // only I/O cycles and events
        host.io(16'h0080, 1, 8'hC1);
        lpc_check(32'h12345, "not logged");
        host.erase(lpc(32'h01000), 8'h30);
        for (int i = 32'h01000; i < 32'h02000; i++) shadow[i] = 8'hFF;
        host.poll(lpc(32'h01000), n);
        host.idle(10);
        log_count(k);
        if (pc.rx[0] !== 8'h05 || pc.rx[3] !== 8'hC0 || pc.rx[4] !== 8'(host.waits_max) || pc.rx[5] !== 8'h00)
            pc.fail($sformatf("G: mode %h, status %h %h %h, the host saw %0d wait states",
                              pc.rx[0], pc.rx[3], pc.rx[4], pc.rx[5], host.waits_max));
        log_check(k - 2, 32'h0000_0080, 8'hC1, 8'h29, "L: POST code");
        log_check(k - 1, 32'hFFF8_1000, 8'h30, 8'h41, "L: erase");
        for (int i = 0; i < 5; i++) begin                    // a run of byte programs: only the first is logged
            host.program_byte(lpc(32'h01000 + i), 8'h5A);
            shadow[32'h01000 + i] = 8'h5A;
            host.poll(lpc(32'h01000 + i), n);
        end
        host.io(16'h0080, 1, 8'hC2);
        host.idle(10);
        log_check(k, 32'hFFF8_1000, 8'h5A, 8'h40, "L: program");
        log_check(k + 1, 32'h0000_0080, 8'hC2, 8'h29, "L: POST code after the run");

        part("the motherboard is switched off and on again");
        lreset_n = 0; lclk_on = 0; #3000;
        pc.get_status();
        if (pc.rx[3] !== 8'h00) pc.fail("G: LCLK is still reported as running");
        pc_write(32'h7FFF0, 16);
        lclk_on = 1; #20000;
        host.silent(32'hFFFF_FFF0, 4'b0100, "LRESET# = 0");
        lreset_n = 1; host.idle(10);
        for (int i = 0; i < 16; i++) lpc_check(32'h7FFF0 + i, "after power-up");

        part("the reset button in the software ID mode");
        host.command(8'h90);
        host.expect_byte(32'hFFF8_0000, 8'hBF, "ID mode");
        lreset_n = 0; #5000;
        pc.get_status();
        if (pc.rx[3] !== 8'h80) pc.fail("G: LRESET# is not shown");
        lreset_n = 1; host.idle(20);
        log_count(k);
        log_check(k - 1, 32'h0, 8'h00, 8'h46, "L: reset");
        lpc_check(32'h00000, "after the reset button");

        part("the log keeps the beginning of the boot");
        mode(8'h21);
        lreset_n = 0; #2000; lreset_n = 1; host.idle(20);
        log_count(r);
        r = r - 1;                                           // the entry of the reset
        for (int i = 0; i < 600; i++) lpc_check(32'h7E000 + i, "a long boot");
        host.idle(10); #1000;
        log_count(k);
        if (k != r + 512) pc.fail($sformatf("log: %0d entries instead of 512", k - r));
        log_check(r, 32'h0, 8'h00, 8'h46, "L: the reset is still there");
        log_check(r + 511, 32'hFFFF_E1FE, shadow[32'h7E1FE], 8'h02, "L: read 511");
        lreset_n = 0; #2000; lreset_n = 1; host.idle(20); #1000;
        log_count(k);
        if (k != r + 513) pc.fail("log: the next reset does not start it again");
        mode(8'h05);
        end

        bad = host.errors + pc.errors + u_mem.errors;
        $display("            %0d LPC reads, at most %0d wait states; %0d PSRAM accesses, %0d refresh collisions",
                 host.reads, host.waits_max, u_mem.access_cnt, u_mem.slow_cnt);
        if (bad == 0) $display("PASS: tb_lpc_top");
        else $display("FAIL: LPC host %0d, PC %0d, PSRAM %0d errors", host.errors, pc.errors, u_mem.errors);
        $finish;
    end
    initial begin #20_000_000; $display("FAIL: the test hung"); $finish; end      // all the parts together take 13 ms
endmodule
