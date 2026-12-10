/* mach68 -- the Amiga (A500 first: ECS in its OCS setting, docs/amiga.md), a
 * model of the whole machine in C: the 68000 (model/m68.c), Agnus (the beam,
 * the DMA slots, the copper; the blitter to come), Denise (bitplanes; sprites
 * to come), Paula (interrupts; audio, disk and serial to come) and the two
 * 8520 CIAs, advanced together clock by clock. It is to be the reference the
 * gateware is checked against, as model/st.c is for the ST.
 *
 * Time: the CPU clock (7.09 MHz PAL); a colour clock (CCK, a memory slot of
 * the chip bus) is two of them; the E clock (the CIAs') is a tenth.
 *
 * Sources: the Amiga Hardware Reference Manual (Commodore; the registers, the
 * DMA slots, the copper, the display window and fetch, the CIAs as the
 * Amiga wires them); the 8520's data sheet (Commodore/MOS); docs/amiga.md.
 */
#ifndef MACH68_AMIGA_H
#define MACH68_AMIGA_H
#include <stdint.h>
#include <stdio.h>
#include "m68.h"
#include "atapi.h"

/* ---- the 8520 CIA ---- */
typedef struct {
    uint8_t pra, prb, ddra, ddrb;       /* output registers and directions */
    uint8_t pa_in, pb_in;               /* what the pins see from outside (1: high) */
    uint16_t ta, tb, ta_latch, tb_latch;
    uint8_t cra, crb;
    uint32_t tod, tod_alarm, tod_latch; /* 24 bits */
    int tod_latched, tod_stopped;
    uint8_t sdr, sdr_in;                /* the serial port: the shift register's byte */
    uint8_t icr, icr_mask;              /* what has happened; what may interrupt */
    int irq;                            /* the /IRQ pin, active */
    int ta_load, tb_load;               /* a force-load this E clock */
} cia_t;

void    cia_reset(cia_t *c);
uint8_t cia_read(cia_t *c, int reg);
void    cia_write(cia_t *c, int reg, uint8_t v);
void    cia_eclock(cia_t *c);           /* one E clock: the timers */
void    cia_tod(cia_t *c);              /* one pulse on the TOD pin */
void    cia_serial_in(cia_t *c, uint8_t byte);  /* a byte shifted in (the keyboard's) */
void    cia_flag(cia_t *c);             /* a falling edge on /FLAG (CIA B: the disk's index) */

/* ---- the floppy drive (model/amiga_disk.c) ---- */
#define DISK_TRACK_WORDS 6334
#define DISK_WORD_CLOCKS 227            /* CPU clocks a word passes the head (PAL: 32 us) */
typedef struct {
    uint8_t *adf;
    char path[512];
    int present, wprot, dirty;
    int cyl, side, motor, sel, step, chng;
    uint8_t encoded[168], wdirty[168];
    uint16_t mfm[168][DISK_TRACK_WORDS];
} drive_t;
int      disk_insert(drive_t *d, const char *path);
int      disk_save(drive_t *d, const char *path);
int      disk_track(const drive_t *d);
uint16_t disk_read_word(drive_t *d, int pos);
void     disk_write_word(drive_t *d, int pos, uint16_t w);
void     disk_control(drive_t *d, uint8_t prb);
uint8_t  disk_status(const drive_t *d);

/* ---- an audio channel (Paula's, model/amiga.c) ---- */
typedef struct {
    uint32_t lc, pt;            /* AUDxLC as written; the DMA's pointer */
    uint16_t len, per, vol, dat, buf, lenctr, perctr;
    int state, dmareq, datw;
} aud_t;

/* ---- the Gayle IDE port and its ATAPI CD-ROM drive (model/amiga_ide.c) ---- */
enum { IDE_IDLE, IDE_BUSY, IDE_PKT, IDE_DIN };
enum { IDE_A_PKTDRQ, IDE_A_IDENT, IDE_A_EXEC, IDE_A_BLOCK, IDE_A_DONE, IDE_A_ABORT, IDE_A_RESET, IDE_A_DIAG };
#define IDE_T_CMD   20          /* CCKs busy: a command */
#define IDE_T_PKT   355         /* a packet without a read (0.1 ms) */
#define IDE_T_SEC   7094        /* a sector read (2 ms: 1 MB/s, a 7x drive) */
typedef struct {
    atapi_t atapi;
    int st, act, timer;
    uint8_t err, feat, cnt, sec, cyl_lo, cyl_hi, devhead, status, devctl;
    int intrq, limit, ident, more, reading;   /* more: a block after this one; reading: sectors */
    uint8_t pkt[12];
    uint8_t buf[2048];
    int words, pos;
    uint8_t g_intreq, g_inten, g_config; int g_idn;
} ide_t;
struct amiga;
void     ide_reset(ide_t *e);
void     ide_cck(struct amiga *a);
uint16_t ide_read(struct amiga *a, uint32_t addr, int uds, int lds);
void     ide_write(struct amiga *a, uint32_t addr, int uds, int lds, uint16_t data);
int      ide_int2(const struct amiga *a);
int      ide_insert(struct amiga *a, const char *path);

/* ---- the machine ---- */
typedef struct {
    const char *rom;            /* a 256 KB image (at $FC0000, mirrored at $F80000) or 512 KB ($F80000) */
    const char *ext;            /* an extended ROM, 512 KB at $E00000 (AROS's aros-ext.bin); NULL: none */
    int chip_kb;                /* 512 (A500), 1024, 2048 */
    int slow_kb;                /* 0, 512, 1024 or 1536 (the trapdoor's, at $C00000 up to $D7FFFF) */
    int ntsc;
    int ecs;                    /* 0: the OCS setting */
    int extcpu;
    int ide;                    /* the A600's Gayle IDE port, an ATAPI CD-ROM drive on it */
    int fast_kb;                /* 0 or 4096: a Zorro II Fast RAM board (AutoConfig at $E80000) */
} amiga_config_t;

/* the picture: a whole PAL line in hires pixels (227 CCK x 4), every line of the frame */
#define AM_W 908
#define AM_H 313

typedef struct amiga {
    m68_t cpu;
    amiga_config_t cfg;
    uint32_t hz;                /* CPU clock */
    uint64_t t;                 /* CPU clocks since power on */
    uint8_t *chip, *slow;
    uint32_t chip_mask;
    uint8_t rom[512 * 1024]; uint32_t rom_size;
    uint8_t ext[512 * 1024]; int has_ext;
    cia_t cia_a, cia_b;
    int ediv;                   /* the E clock: CPU clocks into its period of ten */
    /* Agnus: the beam */
    int hpos, vpos;             /* the CCK in the line, the line */
    int lof;                    /* the long frame (interlace) */
    int line_cck, frame_lines;  /* 227 or 228 (NTSC), 313/312 or 263/262 */
    /* custom registers */
    uint16_t dmacon, intena, intreq, adkcon;
    uint16_t bplcon0, bplcon1, bplcon2, bplcon3;
    uint16_t diwstrt, diwstop, ddfstrt, ddfstop;
    int16_t bpl1mod, bpl2mod;
    uint32_t bplpt[6];
    uint16_t bpldat[6];
    uint32_t cop1lc, cop2lc;
    uint16_t copcon;
    uint16_t color[32];
    uint16_t custom[256];       /* every register as last written (for the ones not modelled yet) */
    /* the copper */
    uint32_t cop_pc;
    int cop_state;              /* 0 fetch IR1, 1 fetch IR2, 2 waiting, 3 stopped, 4 wake (a slot) */
    uint16_t cop_ir1, cop_ir2;
    int cop_skip;
    /* bitplane fetch (Agnus) */
    int fetch_on, fetch_last;   /* in the fetch window this line; the block that ends it */
    int vdiw;                   /* the line is in the vertical display window */
    /* Denise */
    uint16_t shift[6];          /* the planes' shift registers */
    uint16_t bpldat_old[6];     /* the words before them (shown while a scroll delays the new) */
    int shift_bits;             /* pixels (of the mode) left in them */
    int shift_start;            /* the hires pixel of the line where their first is shown */
    int hdiw;                   /* inside the horizontal display window */
    /* the bus */
    int cpu_wants, cpu_got;     /* the CPU waits for a chip-bus slot */
    int ipl_now;
    int frame_done;
    uint64_t frames;
    uint32_t fb[AM_W * AM_H];   /* 0xRRGGBB, every hires pixel of every line */
    /* counters */
    /* the blitter */
    uint16_t bltcon0, bltcon1, bltafwm, bltalwm;
    uint32_t bltpt[4];          /* A, B, C, D */
    int16_t bltmod[4];
    uint16_t bltdat[4];         /* A, B, C as last read or written; D as last made */
    uint16_t blt_aold, blt_bold;/* the words before (for the shifts) */
    int blt_w, blt_h;           /* the blit's size: words, lines */
    int blt_busy, blt_zero;
    int blt_x, blt_y;           /* the word next */
    int blt_seq[5], blt_nseq, blt_step;   /* the word's slots: what each does; where it is */
    int blt_fill;               /* the fill's carry */
    int blt_line_first, blt_line_sing_done;
    int blt_run;                /* slots in a row the blitter has taken while the CPU waited */
    /* Paula's disk DMA */
    drive_t df0;
    uint32_t dskpt;
    uint16_t dsklen, dsklen_prev, dsksync, dskbyt;
    int dsk_on, dsk_wsync, dsk_left, dsk_write, dsk_len;
    uint16_t dsk_fifo[8]; int dsk_fh, dsk_fn, dsk_taken, dsk_fetched;   /* the FIFO between the drive and the slots */
    int dsk_pos;                /* the word under the head */
    uint64_t dsk_next;          /* the CPU clock the next word comes */
    /* Paula's audio: the four channels (the registers as written; the DMA's pointer and the
       channel's own counters, its state, the word played and the one waiting) */
    aud_t aud[4];
    int aud_out[4];             /* each channel's sample this CCK: the byte played times the volume */
    ide_t ide;
    /* the Fast RAM board: AutoConfig until configured, then its memory at fast_base */
    uint8_t *fast; uint32_t fast_base; int fast_cfg;    /* fast_cfg: 0 not yet, 1 configured, 2 shut up */
    /* sprites */
    struct { uint16_t pos, ctl, data, datb; int armed, state; uint32_t pt; } spr[8];
    /* the keyboard (CIA A's serial port) and the mouse */
    uint8_t kb_q[64]; int kb_head, kb_tail, kb_wait, kb_hs; uint64_t kb_next;
    int mouse_x, mouse_y, mouse_buttons;
    uint64_t instructions, copper_moves, slots_cpu, slots_bpl, slots_cop, slots_blt, blits, disk_words;
    void (*cck_hook)(struct amiga *a);  /* benches: called at the end of every CCK */
    void (*serial_out)(struct amiga *a, int byte);  /* benches: a byte written to SERDAT */
} amiga_t;

int  amiga_init(amiga_t *a, const amiga_config_t *cfg);
void amiga_reset(amiga_t *a);
void amiga_step(amiga_t *a);            /* one instruction */
void amiga_run_frame(amiga_t *a);
void amiga_free(amiga_t *a);
void amiga_key(amiga_t *a, int code, int down);         /* an Amiga raw key code */
void amiga_mouse(amiga_t *a, int dx, int dy, int buttons);  /* buttons: 1 left, 2 right */
const m68_bus_t *amiga_bus_ops(void);

#endif
