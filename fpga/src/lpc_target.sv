`timescale 1ns / 1ps
// lpc_target - the "SST49LF040 flash" as seen from the LPC bus: answers the motherboard's memory cycles.
//
// How it works. The motherboard clocks the bus (LCLK, 33 MHz) and sends nibbles over the four LAD lines: START, cycle
// type, 8 address nibbles... This module is the "target": at the right moment it drives SYNC, the data byte (low nibble
// first) and releases the bus. The whole module lives in the LCLK domain.
//
// The signals used are LCLK, LFRAME#, LAD[3:0] and LRESET#. The other pins of the chip are replaced by the values they
// have on a motherboard: selected (CE# = 0), boot device (ID = 0), GPI = 0, not write protected (WP# = TBL# = 1).
//
// Reset: LRESET# = 0 on two LCLK edges in a row (a shorter pulse is noise on the wire), or `run` = 0: LCLK has
// stopped, the motherboard is off. Both release the bus. The end of a reset is written to the log: a boot begins.
//
// Cycle phases (clock 0 = START):
//   read  : 0 START, 1 type, 2-9 address, 10-11 TAR (host), 12 SYNC, 13-14 data, 15-16 TAR (target)
//   write : 0 START, 1 type, 2-9 address, 10-11 data (host), 12-13 TAR (host), 14 SYNC, 15-16 TAR (target)
// Every LCLK edge samples one phase; what the module puts on LAD at that edge appears in the NEXT phase.
//
// Wait states. The image memory is slower than a flash chip, so a read may get SYNC = 0101 ("short wait") for some
// clocks before SYNC = 0000 ("ready"). The specification lets the host give up after 8 clocks of SYNC; image_mem is
// built so that this is never reached.
//
// Image memory interface (image_mem, another clock domain): mem_hold = 1 from the cycle type on, so that the memory
// is free when the address is complete; mem_req toggles when mem_addr is valid; mem_ack becomes equal to mem_req
// when the byte is about to come: mem_data is valid 2 LCLK clocks after the edge that sampled the new mem_ack.
// A reset does not touch mem_req: any change of it is a request.
//
// Flash writes: the JEDEC command sequences (byte program, sector/block/chip erase, software ID entry/exit) are
// recognised here from the write cycles it answers. An operation is handed to flash_engine (fl_req); while it runs
// (fl_busy) every read of the chip's memory returns the status byte (DQ7 Data# Polling, DQ6 Toggle Bit) instead of
// the image. Every recognised command also produces a log entry with flags[6] = 1.
module lpc_target (
    input  logic        lclk,
    input  logic        run,             // 0 = LCLK is not running; asynchronous
    input  logic        lreset_n,        // asynchronous
    input  logic        lframe_n,        // 0 = start of a cycle, or abort
    input  logic [3:0]  lad_in,
    output logic [3:0]  lad_out,
    output logic        lad_z,           // 1 = release LAD, 0 = drive lad_out
    input  logic        reply_en,        // 1 = answer, 0 = passive mode "listen, don't answer"
    input  logic        io_all,          // 1 = log all I/O cycles, 0 = only writes to port 0080 (POST codes)

    // Image memory
    output logic        mem_hold,
    output logic        mem_req,
    output logic [18:0] mem_addr,
    input  logic        mem_ack,         // asynchronous
    input  logic [7:0]  mem_data,

    // Flash operations (flash_engine)
    output logic        fl_req,          // one-clock pulse: start fl_op at fl_addr with fl_data
    output logic [1:0]  fl_op,           // 0 byte program, 1 sector erase, 2 block erase, 3 chip erase
    output logic [18:0] fl_addr,
    output logic [7:0]  fl_data,
    input  logic        fl_busy,         // an operation is in progress: answer reads with the status

    // Diagnostics since the last reset
    output logic [3:0]  wait_max,        // the largest number of wait states in one read
    output logic [7:0]  late_cnt,        // reads the memory did not answer in time (must stay 0)

    // Cycle log: one-clock pulse log_valid, the rest is valid in the same clock
    output logic        log_valid,
    output logic [31:0] log_addr,        // cycle address; foreign cycle type: the type code; aborted cycle: no meaning
    output logic [7:0]  log_data,        // byte read/written; 0 = not known: no reply (except I/O writes), abort
    output logic [7:0]  log_flags        // [0] write, [1] address in the chip, [2] abort, [3] no reply,
                                         // [4] foreign cycle type, [5] I/O cycle (addr = port), [7] the memory was late;
                                         // event (flags[6] = 1): [2:0] = 0-5 a flash operation, addr = LPC address
                                         // of its last command cycle, data = byte / command code; 6 = end of a reset
);
    localparam logic [3:0]  SYNC_READY = 4'b0000, SYNC_WAIT = 4'b0101;
    localparam logic [3:0]  MAX_WAITS  = 4'd12;          // then answer anyway: the bus must never hang

    logic [2:0] lr    = 3'b000;                           // LRESET# on the last LCLK edges, the oldest in lr[2]
    logic       rst_n = 1'b0;
    always_ff @(posedge lclk or negedge run)
        if (!run) begin lr <= 3'b000; rst_n <= 1'b0; end
        else      begin lr <= {lr[1:0], lreset_n}; rst_n <= lr[1] | lr[2]; end

    // ---- state machine ----
    typedef enum logic [4:0] {
        S_IDLE,                                           // between cycles, and the cycle type (phase 1)
        S_ADDR,                                           // 8 address nibbles (phases 2-9)
        S_TAR1, S_TAR2, S_WAIT, S_SYNC, S_D0, S_D1, S_TA1,   // read: phases 10, 11, (wait states), 12, 13, 14, 15
        S_WD0, S_WD1, S_WT1, S_WT2, S_WS, S_WTA,          // write: phases 10, 11, 12, 13, 14, 15
        S_IOA, S_IOD0, S_IOD1                             // I/O cycle: 4 port nibbles, a write has 2 data nibbles
    } st_t;
    st_t         st;
    logic [2:0]  cnt;                                     // number of the address nibble being received
    logic        start_seen;                              // LAD was 0000 on the last clock with LFRAME# = 0
    logic        is_wr;
    logic [27:0] addr_sh;                                 // address shift register (upper 7 nibbles)
    logic [31:0] addr_q;                                  // full cycle address
    logic        rsp_mem;                                 // 1 = the byte comes from the image, otherwise rsp_const
    logic [7:0]  rsp_const;
    logic [7:0]  wdata;
    logic        cyc_stat;                                // this read cycle returns the flash status (decided at phase 1)
    logic        cyc_mem;                                 // the cycle addresses the image, not a register
    logic        rsp_stat;                                // the byte being sent is the status: flip DQ6 after it
    logic        ack_s;                                   // mem_ack in the LCLK domain. One register is enough: it has
                                                          // almost a whole LCLK period to settle before it is used
    logic        req_q = 1'b0;                            // mem_req
    logic        req_go;                                  // the address is complete, the image has the answer
    logic [3:0]  waits;
    logic        late;
    logic        started;                                 // the end of the reset has been logged

    // ---- flash command state ----
    typedef enum logic [2:0] {C_0, C_1, C_2, C_PROG, C_4, C_5, C_6} cst_t;
    cst_t        cs;
    logic        id_mode;                                 // software ID mode: memory reads return BF/51
    logic        tgl;                                     // DQ6 Toggle Bit
    logic        st_d7;                                   // DQ7 while busy: ~bit 7 of the programmed byte, 0 for erase
    logic        ev_v;                                    // a flash event to log in phase 14
    logic [7:0]  ev_flags, ev_data;
    logic        ev_go;                                   // ... and to hand to flash_engine

    // ---- address decoding (when the last nibble arrives) ----
    wire [31:0] a_full = {addr_sh, lad_in};
    wire        hit    = (a_full[31:24] == 8'hFF) && (a_full[22:19] == 4'hF);   // A[22:19] = ~ID, ID = 0
    wire        a_mem  = a_full[23];                      // 1 = memory, 0 = registers
    wire        image  = a_mem && !cyc_stat && !id_mode;  // the answer comes from the image

    // Registers (A23 = 0): JEDEC ID; everything else, including GPI_REG at FF7C_0100, reads as 00.
    wire [7:0] reg_val = (a_full[8:0] == 9'h000) ? 8'hBF :            // manufacturer SST
                         (a_full[8:0] == 9'h001) ? 8'h51 : 8'h00;     // SST49LF040

    wire [7:0] rd_byte  = rsp_mem ? (late ? 8'hFF : mem_data) : rsp_const;
    wire       data_ok  = !rsp_mem || (ack_s == mem_req);
    wire       give_up  = (waits == MAX_WAITS);

    assign req_go  = lframe_n && (st == S_ADDR) && (cnt == 3'd7) && hit && reply_en && !is_wr && image;
    assign mem_req = req_q;
    always_ff @(posedge lclk) if (rst_n && req_go) req_q <= ~req_q;

    // ---- flash command recognition (evaluated in phase 12 of a write cycle, when the data byte is complete) ----
    wire        is5555  = (addr_q[14:0] == 15'h5555);
    wire        is2AAA  = (addr_q[14:0] == 15'h2AAA);
    wire        restart = is5555 && (wdata == 8'hAA);     // a mismatch that is itself the first step of a command
    localparam logic [2:0] OP_PROG = 3'd0, OP_SECT = 3'd1, OP_BLK = 3'd2, OP_CHIP = 3'd3, OP_IDIN = 3'd4, OP_IDOUT = 3'd5;
    localparam logic [2:0] EV_RESET = 3'd6;

    // Log entry for operation op; 0-3 go to flash_engine
    task automatic flash_op(input logic [2:0] op);
        ev_v     <= 1'b1;
        ev_data  <= wdata;
        ev_flags <= {5'b01000, op};
        ev_go    <= (op < OP_IDIN);
        if (op < OP_IDIN) begin
            fl_op   <= op[1:0];
            fl_addr <= addr_q[18:0];
            fl_data <= wdata;
            st_d7   <= (op == OP_PROG) ? ~wdata[7] : 1'b0;
        end
    endtask

    always_ff @(posedge lclk or negedge rst_n) begin
        if (!rst_n) begin
            st <= S_IDLE; cnt <= '0; start_seen <= 1'b0; is_wr <= 1'b0;
            lad_out <= 4'hF; lad_z <= 1'b1;
            addr_sh <= '0; addr_q <= '0; rsp_mem <= 1'b0; rsp_const <= 8'hFF; wdata <= 8'h00;
            mem_addr <= '0; mem_hold <= 1'b0; ack_s <= 1'b0;
            waits <= '0; late <= 1'b0; wait_max <= '0; late_cnt <= '0;
            log_valid <= 1'b0; log_addr <= '0; log_data <= '0; log_flags <= '0;
            cyc_stat <= 1'b0; cyc_mem <= 1'b0; rsp_stat <= 1'b0;
            cs <= C_0; id_mode <= 1'b0; tgl <= 1'b0; st_d7 <= 1'b0;
            ev_v <= 1'b0; ev_flags <= '0; ev_data <= '0; ev_go <= 1'b0;
            fl_req <= 1'b0; fl_op <= '0; fl_addr <= '0; fl_data <= '0; started <= 1'b0;
        end else begin
            log_valid <= 1'b0;
            fl_req    <= 1'b0;
            ack_s     <= mem_ack;
            started   <= 1'b1;
            if (!started) begin                                   // nothing else can be logged in this clock
                log_valid <= 1'b1; log_addr <= '0; log_data <= 8'h00; log_flags <= {5'b01000, EV_RESET};
            end

            if (!lframe_n) begin
                // LFRAME# = 0: start of a new cycle or abort of the current one. Release the bus at once.
                if (st != S_IDLE) begin
                    log_valid <= 1'b1; log_addr <= {addr_sh, 4'h0}; log_data <= 8'h00; log_flags <= 8'b0000_0100;
                end
                st <= S_IDLE; lad_z <= 1'b1; lad_out <= 4'hF; mem_hold <= 1'b0;
                ev_v <= 1'b0; ev_go <= 1'b0;                      // a command cycle aborted before phase 14 starts nothing
                // START counts only if the host drives LAD now (not this module, at the moment of an abort)
                start_seen <= (lad_in == 4'h0) && lad_z;
            end else begin
                case (st)
                // ---- waiting: the first clock with LFRAME# = 1 after START is the "cycle type" field ----
                S_IDLE: if (start_seen) begin
                    start_seen <= 1'b0;
                    is_wr      <= lad_in[1];
                    cnt        <= '0;
                    if (lad_in[3:2] == 2'b01) begin       // 01xx = memory (010x read, 011x write)
                        st       <= S_ADDR;
                        // Flash status or data? Decided now, so that the end of an operation mid-cycle changes nothing.
                        cyc_stat <= fl_busy;
                        mem_hold <= !lad_in[1] && reply_en && !fl_busy;
                    end else if (lad_in[3:2] == 2'b00) begin  // 00xx = I/O (0000 read, 0010 write): listen only
                        st <= S_IOA;
                    end else begin                        // DMA etc.: stay silent
                        log_valid <= 1'b1; log_addr <= {28'h0, lad_in}; log_data <= 8'h00; log_flags <= 8'b0001_1000;
                    end
                end

                // ---- address, high nibble first ----
                S_ADDR: begin
                    addr_sh <= {addr_sh[23:0], lad_in};
                    cnt     <= cnt + 3'd1;
                    if (cnt == 3'd7) begin
                        addr_q    <= a_full;
                        cyc_mem   <= a_mem;
                        rsp_mem   <= image;
                        rsp_stat  <= a_mem && cyc_stat;
                        rsp_const <= !a_mem   ? reg_val :
                                     cyc_stat ? {st_d7, tgl, 6'b00_0000} :            // status while busy
                                                (a_full[0] ? 8'h51 : 8'hBF);          // software ID mode
                        waits     <= '0;
                        late      <= 1'b0;
                        if (!hit || !reply_en) begin
                            // another address or passive mode: don't touch the bus, log it and wait for the next cycle
                            log_valid <= 1'b1; log_addr <= a_full; log_data <= 8'h00;
                            log_flags <= {4'b0000, 1'b1, 1'b0, hit, is_wr};
                            st <= S_IDLE; mem_hold <= 1'b0;
                        end else if (is_wr) begin
                            st <= S_WD0;
                        end else begin
                            st <= S_TAR1;
                            if (image) mem_addr <= a_full[18:0];     // and mem_req, see req_go
                            else       mem_hold <= 1'b0;
                        end
                    end
                end

                // ---- I/O cycle (e.g. a POST code: write to port 0080): 4 address nibbles, 2 data nibbles for a write, low first ----
                S_IOA: begin
                    addr_sh <= {addr_sh[23:0], lad_in};
                    cnt     <= cnt + 3'd1;
                    if (cnt == 3'd3) begin
                        addr_q <= {16'h0000, addr_sh[11:0], lad_in};
                        if (is_wr) st <= S_IOD0;
                        else begin
                            if (io_all) begin
                                log_valid <= 1'b1; log_addr <= {16'h0000, addr_sh[11:0], lad_in}; log_data <= 8'h00; log_flags <= 8'b0010_1000;
                            end
                            st <= S_IDLE;
                        end
                    end
                end
                S_IOD0: begin wdata[3:0] <= lad_in; st <= S_IOD1; end
                S_IOD1: begin
                    if (io_all || addr_q[15:0] == 16'h0080) begin
                        log_valid <= 1'b1; log_addr <= addr_q; log_data <= {lad_in, wdata[3:0]}; log_flags <= 8'b0010_1001;
                    end
                    st <= S_IDLE;
                end

                // ---- read ----
                S_TAR1: st <= S_TAR2;
                S_TAR2, S_WAIT: begin                                   // mem_ack is enough: the byte is used later
                    lad_z <= 1'b0;
                    if (data_ok || give_up) begin
                        lad_out  <= SYNC_READY;
                        late     <= !data_ok;
                        mem_hold <= 1'b0;
                        st       <= S_SYNC;
                        if (waits > wait_max) wait_max <= waits;
                    end else begin
                        lad_out <= SYNC_WAIT;
                        waits   <= waits + 4'd1;
                        st      <= S_WAIT;
                    end
                end
                S_SYNC: begin lad_out <= rd_byte[3:0]; st <= S_D0; end
                S_D0:   begin lad_out <= rd_byte[7:4]; st <= S_D1; end
                S_D1:   begin
                    lad_out <= 4'hF; st <= S_TA1;                       // TAR: 1111 for one clock, then release the bus
                    if (rsp_stat) tgl <= ~tgl;                          // Toggle Bit: DQ6 changes on every status read
                    if (late && late_cnt != '1) late_cnt <= late_cnt + 8'd1;
                    log_valid <= 1'b1; log_addr <= addr_q; log_data <= rd_byte; log_flags <= {late, 7'b000_0010};
                end
                S_TA1:  begin lad_z <= 1'b1; st <= S_IDLE; end

                // ---- write: take the data, feed it to the flash command state, answer SYNC Ready ----
                S_WD0:  begin wdata[3:0] <= lad_in; st <= S_WD1; end
                S_WD1:  begin wdata[7:4] <= lad_in; st <= S_WT1; end
                S_WT1:  begin
                    st   <= S_WT2;
                    ev_v <= 1'b0; ev_go <= 1'b0;
                    if (!cyc_mem || fl_busy) cs <= C_0;                 // register writes and writes during an operation
                    else if (cs == C_PROG) begin                        // 4th cycle of Byte-Program: any address, any data
                        flash_op(OP_PROG);
                        cs <= C_0;
                    end else if (wdata == 8'hF0) begin                  // Software ID Exit (also 5555=AA, 2AAA=55, 5555=F0)
                        flash_op(OP_IDOUT);
                        id_mode <= 1'b0; cs <= C_0;
                    end else case (cs)
                        C_0: cs <= cst_t'(restart ? C_1 : C_0);
                        C_1: cs <= cst_t'((is2AAA && wdata == 8'h55) ? C_2 : restart ? C_1 : C_0);
                        C_2: if (is5555 && wdata == 8'hA0)      cs <= C_PROG;
                             else if (is5555 && wdata == 8'h80) cs <= C_4;
                             else if (is5555 && wdata == 8'h90) begin   // Software ID Entry
                                 flash_op(OP_IDIN);
                                 id_mode <= 1'b1; cs <= C_0;
                             end else cs <= cst_t'(restart ? C_1 : C_0);
                        C_4: cs <= cst_t'(restart ? C_5 : C_0);
                        C_5: cs <= cst_t'((is2AAA && wdata == 8'h55) ? C_6 : restart ? C_1 : C_0);
                        C_6: begin
                            cs <= C_0;
                            if (wdata == 8'h30)                 flash_op(OP_SECT);
                            else if (wdata == 8'h50)            flash_op(OP_BLK);
                            else if (is5555 && wdata == 8'h10)  flash_op(OP_CHIP);
                            else if (restart)                   cs <= C_1;
                        end
                        default: cs <= C_0;
                    endcase
                end
                S_WT2:  begin                                           // no wait states: the image is changed later
                    lad_out <= SYNC_READY; lad_z <= 1'b0; st <= S_WS;
                    log_valid <= 1'b1; log_addr <= addr_q; log_data <= wdata; log_flags <= 8'b0000_0011;
                end
                S_WS:   begin
                    lad_out <= 4'hF; st <= S_WTA;
                    if (ev_v) begin                                     // a clock after the entry of the write cycle
                        log_valid <= 1'b1; log_addr <= addr_q; log_data <= ev_data; log_flags <= ev_flags;
                        fl_req <= ev_go;
                        ev_v <= 1'b0; ev_go <= 1'b0;
                    end
                end
                S_WTA:  begin lad_z <= 1'b1; st <= S_IDLE; end
                default: st <= S_IDLE;
                endcase
            end
        end
    end
endmodule
