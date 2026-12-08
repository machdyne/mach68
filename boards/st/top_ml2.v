/*
 * mach68 -- the Atari ST's board top for the Mozart with a Sechzig ML2
 * (ECP5 45F, DDR3L; pins in boards/mozart_ml2.lpf): the system of
 * boards/st/st_board.v with its memory in DDR3 (rtl/st/st_sysd.v), the
 * clocks (boards/st/st_clk_ml2.v), the DVI output cells, the card, Zeitlos's
 * USB controller on the two host ports (hubs, low and full speed).
 *
 * NOT RUN ON A BOARD.
 * Sources: mach65's boards/nes/top.v (the DVI output cells, the DDR3's pins).
 */
`default_nettype none
module top (
    input  wire CLK_48,
    output wire LED_B,
    output wire DDMI_CK_P,
    output wire DDMI_D0_P,
    output wire DDMI_D1_P,
    output wire DDMI_D2_P,
    output wire SD_SS,
    output wire SD_SCK,
    output wire SD_MOSI,
    input  wire SD_MISO,
    inout  wire [1:0] usb_host_dp,
    inout  wire [1:0] usb_host_dm,
    output wire [15:0] ddr3_a,
    output wire [2:0]  ddr3_ba,
    output wire        ddr3_ras_n,
    output wire        ddr3_cas_n,
    output wire        ddr3_we_n,
    output wire        ddr3_cs_n,
    output wire        ddr3_cke,
    output wire        ddr3_odt,
    output wire        ddr3_reset_n,
    output wire [1:0]  ddr3_dm,
    inout  wire [15:0] ddr3_dq,
    inout  wire [1:0]  ddr3_dqs_p,
    output wire        ddr3_clk_p,
    output wire        AUD_DIN
);
    wire bclk, vclk, pclk, eclk, dclk, ddrdel, d_pause, phy_rst, phy_ready, locked;
    st_clk_ml2 clocks (
        .clk48(CLK_48), .bclk(bclk), .vclk(vclk), .pclk(pclk), .eclk(eclk), .dclk(dclk), .ddrdel(ddrdel),
        .pause(d_pause), .phy_rst(phy_rst), .phy_ready(phy_ready), .locked(locked));

    wire [1:0] t_r, t_g, t_b, t_c;
    st_board #(.CLK_HZ(32085333), .CPU_HZ(8021333), .MEM_DDR3(1), .USB_HOST(1)) sys (
        .pclk(pclk), .vclk(vclk), .bclk(bclk), .locked(locked), .menu_key(1'b0),
        .clk48(CLK_48), .usb_dp(usb_host_dp), .usb_dm(usb_host_dm),
        .tmds_r(t_r), .tmds_g(t_g), .tmds_b(t_b), .tmds_c(t_c), .led(LED_B),
        .sd_ss(SD_SS), .sd_sck(SD_SCK), .sd_mosi(SD_MOSI), .sd_miso(SD_MISO),
        .sd_cke(), .sd_cs_n(), .sd_ras_n(), .sd_cas_n(), .sd_we_n(), .sd_ba(), .sd_a(), .sd_dm(), .sd_dq_o(), .sd_dq_oe(), .sd_dq_i(16'd0),
        .dclk(dclk), .eclk(eclk), .ddrdel(ddrdel), .d_pause(d_pause), .phy_rst(phy_rst), .phy_ready(phy_ready), .d_locked(locked),
        .ddr3_a(ddr3_a), .ddr3_ba(ddr3_ba), .ddr3_ras_n(ddr3_ras_n), .ddr3_cas_n(ddr3_cas_n), .ddr3_we_n(ddr3_we_n),
        .ddr3_cs_n(ddr3_cs_n), .ddr3_cke(ddr3_cke), .ddr3_odt(ddr3_odt), .ddr3_reset_n(ddr3_reset_n),
        .ddr3_dm(ddr3_dm), .ddr3_dq(ddr3_dq), .ddr3_dqs_p(ddr3_dqs_p), .ddr3_clk_p(ddr3_clk_p), .mem_late(),
        .vr(), .vg(), .vb(), .vde(), .vhs(), .vvs(), .running(), .show_text(), .t(), .cpu_boundary()
    );
    assign AUD_DIN = 1'b0;          // no sound yet

    ODDRX1F o_c (.D0(t_c[0]), .D1(t_c[1]), .SCLK(bclk), .RST(1'b0), .Q(DDMI_CK_P));
    ODDRX1F o_0 (.D0(t_b[0]), .D1(t_b[1]), .SCLK(bclk), .RST(1'b0), .Q(DDMI_D0_P));
    ODDRX1F o_1 (.D0(t_g[0]), .D1(t_g[1]), .SCLK(bclk), .RST(1'b0), .Q(DDMI_D1_P));
    ODDRX1F o_2 (.D0(t_r[0]), .D1(t_r[1]), .SCLK(bclk), .RST(1'b0), .Q(DDMI_D2_P));
endmodule
`default_nettype wire
