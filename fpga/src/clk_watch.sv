`timescale 1ns / 1ps
// clk_watch - tells whether a foreign clock is running. running = 0 within 1 us after the last edge, and 1 again when
// the clock has been running without a break for about 12 us.
module clk_watch (
    input  logic clk,                        // 81 MHz, always present
    input  logic mon_clk,                    // the watched clock, slower than clk
    output logic running
);
    logic tick = 1'b0;
    always_ff @(posedge mon_clk) tick <= ~tick;

    logic       s1 = 1'b0, s2 = 1'b0, s3 = 1'b0;
    logic [5:0] quiet = '1;                  // clocks since the last change of tick
    logic [9:0] good  = '0;
    logic       run_q = 1'b0;
    assign running = run_q;
    always_ff @(posedge clk) begin
        s1 <= tick;
        s2 <= s1;
        s3 <= s2;
        if (s2 != s3)         quiet <= '0;
        else if (quiet != '1) quiet <= quiet + 6'd1;
        if (quiet == '1)      good <= '0;
        else if (good != '1)  good <= good + 10'd1;
        run_q <= (good == '1) && (quiet != '1);
    end
endmodule
