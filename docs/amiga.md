# The Amiga: plan

**Status (round 12): the A500 model passes our test ROM, and AROS boots
in it from its boot floppy to Workbook, AROS's Workbench, with the
pointer following the mouse and keys reaching its shell.** No gateware
yet.

![AROS in the A500 model, booted from its floppy: Workbook (lines doubled)](img/aros-workbook-model.png)
Decided with the user, 2026-12-08.

## Boards and models

Every mach68 machine is built for every board; the bigger FPGAs get more.

| Board | FPGA | Memory | Sound | USB host ports | Amiga models |
|---|---|---|---|---|---|
| Lakritz | 25F | 32 MB SDRAM | sigma-delta (L, R) | 2 | A500, A600 |
| Konfekt | 12F (the 25F's die: the open tools use it as a 25F) | 32 MB SDRAM | sigma-delta, 3.5 mm out | 1 | A500, A600 |
| Mozart + Sechzig ML0 | 25F | 32 MB SDRAM | PT8211 on Mozart | 2 | A500, A600 |
| Mozart + Sechzig ML1 | 45F | 32 MB SDRAM | PT8211 on Mozart | 2 | A500, A600, A1200; A4000 later |
| Mozart + Sechzig ML2 | 45F | 512 MB DDR3L | PT8211 on Mozart | 2 | A500, A600, A1200; A4000 later |

The model is a setting of one design, not a design each:

| Model | CPU | Chipset | Memory | Disks | Why |
|---|---|---|---|---|---|
| **A500** | 68000, 7.09 MHz (PAL) / 7.16 (NTSC) | ECS in its OCS setting | 512 KB chip + 512 KB "slow" at $C00000 | floppy images | the game machine: most games and demos were written for it |
| **A600** | 68000 | ECS (1 MB chip, 2 MB with the 8375's setting) | chip, and fast RAM as an option | floppies; Gayle's IDE with a hard-disk image on the card (no PCMCIA) | the everyday Workbench machine |
| **A1200** | 68EC020, 14.18 MHz, its instruction cache | AGA | 2 MB chip, fast RAM as an option | floppies, IDE | the AGA game machine |
| A4000 (later) | 68030/040 with MMU (and FPU) | AGA | fast RAM | IDE | the workstation; the same core as the 68040-class track (NetBSD, Linux) |

Not planned as models: the A2000 (an A500 with slots: its slots become
options on any model, fast RAM and the hard disk), the A3000 and CD32.

**OCS and ECS**: one ECS chipset with an OCS setting. ECS is OCS's superset:
Agnus addresses 1 MB (2 MB) of chip RAM, PAL or NTSC set by software,
programmable beam counters (31 kHz productivity modes), larger blits;
Denise adds super-hires, sprites in the border, border blanking and an ID
register. OCS software nearly always runs on ECS; the breaks people
remember came from Kickstart 2.0 and the 68020, not the chips. The OCS
setting makes ECS's own registers inert, answers as OCS's chips do, and
maps memory 512 KB + 512 KB, for the rest.

**Exact first, then our own accelerators**: every model first as the real
one, cycle for cycle (the A1200's 68EC020 timed from Motorola's manual: the
SingleStepTests set has the 68000 only, so the 68020 needs a verification
plan of its own). Accelerators (a faster CPU from fast RAM, more memory)
come after, as options, and say they are not exact.

## The shell

One slimmer shell for every board: Zeitlos's USB controller (hubs, low
and full speed, as mach65 has it) everywhere, the Lakritz and Konfekt
included; the 45F boards add the menu and more. The ST on the Lakritz was
112% of the 25F with that controller, so the shell shrinks first (the I/O
processor's memory, the text) and is proved with the ST.

## How

As the ST: a model in C first, its own test ROM, then AROS's free
Kickstart replacement booting in it; then the gateware, in lockstep with
the model, its chips synthesized for the 25F as soon as each exists (the
25F is the risk). Only free firmware on the card (AROS's ROM); users bring
their own Kickstart and Workbench. AROS's sources may be read for what it
expects of the hardware; nothing is taken from them
([cleanroom.md](cleanroom.md)). The display: PAL as 720 x 576's shape,
NTSC as 640 x 480's ([display.md](display.md)); NTSC's lines alternate 227
and 228 colour clocks, so its display lines are cut from pairs of the
machine's lines, every one the same length. Paula's sound to each board's
DAC.

Place-and-route is run for the Lakritz and the Mozart ML2 (the boards being
tried); the other three are built when asked.

## Order

1. The A500 model in C: the 68000 (E clock, VPA), memory map with the ROM
   overlay, the two 8520 CIAs, the custom registers, interrupts, beam
   counters, DMA slots, the copper, bitplanes, sprites, the blitter,
   Paula's audio and disk DMA; floppies as .ADF made into MFM; our test
   ROM; then AROS's ROM to its boot screen and from a disk.
2. Alongside: the shell slimmed so Zeitlos's USB fits the 25F (the ST on
   the Lakritz first); the ST on Konfekt, ML0 and ML1 (pins).
3. The A500/A600 in gateware, in lockstep with the model (round 13: the
   A500 runs our test ROM and AROS as the model does, its memory in
   SDRAM); then on the Lakritz.
4. AGA and the 68EC020 for the 45F boards; then the A4000 and accelerators.

## The model so far (round 11)

`model/amiga.c`, `model/amiga_cia.c` (`make check-amiga`, `sim/amiga_run.c`):

- the memory map: chip RAM (512 KB, 1 or 2 MB) with the ROM overlay
  (CIA A's port A bit 0) at reset, slow RAM at $C00000, the CIAs at
  $BFE001 (A, the low byte) and $BFD000 (B, the high byte), the custom
  registers at $DFF000, the ROM at $F80000 (256 KB mirrored at $FC0000);
- the chip bus: a slot every CCK; refresh, disk, audio and sprite slots
  held (their DMA to come); the bitplanes' fetch in the HRM's order, from
  DDFSTRT to the block after DDFSTOP, then the modulos; the copper on free
  even slots (MOVE, WAIT, SKIP, the danger bit, the restart at the
  frame's start, COPJMP); the 68000 on free even slots, waiting for one;
  the CIAs through VPA and the E clock;
- the beam: 227 CCKs a line, 313 lines (312 for an interlaced short
  frame), VPOSR (LOF, Agnus's ID: OCS or ECS, PAL or NTSC), VHPOSR;
- Denise: up to six planes, lores and hires, scrolling (BPLCON1),
  extra half-brite, the display window; colour 0 outside it;
- Paula's interrupts: INTENA, INTREQ, the levels, CIA A to PORTS (2), CIA
  B to EXTER (6), VERTB; autovectors through VPA;
- the CIAs: ports, both timers (continuous, one-shot, B counting A's
  underflows), the event counters (A: vertical syncs, B: horizontal) with
  latching and the alarm, the ICR, the serial port's byte;
- the blitter: area mode (four channels, the shifts, the first- and
  last-word masks, the modulos, descending mode, inclusive and exclusive
  fill), line mode (the octants, the error term, the texture, one dot a
  line); BBUSY, BZERO, the BLIT interrupt; its slots after the copper's,
  before the 68000's (which gets one after three in a row unless
  BLTPRI). Its slot pattern per channel combination, and D written a word
  late, are not modelled yet;
- the extended ROM at $E00000 (AROS's second half);
- the floppy (`model/amiga_disk.c`): DF0 on CIA B's port B (/STEP, DIR,
  /SIDE, /SEL0, /MTR latched as /SEL0 falls) and CIA A's port A (/CHNG,
  /WPRO, /TK0, /RDY while selected), the index on CIA B's /FLAG once a
  turn, a word every 32 us (227 CPU clocks), 6,334 words a track; Paula's
  disk DMA (DSKLEN written twice, DSKSYNC and WORDSYNC, DSKSYN and
  DSKBLK, reading and writing); .ADF made into AmigaDOS's MFM tracks, and
  written MFM decoded back (every track of AROS's floppy survives the
  round trip);
- sprites: DMA in their slots (POS and CTL, then DATA and DATB from VSTART
  to VSTOP, the next pair), manual mode, attached pairs, priority against
  the playfield (BPLCON2), inside the display window;
- the keyboard: bytes into CIA A's serial port as the keyboard sends them
  (inverted, rotated), the power-up stream ($FD, $FE), one byte at a time
  after the 68000's handshake (SPMODE out and back) or 143 ms;
- the mouse: JOY0DAT's counters, the left button on CIA A, the right on
  POTGOR.

Our test ROM, `roms/amiga/atest.S`, checks chip RAM, the overlay, CIA
A's one-shot timer, VERTB at 50 Hz against CIA A's counter, the beam, a
copper MOVE, a PAL frame's 313 lines on CIA B's counter and a CIA
interrupt at level 2; all pass, and the copper paints its background.

**AROS** (`make check-aros`): AROS's nightly ROM of 2026-12-07 boots to
its boot screen, "waiting for bootable media", in 6 to 12 seconds of
machine time (the logo and the drive icons, animated). Found on the way:
the bitplane fetch runs in windows of eight CCKs in hires too, so a hires
line of DDFSTRT $3C to $D4 is 40 words, not 39.

**AROS from its floppy** (`make check-aros-floppy`, about 15 s): with
AROS's boot floppy in DF0 it boots from the disk, opens its shell and
runs the floppy's startup, which asks for the AROS Live CD; the mouse
presses Cancel (the pointer is a sprite), and the startup goes on to
Workbook with the RAM disk and the floppy's icons (Chip 449K, Fast 244K:
the A500's 512 KB at $C00000). Keys typed reach its shell. Found on the
way: the keyboard must wait until the 68000's handshake is over, not
merely begun.

To come: Paula's serial port and ADKCON's audio attach modes, HAM, dual playfield, collisions,
the second mouse port and joysticks, more drives, interlace in the model's
picture (both fields), the ECS registers beyond the IDs, the A600's IDE;
and every timing in this list checked.

## The A500 in gateware (round 13)

`rtl/amiga/amiga.v` is the model's machine in gateware, clock for clock:
the 68000 (`rtl/cpu/m68`), Agnus (the beam, the slots, the copper, the
bitplanes, the sprites' and the disk's DMA, the blitter), Denise,
Paula's interrupts and disk DMA, the two 8520s (`rtl/amiga/amiga_cia.v`),
the keyboard's queue and the mouse's counters, DF0's lines.

**Timing.** CLK is the Amiga's master clock, 28.375 MHz, four times the
68000's; a colour clock (CCK, a slot) is eight CLKs, ph 0..7, and the
model's `cck()` is done at the edge that ends ph 7 (the commit), in the
model's order. Around it:

| ph | what |
|----|------|
| 0  | the 68000's access, if one is due: in chip or slow RAM, or a custom register, in the slot it was granted at the commit; a CIA's after its E clock wait. Denise takes her copy of the registers she draws with (the 68000's write at the same edge leaves her the old values) |
| 1..4 | Denise draws the CCK's four hires pixels from her copy |
| 1  | the 68000's ROM read, at its cycle's start; the coming slot's owner, and for a read its address, go to memory |
| 6  | the word under the drive's head is asked for |
| 7  | the commit, with the slot's word |

A 68000 cycle that starts after ph 1 can still take the slot from the
blitter (the model's rule); the blitter then only loses a read. When the
68000 owns the slot at ph 1, its own read goes out there instead, so
its word is in by the commit; a write, or a read it got at once, goes out
with the commit.

**Memory** (`rtl/amiga/amiga_mem.v`): the board's SDRAM at twice CLK
(56.75 MHz, CAS latency 2), a bank for each kind: chip RAM, slow RAM, the
ROMs, the host's. A CCK is 16 of its clocks, with a fixed schedule: the
access the commit leaves (a DMA write, or the 68000's), then the coming
slot's read (its word in time for the commit), the 68000's ROM reads in
their own bank alongside, a refresh in a CCK with no slot read, and the
host's access (bank 3 while the machine runs). `rtl/amiga/amiga_sys.v`
holds the machine until the SDRAM is up and the host lets go, and starts
it so that its CCKs are the controller's.

**The display** (`rtl/amiga/amiga_disp.v`): the master clock is the pixel
clock. An Amiga line (1,816 CLKs) is two display lines of 908 (31.25 kHz)
and a frame of 313 lines is 626 (49.9 Hz), in 720 x 576's shape: 720 of a
line's 908 hires pixels shown (x 218..937, black past 907),
lines 28..312 shown (then three black), a line late, from a buffer of two
lines. The place centres a standard display window ($81..$1C1, lines
$2C..$12C): 40 hires pixels of border either side, 16 lines above and below.
(It was 757 across from x 150 and line 25 at first: such a window sat low
and to the right, and a monitor that took the mode as 720 x 576 cropped the
right; seen on the Lakritz.)

**Checked** (`sim/amiga_vl.cpp`): the gateware in lockstep with the model,
every step of the 68000 (registers, and the clock at the step's last bus
event), every picture; with `AMIGA_VL_CCK`, the chips' state at every CCK
too. `make check-amiga-vl`: our test ROM, its memory as the bench's array
answering as late as the machine allows. `make check-amiga-svl`: the same
with the memory in SDRAM (`rtl/amiga/amiga_sys.v` against
`sim/sdram_model.h`, which checks the part's minimum times) and the
display's every shown row against the picture.

**On a board** (`boards/amiga`, `make bit-amiga-lakritz`; run on the
Lakritz: [status.md](status.md), rounds 14 and 15): `boards/amiga/amiga_board.v` is the system: the machine with its
memory and display, DF0's track buffer (`rtl/amiga/amiga_track.v`: the
6,334 MFM words of the track under the head, in block RAM), the I/O
processor (`shell/rtl/sh_iopam.v`: the ST's with the Amiga's registers),
the text over the picture, DVI out, USB (the small HID hosts on the 25F:
Zeitlos's controller, which takes hubs, does not fit beside the A500
yet). One PLL makes the master clock (28.364 MHz from the Lakritz's 48 MHz:
400 parts in a million slow), twice it for the SDRAM and the DVI's bit
clock, all on the same edges. The firmware (`shell/fw/amiga_main.c`) reads
the card's `\SYS\MACH68\AMIGA`: `KICK.ROM` (256 or 512 KB: AROS's
`aros-rom.bin`, or the user's own Kickstart), `EXT.ROM` (512 KB at $E00000,
AROS's `aros-ext.bin`) and `DF0.ADF`; loads them into the SDRAM and lets
the machine go (an A500 with 512 KB of chip RAM and 512 KB at $C00000);
then fills the track buffer whenever the head is on another track (made
into MFM as the model makes it; a track the machine wrote is decoded back
into the image and onto the card first), and brings USB keys (as the
Amiga's raw key codes) and the mouse. While the buffer is being filled
the head reads nothing, as from an unformatted track: on the model the
track is there at once, but AmigaDOS waits for the head to settle after a
step for longer than the firmware takes. `make check-amiga-board`
(`sim/amiga_board_tb.cpp`): from power-on with a card image, the picture
taken from the display's pins.

**Size** (`make synth-amiga`, the 25F): the machine with its SDRAM
controller is 21,886 of 24,288 logic cells (90%), 5,315 flip-flops, 5 block
RAMs. The ST's shell took about 4,300 more. Most of the chips' logic is
in the chains of multiplexers before registers that many things write
(the DMA pointers above all) and in 26 separate pointer adders; Agnus keeps
its pointers in one register file with one adder, and so will this, to
make room on the 25F. With yosys's `-abc9` mapping (now used for the
Amiga's builds) the same is 18,174 cells (74%), and the whole Lakritz
build, shell included, 22,545 (92%), 51 of 56 block RAMs, the master clock
at 35.5 MHz after routing for the 28.36 needed. That is with the small HID
hosts for USB (no hubs); Zeitlos's controller needs about 3,200 more cells,
which the pointers' register file should free.

## Audio, settings and a demo (round 14)

**Paula's audio** (`model/amiga.c`'s `audio()`, `rtl/amiga/amiga.v`'s
`audio_ch`): the four channels, each a CCK after the slots: the word its
slot brought ($0D, $0F, $11, $13: Agnus fetches at the channel's pointer
when the channel asked), then its state machine, the HRM's states: 0 idle;
1 DMA started, its first word awaited; 5 the second (the first is then the
one played); 2 and 3 the word's high and low byte, each for AUDxPER CCKs;
taking the waiting word asks for the next. The pointer and the length
restart from AUDxLC and AUDxLEN with the waveform's last word, and the
channel's interrupt (INTREQ bits 7..10, level 4) asks for the next
waveform's registers then, and as DMA starts. Without DMA a word written to
AUDxDAT is played and the interrupt asks for the next. Each channel's
sample (the byte times the volume) is worked out in the model (`aud_out`);
the gateware's goes out to sound over HDMI next. Not yet: ADKCON's attach
modes; the exact CCK at which each state changes is the HRM's reading, to
check against a real machine. The test ROM's square 8 checks it (DMA on
two channels at different periods and lengths, a word without DMA on a
third, the interrupts stopping with the DMA), in lockstep at every CCK.

**CONFIG.TXT** (in `\SYS\MACH68\AMIGA`, optional): `chip 512|1024|2048`
(1 MB and 2 MB as with the ECS Agnus), `slow 0|512|1024|1536`, `fast
0|4096` (round 16). The firmware says on the screen what it set.

**Floppies** (`tools/mkadf.py`): an OFS floppy from files, with our own
boot block (it asks exec for dos.library's resident and returns its init,
the boot block protocol; nothing on the disk is anyone else's), or
`--reboot` to put that boot block on an existing image in place of the
one `Install` wrote (Commodore's code).

**A demo that runs on AROS: ORDO** (Steffest, 2024; MIT licence, its
source and disk at github.com/steffest/ordo). Written to be system-friendly
in C so that it runs on AROS and MorphOS too; its disk holds only its own
files. On AROS it needs 1 MB of chip RAM (`chip 1024`): with 512 KB it says
"Failed to allocate chip memory", AROS keeping more chip RAM for itself
than Kickstart 1.3. In the model it loads with its own progress bar, plays
its music through the audio channels and runs its title sequence. On a
card: `python3 tools/mkadf.py DF0.ADF --reboot ordo/assets/ordo.adf`,
`KICK.ROM` and `EXT.ROM` AROS's, and `CONFIG.TXT` with `chip 1024`.

**The CD-ROM drive** (round 15; `model/amiga_ide.c`, `rtl/amiga/amiga_ide.v`,
`model/atapi.c`): with `CD0.ISO` on the card (an ISO image: the AROS Live CD
from the same nightly as the ROMs) the machine gets the A600's Gayle IDE
port with an ATAPI CD-ROM drive on it. The A500 never had one, but AROS's ROM
looks for it on any machine, and its boot floppy then makes the CD the
system disk: no "insert AROS Live CD" requester, all of AROS's commands,
libraries and programs. The port as AmigaOS's and AROS's drivers use it:
the drive's registers every 4 bytes from $DA0000 (the byte registers on
the high byte), the same again at $DA2000 (the shadow bank the drivers use
for the data register), the alternate status and device control at
$DA1018; Gayle's interrupt request at $DA9000 (bit 7, cleared by writing 0)
and enable at $DAA000, the drive's line on PORTS (level 2); Gayle's ID at
$DE1000 ($D0, a bit a read). The drive is two halves. Its ATA side (the
registers, the phases of a PACKET command, the interrupt, the time each step
takes, in CCKs) is the model's and the gateware's, the same step for step
and checked in lockstep; the 68000's accesses to the port wait two clocks
(as a CIA's wait for the E clock) so that both see the drive at the same
CCK. Its answers (what each packet command returns: INQUIRY, READ CAPACITY,
READ(10), READ TOC, MODE SENSE, GET CONFIGURATION and the rest; sectors from
the image) are `model/atapi.c`, one file, compiled into the model and into
the I/O processor's firmware: when the gateware's drive goes busy with a
packet or a block it asks the I/O processor, which runs the same code,
writes the words into the drive's one-sector buffer and gives the result;
the drive stays busy its own time (2 ms a sector: about a 7x drive) or
longer if the answer comes later (the card's sectors through `fat_lba_at`).
In lockstep the bench answers in the I/O processor's place. The byte order:
the data register gives the drive's byte stream in order, the first byte of
each pair in the high byte, as the Amiga's wiring does, so a CD's sectors
arrive as they are and IDENTIFY's words are swapped (AROS swaps them back).
Found on the way: AROS resets the drive with EXECUTE DEVICE DIAGNOSTIC, and
writes the data at $DA2000.

**Sound out** (round 15): each channel's byte times its volume (0 to 64),
channels 0 and 3 on the left, 1 and 2 on the right (`aud_l`, `aud_r` of
`rtl/amiga/amiga.v`, the model's `aud_out`); on the Lakritz a first-order
sigma-delta modulator at the master clock drives each of the two sound pins
(AUDIO_L, AUDIO_R), which the board filters. No filter of the A500's own
(its 4.5 kHz low-pass and the LED filter) yet.

**Memory for the Live CD.** With the CD as the system disk AROS loads much
more: with 1 MB of chip RAM its desktop's posixc.library does not load; with
2 MB (`chip 2048`) Workbook shows the Live CD's icon, and its drawers. In the
model: the boot floppy, then about 2 minutes to the icons.

**More memory** (round 16). The 68000's 24-bit bus allows 2 MB of chip RAM,
1.5 MB of slow RAM ($C00000 to $D7FFFF, as trapdoor boards gave the A500)
and 8 MB of Zorro II Fast RAM ($200000 to $9FFFFF). Slow RAM now goes to
1.5 MB (`slow 1536`; in the SDRAM's bank 1). Fast RAM: a 4 MB board
(`fast 4096`) found by AutoConfig, as a real expansion is: until configured
it answers at $E80000 with its description (Zorro II, memory for the free
list, 4 MB; manufacturer $0D68 and product 1, our own numbers, not
registered), each byte as two nibbles in D15-D12, inverted but the first;
the OS writes its place to $E80048 (or shuts it up at $E8004C); a reset
unconfigures it. It sits in the SDRAM's bank 2 beside the ROMs (from 4 MB)
and the 68000 reaches it through the ROM's two slots a CCK, which now
also write: no waiting for chip DMA, as on a real board. In the model AROS
finds both: with `chip 2048`, `slow 1536`, `fast 4096` Workbook shows
"Chip: 1977k, Fast: 2954k" (it moves its own data out of chip RAM), against
about 830 KB of chip RAM free with 2 MB alone. Fast RAM is a build option
(`FAST`): **not in the Lakritz's build**, the 25F has no room for it (the
build grew to 99.3% and would not route); on for the ML2's 45F and in the
model and benches. On the Lakritz, `chip 2048` with `slow 1536` gives
AROS 3.5 MB.

**Found on the way: an AROS bug.** Mandarine's *System: Zoetrope* (2015,
MIT) builds its display with 1.3's calls (MakeVPort, MrgCop, LoadView)
and no ViewPortExtra. AROS's amiga-m68k graphics (in `aros-ext.bin` of the
2026-12-07 nightly, the loop at $E0899E) walks the View's ViewPorts, calls
`GfxLookUp()` on each and uses the result without checking it: for such a
ViewPort it is NULL, so it reads the long at $28 (the Line-A vector,
$FE5424 in the ROM) as a ViewPortExtra's field and links it into a list,
which a later walk follows into the ROM: "Software Failure ... Illegal
address access" (from AROS's serial log, which `AMIGA_SERIAL=1` shows
with `amiga_run`). Traced with `amiga_run -T` and `AMIGA_WATCH`; to report
to AROS. The demo's packed disk image had a second problem, a corrupt
table after its decruncher ran; its unpacked program (in its repository)
on a disk made by `tools/mkadf.py` does not.

## AROS's ROM

AROS's ROM is two images, `aros-rom.bin` (512 KB at $F80000) and
`aros-ext.bin` (512 KB at $E00000). `tools/aros/from-iso.sh` takes them
from a nightly's amiga-m68k boot CD (the `amiga-m68k-boot-iso` archive on
aros.org's nightly page, `boot/amiga/`) into `build/aros/`; the boot
floppy's `aros.rom.gz` is the same system linked for RAM, for AROS's
loader on an Amiga already running a Kickstart, and is not what the model
starts from. The boot floppy (`amiga-m68k-boot-floppy`, an .lha) goes in with
`tools/aros/from-floppy.sh` (needs `lha`), as
`build/aros/bootdisk-amiga-m68k.adf`. `tools/aros/build.sh` is to build them from AROS's source, as
EmuTOS is built: AROS's build makes its own m68k-aros compiler from GNU's
sources (binutils, gcc, gmp, mpfr, isl), which the session that wrote it
could not reach, so it has not been run to the end yet.
