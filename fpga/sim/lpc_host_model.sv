`timescale 1ns / 1ps
// lpc_host_model - the motherboard side of the LPC bus for the testbenches: memory and I/O cycles, aborts, and the
// checks a real host makes (valid SYNC, not more than 8 clocks of it, a released bus after the cycle).
//
// Every step() call is one LCLK clock. It starts t_val ns after an edge (the host drives new values with a clock-to-out
// delay of 2-11 ns), reads what is on the bus at the next edge and ends t_val ns after it.
module lpc_host_model (
    input  logic       lclk,
    output logic       lframe_n,
    inout  wire  [3:0] lad
);
    real        t_val = 3.0;
    logic [3:0] lad_h = 4'hF;
    logic       oe    = 1'b0;
    initial lframe_n = 1'b1;
    assign lad = oe ? lad_h : 4'bz;

    int errors    = 0;
    int expected  = 0;                       // errors while `provoke` = 1: the testbench causes them on purpose
    bit provoke   = 1'b0;
    int max_sync  = 8;                       // clocks of SYNC before the host gives up
    int waits     = 0;                       // wait states of the last read
    int waits_max = 0;
    int reads    = 0;
    int hist [0:15];                         // reads with this number of wait states
    initial clear_hist();
    bit may_wait = 1'b1;                     // 0: a wait state is an error

    int ph;                                  // clock number inside the cycle
    int abort_ph = -1;                       // abort the cycle in this clock; -1 = never
    bit aborted;

    task automatic fail(input string msg);
        if (provoke) begin expected++; return; end
        errors++;
        if (errors <= 20) $display("FAIL: LPC host at %0t: %s", $realtime, msg);
    endtask

    task automatic step(input logic [3:0] v, input logic drive, input logic fr_n, output logic [3:0] s);
        s = lad;
        if (aborted) begin
        end else if (ph == abort_ph) begin
            // LFRAME# = 0 for 4 clocks, LAD = 1111 in the last of them
            oe = 0; lframe_n = 0;
            repeat (2) begin @(posedge lclk); #(t_val); end
            if (lad !== 4'hF) fail("the bus was not released after an abort");
            @(posedge lclk); #(t_val);
            lad_h = 4'hF; oe = 1; @(posedge lclk); #(t_val);
            lframe_n = 1; @(posedge lclk); #(t_val);
            oe = 0;
            aborted = 1;
        end else begin
            lad_h = v; oe = drive; lframe_n = fr_n;
            @(posedge lclk) s = lad;
            #(t_val);
        end
        ph++;
    endtask

    task automatic clear_hist(); for (int i = 0; i < 16; i++) hist[i] = 0; endtask
    task automatic show_hist();
        $display("            reads with 0-7 wait states: %0d %0d %0d %0d %0d %0d %0d %0d",
                 hist[0], hist[1], hist[2], hist[3], hist[4], hist[5], hist[6], hist[7]);
    endtask

    // A testbench may start a cycle at any moment, a real host starts it at a clock edge
    realtime t_edge = 0;
    always @(posedge lclk) t_edge = $realtime;
    task automatic align();
        if ($realtime - t_edge < t_val - 0.01 || $realtime - t_edge > t_val + 0.01) begin @(posedge lclk); #(t_val); end
    endtask

    task automatic idle(input int n);
        repeat (n) begin oe = 0; lframe_n = 1; @(posedge lclk); #(t_val); end
    endtask

    task automatic head(input logic [31:0] a, input logic [3:0] cyc, input int nstart = 1);
        logic [3:0] s;
        align();
        ph = 0; aborted = 0;
        repeat (nstart) step(4'h0, 1, 0, s);
        step(cyc, 1, 1, s);
        for (int i = 7; i >= 0; i--) step(a[4*i +: 4], 1, 1, s);
    endtask

    // Wait for SYNC Ready. The clock that shows it has passed when the task returns.
    task automatic sync(input logic [31:0] a, output bit ok);
        logic [3:0] s;
        ok = 0; waits = 0;
        forever begin
            step(4'hF, 0, 1, s);
            if (aborted) return;
            if (s === 4'h0) break;
            if (s !== 4'h5) begin fail($sformatf("SYNC = %h, address %h", s, a)); idle(4); return; end
            if (!may_wait) begin fail("unexpected wait state"); idle(20); return; end
            waits++;
            if (waits >= max_sync) begin                      // Ready would be one more
                fail($sformatf("more than %0d clocks of SYNC, address %h", max_sync, a));
                lframe_n = 0; repeat (4) @(posedge lclk); #3 lframe_n = 1; idle(4);
                return;
            end
        end
        if (waits > waits_max) waits_max = waits;
        ok = 1;
    endtask

    task automatic turnaround();                              // the target drives 1111, then releases the bus
        logic [3:0] s;
        step(4'hF, 0, 1, s);
        if (!aborted && s !== 4'hF) fail($sformatf("target TAR = %h", s));
        step(4'hF, 0, 1, s);
    endtask

    task automatic read(input logic [31:0] a, output logic [7:0] d, output bit ok, input int nstart = 1);
        logic [3:0] s, lo, hi;
        d = 'x; ok = 0;
        head(a, 4'b0100, nstart);
        step(4'hF, 1, 1, s);
        step(4'hF, 0, 1, s);
        sync(a, ok);
        if (!ok) return;
        step(4'hF, 0, 1, lo);
        step(4'hF, 0, 1, hi);
        turnaround();
        ok = !aborted;
        d  = {hi, lo};
        if (ok) begin reads++; if (waits < 16) hist[waits]++; end
    endtask

    task automatic write(input logic [31:0] a, input logic [7:0] d, output bit ok);
        logic [3:0] s;
        head(a, 4'b0110);
        step(d[3:0], 1, 1, s);
        step(d[7:4], 1, 1, s);
        step(4'hF, 1, 1, s);
        step(4'hF, 0, 1, s);
        sync(a, ok);
        if (ok && waits != 0) fail("wait states in a write");
        turnaround();
    endtask

    // A cycle nobody must answer: the bus stays high
    task automatic silent(input logic [31:0] a, input logic [3:0] cyc, input string what);
        logic [3:0] s;
        head(a, cyc);
        step(4'hF, 1, 1, s);
        repeat (14) begin
            step(4'hF, 0, 1, s);
            if (s !== 4'hF) begin fail({what, ": somebody answered"}); break; end
        end
    endtask

    // I/O cycle: the emulator only listens
    task automatic io(input logic [15:0] port, input bit wr, input logic [7:0] d);
        logic [3:0] s;
        align();
        ph = 0; aborted = 0;
        step(4'h0, 1, 0, s);
        step(wr ? 4'b0010 : 4'b0000, 1, 1, s);
        for (int i = 3; i >= 0; i--) step(port[4*i +: 4], 1, 1, s);
        if (wr) begin step(d[3:0], 1, 1, s); step(d[7:4], 1, 1, s); end
        step(4'hF, 1, 1, s);
        repeat (6) begin step(4'hF, 0, 1, s); if (s !== 4'hF) fail("I/O cycle: somebody answered"); end
    endtask

    // ---- on top of the cycles: the way flash programs work ----
    task automatic expect_byte(input logic [31:0] a, input logic [7:0] e, input string what);
        logic [7:0] d; bit ok;
        read(a, d, ok);
        if (!ok)          fail($sformatf("%s: the read of %h did not complete", what, a));
        else if (d !== e) fail($sformatf("%s: %h read %h, expected %h", what, a, d, e));
    endtask
    task automatic put(input logic [31:0] a, input logic [7:0] d);
        bit ok;
        write(a, d, ok);
        if (!ok) fail($sformatf("the write to %h did not complete", a));
    endtask
    task automatic command(input logic [7:0] c);              // JEDEC prefix: 5555 = AA, 2AAA = 55, 5555 = c
        put(32'hFFFF_5555, 8'hAA); put(32'hFFFF_2AAA, 8'h55); put(32'hFFFF_5555, c);
    endtask
    task automatic program_byte(input logic [31:0] a, input logic [7:0] d);
        command(8'hA0); put(a, d);
    endtask
    task automatic erase(input logic [31:0] a, input logic [7:0] c);     // 30 sector, 50 block, 10 chip (a = FFFF_5555)
        command(8'h80); put(32'hFFFF_5555, 8'hAA); put(32'hFFFF_2AAA, 8'h55); put(a, c);
    endtask
    task automatic poll(input logic [31:0] a, output int n);  // Toggle Bit polling; n = status reads that toggled
        logic [7:0] d1, d2; bit ok;
        n = 0;
        read(a, d1, ok);
        forever begin
            read(a, d2, ok);
            if (d1[6] === d2[6]) return;
            d1 = d2;
            if (++n > 100000) begin fail("the flash operation never ends"); return; end
        end
    endtask
endmodule
