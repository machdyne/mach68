/*
 * mach65 shell -- the locked display: a machine's lines, each shown
 * twice, in a 640 x 480 picture whose timing is the machine's.
 *
 * The machine is the master of the lines: when it starts a line, the
 * display starts two (of H pixel clocks each) and shows the line the
 * machine has just finished, from a two-line buffer. So every frame
 * the machine makes is shown once, a line late, and a frame that the
 * machine makes shorter is shorter on the display by the same time
 * (the NES's every other frame: one display line of 795 or 796 pixel
 * clocks for 800, in the blanking, two lines before the picture).
 *
 * Horizontally: 640 visible, the machine's dots in it (the NES's 256
 * two pixel clocks each in the middle, black beside them; the 2600's
 * 160 four each, the whole width); front porch 16, sync 96, back porch
 * H - 752. Vertically, in machine lines: 240 of picture,
 * 5 of front porch, 1 of sync, the rest back porch. Syncs are low
 * when active, as 640 x 480 has them.
 *
 * Sources: VESA-DMT (the 640 x 480 timing this departs from),
 * DVI-1.0; docs/timing.md.
 */
`default_nettype none
module sh_video #(
    parameter H = 800,
    // the machine's dots: DSH = log2 of the pixel clocks a dot, from X0, NDOTS of them
    // (the NES: 256 dots of 2 clocks from 64; the 2600: 160 of 4 from 0)
    parameter DSH = 1,
    parameter X0 = 64,
    parameter NDOTS = 256,
    parameter PALETTE_HI = "build/nes_palette_hi.hex",
    parameter PALETTE_LO = "build/nes_palette_lo.hex"
) (
    input  wire        clk,         // the pixel clock
    input  wire        rst,
    // from the machine
    input  wire [8:0]  m_dot,
    input  wire [8:0]  m_line,
    input  wire        pix_stb,
    input  wire [8:0]  pix,
    input  wire [7:0]  pix_x,
    input  wire [7:0]  pix_y,
    // text over the picture (sh_text.v): the pixel that will be shown
    // two clocks from now, and what the text has there
    input  wire        ov_show,
    output wire [9:0]  ov_x,
    output wire [8:0]  ov_y,
    input  wire        ov_on,
    input  wire        ov_hl,
    // to the encoder
    output reg  [7:0]  r,
    output reg  [7:0]  g,
    output reg  [7:0]  b,
    output reg         de,
    output reg         hsync,
    output reg         vsync
);
    // the two lines: the machine writes one while the other is shown
    reg [8:0] lb [0:511];
    reg [8:0] lb_q;
    integer i0;
    initial for (i0 = 0; i0 < 512; i0 = i0 + 1) lb[i0] = 9'd0;

    // the colours, as two ROMs of 12 bits: one of 24 would be a block
    // RAM in its 36-bit mode, which the gate-level simulation's model
    // of the block RAM (from Mach86, proven against boards) lacks
    reg [11:0] prom_hi [0:511];
    reg [11:0] prom_lo [0:511];
    initial $readmemh(PALETTE_HI, prom_hi);
    initial $readmemh(PALETTE_LO, prom_lo);
    reg [23:0] rgb;

    reg        was0;
    reg [11:0] hc;                  // pixel clocks since the machine's line began
    reg [8:0]  ml;                  // that line's number
    wire start = (m_dot == 9'd0) && !was0;

    wire        half = (hc >= H);
    wire [11:0] hx = half ? hc - H : hc;
    wire        vact = (ml >= 9'd1 && ml <= 9'd240);
    wire        hact = (hx < 12'd640);
    wire        win  = (hx >= X0 && hx < X0 + (NDOTS << DSH));
    wire [11:0] wx   = hx - X0;
    wire [11:0] wdot = wx >> DSH;

    // The text's position: a display line is `ml` and which half; text
    // rows are display lines, 0 to 479.
    wire [8:0] mlv = ml - 9'd1;
    assign ov_x = hx[9:0];
    assign ov_y = {mlv[7:0], half};
    // two clocks from position to colour: the line buffer, then the palette
    reg de1, hs1, vs1, win1, de2, hs2, vs2, win2;
    always @(posedge clk) begin
        if (pix_stb) lb[{pix_y[0], pix_x}] <= pix;
        lb_q <= lb[{~ml[0], wdot[7:0]}];
        rgb  <= {prom_hi[lb_q], prom_lo[lb_q]};

        was0 <= (m_dot == 9'd0);
        if (rst) begin hc <= 12'd0; ml <= 9'd0; end
        else if (start) begin hc <= 12'd0; ml <= m_line; end
        else if (hc != 12'hfff) hc <= hc + 12'd1;

        de1 <= vact && hact; win1 <= win;
        hs1 <= !(hx >= 12'd656 && hx < 12'd752);
        vs1 <= !(ml == 9'd246);
        de2 <= de1; win2 <= win1; hs2 <= hs1; vs2 <= vs1;

        de <= de2; hsync <= hs2; vsync <= vs2;
        if (ov_show) {r, g, b} <= !de2 ? 24'd0 : (ov_on ^ ov_hl) ? 24'hf0f0f0 : 24'h101040;
        else {r, g, b} <= (de2 && win2) ? rgb : 24'd0;
    end
endmodule
`default_nettype wire
