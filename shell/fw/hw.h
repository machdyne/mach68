/*
 * mach65 -- the I/O processor's registers (shell/rtl/sh_iop.v has the
 * map). The names sd.c uses are machboot's.
 */
#ifndef M65_HW_H
#define M65_HW_H
#include <stdint.h>

#define REG32(a) (*(volatile uint32_t *)(a))
#define REG8(a) (*(volatile uint8_t *)(a))

/* text: 40 x 30 cells; bits 7:0 the character, bit 8 highlighted */
#define TEXT_COLS 40
#define TEXT_ROWS 30
static inline void text_wr(int idx, uint32_t cell) { REG32(0x20000000u + ((uint32_t)idx << 2)) = cell; }

#define IO_MAGIC   0x00     /* "M65I" */
#define IO_MS      0x04     /* milliseconds since reset */
#define IO_CTRL    0x08     /* bit 0 the machine is off, 1 the text is shown, 2 the LED */
#define IO_PADS    0x0c     /* 7:0 and 15:8 the controllers, 16 the reset key, 17 the menu key, 24 main memory ready */
#define IO_CART    0x10     /* NES: 31:24 mapper, 15:14 and 7:6 submapper, 0 the four-screens bit, 1 battery,
                               3 mirroring, 4 patterns in RAM, 5 memory at 6000h, 13:8 and 23:16 the ROMs' masks */
#define IO_LADDR   0x14     /* main memory: the address the next byte goes to */
#define IO_LDATA   0x18     /* a byte to main memory; the address counts up */
#define IO_SADDR   0x1c     /* the machine's kept memory: the next access's address */
#define IO_SDATA   0x20     /* a byte of it; the address counts up */
#define IO_SSTAT   0x24     /* bit 0: the machine wrote to it since this was last read */
#define IO_PADOUT  0x28     /* the controllers as the firmware found them on USB: IO_PADS's bits 17:0 */
#define IO_MAGIC_VAL 0x4d363549u

#define CTRL_OFF   1
#define CTRL_TEXT  2
#define CTRL_LED   4

#define PAD_A 0x01
#define PAD_B 0x02
#define PAD_SELECT 0x04
#define PAD_START 0x08
#define PAD_UP 0x10
#define PAD_DOWN 0x20
#define PAD_LEFT 0x40
#define PAD_RIGHT 0x80
#define PADS_RESET 0x10000
#define PADS_MENU 0x20000
#define PADS_MEM  0x1000000

static inline uint32_t io_rd(uint32_t off) { return REG32(0x30000000u + off); }
static inline void io_wr(uint32_t off, uint32_t v) { REG32(0x30000000u + off) = v; }
static inline uint32_t ms_now(void) { return io_rd(IO_MS); }

/* the USB host controller (shell/rtl/sh_usb.v: Zeitlos's; usb.c has the offsets) */
static inline uint32_t usbh_rd(uint32_t off) { return REG32(0x70000000u + off); }
static inline void usbh_wr(uint32_t off, uint32_t v) { REG32(0x70000000u + off) = v; }
static inline uint8_t usbh_rb(uint32_t off) { return REG8(0x70000000u + off); }
static inline void usbh_wb(uint32_t off, uint8_t v) { REG8(0x70000000u + off) = v; }

/* SD card SPI master (shell/ext/zeitlos/spim.v) */
#define SD_DATA		0x00
#define SD_STATUS	0x04
#define SD_CTRL		0x08
#define SD_MAGIC	0x0C
#define SD_CTRL_CS	0x01
#define SD_CTRL_X32	0x02
#define SD_MAGIC_VAL	0x53504931u	/* "SPI1" */
static inline uint32_t sd_rd(uint32_t off) { return REG32(0x50000000u + off); }
static inline void sd_wr(uint32_t off, uint32_t v) { REG32(0x50000000u + off) = v; }

#endif
