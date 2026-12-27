`timescale 1ns / 1ps
// mem_pll - makes a clock from the 27 MHz oscillator: clk = 27 MHz * MUL / DIV, and clk_ck, the same clock
// delayed by `phase` sixteenths of a period (4 = 90 degrees).
module mem_pll #(
    parameter int MUL  = 3,
    parameter int DIV  = 1,
    parameter int ODIV = 8                   // clk * ODIV must be inside the VCO range, 400-1200 MHz
) (
    input  logic       clk27,
    input  logic [3:0] phase,                // may change while running; reset the memory controller afterwards
    output wire        clk,
    output wire        clk_ck,
    output wire        locked
);
    rPLL #(
        .FCLKIN("27"), .DEVICE("GW1NR-9C"),
        .IDIV_SEL(DIV - 1), .FBDIV_SEL(MUL - 1), .ODIV_SEL(ODIV),
        .DYN_IDIV_SEL("false"), .DYN_FBDIV_SEL("false"), .DYN_ODIV_SEL("false"),
        .DYN_DA_EN("true"), .PSDA_SEL("0100"), .DUTYDA_SEL("1000"),
        .CLKOUT_FT_DIR(1'b1), .CLKOUTP_FT_DIR(1'b1), .CLKOUT_DLY_STEP(0), .CLKOUTP_DLY_STEP(0),
        .CLKFB_SEL("internal"), .CLKOUT_BYPASS("false"), .CLKOUTP_BYPASS("false"), .CLKOUTD_BYPASS("false"),
        .DYN_SDIV_SEL(2), .CLKOUTD_SRC("CLKOUT"), .CLKOUTD3_SRC("CLKOUT")
    ) u_rpll (
        .CLKIN(clk27), .CLKFB(1'b0), .RESET(1'b0), .RESET_P(1'b0),
        .FBDSEL(6'd0), .IDSEL(6'd0), .ODSEL(6'd0),
        .PSDA(phase), .DUTYDA(phase + 4'd8),              // falling edge half a period after the rising one
        .FDLY(4'b1111),                                   // no fine delay
        .CLKOUT(clk), .CLKOUTP(clk_ck), .CLKOUTD(), .CLKOUTD3(), .LOCK(locked));
endmodule
