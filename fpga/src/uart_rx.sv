`timescale 1ns / 1ps
// uart_rx - UART receiver, 8 data bits, no parity, 1 stop bit.
//
// The bit rate is set by `inc`: a phase accumulator adds it on every clock and one bit lasts one full turn of the
// accumulator, so the rate does not have to divide the clock evenly:
//   inc = baud * 2**24 / clock frequency
// A falling edge on the line presets the accumulator to half a turn, which puts every sample in the middle of a bit.
module uart_rx (
    input  logic        clk,
    input  logic [23:0] inc,
    input  logic        rx,          // serial input, asynchronous
    output logic [7:0]  data,
    output logic        valid,       // one-clock pulse: data holds a new byte
    output logic        frame_err    // one-clock pulse: the stop bit was 0, the byte is dropped
);
    // Registers behind the outputs: Gowin EDA ignores initial values given to the ports themselves.
    logic [7:0] data_q = '0;
    logic       valid_q = 1'b0, err_q = 1'b0;
    assign data      = data_q;
    assign valid     = valid_q;
    assign frame_err = err_q;

    logic s1 = 1'b1, s2 = 1'b1;      // synchroniser
    logic s3 = 1'b1, s4 = 1'b1;
    logic line = 1'b1;               // the line without spikes shorter than two clocks: 2 of the last 3 samples
    always_ff @(posedge clk) begin
        s1   <= rx;
        s2   <= s1;
        s3   <= s2;
        s4   <= s3;
        line <= (s2 & s3) | (s2 & s4) | (s3 & s4);
    end

    logic        busy = 1'b0;
    logic        wait_high = 1'b0;   // after a framing error: wait for the line to go idle
    logic [23:0] acc  = '0;
    logic [3:0]  n    = '0;          // 0 = start bit, 1-8 = data bits, 9 = stop bit
    logic [7:0]  sh   = '0;
    logic        turn = 1'b0;        // the accumulator has just made a full turn (a register for speed)

    always_ff @(posedge clk) begin
        valid_q <= 1'b0;
        err_q   <= 1'b0;
        if (!busy) begin
            acc  <= 24'h800000 + inc;                // one step ahead, because `turn` comes a clock later
            turn <= 1'b0;
            n    <= '0;
            if (line)            wait_high <= 1'b0;
            else if (!wait_high) busy      <= 1'b1;
        end else begin
            {turn, acc} <= {1'b0, acc} + {1'b0, inc};
            if (turn) begin                       // middle of a bit
                n <= n + 4'd1;
                if (n == 4'd0) begin
                    if (line) busy <= 1'b0;          // a glitch, not a start bit
                end else if (n <= 4'd8) begin
                    sh <= {line, sh[7:1]};           // least significant bit first
                end else begin
                    busy <= 1'b0;
                    if (line) begin
                        data_q  <= sh;
                        valid_q <= 1'b1;
                    end else begin
                        err_q     <= 1'b1;
                        wait_high <= 1'b1;
                    end
                end
            end
        end
    end
endmodule
