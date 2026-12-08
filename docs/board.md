# The ST on a board

The Atari ST as a system: the machine in gateware with its memory and its
display, the shell's I/O processor with the card, the text and USB, and the
DVI output. Built for the Lakritz (ECP5 25F, 32 MB SDRAM) and for the
Mozart with a Sechzig ML2 (ECP5 45F, DDR3L; [below](#on-the-mozart-ml2-memory-in-ddr3)).
**It has run on a board**: on a Lakritz, the bitstream loads EmuTOS from
the card and reaches its desktop on a monitor ([below](#on-the-board)).
The keyboard, the mouse and the floppy have not been tried there yet, and
the Mozart ML2 has not been run on a board. Everything else here is
checked in simulation.

| Part | File | What it does |
|---|---|---|
| The system | `boards/st/st_board.v` | the ST (`rtl/st/st_sys.v`), the I/O processor, the text over the picture, USB, DVI; everything on the ST's master clock |
| The board tops | `boards/st/top.v` (Lakritz), `boards/st/top_ml2.v` and `st_clk_ml2.v` (Mozart ML2) | the PLLs, the DVI output cells, the SDRAM's pins (its clock the master clock inverted), the card, the USB ports; pins in `boards/lakritz.lpf` |
| The display | `rtl/st/st_disp.v` | the ST's picture for a DVI monitor at the ST's own clock |
| The I/O processor | `shell/rtl/sh_iop68.v` | mach65's (zeitlos32, its firmware in block RAM, the card, the text) with the ST's registers |
| Small USB | `shell/rtl/sh_hid2.v` | two of nand2mario's HID hosts, a low-speed keyboard, mouse or pad on each port, where Zeitlos's USB controller does not fit |
| The firmware | `shell/fw/st_main.c` | the ROM and the floppies from the card, the keyboard processor's protocol, USB keys and mouse |

## The display

[display.md](display.md) has the whole of it: how it was worked out on the
first Lakritz's monitor, and why. In short: the display's pixel clock is
7/8 of the ST's master clock (28.075 MHz, locked), so every display line has
the same whole number of clocks; the ST starts each of its lines (`vl_start`
from `st.v`), and the display starts its own with it and shows the line the
ST has just finished, from a buffer of two lines (one block RAM, 9 bits a
pixel, written at the ST's clock and read at the display's). Every frame the
ST makes is shown once, a line late, in a standard mode's shape:

| The ST's frame | Sent as | Display lines | A line | Shown | Rate |
|---|---|---|---|---|---|
| Colour, 60 Hz | 640 x 480 | 526 | 889 clocks | 711 x 480 | 59.96 Hz |
| Colour, 50 Hz | 720 x 576 | 626 | 896 | 747 x 576 | 50.05 Hz |
| Monochrome | (not tried on a monitor) | 501 | 784 | 640 x 480 | 71.5 Hz |

The shown area is the ST's picture, 640 x 400 (a low-resolution pixel two
wide, a colour line twice), in the middle, and around it the ST's border in
the line's colour 0 (black in monochrome), as a real ST's monitor shows it.
Sync and back porch are the standard's, scaled by the line's length; the
rest is front porch. Syncs are low when active.

While the ST is held in reset (the firmware is loading its ROM) no line
starts; the display runs on by itself with lines and frames of the kind it
last had, so the monitor keeps a picture and the shell's text is seen.

Checked: `sim/st_vl.cpp` runs the display on its own clock (7 cycles in 8
of the ST's), takes its pins (before the DVI encoder) and compares the
picture in every display frame with the ST's own, pixel for pixel, and the
lines, their lengths, the shown area and the porches.

## The I/O processor and its firmware

The I/O processor is mach65's ([mach65/shell.md](mach65/shell.md)):
Zeitlos's zeitlos32, 64 KB of block RAM with the firmware in it from the
start, the card on SPI, the text (40 x 30 cells of 16 pixels; 25 rows show
in the 400 lines). For the 25F it is built as RV32I, without multiply,
divide or compressed instructions (1,300 cells fewer); the firmware brings
its own arithmetic (`shell/fw/rt_rv32i.c`). Its registers for the ST are
listed in `shell/rtl/sh_iop68.v`.

**The card**: FAT16 or FAT32. In `\SYS\MACH68\ST`:

| File | What |
|---|---|
| `TOS.IMG` | the ROM, 192 KB (at FC0000) or 256 KB (at E00000): EmuTOS, or the user's own TOS |
| `A.ST`, `B.ST` | the floppies in drives A and B: raw images (.ST); the geometry from the boot sector, or from the size |
| `MONO` | an empty file: the monochrome monitor |

The machine has 4 MB. At power-on the firmware waits for the SDRAM, reads
the card, writes the ROM into the SDRAM through the host port (word
0x400000 on) and reads some of it back, tells the drives their disks, and
lets the machine go.

**The floppy**: the floppy controller asks for a sector (to read into the
ST's RAM, to write from it, or an address mark) and the 68000 waits (its
bus cycle does not end: `st_sys`'s `HOST_WAIT`) until the firmware has moved
the 512 bytes between the image on the card and the ST's RAM, through the
host port and the MMU's folding (the firmware does the folding as
`st.v`'s `ram_index` does), and says it is done. In simulation a sector
took about 3 ms (the card at its start-up speed). The model and the
lockstep bench have the host done at once.

**The keyboard processor**: its protocol is the model's
(`model/st_ikbd.c`, compiled into the firmware, ticked every
millisecond). Its bytes go to the ST through a small queue in
`sh_iop68.v` that sends one each 1.28 ms (the line's 7812.5 baud); the
ST's bytes come back the same way. USB keyboards' keys become make and
break codes (the table in `st_main.c`: F11 is Undo, F12 Help, Page Up Undo,
Page Down Help), a USB mouse's movement and buttons the mouse's packets.

**USB**: with Zeitlos's controller (`USB_HOST = 1`), keyboards and
boot mice at low or full speed, also behind a hub; mach68 added boot
mice to mach65's `usb.c` (they bind like keyboards, in mouse mode). On the
Lakritz it does not fit beside the ST, and the board top uses
`sh_hid2.v` (`USB_HOST = 2`): one low-speed device on each port, no hubs.
The firmware tells them apart ("HID2" at the controller's place) and
reads keys at the same offsets.

## Checked in simulation

`make check-board` (`sim/st_board_tb.cpp`) runs `st_board` from power-on:
a card image (`tools/mkfatimg.py -p MACH68 -d ST`) with EmuTOS and the
disk of `make st-disk`, a model of an SD card in SPI mode
(`sim/sdcard_model.h`), the SDRAM model with its timing rules, no USB
devices. The picture is taken at the display's pins as a monitor puts it
together.

| | Result |
|---|---|
| Power-on to the machine's start | 475 ms: the SDRAM's start, the card, the 192 KB ROM through the host port |
| EmuTOS's desktop at frame 990 and 1,000 (from the start), as in the model: background, menu bar, drive A's icon and name | yes (below) |
| Floppy requests served by frame 1,000 | 8, the 68000 held 23.4 ms for them (2.9 ms a sector) |
| Display | 526 lines of 1,016 clocks a frame, no timing fault |
| SDRAM, card | no timing error, no card error |

![EmuTOS's desktop from the card, at the display's pins](img/st-board-desktop.png)

It found one bug before it passed: the I/O processor took the ST's
keyboard bytes at the CPU clock's edge, a CLK before they are there, so
the keyboard processor never heard EmuTOS's commands and EmuTOS waited
for its answers' timeouts (the desktop came 60 frames late).

The keyboard and the mouse are not exercised by it yet: the bench has no
USB device (mach65's `usbdev.h` models a keyboard and a pad, not a mouse).

## On the Lakritz

`make bit-st-lakritz` builds the bitstream (`boards/st/st_clk_lakritz.v`:
the ST's clock 32.0856 MHz, +17.9 parts in a million; the display's 7/8 of
it, [display.md](display.md)):

| | Lakritz (25F), seed 1 |
|---|---|
| Logic cells | 22,363 of 24,288 (92%) |
| Flip-flops | 4,776 |
| Block RAM | 42 of 56 (the I/O processor's 64 KB is 32 of them) |
| DSP, PLL | 4 of 28, 2 of 2 |
| After routing (round 10) | the ST's clock 34.0 MHz for the 32.09 needed, the display's 71.5 for 28.08 |

It fits only without Zeitlos's USB controller: with it the design needed
112% of the 25F's logic cells. So the Lakritz has the small USB input
(`sh_hid2.v`): one low-speed keyboard, mouse or pad on each port, no hubs.
92% leaves little room: the menu and anything more of the shell will need
the 45F (the Mozart ML2) or a smaller I/O processor.

### On the board

The first runs (2026-12-08, the user's Lakritz, a monitor whose best mode
is 1280 x 1024 at 60 Hz, EmuTOS 192 KB US on the card):

| Bitstream | What was seen |
|---|---|
| Round 8 | Power-on to EmuTOS's desktop: the PLLs, the SDRAM at 32 MHz on its real pins, the card and the firmware's ROM loading, the 68000 and the ST's chips, DVI. The picture about 150 pixels right of and 100 below its place |
| Round 9 (VESA's back porches) | The desktop at the top left; black to its right and below it (the monitor took the signal for 640 x 480 and expected the picture in 640 of 800 clocks a line, and 480 lines) |
| Display tests ([display.md](display.md)) | Lines of two lengths refused; lines all of one length taken. At 7/8 of the ST's clock: 60 Hz in 640 x 480's shape and 50 Hz in 720 x 576's fill the screen |
| Round 10 (the display at 7/8, the border filled) | not yet tried |

Not yet tried on the board: a keyboard and a mouse (`sh_hid2.v`), the
floppy (opening drive A), monochrome, 50 Hz TOS.

## On the Mozart ML2: memory in DDR3

The Mozart with a Sechzig ML2 has a 45F and DDR3L instead of SDRAM. The ST
is the same machine; its memory is `rtl/st/st_ddr3.v` in front of Zeitlos's
DDR3 PHY and controller (`shell/ext/zeitlos/ddr3`), and `rtl/st/st_sysd.v`
puts them together as `st_sys.v` does for SDRAM. Not run on a board.

**Why it is harder than SDRAM.** The 68000's word is due a fixed time after
its bus cycle's address appears: 343 ns after the period's first CLK, in
the worst case (no wait states). Zeitlos's PHY gives the data of a READ a
fixed 15 of its cycles after the command (its capture point, which does not
depend on the board: training only finds where in that window the data
sits), plus one cycle from ACTIVATE to READ. At Zeitlos's own clock (DRAM
96 MHz, PHY 48 MHz) that is 354 ns before the clock crossing, too late.
Masked writes never worked on that PHY (Zeitlos's `ddr3_ctrl.v`), so every
write of a word is a read of its block, the word put in, and the whole
block written back.

**The clocks** (`boards/st/st_clk_ml2.v`): one VCO of 641.7 MHz, twenty times
the ST's clock: the DRAM at 128.34 MHz, the PHY's side (`dclk`) at 64.17 MHz,
exactly twice the ST's 32.085, the DVI bit clock at 160.43. The 68000's
word is then back at most 304 ns after the period's first CLK, 39 ns
before it is taken. 128 MHz is above the 125 MHz that DDR3's DLL-off mode
is specified to, and far below the 300 MHz its DLL-on mode starts at;
Zeitlos runs the DLL on at 96 MHz, outside both too. The decision is the
user's (2026-12-08): the timing it gives is exact and has room.

**The two clocks' phase** is one of several (the PHY's side comes from a
divider whose phase against the ST's clock is not known), and nothing
depends on it: the engine starts counting its periods from a count on the
ST's clock that it reads until two readings agree, so its first command
of a period goes 15.6 to 47 ns after the period begins, whatever the phase;
everything after is counted. The benches run both phases.

**The timetable** (32 cycles of `dclk` a period; `st_ddr3.v` has it in
full): the 68000's ACTIVATE and READ first; its word at cycle 18; a write's
block back at cycle 20. The video reads ahead, two blocks of 16 bytes kept
(a line of picture is ten blocks in a row, the next line follows on): its
read goes third, or after the 68000's when they share a bank. The host's
port (the floppy's sectors) goes when neither is in its way. A refresh
goes in at cycle 5 whenever one is owed (a write of the period goes back after it). The video
holds a block the 68000 or the host writes into: the write goes into the
held block too.

**Before the ST runs** the I/O processor has Zeitlos's controller, as in
mach65: the firmware trains the PHY's read path (mach65's
`shell/fw/mem_ddr3.c`, Zeitlos's training) and loads the ROM in 32-bit
words, then lets go; the engine takes the PHY from the controller and
gives it back when the machine is held again.

**Checked in simulation**: `make check-st-vld` runs the whole ST with its
memory in DDR3 in lockstep with the model (`sim/st_vl.cpp` built with
`ST_DDR3`), with mach65's stand-in for the PHY and the DRAM
(`sim/ddr3_phy_model.v`: the PHY's latency, one command a cycle, and the
part's rules counted: tRCD, tRC, tRRD, tCCD, tWTR, the read-to-write turn,
tRFC, a refresh's banks closed, nine refreshes owed, no masked write).
The training holds refreshes back on purpose, so the benches count nine
owed only from the machine's start; when the engine takes the PHY over it
gives seven refreshes at once, for any the controller put off.

| | Result |
|---|---|
| The test ROM, `make check-st-vld` | 9,049,645 steps, the same as the model; again at the other phase of the DDR3 clock (1,327,755 steps); no rule broken, at most one refresh owed |
| EmuTOS to drive A's window, `make check-emutos-vld` | 26,663,536 steps, the same as the model; every picture and pixel check as on SDRAM; no rule broken, at most four refreshes owed, the engine never late |
| The host's port while the ST runs (`ST_HOSTTEST=200 build/st_vld ... -q`) | 512 words written and read back, 35 ST clocks a word on average, 190 the longest |
| The Mozart's system from power-on, `make check-board-ddr3` (`st_board` with `MEM_DDR3`, the same card image and script as `check-board`) | the machine starts 475 ms after power-on (the controller's start, the training's registers, the ROM the slow way); EmuTOS's desktop at frames 990 and 1,000, every pixel checked as on SDRAM; 8 floppy requests, the 68000 held 24.4 ms for them (23.4 on SDRAM); 1,023 display frames, no timing fault; no rule of the part broken, at most one refresh owed, the engine never late |

What they found: the video's reads starved when the 68000 used their bank
(they now wait for it to close); refreshes fell behind in EmuTOS's long
MOVEM writes (a refresh now goes in any period, and a write of that period
after it); the merges of a word into a block were too slow for 64 MHz (now
a mask and the data, worked out a cycle ahead); and, in the board bench
only, a host READ in a period whose video READ went early was never put
in the queue of reads, so every block after it went to the wrong owner (the
first floppy sector hung the machine). The lockstep bench missed it because
its disk goes in through a back door; `ST_HOSTTEST` now drives the port
there too.

**`make bit-st-ml2`** (`boards/st/top_ml2.v`, `boards/mozart_ml2.lpf`,
mach65's pins), with Zeitlos's USB controller (hubs, full speed):

| | Mozart ML2 (45F), seed 1 |
|---|---|
| Logic cells | 33,872 of 43,848 (77%) |
| Flip-flops | 8,103 |
| Block RAM | 41 of 108 |
| DSP, PLL | 6, 2 of 2 |
| After routing | the ST's clock 34.1 MHz (32.09 needed), the DDR3 side's 82.5 (64.18), DVI's bit clock passes (160.5) |

Then nextpnr 0.6 (Ubuntu's) crashes in `strlen` writing the result. It
does the same with Zeitlos's own DDR3 subsystem and its clocks alone, so
it is the tool, not this design: build with a newer nextpnr
(`make bit-st-ml2 NEXTPNR=/path/to/nextpnr-ecp5`). No ML2 bitstream has
been made here.
