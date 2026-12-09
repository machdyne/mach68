/*
 * mach68 -- the I/O processor's registers for the Amiga
 * (shell/rtl/sh_iopam.v has the map). The card, the text, the
 * milliseconds and USB are where mach65's are (hw.h).
 */
#ifndef M68_HWAM_H
#define M68_HWAM_H
#include "hw.h"

#define IOAM_MAGIC_VAL 0x414d3638u	/* "AM68" */
#define IOAM_STAT   0x0c	/* bit 0 runs, 1 DF0's track is not the buffer's (or it was written), 2 the CD drive asks, 3 the menu key, 24 SDRAM ready */
#define IOAM_MACH   0x10	/* 1:0 chip RAM, 2 slow RAM, 3 extended ROM, 4 a 512 KB ROM, 5 Gayle's IDE port, the CD drive */
#define IOAM_HADDR  0x14	/* the SDRAM's word address; counts up */
#define IOAM_HDATA  0x18	/* a word of the SDRAM */
#define IOAM_DRIVE  0x1c	/* 7:0 DF0's track, 8 its motor, 31 the buffer was written */
#define IOAM_TB     0x20	/* 7:0 the buffer's track, 8 a disk, 9 write-protected, 10 filling */
#define IOAM_TBADDR 0x24	/* the buffer's word address; counts up */
#define IOAM_TBDATA 0x28	/* a word of the buffer */
#define IOAM_KEY    0x2c	/* a byte for the keyboard line, as sent */
#define IOAM_MOUSE  0x30	/* 7:0 dx, 15:8 dy, 17:16 buttons */
#define IOAM_CDQ    0x34	/* the CD drive's question: 31 asks, 25:24 what (0 packet, 1 block, 2 identify), 15:0 the byte count limit */
#define IOAM_CDPKT  0x38	/* the packet: 38 bytes 0-3, 3c 4-7, 40 8-11 (the first byte high) */
#define IOAM_CDBA   0x44	/* the drive's buffer: word address */
#define IOAM_CDBD   0x48	/* a word of the drive's buffer (the address counts up) */
#define IOAM_CDRES  0x4c	/* the answer: 19 read failed, 18 more, 17 sectors, 15:12 sense key, 11:0 bytes */

#define AM_RUNS     0x01
#define AM_TRACK    0x02
#define AM_CDREQ    0x04
#define AM_MENU     0x08
#define AM_SDRAM    0x1000000

#define TB_DISK     0x100
#define TB_WPROT    0x200
#define TB_FILLING  0x400

#define AM_ROM_WORD 0x800000u	/* the ROM in the SDRAM (words): bank 2 */
#define AM_EXT_WORD 0x840000u	/* the extended ROM */
#define AM_ADF_WORD 0xc00000u	/* DF0's image: bank 3, the host's */
#define AM_TRACK_WORDS 6334

#endif
