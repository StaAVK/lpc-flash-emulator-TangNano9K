`timescale 1ns / 1ps
// psram_phy - the I/O registers between psram_ctrl and one HyperRAM die inside the GW1NR-9.
//
// Everything on the bus is double data rate: the *_a value goes out in the first half of a clock, *_b in the second.
// The Gowin ODDR adds the same delay to every signal: a value present on the inputs in clock n is on the pins in
// clock n+3. The IDDR shows in clock n+1 what was on the pins at the start (_a) and in the middle (_b) of clock n-1.
//
// CK is made from clk_ck, a copy of clk shifted by a quarter of a period, so its edges fall in the middle of the
// output bytes. ck_en crosses to clk_ck through a falling-edge register, which leaves the crossing half a period of
// margin on both sides of the nominal 90 degrees.
module psram_phy (
    input  logic       clk,
    input  logic       clk_ck,
    input  logic       ck_en,        // 1 = one CK pulse in this clock
    input  logic       cs_n_a, cs_n_b,
    input  logic [7:0] dq_a, dq_b,
    input  logic       dq_z,         // 1 = release DQ
    input  logic       rwds_a, rwds_b,
    input  logic       rwds_z,       // 1 = release RWDS
    output logic [7:0] dq_in_a, dq_in_b,
    output logic       rwds_in_a, rwds_in_b,
    output wire        psram_ck,
    output wire        psram_ck_n,
    output wire        psram_cs_n,
    inout  wire        psram_rwds,
    inout  wire  [7:0] psram_dq
);
    logic ck_en_q = 1'b0;
    always_ff @(negedge clk) ck_en_q <= ck_en;

    ODDR #(.INIT(1'b0)) u_ck   (.CLK(clk_ck), .D0(ck_en_q),  .D1(1'b0), .TX(1'b0), .Q0(psram_ck),   .Q1());
    ODDR #(.INIT(1'b1)) u_ck_n (.CLK(clk_ck), .D0(!ck_en_q), .D1(1'b1), .TX(1'b0), .Q0(psram_ck_n), .Q1());
    ODDR #(.INIT(1'b1)) u_cs   (.CLK(clk), .D0(cs_n_a), .D1(cs_n_b), .TX(1'b0), .Q0(psram_cs_n), .Q1());

    wire rwds_o, rwds_oen, rwds_i;
    ODDR #(.INIT(1'b1)) u_rwds_o (.CLK(clk), .D0(rwds_a), .D1(rwds_b), .TX(rwds_z), .Q0(rwds_o), .Q1(rwds_oen));
    IOBUF               u_rwds   (.I(rwds_o), .OEN(rwds_oen), .O(rwds_i), .IO(psram_rwds));
    IDDR                u_rwds_i (.CLK(clk), .D(rwds_i), .Q0(rwds_in_a), .Q1(rwds_in_b));

    for (genvar k = 0; k < 8; k++) begin : g_dq
        wire o, oen, i;
        ODDR #(.INIT(1'b1)) u_o  (.CLK(clk), .D0(dq_a[k]), .D1(dq_b[k]), .TX(dq_z), .Q0(o), .Q1(oen));
        IOBUF               u_io (.I(o), .OEN(oen), .O(i), .IO(psram_dq[k]));
        IDDR                u_i  (.CLK(clk), .D(i), .Q0(dq_in_a[k]), .Q1(dq_in_b[k]));
    end
endmodule
