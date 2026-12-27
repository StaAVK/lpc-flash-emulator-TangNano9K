`timescale 1ns / 1ps
// psram_ctrl - low-latency controller for one die (4 MB) of the HyperRAM inside the GW1NR-9.
//
// A write transfers one 16-bit word. A read transfers one word, or with burst = 1 the whole 16-byte line that contains
// the address: the addressed word comes first, then the following ones, wrapping around at the end of the line.
//
// User side: a request is taken on a clock with req = ready = 1. For a read, rvalid pulses once for every word.
// For another clock domain that cannot wait for rvalid: `soon` pulses 4 clocks before the first rvalid of a read, and
// `first` keeps the first word of the last burst.
//
// A transaction, in clocks n (n = 0 is the clock after the request was taken). The pins lag by 3 clocks:
//   n = 0..2      command/address, 6 bytes; the memory shows on RWDS whether it needs time for a refresh
//   n = 2+L       data, L = initial latency (LATENCY)
//   n = 2+2L      data, if the memory asked for a refresh ("slow" access)
//
//   Read:  the word is found by the RWDS strobe that the memory sends with it, so the refresh case needs no decision.
//          Without a refresh rvalid comes 9+L clocks after the request (12 clocks for L = 3).
//   Write: RWDS has not been seen yet when the word is due at n = 2+L, so the word is sent anyway. If the memory asked
//          for a refresh it ignores that word and gets it again at n = 2+2L; if not, the later clocks are masked.
//
// rd_half selects the capture edge: 0 = the first byte is captured by the rising edge of clk, 1 = by the falling one.
// Which one is in the middle of the data depends on the clock frequency and the phase of clk_ck.
module psram_ctrl #(
    parameter int CLK_HZ        = 81_000_000,
    parameter int LATENCY       = 3,         // 3 up to 83 MHz, 4 up to 100 MHz, 5 up to 133 MHz
    parameter int INIT_US       = 160        // the memory needs 150 us after reset
) (
    input  logic        clk,
    input  logic        clk_ck,              // clk shifted by 90 degrees
    input  logic        rst,                 // synchronous
    input  logic        rd_half,

    input  logic        req,
    output logic        ready,
    input  logic        wr,
    input  logic        burst,               // reads only: 1 = 8 words
    input  logic [20:0] addr,                // word address
    input  logic [15:0] wdata,
    input  logic [1:0]  wmask,               // 1 = keep the old byte; bit 1 belongs to wdata[15:8]
    output logic [15:0] rdata,
    output logic        rvalid,
    output logic        slow,                // with rvalid: the memory added a refresh to this access
    output logic        timeout,             // with rvalid: no strobe came, rdata is meaningless, the read is over
    output logic        soon,
    output logic [15:0] first,

    output wire         psram_ck,
    output wire         psram_ck_n,
    output wire         psram_cs_n,
    output wire         psram_reset_n,
    inout  wire         psram_rwds,
    inout  wire  [7:0]  psram_dq
);
    localparam int INIT_CLKS  = CLK_HZ / 1_000_000 * INIT_US;
    localparam int RESET_CLKS = CLK_HZ / 1_000_000;           // RESET# low for 1 us (200 ns are enough)
    localparam logic [3:0] LAT_CODE = (LATENCY == 3) ? 4'b1110 : (LATENCY == 4) ? 4'b1111 :
                                      (LATENCY == 5) ? 4'b0000 : 4'b0001;
    // Configuration register 0: normal power, default drive strength, latency, variable, 16-byte wrapped bursts
    localparam logic [15:0] CR0      = {8'h8F, LAT_CODE, 1'b0, 3'b110};
    localparam logic [47:0] CA_CR0   = 48'h6000_0100_0000;
    localparam int N_DATA1  = 2 + LATENCY;
    localparam int N_DATA2  = 2 + 2 * LATENCY;
    localparam int N_STROBE = 6 + LATENCY;                    // from here on a high RWDS means data
    localparam int N_RWDS   = 6;                              // RWDS as it was in the address phase is visible here
    localparam int N_SOON1  = 4 + LATENCY;                    // 4 clocks before rvalid
    localparam int N_SOON2  = 4 + 2 * LATENCY;
    localparam int N_GIVEUP = 30;

    typedef enum logic [2:0] {S_RESET, S_CONFIG, S_IDLE, S_WRITE, S_READ, S_END} state_t;
    state_t             state   = S_RESET;
    logic               idle    = 1'b0;                       // the same as state == S_IDLE, a register for speed
    logic [N_GIVEUP:0]  n       = '0;                         // one-hot: n[k] = 1 in clock k of a transaction
    logic               strobes = 1'b0;                       // n >= N_STROBE
    logic [15:0]        init    = '0;
    logic               init_ok = 1'b0;
    logic               rst_n_q = 1'b0;

    // To the pins
    logic [63:0] sr    = '0;                                  // the next bytes to send, first byte on top
    logic        dq_z  = 1'b1, rwds_z = 1'b1, ck_en = 1'b0, cs_n = 1'b1;
    logic [1:0]  mask  = 2'b11;

    // From the pins: DQ and the strobe RWDS, in the first (a) and the second half (b) of a clock
    logic [7:0]  in_a, in_b, in_b_q = '0;
    logic        st_a, st_b, st_b_q = 1'b0;

    logic [15:0] wdata_q = '0;
    logic [1:0]  wmask_q = '0;
    logic        ext     = 1'b0;                              // the memory asked for a refresh
    logic [15:0] rdata_q = '0;
    logic        rvalid_q = 1'b0, timeout_q = 1'b0;
    logic [2:0]  left     = '0;                               // words of the burst still to come after the next one
    logic        final_w  = 1'b1;                             // the next word ends the read (a register for speed)
    logic        first_due = 1'b0;                            // the next word is the first of a burst
    logic [15:0] first_q  = '0;

    assign ready         = idle;
    assign rdata         = rdata_q;
    assign rvalid        = rvalid_q;
    assign slow          = ext;
    assign timeout       = timeout_q;
    assign first         = first_q;
    assign soon          = (state == S_READ) && (ext ? n[N_SOON2] : n[N_SOON1]);
    assign psram_reset_n = rst_n_q;

    wire open = (idle && req) || init_ok;                     // the next clock is n = 0

    wire        hit  = rd_half ? (st_b_q && !st_a) : (st_a && !st_b);
    wire [15:0] word = rd_half ? {in_b_q, in_a}    : {in_a, in_b};

    // The last clock of a write without a refresh: RWDS is known and the word has been sent
    localparam int N_WEND = (N_DATA1 > N_RWDS) ? N_DATA1 : N_RWDS + 1;
    wire last_cfg = (state == S_CONFIG) && n[3];
    wire last_wr  = (state == S_WRITE) && (n[N_DATA2] || (n[N_WEND] && !ext));
    wire got      = (state == S_READ) && strobes && hit;
    wire give_up  = (state == S_READ) && n[N_GIVEUP];
    wire last_rd  = (got && final_w) || give_up;
    wire last     = last_cfg || last_wr || last_rd;

    always_ff @(posedge clk) begin
        n        <= open ? {{N_GIVEUP{1'b0}}, 1'b1} : {n[N_GIVEUP-1:0], 1'b0};
        if (open)                  strobes <= 1'b0;
        else if (n[N_STROBE - 1])  strobes <= 1'b1;
        in_b_q   <= in_b;
        st_b_q   <= st_b;
        rvalid_q  <= got || give_up;
        rdata_q   <= word;
        timeout_q <= give_up && !got;
        if (got) begin
            first_due <= 1'b0;
            if (first_due) first_q <= word;
            left    <= left - 3'd1;
            final_w <= (left == 3'd1) || final_w;
        end
        if (n[N_RWDS]) ext <= st_a;

        // Bytes to send: the command while idle, the data word when it is due, otherwise the next two bytes
        if (state == S_RESET) sr <= {CA_CR0, CR0};
        else if (idle)        sr <= {!wr, 1'b0, !burst, 11'd0, addr[20:3], 13'd0, addr[2:0], 16'h0000};
        else if (state == S_WRITE && (n[N_DATA1-1] || n[N_DATA2-1])) sr <= {wdata_q, 48'd0};
        else                  sr <= {sr[47:0], 16'h0000};
        if (idle) begin
            wdata_q <= wdata;
            wmask_q <= wmask;
            left      <= 3'd7;
            final_w   <= !burst;
            first_due <= burst;
        end

        // RWDS during a write: low, then the byte mask with the word, then 1 = ignore. If the memory asked for a
        // refresh, low and the mask come a second time.
        if (n[N_DATA1-1] || n[N_DATA2-1])  mask <= wmask_q;
        else if (n[3])                     mask <= 2'b00;
        else if (n[N_RWDS])                mask <= {2{!st_a}};
        else                               mask <= 2'b11;

        if (open)                                     dq_z <= 1'b0;
        else if (last)                                dq_z <= 1'b1;
        else if (state == S_WRITE && n[N_DATA1-1])    dq_z <= 1'b0;
        else if (state != S_CONFIG && n[2])           dq_z <= 1'b1;

        if (last)                            rwds_z <= 1'b1;
        else if (state == S_WRITE && n[3])   rwds_z <= 1'b0;  // the memory has released RWDS

        if (open)      ck_en <= 1'b1;
        else if (last) ck_en <= 1'b0;
        if (open)                cs_n <= 1'b0;
        else if (state == S_END) cs_n <= 1'b1;                // one clock after CK has stopped

        case (state)
            S_RESET: begin
                init    <= init + 16'd1;
                init_ok <= (init == 16'(INIT_CLKS));
                if (init == 16'(RESET_CLKS)) rst_n_q <= 1'b1;
                if (init_ok) begin
                    init_ok <= 1'b0;
                    state   <= S_CONFIG;
                end
            end
            S_IDLE: if (req) begin
                idle  <= 1'b0;
                state <= state_t'(wr ? S_WRITE : S_READ);
            end
            S_END: if (cs_n) begin
                idle  <= 1'b1;
                state <= S_IDLE;
            end
            default: if (last) state <= S_END;                // S_CONFIG, S_WRITE, S_READ
        endcase

        if (rst) begin
            state    <= S_RESET;
            idle     <= 1'b0;
            n        <= '0;
            init     <= '0;
            init_ok  <= 1'b0;
            rst_n_q  <= 1'b0;
            ck_en    <= 1'b0;
            cs_n     <= 1'b1;
            dq_z     <= 1'b1;
            rwds_z   <= 1'b1;
            rvalid_q <= 1'b0;
        end
    end

    psram_phy u_phy (
        .clk(clk), .clk_ck(clk_ck), .ck_en(ck_en),
        .cs_n_a(cs_n), .cs_n_b(cs_n && !open),                // CS# falls half a clock before the first byte
        .dq_a(sr[63:56]), .dq_b(sr[55:48]), .dq_z(dq_z),
        .rwds_a(mask[1]), .rwds_b(mask[0]), .rwds_z(rwds_z),
        .dq_in_a(in_a), .dq_in_b(in_b), .rwds_in_a(st_a), .rwds_in_b(st_b),
        .psram_ck(psram_ck), .psram_ck_n(psram_ck_n), .psram_cs_n(psram_cs_n),
        .psram_rwds(psram_rwds), .psram_dq(psram_dq));
endmodule
