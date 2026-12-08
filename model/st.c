/* mach68 -- the Atari ST: the 68000 and the chips around it, advanced together.
 *
 * Here: the bus as the GLUE decodes it (RAM through the MMU, the ROM, the
 * cartridge, the I/O registers, bus errors for what is not there and for
 * user-mode accesses to protected areas), the wait states the GLUE and the
 * MMU add to the 68000's cycles, the E clock of the 6800-style ACIAs and of
 * autovectored interrupts, the MMU's memory configuration with the address
 * aliasing that lets the operating system find how much RAM is fitted, the
 * video timing of the GLUE (lines, frames, display enable, HBL and VBL), the
 * MMU's video address counter, and the Shifter's palette and three
 * resolutions. The other chips are in model/st_*.c.
 *
 * Exact here: the 68000 (model/m68.c), the order of everything, the counts
 * of lines and clocks. Not yet exact: the line is drawn whole when its
 * display starts (so palette changes in mid-line show at the next line), the
 * clocks of a bus error and of the E clock, and where in the line HBL and
 * VBL arrive. docs/st.md lists these; the gateware will have them exact.
 *
 * Sources: ST-HW (the memory map, the registers of GLUE, MMU and Shifter, the
 * MMU's bank configurations and address multiplexing, the video timing of
 * the three modes, the interrupt levels); M68K-UM (VPA and the E clock,
 * interrupt acknowledge); MFP-DS (the ST's use of its inputs).
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "st.h"

#define BANK (2 * 1024 * 1024)

/* ---------------------------------------------------------------- video timing */

static void set_timing(st_t *s)
{
    if (s->res == 2) {                      /* monochrome: 71 Hz, 501 lines of 224 clocks, 400 shown */
        s->line_len = 224; s->nlines = 501; s->de_first = 34; s->de_last = 433;
        s->de_start = 4; s->de_end = 164;
    } else if (s->sync & 2) {               /* 50 Hz: 313 lines of 512 clocks, 200 shown */
        s->line_len = 512; s->nlines = 313; s->de_first = 63; s->de_last = 262;
        s->de_start = 56; s->de_end = 376;
    } else {                                /* 60 Hz: 263 lines of 508 clocks */
        s->line_len = 508; s->nlines = 263; s->de_first = 34; s->de_last = 233;
        s->de_start = 52; s->de_end = 372;
    }
}

/* ---------------------------------------------------------------- RAM through the MMU */

static int bits_of(int kb) { return kb == 128 ? 8 : kb == 512 ? 9 : kb == 2048 ? 10 : 0; }
static const int conf_kb[4] = { 128, 512, 2048, 2048 };

/* The byte of physical RAM a CPU (or video, or DMA) address reaches, or -1.
   The MMU puts the word address on the RAM's row and column lines as wide
   as the configured bank is; a smaller fitted bank does not see the upper
   lines, so the configured address space folds onto it. */
static long ram_index_c(st_t *s, uint32_t a, int memconf)
{
    a &= 0x3fffff;
    uint32_t b0 = conf_kb[(memconf >> 2) & 3] * 1024u, b1 = conf_kb[memconf & 3] * 1024u;
    int bank, kc;
    uint32_t off;
    if (a < b0) { bank = 0; off = a; kc = bits_of(b0 / 1024); }
    else if (a < b0 + b1) { bank = 1; off = a - b0; kc = bits_of(b1 / 1024); }
    else return -1;
    int kf = bits_of(s->bank_kb[bank]);
    if (!kf) return -1;
    uint32_t w = off >> 1, cm = (1u << kc) - 1, mf = (1u << kf) - 1;
    uint32_t col = w & cm, row = (w >> kc) & cm;
    uint32_t pw = ((row & mf) << kf) | (col & mf);
    return (long)bank * BANK + pw * 2 + (a & 1);
}
static long ram_index(st_t *s, uint32_t a) { return ram_index_c(s, a, s->memconf); }
static uint8_t ram_rd(st_t *s, uint32_t a) { long i = ram_index(s, a); return i < 0 ? 0xff : s->ram[i]; }
static uint8_t ram_rd_v(st_t *s, uint32_t a) { long i = ram_index_c(s, a, s->memconf_v); return i < 0 ? 0xff : s->ram[i]; }
static void ram_wr(st_t *s, uint32_t a, uint8_t v) { long i = ram_index(s, a); if (i >= 0) s->ram[i] = v; }
static uint8_t dma_ram_rd(void *c, uint32_t a) { return ram_rd(c, a); }
static void dma_ram_wr(void *c, uint32_t a, uint8_t v) { ram_wr(c, a, v); }

/* ---------------------------------------------------------------- the Shifter */

static uint32_t rgb(uint16_t c)
{
    int r = (c >> 8) & 7, g = (c >> 4) & 7, b = c & 7;
    r = r << 5 | r << 2 | r >> 1; g = g << 5 | g << 2 | g >> 1; b = b << 5 | b << 2 | b >> 1;
    return (uint32_t)r << 16 | g << 8 | b;
}

/* One clock of display: during the display enable of a line the MMU fetches a
   word every 4 clocks (planes of a group of 16 pixels in turn); the Shifter
   shows a group in the group period after its last plane arrived, a pixel (low
   resolution), two (medium) or four (monochrome) per clock. Like every chip,
   it sees the others' registers as the clock before left them: the palette,
   the resolution and the memory configuration of the end of the last clock
   (RAM itself as now). */
static void video_pixels(st_t *s)
{
    if (s->line < s->de_first || s->line > s->de_last) return;
    int planes = s->res_v == 0 ? 4 : s->res_v == 1 ? 2 : 1, G = 4 * planes;
    int c = s->lcyc - s->de_start, end = s->de_end - s->de_start;
    if (c < 0) return;
    if (c >= G && c < end + G && c % G == 0) memcpy(s->vdisp, s->vbuf, sizeof s->vdisp);
    if (c < end && (c & 3) == 0) {
        uint32_t a = s->vcount + (uint32_t)(c / 4) * 2;
        s->vbuf[(c / 4) % planes] = ram_rd_v(s, a) << 8 | ram_rd_v(s, a + 1);
    }
    if (c < G || c >= end + G) return;
    int g = c / G - 1, j = c % G, y = s->line - s->de_first;
    if (s->res_v == 2) {
        if (y >= ST_H) return;
        int inv = s->pal_v[0] & 1;
        for (int k = 0; k < 4; k++) {
            int bit = 15 - (4 * j + k);
            s->fb[y * ST_W + g * 16 + 4 * j + k] = (((s->vdisp[0] >> bit) & 1) ^ inv) ? 0xffffff : 0;
        }
        return;
    }
    if (y * 2 + 1 >= ST_H) return;
    int n = s->res_v == 0 ? 1 : 2;
    for (int k = 0; k < n; k++) {
        int px = n * j + k, bit = 15 - px, ci = 0;
        for (int p = 0; p < planes; p++) ci |= ((s->vdisp[p] >> bit) & 1) << p;
        uint32_t col = rgb(s->pal_v[ci]);
        int x = s->res_v == 0 ? (g * 16 + px) * 2 : g * 16 + px;
        for (int r = 0; r < 2; r++) {
            s->fb[(y * 2 + r) * ST_W + x] = col;
            if (s->res_v == 0) s->fb[(y * 2 + r) * ST_W + x + 1] = col;
        }
    }
}

/* ---------------------------------------------------------------- one clock */

static int ipl_of(st_t *s) { return mfp_irq(&s->mfp) ? 6 : s->vbl_pending ? 4 : s->hbl_pending ? 2 : 0; }

/* One CPU clock. The chips advance together: what one sees of another (the
   ACIAs' and the floppy controller's interrupts at the MFP, the display's end
   at timer B) is as the clock before left it, as in gateware where every chip
   takes the others' registers at the same edge (docs/st.md). */
static void tick(st_t *s)
{
    s->t++;
    if (++s->lcyc >= s->line_len) {
        s->lcyc = 0;
        if (s->line >= s->de_first && s->line <= s->de_last) s->vcount += s->res == 2 ? 80 : 160;
        if (++s->line >= s->nlines) {
            s->line = 0;
            set_timing(s);
            s->vcount = (uint32_t)s->vbase_hi << 16 | (uint32_t)s->vbase_mid << 8;
            s->vbl_pending = 1;
            s->frame_done = 1;
            s->frames++;
        }
        s->hbl_pending = 1;
    }
    video_pixels(s);
    mfp_set_pin(&s->mfp, 4, s->pin_acia);
    mfp_set_pin(&s->mfp, 5, s->pin_fdc);
    if (s->de_end_seen) mfp_timer_event(&s->mfp, 1);    /* Timer B counts display ends */
    mfp_tick(&s->mfp);
    ikbd_tick(&s->ikbd);
    psg_tick(&s->psg);
    if (s->audio && s->psg.div == 0) s->audio(s->audio_ctx, s->psg.out);
    fdc_tick(&s->fdc);
    /* for the next clock */
    s->pin_acia = !(acia_irq(&s->ikbd.acia) || acia_irq(&s->midi));
    s->pin_fdc = !s->fdc.irq;
    s->de_end_seen = s->line >= s->de_first && s->line <= s->de_last && s->lcyc == s->de_end;
    s->ipl_now = ipl_of(s);
    memcpy(s->pal_v, s->pal, sizeof s->pal_v); s->res_v = s->res; s->memconf_v = s->memconf;
}

static void run(st_t *s, int n) { while (n-- > 0) tick(s); }

/* ---------------------------------------------------------------- the bus */

/* the GLUE gives the 68000 the bus every other 250 ns: a cycle that starts
   half-way waits two clocks */
static int glue_wait(st_t *s) { return (s->t & 3) ? 4 - (s->t & 3) : 0; }
/* a cycle with VPA: synchronised to the E clock (a tenth of the CPU clock) */
static int e_wait(st_t *s) { return 8 + (int)((10 - s->t % 10) % 10); }

static uint32_t video_count(st_t *s)
{
    uint32_t v = s->vcount;
    if (s->line >= s->de_first && s->line <= s->de_last && s->lcyc >= s->de_start && s->lcyc < s->de_end)
        v += ((s->lcyc - s->de_start) / 4) * 2;
    return v;
}

enum { DEV_RAM, DEV_ROM, DEV_IO, DEV_ACIA, DEV_BERR };

/* one byte of I/O; *dev says whether it was there */
static uint8_t io_rd(st_t *s, uint32_t a, int *berr)
{
    if (a == 0xff8001) return s->memconf;
    if (a >= 0xff8200 && a < 0xff8300) {
        switch (a) {
        case 0xff8201: return s->vbase_hi;
        case 0xff8203: return s->vbase_mid;
        case 0xff8205: return video_count(s) >> 16;
        case 0xff8207: return video_count(s) >> 8;
        case 0xff8209: return video_count(s);
        case 0xff820a: return s->sync | 0xfc;
        case 0xff8260: return s->res | 0xfc;
        }
        if (a >= 0xff8240 && a < 0xff8260) { uint16_t c = s->pal[(a - 0xff8240) >> 1] & 0x777; return (a & 1) ? c : c >> 8; }
        return 0;
    }
    if (a >= 0xff8600 && a < 0xff8610) {
        if (a == 0xff8604 || a == 0xff8605 || a == 0xff8606 || a == 0xff8607) {
            uint16_t v = dma_read(&s->fdc, a & 0x0e);
            return (a & 1) ? v : v >> 8;
        }
        if (a == 0xff8609 || a == 0xff860b || a == 0xff860d) return dma_read(&s->fdc, a & 0x0f);
        return 0xff;
    }
    if (a >= 0xff8800 && a < 0xff8900) return (a & 1) ? 0xff : psg_read(&s->psg);
    if (a >= 0xfffa00 && a < 0xfffa40) return (a & 1) ? mfp_read(&s->mfp, (a & 0x3f) >> 1) : 0xff;
    if (a >= 0xfffc00 && a < 0xfffc08) {
        if (a & 1) return 0xff;
        if (a < 0xfffc04) return ikbd_acia_read(&s->ikbd, (a >> 1) & 1);
        return acia_read(&s->midi, (a >> 1) & 1);
    }
    *berr = 1;
    return 0xff;
}

static void io_wr(st_t *s, uint32_t a, uint8_t v, int *berr)
{
    if (a == 0xff8001) { s->memconf = v & 0x0f; return; }
    if (a >= 0xff8200 && a < 0xff8300) {
        switch (a) {
        case 0xff8201: s->vbase_hi = v & 0x3f; return;
        case 0xff8203: s->vbase_mid = v; return;
        case 0xff820a: s->sync = v & 3; return;
        case 0xff8260: s->res = v & 3; if (s->res == 3) s->res = 2; return;
        }
        if (a >= 0xff8240 && a < 0xff8260) {
            int i = (a - 0xff8240) >> 1;
            s->pal[i] = (a & 1) ? (s->pal[i] & 0xff00) | v : (s->pal[i] & 0x00ff) | v << 8;
            s->pal[i] &= 0x777;
        }
        return;
    }
    if (a >= 0xff8600 && a < 0xff8610) {
        if (a == 0xff8604 || a == 0xff8606) { s->dma_hi = v; return; }
        if (a == 0xff8605 || a == 0xff8607) { dma_write(&s->fdc, a & 0x0e, s->dma_hi << 8 | v); s->dma_hi = 0; return; }
        if (a == 0xff8609 || a == 0xff860b || a == 0xff860d) dma_write(&s->fdc, a & 0x0f, v);
        return;
    }
    if (a >= 0xff8800 && a < 0xff8900) {
        if (a & 1) return;
        if (a & 2) {
            psg_write_data(&s->psg, v);
            if (s->psg.sel == 14) fdc_select(&s->fdc, s->psg.reg[14]);
        } else psg_write_sel(&s->psg, v);
        return;
    }
    if (a >= 0xfffa00 && a < 0xfffa40) { if (a & 1) mfp_write(&s->mfp, (a & 0x3f) >> 1, v); return; }
    if (a >= 0xfffc00 && a < 0xfffc08) {
        if (a & 1) return;
        if (a < 0xfffc04) ikbd_acia_write(&s->ikbd, (a >> 1) & 1, v);
        else acia_write(&s->midi, (a >> 1) & 1, v);
        return;
    }
    *berr = 1;
}

static int device(st_t *s, uint32_t a, int fc, int write)
{
    int super = fc & 4;
    if (a < 0x400000) {
        if (!super && a < 0x800) return DEV_BERR;
        return DEV_RAM;
    }
    if (a >= 0xff8000) {
        if (!super) return DEV_BERR;
        return (a >= 0xfffc00 && a < 0xfffc08) ? DEV_ACIA : DEV_IO;
    }
    if (a >= s->rom_base && a < s->rom_base + s->rom_size) return write ? DEV_BERR : DEV_ROM;
    if (a >= 0xfa0000 && a < 0xfc0000) return write ? DEV_BERR : DEV_ROM;
    return DEV_BERR;
}

static uint8_t rom_rd(st_t *s, uint32_t a)
{
    if (a >= s->rom_base && a < s->rom_base + s->rom_size) return s->rom[a - s->rom_base];
    if (a >= 0xfa0000 && a < 0xfc0000) return s->has_cart ? s->cart[a - 0xfa0000] : 0xff;
    return 0xff;
}

static uint8_t byte_rd(st_t *s, int dev, uint32_t a, int *berr)
{
    if (dev == DEV_RAM) return a < 8 ? s->rom[a] : ram_rd(s, a);   /* the GLUE reads the ROM's first 8 bytes at 0 */
    if (dev == DEV_ROM) return rom_rd(s, a);
    return io_rd(s, a, berr);
}

static uint16_t b_read(void *ctx, int kind, uint32_t addr, int fc, int uds, int lds)
{
    st_t *s = ctx;
    s->cpu.ipl = s->ipl_now;
    (void)kind;
    addr &= 0xfffffe;
    int dev = device(s, addr, fc, 0), berr = 0;
    int w = dev == DEV_BERR ? 60 : dev == DEV_ACIA ? e_wait(s) : glue_wait(s);
    run(s, w);
    uint16_t v = 0xffff;
    if (dev == DEV_BERR) berr = 1;
    else {
        uint8_t hi = uds ? byte_rd(s, dev, addr, &berr) : 0xff;
        uint8_t lo = lds ? byte_rd(s, dev, addr + 1, &berr) : 0xff;
        v = hi << 8 | lo;
    }
    run(s, 4);
    s->cpu.wait += w;
    if (berr) { s->cpu.berr = 1; s->berrs++; }
    return v;
}

static void b_write(void *ctx, int kind, uint32_t addr, int fc, int uds, int lds, uint16_t data)
{
    st_t *s = ctx;
    s->cpu.ipl = s->ipl_now;
    (void)kind;
    addr &= 0xfffffe;
    int dev = device(s, addr, fc, 1), berr = 0;
    int w = dev == DEV_BERR ? 60 : dev == DEV_ACIA ? e_wait(s) : glue_wait(s);
    run(s, w);
    if (dev == DEV_BERR) berr = 1;
    else if (dev == DEV_RAM) {
        if (addr >= 8) { if (uds) ram_wr(s, addr, data >> 8); if (lds) ram_wr(s, addr + 1, data); }
    } else {
        /* a word written to an 8-bit register of the upper half: the PSG, the ACIAs, the Shifter's bytes */
        if (uds) io_wr(s, addr, data >> 8, &berr);
        if (lds && !berr) io_wr(s, addr + 1, data, &berr);
    }
    run(s, 4);
    s->cpu.wait += w;
    if (berr) { s->cpu.berr = 1; s->berrs++; }
}

static void b_idle(void *ctx, int n) { st_t *s = ctx; s->cpu.ipl = s->ipl_now; run(s, n); }
static void b_aerr(void *ctx, int kind, uint32_t a, int fc, int u, int l) { st_t *s = ctx; (void)kind; (void)a; (void)fc; (void)u; (void)l; s->cpu.ipl = s->ipl_now; run(s, 4); }

static int b_iack(void *ctx, int level)
{
    st_t *s = ctx;
    s->cpu.ipl = s->ipl_now;
    int vec = -1, w;
    if (level == 6) {                       /* the MFP gives its vector */
        w = glue_wait(s) + 8;
        run(s, w);
        vec = mfp_iack(&s->mfp);
        if (vec < 0) vec = 24;              /* spurious */
    } else {                                /* HBL, VBL: autovectors, through VPA and the E clock */
        w = e_wait(s);
        run(s, w);
        if (level == 4) s->vbl_pending = 0;
        if (level == 2) s->hbl_pending = 0;
    }
    run(s, 4);
    s->cpu.wait += w;
    return vec;
}

static void b_reset(void *ctx)
{
    st_t *s = ctx;
    mfp_reset(&s->mfp, s->hz);
    ikbd_reset_all(&s->ikbd, s->hz);
    memset(&s->midi, 0, sizeof s->midi); s->midi.status = 2; s->midi.clocks_per_byte = s->hz * 10 / 31250;
    psg_reset(&s->psg);
    fdc_reset(&s->fdc, s->hz);
    s->pin_acia = 1; s->pin_fdc = 1;
}

static const m68_bus_t st_bus = { b_read, b_write, b_idle, b_aerr, b_iack, b_reset };
const m68_bus_t *st_bus_ops(void) { return &st_bus; }

/* ---------------------------------------------------------------- the machine */

int st_init(st_t *s, const st_config_t *cfg)
{
    memset(s, 0, sizeof *s);
    s->cfg = *cfg;
    s->hz = cfg->ntsc ? 8010613 : 8021247;
    s->ram = calloc(2, BANK);
    if (!s->ram) return -1;
    int kb = cfg->ram_kb ? cfg->ram_kb : 1024;
    s->bank_kb[0] = kb >= 2048 ? 2048 : 512;
    s->bank_kb[1] = kb == 1024 ? 512 : kb == 2560 ? 512 : kb == 4096 ? 2048 : 0;
    FILE *f = fopen(cfg->rom, "rb");
    if (!f) return -1;
    s->rom_size = fread(s->rom, 1, sizeof s->rom, f);
    fclose(f);
    s->rom_base = s->rom_size > 192 * 1024 ? 0xe00000 : 0xfc0000;
    if (cfg->cart) {
        f = fopen(cfg->cart, "rb");
        if (f) { memset(s->cart, 0xff, sizeof s->cart); if (fread(s->cart, 1, sizeof s->cart, f) > 0) s->has_cart = 1; fclose(f); }
    }
    s->fdc.ctx = s; s->fdc.ram_read = dma_ram_rd; s->fdc.ram_write = dma_ram_wr;
    for (int i = 0; i < (cfg->drives ? cfg->drives : 1) && i < 2; i++) fdc_insert(&s->fdc, i, cfg->floppy[i]);
    s->mfp.pins = 0xff & ~(cfg->mono ? 0x80 : 0);  /* inputs high (inactive); I7 low with a monochrome monitor */
    m68_init(&s->cpu, &st_bus, s);
    st_reset(s);
    return 0;
}

void st_reset(st_t *s)
{
    s->memconf = 0; s->vbase_hi = s->vbase_mid = 0; s->sync = 2; s->res = s->cfg.mono ? 2 : 0;
    s->line = s->lcyc = 0;
    set_timing(s);
    b_reset(s);
    s->mfp.pins = 0xff & ~(s->cfg.mono ? 0x80 : 0);
    if (!s->cfg.extcpu) m68_reset(&s->cpu);
}

void st_step(st_t *s) { m68_step(&s->cpu); s->instructions++; }

void st_run_frame(st_t *s)
{
    s->frame_done = 0;
    while (!s->frame_done) st_step(s);
}

void st_key(st_t *s, int scancode, int down) { ikbd_key(&s->ikbd, scancode, down); }
void st_mouse(st_t *s, int dx, int dy, int buttons) { ikbd_mouse(&s->ikbd, dx, dy, buttons); }
void st_free(st_t *s) { free(s->ram); s->ram = 0; for (int i = 0; i < 2; i++) if (s->fdc.drv[i].f) fclose(s->fdc.drv[i].f); }

/* a byte of RAM or ROM as the CPU would read it, for tools (no I/O, no side effects) */
uint8_t st_peek(st_t *s, uint32_t a) { a &= 0xffffff; if (a < 8) return s->rom[a]; if (a < 0x400000) return ram_rd(s, a); return rom_rd(s, a); }
