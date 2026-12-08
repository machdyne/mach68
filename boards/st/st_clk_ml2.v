/*
 * mach68 -- the ST's clocks on the Mozart ML2, from the board's 48 MHz, all
 * from one VCO (641.70 MHz) so that they are locked to each other:
 *
 *   eclk   128.34 MHz   the DDR3's (CLKOP, /5: the output with a way to the
 *                       edge clocks), through ECLKSYNCB
 *   (160.43 MHz         CLKOS, /4: the PLL's feedback, and PLL 3's input)
 *   pclk    32.085 MHz  the ST's master clock (CLKOS2, /20)
 *   dclk    64.17 MHz   the DDR3 side's system clock: CLKDIVF of eclk, as
 *                       Zeitlos's ddr3_clk.v makes it, so the PHY's two
 *                       halves are phase-locked; twice pclk, in one of two
 *                       phases against it (rtl/st/st_ddr3.v does not mind)
 *
 * The first PLL takes 48 MHz to 150.4; the second, from it, /15 to a 10.03
 * MHz reference, x64. +10.6 parts in a million against the PAL ST's
 * 32.084988 MHz. A third makes the display's (docs/display.md) from the
 * 160.43 MHz: /40 to 4.01 MHz, x35, VCO 561.5 MHz:
 *
 *   bclk   140.37 MHz   DVI's bit clock (CLKOP, /4; the feedback)
 *   vclk    28.075 MHz  the display's pixel clock (CLKOS, /20): 7/8 of pclk
 *
 * Zeitlos's ddr3_phy_init (the DDRDLL, and stopping and resetting the edge
 * clock's side while it locks) runs on pclk, which does not stop with eclk.
 *
 * NOT RUN ON A BOARD.
 * Sources: ECP5-PLL, Lattice FPGA-TN-02035 (ECLKSYNCB, CLKDIVF); Zeitlos's
 * ddr3_clk.v (the arrangement).
 */
`default_nettype none
module st_clk_ml2 (
    input  wire clk48,
    output wire bclk,
    output wire vclk,
    output wire pclk,
    output wire eclk,
    output wire dclk,
    output wire ddrdel,
    output wire pause,
    output wire phy_rst,
    output wire phy_ready,
    output wire locked
);
    wire mid, lock1, lock2, lock3, c160, eclk_raw, eclk_stop, eclk_reset;
    sh_pll_ecp5 #(.IDIV(15), .FB(47), .OP(4), .PIXEL(0)) pll1 (.clkin(clk48), .bclk(mid), .pclk(), .locked(lock1));
    (* ICP_CURRENT="12" *) (* LPF_RESISTOR="8" *)
    (* MFG_ENABLE_FILTEROPAMP="1" *) (* MFG_GMCREF_SEL="2" *)
    EHXPLLL #(
        .PLLRST_ENA("DISABLED"), .INTFB_WAKE("DISABLED"), .STDBY_ENABLE("DISABLED"), .DPHASE_SOURCE("DISABLED"),
        .OUTDIVIDER_MUXA("DIVA"), .OUTDIVIDER_MUXB("DIVB"), .OUTDIVIDER_MUXC("DIVC"), .OUTDIVIDER_MUXD("DIVD"),
        .CLKI_DIV(15),
        .CLKOP_ENABLE("ENABLED"),  .CLKOP_DIV(5),   .CLKOP_CPHASE(2),  .CLKOP_FPHASE(0),
        .CLKOS_ENABLE("ENABLED"),  .CLKOS_DIV(4),   .CLKOS_CPHASE(2),  .CLKOS_FPHASE(0),
        .CLKOS2_ENABLE("ENABLED"), .CLKOS2_DIV(20), .CLKOS2_CPHASE(2), .CLKOS2_FPHASE(0),
        .CLKOS3_ENABLE("DISABLED"), .CLKOS3_DIV(5), .CLKOS3_CPHASE(2), .CLKOS3_FPHASE(0),
        .FEEDBK_PATH("CLKOS"), .CLKFB_DIV(16)
    ) pll2 (
        .RST(1'b0), .STDBY(1'b0), .CLKI(mid),
        .CLKOP(eclk_raw), .CLKOS(c160), .CLKOS2(pclk), .CLKOS3(),
        .CLKFB(c160), .CLKINTFB(),
        .PHASESEL0(1'b0), .PHASESEL1(1'b0), .PHASEDIR(1'b1), .PHASESTEP(1'b1), .PHASELOADREG(1'b1),
        .PLLWAKESYNC(1'b0), .ENCLKOP(1'b0), .LOCK(lock2)
    );
    (* ICP_CURRENT="12" *) (* LPF_RESISTOR="8" *)
    (* MFG_ENABLE_FILTEROPAMP="1" *) (* MFG_GMCREF_SEL="2" *)
    EHXPLLL #(
        .PLLRST_ENA("DISABLED"), .INTFB_WAKE("DISABLED"), .STDBY_ENABLE("DISABLED"), .DPHASE_SOURCE("DISABLED"),
        .OUTDIVIDER_MUXA("DIVA"), .OUTDIVIDER_MUXB("DIVB"), .OUTDIVIDER_MUXC("DIVC"), .OUTDIVIDER_MUXD("DIVD"),
        .CLKI_DIV(40),
        .CLKOP_ENABLE("ENABLED"),  .CLKOP_DIV(4),  .CLKOP_CPHASE(2), .CLKOP_FPHASE(0),
        .CLKOS_ENABLE("ENABLED"),  .CLKOS_DIV(20), .CLKOS_CPHASE(2), .CLKOS_FPHASE(0),
        .CLKOS2_ENABLE("DISABLED"), .CLKOS2_DIV(1), .CLKOS2_CPHASE(0), .CLKOS2_FPHASE(0),
        .CLKOS3_ENABLE("DISABLED"), .CLKOS3_DIV(1), .CLKOS3_CPHASE(0), .CLKOS3_FPHASE(0),
        .FEEDBK_PATH("CLKOP"), .CLKFB_DIV(35)
    ) pll3 (
        .RST(1'b0), .STDBY(1'b0), .CLKI(c160), .CLKFB(bclk),
        .CLKOP(bclk), .CLKOS(vclk), .CLKOS2(), .CLKOS3(), .LOCK(lock3),
        .PHASESEL1(1'b0), .PHASESEL0(1'b0), .PHASEDIR(1'b0), .PHASESTEP(1'b0), .PHASELOADREG(1'b0),
        .PLLWAKESYNC(1'b0), .ENCLKOP(1'b0), .ENCLKOS(1'b0), .ENCLKOS2(1'b0), .ENCLKOS3(1'b0), .INTLOCK(), .REFCLK()
    );
    assign locked = lock1 & lock2 & lock3;

    ECLKSYNCB eclksync (.ECLKI(eclk_raw), .STOP(eclk_stop), .ECLKO(eclk));
    CLKDIVF #(.DIV("2.0")) clkdiv (.CLKI(eclk), .RST(eclk_reset), .ALIGNWD(1'b0), .CDIVX(dclk));
    ddr3_phy_init init (
        .clk_i(pclk), .rst_i(~locked), .eclk_i(eclk), .ddrdel_o(ddrdel),
        .eclk_stop_o(eclk_stop), .eclk_reset_o(eclk_reset), .pause_o(pause), .ready_o(phy_ready)
    );
    assign phy_rst = eclk_reset;
endmodule
`default_nettype wire
