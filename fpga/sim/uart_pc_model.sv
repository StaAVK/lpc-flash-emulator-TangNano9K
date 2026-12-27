`timescale 1ns / 1ps
// uart_pc_model - the PC side of the UART for the testbenches: sends the bytes given to send(), collects the answers
// in rx[0] .. rx[rx_n-1].
//
// Plain arrays with counters, because Icarus Verilog 13 crashes when a dynamic array is passed to an automatic task.
module uart_pc_model #(
    parameter real BAUD = 3.0e6
) (
    output logic to_fpga,
    input  logic from_fpga
);
    localparam real BIT = 1.0e9 / BAUD;
    logic [7:0] tx [0:65535], rx [0:65535];
    int tx_put = 0, tx_sent = 0;             // bytes given to send(), bytes that have left; tx is a ring
    int rx_n   = 0;
    int errors = 0;

    initial begin
        logic [7:0] b;
        to_fpga = 1;
        forever begin
            wait (tx_sent != tx_put);
            b = tx[tx_sent & 65535];
            tx_sent = tx_sent + 1;
            to_fpga = 0; #(BIT);
            for (int i = 0; i < 8; i++) begin to_fpga = b[i]; #(BIT); end
            to_fpga = 1; #(BIT * 1.01);                       // the PC clock is never exactly right
        end
    end
    initial begin
        logic [7:0] b;
        forever begin
            @(negedge from_fpga);
            #(BIT * 0.5);
            for (int i = 0; i < 8; i++) begin #(BIT); b[i] = from_fpga; end
            #(BIT) if (from_fpga !== 1'b1) begin errors++; $display("FAIL: UART stop bit at %0t", $realtime); end
            rx[rx_n & 65535] = b;
            rx_n = rx_n + 1;
        end
    end

    task automatic fail(input string msg);
        errors++;
        if (errors <= 20) $display("FAIL: PC at %0t: %s", $realtime, msg);
    endtask
    task automatic send(input logic [7:0] b);
        tx[tx_put & 65535] = b;
        tx_put = tx_put + 1;
    endtask
    task automatic header(input logic [7:0] c, input logic [23:0] a, input logic [15:0] n);
        send(c); send(a[23:16]); send(a[15:8]); send(a[7:0]); send(n[15:8]); send(n[7:0]);
    endtask
    // Wait for n answer bytes; the time limit starts anew with every byte
    task automatic answer(input int n, input string what);
        automatic int have = -1, t = 0;
        while (rx_n < n && t < 4000) begin
            #100 t++;
            if (rx_n != have || tx_sent != tx_put) begin have = rx_n; t = 0; end
        end
        if (rx_n != n) fail($sformatf("%s: %0d answer bytes, expected %0d", what, rx_n, n));
    endtask
    // Send the last nc bytes of c and check that the answer is the last nr bytes of r
    task automatic simple(input logic [63:0] c, input int nc, input logic [63:0] r, input int nr, input string what);
        logic [7:0] e;
        rx_n = 0;
        for (int i = nc - 1; i >= 0; i--) send(c[8*i +: 8]);
        answer(nr, what);
        for (int i = 0; i < nr && i < rx_n; i++) begin
            e = r[8*(nr-1-i) +: 8];
            if (rx[i] !== e) fail($sformatf("%s: byte %0d is %h, expected %h", what, i, rx[i], e));
        end
    endtask
    task automatic get_status();                              // command G: the 6 bytes are in rx
        rx_n = 0; send("G"); answer(6, "G");
    endtask
endmodule
