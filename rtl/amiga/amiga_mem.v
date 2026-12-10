// mach68 -- the Amiga's memory in the board's SDRAM, answering inside its
// colour clocks.
//
// MCLK is twice the machine's CLK (56.75 MHz; rising edges on CLK's), and the
// SDRAM's clock is MCLK inverted, as in rtl/st/st_mem.v. A colour clock (CCK)
// is 16 MCLKs, counted here (j) from the machine's commit (j = 0 at the edge
// that ends ph 7): a request the machine sets at the edge that ends its ph p-1
// is seen here at j = 2p + 1 (and 2p + 2). The banks hold one kind each (the
// word address's top two bits, rtl/amiga/amiga.v): chip RAM 0, slow RAM 1,
// the ROMs 2, the host's 3. Every access closes its row (A10); CAS latency 2;
// bursts of one. The schedule (command at j, on the pins after it):
//
//   j     0     2     4      6     8      9        11     13     14     15
//   X           ACT   R/W                                                       the commit's access: a DMA write, or the 68000's
//   ROM a                    ACT   READ                                         the 68000's ROM read seen in ph 2
//   R                                     ACT/REF  READ                         the coming slot's read (else a refresh, if owed)
//   host                                                  ACT/REF       R/W     the host's (bank 3 while the machine runs), or a
//                                                                               second refresh
//   ROM b READ                                                   ACT            the 68000's ROM read seen in ph 6
//
// Words come back: X's read at j = 8 and ROM a's at 12 on cq with cqv (one
// CLK of the machine's: it takes them at j = 10 and 14), ROM b's at j = 4
// (taken at 6); R's at 15, on pb_q through the commit (j = 16). A refresh
// goes in place of R when no slot read and no ROM a read come in that CCK,
// and another at 13 in a CCK with no slot read and no ROM b read, before
// the host's access while two or more are owed (every 443 MCLKs one is
// owed: 8192 in 64 ms; a hires picture of four planes and the blitter leave
// few CCKs without a slot read, most at a line's start).
//
// The part's times this relies on, in clocks of 17.6 ns: tRCD 2, tRP 2, tRAS 3,
// tRC 4, tRFC 4, tWR 2, tRRD 1 (W9825G6KH-6, MT48LC16M16A2-6A: 18, 18, 42, 60,
// 60-66, 12-15, 12 ns, as remembered; check them against the part fitted).
//
// Sources: the SDRAM parts' data sheets; rtl/st/st_mem.v (the start-up, the
// clocking, the capture at the falling edge).

`default_nettype none

module amiga_mem #(parameter CAPTURE_NEG = 1, parameter [14:0] WAIT = 15'd11400) (
    input  wire        mclk,
    input  wire        rst,
    output reg         ready,           // the part is initialised
    output wire [3:0]  jpos,            // j (the machine's start is put in step with it: rtl/amiga/amiga_sys.v)
    input  wire        ctog,            // toggles every CLK: tells which MCLK edges are CLK's (j even there)
    // the machine (its CLK domain: held for a CLK, two MCLKs)
    input  wire        pb_req,
    input  wire        pb_x,
    input  wire        pb_we,
    input  wire [1:0]  pb_be,
    input  wire [23:0] pb_a,
    input  wire [15:0] pb_wd,
    output reg  [15:0] pb_q,
    input  wire        pa_req,
    input  wire [23:0] pa_a,
    input  wire        pa_we,           // (Fast RAM's writes, in bank 2 with the ROMs: WRITE in place of READ)
    input  wire [1:0]  pa_be,
    input  wire [15:0] pa_wd,
    output reg  [15:0] cq,
    output reg         cqv,
    // the host: held until i_done (bank 3 only while the machine runs)
    input  wire        i_req,
    input  wire        i_we,
    input  wire [1:0]  i_be,
    input  wire [23:0] i_wa,
    input  wire [15:0] i_wd,
    output reg  [15:0] i_q,
    output reg         i_done,
    // the part
    output wire        sd_cke,
    output reg         sd_cs_n,
    output reg         sd_ras_n,
    output reg         sd_cas_n,
    output reg         sd_we_n,
    output reg  [1:0]  sd_ba,
    output reg  [12:0] sd_a,
    output reg  [1:0]  sd_dm,
    output reg  [15:0] sd_dq_o,
    output reg         sd_dq_oe,
    input  wire [15:0] sd_dq_i
);

assign sd_cke = 1'b1;
initial begin sd_cs_n = 1'b1; sd_ras_n = 1'b1; sd_cas_n = 1'b1; sd_we_n = 1'b1; sd_dq_oe = 1'b0; ready = 1'b0; end
localparam [2:0] C_NOP = 3'b111, C_ACT = 3'b011, C_READ = 3'b101, C_WRITE = 3'b100, C_PRE = 3'b010, C_REF = 3'b001, C_MRS = 3'b000;
localparam [12:0] MODE = 13'b000_1_00_010_0_000;     // CAS latency 2, bursts of one, single writes

reg [14:0] icnt; reg [3:0] iref; reg [1:0] istate;
reg [3:0]  j;
assign jpos = j;
// at an MCLK edge that is not a CLK edge, ctog has already toggled since the last MCLK edge
reg ctog_s;
always @(posedge mclk) ctog_s <= ctog;
wire at_mid = ctog != ctog_s;
wire [3:0] j_inc = j + 4'd1;
wire [3:0] j_next = (j_inc[0] == !at_mid) ? j_inc : j_inc + 4'd1;   // j + 1; odd at the next edge when this one is a CLK's
reg        x_on, x_w, r_on, ra_on, rb_on, ra_w, rb_w, h_on, h_w, h_done_pend;
reg [23:0] x_a, r_a, ra_a, rb_a, h_a;
reg [15:0] x_d, h_d, p_d;
reg [1:0]  x_m, h_m, p_m;           // (a port A write's: ROM a's at 8 or ROM b's at 0, never both pending)
reg [8:0]  rcnt; reg [3:0] owed;
reg [15:0] dq_r, dq_n;
always @(negedge mclk) dq_n <= sd_dq_i;
wire [15:0] dq_s = (CAPTURE_NEG != 0) ? dq_n : dq_r;

task cmd; input [2:0] c; input [23:0] a; input col;
    begin
        {sd_ras_n, sd_cas_n, sd_we_n} <= c; sd_ba <= a[23:22];
        sd_a <= col ? {2'b00, 1'b1, 1'b0, a[8:0]} : a[21:9];
    end
endtask

always @(posedge mclk) begin
    {sd_ras_n, sd_cas_n, sd_we_n} <= C_NOP;
    sd_cs_n <= 1'b0; sd_dq_oe <= 1'b0; sd_dm <= 2'b00;
    dq_r <= sd_dq_i;
    i_done <= 1'b0;
    j <= j_next;
    if (rst) begin
        ready <= 1'b0; icnt <= 0; iref <= 0; istate <= 0; rcnt <= 0; owed <= 0;
        x_on <= 1'b0; r_on <= 1'b0; ra_on <= 1'b0; rb_on <= 1'b0; h_on <= 1'b0; cqv <= 1'b0;
        sd_cs_n <= 1'b1; sd_ba <= 0; sd_a <= 0; sd_dq_o <= 0;
    end else if (!ready) begin
        // 200 us of nothing, close all, eight refreshes, the mode
        icnt <= icnt + 15'd1;
        case (istate)
        2'd0: if (icnt == WAIT) begin {sd_ras_n, sd_cas_n, sd_we_n} <= C_PRE; sd_a[10] <= 1'b1; istate <= 2'd1; icnt <= 0; end
        2'd1: if (icnt[2:0] == 3'd7) begin {sd_ras_n, sd_cas_n, sd_we_n} <= C_REF; iref <= iref + 4'd1; if (iref == 4'd7) begin istate <= 2'd2; icnt <= 0; end end
        2'd2: if (icnt == 15'd7) begin {sd_ras_n, sd_cas_n, sd_we_n} <= C_MRS; sd_ba <= 2'd0; sd_a <= MODE; istate <= 2'd3; icnt <= 0; end
        default: if (icnt == 15'd7) ready <= 1'b1;
        endcase
    end else begin
        // the refreshes owed: one every 443 MCLKs (7.8 us)
        rcnt <= rcnt == 9'd442 ? 9'd0 : rcnt + 9'd1;
        if (rcnt == 9'd442 && owed != 4'd15) owed <= owed + 4'd1;
        // ---- X: seen at j = 1 (the machine's ph 0); ACT at 2, READ or WRITE at 4, a read's word at 8
        if (j == 4'd1) begin x_on <= pb_req && pb_x; x_w <= pb_we; x_a <= pb_a; x_d <= pb_wd; x_m <= ~pb_be; end
        if (j == 4'd2 && x_on) cmd(C_ACT, x_a, 1'b0);
        if (j == 4'd4 && x_on) begin
            cmd(x_w ? C_WRITE : C_READ, x_a, 1'b1);
            if (x_w) begin sd_dq_oe <= 1'b1; sd_dq_o <= x_d; sd_dm <= x_m; end
        end
        // ---- R and ROM a: seen at j = 5 (ph 2)
        if (j == 4'd5) begin
            r_on <= pb_req && !pb_x; r_a <= pb_a;
            ra_on <= pa_req; ra_a <= pa_a; ra_w <= pa_we; if (pa_req) begin p_d <= pa_wd; p_m <= ~pa_be; end
        end
        if (j == 4'd6 && ra_on) cmd(C_ACT, ra_a, 1'b0);
        if (j == 4'd8 && ra_on) begin
            cmd(ra_w ? C_WRITE : C_READ, ra_a, 1'b1);
            if (ra_w) begin sd_dq_oe <= 1'b1; sd_dq_o <= p_d; sd_dm <= p_m; end
        end
        if (j == 4'd9) begin
            if (r_on) cmd(C_ACT, r_a, 1'b0);
            else if (!ra_on && owed != 4'd0 && !(rcnt == 9'd442)) begin {sd_ras_n, sd_cas_n, sd_we_n} <= C_REF; owed <= owed - 4'd1; end
        end
        // the second chance: no R (bank 0 free from 11), ROM a closed by 11, no ROM b now (seen here)
        if (j == 4'd13 && !h_on && !r_on && !pa_req && owed != 4'd0 && !(rcnt == 9'd442)) begin
            {sd_ras_n, sd_cas_n, sd_we_n} <= C_REF; owed <= owed - 4'd1;
        end
        if (j == 4'd11 && r_on) cmd(C_READ, r_a, 1'b1);
        // ---- the host: ACT at 13, READ or WRITE at 15, a read's word at j = 3
        if (j == 4'd12) begin
            h_on <= i_req && !h_done_pend && !(!r_on && owed >= 4'd2); h_w <= i_we; h_a <= i_wa; h_d <= i_wd; h_m <= ~i_be;
        end
        if (j == 4'd13 && h_on) cmd(C_ACT, h_a, 1'b0);
        if (j == 4'd15 && h_on) begin
            cmd(h_w ? C_WRITE : C_READ, h_a, 1'b1);
            if (h_w) begin sd_dq_oe <= 1'b1; sd_dq_o <= h_d; sd_dm <= h_m; end
        end
        // ---- ROM b: seen at j = 13 (ph 6); ACT at 14, READ at 0
        if (j == 4'd13) begin rb_on <= pa_req; rb_a <= pa_a; rb_w <= pa_we; if (pa_req) begin p_d <= pa_wd; p_m <= ~pa_be; end end
        if (j == 4'd14 && rb_on) cmd(C_ACT, rb_a, 1'b0);
        if (j == 4'd0 && rb_on) begin
            cmd(rb_w ? C_WRITE : C_READ, rb_a, 1'b1);
            if (rb_w) begin sd_dq_oe <= 1'b1; sd_dq_o <= p_d; sd_dm <= p_m; end
        end
        // ---- the words
        if (j == 4'd8 && x_on && !x_w) begin cq <= dq_s; cqv <= 1'b1; end
        if (j == 4'd12 && ra_on && !ra_w) begin cq <= dq_s; cqv <= 1'b1; end
        if (j == 4'd4 && rb_on) begin if (!rb_w) begin cq <= dq_s; cqv <= 1'b1; end rb_on <= 1'b0; end
        if (j == 4'd10 || j == 4'd14 || j == 4'd6) cqv <= 1'b0;
        if (j == 4'd15 && r_on) pb_q <= dq_s;
        if (j == 4'd3 && h_on) begin
            if (!h_w) i_q <= dq_s;
            h_on <= 1'b0; i_done <= 1'b1; h_done_pend <= 1'b1;
        end
        if (!i_req) h_done_pend <= 1'b0;
    end
end
initial h_done_pend = 1'b0;

endmodule

`default_nettype wire
