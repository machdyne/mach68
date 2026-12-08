// mach68 -- the ST with its memory and its display: rtl/st/st.v,
// rtl/st/st_mem.v and rtl/st/st_disp.v, and the host's port into the SDRAM
// (to load the ROM, and for the disk's sectors).
//
// The ST is held in reset while the SDRAM starts and while `hold` is high (the
// host loads the ROM then), and let go at a CLK of st_mem's period chosen so
// that the ST's periods are st_mem's: its CPU comes out of reset in a fixed
// number of clocks, and so its first bus event, and its clock t, in a fixed
// place. sim/st_vl.cpp checks it (phase_err).

`default_nettype none

module st_sys #(parameter HZ = 8021247, parameter [3:0] K0 = 4'd10, parameter [13:0] WAIT = 14'd6500,
                // 1: the 68000 waits from a floppy request (hreq) to the host's hdone (on a board: the
                // host takes about 270 us a sector); 0: the host is done at once (the benches)
                parameter HOST_WAIT = 0) (
    input  wire        clk,
    input  wire        rst,
    input  wire        hold,
    output wire        mem_ready,
    output wire        phase_err,
    output reg         running,
    input  wire        mono,
    input  wire [1:0]  bank0, bank1,
    input  wire        rom_e0,
    // the host's port
    input  wire        i_req,
    input  wire        i_we,
    input  wire [1:0]  i_be,
    input  wire [23:0] i_wa,
    input  wire [15:0] i_wd,
    output wire [15:0] i_q,
    output wire        i_done,
    // the SDRAM
    output wire        sd_cke, sd_cs_n, sd_ras_n, sd_cas_n, sd_we_n,
    output wire [1:0]  sd_ba,
    output wire [12:0] sd_a,
    output wire [1:0]  sd_dm,
    output wire [15:0] sd_dq_o,
    output wire        sd_dq_oe,
    input  wire [15:0] sd_dq_i,
    // the ST's own
    input  wire        kb_rx_v,
    input  wire [7:0]  kb_rx_d,
    output wire        kb_tx_v,
    output wire [7:0]  kb_tx_d,
    input  wire [1:0]  d_present, d_disk, d_wprot,
    input  wire [3:0]  d_spt0, d_spt1,
    input  wire [1:0]  d_sides0, d_sides1,
    input  wire [7:0]  d_tracks0, d_tracks1,
    output wire        hreq,
    output wire [1:0]  hop,
    output wire        hdrive,
    output wire [31:0] hoff,
    output wire [23:0] haddr,
    input  wire        hdone,
    output wire [3:0]  memconf,
    output wire [7:0]  hid0, hid1,
    output wire        vo_en,
    output wire [9:0]  vo_x,
    output wire [8:0]  vo_y,
    output wire [2:0]  vo_n,
    output wire        vo_wide, vo_dbl,
    output wire [95:0] vo_c,
    // the picture for the DVI encoder (rtl/st/st_disp.v), at the display's clock (7/8 of CLK)
    input  wire        vclk,
    output wire [7:0]  dv_r, dv_g, dv_b,
    output wire        dv_de, dv_hs, dv_vs,
    input  wire        ov_show, ov_on, ov_hl,
    output wire [9:0]  ov_x,
    output wire [8:0]  ov_y,
    output wire        frame, chips_reset,
    output wire [63:0] t, t_evend,
    output wire        tick,
    output wire        cpu_boundary
);

wire [3:0] kpos;
reg hwait = 1'b0;
always @(posedge clk)
    if (rst || !running || HOST_WAIT == 0) hwait <= 1'b0;
    else if (hreq) hwait <= 1'b1;
    else if (hdone) hwait <= 1'b0;
initial running = 1'b0;
always @(posedge clk)
    if (rst || !mem_ready || hold) running <= 1'b0;
    else if (kpos == K0) running <= 1'b1;

wire vl_start; wire [9:0] vl_line, vl_len, vl_df; wire [23:0] vl_bc;
wire m_pstart, m_req, m_we, m_qv, v_req; wire [1:0] m_be; wire [23:0] m_wa, v_wa; wire [15:0] m_wd, m_q, v_q;

st_mem #(.WAIT(WAIT)) mem (
    .clk(clk), .rst(rst), .ready(mem_ready), .kpos(kpos), .pstart(m_pstart), .phase_err(phase_err),
    .c_req(m_req), .c_we(m_we), .c_be(m_be), .c_wa(m_wa), .c_wd(m_wd), .c_q(m_q), .c_qv(m_qv),
    .v_req(v_req), .v_wa(v_wa), .v_q(v_q),
    .i_req(i_req), .i_we(i_we), .i_be(i_be), .i_wa(i_wa), .i_wd(i_wd), .i_q(i_q), .i_done(i_done),
    .sd_cke(sd_cke), .sd_cs_n(sd_cs_n), .sd_ras_n(sd_ras_n), .sd_cas_n(sd_cas_n), .sd_we_n(sd_we_n),
    .sd_ba(sd_ba), .sd_a(sd_a), .sd_dm(sd_dm), .sd_dq_o(sd_dq_o), .sd_dq_oe(sd_dq_oe), .sd_dq_i(sd_dq_i)
);

st #(.HZ(HZ)) top (
    .clk(clk), .rst(!running), .mono(mono), .bank0(bank0), .bank1(bank1), .rom_e0(rom_e0), .cpu_hold(hwait), .memconf_o(memconf),
    .m_pstart(m_pstart), .m_req(m_req), .m_we(m_we), .m_be(m_be), .m_wa(m_wa), .m_wd(m_wd), .m_q(m_q), .m_qv(m_qv),
    .v_req(v_req), .v_wa(v_wa), .v_q(v_q),
    .kb_rx_v(kb_rx_v), .kb_rx_d(kb_rx_d), .kb_tx_v(kb_tx_v), .kb_tx_d(kb_tx_d),
    .d_present(d_present), .d_disk(d_disk), .d_wprot(d_wprot), .d_spt0(d_spt0), .d_spt1(d_spt1),
    .d_sides0(d_sides0), .d_sides1(d_sides1), .d_tracks0(d_tracks0), .d_tracks1(d_tracks1),
    .hreq(hreq), .hop(hop), .hdrive(hdrive), .hoff(hoff), .haddr(haddr), .hid0(hid0), .hid1(hid1),
    .vo_en(vo_en), .vo_x(vo_x), .vo_y(vo_y), .vo_n(vo_n), .vo_wide(vo_wide), .vo_dbl(vo_dbl), .vo_c(vo_c),
    .vl_start(vl_start), .vl_line(vl_line), .vl_len(vl_len), .vl_df(vl_df), .vl_bc(vl_bc),
    .frame(frame), .chips_reset(chips_reset), .t(t), .t_evend(t_evend), .tick_o(tick), .cpu_boundary(cpu_boundary)
);

st_disp disp (
    .clk(clk), .rst(rst), .vclk(vclk), .vo_en(vo_en), .vo_x(vo_x), .vo_n(vo_n), .vo_wide(vo_wide), .vo_c(vo_c),
    .vl_start(vl_start), .vl_line(vl_line), .vl_len(vl_len), .vl_df(vl_df), .vl_bc(vl_bc),
    .ov_show(ov_show), .ov_x(ov_x), .ov_y(ov_y), .ov_on(ov_on), .ov_hl(ov_hl),
    .r(dv_r), .g(dv_g), .b(dv_b), .de(dv_de), .hsync(dv_hs), .vsync(dv_vs)
);

endmodule

`default_nettype wire
