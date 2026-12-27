`timescale 1ns / 1ps
// mem_test - connects mem_bist to the PC over the UART (115200 baud). PC side: tools/psram_test.py.
//
// Command, 8 bytes:  A5 flags phase size gap seed_hi seed_lo 5A
//   flags: bits 1:0 operation of mem_bist, bit 2 sequential addresses, bit 3 rd_half,
//          bit 4 burst reads, bit 7 = instead of a test, apply phase and rd_half and restart the memory controller
// Reply, 24 bytes:   5A errors[4] slow[4] timeouts[4] clocks[4] lat_min lat_max bad_addr[3] bad_bits[2]
//   It is sent when the operation is finished. Multi-byte fields start with the most significant byte.
module mem_test #(
    parameter logic [23:0] UART_INC = 24'd71583   // bit rate, see uart_rx; larger in simulation
) (
    input  logic        clk27,
    input  logic        uart_rx,
    output logic        uart_tx,
    output logic [5:0]  led,

    output logic [3:0]  phase,
    output logic        rd_half,

    // memory controller side
    input  logic        clk,
    input  logic        clk_ok,              // the clock is stable
    output logic        rst,
    output logic        req,
    input  logic        ready,
    output logic        wr,
    output logic        burst,
    output logic [20:0] addr,
    output logic [15:0] wdata,
    output logic [1:0]  wmask,
    input  logic [15:0] rdata,
    input  logic        rvalid,
    input  logic        slow,
    input  logic        timeout
);
    // ======================= 27 MHz: UART =======================
    logic [7:0]   rx_data;
    logic         rx_valid, tx_ready;
    logic [191:0] reply    = '0;
    logic [4:0]   left     = '0;             // reply bytes still to be sent
    uart_rx u_rx (.clk(clk27), .inc(UART_INC), .rx(uart_rx), .data(rx_data), .valid(rx_valid), .frame_err());
    uart_tx u_tx (.clk(clk27), .inc(UART_INC), .data(reply[191:184]), .start(left != 0), .ready(tx_ready), .tx(uart_tx));

    logic [63:0] frame   = '0;
    logic [3:0]  have    = '0;               // command bytes received
    logic [17:0] pause   = '0;               // a pause of 10 ms inside a command drops it
    logic        go_t    = 1'b0;             // toggles to start an operation
    logic        waiting = 1'b0;
    logic        d1 = 1'b0, d2 = 1'b0;
    logic        done_t  = 1'b0;             // memory clock domain: toggles when the operation is finished
    logic [3:0]  phase_q = 4'd4;
    logic        half_q  = 1'b0;
    logic        failed  = 1'b0;
    assign phase   = phase_q;
    assign rd_half = half_q;

    wire [7:0] flags = frame[55:48];         // stable while an operation runs: new commands are not accepted
    assign burst = flags[4];

    logic [31:0] errors, slow_cnt, timeouts, clocks;
    logic [7:0]  lat_min, lat_max;
    logic [20:0] bad_addr;
    logic [15:0] bad_bits;

    always_ff @(posedge clk27) begin
        d1 <= done_t;
        d2 <= d1;
        if (left != 0 && tx_ready) begin
            reply <= reply << 8;
            left  <= left - 5'd1;
        end
        pause <= rx_valid ? '0 : pause + 18'd1;
        if (&pause) have <= '0;
        if (rx_valid && !waiting && left == 0) begin
            frame <= {frame[55:0], rx_data};
            have  <= (have == 0 && rx_data != 8'hA5) ? 4'd0 : have + 4'd1;
        end
        if (have == 4'd8) begin
            have <= '0;
            if (frame[7:0] == 8'h5A) begin
                go_t    <= !go_t;
                waiting <= 1'b1;
                if (flags[7]) begin
                    phase_q <= frame[43:40];
                    half_q  <= flags[3];
                end
            end
        end
        if (waiting && d2 == go_t) begin
            waiting <= 1'b0;
            reply   <= {8'h5A, errors, slow_cnt, timeouts, clocks, lat_min, lat_max, 3'd0, bad_addr, bad_bits};
            left    <= 5'd24;
            failed  <= (errors != 0) || (timeouts != 0);
        end
    end

    // ======================= memory clock =======================
    logic       g1 = 1'b0, g2 = 1'b0, ok1 = 1'b0, ok2 = 1'b0;
    logic       rst_q = 1'b1, start = 1'b0, wait_ready = 1'b0, wait_bist = 1'b0;
    logic [9:0] rst_cnt = '0;
    logic       busy;
    assign rst = rst_q;
    always_ff @(posedge clk) begin
        g1    <= go_t;
        g2    <= g1;
        ok1   <= clk_ok;
        ok2   <= ok1;
        start <= 1'b0;
        rst_q <= !ok2 || (rst_cnt != 0);
        if (rst_cnt != 0) rst_cnt <= rst_cnt - 10'd1;
        if (g2 != done_t && !wait_ready && !wait_bist) begin
            if (flags[7]) rst_cnt <= '1;
            wait_ready <= 1'b1;
        end
        if (wait_ready && rst_cnt == 0 && !rst_q && ready) begin
            wait_ready <= 1'b0;
            if (flags[7]) done_t <= g2;
            else begin
                start     <= 1'b1;
                wait_bist <= 1'b1;
            end
        end
        if (wait_bist && !start && !busy) begin
            wait_bist <= 1'b0;
            done_t    <= g2;
        end
    end

    mem_bist u_bist (
        .clk(clk), .start(start), .op(flags[1:0]), .size_log2(frame[36:32]), .burst(flags[4]), .sequential(flags[2]),
        .gap(frame[31:24]), .seed(frame[23:8]), .busy(busy),
        .req(req), .ready(ready), .wr(wr), .addr(addr), .wdata(wdata), .wmask(wmask),
        .rdata(rdata), .rvalid(rvalid), .slow(slow), .timeout(timeout),
        .errors(errors), .slow_cnt(slow_cnt), .timeouts(timeouts), .clocks(clocks),
        .lat_min(lat_min), .lat_max(lat_max), .bad_addr(bad_addr), .bad_bits(bad_bits));

    // LEDs, lit at 0: heartbeat of the memory clock, controller ready, test running, last test failed
    logic [25:0] beat = '0;
    always_ff @(posedge clk) beat <= beat + 1'b1;
    assign led = ~{2'b00, failed, waiting, ready, beat[25]};
endmodule
