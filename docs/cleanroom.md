# Clean-room policy

Mach86's and mach65's rule, unchanged (mach65's `docs/cleanroom.md`):
mach68 is written from public descriptions of how the machines behave,
not from other people's implementations of them.

## The rule

A mach68 source file may be derived from:

1. **Manufacturer documentation**: data sheets, programming and
   hardware manuals, application notes, published standards.
2. **Descriptions of interfaces and behaviour**: what a register bit
   does, what the bus does in a cycle, when a flag is set.
3. **Observed behaviour**: what a real machine shows, and what an
   existing emulator does when run as a program (which includes test
   vectors made by running one).
4. **Zeitlos, Kakao, Mach86, machboot and mach65**, which are ours
   ([reuse.md](reuse.md)).
5. **Permissively licensed code**, vendored openly with its licence
   ([third-party.md](third-party.md)). That is reuse, not clean-room
   work, and it is labelled as such.

A mach68 source file may not be derived from:

- The source of another core for these processors or machines, in any
  language: among them fx68k, TG68/TG68K, Minimig, and the MiSTer cores.
- The source of an emulator of them: among them MAME, UAE and its
  descendants, Hatari, Steem, vAmiga, Mini vMac, Musashi.
- Code from EmuTOS or AROS (their sources may be read; see below).
- The source or a disassembly of a manufacturer's ROM (TOS, Kickstart,
  the Macintosh ROM), including listings printed in manuals.
- Tables extracted from a real chip or copied from an emulator, where a
  documented behaviour would do.

Running an emulator to compare results is allowed. Reading its source
to find out why it differs is not.

**EmuTOS's and AROS's sources** (decided 2026-12-07): they may be read
to learn what the operating system expects of the hardware (which
registers it probes, in what order, what it waits for); no code is taken
from them. They are software that uses the chips, not implementations
of them. Where a file's behaviour was settled by reading one, its header
says so (source EMUTOS below).

## Provenance in each file

Every gateware, model, firmware and tool source file begins with a
comment that names what it was written from, by the short names below.
A file copied from one of our other projects says so, or the README
beside it does, and gives the commit.

## Sources

| Short name | Document | Used for |
|---|---|---|
| M68K-UM | Motorola, *M68000 8-/16-/32-Bit Microprocessors User's Manual* (ninth edition): the signals, the bus cycles, exception processing (section 6), the instruction execution times (section 8) | `model/m68.c`: what each cycle is, the clocks of every instruction and exception |
| M68K-PRM | Motorola, *M68000 Family Programmer's Reference Manual*: every instruction's operation, flags, encodings | `model/m68.c`: decoding, results, flags |
| DIV-TIMING | The published analysis of the 68000's divide timing (by Jorge Cwik, as remembered): the clocks as a function of the operands, given as an algorithm in a note, not as an emulator's source. **From memory of it**; every case is checked against SST-68K | `divu_clocks`, `divs_clocks` |
| SST-68K | SingleStepTests, *m68000* (github.com/SingleStepTests/m68000, commit `64b2531`, MIT licence): 317,500 one-instruction tests with every bus cycle. **Made by running MAME's microcoded 68000 emulator, not captured from a chip** (the set's README); observed behaviour of the third kind. Only the test files and the README's description of their format were read | Checking every instruction; settling what the manuals leave open ([m68.md](m68.md) lists it) |
| ST-HW | Atari's descriptions of the ST's hardware and the register listings circulated from them (the memory map; the GLUE's, MMU's and Shifter's registers; the MMU's bank configurations and address multiplexing; the video timing of the three modes; the DMA chip's registers; the use of the MFP's inputs and the PSG's port A). **As remembered**: no copy was opened here; every figure the model uses is in [st.md](st.md) to be checked | `model/st*.c`, `roms/st/sttest.S` |
| MFP-DS | Motorola, *MC68901 Multi-Function Peripheral* data sheet: registers, interrupt channels and priorities, end-of-interrupt modes, timers and prescalers. As remembered | `model/st_mfp.c` |
| ACIA-DS | Motorola, *MC6850 Asynchronous Communications Interface Adapter* data sheet. As remembered | `model/st_ikbd.c` |
| IKBD-PROT | Atari, *Intelligent Keyboard (ikbd) Protocol*: every command, its parameters and answers. As remembered | `model/st_ikbd.c` |
| PSG-DS | Yamaha YM2149 / General Instrument AY-3-8910 data sheets: registers, periods, envelope shapes. As remembered | `model/st_psg.c` |
| WD1772-DS | Western Digital, *WD177X-00 Floppy Disk Formatter/Controller* data sheet: commands, flags, status bits, step rates, spin-up. As remembered | `model/st_fdc.c` |
| EMUTOS | EmuTOS's source at commit `05285e5` (github.com/emutos/emutos, GPL-2), read for what it expects of the hardware: the memory sizing (bios/memory.S), the hardware probes (bios/machine.c), the IKBD's reset (bios/ikbd.c), the floppy drive detection (bios/floppy.c), the DMA chip's bits (bios/dma.h). No code taken | `model/st.c` (which I/O ends in a bus error, the MMU's folding), `model/st_fdc.c` |
| ECP5-PLL | Lattice, *ECP5 and ECP5-5G sysCLOCK PLL/DLL Design and Usage Guide* (TN1263) and the family data sheet's PLL limits (mach65's) | `tools/pllfind.py` |

The shell's sources (SD, FAT, USB, DDR3, DVI and the rest) are listed in
mach65's `docs/cleanroom.md`; the files are copied unchanged so far
([reuse.md](reuse.md)).

## Who wrote it, and what that means

mach68 is written by an AI model (Claude) from what it knows of the
documents above and from those it read; it did not open another
implementation while doing so, and nothing was copied in. A model of
that kind has read a great deal in training and cannot name its sources
the way a person in a clean room can. If that matters for a use of
mach68, the file headers say what each file should be checkable
against.

## Patents and names

The machines were introduced between 1979 and 1987; patents of that age
have expired. "mach68" is our own name. The makers' names (Motorola,
Atari, Commodore, Amiga, Apple) say what something is compatible with,
in documents, menus and file names, and are never a product name or a
logo of ours.
