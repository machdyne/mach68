/*
 * mach68 -- the ST's clocks on a board with only the 48 MHz in and two
 * PLLs (the Lakritz's 25F), for the display of docs/display.md:
 *
 *   PLL 1: 48 MHz x 5/11, VCO 545.45 MHz: the ST's master clock /17 =
 *          32.0856 MHz (+17.9 parts in a million against the PAL ST's
 *          32.084988), and /2 for PLL 2
 *   PLL 2: x 1/17, VCO 561.50 MHz: the display's bit clock /4 = 140.37 MHz
 *          and its pixel clock /20 = 28.075 MHz, 7/8 of the ST's exactly
 *
 * Sources: ECP5-PLL (the limits: phase detector 3.125 to 400 MHz, VCO 400
 * to 800 MHz); the loop filter's settings are Mach86's and Zeitlos's.
 */
`default_nettype none
module st_clk_lakritz (
    input  wire CLK_48,
    output wire stclk,                  // the ST's master clock
    output wire vclk,                   // the display's pixel clock
    output wire vbclk,                  // its bit clock, five times
    output wire locked
);
    wire fb1, fb2, mid, lock1, lock2;
    (* ICP_CURRENT="12" *) (* LPF_RESISTOR="8" *)
    (* MFG_ENABLE_FILTEROPAMP="1" *) (* MFG_GMCREF_SEL="2" *)
    EHXPLLL #(
        .PLLRST_ENA("DISABLED"), .INTFB_WAKE("DISABLED"), .STDBY_ENABLE("DISABLED"), .DPHASE_SOURCE("DISABLED"),
        .OUTDIVIDER_MUXA("DIVA"), .OUTDIVIDER_MUXB("DIVB"), .OUTDIVIDER_MUXC("DIVC"), .OUTDIVIDER_MUXD("DIVD"),
        .CLKI_DIV(11),
        .CLKOP_ENABLE("ENABLED"),  .CLKOP_DIV(25), .CLKOP_CPHASE(12), .CLKOP_FPHASE(0),     // 21.82: the feedback
        .CLKOS_ENABLE("ENABLED"),  .CLKOS_DIV(17), .CLKOS_CPHASE(8),  .CLKOS_FPHASE(0),     // 32.0856: the ST's
        .CLKOS2_ENABLE("ENABLED"), .CLKOS2_DIV(2), .CLKOS2_CPHASE(1), .CLKOS2_FPHASE(0),    // 272.7: to PLL 2
        .CLKOS3_ENABLE("DISABLED"), .CLKOS3_DIV(1), .CLKOS3_CPHASE(0), .CLKOS3_FPHASE(0),
        .FEEDBK_PATH("CLKOP"), .CLKFB_DIV(5)
    ) pll1 (
        .RST(1'b0), .STDBY(1'b0), .CLKI(CLK_48), .CLKFB(fb1),
        .CLKOP(fb1), .CLKOS(stclk), .CLKOS2(mid), .CLKOS3(), .LOCK(lock1),
        .PHASESEL1(1'b0), .PHASESEL0(1'b0), .PHASEDIR(1'b0), .PHASESTEP(1'b0), .PHASELOADREG(1'b0),
        .PLLWAKESYNC(1'b0), .ENCLKOP(1'b0), .ENCLKOS(1'b0), .ENCLKOS2(1'b0), .ENCLKOS3(1'b0), .INTLOCK(), .REFCLK()
    );
    (* ICP_CURRENT="12" *) (* LPF_RESISTOR="8" *)
    (* MFG_ENABLE_FILTEROPAMP="1" *) (* MFG_GMCREF_SEL="2" *)
    EHXPLLL #(
        .PLLRST_ENA("DISABLED"), .INTFB_WAKE("DISABLED"), .STDBY_ENABLE("DISABLED"), .DPHASE_SOURCE("DISABLED"),
        .OUTDIVIDER_MUXA("DIVA"), .OUTDIVIDER_MUXB("DIVB"), .OUTDIVIDER_MUXC("DIVC"), .OUTDIVIDER_MUXD("DIVD"),
        .CLKI_DIV(17),
        .CLKOP_ENABLE("ENABLED"),  .CLKOP_DIV(35), .CLKOP_CPHASE(17), .CLKOP_FPHASE(0),     // 16.04: the feedback
        .CLKOS_ENABLE("ENABLED"),  .CLKOS_DIV(4),  .CLKOS_CPHASE(2),  .CLKOS_FPHASE(0),     // 140.37: the bit clock
        .CLKOS2_ENABLE("ENABLED"), .CLKOS2_DIV(20), .CLKOS2_CPHASE(2), .CLKOS2_FPHASE(0),   // 28.075: the pixel clock
        .CLKOS3_ENABLE("DISABLED"), .CLKOS3_DIV(1), .CLKOS3_CPHASE(0), .CLKOS3_FPHASE(0),
        .FEEDBK_PATH("CLKOP"), .CLKFB_DIV(1)
    ) pll2 (
        .RST(1'b0), .STDBY(1'b0), .CLKI(mid), .CLKFB(fb2),
        .CLKOP(fb2), .CLKOS(vbclk), .CLKOS2(vclk), .CLKOS3(), .LOCK(lock2),
        .PHASESEL1(1'b0), .PHASESEL0(1'b0), .PHASEDIR(1'b0), .PHASESTEP(1'b0), .PHASELOADREG(1'b0),
        .PLLWAKESYNC(1'b0), .ENCLKOP(1'b0), .ENCLKOS(1'b0), .ENCLKOS2(1'b0), .ENCLKOS3(1'b0), .INTLOCK(), .REFCLK()
    );
    assign locked = lock1 & lock2;
endmodule
`default_nettype wire
