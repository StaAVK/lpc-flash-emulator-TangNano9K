`timescale 1ns / 1ps
// top_psram_test - diagnostic: tests psram_ctrl on the board and measures its latency and timing margins.
// See mem_test for the commands and mem_bist for the tests.
module top_psram_test #(
    parameter logic [23:0] UART_INC = 24'd71583
) (
    input  logic        clk,                 // 27 MHz oscillator
    input  logic        uart_rx,
    output logic        uart_tx,
    output logic [5:0]  led,
    // The memory inside the FPGA package: Gowin EDA recognises these port names and places them by itself.
    output wire  [1:0]  O_psram_ck,
    output wire  [1:0]  O_psram_ck_n,
    output wire  [1:0]  O_psram_cs_n,
    output wire  [1:0]  O_psram_reset_n,
    inout  wire  [1:0]  IO_psram_rwds,
    inout  wire  [15:0] IO_psram_dq
);
    wire         clk_mem, clk_ck, locked, rst, req, ready, wr, burst, rvalid, slow, timeout, rd_half;
    wire  [3:0]  phase;
    wire  [20:0] addr;
    wire  [15:0] wdata, rdata;
    wire  [1:0]  wmask;

    mem_pll #(.MUL(3), .DIV(1), .ODIV(8)) u_pll (
        .clk27(clk), .phase(phase), .clk(clk_mem), .clk_ck(clk_ck), .locked(locked));

    mem_test #(.UART_INC(UART_INC)) u_test (
        .clk27(clk), .uart_rx(uart_rx), .uart_tx(uart_tx), .led(led), .phase(phase), .rd_half(rd_half),
        .clk(clk_mem), .clk_ok(locked), .rst(rst), .req(req), .ready(ready), .wr(wr), .burst(burst),
        .addr(addr), .wdata(wdata), .wmask(wmask), .rdata(rdata), .rvalid(rvalid), .slow(slow), .timeout(timeout));

    psram_ctrl #(.CLK_HZ(81_000_000), .LATENCY(3)) u_psram (
        .clk(clk_mem), .clk_ck(clk_ck), .rst(rst), .rd_half(rd_half),
        .req(req), .ready(ready), .wr(wr), .burst(burst), .addr(addr), .wdata(wdata), .wmask(wmask),
        .rdata(rdata), .rvalid(rvalid), .slow(slow), .timeout(timeout), .soon(), .first(),
        .psram_ck(O_psram_ck[0]), .psram_ck_n(O_psram_ck_n[0]), .psram_cs_n(O_psram_cs_n[0]),
        .psram_reset_n(O_psram_reset_n[0]), .psram_rwds(IO_psram_rwds[0]), .psram_dq(IO_psram_dq[7:0]));

    // The second die is not used: keep it deselected and in reset.
    assign O_psram_ck[1]      = 1'b0;
    assign O_psram_ck_n[1]    = 1'b1;
    assign O_psram_cs_n[1]    = 1'b1;
    assign O_psram_reset_n[1] = 1'b0;
    assign IO_psram_rwds[1]   = 1'bz;
    assign IO_psram_dq[15:8]  = 8'hzz;
endmodule
