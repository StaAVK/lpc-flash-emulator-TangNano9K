`timescale 1ns / 1ps
// tb_lpc - lpc_target alone, with a memory that answers after a chosen time: every number of wait states, aborts in
// every clock of a cycle, LRESET#, LCLK loss, foreign cycles, registers, passive mode, the software ID mode and the log.
// Flash writes and the real memory: tb_lpc_top.
module tb_lpc;
    logic lclk = 0;
    always #15 lclk = ~lclk;
    // The module sees every edge a little later than the motherboard. A larger skew is the business of top_lpc.
    real  skew = 1.0;
    logic dclk = 0;
    always @(lclk) dclk <= #(skew) lclk;

    logic       run = 0, lreset_n = 1, reply_en = 1, io_all = 0;
    wire        lframe_n, lad_z;
    wire  [3:0] lad_out;
    tri1  [3:0] lad;
    assign lad = lad_z ? 4'bz : lad_out;

    wire        mem_hold, mem_req, fl_req, log_valid;
    logic       mem_ack = 0;
    wire [18:0] mem_addr, fl_addr;
    logic [7:0] mem_data = 'x;
    wire [1:0]  fl_op;
    wire [7:0]  fl_data, late_cnt, log_data, log_flags;
    wire [3:0]  wait_max;
    wire [31:0] log_addr;

    lpc_target dut (.*, .lclk(dclk), .lad_in(lad), .fl_busy(1'b0));
    lpc_host_model host (.lclk(lclk), .lframe_n(lframe_n), .lad(lad));

    int bad = 0;
    task automatic fail(input string msg);
        bad++;
        if (bad <= 20) $display("FAIL: at %0t: %s", $realtime, msg);
    endtask

    // ---- memory: the acknowledge comes ack_ns after the request, the data 37 ns later, as from image_mem ----
    function automatic logic [7:0] pat(input logic [18:0] a);
        return 8'(a * 37) ^ 8'(a >> 8) ^ 8'h5A;
    endfunction
    real     ack_ns = 20.0;
    realtime t_hold = 0;
    always @(posedge mem_hold) t_hold = $realtime;
    always @(mem_req) if (run) begin
        if (!mem_hold || $realtime - t_hold < 235.0) fail("the memory was not reserved 8 clocks before the request");
        mem_data = 'x;
        #(ack_ns) mem_ack = mem_req;
        #37.0 mem_data = pat(mem_addr);
    end

    int          log_n = 0;                  // entries so far, and the last one
    logic [31:0] last_addr;
    logic [7:0]  last_data, last_flags;
    always @(posedge dclk) if (log_valid) begin
        log_n++;
        last_addr = log_addr; last_data = log_data; last_flags = log_flags;
    end
    task automatic last_log(input int n0, input logic [31:0] a, input logic [7:0] d, input logic [7:0] f, input string what);
        if (log_n != n0 + 1) fail($sformatf("%s: %0d log entries instead of 1", what, log_n - n0));
        else if (last_addr !== a || last_data !== d || last_flags !== f)
            fail($sformatf("%s: log %h %h %b", what, last_addr, last_data, last_flags));
    endtask

    always @(negedge lclk) begin
        if (host.oe && !lad_z) fail("the host and the target drive LAD at the same time");
        if ((^lad) === 1'bx)   fail("undefined value on LAD");
    end

    task automatic rd(input logic [31:0] a, input string what); host.expect_byte(a, pat(a[18:0]), what); endtask

    initial begin
        logic [7:0] d, w; bit ok; logic [31:0] a; int n0, exp_w;
        #100 run = 1;
        host.idle(6);

        // 0. The corners of the bus timing: early and late data, an early and a late clock in the FPGA
        for (int k = 0; k < 6; k++) begin
            host.idle(3);
            skew       = (k < 2) ? 0.0 : (k < 4) ? 1.0 : 1.8;
            host.t_val = k[0] ? 11.0 : 2.0;
            host.idle(3);
            for (int i = 0; i < 60; i++) begin
                w = $urandom_range(8'hEF);                    // F0 is a flash command: one more log entry
                a = 32'hFFF8_0000 | 32'($urandom & 'h7FFFF);
                rd(a, $sformatf("skew %0.1f ns, data after %0.0f ns", skew, host.t_val));
                host.idle(2); n0 = log_n;
                host.put({a[31:1], 1'b0}, w);
                host.idle(3);
                last_log(n0, {a[31:1], 1'b0}, w, 8'h03, $sformatf("write, skew %0.1f ns, data after %0.0f ns", skew, host.t_val));
                if (i % 5 == 0) begin
                    host.abort_ph = $urandom_range(20, 2);
                    host.read(a, d, ok);
                    host.abort_ph = -1;
                    host.idle($urandom_range(2));
                end
            end
        end
        host.idle(3); skew = 1.0; host.t_val = 3.0; host.idle(3);

        // 1. Memory of every speed: the number of wait states is the smallest possible one
        for (int k = 0; k < 24; k++) begin
            ack_ns = 1.0 + 10.0 * k;
            for (int i = 0; i < 20; i++) begin
                a = 32'hFFF8_0000 | 32'($urandom & 'h7FFFF);
                rd(a, "random read");
                // one clock to sample ack and one to start Ready are hidden in the turnaround clocks
                exp_w = int'($floor(ack_ns / 30.0));
                if (host.waits != exp_w) fail($sformatf("ack after %0.0f ns: %0d wait states, expected %0d", ack_ns, host.waits, exp_w));
                host.idle($urandom_range(3));
            end
        end
        if (wait_max !== 4'(host.waits_max)) fail("wait_max");
        ack_ns = 95.0;

        // 2. Corners of the window, back to back, long LFRAME#
        rd(32'hFFFF_FFF0, "reset vector");
        rd(32'hFFFF_FFFF, "last byte");
        rd(32'hFFF8_0000, "first byte");
        host.read(32'hFFFF_FFF1, d, ok, 3);
        if (!ok || d !== pat(19'h7FFF1)) fail("LFRAME# 3 clocks long");

        // 3. Registers: no memory, no wait states
        host.may_wait = 0;
        host.expect_byte(32'hFF7C_0000, 8'hBF, "JEDEC manufacturer");
        host.expect_byte(32'hFF7C_0001, 8'h51, "JEDEC device");
        host.expect_byte(32'hFF7C_0100, 8'h00, "GPI_REG");
        host.expect_byte(32'hFF7C_0101, 8'h00, "unused register");
        host.may_wait = 1;

        // 4. Cycles for other devices
        host.silent(32'hFFB0_1234, 4'b0100, "address outside the window");
        host.silent(32'hFFB0_5555, 4'b0110, "write outside the window");
        host.silent(32'h000F_FFF0, 4'b0100, "low memory");
        host.silent(32'hFFFF_FFF0, 4'b1000, "DMA cycle");
        rd(32'hFFFF_FFF0, "after foreign cycles");

        // 5. Abort in every clock of a cycle, wait states included
        for (int p = 2; p <= 20; p++) begin
            host.abort_ph = p;
            host.read(32'hFFFF_1234, d, ok);
            host.abort_ph = -1;
            host.idle($urandom_range(1));
            rd(32'hFFF8_0000 + p, $sformatf("after an abort in clock %0d", p));
        end

        // 6. LCLK stops in the middle of an answer (seen as run = 0): the bus is released at once
        for (int p = 10; p <= 17; p++) begin
            host.provoke = 1;                                 // the interrupted read complains
            fork
                host.read(32'hFFFF_4321, d, ok);
                begin
                    repeat (p) @(posedge lclk);
                    #5 run = 0;
                    #1 if (!lad_z) fail("LAD is still driven after LCLK has stopped");
                end
            join_none
            #1000;
            disable fork;
            host.oe = 0; host.lframe_n = 1; host.provoke = 0;
            @(posedge lclk); #3 run = 1;
            host.idle(6);
            rd(32'hFFFF_4321, "after LCLK has come back");
        end

        // 6a. LRESET# in the middle of an answer: the bus is released within 5 clocks
        for (int p = 10; p <= 17; p++) begin
            host.provoke = 1;
            fork
                host.read(32'hFFFF_4321, d, ok);
                begin
                    repeat (p) @(posedge lclk);
                    #7 lreset_n = 0;
                    repeat (5) @(posedge lclk);
                    #1 if (!lad_z) fail("LAD is still driven during LRESET#");
                end
            join_none
            #1000;
            disable fork;
            host.oe = 0; host.lframe_n = 1; host.provoke = 0;
            host.silent(32'hFFFF_FFF0, 4'b0100, "during LRESET#");
            n0 = log_n; lreset_n = 1; host.idle(8);
            last_log(n0, 32'h0000_0000, 8'h00, 8'h46, "end of LRESET#");
            rd(32'hFFFF_4321, "after LRESET#");
        end
        // 6b. A pulse shorter than an LCLK period changes nothing, wherever it comes
        n0 = log_n;
        for (int i = 0; i < 60; i++) begin
            fork
                rd(32'hFFFF_8000 + i, "a short pulse on LRESET#");
                begin #(20 * i) lreset_n = 0; #28 lreset_n = 1; end
            join
        end
        host.idle(8);
        if (log_n != n0 + 60) fail("a short pulse on LRESET# was taken for a reset");

        // 7. Software ID mode; LRESET# ends it, and an unfinished command as well
        host.command(8'h90);
        host.expect_byte(32'hFFF8_0000, 8'hBF, "ID mode, address 0");
        host.expect_byte(32'hFFF8_0001, 8'h51, "ID mode, address 1");
        host.put(32'hFFF8_0000, 8'hF0);
        rd(32'hFFF8_0000, "after ID exit");
        host.command(8'h90);
        host.expect_byte(32'hFFF8_0000, 8'hBF, "ID mode again");
        lreset_n = 0; host.idle(10); lreset_n = 1; host.idle(8);
        rd(32'hFFF8_0000, "LRESET# in ID mode");
        host.command(8'hA0);                                  // the byte to program does not come
        lreset_n = 0; host.idle(10); lreset_n = 1; host.idle(8);
        n0 = log_n; host.put(32'hFFF8_0000, 8'h00); host.idle(3);
        last_log(n0, 32'hFFF8_0000, 8'h00, 8'h03, "a write after LRESET# in a command");

        // 8. Log
        host.idle(3); n0 = log_n;
        rd(32'hFFFF_FFF5, "log"); host.idle(3);
        last_log(n0, 32'hFFFF_FFF5, pat(19'h7FFF5), 8'h02, "read");
        n0 = log_n; host.put(32'hFFF8_1000, 8'h12); host.idle(3);
        last_log(n0, 32'hFFF8_1000, 8'h12, 8'h03, "write");
        n0 = log_n; host.io(16'h0080, 1, 8'hA5); host.io(16'h03F8, 1, 8'h5A); host.io(16'h0060, 0, 8'h00); host.idle(3);
        last_log(n0, 32'h0000_0080, 8'hA5, 8'h29, "POST code");
        io_all = 1; n0 = log_n; host.io(16'h03F8, 1, 8'h5A); host.idle(3);
        last_log(n0, 32'h0000_03F8, 8'h5A, 8'h29, "I/O write");
        n0 = log_n; host.io(16'h0060, 0, 8'h00); host.idle(3);
        last_log(n0, 32'h0000_0060, 8'h00, 8'h28, "I/O read");
        io_all = 0;

        // 9. Passive mode: silent, but the address is logged
        reply_en = 0; host.idle(3); n0 = log_n;
        host.silent(32'hFFFF_FFF0, 4'b0100, "passive mode");
        last_log(n0, 32'hFFFF_FFF0, 8'h00, 8'h0A, "passive mode");
        reply_en = 1; host.idle(3);
        rd(32'hFFFF_FFF0, "after passive mode");

        // 10. A memory that is far too slow: the bus must not hang, and the error is counted
        if (late_cnt !== 0) fail("late_cnt before the slow memory");
        ack_ns = 700.0; n0 = host.expected; host.provoke = 1;
        host.read(32'hFFFF_0000, d, ok);                      // the host gives up first
        host.provoke = 0;
        if (host.expected != n0 + 1) fail("the host did not see a time-out");
        host.idle(30); ack_ns = 20.0;
        rd(32'hFFFF_0001, "after the slow memory");
        host.idle(3); n0 = log_n; ack_ns = 700.0; host.max_sync = 30;
        host.read(32'hFFFF_0000, d, ok);                      // a patient host: the emulator gives up
        host.idle(3);
        if (!ok || d !== 8'hFF || host.waits != 12) fail($sformatf("give-up: %h after %0d wait states", d, host.waits));
        if (late_cnt !== 8'd1) fail("late_cnt");
        last_log(n0, 32'hFFFF_0000, 8'hFF, 8'h82, "late read");
        host.idle(30); ack_ns = 20.0; host.max_sync = 8;
        rd(32'hFFFF_0001, "after giving up");

        bad += host.errors;
        if (bad == 0) $display("PASS: tb_lpc, %0d reads", host.reads);
        else $display("FAIL: %0d problems", bad);
        $finish;
    end
    initial begin #5_000_000; $display("FAIL: the test hung"); $finish; end
endmodule
