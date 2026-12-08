// mach68 -- a harness to measure the gateware ST's size and speed on a board's
// FPGA without its shell (rtl/st/st_sys.v: the ST and its SDRAM controller):
// the SDRAM's data and host inputs come from shift registers
// fed by one pin, and every output is folded into a few registered pins, so
// that nothing is optimised away. Not a design to load (`make synth-st`).

`default_nettype none

module st_pins (
    input  wire       clk,
    input  wire       rst,
    input  wire       din,
    output reg  [7:0] dout
);

reg [127:0] sr;
always @(posedge clk) sr <= {sr[126:0], din};

wire kb_tx_v; wire [7:0] kb_tx_d;
wire hreq; wire [1:0] hop; wire hdrive; wire [31:0] hoff; wire [23:0] haddr; wire [7:0] hid0, hid1;
wire vo_en; wire [9:0] vo_x; wire [8:0] vo_y; wire [2:0] vo_n; wire vo_wide, vo_dbl; wire [95:0] vo_c;
wire frame, chips_reset, tick, bnd; wire [63:0] t, t_evend;
wire mem_ready, phase_err, running, i_done; wire [15:0] i_q;
wire [3:0] memconf; wire [7:0] dv_r, dv_g, dv_b; wire dv_de, dv_hs, dv_vs; wire [9:0] ov_x; wire [8:0] ov_y;
wire sd_cke, sd_cs_n, sd_ras_n, sd_cas_n, sd_we_n, sd_dq_oe; wire [1:0] sd_ba, sd_dm; wire [12:0] sd_a; wire [15:0] sd_dq_o;

st_sys sys (
    .clk(clk), .rst(rst), .hold(sr[100]), .mem_ready(mem_ready), .phase_err(phase_err), .running(running),
    .mono(sr[0]), .bank0(sr[2:1]), .bank1(sr[4:3]), .rom_e0(sr[5]),
    .i_req(sr[101]), .i_we(sr[102]), .i_be(sr[104:103]), .i_wa({sr[127:105], sr[6]}), .i_wd(sr[21:6]), .i_q(i_q), .i_done(i_done),
    .sd_cke(sd_cke), .sd_cs_n(sd_cs_n), .sd_ras_n(sd_ras_n), .sd_cas_n(sd_cas_n), .sd_we_n(sd_we_n),
    .sd_ba(sd_ba), .sd_a(sd_a), .sd_dm(sd_dm), .sd_dq_o(sd_dq_o), .sd_dq_oe(sd_dq_oe), .sd_dq_i(sr[37:22]),
    .kb_rx_v(sr[54]), .kb_rx_d(sr[62:55]), .kb_tx_v(kb_tx_v), .kb_tx_d(kb_tx_d),
    .d_present(sr[64:63]), .d_disk(sr[66:65]), .d_wprot(sr[68:67]), .d_spt0(sr[72:69]), .d_spt1(sr[76:73]),
    .d_sides0(sr[78:77]), .d_sides1(sr[80:79]), .d_tracks0(sr[88:81]), .d_tracks1(sr[96:89]),
    .hreq(hreq), .hop(hop), .hdrive(hdrive), .hoff(hoff), .haddr(haddr), .hid0(hid0), .hid1(hid1),
    .hdone(sr[97]), .memconf(memconf),
    .dv_r(dv_r), .dv_g(dv_g), .dv_b(dv_b), .dv_de(dv_de), .dv_hs(dv_hs), .dv_vs(dv_vs),
    .ov_show(sr[98]), .ov_on(sr[99]), .ov_hl(sr[0]), .ov_x(ov_x), .ov_y(ov_y),
    .vo_en(vo_en), .vo_x(vo_x), .vo_y(vo_y), .vo_n(vo_n), .vo_wide(vo_wide), .vo_dbl(vo_dbl), .vo_c(vo_c),
    .frame(frame), .chips_reset(chips_reset), .t(t), .t_evend(t_evend), .tick(tick), .cpu_boundary(bnd)
);

wire [511:0] all = {memconf, dv_r, dv_g, dv_b, dv_de, dv_hs, dv_vs, ov_x, ov_y, mem_ready, phase_err, running, i_done, i_q, sd_cke, sd_cs_n, sd_ras_n, sd_cas_n, sd_we_n, sd_dq_oe,
                    sd_ba, sd_dm, sd_a, sd_dq_o, kb_tx_v, kb_tx_d,
                    hreq, hop, hdrive, hoff, haddr, hid0, hid1, vo_en, vo_x, vo_y, vo_n, vo_wide, vo_dbl, vo_c,
                    frame, chips_reset, tick, bnd, t[15:0]};
integer i;
reg [7:0] f;
always @* begin f = 8'd0; for (i = 0; i < 512; i = i + 1) f[i % 8] = f[i % 8] ^ all[i]; end
always @(posedge clk) dout <= f;

endmodule

`default_nettype wire
