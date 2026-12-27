`timescale 1ns / 1ps
// image_mem - the 512 KB BIOS image in the PSRAM, shared by three users: the motherboard (lpc_target), the PC
// (cmd_decoder) and the flash write emulation (flash_engine). Bytes with even addresses are the low halves of words.
//
// The motherboard comes first, because it may wait for a byte for at most 8 LCLK clocks:
//   - lpc_hold arrives 8 LCLK clocks (240 ns) before the address. From then on nobody else may start, and an access
//     that is already running ends in time;
//   - a read fetches a whole 16-byte line, the wanted word first. The following reads of the same line are answered
//     from the line buffer, without the PSRAM;
//   - lpc_ack is given in advance, as soon as it is certain when the word will come. The motherboard's clock domain
//     needs 2 clocks (60 ns) to act on it, and the word is there 37 ns after it.
// Any write to the image empties the line buffer.
//
// The PC and flash_engine use the same handshake: a request is taken on a clock with req = ready = 1; the byte of a
// read comes with rvalid. The PC goes before flash_engine: a UART cannot be told to wait. flash_engine gets its turn in
// a clock without a request from the PC, and uses it in the next one.
module image_mem #(
    parameter int CLK_HZ = 81_000_000
) (
    input  logic        clk,
    input  logic        clk_ck,              // clk shifted by 90 degrees
    input  logic        rst,

    // Motherboard: signals of the LCLK domain, see lpc_target
    input  logic        lpc_hold,
    input  logic        lpc_req,
    input  logic [18:0] lpc_addr,
    output logic        lpc_ack,
    output logic [7:0]  lpc_data,

    input  logic        pc_req,
    output logic        pc_ready,
    input  logic        pc_we,
    input  logic [18:0] pc_addr,
    input  logic [7:0]  pc_wdata,
    output logic [7:0]  pc_rdata,
    output logic        pc_rvalid,

    // Flash write emulation
    input  logic        fe_req,
    output logic        fe_ready,
    output logic        fe_idle,             // psram_ctrl has every write taken before: later reads see it
    input  logic        fe_we,
    input  logic        fe_word,             // write both bytes of the word
    input  logic [18:0] fe_addr,
    input  logic [7:0]  fe_wdata,
    output logic [7:0]  fe_rdata,
    output logic        fe_rvalid,

    output wire         psram_ck,
    output wire         psram_ck_n,
    output wire         psram_cs_n,
    output wire         psram_reset_n,
    inout  wire         psram_rwds,
    inout  wire  [7:0]  psram_dq
);
    logic        ready, rvalid, timeout, soon;
    logic [15:0] rdata, first;

    // ======================= Motherboard =======================
    logic        hold1 = 1'b0, hold2 = 1'b0, req1 = 1'b0, req2 = 1'b0;
    logic        seen = 1'b0, ack = 1'b0;                     // the last request handled, the last one answered
    logic [15:0] line [0:7];
    logic [14:0] tag     = '0;
    logic        line_ok = 1'b0;
    logic        same    = 1'b0;                              // lpc_addr is in the line buffer
    logic        filling = 1'b0;                              // the running read is a line for the motherboard
    logic [2:0]  widx    = '0, left = '0;
    logic        from_line = 1'b0;
    logic [15:0] line_word = '0;

    wire lpc_new  = hold2 && (req2 != seen);
    wire lpc_miss = lpc_new && !same;
    assign lpc_ack = ack;

    // `first` is a register of psram_ctrl that only line reads change, so the byte stays until the next request
    wire [15:0] lpc_word = from_line ? line_word : first;
    assign lpc_data = lpc_addr[0] ? lpc_word[15:8] : lpc_word[7:0];

    // ======================= PC and flash_engine: one waiting request =======================
    logic        slot = 1'b0, slot_pc = 1'b0, slot_we = 1'b0;
    logic [18:0] slot_addr  = '0;
    logic [7:0]  slot_wdata = '0;
    logic [1:0]  slot_mask  = '0;
    logic        reading    = 1'b0;                           // a read for the PC or flash_engine is running

    logic        fe_turn    = 1'b0;                           // the next request comes from flash_engine

    wire   slot_free = !slot && !reading;
    assign pc_ready  = slot_free && !fe_turn;
    assign fe_ready  = slot_free && fe_turn;
    assign fe_idle   = slot_free;
    wire   slot_go   = slot && !hold2 && ready;

    wire [7:0] rd_byte = slot_addr[0] ? rdata[15:8] : rdata[7:0];
    assign pc_rdata  = rd_byte;
    assign fe_rdata  = rd_byte;
    assign pc_rvalid = reading && rvalid && slot_pc;
    assign fe_rvalid = reading && rvalid && !slot_pc;

    always_ff @(posedge clk) begin
        hold1 <= lpc_hold;
        hold2 <= hold1;
        req1  <= lpc_req;
        req2  <= req1;
        // lpc_addr is stable since before req2 can show the new request
        same  <= line_ok && (tag == lpc_addr[18:4]);

        if (lpc_new && same) begin                            // hit
            seen      <= req2;
            ack       <= req2;
            from_line <= 1'b1;
            line_word <= line[lpc_addr[3:1]];
        end else if (lpc_miss && ready) begin                 // miss: psram_ctrl takes the request now
            seen      <= req2;
            from_line <= 1'b0;
            filling   <= 1'b1;
            line_ok   <= 1'b0;
            tag       <= lpc_addr[18:4];
            widx      <= lpc_addr[3:1];
            left      <= 3'd7;
        end
        if (filling && soon) ack <= seen;
        if (filling && rvalid) begin
            line[widx] <= rdata;
            widx       <= widx + 3'd1;
            left       <= left - 3'd1;
            if (timeout || left == 3'd0) begin
                filling <= 1'b0;
                line_ok <= !timeout;
            end
        end
        if (!hold2) begin                                     // no cycle is waiting, or it was aborted
            seen <= req2;
            ack  <= req2;
        end

        if (slot_free) begin
            fe_turn    <= fe_req && !fe_turn && !pc_req;
            slot       <= fe_turn ? fe_req   : pc_req;
            slot_pc    <= !fe_turn;
            slot_we    <= fe_turn ? fe_we    : pc_we;
            slot_addr  <= fe_turn ? fe_addr  : pc_addr;
            slot_wdata <= fe_turn ? fe_wdata : pc_wdata;
            slot_mask  <= !fe_turn ? {!pc_addr[0], pc_addr[0]} : fe_word ? 2'b00 : {!fe_addr[0], fe_addr[0]};
        end
        if (slot_go) begin
            slot    <= 1'b0;
            reading <= !slot_we;
            if (slot_we) line_ok <= 1'b0;
        end
        if (reading && rvalid) reading <= 1'b0;

        if (rst) begin
            fe_turn <= 1'b0;
            slot    <= 1'b0;
            reading <= 1'b0;
            filling <= 1'b0;
            line_ok <= 1'b0;
        end
    end

    psram_ctrl #(.CLK_HZ(CLK_HZ), .LATENCY(3)) u_psram (
        .clk(clk), .clk_ck(clk_ck), .rst(rst), .rd_half(1'b0),
        .req(hold2 ? lpc_miss : slot), .ready(ready), .wr(!hold2 && slot_we), .burst(hold2),
        .addr({3'd0, hold2 ? lpc_addr[18:1] : slot_addr[18:1]}), .wdata({2{slot_wdata}}), .wmask(slot_mask),
        .rdata(rdata), .rvalid(rvalid), .slow(), .timeout(timeout), .soon(soon), .first(first),
        .psram_ck(psram_ck), .psram_ck_n(psram_ck_n), .psram_cs_n(psram_cs_n), .psram_reset_n(psram_reset_n),
        .psram_rwds(psram_rwds), .psram_dq(psram_dq));
endmodule
