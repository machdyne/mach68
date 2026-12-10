/*
 * mach68 -- the I/O processor's firmware for the Amiga
 * (shell/rtl/sh_iopam.v; boards/amiga/amiga_board.v).
 *
 * At power-on: the card's \SYS\MACH68\AMIGA holds the ROM (KICK.ROM, 256
 * or 512 KB: AROS's aros-rom.bin, or the user's own Kickstart), AROS's
 * second half if it is used (EXT.ROM, 512 KB, at $E00000), and DF0's disk
 * (DF0.ADF, 880 KB; read-only on the card: write-protected). The ROMs go
 * into the SDRAM's bank 2 and the disk into bank 3 through the host port,
 * and the machine (an A500: 512 KB of chip RAM, 512 KB at $C00000) is let
 * go. With CD0.ISO there too (an ISO image: the AROS Live CD), the machine
 * gets Gayle's IDE port with an ATAPI CD-ROM drive (rtl/amiga/amiga_ide.v)
 * holding it; the drive's answers are model/atapi.c's, sectors from the
 * card. CONFIG.TXT in the same place, if there, may change the memory, a
 * setting a line:
 *     chip 512 | 1024 | 2048     chip RAM in KB (1024 and up: the ECS Agnus's)
 *     slow 0 | 512 | 1024 | 1536 slow RAM at $C00000 (more than 512: a
 *                                trapdoor board's, up to $D7FFFF)
 *     fast 0 | 4096              a Zorro II Fast RAM board (AutoConfig; not
 *                                in the Lakritz's build: no room on the 25F)
 *
 * Then, for as long as it runs:
 *   - DF0's track: when the drive's head is on a track the buffer does not
 *     hold, the buffer is filled with it, made into MFM as AmigaDOS writes
 *     it (as model/amiga_disk.c does); a track the machine wrote is decoded
 *     back first, into the image and onto the card;
 *   - USB keyboards' keys become the Amiga's raw key codes, sent as the
 *     keyboard sends them; a USB mouse's movement and buttons go to the
 *     machine's mouse counters.
 *
 * Sources: the Amiga Hardware Reference Manual (the keyboard's raw key
 * codes and how it sends them; the MFM format); USB-HID (the usage codes of
 * a boot keyboard); docs/amiga.md; machboot's sd.c, fat.c and usb.c, mach65's
 * text and USB drivers; shell/fw/st_main.c.
 */
#include "hwam.h"
#include "sd.h"
#include "fat.h"
#include "lib.h"
#include "usb.h"
#include "atapi.h"

#define M_DIR "\\SYS\\MACH68\\AMIGA"

static fat_vol_t *vol;
static uint8_t buf[512];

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

/* ---------------------------------------------------------------- the SDRAM through the host port */
static uint32_t haddr = 0xffffffffu;
static void hseek(uint32_t w) { if (w != haddr) { io_wr(IOAM_HADDR, w); haddr = w; } }
static void hput(uint32_t w, uint16_t v) { hseek(w); io_wr(IOAM_HDATA, v); haddr++; }
static uint16_t hget(uint32_t w) { hseek(w); uint16_t v = (uint16_t)io_rd(IOAM_HDATA); haddr++; return v; }

/* ---------------------------------------------------------------- the card */
static int find(const char *name, fat_entry_t *e)
{
	char path[40];
	mb_snprintf(path, sizeof path, "%s\\%s", M_DIR, name);
	return fat_find(vol, path, e);
}

/* a file into the SDRAM from word w; its size, or -1 */
static int32_t load(const char *name, uint32_t w, uint32_t max)
{
	fat_entry_t e;
	fat_file_t f;
	if (!find(name, &e)) return -1;
	if (e.size > max) e.size = max;
	fat_open(vol, &e, &f);
	hseek(w);
	for (uint32_t done = 0; done < e.size; done += 512) {
		if (fat_read(&f, buf, 512) <= 0) return -1;
		for (int i = 0; i < 512; i += 2)
			hput(haddr, (uint16_t)(buf[i] << 8 | buf[i + 1]));
	}
	/* the first words back */
	hseek(w);
	fat_seek0(&f);
	if (fat_read(&f, buf, 512) <= 0) return -1;
	for (int i = 0; i < 512; i += 2)
		if (hget(haddr) != (uint16_t)(buf[i] << 8 | buf[i + 1])) { say("The SDRAM does not keep what was written."); return -1; }
	return (int32_t)e.size;
}

/* ---------------------------------------------------------------- the CD drive's answers */
static atapi_t cd;
static uint32_t cd_first;
static uint8_t cd_buf[2048];
static int cd_sector(void *ctx, uint32_t lba, uint8_t *b)
{
	(void)ctx;
	for (int k = 0; k < 4; k++) {
		uint32_t s = fat_lba_at(vol, cd_first, lba * 2048 + (uint32_t)k * 512);
		if (!s || sd_read(s, b + 512 * k)) return -1;
	}
	return 0;
}
static void open_cd(void)
{
	fat_entry_t e;
	if (!find("CD0.ISO", &e) || e.size < 2048 * 16) return;
	cd_first = e.cluster;
	cd.sectors = e.size / 2048;
	cd.read_sector = cd_sector;
	say("CD0.ISO in the CD-ROM drive (Gayle's IDE port).");
}
/* the drive asks (it is busy meanwhile): the words into its buffer, then the answer */
static void cd_answer(void)
{
	uint32_t q = io_rd(IOAM_CDQ);
	int kind = (int)(q >> 24 & 3), n = 0, key = 0, err = 0;
	if (kind == 2) { atapi_identify(cd_buf); n = 512; }
	else {
		if (kind == 0) {
			uint8_t pkt[12];
			for (int i = 0; i < 3; i++) {
				uint32_t w = io_rd(IOAM_CDPKT + 4 * (uint32_t)i);
				pkt[4 * i] = (uint8_t)(w >> 24); pkt[4 * i + 1] = (uint8_t)(w >> 16);
				pkt[4 * i + 2] = (uint8_t)(w >> 8); pkt[4 * i + 3] = (uint8_t)w;
			}
			key = atapi_packet(&cd, pkt);
		}
		if (!key && cd.total) {
			int lim = (int)(q & 0xffff);
			if (!lim) lim = 0xfffe;
			if (lim > 2048) lim = 2048;
			n = atapi_block(&cd, cd_buf, cd.reading ? 2048 : (lim & ~1));
			if (n < 0) { err = 1; key = cd.sense_key; n = 0; }
		}
	}
	io_wr(IOAM_CDBA, 0);
	for (int i = 0; i < (n + 1) / 2; i++) io_wr(IOAM_CDBD, (uint32_t)(cd_buf[2 * i] << 8 | cd_buf[2 * i + 1]));
	io_wr(IOAM_CDRES, (uint32_t)err << 19 | (uint32_t)(cd.total != 0) << 18 | (uint32_t)cd.reading << 17 |
	      (uint32_t)(key & 15) << 12 | (uint32_t)(kind == 2 ? 0 : n));
}

/* ---------------------------------------------------------------- CONFIG.TXT: the machine's settings */
static int num(const char *p) { int v = 0; while (*p >= '0' && *p <= '9') v = v * 10 + (*p++ - '0'); return v; }
static uint32_t config(uint32_t mach)
{
	fat_entry_t e;
	fat_file_t f;
	if (!find("CONFIG.TXT", &e)) return mach;
	fat_open(vol, &e, &f);
	int n = fat_read(&f, buf, sizeof buf - 1);
	if (n <= 0) return mach;
	buf[n] = 0;
	for (char *l = (char *)buf; *l; ) {
		char *end = l;
		while (*end && *end != '\n' && *end != '\r') end++;
		char c = *end; *end = 0;
		while (*l == ' ' || *l == '\t') l++;
		if (!memcmp(l, "chip ", 5)) {
			int kb = num(l + 5);
			if (kb == 512 || kb == 1024 || kb == 2048) mach = (mach & ~3u) | (kb == 512 ? 0u : kb == 1024 ? 1u : 2u);
			else say("CONFIG.TXT: chip is 512, 1024 or 2048.");
		} else if (!memcmp(l, "slow ", 5)) {
			int kb = num(l + 5);
			if (kb == 0 || kb == 512 || kb == 1024 || kb == 1536) {
				int n = kb / 512;			/* bit 2 the low bit, bit 6 the high */
				mach = (mach & ~0x44u) | (n & 1 ? 0x04u : 0u) | (n & 2 ? 0x40u : 0u);
			} else say("CONFIG.TXT: slow is 0, 512, 1024 or 1536.");
		} else if (!memcmp(l, "fast ", 5)) {
			int kb = num(l + 5);
			if (kb == 0) mach &= ~0x80u; else if (kb == 4096) mach |= 0x80u; else say("CONFIG.TXT: fast is 0 or 4096.");
		}
		*end = c;
		l = *end ? end + 1 : end;
	}
	return mach;
}

/* ---------------------------------------------------------------- DF0 */
static struct { int have, wprot; uint32_t first, size; } df0;
static int tb_track = -1;

static uint32_t mfm_long(uint32_t x, uint32_t *prev)
{
	x &= 0x55555555;
	uint32_t c = ~((x << 1) | (x >> 1) | ((*prev & 1) << 31)) & 0xaaaaaaaa;
	*prev = x;
	return x | c;
}
static int tn;
static void tput(uint16_t w) { io_wr(IOAM_TBDATA, w); tn++; }
static void tput_long(uint32_t v) { tput((uint16_t)(v >> 16)); tput((uint16_t)v); }

/* the sector's 512 bytes from the image in the SDRAM */
static void sector(int track, int s, uint8_t *b)
{
	uint32_t w = AM_ADF_WORD + ((uint32_t)track * 11 + (uint32_t)s) * 256;
	for (int i = 0; i < 512; i += 2) { uint16_t v = hget(w + (uint32_t)i / 2); b[i] = (uint8_t)(v >> 8); b[i + 1] = (uint8_t)v; }
}

static uint32_t tb_flags(void) { return (df0.have ? TB_DISK : 0) | (df0.wprot ? TB_WPROT : 0); }

/* the track made into MFM, as AmigaDOS writes it, into the buffer */
static void fill(int track)
{
	uint32_t flags = tb_flags();
	io_wr(IOAM_TB, flags | TB_FILLING | (uint32_t)track);
	io_wr(IOAM_TBADDR, 0);
	tn = 0;
	if (track < 160 && df0.have) {
		uint32_t prev = 0;
		for (int s = 0; s < 11; s++) {
			sector(track, s, buf);
			tput(0xaaaa); tput(0xaaaa); tput(0x4489); tput(0x4489);
			prev = 1;
			uint32_t info = 0xff000000u | (uint32_t)track << 16 | (uint32_t)s << 8 | (uint32_t)(11 - s);
			uint32_t odd = info >> 1 & 0x55555555, even = info & 0x55555555, hsum = odd ^ even, dsum = 0;
			tput_long(mfm_long(odd, &prev)); tput_long(mfm_long(even, &prev));
			for (int i = 0; i < 8; i++) tput_long(mfm_long(0, &prev));
			tput_long(mfm_long(hsum >> 1, &prev)); tput_long(mfm_long(hsum, &prev));
			for (int i = 0; i < 128; i++) {
				uint32_t v = (uint32_t)buf[4*i] << 24 | (uint32_t)buf[4*i+1] << 16 | (uint32_t)buf[4*i+2] << 8 | buf[4*i+3];
				dsum ^= (v >> 1 & 0x55555555) ^ (v & 0x55555555);
			}
			tput_long(mfm_long(dsum >> 1, &prev)); tput_long(mfm_long(dsum, &prev));
			for (int half = 0; half < 2; half++)
				for (int i = 0; i < 128; i++) {
					uint32_t v = (uint32_t)buf[4*i] << 24 | (uint32_t)buf[4*i+1] << 16 | (uint32_t)buf[4*i+2] << 8 | buf[4*i+3];
					tput_long(mfm_long(half ? v : v >> 1, &prev));
				}
		}
	}
	while (tn < AM_TRACK_WORDS) tput(track < 160 && df0.have ? 0xaaaa : 0x0000);
	io_wr(IOAM_TB, flags | (uint32_t)track);	/* filled (and not written since) */
	tb_track = track;
}

/* the buffer's track, written by the machine, back into the image (and onto the card): every
   sector found whose checksums hold. The buffer is marked as being filled first: the head reads
   nothing meanwhile, and the buffer's one read port is the I/O processor's (rtl/amiga/amiga_track.v) */
static uint16_t trk[AM_TRACK_WORDS];
static void unfill(void)
{
	int track = tb_track, tw = AM_TRACK_WORDS;
	if (track < 0 || track >= 160 || !df0.have || df0.wprot) return;
	io_wr(IOAM_TB, tb_flags() | TB_FILLING | (uint32_t)track);
	io_wr(IOAM_TBADDR, 0);
	for (int i = 0; i < tw; i++) trk[i] = (uint16_t)io_rd(IOAM_TBDATA);
#define W(i) trk[((i) % tw + tw) % tw]
#define L(i) ((uint32_t)W(i) << 16 | W((i) + 1))
	for (int i = 0; i < tw; i++) {
		if (W(i) != 0x4489 || W(i + 1) != 0x4489) continue;
		int p = i + 2;
		uint32_t info = (L(p) & 0x55555555) << 1 | (L(p + 2) & 0x55555555);
		int t = (int)(info >> 16 & 0xff), sec = (int)(info >> 8 & 0xff);
		if ((info >> 24) != 0xff || t != track || sec > 10) continue;
		uint32_t dsum = (L(p + 24) & 0x55555555) << 1 | (L(p + 26) & 0x55555555), sum = 0;
		for (int k = 0; k < 128; k++) {
			uint32_t o = L(p + 28 + 2 * k) & 0x55555555, e = L(p + 28 + 256 + 2 * k) & 0x55555555;
			sum ^= o ^ e;
			uint32_t v = o << 1 | e;
			buf[4*k] = (uint8_t)(v >> 24); buf[4*k+1] = (uint8_t)(v >> 16); buf[4*k+2] = (uint8_t)(v >> 8); buf[4*k+3] = (uint8_t)v;
		}
		if (sum != dsum) continue;
		uint32_t off = ((uint32_t)track * 11 + (uint32_t)sec) * 512;
		hseek(AM_ADF_WORD + off / 2);
		for (int k = 0; k < 512; k += 2) hput(haddr, (uint16_t)(buf[k] << 8 | buf[k + 1]));
		uint32_t lba = off + 512 <= df0.size ? fat_lba_at(vol, df0.first, off) : 0;
		if (lba) sd_write(lba, buf);
		i = p + 28 + 512 - 1;
	}
#undef W
#undef L
}

static void open_df0(void)
{
	fat_entry_t e;
	int32_t n;
	df0.have = 0;
	if (!find("DF0.ADF", &e)) { say("DF0: empty (no DF0.ADF)."); return; }
	n = load("DF0.ADF", AM_ADF_WORD, 80 * 2 * 11 * 512);
	if (n != 80 * 2 * 11 * 512) { say("DF0.ADF is not an 880 KB disk."); return; }
	df0.have = 1; df0.first = e.cluster; df0.size = e.size;
	df0.wprot = (e.attr & 1) != 0;			/* read-only on the card */
	say(df0.wprot ? "DF0: DF0.ADF (write-protected)." : "DF0: DF0.ADF.");
}

/* ---------------------------------------------------------------- keyboard and mouse */
/* a boot keyboard's usage codes 04h-64h to the Amiga's raw key codes (0xff: none) */
static uint8_t hid2am[0x65];
static void keymap(void)
{
	static const uint8_t letters[26] = {		/* A..Z */
		0x20, 0x35, 0x33, 0x22, 0x12, 0x23, 0x24, 0x25, 0x17, 0x26, 0x27, 0x28, 0x37,
		0x36, 0x18, 0x19, 0x10, 0x13, 0x21, 0x14, 0x16, 0x34, 0x11, 0x32, 0x15, 0x31 };
	memset(hid2am, 0xff, sizeof hid2am);
	for (int i = 0; i < 26; i++) hid2am[0x04 + i] = letters[i];
	for (int i = 0; i < 10; i++) hid2am[0x1e + i] = (uint8_t)(0x01 + i);	/* 1..9, 0 */
	static const uint8_t rest[][2] = {
		{ 0x28, 0x44 }, { 0x29, 0x45 }, { 0x2a, 0x41 }, { 0x2b, 0x42 }, { 0x2c, 0x40 }, { 0x2d, 0x0b }, { 0x2e, 0x0c },
		{ 0x2f, 0x1a }, { 0x30, 0x1b }, { 0x31, 0x0d }, { 0x32, 0x2b }, { 0x33, 0x29 }, { 0x34, 0x2a }, { 0x35, 0x00 },
		{ 0x36, 0x38 }, { 0x37, 0x39 }, { 0x38, 0x3a }, { 0x39, 0x62 },
		{ 0x3a, 0x50 }, { 0x3b, 0x51 }, { 0x3c, 0x52 }, { 0x3d, 0x53 }, { 0x3e, 0x54 }, { 0x3f, 0x55 }, { 0x40, 0x56 },
		{ 0x41, 0x57 }, { 0x42, 0x58 }, { 0x43, 0x59 },			/* F1-F10 */
		{ 0x45, 0x5f }, { 0x49, 0x5f },					/* F12, Insert: Help */
		{ 0x4c, 0x46 },							/* Delete */
		{ 0x4f, 0x4e }, { 0x50, 0x4f }, { 0x51, 0x4d }, { 0x52, 0x4c },	/* arrows */
		{ 0x54, 0x5c }, { 0x55, 0x5d }, { 0x56, 0x4a }, { 0x57, 0x5e }, { 0x58, 0x43 },
		{ 0x59, 0x1d }, { 0x5a, 0x1e }, { 0x5b, 0x1f }, { 0x5c, 0x2d }, { 0x5d, 0x2e }, { 0x5e, 0x2f },
		{ 0x5f, 0x3d }, { 0x60, 0x3e }, { 0x61, 0x3f }, { 0x62, 0x0f }, { 0x63, 0x3c },	/* the keypad */
		{ 0x64, 0x30 },							/* the ISO key beside left Shift */
	};
	for (unsigned i = 0; i < sizeof rest / sizeof rest[0]; i++) hid2am[rest[i][0]] = rest[i][1];
}
/* the modifier bits (left Ctrl, Shift, Alt, GUI, right Ctrl, Shift, Alt, GUI) */
static const uint8_t mod2am[8] = { 0x63, 0x60, 0x64, 0x66, 0x63, 0x61, 0x65, 0x67 };

/* a key to the machine, as the keyboard sends it: bit 6 first, the up flag last, inverted */
static void key(int code, int down)
{
	uint8_t v = (uint8_t)((code & 0x7f) | (down ? 0 : 0x80));
	io_wr(IOAM_KEY, (uint8_t)~((v << 1) | (v >> 7)));
}

/* USB: Zeitlos's controller (shell/fw/usb.c), or the two small HID hosts (shell/rtl/sh_hid2.v),
   which answer "HID2" at 40h and keep each port's keys where the controller's compat blocks have them */
static int hid2;
static uint32_t kb_block(int blk)
{
	uint32_t info = usbh_rd(blk ? 0x020 : 0x000);
	if (hid2) return ((info >> 24) & 3) == 1 ? info | 0x80000000u : 0;
	return usb_keyboard_block(blk) >= 0 ? info | 0x80000000u : 0;
}

static uint8_t kdown[0x65];
static uint8_t mdown;
static void keyboard(void)
{
	uint8_t now[0x65];
	uint8_t mods = 0;
	memset(now, 0, sizeof now);
	for (int blk = 0; blk < 2; blk++) {
		uint32_t info = kb_block(blk);
		if (!info) continue;
		uint32_t keys = usbh_rd(blk ? 0x024 : 0x004);
		mods |= (uint8_t)info;
		for (int k = 0; k < 4; k++) { uint8_t c = (uint8_t)(keys >> (8 * k)); if (c < 0x65) now[c] = 1; }
	}
	for (int c = 4; c < 0x65; c++)
		if (now[c] != kdown[c] && hid2am[c] != 0xff) { key(hid2am[c], now[c]); kdown[c] = now[c]; }
	for (int b = 0; b < 8; b++) {
		int d = (mods >> b) & 1;
		if (d != ((mdown >> b) & 1)) key(mod2am[b], d);
	}
	mdown = mods;
}

static int mx = -1, my, mb;
static void move(int dx, int dy, int b)
{
	while (dx || dy || b != mb) {
		int sx = dx > 127 ? 127 : dx < -127 ? -127 : dx, sy = dy > 127 ? 127 : dy < -127 ? -127 : dy;
		io_wr(IOAM_MOUSE, (uint32_t)(sx & 0xff) | (uint32_t)(sy & 0xff) << 8 | (uint32_t)(b & 3) << 16);
		dx -= sx; dy -= sy; mb = b;
	}
}
static void mouse(void)
{
	if (hid2) {
		for (int blk = 0; blk < 2; blk++) {
			if (((usbh_rd(blk ? 0x020 : 0x000) >> 24) & 3) != 2) continue;
			uint32_t xy = usbh_rd(blk ? 0x028 : 0x008);
			int x = (int)(xy & 0xffff), y = (int)(xy >> 16), b = (int)(usbh_rd(blk ? 0x02c : 0x00c) & 3);
			if (mx >= 0) move((int16_t)(x - mx), (int16_t)(y - my), b);
			mx = x; my = y;
			return;
		}
		mx = -1;
		return;
	}
	for (int blk = 0; blk < 2; blk++) {
		if (usb_mouse_block(blk) < 0) continue;
		uint32_t c = usbh_rd(blk ? 0x02c : 0x00c);
		int x = (int)(c & 0x3ff) | (int)((c >> 28) & 1) << 10, y = (int)((c >> 10) & 0x3ff), b = (int)((c >> 20) & 0xff);
		if (mx >= 0) move(x - mx, y - my, b & 3);
		mx = x; my = y;
		return;
	}
	mx = -1;
}

/* ---------------------------------------------------------------- main */
static void stop(void) { for (;;) if (!hid2) usb_step(); }

int main(void)
{
	uint32_t mach = 0x04;				/* 512 KB of chip RAM, 512 KB at $C00000 */
	int32_t n;
	cls();
	put(1, 1, "mach68 Amiga 500");
	if (io_rd(IO_MAGIC) != IOAM_MAGIC_VAL) say("Not mach68's I/O processor for the Amiga.");
	keymap();
	hid2 = usbh_rd(0x40) == 0x48494432u;
	if (!hid2) usb_init();
	while (!(io_rd(IOAM_STAT) & AM_SDRAM)) ;
	if (sd_init()) { say("No card."); stop(); }
	if (fat_mount(FAT_SD) <= 0) { say("No FAT volume on the card."); stop(); }
	vol = &fat_vols[0];
	n = load("KICK.ROM", AM_ROM_WORD, 512 * 1024);
	if (n != 256 * 1024 && n != 512 * 1024) { say("No KICK.ROM (256 or 512 KB) in \\SYS\\MACH68\\AMIGA."); stop(); }
	if (n == 512 * 1024) mach |= 0x10;
	say(n == 512 * 1024 ? "ROM: KICK.ROM, 512 KB." : "ROM: KICK.ROM, 256 KB.");
	if (load("EXT.ROM", AM_EXT_WORD, 512 * 1024) == 512 * 1024) { mach |= 0x08; say("Extended ROM: EXT.ROM, 512 KB at $E00000."); }
	open_df0();
	open_cd();
	if (cd.sectors) mach |= 0x20;
	mach = config(mach);
	io_wr(IOAM_MACH, mach);
	int nofast = (mach & 0x80) && !(io_rd(IOAM_MACH) & 0x80);
	mach = io_rd(IOAM_MACH);
	fill(0);
	if (nofast) say("CONFIG.TXT: no Fast RAM on this board's build.");
	{
		char m[64];
		int slow = ((mach >> 2 & 1) | (mach >> 5 & 2)) * 512;
		mb_snprintf(m, sizeof m, "An A500: %d KB chip, %d KB slow, %d KB Fast RAM.", 512 << (mach & 3), slow, (mach & 0x80) ? 4096 : 0);
		say(m);
	}
	io_wr(IO_CTRL, 0);				/* let go; the text off */

	uint32_t last = ms_now();
	for (;;) {
		uint32_t st = io_rd(IOAM_STAT);
		if (st & AM_TRACK) {
			uint32_t d = io_rd(IOAM_DRIVE);
			if (d & 0x80000000u) unfill();
			fill((int)(d & 0xff));
		}
		if (st & AM_CDREQ) cd_answer();
		if (!hid2) usb_step();
		uint32_t now = ms_now();
		if (now != last) { last = now; keyboard(); mouse(); }
	}
}
