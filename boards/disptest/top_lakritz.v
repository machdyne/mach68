/*
 * mach68 -- the display test (disptest.v) on the Lakritz.
 *
 * The clocks are the ST's (boards/st/st_clk_lakritz.v): the display's pixel
 * clock 28.075 MHz, 7/8 of the ST's, and its bit clock.
 *
 * Sources: ECP5-PLL; boards/st/top.v.
 */
`default_nettype none

module top (
    input  wire CLK_48,
    output wire LED_B,
    output wire DDMI_CK_P,
    output wire DDMI_D0_P,
    output wire DDMI_D1_P,
    output wire DDMI_D2_P
);
    wire stclk, vbclk, vpclk, locked;
    st_clk_lakritz clocks (.CLK_48(CLK_48), .stclk(stclk), .vclk(vpclk), .vbclk(vbclk), .locked(locked));
    wire _unused = &{1'b0, stclk};

    wire [7:0] r, g, b;
    wire       de, hs, vs;
    wire [1:0] mode;
    disptest card (.clk(vpclk), .r(r), .g(g), .b(b), .de(de), .hsync(hs), .vsync(vs), .mode_o(mode));
    assign LED_B = mode[0] & locked;

    wire [1:0] t_r, t_g, t_b, t_c;
    m86_dvi dvi (.pclk(vpclk), .bclk(vbclk), .r(r), .g(g), .b(b), .de(de), .hsync(hs), .vsync(vs),
                 .tmds_r(t_r), .tmds_g(t_g), .tmds_b(t_b), .tmds_c(t_c));
    ODDRX1F o_c (.D0(t_c[0]), .D1(t_c[1]), .SCLK(vbclk), .RST(1'b0), .Q(DDMI_CK_P));
    ODDRX1F o_0 (.D0(t_b[0]), .D1(t_b[1]), .SCLK(vbclk), .RST(1'b0), .Q(DDMI_D0_P));
    ODDRX1F o_1 (.D0(t_g[0]), .D1(t_g[1]), .SCLK(vbclk), .RST(1'b0), .Q(DDMI_D1_P));
    ODDRX1F o_2 (.D0(t_r[0]), .D1(t_r[1]), .SCLK(vbclk), .RST(1'b0), .Q(DDMI_D2_P));
endmodule

`default_nettype wire
