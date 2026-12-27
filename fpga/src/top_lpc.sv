`timescale 1ns / 1ps
// top_lpc - LPC flash emulator for the Tang Nano 9K: lpc_emu with the clocks and the pins of the LPC bus.
module top_lpc #(
    parameter int BAUD       = 3_000_000,
    parameter int RX_TO_BITS = 22,           // changed only to make simulation shorter: see cmd_decoder, flash_engine
    parameter int T_PROG_US  = 14,
    parameter int T_ERASE_US = 18_000,
    parameter int T_CHIP_US  = 70_000
) (
    input  logic        clk,                 // 27 MHz oscillator
    input  logic        uart_rx,
    output logic        uart_tx,
    output logic [5:0]  led,                 // lit at 0

    input  logic        lpc_lclk,
    input  logic        lpc_lreset_n,
    input  logic        lpc_lframe_n,
    inout  wire  [3:0]  lpc_lad,

    // The memory inside the FPGA package: Gowin EDA recognises these port names and places them by itself.
    output wire  [1:0]  O_psram_ck,
    output wire  [1:0]  O_psram_ck_n,
    output wire  [1:0]  O_psram_cs_n,
    output wire  [1:0]  O_psram_reset_n,
    inout  wire  [1:0]  IO_psram_rwds,
    inout  wire  [15:0] IO_psram_dq
);
    wire        clk_mem, clk_ck, clk_fast, locked, lclk, lframe_n, lad_z;
    wire  [3:0] lad_out, lad_in;
    wire  [5:0] led_on;
    assign led     = ~led_on;
    assign lpc_lad = lad_z ? 4'bzzzz : lad_out;

    mem_pll #(.MUL(3), .DIV(1), .ODIV(8)) u_pll (
        .clk27(clk), .phase(4'd4), .clk(clk_mem), .clk_ck(clk_ck), .locked(locked));

    mem_pll #(.MUL(12), .DIV(1), .ODIV(2)) u_pll_fast (
        .clk27(clk), .phase(4'd4), .clk(clk_fast), .clk_ck(), .locked());

    // The motherboard may change LAD and LFRAME# right after the rising edge of LCLK, but lclk comes 5-6 ns after
    // it (lclk_filter, clock tree). The delay elements of the pins, 127 steps of 30 ps, make up for this.
    lclk_filter u_lclk (.clk_fast(clk_fast), .lclk_in(lpc_lclk), .lclk(lclk));
    wire [4:0] pin = {lpc_lframe_n, lpc_lad};
    wire [4:0] pin_late;
    assign {lframe_n, lad_in} = pin_late;
    for (genvar i = 0; i < 5; i++) begin : g_delay
        IODELAY #(.C_STATIC_DLY(127)) u_dly (.DI(pin[i]), .DO(pin_late[i]), .DF(), .SDTAP(1'b0), .SETN(1'b0), .VALUE(1'b0));
    end

    lpc_emu #(.BAUD(BAUD), .RX_TO_BITS(RX_TO_BITS), .T_PROG_US(T_PROG_US), .T_ERASE_US(T_ERASE_US), .T_CHIP_US(T_CHIP_US)) u_emu (
        .clk(clk_mem), .clk_ck(clk_ck), .clk_ok(locked), .uart_rx(uart_rx), .uart_tx(uart_tx),
        .lclk(lclk), .lreset_n(lpc_lreset_n), .lframe_n(lframe_n),
        .lad_in(lad_in), .lad_out(lad_out), .lad_z(lad_z), .mode(), .led(led_on),
        .O_psram_ck(O_psram_ck), .O_psram_ck_n(O_psram_ck_n), .O_psram_cs_n(O_psram_cs_n),
        .O_psram_reset_n(O_psram_reset_n), .IO_psram_rwds(IO_psram_rwds), .IO_psram_dq(IO_psram_dq));
endmodule
