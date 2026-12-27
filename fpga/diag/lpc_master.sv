`timescale 1ns / 1ps
// lpc_master - a small LPC host for the self-test: does one memory read, memory write or I/O write at a time.
// It is as strict as the specification allows: SYNC must be 0101 (at most 8 clocks together with Ready) or 0000, and
// the target must drive 1111 when it gives the bus back.
module lpc_master (
    input  logic        lclk,
    input  logic        start,               // taken when busy = 0
    input  logic [1:0]  kind,                // 0 memory read, 1 memory write, 2 I/O write
    input  logic [31:0] addr,
    input  logic [7:0]  wdata,
    output logic        busy,
    output logic        done,                // one-clock pulse, the outputs below are valid
    output logic [7:0]  rdata,
    output logic [3:0]  syncs,               // clocks of SYNC, Ready included
    output logic        bad,                 // the cycle broke the rules or got no answer

    output logic        lframe_n,
    output logic [3:0]  lad_out,
    output logic        lad_oe,
    input  logic [3:0]  lad_in
);
    // The state names tell which field is on the bus now.
    typedef enum logic [3:0] {M_IDLE, M_START, M_TYPE, M_ADDR, M_WD0, M_WD1, M_TAR1, M_TAR2, M_SYNC, M_D0, M_D1,
                              M_TA1, M_TA2, M_ABORT} st_t;
    st_t         st = M_IDLE;
    logic [1:0]  k = '0;
    logic [31:0] sh = '0;
    logic [7:0]  d = '0, r = '0;
    logic [2:0]  n = '0;
    logic [3:0]  sc = '0;
    logic        bad_q = 1'b0, done_q = 1'b0, fr = 1'b1, oe = 1'b0;
    logic [3:0]  lo = 4'hF;
    assign busy     = (st != M_IDLE);
    assign done     = done_q;
    assign rdata    = r;
    assign syncs    = sc;
    assign bad      = bad_q;
    assign lframe_n = fr;
    assign lad_out  = lo;
    assign lad_oe   = oe;

    always_ff @(posedge lclk) begin
        done_q <= 1'b0;
        case (st)
            M_IDLE: if (start) begin
                k <= kind; d <= wdata;
                sh <= (kind == 2'd2) ? {addr[15:0], 16'd0} : addr;
                n  <= (kind == 2'd2) ? 3'd3 : 3'd7;
                sc <= '0; bad_q <= 1'b0;
                fr <= 1'b0; lo <= 4'h0; oe <= 1'b1;
                st <= M_START;
            end
            M_START: begin
                fr <= 1'b1;
                lo <= (k == 2'd0) ? 4'b0100 : (k == 2'd1) ? 4'b0110 : 4'b0010;
                st <= M_TYPE;
            end
            M_TYPE: begin lo <= sh[31:28]; sh <= sh << 4; st <= M_ADDR; end
            M_ADDR: begin
                n  <= n - 3'd1;
                sh <= sh << 4;
                if (n != 0)         lo <= sh[31:28];
                else if (k == 2'd0) begin lo <= 4'hF;   st <= M_TAR1; end
                else                begin lo <= d[3:0]; st <= M_WD0; end
            end
            M_WD0:  begin lo <= d[7:4]; st <= M_WD1; end
            M_WD1:  begin lo <= 4'hF;   st <= M_TAR1; end
            M_TAR1: begin oe <= 1'b0;   st <= M_TAR2; end
            M_TAR2: st <= M_SYNC;
            M_SYNC: begin
                sc <= sc + 4'd1;
                if (k == 2'd2) begin                          // nobody answers I/O cycles: 3 empty clocks
                    if (lad_in != 4'hF) bad_q <= 1'b1;
                    if (sc == 4'd2) st <= M_TA2;
                end else if (lad_in == 4'h0) st <= st_t'((k == 2'd0) ? M_D0 : M_TA1);
                else if (lad_in != 4'h5 || sc == 4'd7) begin
                    bad_q <= 1'b1;
                    fr <= 1'b0; n <= 3'd3;
                    st <= M_ABORT;
                end
            end
            M_D0:  begin r[3:0] <= lad_in; st <= M_D1; end
            M_D1:  begin r[7:4] <= lad_in; st <= M_TA1; end
            M_TA1: begin if (lad_in != 4'hF) bad_q <= 1'b1; st <= M_TA2; end
            M_TA2: begin done_q <= 1'b1; st <= M_IDLE; end
            M_ABORT: begin                                    // LFRAME# = 0 for 4 clocks, LAD = 1111 in the last one
                n <= n - 3'd1;
                if (n == 3'd1) begin lo <= 4'hF; oe <= 1'b1; end
                if (n == 3'd0) begin fr <= 1'b1; oe <= 1'b0; st <= M_TA2; end
            end
            default: st <= M_IDLE;
        endcase
    end
endmodule
