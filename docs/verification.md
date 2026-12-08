# Verification

mach65's method: a reference model in C beside the gateware, and tests
that compare the two as closely as they can be compared. `make check`
runs everything here that needs no board.

| Test | `make` | What is compared | Proves |
|---|---|---|---|
| The 68000 model against the single-step tests | `check-model` | 317,500 tests, 127 files: every register, both prefetch words, every named memory word, every bus cycle with its function code, byte lanes, data and clocks, and the total clocks | The model is a 68000 as far as SST-68K is one ([cleanroom.md](cleanroom.md)); 0 fail |
| The 68000 model where the tests do not look | `check-misc` | Reset, interrupts, STOP, trace and wait states against Motorola's clock counts (`sim/m68_misc.c`) | Those paths exist and take the clocks the manual gives |
| The ST test ROM in the ST model | `check-st` | `roms/st/sttest.S`'s eight checks (RAM, a bus error, the video counter, the PSG, the IKBD's reset answer, MFP timers C and B, the VBL's rate) and its palette bars, read off the model's picture (`tests/sttest.script`) | The ST model's chips do what the test ROM, written from the documents, expects |
| EmuTOS in the ST model | `check-emutos` (needs `make emutos`) | EmuTOS boots to its desktop with a disk in drive A; the mouse opens the drive; pixels of the desktop, the window and the file's icon (`tests/emutos.script`) | The ST model is an ST as far as EmuTOS's boot, GEM, the mouse and the floppy go |
| The gateware 68000 against the single-step tests | `check-rtl-m68` | The same 317,500 tests and comparisons as `check-model`, on `rtl/cpu/m68/m68.v` in Verilator (`sim/m68_rtl_vec.cpp`), and that each bus event starts the clock the one before ends; `-p` starts each test just after a two-clock idle, `-c N` sets the system clocks per CPU clock | The gateware is the model's 68000 instruction by instruction, and its sequencer keeps up with its bus; 0 fail (also with `-p`, and with `-c 8`) |
| The gateware 68000 in the ST, against the model | `check-st-rtl`, `check-emutos-rtl` | Two ST models, one with the gateware as its CPU (`sim/st_rtl.cpp`): after every step D0-D7, A0-A6, USP, SSP, SR, the prefetch address, IR and the machine's clock; the screens each frame; no CPU clock without a bus event | The gateware runs real programs as the model does, with wait states, bus errors, interrupts and STOP: the test ROM (9 million steps) and EmuTOS to its desktop and drive A's window (26.7 million steps), the same throughout |
| The whole ST in gateware, against the model | `check-st-vl`, `check-emutos-vl` | The gateware ST (CPU and chips, `sim/st_vl.cpp`) with its memory in SDRAM (`rtl/st/st_sys.v` and a model of the chip, `sim/sdram_model.h`) beside the model: after every step the CPU's registers and the clock at the end of its last bus event; every frame's picture; every display frame at the display's pins (`rtl/st/st_disp.v`) against the picture, and its lines and syncs; the SDRAM's minimum times and refresh | The gateware chips are the model's chips as far as the test ROM (9 million steps) and EmuTOS to drive A's window (26.7 million steps, keyboard line and disk images through the host ports) go, and the SDRAM controller answers every access in time without breaking the part's times (on the model of the part; on a Lakritz the real part boots EmuTOS: [board.md](board.md#on-the-board)); the display shows every frame as the ST made it |
| The ST with its memory in DDR3 | `check-st-vld` (slow: the test ROM twice, both phases of the DDR3 clock), `check-emutos-vld` | The same lockstep with `rtl/st/st_sysd.v`: the engine in front of a stand-in for Zeitlos's PHY and the DRAM (`sim/ddr3_phy_model.v`), the controller starting the DRAM, the ROM loaded the slow way; the part's rules counted; the engine's own late mark | The DDR3 engine answers the 68000 and the video at the SDRAM's times, without breaking the part's rules, at either phase of its clock (on the stand-in; not the real PHY's pins and strobes) |
| The ST as a system, from power-on | `check-board` (needs `make emutos`, `make st-disk`; long) | `boards/st/st_board.v` in Verilator (`sim/st_board_tb.cpp`): the I/O processor's firmware from block RAM, a card image with EmuTOS and a disk (a model of an SD card), the SDRAM model; the picture as a monitor puts it together from the display's pins; pixels of the desktop (`tests/board.script`) | The firmware finds the ROM and the disk on the card, loads the ROM, lets the machine go and serves the floppy, and EmuTOS reaches its desktop; not the keyboard and mouse (no USB device in the bench) |
| The Mozart's system from power-on, memory in DDR3 | `check-board-ddr3` (long) | `check-board` with `MEM_DDR3`: the controller and the training's registers, the ROM the slow way, the engine and the stand-in for the PHY | The firmware starts the DDR3, loads the ROM, lets the machine go and serves the floppy through the engine's host port, and EmuTOS reaches its desktop, without breaking the part's rules |
| Documents | `check-docs` | Files the documents name | They exist |

`make vectors` fetches the single-step tests first (182 MB, into
`build/`, never into the repository).

## What the tests do not prove

- **That the 68000 model is a 68000** where the vectors came from an
  emulator rather than a chip: the vectors are MAME's behaviour. TAS
  and TRAPV are marked unverified by the set's authors.
- **The order of an interrupt's bus cycles**: only its clocks are
  checked ([m68.md](m68.md)).
- **Bus arbitration**: not in the model yet.
- **That the ST model is an ST** beyond what EmuTOS and the test ROM use:
  the clocks a bus error and the E clock take, mid-line video effects,
  and the other points listed in [st.md](st.md) are estimates.

- **That the gateware meets its clock on every board**: the Lakritz's
  bitstream meets 32.09 MHz after routing (34.0) and has run EmuTOS on one
  Lakritz ([board.md](board.md#on-the-board)); one board, one monitor, one
  afternoon is not a soak test. The Mozart ML2's has not been run.
- **That the SDRAM part behaves as its model** everywhere: the model keeps
  the data sheet's minimum times as remembered (mach65's list); on one
  Lakritz the real part at 32 MHz booted EmuTOS.

`check-rtl-m68` takes 15 seconds (it regenerates the microcode first if `tools/m68uc.py` changed) and is not yet part of `make check`
because it needs Verilator; `check-emutos-rtl` takes about five
minutes; `check-st-vl` three and a half, `check-emutos-vl` about ten (the SDRAM's model adds little).
