# Reuse from mach65, Zeitlos, Kakao, Mach86 and machboot

They are ours and the exception to the clean-room rule
([cleanroom.md](cleanroom.md)). A file is copied when it is first
needed, with the commit recorded, and kept unchanged where possible so
that fixes can move both ways.

## Copied

| What | From | Where |
|---|---|---|
| **The shell**: display, sound, SDRAM and DDR3 main memory, the I/O processor (zeitlos32) and its firmware, USB, the card, the board's PLL; with what mach65 copied from Zeitlos, Mach86 and machboot (their READMEs in `shell/ext/` and `shell/fw/README.md` give those commits) | mach65's `shell/`, commit `ee790d0`, unchanged (in the READMEs only links to documents moved to `docs/mach65/`) | `shell/` |
| mach65's documents of the shell | mach65's docs/shell.md, ddr3.md, usb.md, zeitlos32-compressed.md, commit `ee790d0`; links to mach65 pages not copied now point to the mach65 repository | `docs/mach65/` |
| The document checker | mach65's tools/checkdocs.py, commit `ee790d0`; third_party added to its directories, and the READMEs in `shell/ext/` left out (they describe mach65's layout) | `tools/checkdocs.py` |
| The PLL finder | mach65's tools/pllfind.py, commit `ee790d0`; the ST and the Amiga added to its table | `tools/pllfind.py` |
| The firmware build helpers and the FAT image maker | mach65's tools/fwbuild.sh, bin2hex32.py, elf2bin.py, mkfatimg.py, commit `ee790d0`; mkfatimg.py takes `-p` (another directory under \\SYS than MACH65) | `tools/` |
| The SDRAM chip for the benches | mach65's sim/sdram_model.h, commit `ee790d0`; its clock changed to the ST's (31.2 ns: the wait after power-on in clocks; the other minimum times are the same counts) | `sim/sdram_model.h` |
| How an SDRAM is started and clocked (not the file) | mach65's shell/rtl/sh_sdram.v: the start-up, the inverted clock, the capture at the falling edge, the mode word; the ST's own schedule is new (`rtl/st/st_mem.v`), since the shell's slots of three clocks do not fit the 68000's cycles | `rtl/st/st_mem.v` |
| The SD card for the benches | mach65's sim/iop_tb.cpp (its `Card`), commit `ee790d0`; made a template over the top module | `sim/sdcard_model.h` |
| The ST's I/O processor | mach65's shell/rtl/sh_iop.v, commit `ee790d0`: the core, its memory, the card, the text and the outside bus as they were; the NES's registers replaced by the ST's; built as RV32I | `shell/rtl/sh_iop68.v` |
| The display's scheme (not the file) | mach65's shell/rtl/sh_video.v: the machine starts the lines, a buffer of two, the text over the picture | `rtl/st/st_disp.v` |
| The board top's DVI cells and SDRAM pins | mach65's boards/nes/top.v, commit `ee790d0` | `boards/st/top.v` |
| The Lakritz's pins | mach65's boards/lakritz.lpf, commit `ee790d0`, unchanged | `boards/lakritz.lpf` |
| The font | mach65's roms/common/font8x8.mem (public domain, by way of Zeitlos and Mach86) and tools/mkfont.py, commit `ee790d0` | `roms/common/`, `tools/mkfont.py` |
| The PHY and DRAM stand-in for the DDR3 benches | mach65's sim/ddr3_phy_model.v, commit `ee790d0`; its rules' counts made parameters for 15.6 ns cycles, 1,024 rows kept, tRRD and the read/write turnarounds added | `sim/ddr3_phy_model.v` |
| The Mozart ML2's pins | mach65's boards/mozart_ml2.lpf, commit `ee790d0`, unchanged | `boards/mozart_ml2.lpf` |
| The DDR3's training in the ST's firmware | mach65's shell/fw/mem_ddr3.c (Zeitlos's BIOS training), unchanged: the ST's firmware calls its `mem_init` | `shell/fw/mem_ddr3.c` |
| The engine's slow way and handover (not the file) | mach65's shell/rtl/sh_ddr3mem.v: the four-phase handshake to Zeitlos's controller, taking the PHY when the controller is idle | `rtl/st/st_ddr3.v` |
| The licence | mach65's LICENSE.md, commit `ee790d0` | `LICENSE.md` |

## Changed in the copied shell

Marked "mach68" where they are, so that they can go back to mach65:

- `shell/fw/usb.c`, `usb.h`: boot mice, bound as keyboards are, in the
  controller's mouse mode; `usb_mouse_block()`.
- `shell/fw/fat.c`, `fat.h`: `fat_lba_at()`, the card's sector holding a
  byte of a file (to write a floppy's sector in place).
- `shell/ext/zeitlos/ddr3/ddr3_m65.v`: the engine's WRITE (its whole block,
  nothing masked) to the PHY while it owns it; the controller's clock rate
  and power-on divider passed through (`CLK_MHZ`, `INIT_DIV`).

## Not code, but taken all the same

From mach65 (and Mach86 before it): the clean-room rule, a C model
beside the gateware, the single-step tests as the first check of a
processor, exact timing with the display locked to the machine, a
document per subsystem, rounds delivered as zips that unpack at the
repository's root.
