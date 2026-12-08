/*
 * mach68 -- the I/O processor's firmware for the Atari ST
 * (shell/rtl/sh_iop68.v; boards/st/st_board.v).
 *
 * The memory is SDRAM (the Lakritz) or DDR3 (the Mozart ML2; Zeitlos's
 * controller answers 0xdd30 in its STATUS at 6000_0000). On DDR3 the PHY's
 * read path is trained first (mach65's shell/fw/mem_ddr3.c, Zeitlos's
 * training), and the ROM goes in the slow way, through the controller,
 * while the machine is held; on SDRAM through the host port.
 *
 * At power-on: the card's \SYS\MACH68\ST holds the ROM (TOS.IMG, 192 or
 * 256 KB: an EmuTOS image, or the user's own TOS) and the floppies (A.ST,
 * B.ST: raw images, .ST files); an empty file named MONO there asks for the
 * monochrome monitor. The ROM goes into the SDRAM through the host port,
 * the drives get their disks' geometry (from each image's boot sector), and
 * the machine is let go.
 *
 * Then, for as long as it runs:
 *   - the floppy's sectors: the machine's floppy controller asks for one
 *     (to read into its RAM, to write from it, or an address mark), its
 *     68000 waits, the sector moves between the image on the card and the
 *     ST's RAM through the host port, and it goes on;
 *   - the keyboard processor: the published IKBD protocol, as the model
 *     speaks it (model/st_ikbd.c, ticked here every millisecond), at the
 *     other end of the keyboard line; USB keyboards' keys become its make
 *     and break codes, a USB mouse's movement and buttons its mouse.
 *
 * Sources: IKBD-PROT (the scan codes: its key table); USB-HID (the usage
 * codes of a boot keyboard); docs/st.md; machboot's sd.c, fat.c and usb.c,
 * mach65's text and USB drivers.
 */
#include "hw68.h"
#include "sd.h"
#include "fat.h"
#include "lib.h"
#include "usb.h"
#include "st_chips.h"
#include "mem.h"

#define D_STATUS   REG32(0x60000000u)
#define D_MEMW(w)  REG32(0x40000000u + ((uint32_t)(w) << 2))   /* a 32-bit word of DDR3, the slow way */
static int ddr3;

#define M_DIR "\\SYS\\MACH68\\ST"

static fat_vol_t *vol;
static uint8_t buf[512];
static ikbd_t kb;

/* ---------------------------------------------------------------- the text */
static void put(int row, int col, const char *s)
{
	for (; *s && col < TEXT_COLS; s++, col++)
		text_wr(row * TEXT_COLS + col, (uint8_t)*s);
}
static void cls(void)
{
	for (int i = 0; i < TEXT_COLS * TEXT_ROWS; i++)
		text_wr(i, ' ');
}
static int say_row = 3;
static void say(const char *s)
{
	if (say_row < 24)
		put(say_row++, 1, s);
}

/* ---------------------------------------------------------------- the ST's RAM through the host port */
/* the SDRAM's word for an ST address, as the MMU folds it (rtl/st/st.v ram_index); -1 none */
static uint32_t banks;
static int32_t st_word(uint32_t a, uint32_t mc)
{
	static const uint32_t conf[4] = { 0x20000, 0x80000, 0x200000, 0x200000 };
	static const int kcb[4] = { 8, 9, 10, 10 };
	uint32_t b0 = conf[(mc >> 2) & 3], b1 = conf[mc & 3], off;
	int bank, kc, kf, f;
	a &= 0x3fffff;
	if (a < b0) { bank = 0; off = a; kc = kcb[(mc >> 2) & 3]; }
	else if (a < b0 + b1) { bank = 1; off = a - b0; kc = kcb[mc & 3]; }
	else return -1;
	f = bank ? (banks >> 2) & 3 : banks & 3;
	kf = f == 1 ? 8 : f == 2 ? 9 : f == 3 ? 10 : 0;
	if (!kf) return -1;
	uint32_t w = off >> 1, cm = (1u << kc) - 1, mf = (1u << kf) - 1;
	uint32_t col = w & cm, row = (w >> kc) & cm;
	return (int32_t)((uint32_t)bank << 20 | ((row & mf) << kf) | (col & mf));
}
static uint32_t haddr = 0xffffffffu;
static void hseek(uint32_t w) { if (w != haddr) { io_wr(IO68_HADDR, w); haddr = w; } }
static void hput(uint32_t w, uint16_t v) { hseek(w); io_wr(IO68_HDATA, v); haddr++; }
static uint16_t hget(uint32_t w) { hseek(w); uint16_t v = (uint16_t)io_rd(IO68_HDATA); haddr++; return v; }

/* ---------------------------------------------------------------- the card */
static int find(const char *name, fat_entry_t *e)
{
	char path[40];
	mb_snprintf(path, sizeof path, "%s\\%s", M_DIR, name);
	return fat_find(vol, path, e);
}

static int load_rom(uint32_t *e0)
{
	fat_entry_t e;
	fat_file_t f;
	if (!find("TOS.IMG", &e)) { say("No TOS.IMG in \\SYS\\MACH68\\ST."); return -1; }
	if (e.size != 192 * 1024 && e.size != 256 * 1024) { say("TOS.IMG is not 192 or 256 KB."); return -1; }
	*e0 = e.size == 256 * 1024;
	fat_open(vol, &e, &f);
	if (ddr3) {
		/* 32-bit words at byte 8 MB (the ST's word 0x400000), the first byte in bits 7:0 */
		uint32_t w0 = ST_ROM_WORD * 2 / 4;
		for (uint32_t done = 0; done < e.size; done += 512) {
			if (fat_read(&f, buf, 512) != 512) { say("TOS.IMG did not read."); return -1; }
			for (int i = 0; i < 512; i += 4)
				D_MEMW(w0 + (done + i) / 4) = buf[i] | buf[i + 1] << 8 | buf[i + 2] << 16 | (uint32_t)buf[i + 3] << 24;
		}
		fat_seek0(&f);
		if (fat_read(&f, buf, 512) != 512) return -1;
		for (int i = 0; i < 512; i += 4)
			if (D_MEMW(w0 + i / 4) != (buf[i] | buf[i + 1] << 8 | buf[i + 2] << 16 | (uint32_t)buf[i + 3] << 24)) { say("The DDR3 does not keep the ROM."); return -1; }
		return 0;
	}
	hseek(ST_ROM_WORD);
	for (uint32_t done = 0; done < e.size; done += 512) {
		if (fat_read(&f, buf, 512) != 512) { say("TOS.IMG did not read."); return -1; }
		for (int i = 0; i < 512; i += 2)
			hput(haddr, (uint16_t)(buf[i] << 8 | buf[i + 1]));
	}
	/* read a few words back */
	hseek(ST_ROM_WORD);
	fat_seek0(&f);
	if (fat_read(&f, buf, 512) != 512) return -1;
	for (int i = 0; i < 512; i += 2)
		if (hget(haddr) != (uint16_t)(buf[i] << 8 | buf[i + 1])) { say("The SDRAM does not keep the ROM."); return -1; }
	return 0;
}

/* the drives */
static struct { int have; uint32_t first, size; int wprot; } drv[2];
static void open_drive(int n, const char *name)
{
	fat_entry_t e;
	fat_file_t f;
	uint32_t tracks, sides, spt, total;
	char line[40];
	drv[n].have = 0;
	/* no image: drive A there and empty, drive B not there (as a one-drive ST) */
	io_wr(IO68_DRV(n), n == 0 ? 1u << 16 : 0);
	if (!find(name, &e) || e.size < 512) return;
	fat_open(vol, &e, &f);
	if (fat_read(&f, buf, 512) != 512) return;
	/* the boot sector's BIOS parameter block: total sectors (13h), a track's (18h), sides (1Ah) */
	total = buf[0x13] | buf[0x14] << 8; spt = buf[0x18] | buf[0x19] << 8; sides = buf[0x1a] | buf[0x1b] << 8;
	if (spt < 8 || spt > 11 || sides < 1 || sides > 2 || total == 0) {
		/* none: from the size, 80 tracks or 82 */
		sides = e.size >= 700 * 1024 ? 2 : 1;
		spt = e.size / 512 / sides / 80 > 10 ? 11 : e.size / 512 / sides / 80 >= 10 ? 10 : 9;
		total = e.size / 512;
	}
	tracks = total / (spt * sides);
	if (tracks > 84) tracks = 84;
	drv[n].have = 1; drv[n].first = e.cluster; drv[n].size = e.size;
	drv[n].wprot = (e.attr & 1) != 0;		/* read-only on the card */
	io_wr(IO68_DRV(n), tracks | sides << 8 | spt << 10 | 1u << 16 | 1u << 17 | (uint32_t)drv[n].wprot << 18);
	mb_snprintf(line, sizeof line, "%c: %s, %u tracks, %u sides, %u sectors", 'A' + n, name, tracks, sides, spt);
	say(line);
}

/* a floppy request: the sector between the image and the ST's RAM */
static void floppy(void)
{
	uint32_t r = io_rd(IO68_FREQ), off = io_rd(IO68_FOFF), a = io_rd(IO68_FADDR) & ~1u, mc = io_rd(IO68_MMU) & 15;
	int n = (r >> 30) & 1, kind = (r >> 28) & 3;
	if (kind == 2) {
		uint8_t id[6] = { (uint8_t)r, (uint8_t)(r >> 8), 1, 2, 0, 0 };
		for (int i = 0; i < 6; i += 2) { int32_t w = st_word(a + i, mc); if (w >= 0) hput(w, (uint16_t)(id[i] << 8 | id[i + 1])); }
	} else {
		uint32_t lba = drv[n].have && off + 512 <= drv[n].size ? fat_lba_at(vol, drv[n].first, off) : 0;
		if (kind == 0) {
			if (!lba || sd_read(lba, buf)) memset(buf, 0, 512);
			for (int i = 0; i < 512; i += 2) { int32_t w = st_word(a + i, mc); if (w >= 0) hput(w, (uint16_t)(buf[i] << 8 | buf[i + 1])); }
		} else {
			for (int i = 0; i < 512; i += 2) {
				int32_t w = st_word(a + i, mc);
				uint16_t v = w >= 0 ? hget(w) : 0xffff;
				buf[i] = v >> 8; buf[i + 1] = (uint8_t)v;
			}
			if (lba && !drv[n].wprot) sd_write(lba, buf);
		}
	}
	io_wr(IO68_FDONE, 1);
}

/* ---------------------------------------------------------------- keyboard and mouse */
/* a boot keyboard's usage codes 04h-65h to the ST's scan codes (0: none) */
static const uint8_t hid2st[0x66] = {
	[0x04] = 0x1e, [0x05] = 0x30, [0x06] = 0x2e, [0x07] = 0x20, [0x08] = 0x12, [0x09] = 0x21, [0x0a] = 0x22,
	[0x0b] = 0x23, [0x0c] = 0x17, [0x0d] = 0x24, [0x0e] = 0x25, [0x0f] = 0x26, [0x10] = 0x32, [0x11] = 0x31,
	[0x12] = 0x18, [0x13] = 0x19, [0x14] = 0x10, [0x15] = 0x13, [0x16] = 0x1f, [0x17] = 0x14, [0x18] = 0x16,
	[0x19] = 0x2f, [0x1a] = 0x11, [0x1b] = 0x2d, [0x1c] = 0x15, [0x1d] = 0x2c,
	[0x1e] = 0x02, [0x1f] = 0x03, [0x20] = 0x04, [0x21] = 0x05, [0x22] = 0x06, [0x23] = 0x07, [0x24] = 0x08,
	[0x25] = 0x09, [0x26] = 0x0a, [0x27] = 0x0b,
	[0x28] = 0x1c, [0x29] = 0x01, [0x2a] = 0x0e, [0x2b] = 0x0f, [0x2c] = 0x39, [0x2d] = 0x0c, [0x2e] = 0x0d,
	[0x2f] = 0x1a, [0x30] = 0x1b, [0x31] = 0x2b, [0x32] = 0x2b, [0x33] = 0x27, [0x34] = 0x28, [0x35] = 0x29,
	[0x36] = 0x33, [0x37] = 0x34, [0x38] = 0x35, [0x39] = 0x3a,
	[0x3a] = 0x3b, [0x3b] = 0x3c, [0x3c] = 0x3d, [0x3d] = 0x3e, [0x3e] = 0x3f, [0x3f] = 0x40, [0x40] = 0x41,
	[0x41] = 0x42, [0x42] = 0x43, [0x43] = 0x44,			/* F1-F10 */
	[0x44] = 0x61, [0x45] = 0x62,					/* F11 Undo, F12 Help */
	[0x49] = 0x52, [0x4a] = 0x47, [0x4b] = 0x61, [0x4c] = 0x53, [0x4e] = 0x62,	/* Insert, Home, Page Up Undo, Delete, Page Down Help */
	[0x4f] = 0x4d, [0x50] = 0x4b, [0x51] = 0x50, [0x52] = 0x48,			/* arrows */
	[0x54] = 0x65, [0x55] = 0x66, [0x56] = 0x4a, [0x57] = 0x4e, [0x58] = 0x72,
	[0x59] = 0x6d, [0x5a] = 0x6e, [0x5b] = 0x6f, [0x5c] = 0x6a, [0x5d] = 0x6b, [0x5e] = 0x6c,
	[0x5f] = 0x67, [0x60] = 0x68, [0x61] = 0x69, [0x62] = 0x70, [0x63] = 0x71,	/* the keypad */
	[0x64] = 0x60,							/* the ISO key beside left Shift */
};
/* the modifier bits (left Ctrl, Shift, Alt, GUI, right Ctrl, Shift, Alt, GUI) */
static const uint8_t mod2st[8] = { 0x1d, 0x2a, 0x38, 0, 0x1d, 0x36, 0x38, 0 };

/* USB: Zeitlos's controller (shell/fw/usb.c), or the two small HID hosts
   (shell/rtl/sh_hid2.v), which answer "HID2" at 40h and keep each port's
   keys where the controller's compat blocks have them */
static int hid2;
static uint32_t kb_block(int blk)		/* the block's info word if a keyboard reports into it, else 0 */
{
	uint32_t info = usbh_rd(blk ? 0x020 : 0x000);
	if (hid2) return ((info >> 24) & 3) == 1 ? info | 0x80000000u : 0;
	return usb_keyboard_block(blk) >= 0 ? info | 0x80000000u : 0;
}

static uint8_t kdown[0x66];		/* what the ST has been told is down */
static uint8_t mdown;
static void keyboard(void)
{
	uint8_t now[0x66];
	uint8_t mods = 0;
	memset(now, 0, sizeof now);
	for (int blk = 0; blk < 2; blk++) {
		uint32_t info = kb_block(blk);
		if (!info) continue;
		uint32_t keys = usbh_rd(blk ? 0x024 : 0x004);
		mods |= (uint8_t)info;
		for (int k = 0; k < 4; k++) { uint8_t c = (uint8_t)(keys >> (8 * k)); if (c < 0x66) now[c] = 1; }
	}
	for (int c = 4; c < 0x66; c++)
		if (now[c] != kdown[c] && hid2st[c]) { ikbd_key(&kb, hid2st[c], now[c]); kdown[c] = now[c]; }
	for (int b = 0; b < 8; b++) {
		int d = (mods >> b) & 1;
		if (d != ((mdown >> b) & 1) && mod2st[b]) ikbd_key(&kb, mod2st[b], d);
	}
	mdown = mods;
}

static int mx = -1, my, mb;
static void mouse(void)
{
	if (hid2) {
		for (int blk = 0; blk < 2; blk++) {
			if (((usbh_rd(blk ? 0x020 : 0x000) >> 24) & 3) != 2) continue;
			uint32_t xy = usbh_rd(blk ? 0x028 : 0x008);
			int x = (int)(xy & 0xffff), y = (int)(xy >> 16), b = (int)(usbh_rd(blk ? 0x02c : 0x00c) & 3);
			if (mx >= 0) {
				int dx = (int16_t)(x - mx), dy = (int16_t)(y - my);
				if (dx || dy || b != mb) ikbd_mouse(&kb, dx, dy, b);
			}
			mx = x; my = y; mb = b;
			return;
		}
		mx = -1;
		return;
	}
	for (int blk = 0; blk < 2; blk++) {
		if (usb_mouse_block(blk) < 0) continue;
		uint32_t c = usbh_rd(blk ? 0x02c : 0x00c);
		int x = (int)(c & 0x3ff) | (int)((c >> 28) & 1) << 10, y = (int)((c >> 10) & 0x3ff), b = (int)((c >> 20) & 0xff);
		/* a boot mouse's buttons: bit 0 the left, bit 1 the right, as ikbd_mouse() takes them */
		if (mx >= 0 && (x != mx || y != my || (b & 3) != mb)) ikbd_mouse(&kb, x - mx, y - my, b & 3);
		mx = x; my = y; mb = b & 3;
		return;
	}
	mx = -1;
}

/* ---------------------------------------------------------------- main */
int main(void)
{
	uint32_t e0 = 0, mono = 0, held = 0;
	cls();
	put(1, 1, "mach68 ST");
	if (io_rd(IO_MAGIC) != IO68_MAGIC_VAL) say("Not mach68's I/O processor.");
	hid2 = usbh_rd(0x40) == 0x48494432u;
	if (!hid2) usb_init();
	ddr3 = (D_STATUS >> 16) == 0xdd30;
	if (ddr3) {
		if (mem_init(say)) { say("Main memory is not usable."); for (;;) if (!hid2) usb_step(); }
		if (mem_note()) say(mem_note());
	} else
		while (!(io_rd(IO68_STAT) & ST_SDRAM)) ;
	if (sd_init()) { say("No card."); for (;;) if (!hid2) usb_step(); }
	if (fat_mount(FAT_SD) <= 0) { say("No FAT volume on the card."); for (;;) if (!hid2) usb_step(); }
	vol = &fat_vols[0];
	if (load_rom(&e0)) for (;;) if (!hid2) usb_step();
	{
		fat_entry_t e;
		mono = find("MONO", &e);
	}
	open_drive(0, "A.ST");
	open_drive(1, "B.ST");
	banks = 3 | 3 << 2;				/* 4 MB: two banks of 2 MB */
	io_wr(IO68_MACH, mono | (banks & 3) << 1 | ((banks >> 2) & 3) << 3 | e0 << 5);
	say(mono ? "The machine: 4 MB, monochrome." : "The machine: 4 MB, colour.");
	ikbd_reset_all(&kb, 1000);
	io_wr(IO_CTRL, 0);				/* let go; the text off */

	uint32_t last = ms_now();
	int tx = -1, rx = -1;
	for (;;) {
		uint32_t st = io_rd(IO68_STAT);
		if (st & ST_FREQ) floppy();
		if (st & ST_CRESET) { ikbd_reset_all(&kb, 1000); tx = -1; rx = -1; }
		if (tx < 0) { uint32_t k = io_rd(IO68_KIN); if (k & 0x100) tx = (int)(k & 0xff); }
		if (!hid2) usb_step();
		uint32_t now = ms_now();
		if (now != last) {
			last = now;
			keyboard();
			mouse();
			if (rx < 0) { rx = ikbd_host_tick(&kb, tx); tx = -1; }
			if (rx >= 0 && io_rd(IO68_KOUT) < 16) { io_wr(IO68_KOUT, (uint32_t)rx); rx = -1; }
		}
		(void)held;
	}
}

