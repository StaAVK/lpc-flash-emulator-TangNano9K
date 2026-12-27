`timescale 1ns / 1ps
// sync_fifo - byte queue in one clock domain, made of one Block RAM (2 KB).
// The oldest byte is already on rd_data while !empty; rd_en = 1 drops it. After that `empty` is 1 for one or two clocks
// even if more bytes are waiting. A byte written to a full queue is lost.
module sync_fifo #(
    parameter int AW = 11                    // depth = 2**AW bytes
) (
    input  logic       clk,
    input  logic       wr_en,
    input  logic [7:0] wr_data,
    input  logic       rd_en,
    output logic [7:0] rd_data,
    output logic       empty
);
    logic [7:0]  mem [0:(1<<AW)-1];
    logic [AW:0] wp = '0, rp = '0;
    logic [AW:0] wp_q = '0;                  // wp one clock ago: a byte counts as present once it can be read
    logic [7:0]  ram_q = '0, rd_q = '0;
    logic        ram_ok = 1'b0;              // ram_q holds mem[rp]
    logic        have = 1'b0;                // rd_q holds the oldest byte (a register of its own: Block RAM is slow)

    wire full  = (wp[AW-1:0] == rp[AW-1:0]) && (wp[AW] != rp[AW]);
    wire do_wr = wr_en && !full;
    assign empty   = !have;
    assign rd_data = rd_q;

    always_ff @(posedge clk) if (do_wr) mem[wp[AW-1:0]] <= wr_data;
    always_ff @(posedge clk) ram_q <= mem[rp[AW-1:0]];
    always_ff @(posedge clk) begin
        if (do_wr) wp <= wp + 1'b1;
        wp_q <= wp;
        ram_ok <= (wp_q != rp) && !ram_ok;
        if (ram_ok && !have) begin
            rd_q <= ram_q;
            have <= 1'b1;
            rp   <= rp + 1'b1;
        end else if (rd_en) have <= 1'b0;
    end
endmodule
