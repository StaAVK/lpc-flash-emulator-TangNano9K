`timescale 1ns / 1ps
// log_ram - the memory of the LPC cycle log: written in the LCLK domain, read in the memory clock domain (Block RAM).
// An entry is 64 bits = {address[31:0], data[7:0], flags[7:0], entry number[15:0]}; 512 entries, a ring.
module log_ram (
    input  logic        wclk,
    input  logic        we,
    input  logic [8:0]  waddr,
    input  logic [63:0] wdata,
    input  logic        rclk,
    input  logic [8:0]  raddr,
    output logic [63:0] rdata                // valid 1 clock after raddr
);
    logic [63:0] mem [0:511];
    always_ff @(posedge wclk) if (we) mem[waddr] <= wdata;
    always_ff @(posedge rclk) rdata <= mem[raddr];
endmodule
