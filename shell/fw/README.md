# The I/O processor's firmware

`make firmware` builds `build/fw/iop.hex` (the NES on boards with
SDRAM), `build/fw/iop-ddr3.hex` (with DDR3), and the 2600's
`iop-a2600.hex` and `iop-a2600-ddr3.hex` (the same source with
`MACHINE_A2600`), which the bitstream's block RAM starts with.
RV32IMC, no library but `lib.c`. `tools/fwbuild.sh` does the work;
clang and ld.lld are needed, llvm-objcopy is optional
(`tools/elf2bin.py` stands in).

| File | |
|---|---|
| `main.c`, `hw.h`, `start.S`, `link.ld` | ours, written here: the menu, the loader, saves, the registers of `shell/rtl/sh_iop.v` |
| `mem.h`, `mem_sdram.c` | ours: main memory as the loader sees it, and the SDRAM behind it |
| `mem_ddr3.c` | the DDR3 behind it: Zeitlos's training (its BIOS, commit `b62a74b`) ported, and the loader's writes through Zeitlos's controller (docs/ddr3.md) |
| `usb.c`, `usb.h` | machboot's (`fw/`, commit `56f7ae6`): the USB stack on Zeitlos's host controller. Changed: game pads added, marked "mach65" (docs/usb.md) |
| `hidpad.c`, `hidpad.h`, `pads.c`, `pads.h` | ours: a pad's report descriptor read; keyboards and pads to the machine's controllers |
| `settings.c`, `settings.h` | ours: the Controllers screen's settings, kept in `\SYS\MACH65\PADS.CFG` (docs/usb.md) |
| `fatw.c`, `fatw.h` | ours, written here: the little writing to FAT16 and FAT32 that saves need (docs/shell.md) |
| `sd.c`, `sd.h`, `fat.c`, `fat.h`, `lib.c`, `lib.h` | machboot's (`fw/`, commit `56f7ae6`), ours too. Changed: `DIV_INIT` and `DIV_FAST` in `sd.c`, for a 25.2 MHz clock; `fat.c` and `fat.h` also give an entry's long name (`fat_lfn`), marked there as mach65's addition |
| `console.h` | a stand-in for machboot's console: what its files would print goes nowhere |

docs/shell.md and docs/getting-started.md say what the
firmware does.
