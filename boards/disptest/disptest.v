/*
 * mach68 -- a display test: a test card in the timings the machines' pictures
 * are to be sent in, so they can be tried on real monitors before the
 * machines' displays change (docs/display.md).
 *
 * The pixel clock is 7/8 of the ST's master clock (28.075 MHz), locked to
 * it: a display line is then 7/8 of the ST's, a whole number of clocks at
 * both rates (889 at 60 Hz, 896 at 50 Hz), every line the same. (The first
 * test, at 4/5, had lines of 812 and 813 clocks: a monitor refused them.)
 *
 * The modes, ten seconds or so each, in turn (the LED shows the low bit):
 *
 *   1  60 Hz colour, 640 x 480's shape: 526 lines of 889, 711 x 480 shown
 *   2  50 Hz colour, 640 x 480's shape: 626 lines of 896, 717 x 480 shown
 *   3  50 Hz colour, 720 x 576's shape: 626 lines of 896, 747 x 576 shown
 *
 * (The porches are 640 x 480's and 720 x 576's, scaled by the line's length.)
 *
 * In each: the shown area is the ST's border (blue) with a red line at its
 * very edge, all round; the ST's picture, 640 x 400, is grey with a grid of
 * 40 pixels, a white frame and a cross in the middle; the mode's number as
 * white squares at its top left. A monitor that shows the red line on all
 * four sides, filling the screen, takes the mode.
 */
`default_nettype none

module disptest #(parameter FRAMES = 600) (
    input  wire        clk,             // the pixel clock
    output reg  [7:0]  r,
    output reg  [7:0]  g,
    output reg  [7:0]  b,
    output reg         de,
    output reg         hsync,
    output reg         vsync,
    output wire [1:0]  mode_o
);
    reg  [1:0]  mode = 2'd0;
    assign mode_o = mode;

    // the mode's numbers
    reg  [10:0] L0;   reg [2:0] fr;     // a line: L0 + fr/5 clocks on average
    reg  [9:0]  NL;                     // lines a frame
    reg  [10:0] HA, HB, HS;             // shown, back porch, sync (clocks)
    reg  [9:0]  VA, VB, VS;             // shown, back porch, sync (lines)
    reg  [10:0] PX;  reg [9:0] PY;      // the picture's place in the shown area
    always @* begin
        case (mode)
        2'd0: begin L0 = 889; fr = 3'd0; NL = 526; HA = 711; HB = 53; HS = 107; VA = 480; VB = 33; VS = 2; PX = 35; PY = 40; end
        2'd1: begin L0 = 896; fr = 3'd0; NL = 626; HA = 717; HB = 54; HS = 108; VA = 480; VB = 33; VS = 2; PX = 38; PY = 40; end
        default: begin L0 = 896; fr = 3'd0; NL = 626; HA = 747; HB = 71; HS = 66;  VA = 576; VB = 39; VS = 5; PX = 53; PY = 88; end
        endcase
    end

    reg  [10:0] x = 11'd0, len = 11'd889;
    reg  [9:0]  y = 10'd0;
    reg  [3:0]  acc = 4'd0;
    reg  [9:0]  frames = 10'd0;
    wire [3:0]  acc_n = acc + {1'b0, fr};
    always @(posedge clk) begin
        if (x == len - 11'd1) begin
            x <= 11'd0;
            // the next line's length: one more when the fifths add up to one
            if (acc_n >= 4'd5) begin acc <= acc_n - 4'd5; len <= L0 + 11'd1; end
            else begin acc <= acc_n; len <= L0; end
            if (y == NL - 10'd1) begin
                y <= 10'd0;
                if (frames == FRAMES - 1) begin frames <= 10'd0; mode <= mode == 2'd2 ? 2'd0 : mode + 2'd1; end
                else frames <= frames + 10'd1;
            end else y <= y + 10'd1;
        end else x <= x + 11'd1;
    end

    // the card
    wire        hact = x < HA, vact = y < VA;
    wire [10:0] px = x - PX;
    wire [9:0]  py = y - PY;
    wire        pic = x >= PX && x < PX + 11'd640 && y >= PY && y < PY + 10'd400;
    wire        rim = x == 11'd0 || x == HA - 11'd1 || y == 10'd0 || y == VA - 10'd1;
    wire        frame = px == 11'd0 || px == 11'd639 || py == 10'd0 || py == 10'd399;
    reg  [5:0]  gx = 6'd0, gy = 6'd0;   // the grid: counts of 40 across and down the picture
    always @(posedge clk) begin
        gx <= (x == PX - 11'd1 || gx == 6'd39) ? 6'd0 : gx + 6'd1;
        if (x == len - 11'd1) gy <= (y == PY - 10'd1 || gy == 6'd39) ? 6'd0 : gy + 6'd1;
    end
    wire        grid = gx == 6'd0 || gy == 6'd0;
    wire        cross = (px == 11'd320 && py >= 10'd180 && py < 10'd220) || (py == 10'd200 && px >= 11'd300 && px < 11'd340);
    // the mode's number: squares of 16 at (20 + 24k, 20), k <= mode
    wire        sq = py >= 10'd20 && py < 10'd36 && ((px >= 11'd20 && px < 11'd36) || (mode >= 2'd1 && px >= 11'd44 && px < 11'd60)
                     || (mode >= 2'd2 && px >= 11'd68 && px < 11'd84));
    wire        hs_n = x >= len - HB - HS && x < len - HB;
    wire        vs_n = y >= NL - VB - VS && y < NL - VB;
    always @(posedge clk) begin
        de <= hact && vact;
        hsync <= !hs_n; vsync <= !vs_n;                 // low when active, as both standards have them
        if (!(hact && vact))         {r, g, b} <= 24'h000000;
        else if (rim)                {r, g, b} <= 24'hff0000;
        else if (!pic)               {r, g, b} <= 24'h2040a0;
        else if (frame || cross || sq) {r, g, b} <= 24'hffffff;
        else if (grid)               {r, g, b} <= 24'h808080;
        else                         {r, g, b} <= 24'h303030;
    end
endmodule

`default_nettype wire
