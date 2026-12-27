`timescale 1ns / 1ps
// top_uart_echo - diagnostic: sends back every byte received from the PC, to find the highest bit rate at which the
// on-board USB-UART bridge (BL702) works without errors. PC side: tools/uart_test.py.
//
// Selecting the bit rate:
//   1. The design starts at 115200 baud and waits for one byte, C0 + index in the table below (C7 = C6).
//   2. It answers with the same byte, still at 115200, and switches to the selected rate.
//   3. From then on it echoes everything. After IDLE_CLKS clocks without traffic it returns to step 1.
//   Any other byte in step 1 is answered with 15 (NAK).
//
// LEDs (lit when the pin is 0): led[0] heartbeat, led[1] echo mode, led[2] framing error, led[3] FIFO overflow.
// The errors are cleared when a new rate is selected.
module top_uart_echo #(
    parameter int IDLE_CLKS = 27_000_000     // 1 s
) (
    input  logic       clk,                  // 27 MHz oscillator
    input  logic       uart_rx,
    output logic       uart_tx,
    output logic [5:0] led
);
    // baud * 2**24 / 27_000_000, rounded
    function automatic logic [23:0] rate(input logic [2:0] index);
        case (index)
            3'd0:    return 24'd71583;       // 115200
            3'd1:    return 24'd286331;      // 460800
            3'd2:    return 24'd572662;      // 921600
            3'd3:    return 24'd621378;      // 1000000
            3'd4:    return 24'd932068;      // 1500000
            3'd5:    return 24'd1242757;     // 2000000
            default: return 24'd1864135;     // 3000000
        endcase
    endfunction

    localparam int AW = 11;                  // 2048-byte FIFO, one Block RAM

    logic [23:0] inc = 24'd71583;
    logic [7:0]  rx_data;
    logic        rx_valid, rx_ferr, tx_ready;
    logic [7:0]  tx_data;
    logic        tx_start;

    uart_rx u_rx (.clk(clk), .inc(inc), .rx(uart_rx), .data(rx_data), .valid(rx_valid), .frame_err(rx_ferr));
    uart_tx u_tx (.clk(clk), .inc(inc), .data(tx_data), .start(tx_start), .ready(tx_ready), .tx(uart_tx));

    typedef enum logic [1:0] {S_CMD, S_REPLY, S_ECHO} state_t;
    state_t     state    = S_CMD;
    logic       accepted = 1'b0;
    logic [2:0] sel      = '0;

    logic [7:0] reply    = '0;
    logic       reply_v  = 1'b0;             // the reply waits for the transmitter

    // ---- FIFO ----
    logic [7:0]  mem [0:(1<<AW)-1];
    logic [7:0]  rd_data = '0;
    logic [AW:0] wp = '0, rp = '0;           // one extra bit tells full from empty
    wire         empty = (wp == rp);
    wire         full  = (wp == {~rp[AW], rp[AW-1:0]});
    wire         push  = rx_valid && (state == S_ECHO) && !full;
    always_ff @(posedge clk) begin
        if (push) mem[wp[AW-1:0]] <= rx_data;
        rd_data <= mem[rp[AW-1:0]];
    end

    logic        fetched  = 1'b0;            // rd_data holds the oldest byte
    assign tx_data  = reply_v ? reply : rd_data;
    assign tx_start = reply_v || (state == S_ECHO && fetched);

    logic        err_frame = 1'b0, err_full = 1'b0;
    logic [25:0] idle = '0;
    wire         quiet = !rx_valid && !rx_ferr;  // any received byte, good or bad, restarts the idle timer

    always_ff @(posedge clk) begin
        case (state)
            S_CMD: if (rx_valid) begin
                accepted <= (rx_data[7:3] == 5'b11000);
                sel      <= rx_data[2:0];
                reply    <= (rx_data[7:3] == 5'b11000) ? rx_data : 8'h15;
                reply_v  <= 1'b1;
                state    <= S_REPLY;
            end
            S_REPLY: if (reply_v) begin
                if (tx_ready) reply_v <= 1'b0;
            end else if (tx_ready) begin             // the reply has left completely
                if (accepted) begin
                    inc       <= rate(sel);
                    err_frame <= 1'b0;
                    err_full  <= 1'b0;
                    idle      <= '0;
                    state     <= S_ECHO;
                end else state <= S_CMD;
            end
            S_ECHO: begin
                if (push) wp <= wp + 1'b1;
                if (rx_valid && full) err_full  <= 1'b1;
                if (rx_ferr)          err_frame <= 1'b1;

                fetched <= !empty;                   // the memory read takes one clock
                if (fetched && tx_ready) begin
                    rp      <= rp + 1'b1;
                    fetched <= 1'b0;
                end

                if (!quiet || !empty || !tx_ready) idle <= '0;
                else if (idle == 26'(IDLE_CLKS)) begin
                    inc   <= rate(3'd0);
                    state <= S_CMD;
                end else idle <= idle + 1'b1;
            end
            default: state <= S_CMD;
        endcase
    end

    logic [24:0] beat = '0;
    always_ff @(posedge clk) beat <= beat + 1'b1;
    assign led = ~{2'b00, err_full, err_frame, state == S_ECHO, beat[24]};
endmodule
