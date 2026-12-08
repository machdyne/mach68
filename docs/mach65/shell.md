> Copied from mach65 at commit `ee790d0`, unchanged except for links to mach65 pages not copied here. It describes the shell as mach65 uses it; mach68's changes are in [../shell.md](../shell.md).

# The shell

Everything that is not the machine: the display, the sound output,
USB input, storage, the I/O processor and its menu, the board tops.
It lives in `shell/` behind a written interface so that every machine
gets it for nothing. The interface may still change as more machines
are added.

## What is in it

| File | What |
|---|---|
| `shell/rtl/sh_dotclk.v` | The machine's clock, counted off the display's ([timing.md](https://github.com/machdyne/mach65/blob/ee790d0/docs/timing.md)) |
| `shell/rtl/sh_video.v` | The locked display: two-line buffer, colours, 640 x 480 timing that follows the machine; the menu's text over it |
| `shell/rtl/sh_text.v` | The menu's text: 40 x 30 cells of 16 x 16 pixels |
| `shell/rtl/sh_audio.v` | Sound out, on the pixel clock: a one-bit sigma-delta signal (Lakritz), and 48,000 frames a second for a PT8211 DAC (Mozart) after a two-pole low-pass, less the slow average |
| `shell/rtl/sh_sdram.v` | **Main memory on SDRAM with a fixed answer time**: two read ports and a write port, below |
| `shell/rtl/sh_ddr3mem.v` | **Main memory on DDR3 with a fixed answer time**: an engine beside Zeitlos's controller ([ddr3.md](ddr3.md)) |
| `shell/rtl/sh_iop.v` | **The I/O processor**: zeitlos32, 64 KB, the card's SPI, the text, the registers that work the machine, below |
| `shell/fw/` | Its firmware: the card (machboot's SD and FAT code, and our writing), the menu, the loader, saves, USB (machboot's stack, and game pads) |
| `shell/rtl/sh_usb.v` | **Zeitlos's USB host controller** on the board's 48 MHz, with the crossing to the I/O processor ([usb.md](usb.md)) |
| `shell/rtl/sh_pad.v` | A controller's eight buttons from the small HID host (the test bitstreams only) |
| `shell/rtl/sh_pll_ecp5.v` | The ECP5's PLL as the display needs it |
| `shell/ext/mach86/m86_dvi.v` | The DVI encoder, from Mach86 ([reuse.md](https://github.com/machdyne/mach65/blob/ee790d0/docs/reuse.md)) |
| `shell/ext/zeitlos/` | zeitlos32 and the SPI master, from Zeitlos by way of machboot; its DDR3 controller, PHY and clocks (`ddr3/`) |
| `shell/ext/zeitlos/usb/` | Zeitlos's USB host controller |
| `shell/ext/usb_hid_host/` | The small USB HID host Zeitlos and Mach86 carry (third-party; the test bitstreams only) |

`sh_video.v` takes the machine's dots as parameters: `DSH`
(pixel clocks a dot, as a power of two), `X0` (where they start) and
`NDOTS`. The NES has 256 of 2 from 64; the 2600 160 of 4 from 0. The
lines are still the NES's numbers (240 of picture, sync a line after
245): a machine that makes its own frames, as the 2600 does, maps its
lines onto them (`boards/a2600/a2600_sys.v`, [a2600.md](https://github.com/machdyne/mach65/blob/ee790d0/docs/a2600.md)).

The firmware is one source for every machine: `MACHINE_A2600` picks
the 2600's folder, file names, board rule and loader, with no saves.

## The interface between shell and machine

| From the machine | To the machine |
|---|---|
| a colour number for each dot, with its position (`pix_stb`, `pix`, `pix_x`, `pix_y`) | dot ticks (`dot_ce`); reset; later, pause |
| where it is in its frame (`ppu_dot`, `ppu_line`): the display follows | the controllers' buttons, as plain bits; later a keyboard |
| two read ports for its ROMs (the NES: 19 and 18 address lines, already through the cartridge's bank switching), each with a line that says the address may be read; the program byte wanted a processor cycle after its address, a pattern byte two dots after | the bytes |
| `running` | `off`: as without power, the picture's clock going on |
| sound samples, unsigned, with a strobe (`snd`, `snd_stb`), at whatever rate the machine makes them | the reset button (`soft_rst`) |
| | what is plugged in, held still from before reset is let go (the NES: `cfg_mapper`, `cfg_mirror`, the two size masks, `cfg_chr_ram`, `cfg_wram`); the loader sets it from the image |
| later: a write port; "save memory changed"; disk requests | later: disk answers |

The machine never sees USB, a file system or a file format.

## The I/O processor

A small RISC-V beside the machine with its own memory and program, as
the Kakao SOC's `k_iop`: **Zeitlos's zeitlos32, the multi-cycle core**
([zeitlos32-compressed.md](zeitlos32-compressed.md)). It is not on the machine's bus; it
reaches the machine through registers and main memory's write port,
and never stands in the machine's timing. It runs on the pixel clock.

`shell/rtl/sh_iop.v` has the memory map. What the firmware
(`shell/fw/main.c`) does:

- **The card**: SD in SPI mode, FAT12/16/32, read only (machboot's
  `sd.c` and `fat.c`; changed: the clock dividers for our clock, and
  long names read for showing; files are still found by their short
  names).
- **The menu**: the `.NES` files of `\SYS\MACH65\NES` (the 2600's
  `.A26` and `.BIN` of `\SYS\MACH65\A2600`), sorted, up to 200, on the
  text overlay; the controllers move through it. Its last row is the
  Controllers screen ([usb.md](usb.md)).
- **Loading**: reads the image's header, refuses what the machine has
  no logic for with a message that says why, writes the two ROMs into
  main memory (program at 0, patterns at 512 KB), sets the cartridge
  inputs, switches the machine on.
- **In the game**: watches for the menu key, switches the machine off
  and shows the menu again.
- **Saves**: a machine's memory that is to be kept (the NES: the 8 KB
  at 6000h of a cartridge with a battery) is read from
  `\SYS\MACH65\SAVES\NES\NAME.SAV` when the image is loaded and
  written back when the game has changed it: after a second of quiet,
  at most every five seconds, and on the way back to the menu. The
  I/O processor reaches that memory in clocks the machine does not use
  (`sav_` in `rtl/nes/nes.v`), so a game does not notice being saved;
  the system test runs a game against the model across a save.

### Writing to the card

`shell/fw/fatw.c`, ours, beside machboot's reader: FAT16 and FAT32,
and only what saves need. A file of a fixed size is made if it is not
there and written over in place if it is; a directory is made if it
is not there. Nothing is ever deleted, moved or resized. The order of
writes is such that stopping at any point leaves a volume that reads
as before or as after, with at worst a cluster marked used that
nothing refers to, a second FAT one entry behind the first, or a
stale count of free clusters. It checks that the volume is still the
one that was mounted (its layout, and for a save its serial number)
before every use, and leaves alone anything it does not understand: a
FAT12 volume, a FAT32 volume with one live FAT, a name that is there
as something else, a chain that does not end.

Not there yet: folders, images from a USB drive (the stack can read
one; the menu does not look), disk images.

**On the card, everything of mach65's is in `\SYS\MACH65\`**: a
folder of images for each machine, `SAVES\NES\` with the saves, and
`PADS.CFG` with the pads' settings
([getting-started.md](https://github.com/machdyne/mach65/blob/ee790d0/docs/getting-started.md)).

### On and off

The display follows the machine's dots and lines, so the machine
cannot simply be held in reset while the menu shows: the picture would
go. A machine has an `off` input instead: everything in it is as
without power, but its picture unit goes on counting dots and lines.
When `off` goes away the machine starts at the next beginning of an
even frame, in exactly the state power-on leaves it in, its memories'
contents aside. The system test compares a game started from the menu
with the model from its first cycle.

## Main memory

`shell/rtl/sh_sdram.v`: a machine's ROMs live in SDRAM and are read
as if they were its own, to the cycle. Two read ports of a byte (the
NES: patterns first, program second), a write port for the loader,
refresh in the gaps; one clock, the pixel clock, with the SDRAM's
clock the same inverted. Time is cut into slots of three clocks, one
access a slot; a read is on its port at most eight clocks after it was
asked for with nothing before it, three more for each access before
it. The NES needs a pattern byte within nine clocks (two dots) and a
program byte within fourteen (a processor cycle).

The controller is new, not Zeitlos's: that one answers when it is
ready, and here the answer's time is the point. It is tested against
a model of the part that keeps the data sheet's minimum times (tRCD,
tRAS, tRP, tRC, tRFC, tWR, the refresh interval) and shows rubbish at
every clock edge but the one the data belongs to; and by running the
machine from it against the model of the machine, where a late byte
is a wrong picture or a wrong instruction
([verification.md](https://github.com/machdyne/mach65/blob/ee790d0/docs/verification.md)). What no simulation shows: the
board's delays. At 25.2 MHz there are 20 ns each way.

The machine tells the shell when a ROM's address may be read
(`prg_cs`, `chr_cs`); the shell reads when the address is new.

**DDR3 (Mozart ML2)** is a different arrangement with the same face
to the machine: Zeitlos's controller and PHY, and beside the
controller an engine that reads by a timetable while a game runs.
[ddr3.md](ddr3.md) is its page. The firmware has one small layer for
the two kinds (`shell/fw/mem.h`: `mem_sdram.c`, `mem_ddr3.c`), and
there is a firmware for each (`build/fw/iop.hex`,
`build/fw/iop-ddr3.hex`).