/* mach68 -- the ST's DMA chip, its WD1772 floppy controller, and two 3.5"
 * drives that read and write sector images (.ST files).
 *
 * The 1772's commands: restore, seek, step (in, out), read and write sector
 * (single and multiple), read address, write track (accepted, the data
 * ignored), read track (not served), force interrupt; its status bits for
 * type I and type II/III commands; motor on and spin-up (six index pulses),
 * the step rates, head settling. A drive that is not connected never shows
 * track 0, so a restore gives up after 255 steps, which is how software finds
 * there is no drive. A drive without a disk never shows an index pulse, so a
 * read waits until software forces an interrupt.
 *
 * The DMA chip moves whole sectors between the controller and RAM when a
 * sector completes (the chip does it 16 bytes at a time as they come; the
 * gateware will). Its sector count, address and status registers are as the
 * chip's.
 *
 * Timing here is the controller's and the drive's at the level of commands
 * (steps, settling, rotation, 32 µs a byte), not cycle by cycle.
 *
 * Sources: WD1772-DS (the WD177X data sheet: commands, flags, status bits,
 * step rates, spin-up); ST-HW (the DMA chip's registers and its mode bits,
 * port A's drive and side select).
 */
#include <string.h>
#include "st_chips.h"

#define MS(f, n) ((int)((uint64_t)(f)->cpu_hz * (n) / 1000))
static const int step_ms[4] = { 6, 12, 2, 3 };

enum { S_BUSY = 1, S_INDEX = 2, S_DRQ = 2, S_TR00 = 4, S_LOST = 4, S_CRC = 8, S_SEEKERR = 16, S_RNF = 16,
       S_SPINUP = 32, S_WPROT = 64, S_MOTOR = 128 };

enum { P_IDLE, P_SPINUP, P_STEP, P_SETTLE, P_SECTOR, P_DONE_WAIT, P_HANG };

void fdc_reset(fdc_t *f, uint32_t cpu_hz)
{
    drive_t d0 = f->drv[0], d1 = f->drv[1];
    void *ctx = f->ctx; void (*w)(void *, uint32_t, uint8_t) = f->ram_write; uint8_t (*r)(void *, uint32_t) = f->ram_read;
    memset(f, 0, sizeof *f);
    f->drv[0] = d0; f->drv[1] = d1; f->ctx = ctx; f->ram_write = w; f->ram_read = r;
    f->cpu_hz = cpu_hz;
    f->sel = -1;
    f->dir = 1;
}

int fdc_insert(fdc_t *f, int n, const char *path)
{
    drive_t *d = &f->drv[n];
    d->present = 1;
    if (d->f) { fclose(d->f); d->f = 0; }
    if (!path) return 0;
    d->f = fopen(path, "r+b");
    if (!d->f) { d->f = fopen(path, "rb"); d->wprot = 1; }
    if (!d->f) return -1;
    fseek(d->f, 0, SEEK_END); d->size = ftell(d->f);
    /* geometry from the boot sector's BPB, else from the size */
    uint8_t bs[32] = { 0 };
    fseek(d->f, 0, SEEK_SET); if (fread(bs, 1, 32, d->f) != 32) memset(bs, 0, 32);
    int spt = bs[24] | bs[25] << 8, sides = bs[26] | bs[27] << 8;
    if (spt < 8 || spt > 11 || sides < 1 || sides > 2) {
        sides = d->size > 400 * 1024 ? 2 : 1;
        spt = 9;
        if (d->size == 80L * 2 * 10 * 512 || d->size == 80L * 10 * 512) spt = 10;
    }
    d->spt = spt; d->sides = sides;
    d->tracks = (int)(d->size / (512L * spt * sides));
    return 0;
}

void fdc_select(fdc_t *f, uint8_t porta)
{
    f->side = (porta & 1) ? 0 : 1;          /* side select is active low */
    f->sel = !(porta & 2) ? 0 : !(porta & 4) ? 1 : -1;
}

static drive_t *cur(fdc_t *f) { return f->sel >= 0 && f->drv[f->sel].present ? &f->drv[f->sel] : 0; }
static int has_disk(fdc_t *f) { drive_t *d = cur(f); return d && d->f; }

static long offset(fdc_t *f, int track, int side, int sector)
{
    drive_t *d = cur(f);
    if (!d || !d->f || track >= d->tracks || side >= d->sides || sector < 1 || sector > d->spt) return -1;
    return ((long)(track * d->sides + side) * d->spt + (sector - 1)) * 512;
}

static void finish(fdc_t *f, uint8_t flags)
{
    f->status = (f->status & S_MOTOR) | flags;
    f->busy = 0; f->phase = P_IDLE;
    f->irq = 1;
    f->motor = MS(f, 2000);                 /* ten revolutions of idle before the motor stops */
}

static uint8_t type1_flags(fdc_t *f)
{
    drive_t *d = cur(f);
    uint8_t s = S_SPINUP;
    if (d && d->track == 0) s |= S_TR00;
    if (d && d->wprot) s |= S_WPROT;
    return s;
}

/* the sector the controller is on: read or write it, through the DMA */
static void do_sector(fdc_t *f)
{
    int write = (f->cmd & 0xe0) == 0xa0;
    drive_t *d = cur(f);
    long off = offset(f, f->track, f->side, f->sector);
    if (off < 0 || !d || d->track != f->track) { finish(f, S_RNF); return; }
    if (write) {
        if (d->wprot) { finish(f, S_WPROT); return; }
        if (f->count > 0) {
            for (int i = 0; i < 512; i++) f->buf[i] = f->ram_read(f->ctx, f->addr + i);
            f->addr = (f->addr + 512) & 0xffffff; f->count--;
            fseek(d->f, off, SEEK_SET); fwrite(f->buf, 1, 512, d->f); fflush(d->f);
        } else { finish(f, S_LOST); return; }
    } else {
        fseek(d->f, off, SEEK_SET);
        if (fread(f->buf, 1, 512, d->f) != 512) memset(f->buf, 0, 512);
        if (f->count > 0) {
            for (int i = 0; i < 512; i++) f->ram_write(f->ctx, f->addr + i, f->buf[i]);
            f->addr = (f->addr + 512) & 0xffffff; f->count--;
        }
    }
    if ((f->cmd & 0x10) && f->sector < d->spt) {     /* multiple sectors */
        f->sector++;
        f->busy = MS(f, 200) / d->spt;
        return;
    }
    finish(f, 0);
}

static void command(fdc_t *f, uint8_t c)
{
    f->irq = 0;
    if ((c & 0xf0) == 0xd0) {                   /* force interrupt */
        int was = f->status & S_BUSY;
        f->busy = 0; f->phase = P_IDLE;
        f->status &= ~S_BUSY;
        if (!was) f->status = (f->status & S_MOTOR) | type1_flags(f);
        if (c & 0x0f) f->irq = 1;
        return;
    }
    if (f->status & S_BUSY) return;             /* ignored while busy */
    f->cmd = c;
    f->status = (f->status & S_MOTOR) | S_BUSY;
    int spin = !(c & 0x08) && !(f->status & S_MOTOR);
    f->status |= S_MOTOR;
    f->motor = MS(f, 2000);
    if (spin) { f->phase = P_SPINUP; f->busy = has_disk(f) ? MS(f, 1000) : -1; }  /* six index pulses; none without a disk */
    else { f->phase = P_SPINUP; f->busy = 1; }
    f->steps_left = 255;
}

static void step(fdc_t *f)
{
    drive_t *d = cur(f);
    if (d) {
        d->track += f->dir;
        if (d->track < 0) d->track = 0;
        if (d->track > 83) d->track = 83;
    }
}

/* the next phase of the command in hand */
static void advance(fdc_t *f)
{
    uint8_t c = f->cmd;
    int t = c >> 4;
    drive_t *d = cur(f);
    if (f->phase == P_SPINUP) {
        if (t >= 8) {                           /* type II, III */
            f->phase = P_SETTLE;
            f->busy = (c & 0x04) ? MS(f, 15) : 1;
            return;
        }
        f->phase = P_STEP;
        if (t == 0) { f->track = 0xff; f->data = 0; }       /* restore */
        if (t == 2 || t == 3) { f->busy = 1; f->phase = P_STEP; }
        if (t == 4 || t == 5) f->dir = 1;
        if (t == 6 || t == 7) f->dir = -1;
        f->busy = 1;
        return;
    }
    if (f->phase == P_STEP) {
        int rate = MS(f, step_ms[c & 3]);
        if (t == 0) {                           /* restore: out until track 0, at most 255 steps */
            if (d && d->track == 0) { f->track = 0; goto verify; }
            if (f->steps_left-- == 0) { finish(f, type1_flags(f) | S_SEEKERR); return; }
            f->dir = -1; step(f); f->busy = rate; return;
        }
        if (t == 1) {                           /* seek */
            if (f->track == f->data) goto verify;
            f->dir = f->data > f->track ? 1 : -1;
            f->track += f->dir; step(f); f->busy = rate; return;
        }
        /* step, step in, step out: one step, the track register if u */
        if (f->steps_left == 255) {
            f->steps_left = 0;
            if (c & 0x10) f->track += f->dir;
            if (!(f->dir < 0 && d && d->track == 0)) step(f);
            f->busy = rate; return;
        }
        goto verify;
verify:
        if (c & 0x04) {                         /* verify: an ID with this track must pass under the head */
            if (!has_disk(f) || d->track != f->track) { f->phase = P_DONE_WAIT; f->busy = MS(f, 1000); f->data = 0xff; return; }
            f->phase = P_DONE_WAIT; f->busy = MS(f, 15 + 100); f->data = 0; return;
        }
        finish(f, type1_flags(f));
        return;
    }
    if (f->phase == P_DONE_WAIT) {              /* the end of a verify */
        finish(f, type1_flags(f) | (f->data == 0xff ? S_SEEKERR : 0));
        return;
    }
    if (f->phase == P_SETTLE) {
        if (!has_disk(f)) { f->phase = P_HANG; f->busy = -1; return; }
        if (t == 0xd) return;
        if ((c & 0xf0) == 0xf0) { f->phase = P_SECTOR; f->busy = MS(f, 200); return; }    /* write track: a revolution */
        if ((c & 0xf0) == 0xe0) { f->phase = P_SECTOR; f->busy = MS(f, 200); return; }    /* read track */
        f->phase = P_SECTOR;
        f->busy = MS(f, 100) + MS(f, 16);       /* half a revolution, then 512 bytes at 32 µs */
        return;
    }
    if (f->phase == P_SECTOR) {
        if ((c & 0xe0) == 0x80 || (c & 0xe0) == 0xa0) { do_sector(f); return; }
        if ((c & 0xf0) == 0xc0) {               /* read address: six bytes */
            uint8_t id[6] = { (uint8_t)(d ? d->track : 0), (uint8_t)f->side, 1, 2, 0, 0 };
            for (int i = 0; i < 6; i++) if (f->count > 0) f->ram_write(f->ctx, f->addr + i, id[i]);
            f->sector = id[0];
            finish(f, 0); return;
        }
        if ((c & 0xf0) == 0xf0 && d && d->wprot) { finish(f, S_WPROT); return; }
        finish(f, 0);                           /* write track: the format's data are not kept; read track: nothing */
        return;
    }
}

void fdc_tick(fdc_t *f)
{
    if (f->motor && !(f->status & S_BUSY) && --f->motor == 0) f->status &= ~S_MOTOR;
    if (f->busy > 0 && --f->busy == 0) advance(f);
}

/* ---------------------------------------------------------------- the DMA chip */

uint16_t dma_read(fdc_t *f, int reg)
{
    switch (reg) {
    case 0x04:
        if (f->mode & 0x10) return f->count;
        if (f->mode & 0x08) return 0xff;        /* the ACSI bus: nothing answers yet */
        switch ((f->mode >> 1) & 3) {
        case 0: f->irq = 0; {
            uint8_t s = f->status;
            if (!(f->status & S_BUSY) && (f->cmd & 0x80) == 0) {   /* type I: index, track 0, write protect now */
                drive_t *d = cur(f);
                s &= ~(S_TR00 | S_INDEX | S_WPROT);
                if (d && d->track == 0) s |= S_TR00;
                if (d && d->wprot) s |= S_WPROT;
            }
            return s; }
        case 1: return f->track;
        case 2: return f->sector;
        default: return f->data;
        }
    case 0x06: return (f->dma_err ? 0 : 1) | (f->count ? 2 : 0);
    case 0x09: return (f->addr >> 16) & 0xff;
    case 0x0b: return (f->addr >> 8) & 0xff;
    case 0x0d: return f->addr & 0xff;
    }
    return 0xffff;
}

void dma_write(fdc_t *f, int reg, uint16_t v)
{
    switch (reg) {
    case 0x04:
        if (f->mode & 0x10) { f->count = v & 0xff; return; }
        if (f->mode & 0x08) return;
        switch ((f->mode >> 1) & 3) {
        case 0: command(f, v); break;
        case 1: if (!(f->status & S_BUSY)) f->track = v; break;
        case 2: if (!(f->status & S_BUSY)) f->sector = v; break;
        default: f->data = v; break;
        }
        return;
    case 0x06:
        if ((v ^ f->mode) & 0x100) { f->dma_err = 0; f->count = 0; }  /* toggling the direction resets the DMA */
        f->mode = v;
        return;
    case 0x09: f->addr = (f->addr & 0x00ffff) | (v & 0x3f) << 16; return;
    case 0x0b: f->addr = (f->addr & 0xff00ff) | (v & 0xff) << 8; return;
    case 0x0d: f->addr = (f->addr & 0xffff00) | (v & 0xfe); return;
    }
}
