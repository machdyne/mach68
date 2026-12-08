/* mach68 -- the Atari ST (520/1040 STF), a model of the whole machine in C:
 * the 68000 (model/m68.c), GLUE, MMU, Shifter, DMA and WD1772, MFP, YM2149,
 * the two ACIAs and the keyboard controller, advanced together clock by clock.
 * It is the reference the gateware is checked against, and what boots EmuTOS
 * here (docs/st.md).
 */
#ifndef MACH68_ST_H
#define MACH68_ST_H
#include <stdint.h>
#include "m68.h"
#include "st_chips.h"

typedef struct {
    const char *rom;            /* a 192 KB image (at 0xFC0000) or a 256 KB one (at 0xE00000) */
    const char *cart;           /* an optional cartridge image (at 0xFA0000, up to 128 KB) */
    const char *floppy[2];      /* .ST images for drives A and B; NULL: no disk */
    int drives;                 /* drives connected: 1 or 2 */
    int ram_kb;                 /* 512, 1024, 2048, 2560 or 4096 */
    int mono;                   /* a monochrome monitor */
    int ntsc;                   /* NTSC clock (60 Hz colour) */
    int extcpu;                 /* the CPU is outside (the gateware one, sim/st_rtl.cpp): no model reset */
} st_config_t;

#define ST_W 640
#define ST_H 400

typedef struct st {
    m68_t cpu;
    st_config_t cfg;
    uint32_t hz;                /* CPU clock */
    uint64_t t;                 /* CPU clocks since power on */
    uint8_t *ram;               /* 4 MB of physical RAM: two banks of up to 2 MB */
    uint8_t rom[256 * 1024]; uint32_t rom_base, rom_size;
    uint8_t cart[128 * 1024]; int has_cart;
    int bank_kb[2];             /* what is fitted in each bank */
    /* MMU */
    uint8_t memconf, vbase_hi, vbase_mid, dma_hi;
    uint32_t vcount;            /* the video address counter */
    /* GLUE and Shifter */
    uint8_t sync, res;
    uint16_t pal[16];
    int line, lcyc, line_len, nlines, de_first, de_last, de_start, de_end;
    int hbl_pending, vbl_pending;
    uint16_t vbuf[4], vdisp[4];         /* the words fetched for the group, the group shown */
    uint16_t pal_v[16]; uint8_t res_v, memconf_v;   /* as the Shifter and the video fetch see them: the last clock's */
    int pin_acia, pin_fdc, de_end_seen; /* what the chips see of each other in the next clock */
    int ipl_now;                        /* the interrupt level now; the CPU takes it as a bus event starts */
    int frame_done;
    uint64_t frames;
    /* chips */
    mfp_t mfp;
    ikbd_t ikbd;
    acia_t midi;
    psg_t psg;
    fdc_t fdc;
    /* output */
    uint32_t fb[ST_W * ST_H];   /* 0xRRGGBB */
    void (*audio)(void *ctx, int sample);   /* called every 32 clocks with the PSG's mixed output */
    void *audio_ctx;
    /* counters for tests */
    uint64_t berrs, instructions;
} st_t;

int  st_init(st_t *s, const st_config_t *cfg);    /* 0, or -1 (the ROM could not be read) */
void st_reset(st_t *s);
void st_step(st_t *s);                  /* one instruction (or exception) */
void st_run_frame(st_t *s);             /* until the next vertical blank */
void st_key(st_t *s, int scancode, int down);
void st_mouse(st_t *s, int dx, int dy, int buttons);
void st_free(st_t *s);
uint8_t st_peek(st_t *s, uint32_t addr);   /* RAM or ROM, for tools */
const m68_bus_t *st_bus_ops(void);         /* the bus as the model's CPU sees it (ctx: the st_t) */

#endif
