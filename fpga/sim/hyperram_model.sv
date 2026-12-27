`timescale 1ns / 1ps
// hyperram_model - behavioural model of one HyperRAM die, as described by the HyperBus datasheets (Winbond W955D8 /
// W957D8, ISSI IS66WVH8M8). It reports every broken rule as an error; memory that was never written reads as X.
// Like any model it encodes one reading of the datasheet; only the board can prove that reading right.
module hyperram_model #(
    parameter int REFRESH_ONE_IN = 8         // on average one access in N collides with a refresh
) (
    input real        t_ckd,                 // CK to DQ/RWDS delay, ns, including the pads of both chips
    input wire        ck, ck_n, cs_n, reset_n,
    inout wire        rwds,
    inout wire  [7:0] dq
);
    logic [15:0] mem [0:(1<<21)-1];
    logic [15:0] cr0 = 16'h8F1F;             // power-on value: 6 clocks, fixed latency
    int  errors = 0, slow_cnt = 0, access_cnt = 0;

    logic       rwds_o = 1'bz;
    logic [7:0] dq_o   = 8'hzz;
    assign rwds = rwds_o;
    assign dq   = dq_o;

    task fail(input string what);
        errors++;
        if (errors <= 10) $display("FAIL: model at %0t: %s", $realtime, what);
    endtask

    int latency;
    wire [3:0] cr0_latency = cr0[7:4];
    always_comb case (cr0_latency)
        4'b1110: latency = 3;
        4'b1111: latency = 4;
        4'b0000: latency = 5;
        default: latency = 6;
    endcase

    int wrap;                                // address bits that count in a wrapped burst
    wire [1:0] cr0_wrap = cr0[1:0];
    always_comb case (cr0_wrap)
        2'b00: wrap = 63;
        2'b01: wrap = 31;
        2'b10: wrap = 7;
        2'b11: wrap = 15;
    endcase

    int          e;                          // CK edges seen since CS# fell
    int          first;                      // edge number of the first data byte
    logic        ext;
    logic [47:0] ca;
    logic [7:0]  byte_a;
    logic        mask_a;
    int          a;
    logic [15:0] w;
    realtime     t_cs_fall = 0, t_cs_rise = 0, t_edge = 0, t_dq = 0, t_reset = 0;
    logic        host_drives = 0;            // DQ must obey setup and hold now

    always @(posedge reset_n) t_reset = $realtime;

    always @(negedge cs_n) if (reset_n) begin
        if (ck !== 1'b0) fail("CS# fell while CK was high");
        if ($realtime - t_cs_rise < 10.0) fail("tCSHI");
        if ($realtime - t_reset < 150000.0) fail("access before tVCS");
        t_cs_fall = $realtime;
        e = 0; ca = '0; host_drives = 1;
        ext = cr0[3] || ($urandom_range(REFRESH_ONE_IN - 1) == 0);
        rwds_o <= #11.9 ext;                 // tDSV max is 12 ns
    end

    always @(posedge cs_n) if (reset_n) begin
        if (ck !== 1'b0) fail("CS# rose while CK was high");
        if ($realtime - t_cs_fall > 4000.0) fail("tCSM");
        t_cs_rise = $realtime;
        host_drives = 0;
        rwds_o <= #6 1'bz;
        dq_o   <= #6 8'hzz;
    end

    always @(dq) begin
        t_dq = $realtime;
        if (host_drives && e > 0 && !cs_n && $realtime - t_edge < 1.0) fail("tIH");
    end

    always @(ck) if (!cs_n && reset_n && $realtime > 0) begin
        t_edge = $realtime;
        if (ck_n !== ~ck) fail("CK# is not the inverse of CK");
        if (e == 0 && $realtime - t_cs_fall < 3.0) fail("tCSS");
        if (host_drives && $realtime - t_dq < 1.0) fail("tIS");
        if (e < 6) begin
            if (^dq === 1'bx) fail("undefined command byte");
            ca = {ca[39:0], dq};
            if (e == 3 && $realtime - t_cs_rise < 40.0) fail("tRWR");
        end
        if (e == 5) begin
            #0.1;
            a     = {ca[36:16], ca[2:0]};
            first = 2 * (2 + (ext ? 2 : 1) * latency);
            access_cnt++;
            if (ext) slow_cnt++;
            host_drives = (ca[47:46] == 2'b01);
            if (!ca[45] && !cr0[2]) fail("hybrid bursts are not modelled");
            if (!ca[47] && ca[46]) first = 6;                          // register write: no latency
            else rwds_o <= #(t_ckd) ca[47] ? 1'b0 : 1'bz;
        end
        if (e >= first && e >= 6) begin
            if (ca[47]) begin                                          // read
                rwds_o <= #(t_ckd) ck;
                dq_o   <= #(t_ckd) ck ? mem[a][15:8] : mem[a][7:0];
                if (!ck) a = ca[45] ? a + 1 : (a & ~wrap) | ((a + 1) & wrap);
            end else if (ca[46]) begin                                 // register write
                if (ck) byte_a = dq;
                else if (ca == 48'h6000_0100_0000) begin
                    cr0 = {byte_a, dq};
                    host_drives = 0;
                end else fail("write to an unknown register");
            end else begin                                             // memory write
                if (rwds === 1'bx || rwds === 1'bz) fail("RWDS not driven during write data");
                if (ck) begin byte_a = dq; mask_a = rwds; end
                else begin
                    w = mem[a];
                    if (!mask_a) w[15:8] = byte_a;
                    if (!rwds)   w[7:0]  = dq;
                    if (!mask_a || !rwds) begin
                        if (^w === 1'bx && mem[a] !== 16'hxxxx) fail("undefined data written");
                        mem[a] = w;
                    end
                    a++;
                end
                if (!rwds && $realtime - t_dq < 1.0) fail("tIS of write data");
            end
        end
        e++;
    end
endmodule
