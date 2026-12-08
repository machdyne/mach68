# The display: standard modes, filled

**Status: built (round 10), in simulation; the test card's timings were
tried on the first Lakritz's monitor.** Round 9's display sent the
machine's own timing at its own clock (32.085 MHz, 1,016 or 1,024 clocks a
line). A monitor takes that for the nearest mode it knows and leaves part of
its screen black. On the first Lakritz (the monitor said "640x480 31.6kHz
60Hz") the picture filled about 79% of the width and 83% of the height.

## What stays

mach65's rule ([timing.md](timing.md)): every frame the machine makes is
shown once, with no frame buffer; the display's lines and frames are the
machine's. So its line rate and frame rate cannot change, and they are
already those of two standard modes:

| The machine's frame | Lines, line rate | The standard it is sent as |
|---|---|---|
| ST colour 60 Hz; Amiga NTSC | 526, 31.6 kHz | 640 x 480 at 60 Hz (525, 31.47 kHz) |
| ST colour 50 Hz; Amiga PAL | 626, 31.3 kHz | 720 x 576 at 50 Hz (625, 31.25 kHz): the monitor took a 50 Hz frame for it, and left 640 x 480's shape black at the bottom |
| ST monochrome 71.5 Hz | 501, 35.8 kHz | open (near 640 x 480 at 75 Hz: 500 lines) |

## What changes

**The pixel clock**: a monitor places the shown area at the fraction of the
line its mode has (640 of 800 clocks for 640 x 480). At the ST's clock the
640 pixels are 640 of 1,016. And every line must have the same number of
clocks: the first test (4/5 of the ST's clock, lines of 812 and 813
alternating) was refused by the first monitor, while lines all of 813 were
shown. A whole number of clocks in both the ST's 60 Hz line (2,032 of its
clocks) and its 50 Hz line (2,048) needs a pixel clock of k/8 of the ST's;
7/8 is the one that leaves room for 640 pixels in 640 x 480's fraction:

| | 60 Hz colour | 50 Hz colour |
|---|---|---|
| A display line | 889 clocks | 896 |
| Shown (640 x 480's fraction, 0.8) | 711: the picture's 640 and 35 or 36 of border either side | 717 |
| Sync, back porch (640 x 480's, scaled) | 107, 53 | 108, 54 |

The clocks (both of the 25F's PLLs): PLL 1, 48 MHz x 5/11 (VCO 545.45 MHz),
gives the ST's clock, /17 = 32.0856 MHz (+17.9 parts in a million; round 9's
was +10.8), and /2 for PLL 2; PLL 2 (x 1/17, VCO 561.50 MHz) gives the
display's bit clock, /4 = 140.37 MHz, and its pixel clock, /20 = 28.075
MHz: exactly 7/8 of the ST's. The line buffer gets a clock on each side.

**Filling the lines** (the user's choice, 2026-12-08): the ST's picture is
400 lines (200 doubled); the mode's other 80 (176 for 720 x 576) and the few
pixels either side are the ST's border, in its border colour, as a real
ST's monitor shows it. Every line keeps one height, and demos that open the
border will show what they draw there. The Amiga's PAL picture (256 lines,
512 shown) and its overscan fill 576 nearly to the edge.

**Monochrome**: a line of 784 clocks, 640 shown (no side border), 480
lines (40 of border above and below, black), sync 48 and back porch 88,
vertical sync 3 and back porch 16. Not tried on a monitor: 640 pixels at
28 MHz do not fit a 71.5 Hz standard's fraction of the line.

## The test bitstream

`make bit-disptest-lakritz` (`boards/disptest/`): a test card in each
candidate timing, about ten seconds each, in turn (the LED shows the low
bit of the mode; the mode's number is the white squares):

| Mode | Timing |
|---|---|
| 1 | 60 Hz: 526 lines of 889 clocks, 711 x 480 shown |
| 2 | 50 Hz, 640 x 480's shape: 626 lines of 896, 717 x 480 shown |
| 3 | 50 Hz, 720 x 576's shape: 626 lines of 896, 747 x 576 shown |

The shown area is blue (the border) with a red line at its very edge; the
picture, 640 x 400, is grey with a 40-pixel grid, a white frame and a
cross. A mode is right on a monitor when the red line shows on all four
sides and the screen is filled. Simulated with Icarus (lines, lengths,
porches); 70 MHz for the 28.08 needed.

**Results.** First test (4/5 clock), first monitor (best mode 1280 x 1024
at 60 Hz): only lines all of one length were shown (as 640 x 480, 31.6
kHz); lines of 812 and 813 and both 50 Hz modes gave no picture. That
monitor takes no 50 Hz at all: for such monitors 50 Hz pictures will need
an optional frame buffer to 60 Hz (a frame in five shown twice), not the
default.

Second test (7/8 clock, every line one length), the same monitor: 60 Hz
(mode 1) and 50 Hz in 720 x 576's shape (mode 3) fill the screen; 640 x
480's shape at 50 Hz (mode 2) leaves black at the bottom. Mode 1 looks
cleaner; mode 3 shows slight waves in thin lines (the monitor rescales the
747 shown clocks to the 720 it expects: `st_disp.v`'s `W50` sets the width,
720 is the one to try next).

## As built (round 10)

`rtl/st/st_disp.v`: the ST's side writes the line buffer at its clock and
hands over each line's numbers (its number, length, first picture line,
border colour) with a toggle; the display's side counts its own lines at
`vclk`, starts a pair (one in monochrome) at each of the ST's lines, and
runs on by itself while the ST is held (60 Hz colour from power-on). The
border is the line's colour 0 (`st.v`'s `vl_bc`). `shell/rtl/sh_text.v`
gets a write clock (the I/O processor's) beside its read clock (the
display's). Clocks: `boards/st/st_clk_lakritz.v` (both PLLs);
`boards/st/st_clk_ml2.v` gains a third PLL (160.43 MHz /40 x35: 140.37 and
28.075 MHz).

Checked in the lockstep bench, the display on its own clock: the test ROM
(50 Hz), EmuTOS in colour (60 Hz) and in monochrome, the same picture as
the ST's in every frame, the porches and the shown area as above.
