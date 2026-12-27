`timescale 1ns / 1ps
// tb_uart_echo - selects every bit rate in turn, sends a continuous stream of bytes with the PC clock 0.5 % fast or
// slow and with short spikes on the line, and checks the echo. Also checks the answer to a wrong selection byte and the
// return to 115200 after a pause.
module tb_uart_echo;
    localparam int N = 200;
    logic clk = 0;
    always #18.5185 clk = ~clk;

    logic       to_fpga = 1;
    logic       spike = 0;                       // inverts the line for less than a clock, wherever it comes
    always begin #($urandom_range(400, 90)); spike = 1; #30; spike = 0; end
    wire        from_fpga;
    wire  [5:0] led;
    top_uart_echo #(.IDLE_CLKS(20000)) dut (.clk(clk), .uart_rx(to_fpga ^ spike), .uart_tx(from_fpga), .led(led));

    real rates [7] = '{115200.0, 460800.0, 921600.0, 1.0e6, 1.5e6, 2.0e6, 3.0e6};
    real tx_bit = 8680.6, rx_bit = 8680.6;       // bit lengths used by the PC model, ns
    logic [7:0] got [0:1023];                    // the echo, got_n bytes
    int  got_n = 0;
    int  bad = 0;

    task send(input logic [7:0] b);
        to_fpga = 0; #(tx_bit);
        for (int i = 0; i < 8; i++) begin to_fpga = b[i]; #(tx_bit); end
        to_fpga = 1; #(tx_bit);
    endtask

    initial begin                                // PC receiver
        logic [7:0] b;
        forever begin
            @(negedge from_fpga);
            #(rx_bit * 0.5);
            for (int i = 0; i < 8; i++) begin #(rx_bit); b[i] = from_fpga; end
            #(rx_bit);
            if (!from_fpga) begin $display("FAIL: no stop bit from the FPGA"); bad++; end
            got[got_n & 1023] = b;
            got_n++;
        end
    end

    initial begin
        #5000;
        send(8'h55); #100000;
        if (got_n != 1 || got[0] != 8'h15) begin $display("FAIL: no NAK"); bad++; end
        for (int r = 0; r < 7; r++) for (int skew = -1; skew <= 1; skew += 2) begin
            got_n = 0;
            tx_bit = 1.0e9 / 115200.0; rx_bit = tx_bit;
            send(8'(8'hC0 + r)); #100000;
            if (got_n != 1 || got[0] != 8'(8'hC0 + r)) begin $display("FAIL: rate %0d not accepted", r); bad++; end
            got_n = 0;
            tx_bit = 1.0e9 / rates[r] * (1.0 + 0.005 * skew); rx_bit = tx_bit;
            for (int i = 0; i < N; i++) send(8'(i * 7 + r));
            #(tx_bit * 40);
            if (got_n != N) begin $display("FAIL: rate %0d: %0d of %0d bytes", r, got_n, N); bad++; end
            else for (int i = 0; i < N; i++) if (got[i] != 8'(i * 7 + r)) begin
                $display("FAIL: rate %0d byte %0d: %02x", r, i, got[i]); bad++; break;
            end
            if (led[3:2] != 2'b11) begin $display("FAIL: rate %0d: error LED", r); bad++; end
            #1000000;                            // longer than IDLE_CLKS: back to 115200
        end
        if (bad == 0) $display("PASS: echo intact at all rates");
        $finish;
    end
endmodule
