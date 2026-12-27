`timescale 1ns / 1ps
// top_lpc_selftest - diagnostic: the complete emulator together with a motherboard inside the same FPGA, connected by
// an internal LPC bus. It uses the real PSRAM, but not the pins of the LPC bus, lclk_filter and LRESET#.
// PC side: tools/lpc_selftest.py.
//
// The internal motherboard has its own 33 MHz clock. When bit 7 of the mode register is set it
//   1. reads the whole image in ascending order,
//   2. reads the whole image in a pseudo-random order (all the bytes except the first one),
//   3. erases the sector at 0x20000 and programs its first 256 bytes, byte i = 7 * i + 3, as a flash program does,
//   4. reports as 19 POST codes, which the PC finds in the emulator's log:
//      number of bad cycles (255 = more), largest number of SYNC clocks, 1 = the two sides drove the bus together,
//      and for each of the two reading orders two 32-bit sums, high byte first: for every byte A += byte, B += A.
module top_lpc_selftest #(
    parameter int BAUD       = 3_000_000,
    parameter int SIZE_LOG2  = 19,           // read less in simulation
    parameter int T_PROG_US  = 14,
    parameter int T_ERASE_US = 18_000
) (
    input  logic        clk,                 // 27 MHz oscillator
    input  logic        uart_rx,
    output logic        uart_tx,
    output logic [5:0]  led,
    output wire  [1:0]  O_psram_ck,
    output wire  [1:0]  O_psram_ck_n,
    output wire  [1:0]  O_psram_cs_n,
    output wire  [1:0]  O_psram_reset_n,
    inout  wire  [1:0]  IO_psram_rwds,
    inout  wire  [15:0] IO_psram_dq
);
    wire        clk_mem, clk_ck, locked, lclk, lad_z, lframe_n, m_oe;
    wire  [3:0] lad_out, m_lad;
    wire  [5:0] led_on;
    wire  [7:0] mode;
    assign led = ~led_on;

    mem_pll #(.MUL(3), .DIV(1), .ODIV(8)) u_pll (
        .clk27(clk), .phase(4'd4), .clk(clk_mem), .clk_ck(clk_ck), .locked(locked));
    mem_pll #(.MUL(11), .DIV(9), .ODIV(16)) u_pll_lpc (
        .clk27(clk), .phase(4'd0), .clk(lclk), .clk_ck(), .locked());

    wire [3:0] lad = m_oe ? m_lad : !lad_z ? lad_out : 4'hF;

    lpc_emu #(.BAUD(BAUD), .T_PROG_US(T_PROG_US), .T_ERASE_US(T_ERASE_US)) u_emu (
        .clk(clk_mem), .clk_ck(clk_ck), .clk_ok(locked), .uart_rx(uart_rx), .uart_tx(uart_tx),
        .lclk(lclk), .lreset_n(1'b1), .lframe_n(lframe_n), .lad_in(lad), .lad_out(lad_out), .lad_z(lad_z), .mode(mode), .led(led_on),
        .O_psram_ck(O_psram_ck), .O_psram_ck_n(O_psram_ck_n), .O_psram_cs_n(O_psram_cs_n),
        .O_psram_reset_n(O_psram_reset_n), .IO_psram_rwds(IO_psram_rwds), .IO_psram_dq(IO_psram_dq));

    // ======================= the motherboard =======================
    logic        start = 1'b0, busy, done, bad;
    logic [1:0]  kind  = '0;
    logic [31:0] addr  = '0;
    logic [7:0]  wdata = '0, rdata;
    logic [3:0]  syncs;
    lpc_master u_host (
        .lclk(lclk), .start(start), .kind(kind), .addr(addr), .wdata(wdata), .busy(busy), .done(done),
        .rdata(rdata), .syncs(syncs), .bad(bad),
        .lframe_n(lframe_n), .lad_out(m_lad), .lad_oe(m_oe), .lad_in(lad));

    typedef enum logic [2:0] {T_IDLE, T_READ, T_FLASH, T_POLL, T_REPORT} test_t;
    test_t       t = T_IDLE;
    logic        go1 = 1'b0, go2 = 1'b0, go3 = 1'b0;
    logic        random = 1'b0;
    logic [18:0] lfsr  = 19'd1;              // x^19 + x^18 + x^17 + x^14 + 1, maximal length
    logic [19:0] count = '0;
    logic [31:0] a [0:1], b [0:1];           // the sums
    logic        add_b = 1'b0;
    logic [7:0]  n_bad = '0;
    logic [3:0]  s_max = '0;
    logic        fight = 1'b0;
    logic [2:0]  step  = '0;                 // command cycle of a flash operation
    logic        prog  = 1'b0;               // programming (0 = erasing)
    logic [7:0]  i     = '0;
    logic [7:0]  last  = '0;                 // the previous status read
    logic        first = 1'b0;
    logic [151:0] rep  = '0;

    localparam logic [31:0] BASE = 32'hFFF8_0000, SECTOR = 32'hFFFA_0000;
    wire [18:0] mask = 19'((20'd1 << SIZE_LOG2) - 20'd1);

    task automatic cyc(input logic [1:0] kd, input logic [31:0] ad, input logic [7:0] dt);
        kind <= kd; addr <= ad; wdata <= dt; start <= 1'b1;
    endtask

    always_ff @(posedge lclk) begin
        go1   <= mode[7];
        go2   <= go1;
        go3   <= go2;
        start <= 1'b0;
        add_b <= 1'b0;
        if (m_oe && !lad_z) fight <= 1'b1;
        if (add_b) b[random] <= b[random] + a[random];
        if (done && t != T_REPORT) begin
            if (bad && n_bad != '1) n_bad <= n_bad + 8'd1;
            if (syncs > s_max)      s_max <= syncs;
        end

        // The next cycle starts when the previous one is over and its byte has been added to both sums
        if (t != T_IDLE && !busy && !start && !done && !add_b) case (t)
            T_READ:
                if (count[SIZE_LOG2]) begin
                    count  <= '0;
                    random <= 1'b1;
                    if (random) begin t <= T_FLASH; step <= '0; prog <= 1'b0; i <= '0; end
                end else begin
                    cyc(2'd0, BASE | 32'((random ? lfsr : count[18:0]) & mask), 8'h00);
                    count <= count + 20'd1;
                    if (random) lfsr <= {lfsr[17:0], lfsr[18] ^ lfsr[17] ^ lfsr[16] ^ lfsr[13]};
                end
            T_FLASH: begin
                step <= step + 3'd1;
                case (step)
                    3'd0: cyc(2'd1, 32'hFFFF_5555, 8'hAA);
                    3'd1: cyc(2'd1, 32'hFFFF_2AAA, 8'h55);
                    3'd2: cyc(2'd1, 32'hFFFF_5555, prog ? 8'hA0 : 8'h80);
                    3'd3: if (prog) begin
                              cyc(2'd1, SECTOR | 32'(i), 8'(i * 8'd7 + 8'd3));
                              t <= T_POLL; first <= 1'b1;
                          end else cyc(2'd1, 32'hFFFF_5555, 8'hAA);
                    3'd4: cyc(2'd1, 32'hFFFF_2AAA, 8'h55);
                    default: begin cyc(2'd1, SECTOR, 8'h30); t <= T_POLL; first <= 1'b1; end
                endcase
            end
            T_POLL: cyc(2'd0, SECTOR | 32'(i), 8'h00);
            T_REPORT:
                if (count[4:0] == 5'd19) t <= T_IDLE;
                else begin
                    cyc(2'd2, 32'h0000_0080, rep[151:144]);
                    rep   <= rep << 8;
                    count <= count + 20'd1;
                end
            default: ;
        endcase

        if (done && t == T_READ) begin
            a[random] <= a[random] + 32'(rdata);
            add_b     <= 1'b1;
        end
        // Toggle Bit: the operation is over when two reads in a row give the same DQ6
        if (done && t == T_POLL && kind == 2'd0) begin
            last  <= rdata;
            first <= 1'b0;
            if (!first && rdata[6] == last[6]) begin
                step <= '0;
                prog <= 1'b1;
                if (prog) i <= i + 8'd1;
                if (prog && i == 8'hFF) begin
                    t     <= T_REPORT;
                    count <= '0;
                    rep   <= {n_bad, 4'd0, s_max, 7'd0, fight, a[0], b[0], a[1], b[1]};
                end else t <= T_FLASH;
            end
        end
        if (go2 && !go3 && t == T_IDLE) begin
            t <= T_READ;
            random <= 1'b0; count <= '0; lfsr <= 19'd1;
            a[0] <= '0; a[1] <= '0; b[0] <= '0; b[1] <= '0;
            n_bad <= '0; s_max <= '0; fight <= 1'b0;
        end
    end
endmodule
