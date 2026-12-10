# Status

The round-by-round record while mach68 is being built (mach65 kept
one until its release). Plan: the proposal, rev 2 (2026-12-06), in the
Machdyne project.

## Where it stands

| Phase | | State |
|---|---|---|
| 0 | repository, documents, vector fetch, harness, `make check` | **done** |
| 1 | the 68000 | **model done**. **Gateware done in simulation**: microcoded; all 317,500 single-step tests pass, and it runs the test ROM and EmuTOS in lockstep with the model; 37% of a 25F, 34.6 MHz of the 32 needed. Still to come: the E clock in the processor and bus arbitration (BR/BG, for the Amiga) |
| 2 | the ST in simulation | **done**: the whole ST in gateware (`rtl/st`) boots EmuTOS to its desktop in Verilator, in colour and monochrome, the same as the model at every instruction and every frame; 71% of the 25F at 35-36 MHz. The PSG's sound, ACSI and the DMA's real bus cycles remain |
| 3 | the shell and the ST on both boards | **The Lakritz has run on a board**: from power-on, EmuTOS loaded from the card to its desktop on a monitor (round 8's bitstream, 2026-12-08); the display reworked after for that monitor (rounds 9 and 10: [display.md](display.md); round 10 not yet tried on the board); [board.md](board.md#on-the-board). In simulation: RAM and ROM in SDRAM; the display at 7/8 of the ST's clock in standard modes' shapes; the I/O processor's firmware loads EmuTOS from a card and serves the floppy, and EmuTOS reaches its desktop from power-on in Verilator ([board.md](board.md)); the bitstream fits the 25F (92%) and meets 32 MHz (round 10: 34.0 MHz). **Mozart ML2 (DDR3) done in simulation** (round 8): the memory in DDR3 through Zeitlos's PHY at exactly twice the ST's clock, in lockstep with the model, and EmuTOS's desktop from power-on; its design places and routes on the 45F (77%) and meets its clocks, but this nextpnr crashes writing it (a newer one is needed). Still to come: the ML2 on a board, keyboard, mouse and floppy checked on the Lakritz, keyboard and mouse checked in simulation, a menu |
| 5 | the Amiga | **the A500 in gateware, run on the Lakritz** (rounds 11 to 15): the model passes our test ROM and boots AROS from its floppy to Workbook; the gateware (`rtl/amiga`) runs the test ROM and AROS (to Workbook from its floppy, and with the Live CD) in lockstep with it, every step, picture and CCK the same. **On the Lakritz** (2026-12-09): AROS boots from its floppy to Workbook on a monitor with a USB mouse and keyboard (round 13's bitstream); ORDO, an MIT-licensed demo, runs with Paula's audio and 1 MB of chip RAM (round 14's); with `CD0.ISO` on the card the AROS Live CD mounts on the Gayle IDE CD-ROM drive and AROS runs its commands and programs from it, with 2 MB of chip RAM (round 15's). Still to come: sound heard (it goes out on the audio pins), room on the 25F (98% now), Fast RAM on a board (done in the model and gateware; no room on the 25F), interlace on the display, the A600 as a model |
| 4, 6 onward | | not started |

## Round 16 (2026-12-09): more memory: 1.5 MB of slow RAM, a Fast RAM board

- **Slow RAM to 1.5 MB** ($C00000 to $D7FFFF, `slow 512|1024|1536` in
  CONFIG.TXT), in the model, the gateware (SDRAM bank 1) and the firmware.
  The model's slow RAM folded $C80000-$CFFFFF onto $C00000 at 1.5 MB (its
  size less one used as a mask); fixed.
- **A 4 MB Zorro II Fast RAM board** with AutoConfig at $E80000
  ([amiga.md](amiga.md#audio-settings-and-a-demo-round-14)), in the model
  and the gateware: SDRAM bank 2 from 4 MB, reached through the ROM's two
  slots a CCK (which now also write), so the 68000 never waits for chip
  DMA there. In the model AROS configures it and moves its own data out of
  chip RAM: Workbook's title "Chip: 1977k, Fast: 2954k" with `chip 2048`,
  `slow 1536`, `fast 4096`.
- **Checked**: the test ROM in lockstep at every CCK; AROS with 1.5 MB slow
  and 4 MB Fast in lockstep, 900 frames, the same throughout; the same with
  the SDRAM controller and the SDRAM's model (600 frames, 0 timing errors);
  the board from power-on with `chip 2048`, `slow 1536`, `fast 4096` in
  CONFIG.TXT (settings $DE).
- **Not on the Lakritz**: with Fast RAM the build was 24,129 of 24,288
  cells (99.3%) and would not route (both of nextpnr's routers, two seeds).
  Fast RAM is a build option (`FAST`), off in the Lakritz's: 23,844 cells
  without it, routed with seed 1 (slowly: about 1.4 million router
  iterations), the master clock 30.7 MHz for the 28.36 needed. The 25F is
  full; Fast RAM waits for the ML2 (45F), or for room made on the 25F.

## Round 15 (2026-12-09): the AROS Live CD, sound out, room on the 25F

- **Room** (the Lakritz build 97% to 92% before this round's additions):
  abc9's delay target set to the clock the logic needs (`ABC9_D`, 12 ns:
  left to itself abc9 copied logic to make every path as fast as it could,
  the chips 15% bigger so); Denise's colour looked up a CLK after the
  colour's number (else synthesis copied the whole pixel into the 32-way
  choice); the DMA's words for registers (BPLxDAT, SPRxPOS/CTL/DATA/DATB,
  AUDxDAT) on the register bus, as Agnus puts them, so each register has
  one writer. The chips 9,223 to 7,431 LUTs. All in lockstep: the test ROM
  at every CCK, AROS's boot screen (700 frames).
- **The CD-ROM drive** ([amiga.md](amiga.md#audio-settings-and-a-demo-round-14)):
  the A600's Gayle IDE port with an ATAPI drive, a setting, on when
  `CD0.ISO` is on the card. The model's (`model/amiga_ide.c`) and the
  gateware's (`rtl/amiga/amiga_ide.v`) ATA side step for step; the answers
  (`model/atapi.c`) one file for the model and the I/O processor. In the
  model, AROS boots from its floppy, finds the Live CD (no requester) and
  Workbook shows its icon (with 2 MB of chip RAM: at 1 MB the desktop's
  posixc.library does not load). In lockstep, the floppy and the CD: 1,300
  frames (23,491,428 steps), the same throughout; it found the drive's word
  count one bit short for a 2,048-byte sector at frame 302 first.
- **Sound out**: the channels mixed as the A500 does (0 and 3 left, 1 and 2
  right) and a sigma-delta stream on the Lakritz's two sound pins.
- **Size**: 23,871 of 24,288 logic cells (98%) with the drive and sound; the
  master clock 32.0 MHz after routing for the 28.36 needed. The 25F is full:
  anything more on it needs room made first.
- **On the board** (2026-12-09): ORDO ran (round 14's bitstream), as slowly
  as its author's video shows: it is meant to; the Live CD (this round's):
  AROS found the drive and the disc, made the CD its system disk and ran its
  commands from it. A first try failed with "file is not executable": the
  card's 63 MB file system had cut `CD0.ISO` short at 44 MB; on the card
  remade to its full 30 GB, it loads. The firmware's FAT code was checked on
  a FAT32 volume with 32 KB clusters (4,000 sectors of the ISO, in order,
  backwards and at random, all right).

## Round 14 (2026-12-09): the Lakritz, audio, a demo

- **On the board**: round 13's bitstream on the Lakritz boots AROS from
  its floppy to Workbook; mouse (both buttons) and keyboard work; the
  picture sat low and to the right (the display showed from x 150 and line
  25, 757 across, and the monitor took it as 720 x 576 and cropped the
  right). **Display** (`rtl/amiga/amiga_disp.v`): now 720 across from x 218
  and from line 28, a standard display window in the middle; the monitor
  scales 720 x 576 to its panel (with no EDID wires on the Lakritz, the
  board cannot know the panel's shape).
- **Paula's audio** (model and gateware): four channels, their DMA slots,
  the HRM's state machine, the interrupts
  ([amiga.md](amiga.md#audio-settings-and-a-demo-round-14)); the test ROM's
  square 8 checks it; lockstep at every CCK with the channels' state
  compared (`AMIGA_VL_CCK`), 150 frames the same throughout, also in SDRAM.
  Sound does not go out yet.
- **`CONFIG.TXT`** on the card: chip RAM 512 KB, 1 MB or 2 MB, slow RAM on
  or off. **`tools/mkadf.py`**: floppies from files, our own boot block.
- **A demo**: ORDO (Steffest, MIT) runs on AROS in the model with 1 MB of
  chip RAM, music through the audio channels. Mandarine's *System:
  Zoetrope* (MIT) finds an AROS bug (graphics: `GfxLookUp()`'s NULL used,
  traced; [amiga.md](amiga.md#audio-settings-and-a-demo-round-14)).
- **Benches**: `amiga_run -T F N` (a trace after frame F), `AMIGA_SERIAL`
  (AROS's serial log), `AMIGA_WATCH`, `AMIGA_DUMP`.
- **Size**: the Lakritz build is 23,654 of 24,288 logic cells (97%), the
  master clock 34.2 MHz for 28.36; the pointers' register file is now
  needed before anything else goes in.

## Round 13 (2026-12-08): the A500 in gateware

- **`rtl/amiga/amiga.v`** (new): the model's A500 in gateware, clock for
  clock ([amiga.md](amiga.md#the-a500-in-gateware-round-13)): the 68000,
  Agnus (beam, slots, copper, bitplanes, sprite and disk DMA, the
  blitter), Denise, Paula's interrupts and disk DMA, the two 8520s
  (`rtl/amiga/amiga_cia.v`), DF0's lines, the keyboard's queue, the mouse.
  CLK is the master clock (28.375 MHz); a CCK is eight CLKs, the model's
  `cck()` done at the edge that ends them, the 68000's access and
  Denise's copy of her registers at the next, the coming slot's read sent
  to memory the one after.
- **`rtl/amiga/amiga_mem.v`** (new): the SDRAM at twice CLK with a fixed
  schedule in each CCK's 16 clocks, a bank for each kind of memory;
  **`rtl/amiga/amiga_sys.v`** (new): the machine with it, started in step
  with it; **`rtl/amiga/amiga_disp.v`** (new): the display, the master
  clock as pixel clock, a line doubled, 720 x 576's shape at 50 Hz.
- **`sim/amiga_vl.cpp`** (new): the gateware in lockstep with the model
  (`make check-amiga-vl`; with the SDRAM model, `make check-amiga-svl`;
  AROS, `make check-aros-vl`); `AMIGA_VL_CCK` compares the chips' state at
  every CCK. The model gained a hook for it (`cck_hook`). Results: the test
  ROM, 150 frames (1,797,984 steps) the same throughout, also in SDRAM (no
  error against the part's times; refreshes at most 9.3 us apart) and on
  the display (every shown row); AROS to its boot screen, 700 frames
  (13,136,935 steps) the same at every step, picture and CCK; **AROS from
  its boot floppy to Workbook**, 3,300 frames (78,705,188 steps: the disk's
  DMA, the drive, sprites, the mouse) the same at every step and picture.
- **The model** (found by the lockstep): a 68000 shut out by a long blit
  with BLTPRI gave up waiting after 100,000 clocks and read anyway; it
  now waits as long as the blit lasts.
- **The bench** (found on the way): a step of the 68000 can take in two
  frames' ends, or run on well into the next frame (that same blit), so the
  model's picture is now taken at the CCK that ends its frame, and the two
  pictures are matched by the frames' own numbers.
- **On a board** ([amiga.md](amiga.md#the-a500-in-gateware-round-13)):
  `boards/amiga/amiga_board.v` (the machine, DF0's track buffer
  `rtl/amiga/amiga_track.v`, the I/O processor `shell/rtl/sh_iopam.v`, the
  text, DVI, USB), `boards/amiga/top_lakritz.v` and its one PLL
  (`boards/amiga/amiga_clk_lakritz.v`), the firmware
  `shell/fw/amiga_main.c` (the ROMs and DF0.ADF from the card, the track
  buffer kept in MFM, USB keys as raw key codes, the mouse); `make
  bit-amiga-lakritz`; `make check-amiga-board` (`sim/amiga_board_tb.cpp`,
  from power-on with a card image). In Verilator the firmware loads AROS's
  ROMs and lets the machine go 3.2 s after power-on (5.9 s with the floppy
  too: the card is read at about 330 KB/s), the display holds its shape
  (626 lines of 908 clocks), and the SDRAM keeps its times; AROS's boot
  screen comes up on the display's pins (`make check-amiga-board`, 17 s of
  board time).
- **Size and speed**: with yosys's usual mapping the machine and its SDRAM
  controller were 21,886 of the 25F's 24,288 logic cells (90%), too many
  beside a shell; with `-abc9` (now used for the Amiga's builds) 18,174
  (74%), 35.3 MHz. **The whole Lakritz build** (`make bit-amiga-lakritz`,
  seed 1): 22,545 cells (92%), 7,181 flip-flops, 51 of 56 block RAMs, one
  PLL; after routing the master clock reaches 35.5 MHz for the 28.36
  needed, the SDRAM's side 116 MHz for 56.7. USB is the small HID hosts
  (no hubs) on the 25F for now.
- **Found on the board's way**: DF0's track buffer had a read and a write
  address on the machine's side, which yosys cannot put in block RAM (it
  made 131,072 flip-flops of it); it is now one write port and one read
  port, the I/O processor using them only while the head is kept off the
  buffer. The refreshes fell short in AROS's hires screen (127,900 a
  second for 128,000): a CCK without a slot read now has a second refresh
  slot. Interlaced pictures (AROS's boot screen) give fields of 624 and
  626 display lines; whether monitors take that is to be seen.

## Round 12 (2026-12-08): AROS boots from its floppy in the A500 model

- **The floppy** (`model/amiga_disk.c`): DF0's lines on the CIAs, the
  index, Paula's disk DMA (sync, WORDSYNC, reading and writing), .ADF to
  AmigaDOS's MFM tracks and back (every track of AROS's floppy survives
  the round trip).
- **Sprites, the keyboard, the mouse** in the model.
- **AROS from its floppy** (`make check-aros-floppy`): from AROS's nightly
  boot floppy (the user's download) it boots, runs its startup, and with the
  requester for the Live CD cancelled by the mouse, reaches Workbook,
  AROS's Workbench. Found: the keyboard must wait for the end of the
  68000's handshake.
- `tools/aros/from-floppy.sh`.

## Round 11 (2026-12-08): the Amiga's plan; the A500 model begins

- **Decided with the user** ([amiga.md](amiga.md)): every mach68 machine on
  five boards (Lakritz, Konfekt, Mozart with Sechzig ML0, ML1, ML2); the
  A500 and A600 on the 25F boards, the A1200 (and the A4000 later) on the
  45F ones; one ECS chipset with an OCS setting; the model a setting of one
  design; exact first, our own accelerators after; Zeitlos's hub-capable
  USB on every board, the shell slimmed for all of them; place-and-route
  for the Lakritz and the Mozart ML2 only while those are the boards tried.
- **The A500 model** (`model/amiga.c`, `model/amiga_cia.c`,
  `sim/amiga_run.c`): the memory map and the ROM overlay, the chip bus's
  slots, the beam, the copper, bitplanes (lores, hires, scrolling, extra
  half-brite, the window), the interrupts, both 8520 CIAs.
- **Our test ROM** (`roms/amiga/atest.S`, `make check-amiga`, now part of
  `make check`): eight checks, all pass (chip RAM, the overlay, a CIA
  one-shot timer, VERTB against CIA A's event counter, the beam, a copper
  MOVE, CIA B's count of 313 lines a frame, a CIA interrupt at level 2).
- **The blitter** (area and line modes, fills) and the extended ROM at
  $E00000.
- **AROS boots in the model** (`make check-aros`): AROS's nightly ROM of
  2026-12-07 (from its boot CD, the user's download; `tools/aros/from-iso.sh`)
  reaches its "waiting for bootable media" screen. Found on the way: the
  hires bitplane fetch ends a block late (fetch windows are eight CCKs in
  hires too). AROS's ROM is not built from source here: its build makes its
  own compiler from GNU's sources, which this session cannot reach
  (`tools/aros/build.sh` has the way).

## Round 10 (2026-12-08): the display in standard modes, filled

- **README**: "Status: experimental", as mach65 has it.
- **The problem** (the user's monitor, best mode 1280 x 1024 at 60 Hz):
  round 9's picture sat at the top left with black to the right and below.
  The monitor took the signal for 640 x 480 at 60 Hz and expected the
  picture in 640 of every 800 clocks and 480 lines; it got 640 of 1,016
  and 400.
- **Decisions (the user, 2026-12-08)**: use the whole screen, for the Amiga
  too; fill the lines a standard mode has beyond the ST's 400 with the
  ST's border colour, as a real ST's monitor shows it.
- **Tried on the monitor** (`boards/disptest/`, `make bit-disptest-lakritz`,
  a test card in candidate timings): a pixel clock of 4/5 of the ST's (lines
  of 812 and 813 clocks alternating) was refused, the same with every line
  813 was shown: lines must all be one length. At 7/8 of the ST's clock
  (28.075 MHz) lines are 889 clocks at 60 Hz and 896 at 50 Hz, every one:
  60 Hz in 640 x 480's shape and 50 Hz in 720 x 576's fill the screen
  (50 Hz in 640 x 480's shape left black at the bottom: the monitor takes
  a 50 Hz frame for 720 x 576). 60 Hz looks cleaner; 50 Hz has slight waves
  in thin lines (the monitor's rescaling).
- **Built** ([display.md](display.md)): `rtl/st/st_disp.v` with two clocks
  (the ST's writes the line buffer, the display's reads it), the shapes
  above, the border in the line's colour 0 (`st.v`'s new `vl_bc`); the
  clocks `boards/st/st_clk_lakritz.v` (PLL 1: the ST's 32.0856 MHz, +17.9
  ppm; PLL 2: 28.075 and 140.37 MHz, exactly 7/8 and 35/8 of it) and a
  third PLL in `st_clk_ml2.v`; `sh_text.v` with a write clock; the benches
  run the display on its own clock.
- **Checked**: `check-emutos-vl` (26,663,536 steps, the same throughout,
  every display frame's picture the ST's, 0 timing faults, porches 53 and
  33); the test ROM at 50 Hz (porches 71 and 39); EmuTOS in monochrome;
  the DDR3 build (test ROM, 30 frames); `check-board`. `bit-st-lakritz`:
  22,363 of 24,288 cells (92%), 42 of 56 block RAMs; the ST's clock 34.0
  MHz (32.09 needed), the display's 71.5 (28.08).

![What the monitor is sent: EmuTOS's desktop in its white border](img/st-display-full.png)

## Round 9 (2026-12-08): the Lakritz on a board; the picture's place

- **On the board** (the user, 2026-12-08): the Lakritz bitstream of round 8
  with EmuTOS on the card reaches EmuTOS's GUI on a monitor. The first
  run of mach68 on hardware.
- **The picture's place**: the monitor drew the desktop about 150 pixels
  right and 100 down. The display had its syncs straight after the
  picture and the rest of each line and frame as back porch (264 clocks
  and about 110 lines where VESA has 48 and 33), and the monitor places
  the picture by its syncs. Now (`rtl/st/st_disp.v`) the back porches are
  VESA's: 48 clocks; 34 lines in colour, 35 in monochrome; the rest is
  front porch. The lockstep bench measures them as a monitor would
  (`display: back porches ...`) and no longer counts the part of a frame
  before the first vertical sync from power-on.
- **Checked**: `check-st-vl` (test ROM, 100 frames), `check-emutos-vl`
  (26,663,536 steps, the same throughout, 0 differences, 0 timing faults,
  porches 48 and 34), EmuTOS in monochrome (300 frames, porches 48 and
  35). `make bit-st-lakritz`: 22,581 of 24,288 cells (92%), the pixel
  clock 35.9 MHz after routing (32.09 needed).

## Round 8 (2026-12-08): the ST's memory in DDR3, for the Mozart ML2

- **The problem** ([board.md](board.md#on-the-mozart-ml2-memory-in-ddr3)):
  the 68000's word is due 343 ns after the period begins; Zeitlos's PHY
  answers 15 of its cycles after a READ, one after ACTIVATE, wherever the
  board puts the data (training only finds it in that window); at its own
  48 MHz that is too late. Masked writes never worked on it, so a write is
  read, merged, written back whole.
- **Decision (the user, 2026-12-08)**: the PHY's side at exactly twice the
  ST's clock (64.17 MHz, the DRAM at 128.34, above DLL-off's 125 MHz),
  from one VCO with the ST's and DVI's clocks: the word is back 39 ns or
  more before it is taken, cycle-exact.
- **`rtl/st/st_ddr3.v`** (new): the engine (a period of 32 cycles: the
  68000's read or read-merge-write first, the video reading two blocks
  ahead, the host's port, refreshes) and the slow way to Zeitlos's
  controller for the I/O processor while the ST is held; it takes the PHY
  over when the ST is to run. Its count of periods starts from a reading
  of the ST's own count taken until it agrees, so it works at any phase
  between the two clocks. **`rtl/st/st_sysd.v`** (new): the ST with it.
  **`st.v`**: the access's address and data registered as its bus event
  starts (`md_*`), the word read going straight to the 68000, the
  video's next fetch (`v_next`) and whether this one happens (`v_fetch`).
  **`ddr3_m65.v`**: the engine's WRITE, the clock rate passed on.
- **Checked**: `make check-st-vld` (the lockstep bench on DDR3, with
  mach65's stand-in for the PHY and the DRAM, its rules for 15.6 ns
  cycles): the test ROM, 9,049,645 steps, and at the other phase of the
  DDR3 clock; `make check-emutos-vld`: EmuTOS to drive A's window,
  26,663,536 steps: the same as the model throughout, no rule of the part
  broken, at most four refreshes owed, the engine never late.
  `make check-board-ddr3` (new): the Mozart's system from power-on, the
  firmware training the PHY and loading the ROM the slow way, EmuTOS from
  the card to its desktop, every pixel checked, 8 floppy sectors in 24.4
  ms (23.4 on SDRAM). Found on the way: the video's reads starved when the
  68000 used their bank (now they wait for it to close instead); the
  refreshes fell behind in EmuTOS's long MOVEM writes (nine owed: now a
  refresh goes in any period, and a write of the period after it); the
  merges of a word into a block were too slow for 64 MHz (now a mask and
  the data, worked out a cycle ahead); a host READ in a period whose video
  READ went early was never queued, so the first floppy sector hung the
  machine (only the board bench drives the real host port: the lockstep
  bench now can too, `ST_HOSTTEST`); the training holds refreshes back on
  purpose, so the benches count them from the machine's start, and the
  engine gives seven at once when it takes the PHY over.
- **The Mozart's system**: `boards/st/top_ml2.v`, `st_clk_ml2.v` (the
  clocks, Zeitlos's PHY start-up on the ST's clock), `st_board.v` with
  `MEM_DDR3`; the I/O processor's slow way (4000_0000 memory, 6000_0000
  registers, as mach65's); the firmware trains the PHY with mach65's
  `mem_ddr3.c` and loads the ROM the slow way. Zeitlos's USB controller
  fits here (hubs, full speed).
- **`make bit-st-ml2`**: 33,872 of 43,848 logic cells (77%), 8,103
  flip-flops, 41 of 108 block RAMs, 6 DSPs, 2 PLLs; after routing the ST's
  clock 34.1 MHz (32.09 needed), the DDR3 side's 82.5 (64.18), DVI's bit
  clock passing. Then nextpnr 0.6 crashes writing the result; it does the
  same with Zeitlos's own DDR3 subsystem and clocks alone, so a newer
  nextpnr is needed (`NEXTPNR=...`). No bitstream here.

## Round 7 (2026-12-07): the ST as a system; a bitstream for the Lakritz

- **The display** (`rtl/st/st_disp.v`, [board.md](board.md#the-display)):
  the ST's picture for DVI at the ST's own clock, a line late through a
  buffer of two lines; 626, 526 or 501 display lines a frame, as the ST
  makes them; the shell's text over it; running on by itself while the ST
  is held. Checked against the ST's picture at every display frame in the
  lockstep bench: the test ROM, EmuTOS in colour and in monochrome, no
  difference and no timing fault (the frames around a change from 50 to
  60 Hz or to monochrome not counted).
- **The ST as a system** (`boards/st/st_board.v`): the ST with its memory
  and display, the I/O processor (`shell/rtl/sh_iop68.v`: mach65's, with
  the ST's registers: the host port, the floppy's requests, the drives,
  the keyboard line with its pace), the text, USB, DVI. On a floppy
  request the 68000's bus cycle waits until the host is done
  (`st_sys`'s `HOST_WAIT`; the lockstep bench keeps the host instant).
- **The firmware** (`shell/fw/st_main.c`): the ROM from
  `\SYS\MACH68\ST\TOS.IMG` into the SDRAM, the drives from `A.ST` and
  `B.ST`, `MONO`; the floppy's sectors between the card and the ST's RAM
  (folded as the MMU folds); the keyboard processor's protocol (the
  model's `st_ikbd.c`, compiled in, ticked each millisecond); USB keys to
  scan codes and the mouse to its packets. mach65's `usb.c` learnt boot
  mice; `fat.c` a file's sector for in-place writes. The model's IKBD
  reset delay is now written in its clock rate (the same 300,000 clocks
  at the ST's).
- **From power-on in Verilator** (`make check-board`,
  `sim/st_board_tb.cpp`, a model of an SD card): the machine starts after
  475 ms; EmuTOS's desktop is up at frame 990 as in the model; 8 floppy
  sectors, 2.9 ms each; no SDRAM or card error. It found the I/O
  processor taking the ST's keyboard bytes a CLK early (missed: EmuTOS
  waited out its IKBD timeouts).
- **The lockstep runs** (with the display check): test ROM 9,049,645
  steps, EmuTOS 26,663,536, monochrome 17,348,804: as before.
- **The Lakritz** (`boards/st/top.v`, `make bit-st-lakritz`): the first
  build did not place (112% of the 25F's logic cells). Zeitlos's USB
  controller (about 4,000 LUT4) gave way to two of nand2mario's small HID
  hosts on the 25F (`shell/rtl/sh_hid2.v`: a low-speed keyboard, mouse or
  pad a port, no hubs), and the I/O processor became RV32I (no multiply,
  divide or compressed instructions; `shell/fw/rt_rv32i.c`). Now: 22,554
  of 24,288 logic cells (92%), 4,776 flip-flops, 42 of 56 block RAMs, 4
  DSPs, both PLLs; 34.7 MHz for the 32.09 needed after routing (seed 1;
  an earlier build of nearly the same design gave 37.3). The bitstream
  builds; it has not been on a board.

## Round 6 (2026-12-07): the ST's memory in SDRAM

- **A fixed schedule** ([st.md](st.md#the-memory-in-sdram)): every RAM and
  ROM access of the 68000 lands at an edge to t = 1 mod 4 and every video
  fetch at one to t = 0 mod 4, so the SDRAM (at the ST's 32 MHz, CAS
  latency 2, single words) works in periods of 16 CLKs: the CPU's access,
  the video's, then a refresh or the host's. The 68000's word arrives four
  CLKs before it takes it; the video's, three before. No wait state is
  added anywhere and the machine's timing is unchanged.
- **`rtl/st/st_mem.v`** (new): the controller; **`rtl/st/st_sys.v`**
  (new): the ST with it, the host's port into the SDRAM, and the start
  that puts the ST's periods in step with the controller's. **`st.v`**:
  request and response for memory instead of combinational reads; the
  video's address worked out ten CLKs before its fetch.
- **The bench** (`sim/st_vl.cpp`) now runs `st_sys` against
  `sim/sdram_model.h` (mach65's, its clock changed): the ROM loaded
  through the host port, and checked at the end, the part's minimum
  times, the refresh, and that the two schedules stayed in step.
  The bench's RAM and ROM as arrays (st_sim.v) are gone. Results, all as in
  round 5 and with no SDRAM error: the test ROM (9,049,645 steps),
  EmuTOS to drive A's window (26,663,536), EmuTOS in monochrome
  (17,348,804); refreshes at most 7.57 us apart.
- **Found on the way**: the first ROM read-back came out wrong because the
  bench saw the last request's done flag (a bench error); the first run's
  periods were six CLKs out of step (the start's `K0` is now 10); the
  first frame differed because the SDRAM model fills RAM with a pattern
  and the model with zeros (the bench now clears it).
- **Size and speed**: 14,859 LUT4, 18,185 cells (74% of the 25F),
  35.5 MHz (seed 1) with the controller; +781 LUT4.
- **Not done yet**: a sector of the floppy moved by the host on a board
  takes about 270 us through the host port, where the model's DMA does it
  at once; the FDC will wait for the host then (a ready line), which
  changes the timing against the model only while a sector moves.

## Round 5 (2026-12-07): the ST's chips in gateware; EmuTOS on the whole machine

- **The model's rules for one clock** made the gateware's ([st.md](st.md#how-the-chips-meet-in-a-clock)):
  what one chip sees of another is as the clock before left it (the
  ACIAs' and the floppy controller's interrupts at the MFP, the display's
  end at timer B, the keyboard line a clock each way, the Shifter's
  palette, resolution and memory configuration); the 68000 decides
  between instructions by the interrupt level as its last bus event
  starts (which settles round 3's open point). The video is fetched a word
  every 4 clocks and shown in the palette of its clock, so colours
  changed along a line now show where they were changed (an estimate
  the model listed). EmuTOS and the test ROM run as before.
- **The chips in gateware** (`rtl/st/`): `st.v` (the 68000, GLUE, MMU,
  video and Shifter, PSG registers), `st_mfp.v`, `st_acia.v` (two),
  `st_fdc.v` (DMA chip and WD1772). RAM, ROM, the keyboard processor's
  end of its line and the disk images are ports for the host.
- **The whole ST in Verilator, in lockstep with the model**
  (`sim/st_vl.cpp`, `make check-st-vl`, `make check-emutos-vl`): the
  test ROM (9 million steps), EmuTOS to its desktop and drive A's window
  with the mouse (26.7 million steps, floppy through the disk port), and
  EmuTOS in monochrome (17.3 million steps), the same at every step and
  every frame. The first difference found was the CPU deciding in the
  very clock its last event started, before the GLUE had latched the
  interrupt level; fixed.
- **Size and speed** (`make synth-st`): the whole ST 14,078 LUT4, 71% of
  the 25F, 35.0 to 36.6 MHz over three seeds. On the way: the Shifter's
  `/` and `%` by the group size had become dividers (21,000 LUT4 at
  first); and the access's effects and the next clock's video counters are
  worked out a CLK before the edge, as DIVS's overflow test is in the CPU.

## Round 4 (2026-12-07): the 68000 rebuilt as microcode

You asked to rethink and rebuild the round 3 core, which worked but did
not fit.

- **A microcoded 68000** ([m68.md](m68.md#the-gateware)): 371 microwords
  of 188 bits in block RAM, one per system clock, written in
  `tools/m68uc.py` (microprogram and assembler in one file) as a
  translation of round 3's state machine; a decoder straight to each
  instruction's first microword; a datapath with one address adder, one
  write path, one ALU, the register file in LUT RAM, and division, shift
  and multiply units. The bus unit is round 3's.
- **Same behaviour**: all 317,500 single-step tests pass (also with
  `-p` and `-c 8`); the test ROM (9 million steps) and EmuTOS to its
  desktop and drive A (26.7 million steps) run in lockstep with the
  model, the same throughout, with no clock without a bus event.
- **Size and speed**: 7,898 LUT4 (from 18,453), 9,142 logic cells, 37%
  of the 25F (from 86%); 34.6 MHz after routing (seeds 1 to 3: 34.3 to
  35.2), so it meets the ST's 32 MHz. Synthesis and routing take about
  a minute each.
- **Two speed fixes on the way**: ABCD and SBCD now work in ten bits
  rather than 32-bit integers (they had been the longest path), and the
  ALU's four fields are kept a second time in flip-flops, because block
  RAM gives its data 5.6 ns after the clock.

## Round 3 (2026-12-07): the 68000 in gateware

- **`rtl/cpu/m68/m68.v`**: the 68000 as a bus unit (events one after
  another with no gap, one queued) and a sequencer that follows the
  model routine by routine, four steps per CPU clock
  ([m68.md](m68.md#the-gateware)).
- **All 317,500 single-step tests pass** in Verilator
  (`make check-rtl-m68`), every bus cycle compared as for the model,
  and no gap between events; also when each test starts right after a
  two-clock idle (`-p`), the tightest case for the decode.
- **In lockstep with the model in the ST** (`sim/st_rtl.cpp`): two ST
  models, one with the gateware as its CPU, compared after every step.
  The test ROM (9 million steps, `make check-st-rtl`) and EmuTOS to its
  desktop and into drive A (26.7 million steps, `make check-emutos-rtl`)
  run the same throughout, wait states, bus errors, interrupts and STOP
  included. This found a decode path one clock too slow that the vectors
  cannot see.
- **Size and speed** (`make synth-m68`): 18,453 LUT4, 86% of the 25F's
  logic, about 21.7 MHz. Not fit for a board: the whole ST is budgeted
  at 18 to 23 thousand LUT4, and the sequencer must run at 32 MHz. Next
  round restructures the core around a shared datapath, held to the same
  behaviour by the checks above.
- **Yosys**: a process with several hundred function and task calls
  stalled its PROC_MUX pass; the sequencer's helpers are macros now
  (synthesis takes two minutes).
- The ST model: `st_bus_ops()` for an outside CPU and the `extcpu`
  setting; the DMA registers' high byte moved into the machine's state
  (it was a `static`, shared between two machines).

## Round 2 (2026-12-07): the ST model, EmuTOS on it

Decisions (you, 2026-12-07): the name mach68; the ST first; the shell
copied from mach65; EmuTOS's and AROS's sources may be read, no code
taken; 143 ppm for the NTSC ST is accepted; the third machine later.

- **The ST model** ([st.md](st.md)): GLUE, MMU (bank configurations with
  the address folding TOS measures RAM by), Shifter (three resolutions,
  palette), MFP 68901, keyboard ACIA with the IKBD's published protocol,
  YM2149, DMA chip and WD1772 with two drives and .ST images; wait states,
  E clock, bus errors for what is not there. `sim/st_run.c` runs it with
  scripts of mouse moves, keys, pictures and pixel checks.
- **EmuTOS boots to its desktop** (192 KB image, 1 MB, colour and
  monochrome), and `make check-emutos` opens drive A with the mouse and
  sees the file on it.
- **The 68000 model gained bus errors**, and a fault EmuTOS found that the
  single-step tests cannot: DBcc when its counter runs out (no test has
  such a counter). 38 checks in `make check-misc` now.
- **mach68's ST test ROM** (`roms/st/sttest.S`, ours, no OS): palette
  bars and eight checks; `make check-st`, now part of `make check`.
- **Building EmuTOS**: Ubuntu's m68k-linux-gnu gcc gives a 16-bit
  `size_t` under `-mshort` and cannot build a working EmuTOS;
  `tools/emutos/build-toolchain.sh` builds an m68k-elf gcc 13.2 (40
  minutes), and `make emutos` builds both images from a pinned commit.
- `tools/mkstdisk.py` makes 720 KB FAT12 disks with files.

## Round 1 (2026-12-06)

- The repository: `Makefile` (`make check`, `make vectors`), the
  documents, mach65's shell copied at `ee790d0` with its documents in
  `docs/mach65/`.
- **The 68000 model** (`model/m68.c`): every instruction, addressing
  mode and exception of the 68000, exact to the bus cycle; address
  errors with their frames; interrupts, STOP, trace, wait states.
- **`make check-model`**: 317,500 of 317,500 single-step tests pass,
  every bus cycle compared. The first run passed 88.6%; what the
  corrections settled is in [m68.md](m68.md), each one the kind the
  manuals do not spell out (address error frames, MOVE.l's flags when
  a write fails, CHK's comparison, the BCD instructions' V flag).
- **`make check-misc`**: 28 checks of what the tests leave out (38 after round 2).
- [timing.md](timing.md): the display's pixel clock as the machines'
  own master clock; PLL settings from mach65's finder. The ST's NTSC
  clock misses the 100 ppm target (143 ppm); PAL is within 11 ppm.

## Next

1. **Phase 3, the rest**: the bitstreams on a Lakritz and a Mozart ML2
   (the monitor's view of 50 Hz over DVI, the memories on real pins, the
   DDR3's training at 128 MHz, the card, USB); the Mozart's bitstream
   written with a newer nextpnr; keyboard and mouse in the system bench (a
   USB mouse in the device model); a menu (disks changed while running, a
   reset key).
2. The PSG's sound in gateware (and written out by the model), the E clock
   in the processor, the DMA's bus cycles instead of a sector at once.
3. In the model and gateware together: the ACSI hard disk, and the points
   [st.md](st.md) lists as not yet exact.

## Open questions for you

- From the proposal: the Amiga Corporation e-mail, whether QEMU may be
  run as a black box for the MMU core, where the MMU track lives.
- Whether to ship the official EmuTOS release images on the card or our
  own build of the same source (both GPL-2; the official ones are built
  with EmuTOS's own toolchain).
