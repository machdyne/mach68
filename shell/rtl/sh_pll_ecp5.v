/*
 * mach65 shell -- the ECP5's PLL as the display needs it: a bit clock
 * (CLKOP, the feedback) and a fifth of it, the pixel clock (CLKOS),
 * from the same VCO.
 *
 *   bclk = clkin * FB / IDIV        pclk = bclk / 5
 *
 * and the VCO at bclk * OP, which must lie between 400 and 800 MHz
 * (tools/pllfind.py finds the numbers and checks the limits).
 * The loop filter's settings are those Mach86 and Zeitlos use on
 * these boards.
 *
 * Sources: ECP5-PLL.
 */
`default_nettype none
module sh_pll_ecp5 #(
    parameter IDIV = 8,
    parameter FB   = 21,
    parameter OP   = 5,
    parameter PIXEL = 1             // 0: CLKOP only (the first of two PLLs in a row)
) (
    input  wire clkin,
    output wire bclk,
    output wire pclk,
    output wire locked
);
    (* ICP_CURRENT="12" *) (* LPF_RESISTOR="8" *)
    (* MFG_ENABLE_FILTEROPAMP="1" *) (* MFG_GMCREF_SEL="2" *)
    EHXPLLL #(
        .PLLRST_ENA("DISABLED"),
        .INTFB_WAKE("DISABLED"),
        .STDBY_ENABLE("DISABLED"),
        .DPHASE_SOURCE("DISABLED"),
        .OUTDIVIDER_MUXA("DIVA"),
        .OUTDIVIDER_MUXB("DIVB"),
        .OUTDIVIDER_MUXC("DIVC"),
        .OUTDIVIDER_MUXD("DIVD"),
        .CLKI_DIV(IDIV),
        .CLKOP_ENABLE("ENABLED"),
        .CLKOP_DIV(OP),
        .CLKOP_CPHASE(OP / 2),
        .CLKOP_FPHASE(0),
        .CLKOS_ENABLE(PIXEL ? "ENABLED" : "DISABLED"),
        .CLKOS_DIV(OP * 5),
        .CLKOS_CPHASE(OP / 2),
        .CLKOS_FPHASE(0),
        .FEEDBK_PATH("CLKOP"),
        .CLKFB_DIV(FB)
    ) pll_i (
        .RST(1'b0),
        .STDBY(1'b0),
        .CLKI(clkin),
        .CLKOP(bclk),
        .CLKOS(pclk),
        .CLKFB(bclk),
        .CLKINTFB(),
        .PHASESEL0(1'b0),
        .PHASESEL1(1'b0),
        .PHASEDIR(1'b1),
        .PHASESTEP(1'b1),
        .PHASELOADREG(1'b1),
        .PLLWAKESYNC(1'b0),
        .ENCLKOP(1'b0),
        .LOCK(locked)
    );
endmodule
`default_nettype wire
