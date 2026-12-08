// mach68 -- copied from mach65 (sim/ddr3_phy_model.v at ee790d0, Machdyne's
// own) and changed for the ST: its clock of 64.17 MHz (15.6 ns) instead of
// 48 (the rules' counts below, made parameters), 1,024 rows kept instead
// of 256 (the ST's ROM is at 8 MB), tRRD and the turnarounds between
// reads and writes checked too.
//
// mach65 -- for simulation only: Zeitlos's ECP5 DDR3 PHY and the DRAM
// behind it, as the controller's side of the PHY sees them. Same module
// name and ports as shell/ext/zeitlos/ddr3/ddr3_phy_ecp5.v, which is
// vendor primitives and cannot be simulated here; a bench is given
// this file in its place.
//
// What it keeps of the real thing:
//   - one command a cycle; a write's 16 bytes whole with the WRITE; a
//     read's 16 bytes whole RD_LAT = 15 cycles after the READ (the
//     real PHY captures at a fixed 14 cycles and assembles for one);
//   - a memory of 8 banks, of which the low 131,072 blocks of each are
//     kept (1,024 rows of 128 blocks: 2 MB a bank);
//   - the part's rules, in cycles (parameters below), counted and reported:
//     nothing before the mode registers are set; ACTIVATE only on a
//     closed bank, tRP after its precharge, tRC after its last
//     ACTIVATE; READ or WRITE on an open bank, tRCD after its
//     ACTIVATE, with auto-precharge only; READ to READ tCCD; ACTIVATE to
//     ACTIVATE tRRD; WRITE to READ (tWTR) and READ to WRITE; REFRESH
//     with every bank closed; nothing for tRFC after a REFRESH; never
//     more than nine refresh intervals without one.
//   - of the tuning, enough for the firmware's training to have
//     something to find: a write lands whole only with write delay 4;
//     lane 0 (the even bytes) reads right only with gate 3, read
//     phase 1 to 3 and offset 8, lane 1 (the odd bytes) with gate 3,
//     phase 2 to 4 and offset 9; a lane's strobe is "seen" at gates 2
//     to 4. Anything else gives the lane's bytes inverted.
// What it does not: the pins, the strobes, the real delays.
//
// Sources: the PHY contract in Zeitlos's ddr3_ctrl.v; the DDR3 timings
// it names (JEDEC, Micron MT41K).
`default_nettype none
module ddr3_phy_ecp5 #(
    parameter RD_LAT = 15,
    parameter TRC = 4,          // 48.75 ns: 4 cycles of 15.6 (3 of 20.8)
    parameter TRFC = 17,        // 260 ns: 17 (13)
    parameter REFI = 500,       // 7.8 us: 500 (374)
    parameter TRRD = 2,         // max(4 clocks, 7.5 ns): 2
    parameter TWTR = 7,         // WRITE to READ: CWL 3, the burst 2, tWTR 2
    parameter TRTW = 3          // READ to WRITE: (CL + 4 + 2 - CWL) clocks
) (
    input wire clk_i,
    input wire eclk_i,
    input wire rst_i,
    input wire ddrdel_i,
    input wire pause_i,
    input wire phy_rst_i,
    input wire ctl_reset_n_i,
    input wire ctl_cke_i,
    input wire ctl_odt_i,
    input wire ctl_cs_n_i,
    input wire ctl_ras_n_i,
    input wire ctl_cas_n_i,
    input wire ctl_we_n_i,
    input wire [15:0] ctl_a_i,
    input wire [2:0] ctl_ba_i,
    input wire ctl_wren_i,
    input wire [127:0] ctl_wdata_i,
    input wire [15:0] ctl_wmask_i,
    input wire ctl_rden_i,
    output wire ctl_rvalid_o,
    output wire [127:0] ctl_rdata_o,
    input wire [2:0] cfg_wr_delay_i,
    input wire [2:0] cfg_rd_gate0_i,
    input wire [2:0] cfg_rd_gate1_i,
    input wire [2:0] cfg_rdclksel0_i,
    input wire [2:0] cfg_rdclksel1_i,
    input wire [3:0] cfg_rd_off0_i,
    input wire [3:0] cfg_rd_off1_i,
    output wire [1:0] sts_datavalid_o,
    output reg [1:0] sts_burstdet_o,
    input wire sts_clear_i,
    output wire [15:0] ddr3_a,
    output wire [2:0] ddr3_ba,
    output wire ddr3_ras_n,
    output wire ddr3_cas_n,
    output wire ddr3_we_n,
    output wire ddr3_cs_n,
    output wire ddr3_cke,
    output wire ddr3_odt,
    output wire ddr3_reset_n,
    output wire [1:0] ddr3_dm,
    inout wire [15:0] ddr3_dq,
    inout wire [1:0] ddr3_dqs_p,
    output wire ddr3_clk_p
);
    assign ddr3_a = ctl_a_i; assign ddr3_ba = ctl_ba_i;
    assign ddr3_ras_n = ctl_ras_n_i; assign ddr3_cas_n = ctl_cas_n_i; assign ddr3_we_n = ctl_we_n_i; assign ddr3_cs_n = ctl_cs_n_i;
    assign ddr3_cke = ctl_cke_i; assign ddr3_odt = ctl_odt_i; assign ddr3_reset_n = ctl_reset_n_i;
    assign ddr3_dm = 2'b00; assign ddr3_clk_p = eclk_i;
    assign sts_datavalid_o = 2'b00;

    reg [127:0] mem [0:1048575];        // {bank[2:0], row[9:0], column block[6:0]}: 2 MB a bank
    reg [31:0]  errors /* verilator public */;
    reg [31:0]  reads /* verilator public */, writes /* verilator public */, refreshes /* verilator public */;
    reg [31:0]  max_ref_gap /* verilator public */;
    reg [31:0]  min_rd_gap /* verilator public */;
    reg [31:0]  ref_debt /* verilator public */, max_debt /* verilator public */;   // refreshes owed: one more every REFI cycles, one less with each
    reg [31:0]  ref_held /* verilator public */;       // times nine refresh intervals went by without one (the training holds them, as Zeitlos's does)
    integer i;
    initial begin
        for (i = 0; i < 1048576; i = i + 1) mem[i] = {4{32'hdead0000 + i[31:0]}};
        errors = 0; reads = 0; writes = 0; refreshes = 0; max_ref_gap = 0; min_rd_gap = 32'hffffffff; ref_held = 0; ref_debt = 0; max_debt = 0;
    end

    wire [3:0] cmd = {ctl_cs_n_i, ctl_ras_n_i, ctl_cas_n_i, ctl_we_n_i};
    reg [31:0] t;                       // cycles
    reg [3:0]  mrs_seen;
    reg        zq_seen;
    reg        open [0:7];
    reg [15:0] row  [0:7];
    reg [31:0] act_t [0:7], free_t [0:7];     // free_t: when the bank's precharge will be over
    reg [31:0] ref_t, ref_end, rd_t, wr_t, anyact_t;
    reg [127:0] pipe_d [0:31];
    reg [31:0]  pipe_v;
    wire [19:0] at = {ctl_ba_i, row[ctl_ba_i][9:0], ctl_a_i[9:3]};
    wire usable = (&mrs_seen) && zq_seen;
    wire lane0_ok = cfg_rd_gate0_i == 3'd3 && cfg_rdclksel0_i >= 3'd1 && cfg_rdclksel0_i <= 3'd3 && cfg_rd_off0_i == 4'd8;
    wire lane1_ok = cfg_rd_gate1_i == 3'd3 && cfg_rdclksel1_i >= 3'd2 && cfg_rdclksel1_i <= 3'd4 && cfg_rd_off1_i == 4'd9;
    task bad(input [255:0] what); begin
        errors <= errors + 1;
        if (errors < 10) $display("ddr3 model, cycle %0d: %0s", t, what);
    end endtask

    assign ctl_rvalid_o = pipe_v[RD_LAT - 1];
    assign ctl_rdata_o = pipe_d[RD_LAT - 1];
    integer k;
    always @(posedge clk_i) begin
        t <= t + 1;
        pipe_v <= {pipe_v[30:0], 1'b0};
        for (k = 1; k < 32; k = k + 1) pipe_d[k] <= pipe_d[k - 1];
        if (sts_clear_i || ctl_rden_i) sts_burstdet_o <= 2'b00;
        for (k = 0; k < 8; k = k + 1) if (open[k] && free_t[k] != 0 && t >= free_t[k]) open[k] <= 1'b0;
        if (rst_i || !ctl_reset_n_i) begin
            t <= 0; mrs_seen <= 0; zq_seen <= 0; pipe_v <= 0; ref_t <= 0; ref_end <= 0; rd_t <= 0; wr_t <= 0; anyact_t <= 0; sts_burstdet_o <= 0;
            for (k = 0; k < 8; k = k + 1) begin open[k] <= 0; act_t[k] <= 0; free_t[k] <= 0; row[k] <= 0; end
        end else if (ctl_cke_i && !ctl_cs_n_i) begin
            if (cmd != 4'b0111 && t < ref_end) bad("a command within tRFC of a refresh");
            case (cmd[2:0])
            3'b000: mrs_seen[ctl_ba_i[1:0]] <= 1'b1;                                    // MRS
            3'b110: zq_seen <= 1'b1;                                                    // ZQ
            3'b001: begin                                                               // REFRESH
                if (!usable) bad("a refresh before the mode registers");
                for (k = 0; k < 8; k = k + 1) if (open[k] && !(free_t[k] != 0 && t >= free_t[k])) bad("a refresh with a bank open");
                if (ref_t != 0 && t - ref_t > max_ref_gap) max_ref_gap <= t - ref_t;
                ref_t <= t; ref_end <= t + TRFC; refreshes <= refreshes + 1;
                if (ref_debt != 0 && !(usable && t % REFI == 0)) ref_debt <= ref_debt - 1;
            end
            3'b011: begin                                                               // ACTIVATE
                if (!usable) bad("an ACTIVATE before the mode registers");
                if (open[ctl_ba_i] && !(free_t[ctl_ba_i] != 0 && t >= free_t[ctl_ba_i])) bad("an ACTIVATE on an open bank");
                if (act_t[ctl_ba_i] != 0 && t - act_t[ctl_ba_i] < TRC) bad("an ACTIVATE before tRC");
                if (anyact_t != 0 && t - anyact_t < TRRD) bad("an ACTIVATE before tRRD");
                anyact_t <= t;
                open[ctl_ba_i] <= 1'b1; row[ctl_ba_i] <= ctl_a_i; act_t[ctl_ba_i] <= t; free_t[ctl_ba_i] <= 0;
            end
            3'b101, 3'b100: begin                                                       // READ, WRITE
                if (!open[ctl_ba_i] || free_t[ctl_ba_i] != 0) bad("a READ or WRITE on a bank that is not open");
                if (t - act_t[ctl_ba_i] < 1) bad("a READ or WRITE before tRCD");
                if (!ctl_a_i[10]) bad("a READ or WRITE that leaves its row open");
                if (row[ctl_ba_i][15:10] != 0) bad("a row the model does not keep");
                if (rd_t != 0 && t - rd_t < 2 && !cmd[0]) bad("WRITE after READ under tCCD");
                if (wr_t != 0 && t - wr_t < 2) bad("a READ or WRITE under tCCD after a WRITE");
                if (cmd[0]) begin
                    if (!ctl_rden_i) bad("a READ without the read enable");
                    if (rd_t != 0 && t - rd_t < 2) bad("READ to READ under tCCD");
                    if (rd_t != 0 && t - rd_t < min_rd_gap) min_rd_gap <= t - rd_t;
                    if (wr_t != 0 && t - wr_t < TWTR) bad("a READ under tWTR after a WRITE");
                    rd_t <= t; reads <= reads + 1;
                    pipe_d[0] <= mem[at] ^ ({64{lane0_ok ? 16'h0000 : 16'h00ff}} | {64{lane1_ok ? 16'h0000 : 16'hff00}}) ^ 128'd0;
                    pipe_v[0] <= 1'b1;
                    sts_burstdet_o <= {cfg_rd_gate1_i >= 3'd2 && cfg_rd_gate1_i <= 3'd4, cfg_rd_gate0_i >= 3'd2 && cfg_rd_gate0_i <= 3'd4};
                    free_t[ctl_ba_i] <= t + 3;                  // tRTP 2, tRP 1
                end else begin
                    if (!ctl_wren_i) bad("a WRITE without its data");
                    if (rd_t != 0 && t - rd_t < TRTW) bad("a WRITE too soon after a READ");
                    wr_t <= t;
                    if (ctl_wmask_i != 16'd0) bad("a masked write (the real PHY's never worked)");
                    mem[at] <= (cfg_wr_delay_i == 3'd4) ? ctl_wdata_i : {ctl_wdata_i[111:0], 16'hbad0}; writes <= writes + 1;
                    free_t[ctl_ba_i] <= t + 9;                  // CWL 3, the burst 2, write recovery 3, tRP 1
                end
            end
            default: ;
            endcase
        end
        // nine owed is one too many: counted (the training holds them back on purpose, the bench knows when), and forgiven
        if (usable && t % REFI == 0 && !(ctl_cke_i && !ctl_cs_n_i && cmd[2:0] == 3'b001)) begin
            if (ref_debt == 8) begin ref_held <= ref_held + 1; ref_debt <= 0; end
            else begin ref_debt <= ref_debt + 1; if (ref_debt + 1 > max_debt) max_debt <= ref_debt + 1; end
        end
    end
    wire _unused = &{1'b0, ddrdel_i, pause_i, phy_rst_i};
endmodule
`default_nettype wire
