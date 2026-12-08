/* mach68 -- the Atari ST's chips, as the machine model (model/st.c) drives
 * them. Each chip is advanced one CPU clock at a time (8 MHz) by its tick
 * function, and read and written by the 68000 through the machine's bus.
 *
 * Sources: MFP-DS, ACIA-DS, IKBD-PROT, PSG-DS, WD1772-DS, ST-HW
 * (docs/cleanroom.md).
 */
#ifndef ST_CHIPS_H
#define ST_CHIPS_H
#include <stdint.h>
#include <stdio.h>

/* ---- MFP 68901 (model/st_mfp.c) ---- */
typedef struct {
    uint8_t gpip, aer, ddr, iera, ierb, ipra, iprb, isra, isrb, imra, imrb, vr;
    uint8_t tcr[4];             /* A, B: 4 bits each; C, D: 3 bits each (TCDCR split) */
    uint8_t tdr[4];             /* data (reload) registers */
    int cnt[4];                 /* main counters, 1..256 */
    int pre[4];                 /* prescaler counts */
    uint8_t scr, ucr, rsr, tsr, udr;
    uint8_t pins;               /* the GPIP inputs as the machine drives them */
    uint32_t acc;               /* MFP clock (2.4576 MHz) from CPU clocks */
    uint32_t cpu_hz;
} mfp_t;
void mfp_reset(mfp_t *m, uint32_t cpu_hz);
void mfp_tick(mfp_t *m);                        /* one CPU clock */
uint8_t mfp_read(mfp_t *m, int reg);
void mfp_write(mfp_t *m, int reg, uint8_t v);
void mfp_set_pin(mfp_t *m, int pin, int level);  /* a GPIP input */
void mfp_timer_event(mfp_t *m, int timer);      /* an event-count input edge (B: display enable) */
int  mfp_irq(mfp_t *m);                         /* the IRQ output */
int  mfp_iack(mfp_t *m);                        /* the vector it gives, or -1 */

/* ---- ACIA 6850 + the IKBD behind the first one (model/st_ikbd.c) ---- */
typedef struct {
    uint8_t ctrl, status, rdr, tdr, shift;
    int tdr_full;               /* a byte waits in TDR */
    int tx_busy;                /* clocks until the shift register is free */
    int clocks_per_byte;
    int reset;                  /* master reset held */
} acia_t;

typedef struct {
    acia_t acia;
    uint8_t cmd[64]; int ncmd, need;
    uint8_t out[256]; int oh, ot;   /* bytes to send, queued */
    int mouse_mode;             /* 0 relative, 1 absolute, 2 keycode, -1 off */
    int abs_x, abs_y, abs_max_x, abs_max_y, ybottom;
    int joy_mode;               /* 0 event, 1 interrogate, -1 off */
    int buttons, last_buttons;
    int paused;
    int reset_wait;             /* clocks until the reset answer */
    uint8_t clock[6];           /* YY MM DD hh mm ss, BCD */
    int clock_tick;             /* clocks to the next second */
    uint32_t hz;
    int rx_wait, clocks_per_byte;   /* the keyboard processor's sending */
    int tx_latch, rx_latch;     /* a byte on the line, one clock each way */
} ikbd_t;
void ikbd_reset_all(ikbd_t *k, uint32_t cpu_hz);
void ikbd_tick(ikbd_t *k);
int  ikbd_host_tick(ikbd_t *k, int tx);          /* the IKBD alone, beside a gateware ACIA */
void acia_rx(acia_t *a, uint8_t v);
int  acia_tx_tick(acia_t *a);
uint8_t acia_read(acia_t *a, int reg);
void acia_write(acia_t *a, int reg, uint8_t v);
int  acia_irq(acia_t *a);
void ikbd_acia_write(ikbd_t *k, int reg, uint8_t v);
uint8_t ikbd_acia_read(ikbd_t *k, int reg);
void ikbd_key(ikbd_t *k, int scancode, int down);
void ikbd_mouse(ikbd_t *k, int dx, int dy, int buttons);
void ikbd_set_time(ikbd_t *k, int yy, int mo, int dd, int hh, int mi, int ss);

/* ---- YM2149 (model/st_psg.c) ---- */
typedef struct {
    uint8_t reg[16], sel;
    int tone_cnt[3], tone_out[3], noise_cnt, noise_lfsr, noise_out;
    int env_cnt, env_step, env_hold, env_alt, env_att;
    int div;                    /* CPU clocks to the next step of the counters (32: 250 kHz) */
    int out;                    /* the mixed output, 0..3*15 */
} psg_t;
void psg_reset(psg_t *p);
void psg_tick(psg_t *p);
uint8_t psg_read(psg_t *p);
void psg_write_sel(psg_t *p, uint8_t v);
void psg_write_data(psg_t *p, uint8_t v);

/* ---- DMA chip and WD1772 with two drives (model/st_fdc.c) ---- */
typedef struct {
    FILE *f; long size;
    int tracks, sides, spt;
    int track;                  /* where the head is */
    int present, wprot;
} drive_t;

typedef struct {
    /* WD1772 */
    uint8_t status, track, sector, data, cmd;
    int busy;                   /* clocks until the command completes */
    int dir;                    /* last step direction (+1 in) */
    int motor;                  /* clocks of motor left */
    int irq;                    /* INTRQ */
    int phase, steps_left;
    /* DMA chip */
    uint16_t mode;
    uint32_t addr;
    int count;                  /* sector count register */
    int dma_err;
    uint8_t buf[512];
    /* the drives, side and select from the PSG's port A */
    drive_t drv[2];
    int sel, side;
    uint32_t cpu_hz;
    /* the RAM the DMA writes and reads (the machine's) */
    void *ctx;
    void (*ram_write)(void *ctx, uint32_t addr, uint8_t v);
    uint8_t (*ram_read)(void *ctx, uint32_t addr);
} fdc_t;
void fdc_reset(fdc_t *f, uint32_t cpu_hz);
int  fdc_insert(fdc_t *f, int drive, const char *path);
void fdc_select(fdc_t *f, uint8_t porta);       /* the PSG's port A */
void fdc_tick(fdc_t *f);
uint16_t dma_read(fdc_t *f, int reg);           /* reg: 0x04 data, 0x06 status, 0x09/0x0b/0x0d address */
void dma_write(fdc_t *f, int reg, uint16_t v);

#endif
