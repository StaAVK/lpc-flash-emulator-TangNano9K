`timescale 1ns / 1ps
// flash_engine - executes the flash program/erase operations that lpc_target recognised on the LPC bus.
//
// Two clock domains:
//   LCLK side : takes the operation (one-clock pulse req with op/addr/data), keeps it until it is done and tells
//               lpc_target busy (answer reads with the status).
//   clk side  : changes the image through image_mem, then waits until the operation has lasted at least its
//               datasheet time (unless fast = 1).
// Crossing: toggle handshake. The LCLK side flips req_t, the clk side copies it into done_t when the operation is
// over. op/addr/data are held stable by the LCLK side all that time, so the clk side may sample them freely.
module flash_engine #(
    parameter int CLK_HZ     = 81_000_000,
    parameter int T_PROG_US  = 14,           // minimum durations: byte program
    parameter int T_ERASE_US = 18_000,       // sector / block erase
    parameter int T_CHIP_US  = 70_000        // chip erase
) (
    // ---- LCLK domain ----
    input  logic        lclk,
    input  logic        req,                 // one-clock pulse: start the operation below
    input  logic [1:0]  req_op,              // 0 byte program, 1 sector erase, 2 block erase, 3 chip erase
    input  logic [18:0] req_addr,
    input  logic [7:0]  req_data,
    output logic        busy,                // the operation is not finished yet

    // ---- clk domain ----
    input  logic        clk,
    input  logic        fast,                // 1 = no minimum duration
    output logic        mem_req,             // image_mem
    input  logic        mem_ready,
    input  logic        mem_idle,            // the last write is with psram_ctrl: later reads see it
    output logic        mem_we,
    output logic        mem_word,
    output logic [18:0] mem_addr,
    output logic [7:0]  mem_wdata,
    input  logic [7:0]  mem_rdata,
    input  logic        mem_rvalid,
    output logic        active,              // an operation is in progress (including the timer)
    output logic [15:0] op_cnt               // operations finished (mod 65536)
);
    localparam int CLK_US = CLK_HZ / 1_000_000;

    // ======================= LCLK side =======================
    logic        req_t  = 1'b0;              // flipped once per operation
    logic [1:0]  op_l   = '0;
    logic [18:0] addr_l = '0;
    logic [7:0]  data_l = '0;
    logic        done_s1 = 1'b0, done_s2 = 1'b0;
    logic        done_t  = 1'b0;             // clk domain

    always_ff @(posedge lclk) begin
        done_s1 <= done_t;
        done_s2 <= done_s1;
        if (req && (req_t == done_s2)) begin // a new one only when the previous one is over
            op_l   <= req_op;
            addr_l <= req_addr;
            data_l <= req_data;
            req_t  <= ~req_t;
        end
    end
    // req_t changes on the clock after req, so busy shows up one clock later, long before the next read cycle.
    assign busy = (req_t != done_s2);

    // ======================= clk side =======================
    typedef enum logic [2:0] {E_IDLE, E_RD, E_RDATA, E_WR, E_ERASE, E_WAIT} est_t;
    est_t        st     = E_IDLE;
    logic        req_s1 = 1'b0, req_s2 = 1'b0;
    logic [18:0] a      = '0;
    logic [17:0] last   = '0;                // the last word to erase
    logic [7:0]  wd     = '0;
    logic [6:0]  us_div = '0;
    logic [16:0] timer  = '0;                // microseconds left
    logic [15:0] cnt    = '0;

    assign mem_req   = (st == E_RD) || (st == E_WR) || (st == E_ERASE);
    assign mem_we    = (st != E_RD);
    assign mem_word  = (st == E_ERASE);      // erase writes whole words
    assign mem_addr  = a;
    assign mem_wdata = wd;
    assign active    = (st != E_IDLE);
    assign op_cnt    = cnt;

    always_ff @(posedge clk) begin
        req_s1 <= req_t;
        req_s2 <= req_s1;
        us_div <= (us_div == 7'(CLK_US - 1)) ? '0 : us_div + 7'd1;
        if (timer != 0 && us_div == 0) timer <= timer - 17'd1;
        case (st)
            E_IDLE: if (req_s2 != done_t) begin
                a    <= addr_l;
                wd   <= (op_l == 2'd0) ? data_l : 8'hFF;
                st   <= est_t'((op_l == 2'd0) ? E_RD   : E_ERASE);
                case (op_l)
                    2'd0: ;
                    2'd1: begin a <= {addr_l[18:12], 12'h000};  last <= {addr_l[18:12], 11'h7FF};  end
                    2'd2: begin a <= {addr_l[18:16], 16'h0000}; last <= {addr_l[18:16], 15'h7FFF}; end
                    2'd3: begin a <= '0;                        last <= '1; end
                endcase
                timer <= fast ? '0 : (op_l == 2'd0) ? 17'(T_PROG_US + 1) :
                                     (op_l == 2'd3) ? 17'(T_CHIP_US + 1) : 17'(T_ERASE_US + 1);
            end
            // Byte program: bits can only go from 1 to 0
            E_RD:    if (mem_ready)  st <= E_RDATA;
            E_RDATA: if (mem_rvalid) begin wd <= wd & mem_rdata; st <= E_WR; end
            E_WR:    if (mem_ready)  st <= E_WAIT;
            E_ERASE: if (mem_ready) begin
                a[18:1] <= a[18:1] + 18'd1;
                if (a[18:1] == last) st <= E_WAIT;
            end
            E_WAIT: if (mem_idle && timer == 0) begin
                cnt    <= cnt + 16'd1;
                done_t <= req_s2;
                st     <= E_IDLE;
            end
            default: st <= E_IDLE;
        endcase
    end
endmodule
