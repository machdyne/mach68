/*
 * mach68 -- the Amiga's clocks on a board with only the 48 MHz in (the
 * Lakritz's 25F): one PLL, 48 MHz / 11 x 13 x 10, VCO 567.27 MHz:
 *
 *   /10  56.727 MHz  mclk, the SDRAM's side (twice the master clock); the feedback
 *   /20  28.364 MHz  the master clock (the PAL A500's 28.375 less 400 parts in a
 *                    million), the display's pixel clock too
 *   /4   141.82 MHz  the display's bit clock (five times the pixel clock)
 *
 * All three start on the same VCO cycle (the same coarse phase), so the
 * master clock's rising edges are mclk's and the bit clock's
 * (rtl/amiga/amiga_mem.v relies on the first).
 *
 * Sources: ECP5-PLL (the limits: phase detector 3.125 to 400 MHz, VCO 400
 * to 800 MHz); the loop filter's settings are Mach86's and Zeitlos's.
 */
`default_nettype none
module amiga_clk_lakritz (
    input  wire CLK_48,
    output wire pclk,                   // the master clock
    output wire mclk,                   // twice it
    output wire bclk,                   // the display's bit clock
    output wire locked
);
    (* ICP_CURRENT="12" *) (* LPF_RESISTOR="8" *)
    (* MFG_ENABLE_FILTEROPAMP="1" *) (* MFG_GMCREF_SEL="2" *)
    EHXPLLL #(
        .PLLRST_ENA("DISABLED"), .INTFB_WAKE("DISABLED"), .STDBY_ENABLE("DISABLED"), .DPHASE_SOURCE("DISABLED"),
        .OUTDIVIDER_MUXA("DIVA"), .OUTDIVIDER_MUXB("DIVB"), .OUTDIVIDER_MUXC("DIVC"), .OUTDIVIDER_MUXD("DIVD"),
        .CLKI_DIV(11),
        .CLKOP_ENABLE("ENABLED"),  .CLKOP_DIV(10), .CLKOP_CPHASE(3), .CLKOP_FPHASE(0),      // 56.73: mclk, the feedback
        .CLKOS_ENABLE("ENABLED"),  .CLKOS_DIV(20), .CLKOS_CPHASE(3), .CLKOS_FPHASE(0),      // 28.36: the master clock
        .CLKOS2_ENABLE("ENABLED"), .CLKOS2_DIV(4), .CLKOS2_CPHASE(3), .CLKOS2_FPHASE(0),    // 141.8: the bit clock
        .CLKOS3_ENABLE("DISABLED"), .CLKOS3_DIV(1), .CLKOS3_CPHASE(0), .CLKOS3_FPHASE(0),
        .FEEDBK_PATH("CLKOP"), .CLKFB_DIV(13)
    ) pll (
        .RST(1'b0), .STDBY(1'b0), .CLKI(CLK_48), .CLKFB(mclk),
        .CLKOP(mclk), .CLKOS(pclk), .CLKOS2(bclk), .CLKOS3(), .LOCK(locked),
        .PHASESEL1(1'b0), .PHASESEL0(1'b0), .PHASEDIR(1'b0), .PHASESTEP(1'b0), .PHASELOADREG(1'b0),
        .PLLWAKESYNC(1'b0), .ENCLKOP(1'b0), .ENCLKOS(1'b0), .ENCLKOS2(1'b0), .ENCLKOS3(1'b0), .INTLOCK(), .REFCLK()
    );
endmodule
`default_nettype wire
