// mach68 -- the ST's picture for a DVI monitor, in standard modes' shapes,
// filled (docs/display.md).
//
// Two clocks. The ST's pixels come in at its master clock (clk, 32.0856 MHz,
// docs/timing.md) into a buffer of two lines; the display runs at 7/8 of it
// (vclk, 28.075 MHz, from the same PLLs: exactly 7/8, locked), so that a
// display line is a whole number of clocks, the same for every line (a monitor
// refused lines of two lengths): a colour line of the ST (2,048 CLKs at 50 Hz,
// 2,032 at 60) is two display lines of 896 (889), a monochrome line (896) one
// of 784. The ST is the master of the lines: as it starts one, the display
// starts its own and shows the line the ST has just finished. Every frame the
// ST makes is shown once, a line late; the display's frame is the ST's: 526
// display lines at 60 Hz, 626 at 50 Hz, 501 in monochrome.
//
// The shapes, as monitors take them (tried on the first Lakritz's monitor):
//
//                 line  shown        sync, back porch  lines  shown  top border  sync, back porch
//   60 Hz colour   889  711 (0.8)    107, 53          526    480    40          2, 33     640 x 480's
//   50 Hz colour   896  W50 (0.83)    66, 71          626    576    88          5, 39     720 x 576's
//   monochrome     784  640           48, 88          501    480    40          3, 16     (not tried)
//
// The shown area is the ST's picture (640 x 400: a low-resolution pixel two
// wide, a colour line twice) in the middle, and around it the ST's border, in
// colour 0 of the line (black in monochrome), as a real ST's monitor shows it.
// The rest of a line or a frame is front porch. Syncs are low when active.
//
// While the ST is held (in reset: the shell loads its ROM) no line starts;
// the display runs on by itself, with lines and frames of the last kind it
// had (60 Hz colour from power-on), so the monitor keeps a picture and the
// shell's text (sh_text.v, over the picture when ov_show) is seen.
//
// Sources: VESA-DMT and CEA-861 (640 x 480, 720 x 576), DVI-1.0;
// docs/display.md; mach65's shell/rtl/sh_video.v (the same scheme for the NES).

`default_nettype none

module st_disp #(
    parameter [10:0] W50 = 11'd747     // the 50 Hz shown width (720 x 576's fraction of the line)
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        vclk,
    // the ST (rtl/st/st.v), at clk
    input  wire        vo_en,
    input  wire [9:0]  vo_x,
    input  wire [2:0]  vo_n,
    input  wire        vo_wide,
    input  wire [95:0] vo_c,
    input  wire        vl_start,
    input  wire [9:0]  vl_line,
    input  wire [9:0]  vl_len,
    input  wire [9:0]  vl_df,
    input  wire [23:0] vl_bc,
    // the shell's text over the picture (sh_text.v, at vclk): the pixel shown two clocks later
    input  wire        ov_show,         // (from another clock: synchronised here)
    output wire [9:0]  ov_x,
    output wire [8:0]  ov_y,
    input  wire        ov_on,
    input  wire        ov_hl,
    // to the encoder, at vclk
    output reg  [7:0]  r,
    output reg  [7:0]  g,
    output reg  [7:0]  b,
    output reg         de,
    output reg         hsync,
    output reg         vsync
);

function [8:0] c9; input [23:0] c; c9 = {c[23:21], c[15:13], c[7:5]}; endfunction

// ======================================================================= the ST's side (clk)
reg [8:0] lb [0:2047];
reg [35:0] wc;                          // four colours of 9 bits
reg [9:0]  wx;
reg [2:0]  wn;                          // writes left
reg        wwide, wsel;
reg [1:0]  wk;                          // the next write's pixel
reg        wh;                          // ... its second half (wide)
reg        wl0;                         // the ST's line now: its parity
wire [8:0] wcol = wc[wk * 9 +: 9];
// a line's start, for the display: its numbers held until the next, and a toggle
reg        ev_t;
reg [9:0]  e_line, e_len, e_df;
reg [8:0]  e_bc;
initial begin wn = 0; ev_t = 0; wl0 = 0; e_line = 0; e_len = 10'd508; e_df = 10'd34; e_bc = 0; end

always @(posedge clk) begin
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
        wsel <= vl_start ? vl_line[0] : wl0;
    end
    if (vl_start) begin
        wl0 <= vl_line[0];
        e_line <= vl_line; e_len <= vl_len; e_df <= vl_df; e_bc <= c9(vl_bc);
        ev_t <= ~ev_t;
    end
end

// ======================================================================= the display (vclk)
reg [2:0]  ev_s;                        // the toggle, synchronised
reg [1:0]  sh_s;                        // ov_show, synchronised
wire       ev = ev_s[2] ^ ev_s[1];
always @(posedge vclk) begin ev_s <= {ev_s[1:0], ev_t}; sh_s <= {sh_s[0], ov_show}; end

reg [10:0] hc;                          // clocks into the display line
reg        half;                        // the second display line of a colour line
reg [9:0]  ml;                          // the ST's line now (the one before is shown)
reg [9:0]  len, df, nlines;
reg [8:0]  bc_now, bc_shown;            // the border's colour: of the line now, of the line shown
initial begin hc = 0; half = 0; ml = 0; len = 10'd508; df = 10'd34; nlines = 10'd263; bc_now = 0; bc_shown = 0; ev_s = 0; sh_s = 0; end

// the shape of this kind of frame
wire        mono = len == 10'd224;
wire        f50  = len == 10'd512;
wire [10:0] H  = mono ? 11'd784 : f50 ? 11'd896 : 11'd889;
wire [10:0] HA = mono ? 11'd640 : f50 ? W50 : 11'd711;
wire [10:0] HS = mono ? 11'd48  : f50 ? 11'd66  : 11'd107;
wire [10:0] HB = mono ? 11'd88  : f50 ? 11'd71  : 11'd53;
wire [10:0] PX = (HA - 11'd640) >> 1;
wire [10:0] VA = f50 ? 11'd576 : 11'd480;
wire [10:0] VT = f50 ? 11'd88  : 11'd40;
wire [10:0] VS = mono ? 11'd3  : f50 ? 11'd5  : 11'd2;
wire [10:0] VB = mono ? 11'd16 : f50 ? 11'd39 : 11'd33;

// the display line, counted from the picture's first (11 bits, wrapping): from the ST's line
// shown, and from the same counted back from the next frame (the lines before the picture that
// fall at the end of the frame before)
wire [9:0]  shown   = ml - 10'd1 - df;
wire [9:0]  shown_n = shown - nlines;
wire [10:0] dl   = mono ? {shown[9], shown}     : {shown, half};
wire [10:0] dl_n = mono ? {shown_n[9], shown_n} : {shown_n, half};
wire [10:0] vs0  = 11'd0 - VT - VB - VS;            // the sync's first line
wire        vs   = (dl - vs0) < VS || (dl_n - vs0) < VS;
wire        vact = (dl + VT) < VA || (dl_n + VT) < VA;
wire        vpic = dl < 11'd400;
wire        hact = hc < HA;
wire [10:0] px   = hc - PX;
wire        hpic = px < 11'd640;
wire        hs   = hc >= H - HB - HS && hc < H - HB;
assign ov_x = px[9:0];
assign ov_y = dl[8:0];

always @(posedge vclk) begin
    if (ev) begin
        // the ST starts a line: the display starts with it (where it was going to anyway, once going)
        hc <= 11'd0; half <= 1'b0; ml <= e_line; df <= e_df; len <= e_len;
        nlines <= e_len == 10'd224 ? 10'd501 : e_len == 10'd508 ? 10'd263 : 10'd313;
        bc_shown <= bc_now; bc_now <= e_bc;
    end else if (hc == H - 11'd1) begin
        hc <= 11'd0;
        if (!mono && !half) half <= 1'b1;
        else begin half <= 1'b0; ml <= ml + 10'd1 >= nlines ? 10'd0 : ml + 10'd1; bc_shown <= bc_now; end
    end else hc <= hc + 11'd1;
end

// the picture: the buffer's word with the flags of its clock; the text's answer a clock later
reg [8:0]  lb_q;
reg        de1, hs1, vs1, pic1, de2, hs2, vs2, pic2;
reg [8:0]  c2;
always @(posedge vclk) begin
    lb_q <= lb[{~ml[0], px[9:0]}];
    de1 <= vact && hact; pic1 <= vact && hact && vpic && hpic;
    hs1 <= !hs; vs1 <= !vs;
    de2 <= de1; pic2 <= pic1; hs2 <= hs1; vs2 <= vs1;
    c2 <= !de1 ? 9'd0 : pic1 ? lb_q : bc_shown;
    de <= de2; hsync <= hs2; vsync <= vs2;
    if (sh_s[1]) {r, g, b} <= !de2 ? 24'd0 : (pic2 && (ov_on ^ ov_hl)) ? 24'hf0f0f0 : 24'h101040;
    else {r, g, b} <= {c2[8:6], c2[8:6], c2[8:7], c2[5:3], c2[5:3], c2[5:4], c2[2:0], c2[2:0], c2[2:1]};
end

endmodule

`default_nettype wire
