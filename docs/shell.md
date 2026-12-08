# The shell

Everything that is not the machine: the display, the sound, USB input,
the card, main memory, the I/O processor and its menu. mach68 uses
**mach65's shell**, copied into `shell/` at mach65's commit `ee790d0`
([reuse.md](reuse.md)). As it stands it is unchanged, and mach65's own
pages describe it: [mach65/shell.md](mach65/shell.md),
[mach65/ddr3.md](mach65/ddr3.md), [mach65/usb.md](mach65/usb.md),
[mach65/zeitlos32-compressed.md](mach65/zeitlos32-compressed.md).
The ST's system (`boards/st/st_board.v`, [board.md](board.md)) builds it
with mach68's own pieces beside mach65's: the I/O processor with the
ST's registers (`shell/rtl/sh_iop68.v`), the ST's firmware
(`shell/fw/st_main.c`), the small USB input for the 25F
(`shell/rtl/sh_hid2.v`); the display is the ST's own (`rtl/st/st_disp.v`)
and its memory controller too (`rtl/st/st_mem.v`), since mach65's slots
and lines do not fit the ST's.

## The interface, version 2 (draft)

What the 68000 machines need beyond mach65's interface (its version 1,
in [mach65/shell.md](mach65/shell.md)):

| Change | Why |
|---|---|
| **A read-write machine port** to main memory with a fixed answer time: one access a bus slot (250 ns on the ST, 280 ns on the Amiga), byte lanes for writes | The 68000 machines write their own RAM; mach65's machines only read ROMs from main memory |
| **A keyboard**: USB key state turned into the machine's own keyboard protocol by the I/O processor (the ST's IKBD packets into its ACIA; the Amiga's key codes through its CIA's serial port) | Full keyboards; mach65 has pads only |
| **A mouse**: USB mouse movement into the ST's IKBD packets, and the Amiga's quadrature counters | Both machines are worked by mouse |
| **Disk and hard disk requests**: a track or sector asked for by the machine, answered from an image file by the I/O processor, written back | The ST's WD1772 and ACSI, the Amiga's Paula and our hard disk board |
| **The card written to** whole sectors at a time: disk and hard disk images | mach65 writes only saves |
| **The display**: the pixel clock equal to the machine's master clock, 1,024 or 896 clocks a line ([timing.md](timing.md)); 50 Hz; the ST's monochrome picture not doubled; the Amiga's interlace shown field by field | New picture timings |
| **Memory size**: up to 4 MB for the ST, up to 9.5 MB for the Amiga, of the boards' 32 MB SDRAM or their DDR3 | mach65 uses under 1 MB |

Where a change is general (keyboard, disks, the write port), it is
meant to go back to mach65's shell, so that one shell serves both
projects; the proposal's later phase makes it a repository of its own.
