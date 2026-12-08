// mach68 -- the ST's RAM and ROM in the board's SDRAM, answering inside the
// 68000's bus cycles.
//
// One CLK (the ST's master clock, 32 MHz); the SDRAM's clock is the same,
// inverted, as in mach65's sh_sdram.v. Time is cut into periods of four CPU
// clocks (16 CLKs), counted here (k) from the end of the start-up;
// rtl/st/st_sys.v starts the ST so that its periods are these: k = 0 is the
// ST's pstart, the second CLK of its CPU clock at t = 0 mod 4 (a pstart at any
// other k sets phase_err, for the benches). The ST's RAM and ROM accesses all
// land on the edge that ends that CPU clock (the GLUE's wait states align them),
// and its video fetches on the edge that ends the period, so a period needs at
// most one of each, and has room for a refresh or one of the host's accesses:
//
//   k (command on the pins in k+1)    0     1            5     6        10          11
//   the CPU                           ACT   READ/WRITE   (its word on c_q from 6)
//   the video                                            ACT   READ     (on v_q from 11)
//   refresh or the host                                                 REF or ACT  READ/WRITE (i_done at 15)
//
// The CPU's request is sampled at k = 0, the video's at k = 5 (after the CPU's
// write of the period: the video sees it), the host's at k = 10. The 68000
// takes its word at the end of the period's third CPU clock (k = 10), the
// video at the period's end (k = 14). Every access closes its row (A10); CAS
// latency 2; bursts of one.
//
// The part's times this relies on, in clocks of 31.2 ns: tRCD 1, tRAS 2,
// tRP 1, tRC 3, tRFC 3, tWR 2 (W9825G6KH-6, MT48LC16M16A2-6A: 18, 42, 18, 60,
// 60, 12-15 ns, as remembered; check them against the part fitted). Refresh:
// one every 15 periods (7.5 us), before the host's access when both are due.
//
// Addresses are 16-bit words: the ST's RAM at word 0 (4 MB), its ROM at word
// 0x400000; the host reaches all 32 MB.
//
// Run on a Lakritz (2026-12-08): EmuTOS boots from it (docs/board.md).
// Sources: the SDRAM parts' data sheets; mach65's sh_sdram.v (the start-up, the
// clocking, the capture at the falling edge).

`default_nettype none

module st_mem #(parameter CAPTURE_NEG = 1, parameter [13:0] WAIT = 14'd6500) (
    input  wire        clk,
    input  wire        rst,
    output reg         ready,          // the part is initialised
    output wire [3:0]  kpos,           // k
    input  wire        pstart,
    output reg         phase_err,
    // the CPU
    input  wire        c_req,          // at k = 0: an access this period
    input  wire        c_we,
    input  wire [1:0]  c_be,
    input  wire [23:0] c_wa,
    input  wire [15:0] c_wd,
    output reg  [15:0] c_q,
    output reg         c_qv,           // one CLK: c_q is the read's word
    // the video
    input  wire        v_req,          // at k = 5
    input  wire [23:0] v_wa,
    output reg  [15:0] v_q,
    // the host: held until i_done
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
initial begin sd_cs_n = 1'b1; sd_ras_n = 1'b1; sd_cas_n = 1'b1; sd_we_n = 1'b1; sd_dq_oe = 1'b0; ready = 1'b0; phase_err = 1'b0; end
localparam [2:0] C_NOP = 3'b111, C_ACT = 3'b011, C_READ = 3'b101, C_WRITE = 3'b100, C_PRE = 3'b010, C_REF = 3'b001, C_MRS = 3'b000;
localparam [12:0] MODE = 13'b000_1_00_010_0_000;     // CAS latency 2, bursts of one, single writes

reg [13:0] icnt; reg [3:0] iref; reg [1:0] istate;
reg [3:0]  k;
assign kpos = k;
reg        c_on, c_w, v_on, i_on, i_w;
reg [23:0] c_a, v_a, i_a;
reg [15:0] c_d, i_d;
reg [1:0]  c_m, i_m;
reg [3:0]  refcnt;
reg [15:0] dq_r, dq_n;
always @(negedge clk) dq_n <= sd_dq_i;
wire [15:0] dq_s = (CAPTURE_NEG != 0) ? dq_n : dq_r;

always @(posedge clk) begin
    {sd_ras_n, sd_cas_n, sd_we_n} <= C_NOP;
    sd_cs_n <= 1'b0; sd_dq_oe <= 1'b0; sd_dm <= 2'b00;
    dq_r <= sd_dq_i;
    c_qv <= 1'b0; i_done <= 1'b0;
    k <= k + 4'd1;
    if (pstart && (k != 4'd0 || !ready)) phase_err <= 1'b1;
    if (rst) begin
        ready <= 1'b0; icnt <= 0; iref <= 0; istate <= 0; k <= 4'd0; refcnt <= 0; phase_err <= 1'b0;
        c_on <= 1'b0; v_on <= 1'b0; i_on <= 1'b0;
        sd_cs_n <= 1'b1; sd_ba <= 0; sd_a <= 0; sd_dq_o <= 0;
    end else if (!ready) begin
        // 200 us of nothing, close all, eight refreshes, the mode
        icnt <= icnt + 14'd1;
        case (istate)
        2'd0: if (icnt == WAIT) begin {sd_ras_n, sd_cas_n, sd_we_n} <= C_PRE; sd_a[10] <= 1'b1; istate <= 2'd1; icnt <= 0; end
        2'd1: if (icnt[2:0] == 3'd7) begin {sd_ras_n, sd_cas_n, sd_we_n} <= C_REF; iref <= iref + 4'd1; if (iref == 4'd7) begin istate <= 2'd2; icnt <= 0; end end
        2'd2: if (icnt == 14'd7) begin {sd_ras_n, sd_cas_n, sd_we_n} <= C_MRS; sd_ba <= 2'd0; sd_a <= MODE; istate <= 2'd3; icnt <= 0; end
        default: if (icnt == 14'd7) begin ready <= 1'b1; k <= 4'd0; end
        endcase
    end else begin
        // ---- the CPU: ACT at k = 0, READ or WRITE at 1, the word taken at 5
        if (k == 4'd0) begin
            c_on <= c_req; c_w <= c_we; c_a <= c_wa; c_d <= c_wd; c_m <= ~c_be;
            if (c_req) begin {sd_ras_n, sd_cas_n, sd_we_n} <= C_ACT; sd_ba <= c_wa[23:22]; sd_a <= c_wa[21:9]; end
            refcnt <= refcnt == 4'd14 ? 4'd0 : refcnt + 4'd1;
        end
        if (k == 4'd1 && c_on) begin
            {sd_ras_n, sd_cas_n, sd_we_n} <= c_w ? C_WRITE : C_READ; sd_ba <= c_a[23:22]; sd_a <= {2'b00, 1'b1, 1'b0, c_a[8:0]};
            if (c_w) begin sd_dq_oe <= 1'b1; sd_dq_o <= c_d; sd_dm <= c_m; end
        end
        if (k == 4'd5 && c_on && !c_w) begin c_q <= dq_s; c_qv <= 1'b1; end
        // ---- the video: ACT at 5, READ at 6, the word taken at 10
        if (k == 4'd5) begin
            v_on <= v_req; v_a <= v_wa;
            if (v_req) begin {sd_ras_n, sd_cas_n, sd_we_n} <= C_ACT; sd_ba <= v_wa[23:22]; sd_a <= v_wa[21:9]; end
        end
        if (k == 4'd6 && v_on) begin {sd_ras_n, sd_cas_n, sd_we_n} <= C_READ; sd_ba <= v_a[23:22]; sd_a <= {2'b00, 1'b1, 1'b0, v_a[8:0]}; end
        if (k == 4'd10 && v_on) v_q <= dq_s;
        // ---- a refresh, or the host: at 10 (and 11; its word taken at 15)
        if (k == 4'd10) begin
            i_on <= 1'b0;
            if (refcnt == 4'd0) {sd_ras_n, sd_cas_n, sd_we_n} <= C_REF;
            else if (i_req && !i_done) begin
                i_on <= 1'b1; i_w <= i_we; i_a <= i_wa; i_d <= i_wd; i_m <= ~i_be;
                {sd_ras_n, sd_cas_n, sd_we_n} <= C_ACT; sd_ba <= i_wa[23:22]; sd_a <= i_wa[21:9];
            end
        end
        if (k == 4'd11 && i_on) begin
            {sd_ras_n, sd_cas_n, sd_we_n} <= i_w ? C_WRITE : C_READ; sd_ba <= i_a[23:22]; sd_a <= {2'b00, 1'b1, 1'b0, i_a[8:0]};
            if (i_w) begin sd_dq_oe <= 1'b1; sd_dq_o <= i_d; sd_dm <= i_m; end
        end
        if (k == 4'd15 && i_on) begin i_q <= dq_s; i_done <= 1'b1; i_on <= 1'b0; end
    end
end

endmodule

`default_nettype wire
