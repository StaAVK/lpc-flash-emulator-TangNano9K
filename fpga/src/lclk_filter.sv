`timescale 1ns / 1ps
// lclk_filter - the bus clock without false edges.
//
// When several LAD lines change together, LCLK dips for a few ns. On a real motherboard (30 ns period, 5 cm wires) one
// read in 11-17 had a false rising edge. Nearly all came within 11 ns of the true one, the latest, one in millions of
// reads, 14-20 ns after it. Each of them would be an extra clock. So the output rises with the input without waiting
// for anything, and the input is then ignored for STAGES periods of clk_fast (one less if the edges meet well) and the
// delays of the nets, about 4 ns: 20-23 ns together. The output falls 3 ns before the end of this time: only the rising
// edge of lclk has a meaning.
//
// Gowin EDA cannot check this time, so the places of the registers are fixed in the .cst file and STAGES was chosen by
// measuring on the board. If clk_fast does not run, lclk stops.
module lclk_filter #(
    parameter int STAGES = 6
) (
    input  logic clk_fast,                   // 324 MHz, no relation to LCLK
    input  logic lclk_in,
    output wire  lclk
);
    logic              q   = 1'b0;
    logic              clr = 1'b0;           // one period long: a pulse that q ends itself could be too short
    logic [STAGES-2:0] age = '0;             // q in the last clocks
    always_ff @(posedge lclk_in or posedge clr) if (clr) q <= 1'b0; else q <= 1'b1;
    always_ff @(posedge clk_fast) begin
        age <= {age[STAGES-3:0], q};
        clr <= age[STAGES-3] & ~age[STAGES-2];
    end
    BUFG u_buf (.I(q), .O(lclk));
endmodule
