// mach68 -- the ST's picture for a DVI monitor, at the ST's own clock.
//
// The pixel clock is the ST's master clock (CLK, 32.085 MHz; docs/timing.md),
// so a colour line of the ST (2,048 CLKs; 2,032 on a 60 Hz frame) is two
// display lines of 1,024 (1,016), and a monochrome line (896 CLKs) one. The ST
// is the master of the lines: as it starts a line (vl_start) the display starts
// its own, and shows the line the ST has just finished, from a buffer of two
// lines; so each frame the ST makes is shown once, a line late, and the
// display's frame is the ST's: 50.05 Hz (626 display lines), 59.96 Hz (526),
// 71.6 Hz in monochrome (501).
//
// Shown: the ST's picture, 640 x 400 (a low-resolution pixel two wide, a
// colour line twice), and nothing of its border: the display's active
// area is the picture. Horizontally: 640, front porch 16, sync 96, back
// porch the rest (272, 264, 144). Vertically, in the ST's lines: the picture,
// then 5 lines, the sync (one line in colour: two display lines; two in
// monochrome), the rest. Syncs low when active, as 640 x 400 and 640 x 480
// have them.
//
// The line buffer: 2 x 1,024 pixels of 9 bits (the ST's 3 bits a colour),
// one block RAM.
//
// While the ST is held (in reset: the shell loads its ROM) no line starts;
// the display runs on by itself then, with lines and frames of the last kind
// it had (a 50 Hz colour frame from power-on), so the monitor keeps a picture
// and the shell's text (sh_text.v, over the picture when ov_show) is seen.
// The text's cells are 16 pixels square, 25 rows of them in the 400 lines.
//
// Sources: VESA-DMT (the timings this departs from), DVI-1.0; docs/timing.md;
// mach65's shell/rtl/sh_video.v (the same scheme for the NES).

`default_nettype none

module st_disp (
    input  wire        clk,
    input  wire        rst,
    // the ST (rtl/st/st.v)
    input  wire        vo_en,
    input  wire [9:0]  vo_x,
    input  wire [2:0]  vo_n,
    input  wire        vo_wide,
    input  wire [95:0] vo_c,
    input  wire        vl_start,
    input  wire [9:0]  vl_line,
    input  wire [9:0]  vl_len,
    input  wire [9:0]  vl_df,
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

reg [8:0] lb [0:2047];
reg [8:0] lb_q;

// the ST's pixels into the buffer, one a CLK (at most four a CPU clock)
reg [35:0] wc;                          // four colours of 9 bits
reg [9:0]  wx;
reg [2:0]  wn;                          // writes left
reg        wwide, wsel;
reg [1:0]  wk;                          // the next write's pixel
reg        wh;                          // ... its second half (wide)
reg [9:0]  ml;                          // the ST's line now
function [8:0] c9; input [23:0] c; c9 = {c[23:21], c[15:13], c[7:5]}; endfunction
wire [8:0] wcol = wc[wk * 9 +: 9];

// the display's line
reg [11:0] hc;                          // CLKs since the ST's line began
reg        mono;
reg [10:0] H;                           // a display line
reg [9:0]  df;
wire        half = !mono && hc >= {1'b0, H};
wire [11:0] hx = half ? hc - {1'b0, H} : hc;
wire [9:0]  shown = ml - 10'd1 - df;    // the ST's line shown: the one before
wire [9:0]  nl = mono ? 10'd400 : 10'd200;
wire        vact = shown < nl;
wire        hact = hx < 12'd640;
wire [9:0]  vpos = ml - df;
wire        vs = vpos >= nl + 10'd6 && vpos < nl + (mono ? 10'd8 : 10'd7);
wire [9:0]  tline = mono ? shown : {shown[8:0], half};      // the line of the 400
assign ov_x = hx[9:0];
assign ov_y = tline[8:0];
// running on by itself: the line's end, and the frame's
reg  [9:0]  nlines;
wire [11:0] lend = mono ? {1'b0, H, 1'b0} - 12'd1 : {H, 1'b0} - 12'd1;     // (mono: 896 = 4 x 224)

reg de1, hs1, vs1, de2, hs2, vs2;
reg [23:0] rgb2;
initial begin ml = 0; hc = 0; mono = 0; H = 11'd1024; df = 10'd63; wn = 0; nlines = 10'd313; end

always @(posedge clk) begin
    // writing (a new group of pixels, latched last, wins over the last write of the one before)
    if (wn != 3'd0) begin
        lb[{wsel, wx}] <= wcol;
        wx <= wx + 10'd1;
        if (!wwide || wh) wk <= wk + 2'd1;
        wh <= wwide && !wh;
        wn <= wn - 3'd1;
    end
    if (vo_en) begin
        wc <= {c9(vo_c[95:72]), c9(vo_c[71:48]), c9(vo_c[47:24]), c9(vo_c[23:0])};
        wx <= vo_x; wwide <= vo_wide; wn <= vo_wide ? {vo_n[1:0], 1'b0} : vo_n; wk <= 2'd0; wh <= 1'b0;
        wsel <= vl_start ? vl_line[0] : ml[0];
    end
    // the display
    if (rst) begin hc <= 12'd0; ml <= 10'd0; end
    else if (vl_start) begin
        hc <= 12'd0; ml <= vl_line; df <= vl_df;
        mono <= vl_len == 10'd224;
        H <= {vl_len, 1'b0};
        nlines <= vl_len == 10'd224 ? 10'd501 : vl_len == 10'd508 ? 10'd263 : 10'd313;
    end else if (hc == lend) begin
        hc <= 12'd0; ml <= ml + 10'd1 >= nlines ? 10'd0 : ml + 10'd1;
    end else hc <= hc + 12'd1;
    lb_q <= lb[{~ml[0], hx[9:0]}];
    de1 <= vact && hact;
    hs1 <= !(hx >= 12'd656 && hx < 12'd752);
    vs1 <= !vs;
    // (the word read comes with de1; the text's answer a clock later, with de2)
    de2 <= de1; hs2 <= hs1; vs2 <= vs1;
    rgb2 <= de1 ? {lb_q[8:6], lb_q[8:6], lb_q[8:7], lb_q[5:3], lb_q[5:3], lb_q[5:4], lb_q[2:0], lb_q[2:0], lb_q[2:1]} : 24'd0;
    de <= de2; hsync <= hs2; vsync <= vs2;
    if (ov_show) {r, g, b} <= !de2 ? 24'd0 : (ov_on ^ ov_hl) ? 24'hf0f0f0 : 24'h101040;
    else {r, g, b} <= rgb2;
end

endmodule

`default_nettype wire
