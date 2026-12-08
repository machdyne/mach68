/*
 * mach68 -- the I/O processor's registers for the Atari ST
 * (shell/rtl/sh_iop68.v has the map). The card, the text, the
 * milliseconds and USB are where mach65's are (hw.h).
 */
#ifndef M68_HW68_H
#define M68_HW68_H
#include "hw.h"

#define IO68_MAGIC_VAL 0x4d363849u	/* "M68I" */
#define IO68_STAT   0x0c	/* bit 0 runs, 1 a floppy request, 2 the chips were reset, 3 the menu key, 24 SDRAM ready */
#define IO68_MACH   0x10	/* bit 0 mono, 2:1 and 4:3 the banks, 5 ROM at E00000 */
#define IO68_HADDR  0x14	/* the SDRAM's word address; counts up */
#define IO68_HDATA  0x18	/* a word of the SDRAM */
#define IO68_FREQ   0x1c	/* 31 waiting, 30 drive, 29:28 kind, 15:8 and 7:0 an address's side and track */
#define IO68_FOFF   0x20
#define IO68_FADDR  0x24
#define IO68_FDONE  0x28
#define IO68_MMU    0x2c
#define IO68_DRV(n) (0x30 + 4 * (n))
#define IO68_KIN    0x38	/* bit 8 a byte from the ST */
#define IO68_KOUT   0x3c	/* w a byte to the ST; r the bytes not sent yet */

#define ST_RUNS     0x01
#define ST_FREQ     0x02
#define ST_CRESET   0x04
#define ST_MENU     0x08
#define ST_SDRAM    0x1000000

#define ST_ROM_WORD 0x400000u	/* where the ROM is in the SDRAM (words) */

#endif
