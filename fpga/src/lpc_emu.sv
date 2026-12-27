`timescale 1ns / 1ps
// lpc_emu - the whole emulator without its LPC pins: the PC loads a BIOS image over the UART, the motherboard reads it
// over LPC. The image is in the PSRAM inside the FPGA package.
//
// Two clock domains:
//   clk  (81 MHz, from the oscillator of the Tang Nano): UART, cmd_decoder, image_mem, flash_engine, reading the log;
//   lclk (33 MHz, from the motherboard)                : lpc_target, the request side of flash_engine, writing the log.
// Between them pass only toggles and levels through synchronisers, values that are stable while they are used, the
// log counter in Gray code, the log memory (dual-port Block RAM) and the status, which may be read wrong once.
//
// Mode register (command M): bit 0 answer the motherboard, bit 1 log all I/O cycles, bit 2 log only I/O cycles and
// events (flash operations, resets), bit 3 flash operations without the minimum duration, bit 5 keep the first 512
// log entries after a reset instead of the last ones. The other bits are only stored; top_lpc_selftest uses bit 7.
// Status (command G), 3 bytes: {LCLK runs, LRESET#, 000000}, {0000, the largest number of wait states},
// {late reads}.
module lpc_emu #(
    parameter int CLK_HZ     = 81_000_000,
    parameter int BAUD       = 3_000_000,
    parameter int RX_TO_BITS = 22,
    parameter int T_PROG_US  = 14,
    parameter int T_ERASE_US = 18_000,
    parameter int T_CHIP_US  = 70_000
) (
    input  logic        clk,
    input  logic        clk_ck,              // clk shifted by 90 degrees
    input  logic        clk_ok,              // the PLL is locked
    input  logic        uart_rx,
    output logic        uart_tx,

    input  logic        lclk,
    input  logic        lreset_n,
    input  logic        lframe_n,
    input  logic [3:0]  lad_in,
    output logic [3:0]  lad_out,
    output logic        lad_z,

    output logic [7:0]  mode,
    output logic [5:0]  led,                 // 1 = lit

    output wire  [1:0]  O_psram_ck,
    output wire  [1:0]  O_psram_ck_n,
    output wire  [1:0]  O_psram_cs_n,
    output wire  [1:0]  O_psram_reset_n,
    inout  wire  [1:0]  IO_psram_rwds,
    inout  wire  [15:0] IO_psram_dq
);
    logic rst1 = 1'b1, rst = 1'b1;
    always_ff @(posedge clk) begin rst1 <= !clk_ok; rst <= rst1; end

    // ======================= PC link =======================
    localparam logic [23:0] UART_INC = 24'((64'(BAUD) << 24) / CLK_HZ);
    logic [7:0]  rx_byte, rx_data, tx_data;
    logic        rx_valid, rx_empty, rx_pop, tx_push, tx_ready;
    uart_rx   u_rx   (.clk(clk), .inc(UART_INC), .rx(uart_rx), .data(rx_byte), .valid(rx_valid), .frame_err());
    uart_tx   u_tx   (.clk(clk), .inc(UART_INC), .data(tx_data), .start(tx_push), .ready(tx_ready), .tx(uart_tx));
    sync_fifo u_fifo (.clk(clk), .wr_en(rx_valid), .wr_data(rx_byte), .rd_en(rx_pop), .rd_data(rx_data), .empty(rx_empty));

    logic        pc_req, pc_ready, pc_we, pc_rvalid, fe_req, fe_ready, fe_idle, fe_we, fe_word, fe_rvalid, fe_active, seen_cmd;
    logic [18:0] pc_addr, fe_addr;
    logic [7:0]  pc_wdata, pc_rdata, fe_wdata, fe_rdata;
    logic [15:0] log_cnt, fe_cnt;
    logic [23:0] status;
    logic [8:0]  log_raddr;
    logic [63:0] log_rdata;

    cmd_decoder #(.RX_TO_BITS(RX_TO_BITS)) u_dec (
        .clk(clk), .rx_data(rx_data), .rx_empty(rx_empty), .rx_pop(rx_pop),
        .tx_data(tx_data), .tx_push(tx_push), .tx_ready(tx_ready),
        .mem_req(pc_req), .mem_ready(pc_ready), .mem_we(pc_we), .mem_addr(pc_addr), .mem_wdata(pc_wdata),
        .mem_rdata(pc_rdata), .mem_rvalid(pc_rvalid),
        .seen_cmd(seen_cmd), .mode(mode), .log_cnt(log_cnt), .status(status),
        .log_raddr(log_raddr), .log_rdata(log_rdata), .fl_cnt(fe_cnt), .fl_active(fe_active));

    // ======================= motherboard side =======================
    logic        run;                        // LCLK is running
    clk_watch u_watch (.clk(clk), .mon_clk(lclk), .running(run));

    logic [3:0] mode_s1 = '0, mode_s2 = '0;
    always_ff @(posedge lclk) begin mode_s1 <= {mode[5], mode[2:0]}; mode_s2 <= mode_s1; end

    logic        mem_hold, mem_req, mem_ack, fl_req, fl_busy, log_valid;
    logic [18:0] mem_addr, fl_addr;
    logic [7:0]  mem_data, fl_data, late_cnt, log_data, log_flags;
    logic [1:0]  fl_op;
    logic [3:0]  wait_max;
    logic [31:0] log_addr;

    lpc_target u_lpc (
        .lclk(lclk), .run(run), .lreset_n(lreset_n), .lframe_n(lframe_n), .lad_in(lad_in), .lad_out(lad_out), .lad_z(lad_z),
        .reply_en(mode_s2[0]), .io_all(mode_s2[1]),
        .mem_hold(mem_hold), .mem_req(mem_req), .mem_addr(mem_addr), .mem_ack(mem_ack), .mem_data(mem_data),
        .fl_req(fl_req), .fl_op(fl_op), .fl_addr(fl_addr), .fl_data(fl_data), .fl_busy(fl_busy),
        .wait_max(wait_max), .late_cnt(late_cnt),
        .log_valid(log_valid), .log_addr(log_addr), .log_data(log_data), .log_flags(log_flags));

    // No handshake, because only people look at it: a value read while it is changing may be wrong once.
    logic [23:0] status_s1 = '0;
    always_ff @(posedge clk) begin
        status_s1 <= {run, lreset_n, 6'd0, 4'd0, wait_max, late_cnt};
        status    <= status_s1;
    end

    // ---- log: a ring of 512 entries; the counter tells the PC how many were written ----
    // A run of byte programs makes one entry, otherwise a BIOS that saves its settings would push out the POST codes.
    wire  log_prog = (log_flags == 8'h40);
    wire  log_rst  = (log_flags == 8'h46);
    logic [9:0] since = '0;                                 // entries since the reset, its own included; stops at 512
    wire  log_pass = log_valid && (!mode_s2[2] || log_flags[5] || log_flags[6]) && (!mode_s2[3] || !since[9] || log_rst);
    logic in_run   = 1'b0;
    always_ff @(posedge lclk) if (log_pass) in_run <= log_prog;
    wire  log_we   = log_pass && !(log_prog && in_run);
    always_ff @(posedge lclk) if (log_we) since <= log_rst ? 10'd1 : since[9] ? since : since + 10'd1;
    logic [15:0] wcnt = '0, gray = '0, g1 = '0, g2 = '0, wcnt_c = '0;
    always_ff @(posedge lclk) begin
        if (log_we) wcnt <= wcnt + 16'd1;
        gray <= wcnt ^ (wcnt >> 1);
    end
    always_ff @(posedge clk) begin
        g1 <= gray;
        g2 <= g1;
        for (int k = 0; k < 16; k++) wcnt_c[k] <= ^(g2 >> k);
    end
    assign log_cnt = wcnt_c;
    log_ram u_log (
        .wclk(lclk), .we(log_we), .waddr(wcnt[8:0]), .wdata({log_addr, log_data, log_flags, wcnt}),
        .rclk(clk), .raddr(log_raddr), .rdata(log_rdata));

    // ======================= image =======================
    flash_engine #(.CLK_HZ(CLK_HZ), .T_PROG_US(T_PROG_US), .T_ERASE_US(T_ERASE_US), .T_CHIP_US(T_CHIP_US)) u_flash (
        .lclk(lclk), .req(fl_req), .req_op(fl_op), .req_addr(fl_addr), .req_data(fl_data), .busy(fl_busy),
        .clk(clk), .fast(mode[3]), .mem_req(fe_req), .mem_ready(fe_ready), .mem_idle(fe_idle), .mem_we(fe_we), .mem_word(fe_word),
        .mem_addr(fe_addr), .mem_wdata(fe_wdata), .mem_rdata(fe_rdata), .mem_rvalid(fe_rvalid),
        .active(fe_active), .op_cnt(fe_cnt));

    image_mem #(.CLK_HZ(CLK_HZ)) u_mem (
        .clk(clk), .clk_ck(clk_ck), .rst(rst),
        .lpc_hold(mem_hold), .lpc_req(mem_req), .lpc_addr(mem_addr), .lpc_ack(mem_ack), .lpc_data(mem_data),
        .pc_req(pc_req), .pc_ready(pc_ready), .pc_we(pc_we), .pc_addr(pc_addr), .pc_wdata(pc_wdata),
        .pc_rdata(pc_rdata), .pc_rvalid(pc_rvalid),
        .fe_req(fe_req), .fe_ready(fe_ready), .fe_idle(fe_idle), .fe_we(fe_we), .fe_word(fe_word), .fe_addr(fe_addr),
        .fe_wdata(fe_wdata), .fe_rdata(fe_rdata), .fe_rvalid(fe_rvalid),
        .psram_ck(O_psram_ck[0]), .psram_ck_n(O_psram_ck_n[0]), .psram_cs_n(O_psram_cs_n[0]),
        .psram_reset_n(O_psram_reset_n[0]), .psram_rwds(IO_psram_rwds[0]), .psram_dq(IO_psram_dq[7:0]));

    // The second die is not used: keep it deselected and in reset.
    assign O_psram_ck[1]      = 1'b0;
    assign O_psram_ck_n[1]    = 1'b1;
    assign O_psram_cs_n[1]    = 1'b1;
    assign O_psram_reset_n[1] = 1'b0;
    assign IO_psram_rwds[1]   = 1'bz;
    assign IO_psram_dq[15:8]  = 8'hzz;

    // ======================= LEDs =======================
    // From led[0]: heartbeat, answering, LCLK runs, LPC cycles, flash operation, PC commands
    logic [25:0] beat = '0;
    logic [2:0]  pc_led = '0, fl_led = '0, lpc_led = '0;      // short events are stretched to about 40 ms
    logic        slow = 1'b0, frame_t = 1'b0, f1 = 1'b0, f2 = 1'b0, f3 = 1'b0;
    always_ff @(posedge lclk) if (!lframe_n) frame_t <= ~frame_t;
    always_ff @(posedge clk) begin
        beat <= beat + 26'd1;
        slow <= (beat[18:0] == '0);
        f1   <= frame_t;
        f2   <= f1;
        f3   <= f2;
        if (seen_cmd)   pc_led  <= '1; else if (slow && pc_led  != 0) pc_led  <= pc_led  - 3'd1;
        if (fe_active)  fl_led  <= '1; else if (slow && fl_led  != 0) fl_led  <= fl_led  - 3'd1;
        if (f2 != f3)   lpc_led <= '1; else if (slow && lpc_led != 0) lpc_led <= lpc_led - 3'd1;
    end
    assign led = {pc_led != 0, fl_led != 0, lpc_led != 0, run, mode[0], beat[25]};
endmodule
