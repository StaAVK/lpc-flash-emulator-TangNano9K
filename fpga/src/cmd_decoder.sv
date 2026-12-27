`timescale 1ns / 1ps
// cmd_decoder - parses the commands from the PC and executes them, one at a time: the next one is looked at when the
// answer has gone to uart_tx. Fields of more than one byte start with the most significant byte.
//
//   'P' (0x50)                                  -> answer 0xA5
//   'W' (0x57) A2 A1 A0 L1 L0 D0..D(n-1)        -> write n bytes from address A, answer 0x06 (ACK)
//   'R' (0x52) A2 A1 A0 L1 L0                   -> answer: n bytes from address A
//   'M' (0x4D) m                                -> mode register = m, answer ACK
//   'G' (0x47)                                  -> 6 bytes: mode, log counter (2), status (3), see lpc_emu
//   'L' (0x4C) I1 I0                            -> 8 bytes: log entry I, see log_ram
//   'F' (0x46)                                  -> 4 bytes: 46, flash operation counter (2), {changed, busy}
//   unknown command or length 0                 -> answer 0x15 (NAK)
// The address is 24 bits; only the low 19 bits are used (beyond that the address wraps).
//
// Hang protection: if the PC dropped a command in the middle, the decoder returns to waiting for a command when no
// byte has come for 2**RX_TO_BITS clocks (default 2**22 = 52 ms at 81 MHz). It sends nothing in that case.
module cmd_decoder #(
    parameter int RX_TO_BITS = 22
) (
    input  logic        clk,
    // bytes from the PC: look at rx_data while !rx_empty and pulse rx_pop
    input  logic [7:0]  rx_data,
    input  logic        rx_empty,
    output logic        rx_pop,
    // bytes to the PC: taken on a clock with tx_push = tx_ready = 1
    output logic [7:0]  tx_data,
    output logic        tx_push,
    input  logic        tx_ready,
    // image_mem
    output logic        mem_req,
    input  logic        mem_ready,
    output logic        mem_we,
    output logic [18:0] mem_addr,
    output logic [7:0]  mem_wdata,
    input  logic [7:0]  mem_rdata,
    input  logic        mem_rvalid,

    output logic        seen_cmd,            // pulses with every command, for the LED
    output logic [7:0]  mode,                // mode register (bit 0 = 1: the emulator answers the motherboard)
    input  logic [15:0] log_cnt,             // number of entries written to the log (mod 65536)
    input  logic [23:0] status,
    output logic [8:0]  log_raddr,
    input  logic [63:0] log_rdata,           // log entry, 1 clock after log_raddr
    input  logic [15:0] fl_cnt,              // flash operations done (mod 65536)
    input  logic        fl_active
);
    localparam logic [7:0] C_PING = 8'h50, C_WRITE = 8'h57, C_READ = 8'h52;
    localparam logic [7:0] C_MODE = 8'h4D, C_STAT = 8'h47, C_LOG = 8'h4C, C_FLASH = 8'h46;   // 'M', 'G', 'L', 'F'
    localparam logic [7:0] R_PONG = 8'hA5, R_ACK = 8'h06, R_NAK = 8'h15;

    typedef enum logic [4:0] {
        S_CMD, S_EXEC,
        S_A2, S_A1, S_A0,   // address
        S_L1, S_L0, S_LEN,  // length, and the check for 0
        S_WDATA,
        S_RREQ, S_RDATA,
        S_MODE,
        S_LI1, S_LI0,       // 'L': entry number
        S_LW1, S_LW2,       // 'L': wait for the log memory
        S_LOAD, S_TXB       // fill txbuf, send it
    } st_t;

    st_t         st      = S_CMD;
    logic [7:0]  cmd     = '0;
    logic [18:0] addr    = '0;
    logic [15:0] len     = '0;               // bytes left
    logic        reading = 1'b0;             // the byte being sent belongs to a READ that goes on
    logic [7:0]  mode_r  = 8'h00;            // after power-up the emulator only listens (passive mode)
    // Choosing the answer and filling the wide txbuf are separate clocks: together they are too slow for 81 MHz.
    typedef enum logic [1:0] {A_BYTE, A_STAT, A_FLASH, A_LOG} ans_t;
    ans_t        ans     = A_BYTE;           // what to send
    logic [7:0]  ans_b   = '0;               // the byte for A_BYTE
    logic [63:0] txbuf   = '0;               // the answer, next byte on top
    logic [3:0]  txn     = '0;               // bytes left in txbuf
    logic [8:0]  raddr_r = '0;
    logic        seen_r  = 1'b0;
    logic        fl_last = 1'b0;
    logic        changed = 1'b0;             // flash operations have ended since the last WRITE of the PC
    assign mode      = mode_r;
    assign log_raddr = raddr_r;
    assign seen_cmd  = seen_r;

    // States that take a byte as soon as it is there. S_WDATA is not one of them: the memory must be ready too.
    wire want = (st == S_CMD || st == S_A2 || st == S_A1 || st == S_A0 || st == S_L1 || st == S_L0 ||
                 st == S_MODE || st == S_LI1 || st == S_LI0);
    wire eat  = want && !rx_empty;

    assign mem_we    = (st == S_WDATA);
    assign mem_req   = (st == S_WDATA && !rx_empty) || (st == S_RREQ);
    assign mem_addr  = addr;
    assign mem_wdata = rx_data;
    assign rx_pop    = eat || (st == S_WDATA && !rx_empty && mem_ready);

    assign tx_data = txbuf[63:56];
    assign tx_push = (st == S_TXB);

    logic [RX_TO_BITS-1:0] idle_cnt = '0;    // a command has started and its next byte does not come
    logic                  timeout  = 1'b0;
    always_ff @(posedge clk) begin
        idle_cnt <= ((want || st == S_WDATA) && st != S_CMD && rx_empty) ? idle_cnt + 1'b1 : '0;
        timeout  <= &idle_cnt;
    end

    task automatic answer(input ans_t what, input logic [3:0] n);
        ans <= what;
        txn <= n;
        st  <= S_LOAD;
    endtask
    task automatic answer_byte(input logic [7:0] b);
        ans_b <= b;
        answer(A_BYTE, 4'd1);
    endtask

    always_ff @(posedge clk)
        if (st == S_LOAD) case (ans)
            A_STAT:  txbuf <= {mode_r, log_cnt, status, 16'd0};
            A_FLASH: txbuf <= {C_FLASH, fl_cnt, 6'd0, changed, fl_active, 32'd0};
            A_LOG:   txbuf <= log_rdata;
            default: txbuf <= {ans_b, 56'd0};
        endcase
        else if (tx_push && tx_ready) txbuf <= {txbuf[55:0], 8'd0};

    always_ff @(posedge clk) begin
        fl_last <= fl_cnt[0];
        if (fl_last != fl_cnt[0]) changed <= 1'b1;
        else if (st == S_WDATA)   changed <= 1'b0;
    end

    always_ff @(posedge clk) begin
        seen_r <= 1'b0;
        if (timeout) st <= S_CMD;            // drop the command; the next byte is a command code again
        else case (st)
            S_CMD: if (eat) begin
                seen_r  <= 1'b1;
                reading <= 1'b0;
                cmd     <= rx_data;
                st      <= S_EXEC;
            end
            S_EXEC: case (cmd)
                C_PING:          answer_byte(R_PONG);
                C_WRITE, C_READ: st <= S_A2;
                C_MODE:          st <= S_MODE;
                C_LOG:           st <= S_LI1;
                C_STAT:          answer(A_STAT, 4'd6);
                C_FLASH:         answer(A_FLASH, 4'd4);
                default:         answer_byte(R_NAK);
            endcase
            S_A2: if (eat) begin addr[18:16] <= rx_data[2:0]; st <= S_A1; end
            S_A1: if (eat) begin addr[15:8]  <= rx_data;      st <= S_A0; end
            S_A0: if (eat) begin addr[7:0]   <= rx_data;      st <= S_L1; end
            S_L1: if (eat) begin len[15:8]   <= rx_data;      st <= S_L0; end
            S_L0: if (eat) begin len[7:0]    <= rx_data;      st <= S_LEN; end
            S_LEN: if (len == 16'd0) answer_byte(R_NAK);
                   else              st <= st_t'((cmd == C_WRITE) ? S_WDATA : S_RREQ);
            S_WDATA: if (rx_pop) begin
                addr <= addr + 19'd1;
                len  <= len - 16'd1;
                if (len == 16'd1) answer_byte(R_ACK);
            end
            S_RREQ: if (mem_ready) begin
                addr <= addr + 19'd1;
                len  <= len - 16'd1;
                st   <= S_RDATA;
            end
            S_RDATA: if (mem_rvalid) begin
                reading <= (len != 16'd0);
                answer_byte(mem_rdata);
            end
            S_MODE: if (eat) begin mode_r <= rx_data; answer_byte(R_ACK); end
            S_LI1:  if (eat) begin raddr_r[8]   <= rx_data[0]; st <= S_LI0; end
            S_LI0:  if (eat) begin raddr_r[7:0] <= rx_data;    st <= S_LW1; end
            S_LW1:  st <= S_LW2;
            S_LW2:  answer(A_LOG, 4'd8);
            S_LOAD: st <= S_TXB;
            S_TXB:  if (tx_ready) begin
                txn <= txn - 4'd1;
                if (txn == 4'd1) st <= st_t'(reading ? S_RREQ : S_CMD);
            end
            default: st <= S_CMD;
        endcase
    end
endmodule
