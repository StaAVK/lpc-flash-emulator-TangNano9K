`timescale 1ns / 1ps
// tb_psram - psram_ctrl against the HyperRAM model, driven by mem_bist: full words, byte masks, random and sequential
// reads, refresh collisions, and data arriving early, in time and late (the two capture edges).
module tb_psram;
    localparam real T = 1000.0 / 81.0;
    logic clk = 0, clk_ck = 0;
    initial forever begin clk = 1; #(T / 2); clk = 0; #(T / 2); end
    initial begin #(T / 4); forever begin clk_ck = 1; #(T / 2); clk_ck = 0; #(T / 2); end end
    GSR GSR (.GSRI(1'b1));                   // the Gowin primitives look for it by this name

    logic        rst = 1, rd_half = 0, start = 0, sequential = 0, burst = 0;
    logic [1:0]  op = 0;
    logic [4:0]  size = 0;
    logic [7:0]  gap = 0;
    logic [15:0] seed = 16'h1234;
    real         t_ckd = 6.0;
    int          bad = 0;

    wire        soon;
    wire [15:0] first;
    wire        busy, req, ready, wr, rvalid, slow, timeout;
    wire [20:0] addr, bad_addr;
    wire [15:0] wdata, rdata, bad_bits;
    wire [1:0]  wmask;
    wire [31:0] errors, slow_cnt, timeouts, clocks;
    wire [7:0]  lat_min, lat_max, dq;
    wire        ck, ck_n, cs_n, reset_n, rwds;

    mem_bist u_bist (.*, .size_log2(size));
    psram_ctrl dut (.*, .psram_ck(ck), .psram_ck_n(ck_n), .psram_cs_n(cs_n), .psram_reset_n(reset_n),
                    .psram_rwds(rwds), .psram_dq(dq));
    hyperram_model u_mem (.*);

    // The FPGA and the memory must never drive the bus at the same time
    wire dq_fight   = !dut.u_phy.g_dq[0].oen && u_mem.dq_o !== 8'hzz;
    wire rwds_fight = !dut.u_phy.rwds_oen && u_mem.rwds_o !== 1'bz;
    always @(posedge dq_fight, posedge rwds_fight) begin
        bad++;
        if (bad < 5) $display("FAIL: bus conflict at %0t (DQ %b, RWDS %b)", $realtime, dq_fight, rwds_fight);
    end

    // `soon` comes 4 clocks before the first word (5 when the data arrive a clock later), `first` keeps that word
    int   since = 100;
    logic want  = 0;
    logic [15:0] w0;
    int   seen_soon = 0;
    always @(posedge clk) if (!rst) begin
        since <= soon ? 1 : since + 1;
        if (soon) begin want <= 1; seen_soon++; end
        if (rvalid && want && !timeout) begin
            want <= 0;
            w0   <= rdata;
            if (since != ((t_ckd > 11.0) ? 5 : 4)) begin bad++; $display("FAIL: soon came %0d clocks before the data", since); end
            if (burst && first !== rdata) begin bad++; $display("FAIL: first = %h, not %h", first, rdata); end
        end else if (rvalid && burst && first !== w0) begin bad++; $display("FAIL: first has changed"); end
    end

    task run(input logic [1:0] o, input logic [4:0] s, input logic sequ, input logic [7:0] g);
        @(posedge clk); #1 op = o; size = s; sequential = sequ; gap = g; start = 1;
        @(posedge clk); #1 start = 0;
        @(posedge clk); wait (!busy); @(posedge clk);
        if (o[1]) $display("  op %0d: %0d reads, %0d errors, %0d slow, latency %0d..%0d", o, 1 << s, errors, slow_cnt, lat_min, lat_max);
        if (o[1] && (errors != 0 || timeouts != 0)) begin bad++; $display("FAIL: first at %h, bits %h", bad_addr, bad_bits); end
    endtask

    initial begin
        for (int k = 0; k < 3; k++) begin
            case (k)
                0: begin t_ckd = 6.0;  rd_half = 0; end
                1: begin t_ckd = 1.0;  rd_half = 1; end
                2: begin t_ckd = 12.0; rd_half = 1; end
            endcase
            $display("CK to data %0.1f ns, rd_half = %0d", t_ckd, rd_half);
            rst = 1; repeat (20) @(posedge clk); #1 rst = 0;
            wait (ready); repeat (4) @(posedge clk);         // the pins lag behind
            if (u_mem.cr0 != 16'h8FE6) begin bad++; $display("FAIL: CR0 = %h", u_mem.cr0); end
            seed = 16'h1234 + 16'(k);
            run(2'd0, 5'd10, 1, 8'd0);
            run(2'd2, 5'd10, 0, 8'd0);
            run(2'd1, 5'd10, 1, 8'd3);
            run(2'd3, 5'd10, 1, 8'd7);
            burst = 1;
            run(2'd3, 5'd10, 0, 8'd0);
            run(2'd3, 5'd8, 1, 8'd0);
            burst = 0;
            if (k == 0 && (lat_min != 12 || lat_max != 15)) begin bad++; $display("FAIL: latency"); end
        end
        // With no usable strobe a read must end with timeout instead of hanging
        force u_mem.rwds_o = 1'b0;
        op = 2; size = 2; @(posedge clk); #1 start = 1; @(posedge clk); #1 start = 0; @(posedge clk);
        wait (!busy);
        release u_mem.rwds_o;
        if (timeouts != 4) begin bad++; $display("FAIL: %0d timeouts instead of 4", timeouts); end
        if (seen_soon < 9000) begin bad++; $display("FAIL: soon was seen only %0d times", seen_soon); end
        bad += u_mem.errors;
        if (bad == 0) $display("PASS: psram_ctrl");
        else $display("FAIL: %0d problems", bad);
        $finish;
    end
endmodule
