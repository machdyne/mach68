# mach68

**Machines built around 680x0 processors, for Machdyne FPGA computers:**
the Atari ST first, then the Amiga 500. Each machine is written from
scratch in plain Verilog against public documentation
([docs/cleanroom.md](docs/cleanroom.md)), checked cycle for cycle
against a reference model of its own, and shown on a display whose
timing follows the machine's ([docs/timing.md](docs/timing.md)).

Sister project of [mach65](https://github.com/machdyne/mach65),
[Mach86](https://github.com/machdyne/mach86),
[Zeitlos](https://github.com/machdyne/zeitlos) and
[Kakao](https://github.com/machdyne/kakao), and built on mach65's shell.

> **Status: experimental.** mach68 is new. Two machines so far, both run on a
> board:
>
> - **The Atari ST**: on a Lakritz it loads EmuTOS from an SD card and reaches
>   the desktop on a monitor. The keyboard, the mouse and the floppy are not
>   yet tried on the board; the Mozart ML2 (DDR3) build has not run on a board.
> - **The Amiga 500** ([docs/amiga.md](docs/amiga.md)): on a Lakritz it boots
>   AROS from its floppy to Workbook with a USB mouse and keyboard, runs the
>   demo ORDO, and mounts the AROS Live CD (an ISO on the card, in an
>   A600-style IDE CD-ROM drive). It is slow on AROS's desktop for now; sound
>   goes out on the Lakritz's audio pins but has not been listened to.
>
> In simulation each machine in gateware is the same as its reference model
> at every instruction and every frame. Expect things that crash or
> misbehave, and please report them with the board, the monitor and what
> happened ([docs/status.md](docs/status.md)).

![EmuTOS on the ST model](docs/img/st-emutos-window.png)
![AROS's Workbook on the A500 model](docs/img/aros-workbook-model.png)

## Firmware and operating systems

mach68 will put only free software on the card: EmuTOS for the ST,
AROS's replacement Kickstart for the Amiga, and test programs of our
own. TOS, Kickstart and Workbench are copyrighted and still licensed
today; you bring your own copies (your own machine's ROM, or AmigaOS
3.2 and Amiga Forever, which are on sale), and mach68 uses them from
your card.

## On a Lakritz

The Atari ST:

1. `make emutos` (or put EmuTOS's own 192 KB US image at
   `build/emutos/etos192us.img`), `make st-disk`, `make bit-st-lakritz`.
2. A FAT16 or FAT32 card with `\SYS\MACH68\ST\TOS.IMG` (the ROM, 192 or
   256 KB) and `\SYS\MACH68\ST\A.ST` (a floppy image); or write
   `make build/card.img` to a card.
3. Load the bitstream: `openFPGALoader -c dirtyJtag build/lakritz/mach68-st-lakritz.bit`
   (or `ldprog -s`), with a monitor on the DVI port and a low-speed USB
   keyboard or mouse on each USB port (no hubs).

The picture is sent in 640 x 480's shape at 60 Hz and 720 x 576's at 50
Hz, the ST's border around it ([docs/display.md](docs/display.md)). What
has been seen on a board: [docs/board.md](docs/board.md#on-the-board).

The Amiga 500 (with AROS: [docs/amiga.md](docs/amiga.md#aross-rom)):

1. `make bit-amiga-lakritz`; AROS's ROMs and boot floppy from a nightly
   (`sh tools/aros/from-iso.sh ...-amiga-m68k-boot-iso.zip`,
   `sh tools/aros/from-floppy.sh ...-amiga-m68k-boot-floppy.lha`).
2. A FAT16 or FAT32 card (big enough for the ISO, if you put it on) with,
   in `\SYS\MACH68\AMIGA`: `KICK.ROM` (`aros-rom.bin`, or your own
   Kickstart), `EXT.ROM` (`aros-ext.bin`), `DF0.ADF` (AROS's boot floppy, or
   any floppy image); optionally `CD0.ISO` (the AROS Live CD,
   `aros-amiga-m68k.iso`, 451,807,232 bytes) and `CONFIG.TXT` (`chip 2048`
   and `slow 1536` for the Live CD, one a line; `chip 512|1024|2048`,
   `slow 0|512|1024|1536`, `fast 0|4096`; no Fast RAM in the Lakritz's
   build).
3. Load `build/lakritz/mach68-amiga-lakritz.bit` as above; a monitor on the
   DVI port, a USB keyboard and mouse (no hubs). The picture is 720 x 576
   at 50 Hz.

## Trying what there is

```
make vectors        # the single-step tests, 182 MB, into build/
make check          # documents, the 68000 model against the tests, the ST test ROM
make emutos         # EmuTOS from its source (needs an m68k-elf gcc: docs/st.md)
make check-emutos   # EmuTOS boots in the ST model; the mouse opens drive A
make check-amiga    # the Amiga test ROM in the A500 model (started: docs/amiga.md)
make check-aros     # AROS's ROM in the A500 model, to its boot screen (its ROM: docs/amiga.md)
make check-aros-floppy  # AROS boots from its floppy in the A500 model, to Workbook
make check-amiga-vl  # the A500 in gateware, in lockstep with the model (needs Verilator)
make check-amiga-svl # ... with its memory in SDRAM and its display
make check-amiga-board  # the A500 as a system from power-on: AROS's ROMs from a card image (long)
make bit-amiga-lakritz  # the A500's bitstream for the Lakritz
python3 tools/mkadf.py out.adf -n NAME -b path=file ...   # an Amiga floppy from files, our own boot block
make check-rtl-m68  # the gateware 68000 against the tests (needs Verilator)
make check-emutos-rtl  # EmuTOS with the gateware 68000, in lockstep with the model
make synth-m68      # the gateware 68000's size and speed on the 25F
make check-emutos-vl  # EmuTOS on the whole ST in gateware, in lockstep with the model
make firmware      # the I/O processor's firmware (clang and ld.lld for RISC-V)
make check-board   # the ST as a system from power-on: EmuTOS from a card image to its desktop (long)
make bit-st-lakritz  # the bitstream for the Lakritz
make check-st-vld   # the ST with its memory in DDR3 (the Mozart ML2), in lockstep with the model (slow)
make check-board-ddr3  # the Mozart's system from power-on, its memory in DDR3 (long)
make bit-st-ml2     # the bitstream for the Mozart ML2 (needs a nextpnr newer than 0.6: NEXTPNR=...)
make synth-st       # the whole ST's size and speed on the 25F
```

Needs a C compiler, Python 3 with Pillow (pictures only), git, and
Ubuntu's `binutils-m68k-linux-gnu` for the test ROM.

## Licence

Lone Dynamics Open License ([LICENSE.md](LICENSE.md)); what is not ours
is listed in [docs/third-party.md](docs/third-party.md). Atari,
Commodore, Amiga, Motorola and Apple are their owners' names, used
here only to say what something is compatible with.
