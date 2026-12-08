/* mach65 -- main memory (mem.h) on SDRAM: shell/rtl/sh_sdram.v's write port, a byte at a time.
 * Sources: none but our own sh_iop.v. */
#include "mem.h"
#include "hw.h"

int mem_init(void (*say)(const char *line))
{
	(void)say;
	while (!(io_rd(IO_PADS) & PADS_MEM))
		;
	return 0;
}
const char *mem_note(void) { return 0; }
void mem_open(void) { }
void mem_begin(int region) { io_wr(IO_LADDR, region ? 0x80000u : 0); }
void mem_byte(uint8_t b) { io_wr(IO_LDATA, b); }
int mem_end(void) { return 0; }
int mem_late(void) { return 0; }
