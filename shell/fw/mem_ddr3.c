/*
 * mach65 -- main memory (mem.h) on DDR3: Zeitlos's controller and PHY
 * through shell/rtl/sh_ddr3mem.v's slow way.
 *
 * The read path's training is Zeitlos's (sw/bios/bios.c at commit
 * b62a74b, ours), carried over with its reasoning and changed only in
 * where it reads, writes and prints: the scan of write delay, read
 * phase, gate and offset on a block whose every byte differs, a cell
 * counted only if exactly one offset works in it, the pick of the
 * cell that also works a phase either side, the check through the
 * normal path. Zeitlos's docs/ddr3.md says what each step is for.
 *
 * Loading: a region's bytes go in as words, four to a block of 16,
 * with the controller's "training writes" on (it then writes without
 * reading first: four words in a row leave a block right). A sum of
 * what was written is compared with a sum read back.
 *
 * Addresses: a byte at offset o of region r is in block o / 16 of
 * bank r; the controller's word address is {row, bank, column block,
 * word} = {block[21:7], r, block[6:0], o[3:2]}.
 *
 * Sources: Zeitlos's sw/bios/bios.c and rtl/mem/ddr3.v (the registers),
 * commit b62a74b.
 */
#include "mem.h"
#include "hw.h"
#include "lib.h"

#define MEMW(a)     REG32(0x40000000u + ((uint32_t)(a) << 2))
#define D_STATUS    REG32(0x60000000u)
#define D_TUNE      REG32(0x60000004u)
#define D_CTRL      REG32(0x60000008u)
#define D_OWN       REG32(0x6000000cu)  /* sh_ddr3mem.v: bit 0 the slow way is open, 1 and 2 late */

#define CTRL_HOLD_REFRESH 1
#define CTRL_TRAIN_WRITES 4
#define CTRL_RDBUF_OFF    8
#define CTRL_TRAINING (CTRL_TRAIN_WRITES | CTRL_RDBUF_OFF)

static void (*say)(const char *line);
static char line[41];
static int ln;
static char note[32];
static void out(const char *s) { while (*s && ln < 40) line[ln++] = *s++; }
static void hex(uint32_t v, int digits) { while (digits--) { int d = (v >> (4 * digits)) & 15; if (ln < 40) line[ln++] = (char)(d < 10 ? '0' + d : 'a' + d - 10); } }
static void nl(void) { line[ln] = 0; say(line); ln = 0; }

static uint32_t word_addr(int region, uint32_t o)
{
	uint32_t blk = o >> 4;
	return ((blk >> 7) << 12) | ((uint32_t)region << 9) | ((blk & 0x7f) << 2) | ((o >> 2) & 3);
}

/* the training block: region 0's last, far from anything a loader writes first */
#define TRAIN_AT word_addr(0, 0x7fff0)
#define CHECK_AT word_addr(0, 0x7ffe0)

static const uint32_t pat[4] = { 0x04030201, 0x08070605, 0x0c0b0a09, 0x100f0e0d };
static uint8_t tbl[2][8][8];

static uint32_t tune_of(uint32_t wd, uint32_t rs, uint32_t g, uint32_t o)
{
	return wd | (g << 4) | (g << 8) | (rs << 12) | (rs << 16) | (o << 20) | (o << 24);
}
static void write_pat(void)
{
	D_CTRL = CTRL_TRAINING;
	for (int i = 0; i < 4; i++)
		MEMW(TRAIN_AT + i) = pat[i];
	D_CTRL = CTRL_TRAINING | CTRL_HOLD_REFRESH;
}
static uint32_t score(void)
{
	uint32_t ok = 3, a, b;
	for (int i = 0; i < 4; i++) {
		a = MEMW(TRAIN_AT + i);
		b = MEMW(TRAIN_AT + i);
		if (a != b) return 0;
		if ((a & 0x00ff00ff) != (pat[i] & 0x00ff00ff)) ok &= ~1u;
		if ((a & 0xff00ff00) != (pat[i] & 0xff00ff00)) ok &= ~2u;
	}
	return ok;
}
static int nb(int lane, int rs, int g, uint8_t v)
{
	if (rs < 0) { rs = 7; g--; }
	if (rs > 7) { rs = 0; g++; }
	if (g < 0 || g > 7) return 0;
	return tbl[lane][rs][g] == v;
}
static int pick(int lane, uint32_t *rs_o, uint32_t *g_o, uint32_t *o_o)
{
	int best = -1;
	for (int rs = 0; rs < 8; rs++)
		for (int g = 0; g < 8; g++) {
			uint8_t v = tbl[lane][rs][g];
			if (v >= 0xfe) continue;
			int sc = nb(lane, rs - 1, g, v) + nb(lane, rs + 1, g, v);
			if (sc > best) { best = sc; *rs_o = (uint32_t)rs; *g_o = (uint32_t)g; *o_o = v; }
		}
	return best + 1;
}
/* both lanes' maps side by side: a row a read phase, a column a gate */
static void maps(void)
{
	for (int rs = 0; rs < 8; rs++) {
		out(" r"); hex((uint32_t)rs, 1);
		for (int lane = 0; lane < 2; lane++) {
			out(lane ? "  L1 " : "  L0 ");
			for (int g = 0; g < 8; g++) {
				uint8_t v = tbl[lane][rs][g];
				if (v == 0xff) out(".");
				else if (v == 0xfe) out("*");
				else hex(v, 1);
			}
		}
		nl();
	}
}
static void gatescan(void)
{
	out("gate scan (1=L0 2=L1 3=both):"); nl();
	D_CTRL = CTRL_TRAINING | CTRL_HOLD_REFRESH;
	for (uint32_t rs = 0; rs < 8; rs++) {
		out(" r"); hex(rs, 1); out(" ");
		for (uint32_t g = 0; g < 8; g++) {
			D_TUNE = tune_of(3, rs, g, 4);
			(void)MEMW(TRAIN_AT);
			hex((D_STATUS >> 4) & 3, 1);
		}
		nl();
	}
	D_CTRL = CTRL_TRAINING;
}

int mem_init(void (*say_)(const char *line))
{
	uint32_t wd, rs, g, o, sc, n;
	uint32_t rs0 = 0, g0 = 0, o0 = 0, rs1 = 0, g1 = 0, o1 = 0;
	int p0 = 0, p1 = 0;
	say = say_;
	ln = 0;
	for (n = 0; n < 2000 && !(D_OWN & 1); n++)
		;
	for (n = 0; n < 200000 && !(D_STATUS & 1); n++)
		;
	out("ddr3 "); hex(D_STATUS, 8);
	if (!(D_STATUS & 1)) { out(" init timeout"); nl(); return 1; }
	nl();
	gatescan();
	for (wd = 0; wd < 8; wd++) {
		for (rs = 0; rs < 8; rs++) {
			D_TUNE = tune_of(wd, 0, 0, 0);
			write_pat();
			for (g = 0; g < 8; g++) {
				tbl[0][rs][g] = 0xff;
				tbl[1][rs][g] = 0xff;
				for (o = 0; o < 16; o++) {
					D_TUNE = tune_of(wd, rs, g, o);
					sc = score();
					if (sc & 1) tbl[0][rs][g] = tbl[0][rs][g] == 0xff ? (uint8_t)o : 0xfe;
					if (sc & 2) tbl[1][rs][g] = tbl[1][rs][g] == 0xff ? (uint8_t)o : 0xfe;
				}
			}
		}
		p0 = pick(0, &rs0, &g0, &o0);
		p1 = pick(1, &rs1, &g1, &o1);
		if (p0 && p1) break;
	}
	D_CTRL = 0;
	if (wd == 8) {
		out("ddr3 training FAILED: the last maps"); nl();
		maps();
		return 1;
	}
	out("wd"); hex(wd, 1); nl();
	maps();
	D_TUNE = wd | (g0 << 4) | (g1 << 8) | (rs0 << 12) | (rs1 << 16) | (o0 << 20) | (o1 << 24);
	out("DDR3 tune "); hex(D_TUNE, 8);
	out(p0 == 3 ? " L0:C" : " L0:e");
	out(p1 == 3 ? " L1:C" : " L1:e");
	for (n = 0; n < (uint32_t)ln && n < sizeof note - 1; n++)
		note[n] = line[n];
	note[n] = 0;
	nl();
	/* through the normal path: a word, and a byte into it */
	MEMW(CHECK_AT) = 0xa5c3a5c3;
	MEMW(CHECK_AT + 1) = 0x5a3c5a3c;
	*(volatile uint8_t *)(0x40000000u + (CHECK_AT << 2) + 1) = 0x77;
	out("ddr3 check "); hex(MEMW(CHECK_AT), 8); out(" "); hex(MEMW(CHECK_AT + 1), 8);
	if (MEMW(CHECK_AT) != 0xa5c377c3 || MEMW(CHECK_AT + 1) != 0x5a3c5a3c) { out(" FAILED"); nl(); return 1; }
	out(" ok"); nl();
	return 0;
}

const char *mem_note(void) { return note[0] ? note : 0; }

static int reg;
static uint32_t off, acc, sum, count;

void mem_open(void)
{
	/* the engine lets go of the PHY a moment after the machine is switched off */
	for (uint32_t n = 0; n < 100000 && !(D_OWN & 1); n++)
		;
	D_OWN = 0;		/* forget the late marks */
}
void mem_begin(int region)
{
	reg = region; off = 0; acc = 0; sum = 0; count = 0;
	D_CTRL = CTRL_TRAIN_WRITES;
}
void mem_byte(uint8_t b)
{
	acc |= (uint32_t)b << (8 * (off & 3));
	if ((off & 3) == 3) {
		MEMW(word_addr(reg, off)) = acc;
		sum += acc;
		acc = 0;
	}
	off++;
	count++;
}
int mem_end(void)
{
	uint32_t back = 0;
	D_CTRL = 0;
	for (uint32_t o = 0; o + 3 < count; o += 4)
		back += MEMW(word_addr(reg, o));
	return back != sum;
}
int mem_late(void)
{
	uint32_t l = (D_OWN >> 1) & 3;
	return (int)l;
}
