/* mach68 -- the Amiga model (model/amiga.h): the memory map, the chip bus and
 * its slots, the beam, the copper, the bitplanes, the interrupts.
 *
 * The chip bus: one memory slot each colour clock (CCK, two CPU clocks), a
 * line of 227 of them on a PAL machine (0..$E2). The fixed slots are the odd
 * ones near the line's start: refresh ($E2, $01, $03, $05), disk ($07, $09,
 * $0B), audio ($0D..$13), sprites ($15..$33); the bitplanes take the slots
 * of their fetch window in the HRM's order; the copper uses even slots left
 * over, then the blitter (to come), then the 68000, which uses even slots
 * only and waits (DTACK) until one is free. The CIAs are reached through the
 * E clock (VPA), as on the ST; the ROM without waiting.
 *
 * What is modelled is what the HRM's chapters on the copper, playfields and
 * system control say; the slot table, the fetch-to-pixel delay (6 hires
 * pixels from the BPL1DAT load, so that DDFSTRT $38 shows from DIWSTRT $81)
 * and the CPU's slot rule are to be checked against more documents and
 * real machines (docs/amiga.md).
 *
 * Sources: the Amiga Hardware Reference Manual (registers, DMA slots, copper,
 * playfields, display window and data fetch, interrupts); docs/amiga.md.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "amiga.h"

#define PAL_HZ  7093790
#define NTSC_HZ 7159090

/* ---------------------------------------------------------------- memory */

static int ovl(amiga_t *a) { return ((a->cia_a.pra & a->cia_a.ddra) | (a->cia_a.pa_in & ~a->cia_a.ddra)) & 1; }
static uint16_t chip_rd(amiga_t *a, uint32_t p) { p &= a->chip_mask & ~1u; return a->chip[p] << 8 | a->chip[p + 1]; }
static void chip_wr(amiga_t *a, uint32_t p, uint16_t v) { p &= a->chip_mask & ~1u; a->chip[p] = v >> 8; a->chip[p + 1] = v; }
static uint16_t rom_rd(amiga_t *a, uint32_t addr) { uint32_t p = addr & (a->rom_size - 1) & ~1u; return a->rom[p] << 8 | a->rom[p + 1]; }

enum { DEV_CHIP, DEV_SLOW, DEV_CUSTOM, DEV_CIA, DEV_ROM, DEV_EXT, DEV_NONE, DEV_IDE, DEV_FAST, DEV_ACFG };

static int device(amiga_t *a, uint32_t addr, int write)
{
    addr &= 0xffffff;
    if (addr < 0x200000) return (!write && ovl(a)) ? DEV_ROM : DEV_CHIP;
    if (a->fast && a->fast_cfg == 1 && addr - a->fast_base < (uint32_t)a->cfg.fast_kb * 1024) return DEV_FAST;
    if (a->fast && a->fast_cfg == 0 && (addr & 0xff0000) == 0xe80000) return DEV_ACFG;
    if ((addr & 0xff0000) == 0xbf0000) return DEV_CIA;
    if (addr >= 0xc00000 && addr < 0xd80000) return a->slow && (addr - 0xc00000) < (uint32_t)a->cfg.slow_kb * 1024 ? DEV_SLOW : DEV_NONE;
    if ((addr & 0xff0000) == 0xdf0000) return DEV_CUSTOM;
    if (a->cfg.ide && ((addr >= 0xda0000 && addr < 0xdc0000) || (addr & 0xff0000) == 0xde0000)) return DEV_IDE;
    if (addr >= 0xf80000) return write ? DEV_NONE : DEV_ROM;
    if (addr >= 0xe00000 && addr < 0xe80000 && a->has_ext) return write ? DEV_NONE : DEV_EXT;
    return DEV_NONE;
}

/* ---------------------------------------------------------------- the picture */

static int dma_on(amiga_t *a, uint16_t bit);
static uint32_t rgb12(uint16_t c) { return (c >> 8 & 15) * 0x110000 + (c >> 4 & 15) * 0x1100 + (c & 15) * 0x11; }

/* Denise: the four hires pixels of this CCK */
static void denise(amiga_t *a)
{
    if (a->vpos >= AM_H) return;
    int hires = a->bplcon0 >> 15 & 1, planes = a->bplcon0 >> 12 & 7, pw = hires ? 1 : 2;
    int hstart = (a->diwstrt & 0xff) * 2, hstop = ((a->diwstop & 0xff) | 0x100) * 2;
    uint32_t *line = &a->fb[a->vpos * AM_W];
    for (int i = 0; i < 4; i++) {
        int x = a->hpos * 4 + i;
        if (x >= AM_W) break;
        int idx = 0;
        if (a->vdiw && x >= hstart && x < hstop && a->shift_start >= 0) {
            int rel = x - a->shift_start;
            rel = rel >= 0 ? rel / pw : -((-rel + pw - 1) / pw);
            for (int p = 0; p < planes && p < 6; p++) {
                int d = (p & 1) ? (a->bplcon1 >> 4 & 15) : (a->bplcon1 & 15);    /* odd planes PF1, even PF2 (lores pixels) */
                if (hires) d *= 2;
                int k = rel - d;
                uint32_t w = (uint32_t)a->shift[p];
                int bit;
                if (k >= 0 && k < 16) bit = w >> (15 - k) & 1;
                else if (k < 0 && k >= -16) bit = a->bpldat_old[p] >> (-1 - k) & 1;
                else bit = 0;
                idx |= bit << p;
            }
        }
        /* the sprites: the first pair with a pixel here, if it is in front of the playfield (or the
           playfield shows colour 0); only inside the display window (OCS) */
        int sc = 0, spair = 4;
        if (a->vdiw && x >= hstart && x < hstop) {
            int hx = x >> 1;
            for (int p = 0; p < 4 && !sc; p++) {
                int bits[2] = { 0, 0 };
                for (int k = 0; k < 2; k++) {
                    int n = 2 * p + k;
                    if (!a->spr[n].armed) continue;
                    int hs = (a->spr[n].pos & 0xff) << 1 | (a->spr[n].ctl & 1), rel = hx - hs;
                    if (rel >= 0 && rel < 16) bits[k] = (a->spr[n].datb >> (15 - rel) & 1) << 1 | (a->spr[n].data >> (15 - rel) & 1);
                }
                if (a->spr[2 * p + 1].ctl & 0x80) { if (bits[0] | bits[1]) sc = 16 + (bits[1] << 2 | bits[0]); }
                else if (bits[0]) sc = 16 + 4 * p + bits[0];
                else if (bits[1]) sc = 16 + 4 * p + bits[1];
                if (sc) spair = p;
            }
        }
        if (sc && (spair < (a->bplcon2 & 7) || idx == 0)) { line[x] = rgb12(a->color[sc]); continue; }
        uint32_t c;
        if (planes == 6 && !(a->bplcon0 & 0x0800) && !hires) c = idx & 32 ? (rgb12(a->color[idx & 31]) >> 1) & 0x7f7f7f : rgb12(a->color[idx & 31]);
        else c = rgb12(a->color[idx & 31]);
        line[x] = c;
    }
}

/* BPL1DAT written (by DMA or the CPU): the planes' words go into the shift registers */
static void load_shifters(amiga_t *a)
{
    for (int p = 0; p < 6; p++) { a->bpldat_old[p] = a->shift[p]; a->shift[p] = a->bpldat[p]; }
    a->shift_start = a->hpos * 4 + 6;
}


/* ---------------------------------------------------------------- the blitter */

/* The blitter (HRM, "Blitter Hardware"): area mode with its four channels,
   the shifts, the first- and last-word masks, the modulos, descending mode,
   the fills; line mode. A blit runs a word at a time on free slots (after
   the copper's, before the 68000's): each word takes a slot for each
   channel it uses, two at least. The real machine's slot pattern per channel
   combination, and its pipeline (D written a word late), are not modelled
   yet: the results are, the timing only roughly. */

static uint16_t minterm(int lf, uint16_t a, uint16_t b, uint16_t c)
{
    uint16_t d = 0;
    if (lf & 0x01) d |= ~a & ~b & ~c;
    if (lf & 0x02) d |= ~a & ~b &  c;
    if (lf & 0x04) d |= ~a &  b & ~c;
    if (lf & 0x08) d |= ~a &  b &  c;
    if (lf & 0x10) d |=  a & ~b & ~c;
    if (lf & 0x20) d |=  a & ~b &  c;
    if (lf & 0x40) d |=  a &  b & ~c;
    if (lf & 0x80) d |=  a &  b &  c;
    return d;
}

/* A word of an area blit is a short sequence of slots, one chip-bus access each, as the
   blitter's channels take them: A's read, B's, C's (those in use), then the slot that makes the
   word and writes D (if in use; else it is idle); at least two. A line's pixel: C's read, the
   slot that writes D, two idle. */
enum { BS_IDLE, BS_A, BS_B, BS_C, BS_D };

static void blt_plan(amiga_t *a)
{
    int n = 0;
    if (a->bltcon1 & 1) { a->blt_seq[n++] = BS_C; a->blt_seq[n++] = BS_D; a->blt_seq[n++] = BS_IDLE; a->blt_seq[n++] = BS_IDLE; }
    else {
        if (a->bltcon0 & 0x0800) a->blt_seq[n++] = BS_A;
        if (a->bltcon0 & 0x0400) a->blt_seq[n++] = BS_B;
        if (a->bltcon0 & 0x0200) a->blt_seq[n++] = BS_C;
        if (n == 0) a->blt_seq[n++] = BS_IDLE;
        a->blt_seq[n++] = BS_D;
    }
    a->blt_nseq = n; a->blt_step = 0;
}

static void blit_start(amiga_t *a, int w, int h)
{
    a->blt_w = w; a->blt_h = h;
    a->blt_x = a->blt_y = 0;
    a->blt_busy = 1; a->blt_zero = 1;
    a->blt_aold = a->blt_bold = 0;
    a->blt_fill = a->bltcon1 >> 2 & 1;
    a->blt_line_first = 1; a->blt_line_sing_done = 0;
    blt_plan(a);
    a->blits++;
}

static void blit_done(amiga_t *a)
{
    a->blt_busy = 0;
    a->intreq |= 0x0040;                                        /* BLIT */
}

/* an area blit's word, made in its last slot (the channels' reads came before) */
static void blit_area_word(amiga_t *a)
{
    int desc = a->bltcon1 >> 1 & 1, ash = a->bltcon0 >> 12, bsh = a->bltcon1 >> 12;
    int inc = desc ? -2 : 2;
    uint16_t av = a->bltdat[0], bv = a->bltdat[1], cv = a->bltdat[2];
    uint16_t am = av;
    if (a->blt_x == 0) am &= a->bltafwm;
    if (a->blt_x == a->blt_w - 1) am &= a->bltalwm;
    uint16_t as, bs;
    if (!desc) {
        as = ash ? (uint16_t)(((uint32_t)a->blt_aold << 16 | am) >> ash) : am;
        bs = bsh ? (uint16_t)(((uint32_t)a->blt_bold << 16 | bv) >> bsh) : bv;
    } else {
        as = ash ? (uint16_t)((am << ash) | (a->blt_aold >> (16 - ash))) : am;
        bs = bsh ? (uint16_t)((bv << bsh) | (a->blt_bold >> (16 - bsh))) : bv;
    }
    a->blt_aold = am; a->blt_bold = bv;
    uint16_t d = minterm(a->bltcon0 & 0xff, as, bs, cv);
    if (desc && (a->bltcon1 & 0x18)) {                          /* fill, right to left */
        uint16_t o = 0;
        for (int i = 0; i < 16; i++) {
            int bit = d >> i & 1;
            if (bit) a->blt_fill ^= 1;
            int out = (a->bltcon1 & 0x08) ? (a->blt_fill | bit) : a->blt_fill;
            o |= out << i;
        }
        d = o;
    }
    if (d) a->blt_zero = 0;
    a->bltdat[3] = d;
    if (a->bltcon0 & 0x0100) { if (!(a->cfg.ecs && (a->bltcon1 & 0x80))) chip_wr(a, a->bltpt[3], d); a->bltpt[3] += inc; }
    if (++a->blt_x >= a->blt_w) {
        a->blt_x = 0;
        int m = desc ? -1 : 1;
        if (a->bltcon0 & 0x0800) a->bltpt[0] += m * a->bltmod[0];
        if (a->bltcon0 & 0x0400) a->bltpt[1] += m * a->bltmod[1];
        if (a->bltcon0 & 0x0200) a->bltpt[2] += m * a->bltmod[2];
        if (a->bltcon0 & 0x0100) a->bltpt[3] += m * a->bltmod[3];
        a->blt_fill = a->bltcon1 >> 2 & 1;
        if (++a->blt_y >= a->blt_h) blit_done(a);
    }
}

/* a line's pixel, made in its D slot (C was read in the slot before): A is the dot, B the
   texture, C and D the destination (C's pointer); A's pointer the error term; the octant from
   SUD, SUL, AUL */
static void blit_line_pixel(amiga_t *a)
{
    int ash = a->bltcon0 >> 12, bsh = a->bltcon1 >> 12;
    int sud = a->bltcon1 >> 4 & 1, sul = a->bltcon1 >> 3 & 1, aul = a->bltcon1 >> 2 & 1, sing = a->bltcon1 >> 1 & 1;
    uint16_t dot = (uint16_t)(a->bltdat[0] >> ash);
    uint16_t tex = (a->bltdat[1] >> (15 - bsh)) & 1 ? 0xffff : 0;
    uint16_t cv = a->bltdat[2];
    int plot = !(sing && a->blt_line_sing_done);
    uint16_t d = minterm(a->bltcon0 & 0xff, dot, tex, cv);
    if (d) a->blt_zero = 0;
    if (plot) chip_wr(a, a->bltpt[2], d);
    if (sing) a->blt_line_sing_done = 1;
    int32_t err = (int32_t)(int16_t)a->bltpt[0];
    int minor = err >= 0;
    err += minor ? a->bltmod[0] : a->bltmod[1];
    a->bltpt[0] = (a->bltpt[0] & 0xffff0000) | (uint16_t)err;
    int up = 0, down = 0, left = 0, right = 0;
    if (sud) { if (aul) up = 1; else down = 1; if (minor) { if (sul) left = 1; else right = 1; } }
    else     { if (aul) left = 1; else right = 1; if (minor) { if (sul) up = 1; else down = 1; } }
    if (up)   { a->bltpt[2] -= a->bltmod[2]; a->blt_line_sing_done = 0; }
    if (down) { a->bltpt[2] += a->bltmod[2]; a->blt_line_sing_done = 0; }
    if (right) { if (++ash == 16) { ash = 0; a->bltpt[2] += 2; } }
    if (left)  { if (--ash < 0) { ash = 15; a->bltpt[2] -= 2; } }
    a->bltcon0 = (a->bltcon0 & 0x0fff) | ash << 12;
    bsh = (bsh - 1) & 15;
    a->bltcon1 = (a->bltcon1 & 0x0fff) | bsh << 12;
    a->bltpt[3] = a->bltpt[2];
    if (++a->blt_y >= a->blt_h) blit_done(a);
}

/* a free slot for the blitter: 1 if it took it (one access at most) */
static int blitter_slot(amiga_t *a)
{
    if (!a->blt_busy || !dma_on(a, 0x0040)) return 0;
    int desc = a->bltcon1 >> 1 & 1, inc = desc ? -2 : 2, line = a->bltcon1 & 1;
    switch (a->blt_seq[a->blt_step]) {
    case BS_A: a->bltdat[0] = chip_rd(a, a->bltpt[0]); a->bltpt[0] += inc; break;
    case BS_B: a->bltdat[1] = chip_rd(a, a->bltpt[1]); a->bltpt[1] += inc; break;
    case BS_C: a->bltdat[2] = chip_rd(a, a->bltpt[2]); if (!line) a->bltpt[2] += inc; break;
    case BS_D: if (line) blit_line_pixel(a); else blit_area_word(a); break;
    default: break;
    }
    if (++a->blt_step >= a->blt_nseq) a->blt_step = 0;
    a->slots_blt++;
    return 1;
}

/* ---------------------------------------------------------------- custom registers */

static int level_of(uint16_t bits)
{
    if (bits & 0x2000) return 6;
    if (bits & 0x1800) return 5;
    if (bits & 0x0780) return 4;
    if (bits & 0x0070) return 3;
    if (bits & 0x0008) return 2;
    if (bits & 0x0007) return 1;
    return 0;
}

static void update_ipl(amiga_t *a)
{
    if (a->cia_a.irq) a->intreq |= 0x0008;
    if (a->cia_b.irq) a->intreq |= 0x2000;
    if (a->cfg.ide && ide_int2(a)) a->intreq |= 0x0008;             /* Gayle's line: PORTS */
    a->ipl_now = (a->intena & 0x4000) ? level_of(a->intena & a->intreq & 0x3fff) : 0;
}

static void setclr(uint16_t *r, uint16_t v, uint16_t mask)
{
    if (v & 0x8000) *r |= v & mask; else *r &= ~(v & mask);
}

static uint16_t custom_read(amiga_t *a, int reg)
{
    reg &= 0x1fe;
    switch (reg) {
    case 0x002: return a->dmacon | (a->blt_busy ? 0x4000 : 0) | (a->blt_zero ? 0x2000 : 0);
    case 0x004: return (a->lof ? 0x8000 : 0) | ((a->cfg.ecs ? 0x20 : 0x00) | (a->cfg.ntsc ? 0x10 : 0)) << 8 | (a->vpos >> 8 & 1);
    case 0x006: return (a->vpos & 0xff) << 8 | (a->hpos & 0xff);
    case 0x00a:
        if (getenv("AMIGA_JOYLOG")) fprintf(stderr, "joy0dat read %02x%02x at frame %llu line %d pc %06x\n", a->mouse_y & 0xff, a->mouse_x & 0xff, (unsigned long long)a->frames, a->vpos, a->cpu.au - 4);
        return (a->mouse_y & 0xff) << 8 | (a->mouse_x & 0xff);
    case 0x00c: return 0;
    case 0x010: return a->adkcon;
    case 0x016: return (a->mouse_buttons & 2) ? 0xfb00 : 0xff00;   /* POTGOR: the right button (DATLY) */
    case 0x018: return 0x3000;                                      /* SERDATR: transmit buffer and shifter empty */
    case 0x01a: return 0x8000 | (a->dsk_on ? 0x4000 : 0) | (a->dsk_write ? 0x2000 : 0) | (a->dskbyt == a->dsksync ? 0x1000 : 0) | (a->dskbyt & 0xff);
    case 0x01c: return a->intena;
    case 0x01e: return a->intreq;
    case 0x07c: return a->cfg.ecs ? 0xfffc : 0xffff;                /* DENISEID (ECS only answers) */
    default: return 0xffff;
    }
}

static void custom_write(amiga_t *a, int reg, uint16_t v)
{
    reg &= 0x1fe;
    a->custom[reg >> 1] = v;
    switch (reg) {
    case 0x020: a->dskpt = (a->dskpt & 0xffff) | (uint32_t)(v & 0x1f) << 16; break;
    case 0x022: a->dskpt = (a->dskpt & 0xffff0000) | (v & 0xfffe); break;
    case 0x024:
        if ((v & 0x8000) && (a->dsklen_prev & 0x8000)) {
            a->dsk_on = 1; a->dsk_left = a->dsk_len = v & 0x3fff; a->dsk_write = v >> 14 & 1;
            a->dsk_fh = a->dsk_fn = 0; a->dsk_taken = a->dsk_fetched = 0;
            a->dsk_wsync = !a->dsk_write && (a->adkcon & 0x0400);
        } else if (!(v & 0x8000)) a->dsk_on = 0;
        a->dsklen_prev = v;
        break;
    case 0x036: a->mouse_x = v & 0xff; a->mouse_y = v >> 8; break;   /* JOYTEST */
    case 0x030: if (a->serial_out) a->serial_out(a, v & 0xff); break; /* SERDAT: a bench may take the byte */
    case 0x07e: a->dsksync = v; break;
    case 0x02a: a->lof = v >> 15 & 1; break;
    case 0x040: a->bltcon0 = v; break;
    case 0x042: a->bltcon1 = v; break;
    case 0x044: a->bltafwm = v; break;
    case 0x046: a->bltalwm = v; break;
    case 0x058: blit_start(a, (v & 0x3f) ? (v & 0x3f) : 64, (v >> 6) ? (v >> 6) : 1024); break;
    case 0x05a: if (a->cfg.ecs) a->bltcon0 = (a->bltcon0 & 0xff00) | (v & 0xff); break;
    case 0x05c: if (a->cfg.ecs) a->custom[0x05c >> 1] = v & 0x7fff; break;
    case 0x05e: if (a->cfg.ecs) blit_start(a, (v & 0x7ff) ? (v & 0x7ff) : 2048, (a->custom[0x05c >> 1] & 0x7fff) ? (a->custom[0x05c >> 1] & 0x7fff) : 32768); break;
    case 0x060: a->bltmod[2] = (int16_t)(v & 0xfffe); break;
    case 0x062: a->bltmod[1] = (int16_t)(v & 0xfffe); break;
    case 0x064: a->bltmod[0] = (int16_t)(v & 0xfffe); break;
    case 0x066: a->bltmod[3] = (int16_t)(v & 0xfffe); break;
    case 0x070: a->bltdat[2] = v; break;
    case 0x072: a->bltdat[1] = v; break;
    case 0x074: a->bltdat[0] = v; break;
    case 0x02e: a->copcon = v; break;
    case 0x080: a->cop1lc = (a->cop1lc & 0xffff) | (uint32_t)v << 16; break;
    case 0x082: a->cop1lc = (a->cop1lc & 0xffff0000) | (v & 0xfffe); break;
    case 0x084: a->cop2lc = (a->cop2lc & 0xffff) | (uint32_t)v << 16; break;
    case 0x086: a->cop2lc = (a->cop2lc & 0xffff0000) | (v & 0xfffe); break;
    case 0x088: a->cop_pc = a->cop1lc; a->cop_state = 0; break;
    case 0x08a: a->cop_pc = a->cop2lc; a->cop_state = 0; break;
    case 0x08e: a->diwstrt = v; break;
    case 0x090: a->diwstop = v; break;
    case 0x092: a->ddfstrt = v & 0xfc; break;
    case 0x094: a->ddfstop = v & 0xfc; break;
    case 0x096: setclr(&a->dmacon, v, 0x07ff); break;
    case 0x09a: setclr(&a->intena, v, 0x7fff); break;
    case 0x09c: setclr(&a->intreq, v, 0x7fff); break;
    case 0x09e: setclr(&a->adkcon, v, 0x7fff); break;
    case 0x100: a->bplcon0 = v; break;
    case 0x102: a->bplcon1 = v; break;
    case 0x104: a->bplcon2 = v; break;
    case 0x106: if (a->cfg.ecs) a->bplcon3 = v; break;
    case 0x108: a->bpl1mod = (int16_t)(v & 0xfffe); break;
    case 0x10a: a->bpl2mod = (int16_t)(v & 0xfffe); break;
    default:
        if (reg >= 0x048 && reg < 0x058) {                          /* BLTxPT: C, B, A, D */
            static const int ch[4] = { 2, 1, 0, 3 };
            int c = ch[(reg - 0x048) >> 2];
            if (reg & 2) a->bltpt[c] = (a->bltpt[c] & 0xffff0000) | (v & 0xfffe);
            else a->bltpt[c] = (a->bltpt[c] & 0xffff) | (uint32_t)(v & 0x1f) << 16;
        } else if (reg >= 0x0a0 && reg < 0x0e0) {                   /* AUDxLCH, LCL, LEN, PER, VOL, DAT */
            int n = (reg - 0x0a0) >> 4;
            switch ((reg >> 1) & 7) {
            case 0: a->aud[n].lc = (a->aud[n].lc & 0xffff) | (uint32_t)(v & 0x1f) << 16; break;
            case 1: a->aud[n].lc = (a->aud[n].lc & 0xffff0000) | (v & 0xfffe); break;
            case 2: a->aud[n].len = v; break;
            case 3: a->aud[n].per = v; break;
            case 4: a->aud[n].vol = v & 0x7f; break;
            case 5: a->aud[n].dat = v; a->aud[n].datw = 1; break;
            default: break;
            }
        } else if (reg >= 0x120 && reg < 0x140) {                   /* SPRxPT */
            int n = (reg - 0x120) >> 2;
            if (reg & 2) a->spr[n].pt = (a->spr[n].pt & 0xffff0000) | (v & 0xfffe);
            else a->spr[n].pt = (a->spr[n].pt & 0xffff) | (uint32_t)(v & 0x1f) << 16;
        } else if (reg >= 0x140 && reg < 0x180) {                   /* SPRxPOS, CTL, DATA, DATB */
            int n = (reg - 0x140) >> 3;
            switch ((reg >> 1) & 3) {
            case 0: a->spr[n].pos = v; break;
            case 1: a->spr[n].ctl = v; a->spr[n].armed = 0; break;
            case 2: a->spr[n].data = v; a->spr[n].armed = 1; break;
            default: a->spr[n].datb = v; break;
            }
        } else if (reg >= 0x0e0 && reg < 0x0f8) {
            int p = (reg - 0x0e0) >> 2;
            if (reg & 2) a->bplpt[p] = (a->bplpt[p] & 0xffff0000) | (v & 0xfffe);
            else a->bplpt[p] = (a->bplpt[p] & 0xffff) | (uint32_t)(v & 0x1f) << 16;
        } else if (reg >= 0x110 && reg < 0x11c) {
            a->bpldat[(reg - 0x110) >> 1] = v;
            if (reg == 0x110) load_shifters(a);
        } else if (reg >= 0x180 && reg < 0x1c0) a->color[(reg - 0x180) >> 1] = v & 0x0fff;
        break;
    }
    update_ipl(a);
}

/* ---------------------------------------------------------------- Agnus: the slots */

static int dma_on(amiga_t *a, uint16_t bit) { return (a->dmacon & 0x0200) && (a->dmacon & bit); }

/* lores: the plane fetched in each CCK of a block of eight (-1: none); hires: of four */
static const int8_t lores_order[8] = { -1, 3, 5, 1, -1, 2, 4, 0 };
static const int8_t hires_order[4] = { 3, 1, 2, 0 };

static int fixed_slot(int h)
{
    if (h == 0xe2 || h == 0x01 || h == 0x03 || h == 0x05) return 1;    /* refresh */
    if (h >= 0x07 && h <= 0x33 && (h & 1)) return 1;                    /* disk, audio, sprites */
    return 0;
}

/* the bitplane fetch of this CCK: 1 if it took the slot */
static int bitplanes(amiga_t *a)
{
    int planes = a->bplcon0 >> 12 & 7, hires = a->bplcon0 >> 15 & 1;
    if (!a->fetch_on) {
        if (a->hpos == a->ddfstrt && a->vdiw && planes && dma_on(a, 0x0100)) { a->fetch_on = 1; a->fetch_last = 0; }
        else return 0;
    }
    /* the fetch runs in windows of eight CCKs, lores or hires (a hires window fetches each plane twice):
       the last is the window that starts at or after DDFSTOP */
    int blk = 8, off = (a->hpos - a->ddfstrt) % blk;
    int p = hires ? hires_order[off & 3] : lores_order[off];
    int took = 0;
    if (p >= 0 && p < planes) {
        a->bpldat[p] = chip_rd(a, a->bplpt[p]);
        a->bplpt[p] += 2;
        if (p == 0) load_shifters(a);
        took = 1;
    }
    if (off == 0 && a->hpos >= a->ddfstop) a->fetch_last = 1;              /* this block is the last */
    if (off == blk - 1 && a->fetch_last) {
        a->fetch_on = 0;
        for (int q = 0; q < planes; q++) a->bplpt[q] += (q & 1) ? a->bpl2mod : a->bpl1mod;
    }
    return took;
}

/* the copper's use of a free even slot: 1 if it took it */
static int copper_slot(amiga_t *a)
{
    if (!dma_on(a, 0x0080)) return 0;
    switch (a->cop_state) {
    case 0: a->cop_ir1 = chip_rd(a, a->cop_pc); a->cop_pc += 2; a->cop_state = 1; return 1;
    case 1:
        a->cop_ir2 = chip_rd(a, a->cop_pc); a->cop_pc += 2;
        if (!(a->cop_ir1 & 1)) {                                    /* MOVE */
            int reg = a->cop_ir1 & 0x1fe;
            if (reg < 0x40 || (reg < 0x80 && !(a->copcon & 2))) { a->cop_state = 3; return 1; }
            if (a->cop_skip) a->cop_skip = 0;
            else { custom_write(a, reg, a->cop_ir2); a->copper_moves++; }
            a->cop_state = 0;
        } else if (!(a->cop_ir2 & 1)) a->cop_state = 2;             /* WAIT */
        else {                                                      /* SKIP */
            int vm = (a->cop_ir2 >> 8 & 0x7f) | 0x80, hm = a->cop_ir2 & 0xfe;
            int vb = a->vpos & 0xff & vm, vw = (a->cop_ir1 >> 8) & vm, hb = (a->hpos << 1) & 0xfe & hm, hw = a->cop_ir1 & 0xfe & hm;
            a->cop_skip = vb > vw || (vb == vw && hb >= hw);
            a->cop_state = 0;
        }
        return 1;
    case 4: a->cop_state = 0; return 1;                             /* the wake-up slot */
    default: return 0;
    }
}

/* the copper's WAIT compares every CCK */
static void copper_wait(amiga_t *a)
{
    if (a->cop_state != 2) return;
    int vm = (a->cop_ir2 >> 8 & 0x7f) | 0x80, hm = a->cop_ir2 & 0xfe;
    int vb = a->vpos & 0xff & vm, vw = (a->cop_ir1 >> 8) & vm, hb = (a->hpos << 1) & 0xfe & hm, hw = a->cop_ir1 & 0xfe & hm;
    if (vb > vw || (vb == vw && hb >= hw)) a->cop_state = 4;
}

/* a sprite's DMA, a word in each of its two slots: its POS and CTL words, then from VSTART a
   line's DATA and DATB, until VSTOP, where the next POS and CTL come (both zero: no more this frame) */
static void sprite_dma(amiga_t *a, int n, int second)
{
    if (!dma_on(a, 0x0020) || a->vpos < 25 || a->vpos >= a->frame_lines - 1) return;
    typeof(a->spr[0]) *sp = &a->spr[n];
    int vstart = (sp->pos >> 8) | (sp->ctl & 4) << 6, vstop = (sp->ctl >> 8) | (sp->ctl & 2) << 7;
    if (!second) {
        if (sp->state == 2 && a->vpos == vstop) sp->state = 0;
        if (sp->state == 1 && a->vpos == vstart) sp->state = 2;
        if (sp->state == 0) { sp->pos = chip_rd(a, sp->pt); sp->pt += 2; sp->state = 4; }      /* CTL next */
        else if (sp->state == 2) { sp->data = chip_rd(a, sp->pt); sp->pt += 2; sp->state = 5; } /* DATB next */
        return;
    }
    if (sp->state == 4) {
        sp->ctl = chip_rd(a, sp->pt); sp->pt += 2; sp->armed = 0;
        sp->state = (sp->pos | sp->ctl) ? 1 : 3;
        vstart = (sp->pos >> 8) | (sp->ctl & 4) << 6;
        if (sp->state == 1 && a->vpos == vstart) sp->state = 2;
    } else if (sp->state == 5) { sp->datb = chip_rd(a, sp->pt); sp->pt += 2; sp->armed = 1; sp->state = 2; }
}

/* the disk's DMA in its slots: a word between memory and the FIFO */
static void disk_slot(amiga_t *a)
{
    if (!a->dsk_on || !dma_on(a, 0x0010)) return;
    if (a->dsk_write) {
        if (a->dsk_fetched < a->dsk_len && a->dsk_fn < 8) {
            a->dsk_fifo[(a->dsk_fh + a->dsk_fn) & 7] = chip_rd(a, a->dskpt); a->dsk_fn++;
            a->dskpt += 2; a->dsk_fetched++;
        }
    } else if (a->dsk_fn) {
        chip_wr(a, a->dskpt, a->dsk_fifo[a->dsk_fh]); a->dsk_fh = (a->dsk_fh + 1) & 7; a->dsk_fn--;
        a->dskpt += 2; a->disk_words++;
        if (--a->dsk_left <= 0) { a->dsk_on = 0; a->intreq |= 0x0002; }   /* DSKBLK */
    }
}

/* the next word passes the drive's head: the index, the sync; a word into the FIFO (reading) or
   out of it onto the disk (writing) */
static void disk_word(amiga_t *a)
{
    a->dsk_next += DISK_WORD_CLOCKS;
    if (++a->dsk_pos >= DISK_TRACK_WORDS) {
        a->dsk_pos = 0;
        if (a->df0.present && a->df0.motor) cia_flag(&a->cia_b);
    }
    int dma = a->dsk_on && dma_on(a, 0x0010);
    if (dma && a->dsk_write) {
        if (a->dsk_fn) {
            disk_write_word(&a->df0, a->dsk_pos, a->dsk_fifo[a->dsk_fh]); a->dsk_fh = (a->dsk_fh + 1) & 7; a->dsk_fn--;
            a->disk_words++;
            if (--a->dsk_left <= 0) { a->dsk_on = 0; a->intreq |= 0x0002; }
        }
        return;
    }
    uint16_t w = disk_read_word(&a->df0, a->dsk_pos);
    a->dskbyt = w;
    if (w == a->dsksync) {
        a->intreq |= 0x1000;                                        /* DSKSYN */
        if (a->dsk_wsync) { a->dsk_wsync = 0; return; }             /* the DMA starts after it */
    }
    if (dma && !a->dsk_wsync && a->dsk_taken < a->dsk_len && a->dsk_fn < 8) {
        a->dsk_fifo[(a->dsk_fh + a->dsk_fn) & 7] = w; a->dsk_fn++; a->dsk_taken++;
    }
}

/* Paula's audio, a channel a CCK: the word its slot brought (if it asked for one: fetched by Agnus at
   the channel's pointer), then its state machine, which plays the high byte of the word it holds, then
   the low, each for PER colour clocks, and asks for the next word as it takes the waiting one.
   States (the HRM's): 0 idle; 1 DMA started, its first word awaited; 5 the second awaited (the first
   is then the one played); 2 the high byte played; 3 the low. The pointer and the length restart from
   AUDxLC and AUDxLEN with the word that was the last of the waveform, and the channel's interrupt
   asks for the next waveform's registers then (and as DMA starts); without DMA a word written to
   AUDxDAT is played, and the interrupt asks for the next. Not yet: ADKCON's attach modes. */
static void audio(amiga_t *a, int n, int slot)
{
    aud_t *c = &a->aud[n];
    int en = dma_on(a, 1 << n), arr = 0;
    uint16_t old = c->dat;
    if (slot && en && c->dmareq) {
        c->dat = chip_rd(a, c->pt); c->pt += 2; c->dmareq = 0; arr = 1;
        if (c->lenctr == 1) { c->lenctr = c->len; c->pt = c->lc; a->intreq |= 0x0080 << n; }
        else c->lenctr--;
    }
    switch (c->state) {
    case 0:
        if (en) { c->lenctr = c->len; c->pt = c->lc; c->dmareq = 1; c->state = 1; }
        else if (c->datw) { c->datw = 0; c->buf = c->dat; c->perctr = c->per; c->state = 2; a->intreq |= 0x0080 << n; }
        break;
    case 1:
        if (!en) { c->state = 0; c->dmareq = 0; }
        else if (arr) { c->dmareq = 1; c->state = 5; a->intreq |= 0x0080 << n; }
        break;
    case 5:
        if (!en) { c->state = 0; c->dmareq = 0; }
        else if (arr) { c->buf = old; c->perctr = c->per; c->state = 2; }
        break;
    case 2:
        if (c->perctr == 1) { c->perctr = c->per; c->state = 3; } else c->perctr--;
        break;
    case 3:
        if (c->perctr != 1) { c->perctr--; break; }
        c->perctr = c->per;
        if (en) { c->buf = c->dat; c->dmareq = 1; c->state = 2; }
        else if (c->datw) { c->datw = 0; c->buf = c->dat; c->state = 2; a->intreq |= 0x0080 << n; }
        else c->state = 0;
        break;
    }
    int vol = c->vol & 0x40 ? 64 : c->vol & 0x3f;
    a->aud_out[n] = c->state == 2 ? (int8_t)(c->buf >> 8) * vol : c->state == 3 ? (int8_t)c->buf * vol : 0;
}

/* the drive's lines and the left button on CIA A's port A */
static void port_lines(amiga_t *a)
{
    uint8_t prb = (a->cia_b.prb & a->cia_b.ddrb) | (a->cia_b.pb_in & ~a->cia_b.ddrb);
    disk_control(&a->df0, prb);
    a->cia_a.pa_in = (a->cia_a.pa_in & 0x83 & ~0x40) | disk_status(&a->df0) | ((a->mouse_buttons & 1) ? 0 : 0x40);
}

/* one CCK: the slot's owner, the picture, the beam */
static void cck(amiga_t *a)
{
    int vstart = a->diwstrt >> 8, vstop = (a->diwstop >> 8) | ((a->diwstop & 0x8000) ? 0 : 0x100);
    a->vdiw = a->vpos >= vstart && a->vpos < vstop;
    while (a->t >= a->dsk_next) disk_word(a);
    if (!a->kb_wait && !(a->cia_a.cra & 0x40) && a->kb_head != a->kb_tail && a->t >= a->kb_next) {
        if (getenv("AMIGA_KBDBG")) fprintf(stderr, "kb: send %02x at frame %llu line %d\n", a->kb_q[a->kb_head], (unsigned long long)a->frames, a->vpos);
        cia_serial_in(&a->cia_a, a->kb_q[a->kb_head]); a->kb_head = (a->kb_head + 1) & 63;
        a->kb_wait = 1; a->kb_next = a->t + a->hz / 7;     /* no handshake in 143 ms: the keyboard goes on */
    }
    if (a->kb_wait && a->t >= a->kb_next) a->kb_wait = 0;
    /* one chip-bus access a CCK: the bitplanes' first (they take a sprite's slot in a wide fetch),
       then the slot's own channel (disk, sprites, audio; refresh holds its own) */
    int taken = bitplanes(a);
    if (taken) a->slots_bpl++;
    else if (fixed_slot(a->hpos)) {
        taken = 1;
        if (a->hpos >= 0x15 && a->hpos <= 0x33) sprite_dma(a, (a->hpos - 0x15) >> 2, (a->hpos - 0x15) >> 1 & 1);
        else if (a->hpos == 0x07 || a->hpos == 0x09 || a->hpos == 0x0b) disk_slot(a);
    }
    for (int n = 0; n < 4; n++) audio(a, n, a->hpos == 0x0d + 2 * n);
    if (a->cfg.ide) ide_cck(a);
    copper_wait(a);
    if (!taken && !(a->hpos & 1)) {
        if (copper_slot(a)) { taken = 1; a->slots_cop++; }
        else if (a->cpu_wants && (!a->blt_busy || !dma_on(a, 0x0040) || (!(a->dmacon & 0x0400) && a->blt_run >= 3))) {
            a->cpu_wants = 0; a->cpu_got = 1; a->slots_cpu++; a->blt_run = 0; taken = 1;
        } else if (blitter_slot(a)) { taken = 1; if (a->cpu_wants) a->blt_run++; }
    } else if (!taken) {
        if (blitter_slot(a)) { taken = 1; if (a->cpu_wants) a->blt_run++; }
    }
    denise(a);
    /* the beam */
    if (++a->hpos >= a->line_cck) {
        a->hpos = 0;
        cia_tod(&a->cia_b);                                         /* CIA B counts horizontal syncs */
        if (++a->vpos >= a->frame_lines) {
            a->vpos = 0;
            if (a->bplcon0 & 4) a->lof ^= 1; else a->lof = 1;
            a->frame_lines = a->cfg.ntsc ? (a->lof ? 263 : 262) : (a->lof ? 313 : 312);
            a->intreq |= 0x0020;                                    /* VERTB */
            cia_tod(&a->cia_a);                                     /* CIA A counts vertical syncs */
            a->cop_pc = a->cop1lc; a->cop_state = 0; a->cop_skip = 0;
            for (int n = 0; n < 8; n++) a->spr[n].state = 0;
            a->frame_done = 1;
            a->frames++;
        }
        a->fetch_on = 0; a->shift_start = -1;
    }
    if (a->cck_hook) a->cck_hook(a);
}

/* one CPU clock */
static void tick(amiga_t *a)
{
    a->t++;
    if (!(a->t & 1)) cck(a);
    if (++a->ediv >= 10) { a->ediv = 0; cia_eclock(&a->cia_a); cia_eclock(&a->cia_b); }
    update_ipl(a);
}

static void run(amiga_t *a, int n) { while (n-- > 0) tick(a); }

/* ---------------------------------------------------------------- the bus */

/* a cycle through VPA: synchronised to the E clock */
static int e_wait(amiga_t *a) { return 8 + (10 - a->ediv) % 10; }

/* a chip-bus cycle: wait for a free even slot; returns the clocks it took before its data */
static int chip_slot(amiga_t *a)
{
    int k = 0;
    a->cpu_wants = 1; a->cpu_got = 0;
    /* a blit with BLTPRI shuts the 68000 out until it ends: up to 1024 x 64 words of four slots (half a million clocks);
       the bound only stops a machine that would never let it in */
    while (!a->cpu_got) { tick(a); k++; if (k > 8000000) { a->cpu_wants = 0; break; } }
    return k;
}

/* the Fast RAM board's AutoConfig (Zorro II): each byte of its description is two nibbles, at an even word and
   the next, in D15-D12; all but er_Type's read inverted. Type: Zorro II, memory to be added to the free list,
   4 MB; flags: wants the 8 MB space; manufacturer $0D68, product 1 (mach68's own numbers, not registered).
   Writing A23-A20 to $E80048 places it; $E8004C shuts it up. */
static const uint8_t acfg_rom[12] = { 0xe7, 0x01, 0x80, 0x00, 0x0d, 0x68, 0x00, 0x00, 0x00, 0x68, 0x00, 0x00 };
static uint16_t acfg_read(amiga_t *a, uint32_t addr)
{
    (void)a;
    int o = addr & 0xfe, b = o >> 2;
    uint8_t v = b < 12 ? acfg_rom[b] : 0x00;
    uint8_t nib = (o & 2) ? (v & 15) : (v >> 4);
    if (o >= 4 && !(o >= 0x40 && o < 0x44)) nib ^= 15;
    return (uint16_t)(nib << 12 | 0x0fff);
}
static void acfg_write(amiga_t *a, uint32_t addr, uint16_t data)
{
    int o = addr & 0xfe;
    if (o == 0x48) { a->fast_base = (uint32_t)(data >> 12 & 15) << 20; a->fast_cfg = 1; }
    else if (o == 0x4c) a->fast_cfg = 2;
}

static uint16_t bus_rd16(amiga_t *a, int dev, uint32_t addr)
{
    switch (dev) {
    case DEV_CHIP: return chip_rd(a, addr);
    case DEV_SLOW: { uint32_t p = (addr - 0xc00000) & ~1u; return a->slow[p] << 8 | a->slow[p + 1]; }
    case DEV_CUSTOM: return custom_read(a, addr & 0x1fe);
    case DEV_ROM: return rom_rd(a, addr);
    case DEV_EXT: { uint32_t p = addr & 0x7fffe; return a->ext[p] << 8 | a->ext[p + 1]; }
    case DEV_CIA: {
        int reg = addr >> 8 & 15;
        uint8_t hi = (addr & 0x2000) ? 0xff : cia_read(&a->cia_b, reg);      /* CIA B: A13 low, the upper byte */
        uint8_t lo = (addr & 0x1000) ? 0xff : cia_read(&a->cia_a, reg);      /* CIA A: A12 low, the lower byte */
        return hi << 8 | lo;
    }
    default: return 0xffff;
    }
}

static uint16_t b_read(void *ctx, int kind, uint32_t addr, int fc, int uds, int lds)
{
    amiga_t *a = ctx;
    (void)kind; (void)fc;
    a->cpu.ipl = a->ipl_now;
    addr &= 0xfffffe;
    int dev = device(a, addr, 0), w = 0;
    uint16_t v;
    if (dev == DEV_CHIP || dev == DEV_SLOW || dev == DEV_CUSTOM) {
        int k = chip_slot(a);
        v = bus_rd16(a, dev, addr);
        int total = k + 2 > 4 ? k + 2 : 4;
        run(a, total - k);
        w = total - 4;
    } else if (dev == DEV_CIA) {
        w = e_wait(a);
        run(a, w);
        /* only the CIA a half selects is read; the other half floats */
        if (!uds && (addr & 0x1000) == 0) { }
        v = bus_rd16(a, dev, addr);
        run(a, 4);
    } else if (dev == DEV_IDE) {
        w = 2;                                                      /* (Gayle's port: two clocks' wait) */
        run(a, w);
        v = ide_read(a, addr, uds, lds);
        run(a, 4);
    } else if (dev == DEV_FAST) {
        uint32_t p = addr - a->fast_base;
        v = (uint16_t)(a->fast[p] << 8 | a->fast[p + 1]);
        run(a, 4);
    } else if (dev == DEV_ACFG) {
        v = acfg_read(a, addr);
        run(a, 4);
    } else {
        v = bus_rd16(a, dev, addr);
        run(a, 4);
    }
    (void)uds; (void)lds;
    a->cpu.wait += w;
    return v;
}

static void b_write(void *ctx, int kind, uint32_t addr, int fc, int uds, int lds, uint16_t data)
{
    amiga_t *a = ctx;
    (void)kind; (void)fc;
    a->cpu.ipl = a->ipl_now;
    addr &= 0xfffffe;
    int dev = device(a, addr, 1), w = 0;
    if (dev == DEV_CHIP || dev == DEV_SLOW || dev == DEV_CUSTOM) {
        int k = chip_slot(a);
        if (dev == DEV_CHIP) {
            uint32_t p = addr & a->chip_mask;
            static long cwatch = -2;
            if (cwatch == -2) cwatch = getenv("AMIGA_CWATCH") ? strtol(getenv("AMIGA_CWATCH"), 0, 16) : -1;
            if (cwatch >= 0 && (p & ~3u) == ((uint32_t)cwatch & ~3u))
                fprintf(stderr, "cwatch: %06x <- %04x by pc %06x at frame %llu line %d\n", p, data, a->cpu.au - 4, (unsigned long long)a->frames, a->vpos);
            if (uds) a->chip[p] = data >> 8;
            if (lds) a->chip[p + 1] = data;
        } else if (dev == DEV_SLOW) {
            uint32_t p = addr - 0xc00000;
            static long watch = -2;
            if (watch == -2) watch = getenv("AMIGA_WATCH") ? strtol(getenv("AMIGA_WATCH"), 0, 16) : -1;
            if (watch >= 0 && (addr & ~3u) == ((uint32_t)watch & ~3u))
                fprintf(stderr, "watch: %06x <- %04x (uds %d lds %d) by pc %06x at frame %llu\n", addr, data, uds, lds, a->cpu.au - 4, (unsigned long long)a->frames);
            if (uds) a->slow[p] = data >> 8;
            if (lds) a->slow[p + 1] = data;
        } else {
            /* a byte write to a custom register writes the byte on both halves */
            uint16_t v = uds && lds ? data : uds ? (data & 0xff00) | (data >> 8) : (data & 0xff) | (data << 8);
            custom_write(a, addr & 0x1fe, v);
        }
        int total = k + 2 > 4 ? k + 2 : 4;
        run(a, total - k);
        w = total - 4;
    } else if (dev == DEV_CIA) {
        w = e_wait(a);
        run(a, w);
        int reg = addr >> 8 & 15;
        if (!(addr & 0x2000) && uds) cia_write(&a->cia_b, reg, data >> 8);
        if (!(addr & 0x1000) && lds) {
            cia_write(&a->cia_a, reg, data & 0xff);
            /* the handshake: the 68000 turns the serial port round (SPMODE out, KDAT low) and back; the
               keyboard sends its next byte once it is an input again */
            if (reg == 14 && getenv("AMIGA_KBDBG")) fprintf(stderr, "kb: CRA %02x at frame %llu line %d\n", data & 0xff, (unsigned long long)a->frames, a->vpos);
            if (reg == 14 && (data & 0x40)) a->kb_hs = 1;
            if (reg == 14 && !(data & 0x40) && a->kb_hs) { a->kb_hs = 0; a->kb_wait = 0; a->kb_next = a->t + a->hz / 5000; }
        }
        port_lines(a);
        run(a, 4);
    } else if (dev == DEV_IDE) {
        w = 2;
        run(a, w);
        ide_write(a, addr, uds, lds, data);
        update_ipl(a);
        run(a, 4);
    } else if (dev == DEV_FAST) {
        uint32_t p = addr - a->fast_base;
        if (uds) a->fast[p] = data >> 8;
        if (lds) a->fast[p + 1] = data;
        run(a, 4);
    } else if (dev == DEV_ACFG) {
        acfg_write(a, addr, data);
        run(a, 4);
    } else run(a, 4);
    a->cpu.wait += w;
}

static void b_idle(void *ctx, int n) { amiga_t *a = ctx; a->cpu.ipl = a->ipl_now; run(a, n); }
static void b_aerr(void *ctx, int kind, uint32_t ad, int fc, int u, int l) { amiga_t *a = ctx; (void)kind; (void)ad; (void)fc; (void)u; (void)l; a->cpu.ipl = a->ipl_now; run(a, 4); }

/* every interrupt is an autovector, through VPA and the E clock */
static int b_iack(void *ctx, int level)
{
    amiga_t *a = ctx;
    (void)level;
    a->cpu.ipl = a->ipl_now;
    int w = e_wait(a);
    run(a, w + 4);
    a->cpu.wait += w;
    return -1;
}

/* RESET: the CIAs and the custom chips (the ROM overlay comes back) */
static void b_reset(void *ctx)
{
    amiga_t *a = ctx;
    cia_reset(&a->cia_a); cia_reset(&a->cia_b);
    a->dmacon = 0; a->intena = 0; a->intreq = 0; a->adkcon = 0;
    a->bplcon0 = 0;
    a->fast_cfg = 0;                                                /* (the reset line: the board unconfigured) */
    update_ipl(a);
}

static const m68_bus_t amiga_bus = { b_read, b_write, b_idle, b_aerr, b_iack, b_reset };
const m68_bus_t *amiga_bus_ops(void) { return &amiga_bus; }

/* ---------------------------------------------------------------- the machine */

int amiga_init(amiga_t *a, const amiga_config_t *cfg)
{
    memset(a, 0, sizeof *a);
    a->cfg = *cfg;
    if (!a->cfg.chip_kb) a->cfg.chip_kb = 512;
    a->hz = cfg->ntsc ? NTSC_HZ : PAL_HZ;
    a->chip = calloc(1, 2 * 1024 * 1024);
    a->chip_mask = (uint32_t)a->cfg.chip_kb * 1024 - 1;
    if (a->cfg.slow_kb) a->slow = calloc(1, (size_t)a->cfg.slow_kb * 1024);
    if (a->cfg.fast_kb) a->fast = calloc(1, (size_t)a->cfg.fast_kb * 1024);
    if (!a->chip) return -1;
    FILE *f = fopen(cfg->rom, "rb");
    if (!f) return -1;
    a->rom_size = fread(a->rom, 1, sizeof a->rom, f);
    fclose(f);
    if (a->rom_size != 256 * 1024 && a->rom_size != 512 * 1024) {
        /* a smaller image (our test ROM): padded to 256 KB */
        a->rom_size = 256 * 1024;
    }
    if (cfg->ext) {
        f = fopen(cfg->ext, "rb");
        if (!f) return -1;
        a->has_ext = fread(a->ext, 1, sizeof a->ext, f) > 0;
        fclose(f);
    }
    a->cia_a.pa_in = 0xff;      /* OVL pulled up; the drive's lines high (not selected); fire buttons up */
    a->cia_b.pa_in = 0xff; a->cia_a.pb_in = a->cia_b.pb_in = 0xff;
    m68_init(&a->cpu, &amiga_bus, a);
    amiga_reset(a);
    return 0;
}

void amiga_reset(amiga_t *a)
{
    a->hpos = 0; a->vpos = 0; a->lof = 1;
    a->line_cck = 227;
    a->frame_lines = a->cfg.ntsc ? 263 : 313;
    a->shift_start = -1;
    a->cop_state = 3;
    b_reset(a);
    a->kb_head = a->kb_tail = 0; a->kb_wait = 0; a->kb_next = a->hz;   /* the keyboard starts a second in */
    amiga_key(a, 0x7d, 0); amiga_key(a, 0x7e, 0);           /* $FD, $FE: the power-up key stream, empty */
    port_lines(a);
    a->dsk_next = DISK_WORD_CLOCKS;
    memset(&a->ide.g_intreq, 0, sizeof a->ide.g_intreq); a->ide.g_inten = a->ide.g_config = 0; a->ide.g_idn = 0;
    ide_reset(&a->ide); a->ide.status = 0x00;
    if (!a->cfg.extcpu) m68_reset(&a->cpu);
}

void amiga_step(amiga_t *a) { m68_step(&a->cpu); a->instructions++; }

void amiga_run_frame(amiga_t *a)
{
    a->frame_done = 0;
    while (!a->frame_done && !a->cpu.halted) amiga_step(a);
}

void amiga_free(amiga_t *a) { free(a->chip); free(a->slow); free(a->fast); free(a->df0.adf); a->chip = a->slow = a->fast = 0; a->df0.adf = 0; }

void amiga_key(amiga_t *a, int code, int down)
{
    uint8_t v = (code & 0x7f) | (down ? 0 : 0x80);
    v = ~(uint8_t)((v << 1) | (v >> 7));                    /* sent bit 6 first, the up flag last; inverted */
    int nt = (a->kb_tail + 1) & 63;
    if (nt != a->kb_head) { a->kb_q[a->kb_tail] = v; a->kb_tail = nt; }
}

void amiga_mouse(amiga_t *a, int dx, int dy, int buttons)
{
    a->mouse_x = (a->mouse_x + dx) & 0xff; a->mouse_y = (a->mouse_y + dy) & 0xff;
    a->mouse_buttons = buttons;
    port_lines(a);
}
