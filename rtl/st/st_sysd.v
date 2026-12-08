// mach68 -- the ST with its memory in DDR3 and its display: rtl/st/st.v,
// rtl/st/st_ddr3.v, Zeitlos's DDR3 controller and PHY (ddr3_m65.v; in the
// benches the PHY is sim/ddr3_phy_model.v), rtl/st/st_disp.v. The same machine
// as st_sys.v (which has SDRAM), the same ports for the ST and its host, and
// the DDR3 side's own: its clocks and pins, and the slow way to the memory for
// the I/O processor while the ST is held (training, loading the ROM).
//
// The ST is held in reset while `hold` is high; then the engine takes the
// PHY and counts its periods from kp, and the ST is let go at kp = K0, so that
// its periods begin at kp = 0 (phase_err, for the benches, says if not).

`default_nettype none

module st_sysd #(parameter HZ = 8021247, parameter [3:0] K0 = 4'd10, parameter INIT_DIV = 1, parameter RD_LAT = 15,
                // 1: the 68000 waits from a floppy request (hreq) to the host's hdone (on a board: the
                // host takes about 270 us a sector); 0: the host is done at once (the benches)
                parameter HOST_WAIT = 0) (
    input  wire        clk,
    input  wire        rst,
    input  wire        hold,
    output wire        mem_ready,           // the controller has started the DRAM
    output reg         phase_err,
    output wire        mem_late,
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
    // the slow way (the I/O processor, while the ST is held): see st_ddr3.v
    input  wire        s_req,
    input  wire        s_reg,
    input  wire        s_we,
    input  wire [26:0] s_addr,
    input  wire [31:0] s_wdata,
    input  wire [3:0]  s_sel,
    output wire        s_ack,
    output wire [31:0] s_rdata,
    // the DDR3 side: clocks from the board (rtl: Zeitlos's ddr3_phy_init through the board top)
    input  wire        dclk,                // 64.17 MHz, the controller's and the engine's
    input  wire        drst,
    input  wire        eclk,                // 128.34 MHz
    input  wire        ddrdel, pause, phy_rst, phy_ready, pll_locked,
    output wire [15:0] ddr3_a,
    output wire [2:0]  ddr3_ba,
    output wire        ddr3_ras_n, ddr3_cas_n, ddr3_we_n, ddr3_cs_n, ddr3_cke, ddr3_odt, ddr3_reset_n,
    output wire [1:0]  ddr3_dm,
    inout  wire [15:0] ddr3_dq,
    inout  wire [1:0]  ddr3_dqs_p,
    output wire        ddr3_clk_p,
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
wire fast_ok;
reg hwait = 1'b0;
always @(posedge clk)
    if (rst || !running || HOST_WAIT == 0) hwait <= 1'b0;
    else if (hreq) hwait <= 1'b1;
    else if (hdone) hwait <= 1'b0;
initial running = 1'b0;
always @(posedge clk)
    if (rst || !fast_ok || hold) running <= 1'b0;
    else if (kpos == K0) running <= 1'b1;
initial phase_err = 1'b0;
always @(posedge clk) if (rst) phase_err <= 1'b0; else if (m_pstart && kpos != 4'd0) phase_err <= 1'b1;

wire vl_start; wire [9:0] vl_line, vl_len, vl_df; wire [23:0] vl_bc;
wire m_pstart, m_req, m_we, v_req; wire [1:0] m_be; wire [23:0] m_wa, v_wa; wire [15:0] m_wd, m_q, v_q;
wire md_req, md_we, v_fetch; wire [1:0] md_be; wire [23:0] md_wa; wire [15:0] md_wd; wire [21:0] v_next;
// the DDR3 side's wires between the engine and Zeitlos's subsystem
wire [26:0] wb_adr; wire [31:0] wb_dat_w, wb_dat_r; wire wb_we, wb_stb, wb_ack; wire [3:0] wb_sel;
wire [1:0] reg_adr; wire [31:0] reg_dat_w, reg_dat_r; wire reg_we, reg_stb, reg_ack;
wire eng_own, eng_rden, eng_wren, eng_rvalid, init_done; wire [3:0] eng_cmd; wire [15:0] eng_a; wire [2:0] eng_ba;
wire [127:0] eng_wdata, eng_rdata;
assign mem_ready = init_done;

st_ddr3 #(.RD_LAT(RD_LAT)) mem (
    .pclk(clk), .prst(rst), .fast_want(!hold), .fast_ok(fast_ok), .kp(kpos),
    .c_req(md_req), .c_we(md_we), .c_be(md_be), .c_wa(md_wa), .c_wd(md_wd), .c_q(m_q),
    .v_wa({v_req && v_fetch, v_wa[20:0]}), .v_nx(v_next), .v_q(v_q),
    .i_req(i_req), .i_we(i_we), .i_be(i_be), .i_wa(i_wa), .i_wd(i_wd), .i_q(i_q), .i_done(i_done),
    .s_req(s_req), .s_reg(s_reg), .s_we(s_we), .s_addr(s_addr), .s_wdata(s_wdata), .s_sel(s_sel), .s_ack(s_ack), .s_rdata(s_rdata),
    .late_o(mem_late),
    .clk(dclk), .rst(drst),
    .wb_adr(wb_adr), .wb_dat_w(wb_dat_w), .wb_dat_r(wb_dat_r), .wb_we(wb_we), .wb_sel(wb_sel), .wb_stb(wb_stb), .wb_ack(wb_ack),
    .reg_adr(reg_adr), .reg_dat_w(reg_dat_w), .reg_dat_r(reg_dat_r), .reg_we(reg_we), .reg_stb(reg_stb), .reg_ack(reg_ack),
    .eng_own(eng_own), .eng_cmd(eng_cmd), .eng_a(eng_a), .eng_ba(eng_ba), .eng_rden(eng_rden), .eng_wren(eng_wren), .eng_wdata(eng_wdata),
    .eng_rvalid(eng_rvalid), .eng_rdata(eng_rdata), .init_done(init_done)
);

ddr3_m65 #(.CLK_MHZ(64), .INIT_DIV(INIT_DIV)) dram (
    .clk_i(dclk), .rst_i(drst), .eclk_i(eclk), .ddrdel_i(ddrdel), .pause_i(pause), .phy_rst_i(phy_rst),
    .phy_ready_i(phy_ready), .pll_locked_i(pll_locked),
    .wb_adr_i(wb_adr), .wb_dat_i(wb_dat_w), .wb_dat_o(wb_dat_r), .wb_we_i(wb_we), .wb_sel_i(wb_sel),
    .wb_stb_i(wb_stb), .wb_cyc_i(wb_stb), .wb_ack_o(wb_ack),
    .eng_own_i(eng_own), .eng_cmd_i(eng_cmd), .eng_a_i(eng_a), .eng_ba_i(eng_ba), .eng_rden_i(eng_rden),
    .eng_wren_i(eng_wren), .eng_wdata_i(eng_wdata), .eng_rvalid_o(eng_rvalid), .eng_rdata_o(eng_rdata), .init_done_o(init_done),
    .reg_adr_i(reg_adr), .reg_dat_i(reg_dat_w), .reg_dat_o(reg_dat_r), .reg_we_i(reg_we), .reg_stb_i(reg_stb), .reg_cyc_i(reg_stb), .reg_ack_o(reg_ack),
    .ddr3_a(ddr3_a), .ddr3_ba(ddr3_ba), .ddr3_ras_n(ddr3_ras_n), .ddr3_cas_n(ddr3_cas_n), .ddr3_we_n(ddr3_we_n),
    .ddr3_cs_n(ddr3_cs_n), .ddr3_cke(ddr3_cke), .ddr3_odt(ddr3_odt), .ddr3_reset_n(ddr3_reset_n),
    .ddr3_dm(ddr3_dm), .ddr3_dq(ddr3_dq), .ddr3_dqs_p(ddr3_dqs_p), .ddr3_clk_p(ddr3_clk_p)
);

st #(.HZ(HZ), .MEM_DIRECT(1)) top (
    .clk(clk), .rst(!running), .mono(mono), .bank0(bank0), .bank1(bank1), .rom_e0(rom_e0), .cpu_hold(hwait), .memconf_o(memconf),
    .m_pstart(m_pstart), .m_req(m_req), .m_we(m_we), .m_be(m_be), .m_wa(m_wa), .m_wd(m_wd), .m_q(m_q), .m_qv(1'b0),
    .v_req(v_req), .v_wa(v_wa), .v_q(v_q),
    .md_req(md_req), .md_we(md_we), .md_be(md_be), .md_wa(md_wa), .md_wd(md_wd), .v_next(v_next), .v_fetch(v_fetch),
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
