`timescale 1ns / 1ps
// mem_bist - memory test engine: fills the memory with a pattern, reads it back in random or sequential order, counts
// the errors and measures the latency of every read.
//
// Operations:
//   0  write the pattern
//   1  rewrite one byte of every word using the byte mask; the masked byte is sent inverted, so that a mask that
//      does not work shows up as an error
//   2  read and check the result of operation 0
//   3  read and check the result of operations 0 + 1
// With burst = 1 every read is a burst of 8 words starting at the test address, and all the words are checked.
module mem_bist (
    input  logic        clk,
    input  logic        start,               // one-clock pulse; the settings below must be stable until done
    input  logic [1:0]  op,
    input  logic [4:0]  size_log2,           // number of accesses = 2**size_log2, 21 = the whole die
    input  logic        burst,               // reads only
    input  logic        sequential,          // 0 = pseudo-random address order (reads only)
    input  logic [7:0]  gap,                 // idle clocks between accesses
    input  logic [15:0] seed,
    output logic        busy,

    output logic        req,
    input  logic        ready,
    output logic        wr,
    output logic [20:0] addr,
    output logic [15:0] wdata,
    output logic [1:0]  wmask,
    input  logic [15:0] rdata,
    input  logic        rvalid,
    input  logic        slow,
    input  logic        timeout,

    output logic [31:0] errors,
    output logic [31:0] slow_cnt,
    output logic [31:0] timeouts,
    output logic [31:0] clocks,              // duration of the operation
    output logic [7:0]  lat_min,             // clocks from the request to rvalid
    output logic [7:0]  lat_max,
    output logic [20:0] bad_addr,            // the first error
    output logic [15:0] bad_bits
);
    typedef enum logic [2:0] {S_IDLE, S_ADDR, S_HASH, S_REQ, S_WAIT, S_CHECK, S_GAP} state_t;
    state_t      state = S_IDLE;
    logic [21:0] left  = '0;
    logic [20:0] seq   = '0, lfsr = 21'd1, a = '0, limit = '0;
    logic [15:0] h_old = '0, h_new = '0;
    logic [20:0] m1    = '0, m2 = '0;
    logic        lane  = 1'b0;               // the byte rewritten by operation 1
    logic [15:0] words [0:7];                // what was read
    logic [2:0]  have  = '0;                 // number of the word that comes next
    logic [2:0]  k     = '0;                 // number of the word being checked
    logic        got_slow = 1'b0, got_timeout = 1'b0, clean = 1'b0;
    logic [7:0]  lat   = '0, gap_cnt = '0;
    logic [2:0]  step  = '0;
    logic        clear = 1'b0;               // a register of its own, start would have to reach too many counters

    logic [31:0] errors_q = '0, slow_q = '0, timeouts_q = '0, clocks_q = '0;
    logic [7:0]  min_q = '0, max_q = '0;
    logic [20:0] bad_addr_q = '0;
    logic [15:0] bad_bits_q = '0;
    assign errors   = errors_q;
    assign slow_cnt = slow_q;
    assign timeouts = timeouts_q;
    assign clocks   = clocks_q;
    assign lat_min  = min_q;
    assign lat_max  = max_q;
    assign bad_addr = bad_addr_q;
    assign bad_bits = bad_bits_q;

    assign busy  = (state != S_IDLE);
    assign req   = (state == S_REQ);
    assign wr    = !op[1];
    assign addr  = a;
    assign wmask = (op == 2'd1) ? {!lane, lane} : 2'b00;
    // Operation 1: the new byte in the open lane, the inverted old byte in the masked lane
    assign wdata = (op == 2'd0) ? h_old :
                   lane ? {h_new[15:8], ~h_old[7:0]} : {~h_old[15:8], h_new[7:0]};
    wire [15:0] expected = (op == 2'd2) ? h_old :
                           lane ? {h_new[15:8], h_old[7:0]} : {h_old[15:8], h_new[7:0]};
    logic [15:0] diff = '0;
    logic        bad  = 1'b0;

    always_ff @(posedge clk) begin
        clear <= start && !busy;
        if (busy) clocks_q <= clocks_q + 32'd1;
        case (state)
            S_IDLE: if (start) begin
                left       <= 22'd1 << size_log2;
                limit      <= 21'((22'd1 << size_log2) - 22'd1);
                seq        <= '0;
                state      <= S_ADDR;
            end
            S_ADDR: begin                                     // writes must cover every address: always sequential
                a     <= ((sequential || wr) ? seq : lfsr) & limit;
                seq   <= seq + 21'd1;
                lfsr  <= {lfsr[19:0], lfsr[20] ^ lfsr[18]};   // x^21 + x^19 + 1, maximal length
                step  <= '0;
                k     <= '0;
                have  <= '0;
                state <= S_HASH;
            end
            S_HASH: begin                                     // the pattern is a hash of the address, one step a clock
                step <= step + 3'd1;
                case (step)
                    3'd0: m1 <= a  ^ {a[13:0], 7'd0};
                    3'd1: m2 <= m1 ^ {9'd0, m1[20:9]};
                    3'd2: m1 <= m2 ^ {m2[12:0], 8'd0};
                    3'd3: begin
                        h_old <= m1[15:0] ^ {11'd0, m1[20:16]} ^ seed;
                        h_new <= {m1[3:0], m1[15:4]} ^ ~seed;
                        lane  <= ^m1[4:0];
                    end
                    default: begin
                        step  <= '0;
                        state <= state_t'((k == 3'd0) ? S_REQ : S_CHECK);
                    end
                endcase
            end
            S_REQ: if (ready) begin
                lat   <= 8'd1;
                state <= state_t'(wr ? S_GAP : S_WAIT);
            end
            S_WAIT: begin
                if (!rvalid && have == 3'd0 && lat != 8'hFF) lat <= lat + 8'd1;
                if (rvalid) begin
                    words[have] <= rdata;
                    have        <= have + 3'd1;
                    got_slow    <= slow;
                    got_timeout <= timeout;
                    if (!burst || have == 3'd7 || timeout) state <= S_CHECK;
                end
            end
            S_CHECK: begin
                step <= step + 3'd1;
                diff <= words[k] ^ expected;
                bad  <= (diff != 16'd0);
                if (step == 3'd0 && k == 3'd0) begin
                    if (got_slow)    slow_q     <= slow_q + 32'd1;
                    if (got_timeout) timeouts_q <= timeouts_q + 32'd1;
                    if (lat < min_q) min_q      <= lat;
                    if (lat > max_q) max_q      <= lat;
                end
                if (step == 3'd2) begin
                    if (bad) begin
                        errors_q <= errors_q + 32'd1;
                        clean    <= 1'b0;
                        if (clean) begin
                            bad_addr_q <= a;
                            bad_bits_q <= diff;
                        end
                    end
                    if (burst && k != 3'd7) begin             // the next word of the burst
                        k      <= k + 3'd1;
                        a[2:0] <= a[2:0] + 3'd1;
                        step   <= '0;
                        state  <= S_HASH;
                    end else state <= S_GAP;
                end
            end
            S_GAP: begin
                gap_cnt <= gap_cnt + 8'd1;
                if (gap_cnt == gap) begin
                    gap_cnt <= '0;
                    left    <= left - 22'd1;
                    state   <= state_t'((left == 22'd1) ? S_IDLE : S_ADDR);
                end
            end
            default: state <= S_IDLE;
        endcase
        if (clear) begin
            errors_q   <= '0;
            slow_q     <= '0;
            timeouts_q <= '0;
            clocks_q   <= '0;
            min_q      <= '1;
            max_q      <= '0;
            bad_addr_q <= '0;
            bad_bits_q <= '0;
            clean      <= 1'b1;
        end
    end
endmodule
