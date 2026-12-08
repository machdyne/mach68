/*
 * mach68 -- the Atari ST's board top for the Lakritz (ECP5 25F, SDRAM; pins
 * in boards/lakritz.lpf): the system of boards/st/st_board.v, the PLLs, the
 * DVI output cells, the SDRAM's pins, the card, the two USB ports.
 * USB here is the small kind (shell/rtl/sh_hid2.v: a low-speed keyboard,
 * mouse or pad a port, no hubs): Zeitlos's controller does not fit the 25F
 * beside the ST.
 *
 * The pixel clock is the ST's master clock: 48 MHz to 150.4 MHz, then to the
 * bit clock of 160.42 MHz and a fifth of it, 32.0851 MHz (+10.8 parts in a
 * million against the PAL ST's 32.084988 MHz; docs/timing.md).
 *
 * NOT RUN ON A BOARD.
 * Sources: ECP5-PLL; mach65's boards/nes/top.v (the DVI output cells, the
 * SDRAM's clock inverted, after Mach86 and Zeitlos).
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
    input  wire SD_DAT1,            // the card's two other data lines: not used in SPI mode
    input  wire SD_DAT2,
    inout  wire [1:0] usb_host_dp,
    inout  wire [1:0] usb_host_dm,
    output wire [12:0] sdram_a,
    output wire [1:0]  sdram_ba,
    output wire        sdram_cs_n,
    output wire        sdram_cke,
    output wire        sdram_ras_n,
    output wire        sdram_cas_n,
    output wire        sdram_we_n,
    output wire [1:0]  sdram_dm,
    inout  wire [15:0] sdram_dq,
    output wire        sdram_clock
);
    wire bclk, pclk, locked, mid, lock1, lock2;
    sh_pll_ecp5 #(.IDIV(15), .FB(47), .OP(4), .PIXEL(0)) pll1 (.clkin(CLK_48), .bclk(mid), .pclk(), .locked(lock1));
    sh_pll_ecp5 #(.IDIV(15), .FB(16), .OP(4), .PIXEL(1)) pll2 (.clkin(mid), .bclk(bclk), .pclk(pclk), .locked(lock2));
    assign locked = lock1 & lock2;

    wire [1:0]  t_r, t_g, t_b, t_c;
    wire [15:0] m_dq_o, m_dq_i;
    wire        m_dq_oe;
    st_board #(.CLK_HZ(32085333), .CPU_HZ(8021333), .USB_HOST(2)) sys (
        .pclk(pclk), .bclk(bclk), .locked(locked), .menu_key(1'b0),
        .clk48(CLK_48), .usb_dp(usb_host_dp), .usb_dm(usb_host_dm),
        .tmds_r(t_r), .tmds_g(t_g), .tmds_b(t_b), .tmds_c(t_c), .led(LED_B),
        .sd_ss(SD_SS), .sd_sck(SD_SCK), .sd_mosi(SD_MOSI), .sd_miso(SD_MISO),
        .sd_cke(sdram_cke), .sd_cs_n(sdram_cs_n), .sd_ras_n(sdram_ras_n), .sd_cas_n(sdram_cas_n), .sd_we_n(sdram_we_n),
        .sd_ba(sdram_ba), .sd_a(sdram_a), .sd_dm(sdram_dm), .sd_dq_o(m_dq_o), .sd_dq_oe(m_dq_oe), .sd_dq_i(m_dq_i),
        .vr(), .vg(), .vb(), .vde(), .vhs(), .vvs(), .running(), .show_text(), .t(), .cpu_boundary()
    );
    assign sdram_clock = ~pclk;
    assign sdram_dq = m_dq_oe ? m_dq_o : 16'hzzzz;
    assign m_dq_i = sdram_dq;
    wire _unused = &{1'b0, SD_DAT1, SD_DAT2};

    ODDRX1F o_c (.D0(t_c[0]), .D1(t_c[1]), .SCLK(bclk), .RST(1'b0), .Q(DDMI_CK_P));
    ODDRX1F o_0 (.D0(t_b[0]), .D1(t_b[1]), .SCLK(bclk), .RST(1'b0), .Q(DDMI_D0_P));
    ODDRX1F o_1 (.D0(t_g[0]), .D1(t_g[1]), .SCLK(bclk), .RST(1'b0), .Q(DDMI_D1_P));
    ODDRX1F o_2 (.D0(t_r[0]), .D1(t_r[1]), .SCLK(bclk), .RST(1'b0), .Q(DDMI_D2_P));
endmodule
`default_nettype wire
