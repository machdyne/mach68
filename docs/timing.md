# Timing: exactly as the real machine

mach65's aim and method, unchanged (its `docs/timing.md`): every frame
has the original's number of master clock cycles, every frame the
machine makes is shown once with no frame buffer in the way, and the
clock is within 100 parts in a million of the original's.

## The display's lines are the machine's lines

(Rounds 7 to 9 used the master clock itself as the pixel clock. Monitors
did not take that as a standard mode, so the display now has its own clock,
7/8 of the ST's, locked: [display.md](display.md). What follows about the
lines and frames still holds; the display's line is 7/8 as many clocks.)

The 68000 machines make this simpler than the NES did. Their own
master clock is already a pixel clock of a picture with lines twice as
fast:

| Machine | Master clock | A machine line | Shown as | Display line |
|---|---|---|---|---|
| Atari ST, colour (PAL) | 32.084988 MHz | 2,048 master clocks (512 CPU cycles) | two lines, 640 pixels wide (each low-resolution pixel two wide) | 1,024 clocks, 31.3 kHz, 50.05 Hz |
| Atari ST, colour (NTSC) | 32.04245 MHz | 2,032 (508 CPU cycles) | the same | 1,016 clocks, 59.96 Hz |
| Atari ST, monochrome | the same master clock | 896 (224 CPU cycles) | one line, 640 pixels: not doubled | 896 clocks, 35.8 kHz, about 71.5 Hz on a PAL machine |
| Amiga (PAL) | 28.37516 MHz | 1,816 (227 colour clocks) | two lines; a high-resolution pixel is one clock | 908 clocks, 49.92 Hz |
| Amiga (NTSC) | 28.63636 MHz | 1,820 on average (227.5 colour clocks) | the same | 910 clocks on average, 59.83 Hz |

So the pixel clock *is* the master clock: the machine's line is exactly
two display lines (one in monochrome), and every pixel of the machine
is a whole number of display pixels. Nothing has to be spread over
uneven clocks.

The line counts (313 and 263 for the ST in colour, 501 in monochrome)
are as remembered and are to be read from Atari's documents in Phase 2.
The ST's monochrome rate is quoted as 71.2 Hz in places; on a PAL ST's
crystal the arithmetic above gives 71.5 Hz, which Phase 2 will settle.

## The PLLs

The DVI encoder needs five times the pixel clock. With mach65's
`tools/pllfind.py` (the ECP5's limits; two PLLs in a row, as mach65's
`c` builds):

| Clock | Two PLLs: 48 MHz to ... | Error |
|---|---|---|
| ST, PAL | 150.4 MHz (I=15 FB=47 OP=4), then (I=15 FB=16 OP=4) | +10.8 ppm |
| ST, NTSC | 173.54 MHz (I=13 FB=47 OP=4), then (I=13 FB=12 OP=4) | **-142.9 ppm**: over the 100 ppm target |
| Amiga, PAL | 37.33 MHz (I=9 FB=7 OP=16), then (I=5 FB=19 OP=4) | -64.4 ppm |
| Amiga, NTSC | 150.0 MHz (I=8 FB=25 OP=4), then (I=22 FB=21 OP=4) | 0.0 ppm |

The ST's NTSC clock does not meet the target with the pixel clock equal
to the master clock. **Decided 2026-12-07: 143 ppm is accepted for the
NTSC ST** (a 60 Hz picture 0.009 Hz fast); the alternative, a display
line a few clocks longer than the machine's, is not needed. PAL is the
ST's main case and is within 11 ppm.

Check them: `python3 tools/pllfind.py st_pal st_ntsc st_mono amiga_pal amiga_ntsc`
(that run looks for H near 800 as mach65 does; the table above is the
same search with H equal to the master clocks of a display line).

## Monitors

The pictures run at the machines' own rates: about 50 Hz (PAL),
60 Hz (NTSC), 71.5 Hz (ST monochrome). The first monitor tried (a 1280 x
1024 one, on a Lakritz) takes both 50 and 60 Hz once each is sent in a
standard mode's shape with every line the same length
([display.md](display.md)); monochrome is not tried yet. mach65's option
of a standard rate through a buffer, not exact and saying so, stays the
fallback for a monitor that refuses 50 Hz.
