// mach68 -- the Amiga's picture for a DVI monitor, in 720 x 576's shape at
// 50 Hz (docs/display.md).
//
// One clock: the machine's master clock (28.375 MHz) is the pixel clock. An
// Amiga line (227 colour clocks, 1,816 CLKs, 908 hires pixels) is two display
// lines of 908 clocks (31.25 kHz), each showing the line's hires pixels one a
// clock; a frame of 313 lines is 626 display lines (49.9 Hz). The display is
// a line late: as the machine starts a line (ln_start), the display starts
// the pair that shows the line it has just finished, from a buffer of two
// lines (block RAM: {half-brite, colour} a pixel, as Denise gives them).
//
//   a display line   908 clocks: shown 720 (hires x 218..937; black past 907, where the Amiga's line ends),
//                    front porch 12, sync 64, back porch 112 (720 shown as 720 x 576 has it, so a monitor
//                    that goes by the mode, not by DE, crops nothing)
//   a display frame  626 lines (624 for an interlaced short field): front porch 5, sync 5, back porch 40,
//                    shown 576 (the Amiga's lines 28..312, then black for the frame's three lines past its end)
//
// The shown area is placed so a standard display window ($81..$1C1 across, lines $2C..$12C) sits in its
// middle: 40 hires pixels of border on either side (the right one's last 30 black), 16 lines above it
// and 16 below (the last 3 black).
//
// While the machine is held (in reset: the shell loads its ROM) no line
// starts; the display runs on by itself in the same shape, so the monitor
// keeps a picture and the shell's text (sh_text.v, over the picture when
// ov_show) is seen. Syncs are low when active.
//
// Sources: CEA-861 (720 x 576 at 50 Hz), DVI-1.0; docs/display.md.

`default_nettype none

module amiga_disp #(
    parameter [9:0] X0 = 10'd218,       // the first hires x shown
    parameter [8:0] Y0 = 9'd28,         // the first Amiga line shown (the frame's shape is counted from Y0 - 25)
    parameter [9:0] SHOWN = 10'd720
) (
    input  wire        clk,
    input  wire        rst,
    // the machine (rtl/amiga/amiga.v)
    input  wire        px_en,
    input  wire [9:0]  px_x,
    input  wire [8:0]  px_y,
    input  wire [12:0] px_c,
    input  wire        ln_start,        // a line starts: ln_v (0 at a frame's first), the frame ln_fl lines long
    input  wire [8:0]  ln_v,
    input  wire [8:0]  ln_fl,
    // the shell's text over the picture (sh_text.v): the pixel shown two clocks later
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

// ---------------------------------------------------------------- the line buffer: two lines of 1,024
// The halves take turns line by line (a frame's last line and the next one's first are both even when
// the frame has 313); a line's last pixels come just after the next line has begun.
reg [12:0] lb [0:2047];
reg        wh;                          // the half of the line begun last (ln_v)
reg [8:0]  wv;
always @(posedge clk) if (px_en) lb[{px_y == wv ? wh : ~wh, px_x}] <= px_c;

// ---------------------------------------------------------------- the display's counters
reg [10:0] hc;                          // in the pair: 0..1815 (the second line from 908)
reg [8:0]  sl;                          // the Amiga line shown
reg [8:0]  vl;                          // the display's own line count: sl - (Y0 - 25), 0..fl-1
reg [8:0]  fl;                          // the frame's lines
always @(posedge clk) begin
    if (rst) begin hc <= 0; sl <= 9'd0; vl <= 9'd0; fl <= 9'd313; wh <= 1'b0; wv <= 9'd0; end
    else if (ln_start) begin
        hc <= 0; fl <= ln_fl; wh <= ~wh; wv <= ln_v;
        sl <= ln_v == 9'd0 ? ln_fl - 9'd1 : ln_v - 9'd1;
        vl <= ln_v >= Y0 - 9'd24 ? ln_v - (Y0 - 9'd24) : ln_v + ln_fl - (Y0 - 9'd24);
    end else if (hc == 11'd1815) begin
        hc <= 0;
        sl <= sl + 9'd1 >= fl ? 9'd0 : sl + 9'd1;
        vl <= vl + 9'd1 >= fl ? 9'd0 : vl + 9'd1;
    end else hc <= hc + 11'd1;
end
wire        half = hc >= 11'd908;
wire [9:0]  c = half ? hc - 11'd908 : hc[9:0];
wire [9:0]  dl = {vl, half};             // the display line: 0..625
wire        h_on = c < SHOWN;
wire        v_on = vl >= 9'd25;
wire [10:0] xa = {1'b0, X0} + {1'b0, c};
wire        pic = xa < 11'd908 && sl >= Y0;  // inside the Amiga's line and frame (else black)
wire        hs = c >= SHOWN + 10'd12 && c < SHOWN + 10'd76;
wire        vs = dl >= 10'd5 && dl < 10'd10;

// the text's position: its 640 x 480 in the middle of the shown area
wire [9:0]  ty = dl - 10'd98;
assign ov_x = c - 10'd40;
assign ov_y = ty[8:0];
wire        t_in = c >= 10'd40 && c < 10'd680 && dl >= 10'd98 && dl < 10'd578;

// ---------------------------------------------------------------- out: the buffer's word a clock later, the text's two
reg [12:0] q; reg on1, on2, hs1, hs2, vs1, vs2; reg show1, tin1, tin2, pic1, pic2;
reg [12:0] q2;
always @(posedge clk) q <= lb[{~wh, xa[9:0]}];
function [7:0] ch; input [3:0] n; input hb; ch = hb ? {1'b0, n, n[3:1]} : {n, n}; endfunction
always @(posedge clk) begin
    on1 <= h_on && v_on; hs1 <= hs; vs1 <= vs; tin1 <= t_in; pic1 <= pic;
    on2 <= on1; hs2 <= hs1; vs2 <= vs1; q2 <= pic1 ? q : 13'd0; tin2 <= tin1; pic2 <= pic1;
    show1 <= ov_show;
    de <= on2; hsync <= !hs2; vsync <= !vs2;
    if (!on2) {r, g, b} <= 24'h000000;
    else if (show1 && tin2 && ov_on) {r, g, b} <= ov_hl ? 24'hffff55 : 24'hffffff;
    else if (show1) {r, g, b} <= {ch(q2[11:8], q2[12]) >> 1, ch(q2[7:4], q2[12]) >> 1, ch(q2[3:0], q2[12]) >> 1};
    else {r, g, b} <= {ch(q2[11:8], q2[12]), ch(q2[7:4], q2[12]), ch(q2[3:0], q2[12])};
end

endmodule

`default_nettype wire
