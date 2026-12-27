`timescale 1ns / 1ps
// uart_tx - UART transmitter, 8 data bits, no parity, 1 stop bit. See uart_rx for the meaning of `inc`.
//
// A byte is taken on every clock with start = ready = 1. `ready` rises in the last clock of the stop bit, so a
// waiting byte follows without a gap and the full line rate is reached.
module uart_tx (
    input  logic        clk,
    input  logic [23:0] inc,
    input  logic [7:0]  data,
    input  logic        start,
    output logic        ready,
    output logic        tx
);
    logic        busy = 1'b0;
    logic        tx_q = 1'b1;
    logic [23:0] acc  = '0;
    logic [3:0]  n    = '0;          // bits completed so far
    logic [8:0]  sh   = '1;          // data and stop bit still to be sent, the next one is sh[0]
    logic        turn = 1'b0;        // the accumulator has just made a full turn (a register for speed)

    assign tx    = tx_q;
    assign ready = !busy || (turn && n == 4'd9);

    always_ff @(posedge clk) begin
        if (busy) {turn, acc} <= {1'b0, acc} + {1'b0, inc};
        else      {turn, acc} <= {1'b0, inc};        // one step ahead, because `turn` comes a clock later

        if (ready) begin
            n    <= '0;
            busy <= start;
            tx_q <= !start;                          // start bit, or an idle line
            sh   <= {1'b1, data};
        end else if (turn) begin
            n    <= n + 4'd1;
            tx_q <= sh[0];
            sh   <= {1'b1, sh[8:1]};
        end
    end
endmodule
