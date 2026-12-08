/*
 * mach65 -- the I/O processor's firmware: finds the cartridge images
 * on the card, shows them as a list, puts the chosen one into main
 * memory, tells the machine what cartridge it is, and switches the
 * machine on.
 *
 * The card: FAT, images in \SYS\MACH65\NES, *.NES (or, built with
 * MACHINE_A2600, in \SYS\MACH65\A2600, *.A26 and *.BIN); shown by
 * their long names where they have them.
 *
 * Keys (a pad, or a keyboard: shell/rtl/sh_pad.v): up and down, left
 * and right for a page; A or Start runs; Select reads the card again.
 * In a game: Select and Start held for a second, or Esc, comes back
 * here. Left alone after power-on, the first image starts by itself.
 *
 * Sources: NESDEV-INES (the header); A26-FACTS cartridge.md 9 (a 2600
 * image's board, from its size and its filler); machboot's sd.c and
 * fat.c do the card.
 */
#include "hw.h"
#include "sd.h"
#include "fat.h"
#include "fatw.h"
#include "lib.h"
#include "mem.h"
#include "pads.h"
#include "settings.h"

#define MAX_FILES 200
#define LIST_ROWS 22
#define LIST_TOP  4
#define CHR_BASE  0x80000u
#define AUTO_SECONDS 15

#define NAME_MAX 28

#ifdef MACHINE_A2600
#define M_TITLE  "mach65 2600"
#define M_DIR    "\\SYS\\MACH65\\A2600"
#define M_NOFILE "No .A26 or .BIN files in \\SYS\\MACH65\\A2600."
#define M_NODIR  "No \\SYS\\MACH65\\A2600 on the card."
#else
#define M_TITLE  "mach65 NES"
#define M_DIR    "\\SYS\\MACH65\\NES"
#define M_NOFILE "No .NES files in \\SYS\\MACH65\\NES."
#define M_NODIR  "No \\SYS\\MACH65\\NES on the card."
#endif
static fat_entry_t files[MAX_FILES];
static char names[MAX_FILES][NAME_MAX + 1];	/* as shown: the long name if there is one */
#ifdef MACHINE_A2600
#include "../../model/a26_board.h"
static signed char tagged[MAX_FILES];	/* a board its whole name gives ("[E0]"): board | Superchip << 4, or -1 */
#endif
static int nfiles;
static fat_vol_t *vol;
static uint8_t buf[512];

static void put(int row, int col, const char *s, int hl)
{
	for (; *s && col < TEXT_COLS; s++, col++)
		text_wr(row * TEXT_COLS + col, (uint8_t)*s | (hl ? 0x100 : 0));
}
static void clear_row(int row)
{
	for (int c = 0; c < TEXT_COLS; c++)
		text_wr(row * TEXT_COLS + c, ' ');
}
static void cls(void)
{
	for (int r = 0; r < TEXT_ROWS; r++)
		clear_row(r);
}
static void status(const char *s)
{
	clear_row(TEXT_ROWS - 2);
	put(TEXT_ROWS - 2, 2, s, 0);
}
/* lines of the memory's start-up, from row 3 down (the list is drawn over them later) */
static int say_row;
static void say(const char *s)
{
	if (LIST_TOP - 1 + say_row < TEXT_ROWS - 3) {
		clear_row(LIST_TOP - 1 + say_row);
		put(LIST_TOP - 1 + say_row, 0, s, 0);
		say_row++;
	}
}
static void wait_ms(uint32_t ms)
{
	uint32_t t0 = ms_now();
	while (ms_now() - t0 < ms)
		pads_step();
}

static uint32_t pads(void)
{
	uint32_t p;
	pads_step();		/* USB: what the keyboards and pads say goes into IO_PADS with the rest */
	p = io_rd(IO_PADS);
	return (p & 0xff) | ((p >> 8) & 0xff) | (p & PADS_MENU);
}
/* a key newly down, or held long enough to repeat */
static uint32_t key(void)
{
	static uint32_t last, since, next;
	uint32_t p = pads(), now = ms_now(), hit = p & ~last;
	if (p != last) { since = now; next = 400; }
	else if (p && now - since > next) { hit = p; next += 80; }
	last = p;
	return hit;
}

/* the image's extension: 0 none of ours, else its length with the dot */
static int has_ext_nes(const char *n)
{
	size_t l = strlen(n);
#ifdef MACHINE_A2600
	return (l > 4 && (!strcmp_ci(n + l - 4, ".A26") || !strcmp_ci(n + l - 4, ".BIN"))) ? 4 : 0;
#else
	return (l > 4 && !strcmp_ci(n + l - 4, ".NES")) ? 4 : 0;
#endif
}
static int up(char c) { return c >= 'a' && c <= 'z' ? c - 32 : c; }
static int name_lt(const char *a, const char *b)
{
	for (; *a && up(*a) == up(*b); a++, b++)
		;
	return up(*a) < up(*b);
}

/* 0: files found */
static int scan(void)
{
	fat_entry_t dir, e;
	fat_dir_t d;
	int n;
	nfiles = 0;
	vol = 0;
	if (sd_init())
		return 1;
	n = fat_mount(FAT_SD);
	if (n <= 0)
		return 2;
	for (int i = 0; i < 4 && !vol; i++)
		if (fat_vols[i].type && fat_find(&fat_vols[i], M_DIR, &dir) && (dir.attr & FAT_ATTR_DIR))
			vol = &fat_vols[i];
	if (!vol)
		return 3;
	settings_load(vol);		/* the pads' mappings kept on this card (none if it has none) */
	pads_remap();
	fat_dir_open(vol, dir.cluster, &d);
	while (nfiles < MAX_FILES && fat_dir_next(&d, &e)) {
		int j;
		char shown[NAME_MAX + 1];
		const char *from = fat_lfn[0] ? fat_lfn : e.name;
		size_t l;
		if ((e.attr & FAT_ATTR_DIR) || !has_ext_nes(e.name))
			continue;
		/* the name without its extension, as much of it as fits */
		l = strlen(from);
		if (has_ext_nes(from))
			l -= 4;
		if (l > NAME_MAX)
			l = NAME_MAX;
		memcpy(shown, from, l);
		shown[l] = 0;
#ifdef MACHINE_A2600
		int tsc, tb = a26_board_tag(from, &tsc);	/* (from the whole name: the shown one may be cut short) */
#endif
		for (j = nfiles; j > 0 && name_lt(shown, names[j - 1]); j--) {
#ifdef MACHINE_A2600
			tagged[j] = tagged[j - 1];
#endif
			files[j] = files[j - 1];
			memcpy(names[j], names[j - 1], sizeof names[j]);
		}
		files[j] = e;
#ifdef MACHINE_A2600
		tagged[j] = (signed char)(tb < 0 ? -1 : tb | tsc << 4);
#endif
		memcpy(names[j], shown, sizeof shown);
		nfiles++;
	}
	return nfiles ? 0 : 4;
}

static const char *const scan_msg[] = {
	"", "No card. Put one in.", "No FAT volume on the card.",
	M_NODIR, M_NOFILE
};

static void draw(int top, int cur)
{
	char line[TEXT_COLS + 1];
	for (int r = 0; r < LIST_ROWS; r++) {
		int i = top + r;
		clear_row(LIST_TOP + r);
		if (i == nfiles) {		/* after the images: the settings */
			put(LIST_TOP + r, 2, " Controllers...", i == cur);
			continue;
		}
		if (i > nfiles)
			continue;
		mb_snprintf(line, sizeof line, " %-28s %4uK ", names[i], (unsigned)((files[i].size + 1023) >> 10));
		put(LIST_TOP + r, 2, line, i == cur);
	}
	if (cur < nfiles)
		mb_snprintf(line, sizeof line, "%d of %d", cur + 1, nfiles);
	else
		line[0] = 0;
	clear_row(LIST_TOP + LIST_ROWS);
	put(LIST_TOP + LIST_ROWS, 30, line, 0);
}

/*
 * The memory at 6000h of a cartridge with a battery is kept on the
 * card: \SYS\MACH65\SAVES\NES\ and the image's short name with .SAV,
 * 8 KB. It is read when the image is loaded, and written when the
 * game has changed it: once the memory has been quiet for a second
 * (so that what is written is not half of something), at most every
 * five seconds, and on the way back to the menu.
 */
#define SAVE_SIZE 8192
static int battery;		/* the running image has one */
static char save_name[13];
static int save_wanted;		/* the memory has changed since it was last written */
static uint32_t save_serial;	/* the volume the image came from */
static uint32_t t_change, t_saved;

static void wram_fill(void *ctx, uint32_t n, uint8_t *sec)
{
	(void)ctx;
	io_wr(IO_SADDR, n * 512);
	for (int i = 0; i < 512; i++)
		sec[i] = (uint8_t)io_rd(IO_SDATA);
}

/* the kept memory as the card has it, or empty */
static void __attribute__((unused)) save_load(const fat_entry_t *image)
{
	fat_entry_t e;
	fat_file_t f;
	char path[40];
	size_t l = strlen(image->name);
	uint32_t n = 0;
	memcpy(save_name, image->name, l + 1);
	memcpy(save_name + l - 3, "SAV", 3);
	mb_snprintf(path, sizeof path, "\\SYS\\MACH65\\SAVES\\NES\\%s", save_name);
	save_serial = fatw_serial(vol);
	io_wr(IO_SADDR, 0);
	if (battery && fat_find(vol, path, &e) && !(e.attr & FAT_ATTR_DIR) && e.size == SAVE_SIZE) {
		fat_open(vol, &e, &f);
		for (; n < SAVE_SIZE; n += 512) {
			if (fat_read(&f, buf, 512) != 512)
				break;
			for (int i = 0; i < 512; i++)
				io_wr(IO_SDATA, buf[i]);
		}
	}
	for (; n < SAVE_SIZE; n++)
		io_wr(IO_SDATA, 0);
	(void)io_rd(IO_SSTAT);
	save_wanted = 0;
}

/* 0: written, or nothing to write */
static int save_store(void)
{
	fat_entry_t d;
	uint32_t c1, c2;
	int r;
	if (!battery || !save_wanted)
		return 0;
	t_saved = ms_now();
	/* only onto the card the game came from */
	if (fatw_serial(vol) != save_serial)
		return FATW_CHANGED;
	(void)io_rd(IO_SSTAT);
	if (!fat_find(vol, "\\SYS\\MACH65", &d))
		return FATW_IO;
	if ((r = fatw_mkdir(vol, d.cluster, "SAVES", &c1)) != 0)
		return r;
	if ((r = fatw_mkdir(vol, c1, "NES", &c2)) != 0)
		return r;
	if ((r = fatw_save(vol, c2, save_name, SAVE_SIZE, wram_fill, 0)) != 0)
		return r;
	/* changed while it was being written: what is on the card may be
	   half of each; it is written again soon */
	if (io_rd(IO_SSTAT) & 1)
		t_change = ms_now();
	else
		save_wanted = 0;
	return 0;
}

/* 0: in memory, and the machine told */
#ifdef MACHINE_A2600
/* A 2600 image: its board from its file's name if that names one
   ("[E0]"), else guessed from its bytes as they go to main memory
   (model/a26_board.h, which the model uses too). CART: bits 2-0 and 7
   the board (A26_*), 3 the Superchip, 4 the colour switch at B/W, 6-5
   the difficulty switches at A, 10-8 log2 of the size in 2 KB. */
static const char *load(const fat_entry_t *e, int tag)
{
	static char why[TEXT_COLS];
	fat_file_t f;
	uint32_t size = e->size, done = 0, cart, l2 = 0;
	int scheme, sc;
	a26_guess_t g;
	if (size != 2048 && size != 4096 && size != 8192 && size != 12288 && size != 16384 && size != 32768 && size != 65536) {
		mb_snprintf(why, sizeof why, "%u bytes: no board of that size.", (unsigned)size);
		return why;
	}
	if (tag >= 0 && !a26_board_fits(tag & 15, size)) {
		mb_snprintf(why, sizeof why, "%u bytes: not the board its name says.", (unsigned)size);
		return why;
	}
	a26_guess_init(&g);
	mem_open();
	fat_open(vol, e, &f);
	mem_begin(0);
	while (done < size) {
		uint32_t n = size - done > 512 ? 512 : size - done;
		if (fat_read(&f, buf, n) != (int)n)
			return "The card stopped answering.";
		for (uint32_t i = 0; i < n; i++) {
			a26_guess_byte(&g, buf[i]);
			mem_byte(buf[i]);
		}
		pads_step();
		done += n;
	}
	if (mem_end())
		return "Main memory does not read back what was written.";
	scheme = a26_guess_end(&g, &sc);
	if (tag >= 0) {
		scheme = tag & 15;
		sc = tag >> 4;
	}
	while ((2048u << l2) < size)
		l2++;
	cart = (uint32_t)(scheme & 7) | (uint32_t)(scheme & 8) << 4 | (sc ? 8u : 0u) | l2 << 8;
	cart |= (settings_console() & 7) << 4;		/* the console's switches, as set on the Controllers screen */
	battery = 0;
	io_wr(IO_CART, cart);
	return 0;
}
#else
static const char *load(const fat_entry_t *e, int tag)
{
	(void)tag;
	static char why[TEXT_COLS];
	fat_file_t f;
	/* the mappers the machine has (model/nes_cart.h's list) */
	static const uint8_t known[] = {
		0, 1, 2, 3, 4, 7, 9, 10, 11, 16, 18, 19, 21, 22, 23, 24, 25, 26, 32, 33, 34,
		48, 64, 65, 66, 67, 69, 70, 71, 73, 75, 76, 78, 79, 80, 82, 85, 87, 88, 89,
		93, 94, 95, 97, 113, 118, 140, 146, 152, 153, 154, 158, 159, 180, 184, 185,
		206, 207, 210, 232
	};
	uint32_t prg, chr, mapper, sub = 0, done = 0, cart, ok = 0;
	mem_open();
	fat_open(vol, e, &f);
	if (fat_read(&f, buf, 16) != 16 || buf[0] != 'N' || buf[1] != 'E' || buf[2] != 'S' || buf[3] != 0x1a)
		return "Not a cartridge image.";
	mapper = (buf[6] >> 4) | (buf[7] & 0xf0);
	prg = buf[4] * 16384u;
	chr = buf[5] * 8192u;
	/* as model/nes.c reads it: the later format only where it says nothing
	   new; an old image with text in its last bytes has half the number */
	if ((buf[7] & 0x0c) == 0x08) {
		if ((buf[8] & 0x0f) || buf[9])
			return "An NES 2.0 header this does not read.";
		sub = buf[8] >> 4;
	} else if (buf[12] | buf[13] | buf[14] | buf[15])
		mapper &= 0x0f;
	for (unsigned i = 0; i < sizeof known; i++)
		if (known[i] == mapper)
			ok = 1;
	if (!ok) {
		mb_snprintf(why, sizeof why, "Mapper %u: not there yet.", (unsigned)mapper);
		return why;
	}
	if (buf[6] & 0x04)
		return "Has a trainer: not there.";
	if ((buf[6] & 0x08) && mapper != 78)		/* (78 uses the bit to say which board) */
		return "Four name tables: not there.";
	if (!prg || (prg & (prg - 1)) || (chr & (chr - 1)) || prg > 0x80000 || chr > 0x40000)
		return "Sizes this machine does not take.";
	if (e->size < 16 + prg + chr)
		return "The file is too short.";
	battery = (buf[6] >> 1) & 1;
	cart = mapper << 24 | ((buf[6] >> 3) & 1) | (buf[6] & 2) | ((buf[6] & 1) << 3) | (chr ? 0 : 0x10) | 0x20
	     | (sub & 3) << 6 | (sub >> 2) << 14
	     | (((prg >> 13) - 1) << 8) | ((chr ? (chr >> 10) - 1 : 7) << 16);
	for (int part = 0; part < 2; part++) {
		uint32_t left = part ? chr : prg;
		mem_begin(part);
		while (left) {
			uint32_t n = left > 512 ? 512 : left;
			if (fat_read(&f, buf, n) != (int)n)
				return "The card stopped answering.";
			for (uint32_t i = 0; i < n; i++)
				mem_byte(buf[i]);
			pads_step();
			left -= n;
			done += n;
			if (!(done & 0x3fff)) {
				mb_snprintf(why, sizeof why, "Loading: %u of %u KB",
					    (unsigned)(done >> 10), (unsigned)((prg + chr) >> 10));
				status(why);
			}
		}
		if (mem_end())
			return "Main memory does not read back what was written.";
	}
	save_load(e);
	io_wr(IO_CART, cart);
	return 0;
}
#endif

/*
 * Controllers: each pad's mapping, set by pressing its buttons for the
 * machine's controls in turn, and kept on the card for that kind of
 * pad (settings.c). The keyboard's keys are fixed (pads.c).
 */
static const struct { const char *name; uint8_t bit; } ctl[] = {
#ifdef MACHINE_A2600
	{ "Up", 4 }, { "Down", 5 }, { "Left", 6 }, { "Right", 7 },
	{ "Fire", 0 }, { "Game Reset", 3 }, { "Game Select", 2 },
#else
	{ "Up", 4 }, { "Down", 5 }, { "Left", 6 }, { "Right", 7 },
	{ "A", 0 }, { "B", 1 }, { "Select", 2 }, { "Start", 3 },
#endif
};
#define NCTL ((int)(sizeof ctl / sizeof ctl[0]))
#define CTL_TOP 9

static const char *ctl_name(int bit)
{
	for (int i = 0; i < NCTL; i++)
		if (ctl[i].bit == bit) return ctl[i].name;
	return "?";
}

/* "button 5, hat up", as much as fits */
static void inputs_text(uint32_t in, char *out, int room)
{
	int l = 0;
	out[0] = 0;
	if (!in) {
		mb_snprintf(out, (size_t)room, "-");
		return;
	}
	for (int b = 0; b < 28; b++) {
		if (!((in >> b) & 1))
			continue;
		l += mb_snprintf(out + l, (size_t)(room - l), "%s%s", l ? ", " : "", hidpad_input_name(b));
		if (l >= room - 1)
			break;
	}
}

static void show_map(const padmap_t *m, int mark)
{
	char line[TEXT_COLS + 1], ins[TEXT_COLS];
	for (int i = 0; i < NCTL; i++) {
		inputs_text(m->in[ctl[i].bit], ins, TEXT_COLS - 16);
		mb_snprintf(line, sizeof line, "%c %-11s %s", i == mark ? '>' : ' ', ctl[i].name, ins);
		clear_row(CTL_TOP + i);
		put(CTL_TOP + i, 2, line, i == mark);
	}
}

static uint32_t pad_in(int n)
{
	uint32_t in = 0;
	pads_step();
	if (!pads_inputs(n, &in))
		return 0;
	return in;
}

/* the mapping of pad n, set by pressing: 1 kept, 0 not */
static int set_up(int n)
{
	uint16_t vid, pid;
	padmap_t m;
	int kept;
	const hidpad_t *lay;
	char line[TEXT_COLS + 1];
	if (!pads_pad(n, &vid, &pid, &m, &kept, &lay))
		return 0;
#ifdef MACHINE_A2600
	m.in[1] = 0;		/* (B: the 2600's fire button is A or B; only what is set for Fire is) */
#endif
	for (int i = 0; i < NCTL; i++) {
		uint32_t base, in = 0, t0;
		show_map(&m, i);
		mb_snprintf(line, sizeof line, "Press for %s (5 s: as it is)", ctl[i].name);
		status(line);
		/* let go first; what stays down after a while (a stick that is never centred) is not counted */
		t0 = ms_now();
		while (pad_in(n) && ms_now() - t0 < 1500)
			;
		base = pad_in(n);
		t0 = ms_now();
		while (ms_now() - t0 < 5000) {
			if (pads() & PADS_MENU)
				return 0;		/* Esc: as it was */
			in = pad_in(n) & ~base;
			if (in)
				break;
		}
		if (in)
			m.in[ctl[i].bit] = in;
	}
	show_map(&m, -1);
	/* only a mapping that works is kept: its own A (Fire) keeps it, its own Select starts again */
	mb_snprintf(line, sizeof line, "%s: keep it   %s: again", ctl_name(0), ctl_name(2));
	status(line);
	{
		uint32_t t0 = ms_now();
		while (pad_in(n) && ms_now() - t0 < 1500)
			;
		t0 = ms_now();
		while (ms_now() - t0 < 10000) {
			uint8_t b = hidpad_apply(&m, pad_in(n));
			if (pads() & PADS_MENU)
				return 0;
			if (b & PAD_A) {
				settings_put(vid, pid, &m);
				pads_remap();
				status(settings_save(vol) ? "Kept until power-off: the card was not written." : "Kept, and written to the card.");
				return 1;
			}
			if (b & PAD_SELECT)
				return set_up(n);
		}
	}
	status("Not kept: as it was.");
	return 0;
}

#ifdef MACHINE_A2600
/* the 2600's console switches, below the pads: bit of settings_console(), name, the two positions */
static const struct { const char *name, *off, *on; } sw[3] = {
	{ "Colour", "Color", "B/W" }, { "Left difficulty", "B", "A" }, { "Right difficulty", "B", "A" } };
#define NSW 3
#define SW_TOP 20
static void show_switches(int sel)
{
	char line[TEXT_COLS + 1];
	uint32_t v = settings_console();
	for (int i = 0; i < NSW; i++) {
		mb_snprintf(line, sizeof line, " %-17s %-5s ", sw[i].name, (v >> i) & 1 ? sw[i].on : sw[i].off);
		clear_row(SW_TOP + i);
		put(SW_TOP + i, 2, line, sel == 2 + i);
	}
}
#else
#define NSW 0
#endif

static void controllers(void)
{
	int sel = 0;
	uint32_t t_draw = 0;
	for (int r = 2; r < TEXT_ROWS - 1; r++)
		clear_row(r);
	put(3, 2, "Controllers", 0);
	put(TEXT_ROWS - 3, 2, "Keyboard: arrows, X, Z, Tab, Enter", 0);
	status("A: set up   Select: as made   B: back");
	while (pads())
		;
	key();
	for (;;) {
		uint32_t k = key(), now = ms_now();
		int redraw = 0;
		if (k & PAD_UP) { sel = sel ? sel - 1 : 1 + NSW; redraw = 1; }
		if (k & PAD_DOWN) { sel = sel == 1 + NSW ? 0 : sel + 1; redraw = 1; }
		if ((k & PAD_B) || (pads() & PADS_MENU))
			break;
#ifdef MACHINE_A2600
		if (sel >= 2) {
			if (k & (PAD_A | PAD_START | PAD_LEFT | PAD_RIGHT)) {	/* the other position */
				settings_set_console(settings_console() ^ (1u << (sel - 2)));
				status(settings_save(vol) ? "Set until power-off: the card was not written." : "Set, and written to the card.");
				redraw = 1;
			}
			k &= ~(uint32_t)(PAD_A | PAD_START | PAD_SELECT);
		}
#endif
		if (k & (PAD_A | PAD_START)) {
			set_up(sel);
			while (pads())
				;
			key();
			redraw = 1;
		}
		if (k & PAD_SELECT) {
			uint16_t vid, pid;
			padmap_t m;
			int kept;
			const hidpad_t *lay;
			if (pads_pad(sel, &vid, &pid, &m, &kept, &lay) && kept) {
				settings_put(vid, pid, 0);
				pads_remap();
				status(settings_save(vol) ? "As made, until power-off: the card was not written." : "As made, and written to the card.");
			}
			redraw = 1;
		}
		if (redraw || now - t_draw > 500) {	/* (pads come and go) */
			t_draw = now;
			for (int n = 0; n < 2; n++) {
				uint16_t vid, pid;
				padmap_t m;
				int kept;
				const hidpad_t *lay;
				char line[TEXT_COLS + 1];
				if (pads_pad(n, &vid, &pid, &m, &kept, &lay)) {
					mb_snprintf(line, sizeof line, " Pad %d  %04x:%04x  %s ", n + 1, vid, pid, kept ? "set up" : "as made");
					if (n == sel)
						show_map(&m, -1);
				} else {
					mb_snprintf(line, sizeof line, " Pad %d  none ", n + 1);
					if (n == sel)
						for (int i = 0; i < NCTL; i++)
							clear_row(CTL_TOP + i);
				}
				clear_row(5 + n);
				put(5 + n, 2, line, n == sel);
			}
#ifdef MACHINE_A2600
			show_switches(sel);
#endif
		}
	}
	while (pads())
		;
	key();
}

int main(void)
{
	int cur = 0, top = 0, r, first = 1, was_counting = 0;
	io_wr(IO_CTRL, CTRL_OFF | CTRL_TEXT);
	cls();
	put(1, 2, M_TITLE, 0);
	put(1, 28, "experimental", 0);
	pads_init();
	if (mem_init(say)) {
		status("Main memory is not usable.");
		for (;;)
			io_wr(IO_CTRL, CTRL_OFF | CTRL_TEXT | ((ms_now() & 0x80) ? CTRL_LED : 0));
	}
	say_row = 0;
	for (;;) {
		cur = top = 0;
		clear_row(2);
		if (mem_note())
			put(2, 2, mem_note(), 0);	/* what the memory's start-up found, kept in view */
		for (int r2 = -1; r2 < LIST_ROWS + 1; r2++)
			clear_row(LIST_TOP + r2);
		status("Reading the card...");
		while ((r = scan()) != 0) {
			status(scan_msg[r]);
			wait_ms(1000);
		}
		status("Up, Down: choose   A or Start: run");
		draw(top, cur);
		/* Left alone after power-on, the first image starts by itself:
		   a board whose controllers do not answer still shows a game. */
		int countdown = first ? AUTO_SECONDS : -1;
		uint32_t t_count = ms_now();
		first = 0;
		for (;;) {
			uint32_t k = key(), now = ms_now();
			int was = cur;
			io_wr(IO_CTRL, CTRL_OFF | CTRL_TEXT | ((now & 0x200) ? CTRL_LED : 0));  /* the LED: twice a second, the menu is alive */
			if (pads())
				countdown = -1;
			if (countdown >= 0 && now - t_count >= 1000) {
				char line[TEXT_COLS];
				t_count = now;
				if (--countdown < 0)
					k = PAD_START;
				else {
					mb_snprintf(line, sizeof line, "Starts by itself in %d s; a key stops that", countdown);
					status(line);
				}
			} else if (countdown < 0 && was_counting) {
				status("Up, Down: choose   A or Start: run");
			}
			was_counting = countdown >= 0;
			if (k & PAD_UP) cur--;
			if (k & PAD_DOWN) cur++;
			if (k & PAD_LEFT) cur -= LIST_ROWS;
			if (k & PAD_RIGHT) cur += LIST_ROWS;
			if (cur < 0) cur = 0;
			if (cur > nfiles) cur = nfiles;	/* (nfiles: the Controllers row) */
			if (cur < top) top = cur;
			if (cur >= top + LIST_ROWS) top = cur - LIST_ROWS + 1;
			if (cur != was)
				draw(top, cur);
			if ((k & PAD_SELECT) && !(pads() & PAD_START))
				break;		/* read the card again (it may be another one) */
			if ((k & (PAD_A | PAD_START)) && cur == nfiles) {
				controllers();
				break;		/* the list again, from the card */
			}
			if (k & (PAD_A | PAD_START)) {
#ifdef MACHINE_A2600
				const char *err = load(&files[cur], tagged[cur]);
#else
				const char *err = load(&files[cur], -1);
#endif
				if (err) {
					status(err);
					continue;
				}
				/* the machine on, the text away; back at the menu key,
				   or Select and Start held for a second */
				io_wr(IO_CTRL, CTRL_LED);
				uint32_t held = 0;
				for (;;) {
					uint32_t p = pads(), now = ms_now();
					if ((p & (PAD_SELECT | PAD_START)) != (PAD_SELECT | PAD_START))
						held = now;
					if ((p & PADS_MENU) || now - held > 1000)
						break;
					if (battery) {
						if (io_rd(IO_SSTAT) & 1) {
							save_wanted = 1;
							t_change = now;
						}
						if (save_wanted && now - t_change > 1000 && now - t_saved > 5000)
							save_store();
					}
				}
				io_wr(IO_CTRL, CTRL_OFF | CTRL_TEXT);
				if (battery && (io_rd(IO_SSTAT) & 1))
					save_wanted = 1;
				int sr = save_store();
				int late = mem_late();
				while (pads())
					;
				key();
				status(late ? (late & 1 ? "Main memory was LATE (program)." : "Main memory was LATE (patterns).")
				       : sr ? "The game's memory could not be saved." : "Up, Down: choose   A or Start: run");
			}
		}
	}
}
