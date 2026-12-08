# The Atari ST

mach68's first machine: an Atari 520/1040 STF. It exists twice: as a
**model in C** (`model/st.c` and the chips beside it) and in
**gateware** (`rtl/st/`, with the 68000 of `rtl/cpu/m68/`). Both run
mach68's own test ROM and boot EmuTOS to its desktop, and they do it
*the same way*: the gateware, in Verilator, is compared with the model
after every instruction and every frame ([below](#the-st-in-gateware)).

![EmuTOS in the ST model: drive A opened with the mouse](img/st-emutos-window.png)

## What is in the model

| Part | File | What it does |
|---|---|---|
| 68000 | `model/m68.c` | [m68.md](m68.md); bus errors added for the ST |
| GLUE, MMU, Shifter | `model/st.c` | The bus and its decoding, wait states, bus errors, interrupt levels, memory configuration, the video timing, the video counter, the palette and the three resolutions |
| MFP 68901 | `model/st_mfp.c` | Interrupt controller (16 channels), the general-purpose inputs, four timers |
| ACIA 6850, IKBD | `model/st_ikbd.c` | The keyboard's serial link, and the keyboard controller's published command set |
| YM2149 | `model/st_psg.c` | Sound: three tones, noise, envelope; port A selects the floppy drive |
| DMA chip, WD1772, drives | `model/st_fdc.c` | Two 3.5" drives reading and writing .ST images |

### The memory map

| Addresses | What | Notes |
|---|---|---|
| 0x000000-0x3FFFFF | RAM, through the MMU | The first 8 bytes read the ROM's first 8 (the reset vectors). User-mode accesses below 0x800 end in a bus error |
| 0xE00000-0xE3FFFF | A 256 KB ROM | Where TOS 2.06 sits on an ST with a ROM board, and where EmuTOS's 256 KB image runs |
| 0xFA0000-0xFBFFFF | The cartridge | 0xFF where there is none |
| 0xFC0000-0xFEFFFF | A 192 KB ROM | The ST's own ROM space: TOS 1.0x, EmuTOS's 192 KB image, mach68's test ROM |
| 0xFF8000-0xFFFFFF | I/O | Only in supervisor mode. Everything not listed below ends in a bus error, which is how operating systems find that a chip is not there |
| anything else | | A bus error |

| I/O | Registers |
|---|---|
| 0xFF8001 | MMU memory configuration |
| 0xFF8201, 03 | Video base (bits 21-8) |
| 0xFF8205, 07, 09 | Video address counter (read) |
| 0xFF820A | Sync mode: 50 or 60 Hz |
| 0xFF8240-5F | Palette, 16 x 9 bits |
| 0xFF8260 | Resolution: low, medium, high |
| 0xFF8604, 06, 09-0D | DMA chip: the FDC's registers and the sector count, mode and status, the DMA address |
| 0xFF8800, 02 | YM2149: register select and read, write |
| 0xFFFA01-3F (odd) | MFP |
| 0xFFFC00-02 | Keyboard ACIA |
| 0xFFFC04-06 | MIDI ACIA (the port's chip; nothing is attached) |

Anything else between 0xFF8200 and 0xFF82FF reads 0 without a bus error,
so that STE-only registers there are found missing the way the ST's
own chips make them missing.

### RAM and the MMU

The RAM is two banks of 128 KB, 512 KB or 2 MB, as on the ST
(configurations of 512 KB, 1, 2, 2.5 and 4 MB). The MMU puts each word
address on the RAM's row and column lines, as wide as the bank it is
**configured** for; a bank that is smaller than configured does not see
the upper lines, and the addresses fold onto it. That folding is how TOS
and EmuTOS measure the RAM at power-on (they configure 4 MB, write a
pattern and look for its copies at 0x208 and 0x408), and the model
reproduces it, so EmuTOS finds exactly the RAM fitted.

### Video

| Mode | Line | Lines | Shown | Bytes a line |
|---|---|---|---|---|
| Low (320 x 200, 16 colours), 50 Hz | 512 clocks | 313 | lines 63-262 | 160 |
| Low, 60 Hz | 508 | 263 | 34-233 | 160 |
| Medium (640 x 200, 4 colours) | as low | | | 160 |
| High (640 x 400, monochrome, 71 Hz) | 224 | 501 | 34-433 | 80 |

The display starts 56 clocks into a colour line (4 in monochrome) and
fetches a word every four clocks, the planes of a group of 16 pixels in
turn; the Shifter shows a group in the group period after its last
word, one pixel a clock in low resolution, two in medium, four in
monochrome, in the palette of that clock (so colours changed along a
line show where they were changed). Timer B of the MFP counts the end of
each displayed line. HBL (level 2) is raised at every line's start and
VBL (level 4) at the frame's start; the video counter reloads from the
base register at the frame's start. The picture the model makes is
640 x 400: low and medium resolution lines are doubled, low-resolution
pixels are two wide. Only the displayed area is drawn, not the borders.

### Wait states and the E clock

The GLUE gives the 68000 the bus on every other 250 ns: a bus cycle that
would start half-way waits two clocks, which is the ST's familiar rounding
of instruction times to multiples of four. The ACIAs and the HBL and VBL
acknowledges use VPA and wait for the E clock (a tenth of the CPU's).

### The keyboard

The ST's keyboard controller is an HD6301 microcontroller with Atari's
firmware, which mach68 does not use (it is copyrighted). The model speaks
the controller's published protocol over the ACIA's 7812.5 baud link
instead: reset and its 0xF1 answer, the mouse in relative, absolute and
keycode modes, joystick modes, the time-of-day clock, status inquiries,
key make and break codes. Bytes take their 1.28 ms each way, as on the
real link. Programs that load code into the 6301 (commands 0x20 and 0x22)
get no answer from it.

### Floppies

Two drives with .ST images (any size TOS formats: the geometry comes from
the boot sector, or from the size). Restore, seek, step, read and write
sector, read address, force interrupt, motor and spin-up, step rates. A
drive that is not connected never shows track 0, so a restore gives up
after 255 steps, which is how TOS and EmuTOS find there is no drive B. A
drive with no disk never shows an index pulse, so a read waits until the
operating system gives up. Writing a track (formatting) completes without
keeping its data; reading a track returns nothing. `tools/mkstdisk.py`
makes a 720 KB disk with files on it.

### Not yet exact

In the model and the gateware alike (they agree with each other; these are
where they may not agree with an ST):

- **The clocks of a bus error** (60 waited here), of the E clock's
  synchronisation, and of the MFP's acknowledge are estimates.
- **Where in the line HBL and VBL arrive**, and the exact first displayed
  line and clock, are as remembered and to be settled with test programs.
- The DMA moves a sector at once when it is complete (the chip moves 16
  bytes at a time as they arrive); in the gateware the host does it.
- The PSG's output levels are linear (the chip's are logarithmic); no
  sound is written out yet, and the gateware has the PSG's registers only.
- No ACSI hard disk yet; no MIDI, serial or printer port devices.

### How the chips meet in a clock

Every chip advances at the CPU clock's edges, and what one sees of another
in a clock is as the clock before left it: the ACIAs' and the floppy
controller's interrupts reach the MFP's inputs a clock later, so does the
end of a displayed line at timer B, and a byte on the keyboard line takes a
clock each way between the ACIA and the keyboard processor. The CPU's
access to a chip lands after the cycle's wait clocks, before the next
clock's advance. The 68000 decides between instructions by the interrupt
level as the instruction's last bus event *starts* (the bus functions give
it the level then). These are the gateware's own rules (each chip takes the
others' registers at the same edge), so the model follows them.

## The ST in gateware

| Part | File | What it does |
|---|---|---|
| The machine | `rtl/st/st.v` | The 68000, the GLUE (decoding, wait states, bus errors, HBL and VBL, the interrupt level), the MMU (configuration, address folding, video base and counter), the video timing and the Shifter, the PSG's registers; ports for its memory, the keyboard line and the disk images |
| Its memory | `rtl/st/st_mem.v` | RAM and ROM in the board's SDRAM, on a fixed schedule of 16 CLKs: the CPU's access, the video's fetch, then a refresh or one access of the host |
| Its memory in DDR3 | `rtl/st/st_ddr3.v`, `rtl/st/st_sysd.v` | the same answers at the same times through Zeitlos's DDR3 PHY, on the Mozart ML2 ([board.md](board.md#on-the-mozart-ml2-memory-in-ddr3)) |
| Its display | `rtl/st/st_disp.v` | the picture for a DVI monitor at the ST's own clock, a line late ([board.md](board.md#the-display)) |
| Together | `rtl/st/st_sys.v` | `st`, `st_mem` and `st_disp`, the host's port into the SDRAM (the ROM is loaded through it), the start that puts the two schedules in step, and on a board (`HOST_WAIT`) the 68000 waiting while the host moves a floppy's sector |
| MFP 68901 | `rtl/st/st_mfp.v` | As `model/st_mfp.c`: interrupt controller, GPIP, four timers on the MFP clock |
| ACIA 6850 (two) | `rtl/st/st_acia.v` | The keyboard's, with its line; the MIDI port's, with none |
| DMA chip, WD1772 | `rtl/st/st_fdc.v` | As `model/st_fdc.c`: the commands' phases and timing, two drives' heads; sector data through the host |

Each chip, at a CPU clock edge, takes the CPU's access first and then
advances, written in the order of the C it follows. In `st.v` the
access's effects, and what the next clock's video counters and fetch will
be, are worked out a CLK before the edge (from registers that only change
at edges) and kept in shadow registers; the edge only advances. That is
what lets the whole machine meet 32 MHz. What is outside the
chip in the model is a port here:

- **RAM and ROM** are in SDRAM (below): the CPU's word and the video's
  word, each through the MMU's folding.
- **The keyboard processor** is at the other end of the keyboard ACIA's
  line: a byte out when the ACIA has sent it, a byte in when the processor
  sends one. On a board it will be the shell's firmware (from USB); in
  simulation it is the model's own IKBD code (`ikbd_host_tick`).
- **The disk images**: the host says each drive's geometry; when a sector is
  read or written (or an address read), at the clock the model does it, the
  core asks for it and the host moves the bytes between the image and RAM.

### The memory in SDRAM

The boards have one 16-bit SDRAM (32 MB). It runs at the ST's master clock,
32.085 MHz (31.2 ns), clocked inverted as mach65's is, CAS latency 2, every
access a single word that closes its row. Its schedule can be fixed because
of the GLUE: every RAM and ROM access of the 68000 lands at a CPU clock edge
to t = 1 mod 4 (the wait states align them), and every video fetch at an
edge to t = 0 mod 4. So time is cut into periods of four CPU clocks, 16
CLKs, each with a place for one of each and a third place for a refresh or
the host:

| CLK of the period (k) | 0 | 1 | 5 | 6 | 10 | 11 | 14 |
|---|---|---|---|---|---|---|---|
| CPU | ACT | READ or WRITE | word in | | (taken by the 68000 at the end of k = 10) | | |
| Video | | | ACT | READ | word in | | (taken at the edge, end of k = 14) |
| Refresh or host | | | | | REF or ACT | READ or WRITE | |

k = 0 is the second CLK of the CPU clock in which the access is worked out,
when its address is in the bus cycle's registers. The video's address is
worked out at k = 4 from the counters after the CPU's access of the period;
between then and the fetch only the line's wrap could change the video
counter, and no fetch is that close to a wrap. The CPU's write of the
period goes to the SDRAM before the video's read, so the fetch sees it, as
in the model. The part's minimum times hold with a clock to spare (tRCD,
tRP 1 clock; tRAS 2; tRC, tRFC 3; tWR 2), and a refresh every 15 periods
(7.5 us) leaves 14 of every 15 third places to the host: 1.9 MB/s.

ROM lives at word 0x400000 (8 MB in); the host's port writes it before the
ST starts. `st_sys` holds the ST in reset until the SDRAM is ready and the
host lets go, and then until the CLK of st_mem's period from which the
68000's first bus event (a fixed number of clocks after reset) falls at
k = 0 (the parameter `K0`, 10, found by the bench; a wrong `K0` sets
`phase_err`, which the bench checks).

The disk's sectors: in simulation the bench moves them straight into the
SDRAM model's array in no time, as the model does. On a board they go
through the host's port at 1.9 MB/s, 512 bytes in about 270 us, while the
model has the DMA chip finish the sector at once; the FDC has to wait for
the host (one more request line). That is for the board's shell.

### Checked against the model

`sim/st_vl.cpp` runs the gateware ST with its memory in SDRAM
(`rtl/st/st_sys.v`, and `sim/sdram_model.h` as the chip: a copy of
mach65's, which checks the part's minimum times and the refresh) beside the
model, as `sim/st_rtl.cpp` does for the 68000 alone: after every step the
CPU's registers and the clock at the end of its last bus event, after every
frame the two pictures; and every display frame at the display's pins
against the ST's picture (round 7). At the end: the SDRAM's commands kept every
minimum time, the longest gap between refreshes (7.57 us, 7.8 allowed),
and that the two schedules stayed in step.

| Check | Result |
|---|---|
| `make check-st-vl`: the test ROM, 400 frames | 9,049,645 steps and every frame the same; every check green |
| `make check-emutos-vl`: EmuTOS to its desktop, drive A opened with the mouse | 26,663,536 steps and every frame the same; the script's pixels right (about 10 minutes) |
| EmuTOS in monochrome (`st_vl -m`), 1,000 frames at 71 Hz | 17,348,804 steps and every frame the same |

Since round 6 these run with the memory in SDRAM (above); the numbers are the same as with RAM and ROM as arrays, and the SDRAM's model found no broken time.

`make synth-st` builds the whole machine with its SDRAM controller
(`st_sys`) for the 25F (CABGA256, speed 6) inside a harness that folds its
ports onto a few pins (`tools/synth/st_pins.v`), since it has more ports
than the package has pins:

| | The ST with its SDRAM controller (round 6) | The ST alone (round 5) | of which the 68000 |
|---|---|---|---|
| LUT4 (Yosys) | 14,859 | 14,078 | 7,898 |
| Logic cells (nextpnr) | 18,185 of 24,288 (74%) | 17,296 (71%) | 9,142 |
| Flip-flops | 2,886 | 2,675 | 960 |
| Block RAM, DSP | 5 DP16KD, 5 MULT18X18D | 5, 4 | 5, 1 |
| Speed after routing | 35.5 MHz (seed 1); 32 needed | 36.6, 36.0, 35.0 (seeds 1-3) | |

The proposal allowed 18 to 23 thousand LUT4 for the ST. What the shell
needs beside it (video out, USB, the card, the I/O processor) is measured
when the two are put together on the boards; 26% of the 25F is left for
it, which may be tight (the 45F on the Mozart ML2 has room).

## Running it

```
make build/st_run
./build/st_run -r <ROM> [-a disk.st] [-n frames] [-o picture.ppm] [-s script]
```

`sim/st_run.c`'s first comment lists the options; a script moves the
mouse, presses keys, saves pictures and checks pixels at given frames.

### mach68's test ROM

![The test ROM: the palette, and eight green results](img/st-test-rom.png)

`roms/st/sttest.S` (built by `make build/roms/sttest.img`) runs with no
operating system: it draws the palette as bars and checks RAM, a bus
error, the video counter, the PSG, the IKBD's reset answer, MFP timer C's
200 Hz, timer B counting display lines, and the 50 Hz VBL, one green or
red square each. `make check-st` runs it in the model and checks every
square (`tests/sttest.script`). It is ours, so it can ship on the card.

## EmuTOS

EmuTOS is the free (GPL-2) replacement for TOS that mach68 will put on
the card. `make emutos` fetches its source at a pinned commit and builds
the 192 KB image (the ST's own ROM size, at 0xFC0000) and the 256 KB one
(at 0xE00000), US English, into `build/emutos/`. Nothing of EmuTOS is
in the repository.

It needs an **m68k-elf** gcc, which `tools/emutos/build-toolchain.sh`
builds from GCC 13.2's source into /opt/m68k-elf (about 40 minutes).
Ubuntu's m68k-linux-gnu gcc will not do: under `-mshort`, which EmuTOS
uses, its `size_t` is 16 bits wide, so the calls the compiler makes itself
(memcpy for a structure copy) pass sizes EmuTOS's routines read as 32-bit
numbers, and EmuTOS crashes at once. (With that compiler it also crashes
on some files, and its libgcc is built for the 68020.)

`make check-emutos` boots the 192 KB image in the model with a 720 KB
disk in drive A (made by `tools/mkstdisk.py`, with `tests/st/README.TXT`
on it), waits for the desktop, moves the mouse to the disk's icon,
double-clicks it, and checks that the window shows the file
(`tests/emutos.script`). What that run goes through:

| | ST time |
|---|---|
| Memory sized through the MMU's folding: 1 MB | at once |
| Machine identified as an Atari ST by bus errors on the STE's, TT's and Falcon's registers | |
| Welcome screen, time from the keyboard controller's clock | 6 s |
| Drive B looked for and not found (255 steps) | |
| GEM desktop (60 Hz: EmuTOS's US image sets it) | 15 s |
| Drive A's window, read through the DMA chip and the WD1772 | 21 s |

The model runs about 2.5 times as fast as an ST on one core of this
machine.

![EmuTOS's welcome screen](img/st-emutos-welcome.png)
![The desktop in monochrome (640 x 400, 71 Hz)](img/st-emutos-mono.png)

What the boot found wrong in the 68000 model: DBcc, when its counter
runs out, went on from the wrong place. No single-step test has a
counter that runs out (their registers are random); EmuTOS's memset
does it at once. Fixed, and now one of `make check-misc`'s checks.

### Your own TOS

A 192 KB TOS 1.0x image (from your own ST) runs in its place: `-r tos.img`.
It is not tried here, because none can be obtained here.
