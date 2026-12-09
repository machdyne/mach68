/* mach68 -- the A600/A1200's Gayle IDE port with an ATAPI CD-ROM drive on it, for the A500 model as a
 * setting (model/amiga.h: cfg.ide). The drive's answers are model/atapi.c's; this is the ATA side: the
 * registers, the phases, the interrupt, and the time each step takes, in CCKs, the same in the gateware
 * (rtl/amiga/amiga_ide.v).
 *
 * The port (as AmigaOS's and AROS's drivers use it):
 *   $DA0000 + 4n   the drive's registers n = 0..7 (A12 = 0: CS0; A12 = 1, $DA1000 + 4n: CS1, of which
 *                  n = 6 is the alternate status and device control); the byte registers on the high byte
 *                  (an even address), the data register a word: the drive's byte stream in order, the
 *                  first byte of each pair in the high byte (the Amiga's wiring)
 *   $DA2000-$DA3FFF  the same again: the shadow bank, which AmigaOS's and AROS's drivers use for the data
 *                  register (16- and 32-bit transfers)
 *   $DA8000        Gayle's status: bit 7 the drive's interrupt line
 *   $DA9000        Gayle's interrupt requests: bit 7 set as the drive's line rises; writing clears the bits
 *                  written 0
 *   $DAA000        Gayle's interrupt enables: bit 7 the drive's (it then interrupts at level 2, PORTS)
 *   $DAB000        Gayle's configuration (kept, unused)
 *   $DE1000        Gayle's ID: a write starts it again; each read gives the next bit of $D0 in bit 7
 * One drive, the master; the slave's registers read as no drive.
 *
 * The drive (ATA/ATAPI-5's PACKET protocol, PIO): a command (PACKET, IDENTIFY PACKET DEVICE, IDENTIFY
 * DEVICE: aborted with the ATAPI signature, DEVICE RESET and EXECUTE DEVICE DIAGNOSTIC: the signature again,
 * SET FEATURES and the power commands: done) makes
 * it busy for IDE_T_CMD CCKs; then for PACKET it asks for the packet (DRQ, interrupt reason C/D); the
 * packet's six words written, it is busy (IDE_T_PKT, or IDE_T_SEC for a read), then each block of data is
 * offered (DRQ, interrupt reason I/O, the byte count in the cylinder registers; an interrupt), and after the
 * last the status (interrupt reason I/O and C/D; an interrupt). A read sends a sector a block, busy IDE_T_SEC
 * before each.
 *
 * Sources: ATA/ATAPI-5 (T13/1321D); the register map as AROS's gayle_ata.hidd and Linux's and NetBSD's
 * drivers use it (docs/amiga.md).
 */
#include <string.h>
#include <stdlib.h>
#include "amiga.h"

static uint32_t be16(const uint8_t *p) { return (uint32_t)p[0] << 8 | p[1]; }

void ide_reset(ide_t *e)
{
    /* the drive's registers and state (not Gayle's, nor the disc's) */
    uint8_t ctl = e->devctl;
    e->st = IDE_IDLE; e->act = 0; e->timer = 0; e->intrq = 0; e->limit = 0; e->ident = 0;
    e->words = e->pos = 0; e->more = e->reading = 0;
    memset(e->pkt, 0, sizeof e->pkt);
    e->feat = 0; e->devhead = 0; e->status = 0;
    e->devctl = ctl & 2;
    /* the ATAPI signature */
    e->cnt = 0x01; e->sec = 0x01; e->cyl_lo = 0x14; e->cyl_hi = 0xeb;
    e->err = 0x01;
}

/* the drive's interrupt line, and Gayle's request on its rising edge */
static void irq(amiga_t *a, int on)
{
    ide_t *e = &a->ide;
    int was = e->intrq && !(e->devctl & 2);
    e->intrq = on;
    int now = e->intrq && !(e->devctl & 2);
    if (now && !was) e->g_intreq |= 0x80;
}

/* the next block: from the drive's answers into the buffer, offered with DRQ (and an interrupt) */
static void offer(amiga_t *a)
{
    ide_t *e = &a->ide;
    int limit = e->limit ? e->limit : 0xfffe;
    if (limit > 2048) limit = 2048;
    int n = atapi_block(&e->atapi, e->buf, e->atapi.reading ? 2048 : (limit & ~1));
    if (n < 0) { e->st = IDE_IDLE; e->status = 0x41; e->err = (uint8_t)(e->atapi.sense_key << 4); e->cnt = 0x03; irq(a, 1); return; }
    e->words = (n + 1) / 2; e->pos = 0;
    e->more = e->atapi.total != 0; e->reading = e->atapi.reading;
    e->cyl_lo = (uint8_t)n; e->cyl_hi = (uint8_t)(n >> 8);
    e->cnt = 0x02;                                                  /* I/O: to the host */
    e->st = IDE_DIN; e->status = 0x48;                              /* DRDY, DRQ */
    irq(a, 1);
}

/* the end of a command: its status, an interrupt */
static void finish(amiga_t *a, int check)
{
    ide_t *e = &a->ide;
    e->st = IDE_IDLE;
    e->cnt = 0x03;                                                  /* I/O and C/D: the status */
    if (check) { e->status = 0x41; e->err = (uint8_t)(check << 4) | 0x04; }
    else { e->status = 0x40; e->err = 0; }
    irq(a, 1);
}

/* the drive's work after it has been busy */
static void act(amiga_t *a)
{
    ide_t *e = &a->ide;
    switch (e->act) {
    case IDE_A_PKTDRQ:                                              /* ask for the packet */
        e->st = IDE_PKT; e->status = 0x48; e->cnt = 0x01; e->pos = 0; e->words = 6;
        break;
    case IDE_A_IDENT:                                               /* IDENTIFY PACKET DEVICE's data */
        atapi_identify(e->buf);
        e->words = 256; e->pos = 0; e->st = IDE_DIN; e->status = 0x48; e->ident = 1;
        irq(a, 1);
        break;
    case IDE_A_EXEC: {                                              /* the packet's command */
        int r = atapi_packet(&e->atapi, e->pkt);
        if (r) finish(a, r);
        else if (e->atapi.total) offer(a);
        else finish(a, 0);
        break;
    }
    case IDE_A_BLOCK: offer(a); break;
    case IDE_A_DONE: finish(a, 0); break;
    case IDE_A_ABORT:                                               /* IDENTIFY DEVICE: not an ATA disk */
        e->st = IDE_IDLE; e->status = 0x41; e->err = 0x04;
        e->cnt = 0x01; e->sec = 0x01; e->cyl_lo = 0x14; e->cyl_hi = 0xeb;
        irq(a, 1);
        break;
    case IDE_A_RESET:
        ide_reset(e); e->status = 0x00;
        break;
    case IDE_A_DIAG:                                                /* the signature; device 0 passed, no device 1 */
        ide_reset(e); e->status = 0x00;
        irq(a, 1);
        break;
    }
}

static void busy(ide_t *e, int act, int t) { e->st = IDE_BUSY; e->status = 0x80; e->act = act; e->timer = t; }

/* one CCK */
void ide_cck(amiga_t *a)
{
    ide_t *e = &a->ide;
    if (e->st == IDE_BUSY && --e->timer <= 0) act(a);
}

static void command(amiga_t *a, uint8_t c)
{
    ide_t *e = &a->ide;
    if (e->devhead & 0x10) return;                                  /* (the slave: none) */
    if (e->st == IDE_BUSY && c != 0x08) return;
    irq(a, 0);
    switch (c) {
    case 0xa0: e->limit = e->cyl_lo | e->cyl_hi << 8; busy(e, IDE_A_PKTDRQ, IDE_T_CMD); break;
    case 0xa1: busy(e, IDE_A_IDENT, IDE_T_PKT); break;
    case 0xec: busy(e, IDE_A_ABORT, IDE_T_CMD); break;
    case 0x08: busy(e, IDE_A_RESET, IDE_T_CMD); break;
    case 0x90: busy(e, IDE_A_DIAG, IDE_T_CMD); break;
    case 0xef: case 0xe0: case 0xe1: case 0xe2: case 0xe3: case 0xe5: case 0xe6: case 0x00:
        busy(e, IDE_A_DONE, IDE_T_CMD); break;
    default:
        e->st = IDE_IDLE; e->status = 0x41; e->err = 0x04; irq(a, 1);
        break;
    }
}

/* the host's word read from the data register */
static uint16_t data_rd(amiga_t *a)
{
    ide_t *e = &a->ide;
    if (e->st != IDE_DIN) return 0xffff;
    uint16_t w = (uint16_t)(e->buf[2 * e->pos] << 8 | e->buf[2 * e->pos + 1]);
    if (++e->pos >= e->words) {
        if (e->ident) { e->ident = 0; e->st = IDE_IDLE; e->status = 0x40; }
        else if (e->more) busy(e, IDE_A_BLOCK, e->reading ? IDE_T_SEC : IDE_T_PKT);
        else busy(e, IDE_A_DONE, IDE_T_CMD);
    }
    return w;
}

static void data_wr(amiga_t *a, uint16_t w)
{
    ide_t *e = &a->ide;
    if (e->st != IDE_PKT) return;
    e->pkt[2 * e->pos] = (uint8_t)(w >> 8); e->pkt[2 * e->pos + 1] = (uint8_t)w;
    if (++e->pos >= 6) {
        int rd = e->pkt[0] == 0x28 || e->pkt[0] == 0xa8;
        busy(e, IDE_A_EXEC, rd ? IDE_T_SEC : IDE_T_PKT);
    }
}

/* a register of the port, as the 68000 reads it (a word: the byte registers on the high byte) */
static int dbg = -1;
static uint16_t ide_read1(amiga_t *a, uint32_t addr, int uds, int lds);
uint16_t ide_read(amiga_t *a, uint32_t addr, int uds, int lds)
{
    if (dbg < 0) dbg = getenv("AMIGA_IDEDBG") != 0;
    uint16_t v = ide_read1(a, addr, uds, lds);
    if (dbg && (addr & 0xfff) != 0) fprintf(stderr, "ide: rd %06x -> %04x (st %d status %02x) frame %llu\n", addr, v, a->ide.st, a->ide.status, (unsigned long long)a->frames);
    return v;
}
static uint16_t ide_read1(amiga_t *a, uint32_t addr, int uds, int lds)
{
    ide_t *e = &a->ide;
    (void)lds;
    if ((addr & 0xff0000) == 0xde0000) {                            /* Gayle's ID */
        uint16_t v = (uint16_t)(((0xd0 << e->g_idn) & 0x80) ? 0x8080 : 0x0000);
        if (e->g_idn < 8) e->g_idn++;
        return v;
    }
    if (addr >= 0xda8000) {
        uint8_t v;
        switch (addr >> 12 & 7) {
        case 0: v = (uint8_t)(e->intrq && !(e->devctl & 2) ? 0x80 : 0x00); break;
        case 1: v = e->g_intreq; break;
        case 2: v = e->g_inten; break;
        default: v = e->g_config; break;
        }
        return (uint16_t)(v << 8 | v);
    }
    int r = addr >> 2 & 7, cs1 = addr >> 12 & 1;
    if (!cs1 && r == 0) return uds ? data_rd(a) : 0xffff;
    uint8_t v;
    if (e->devhead & 0x10) v = r == 6 ? e->devhead : 0x00;          /* the slave: none */
    else if (cs1) v = r == 6 ? e->status : 0xff;                    /* the alternate status */
    else switch (r) {
        case 1: v = e->err; break;
        case 2: v = e->cnt; break;
        case 3: v = e->sec; break;
        case 4: v = e->cyl_lo; break;
        case 5: v = e->cyl_hi; break;
        case 6: v = e->devhead; break;
        default: v = e->status; irq(a, 0); break;               /* reading the status: the interrupt off */
    }
    return (uint16_t)(v << 8 | v);
}

void ide_write(amiga_t *a, uint32_t addr, int uds, int lds, uint16_t data)
{
    ide_t *e = &a->ide;
    if (dbg < 0) dbg = getenv("AMIGA_IDEDBG") != 0;
    if (dbg) fprintf(stderr, "ide: wr %06x <- %04x (%d%d) st %d frame %llu\n", addr, data, uds, lds, e->st, (unsigned long long)a->frames);
    uint8_t v = uds ? (uint8_t)(data >> 8) : (uint8_t)data;
    (void)lds;
    if ((addr & 0xff0000) == 0xde0000) { e->g_idn = 0; return; }
    if (addr >= 0xda8000) {
        switch (addr >> 12 & 7) {
        case 1: e->g_intreq &= v; break;
        case 2: e->g_inten = v; break;
        case 3: e->g_config = v; break;
        default: break;
        }
        return;
    }
    int r = addr >> 2 & 7, cs1 = addr >> 12 & 1;
    if (cs1) {
        if (r == 6) {                                               /* device control: nIEN, SRST */
            int was = e->intrq && !(e->devctl & 2);
            if ((e->devctl & 4) && !(v & 4)) { e->devctl = v; busy(e, IDE_A_RESET, IDE_T_CMD); irq(a, 0); return; }
            e->devctl = v;
            int now = e->intrq && !(e->devctl & 2);
            if (now && !was) e->g_intreq |= 0x80;
        }
        return;
    }
    switch (r) {
    case 0: if (uds && lds) data_wr(a, data); break;
    case 1: e->feat = v; break;
    case 2: e->cnt = v; break;
    case 3: e->sec = v; break;
    case 4: e->cyl_lo = v; break;
    case 5: e->cyl_hi = v; break;
    case 6: e->devhead = v; break;
    default: command(a, v); break;
    }
}

/* the level 2 line Gayle drives */
int ide_int2(const amiga_t *a) { return (a->ide.g_intreq & a->ide.g_inten & 0x80) != 0; }

/* the disc: an ISO image's sectors from a file */
static int iso_read(void *ctx, uint32_t lba, uint8_t *buf)
{
    FILE *f = ctx;
    if (fseek(f, (long)lba * 2048, SEEK_SET) || fread(buf, 1, 2048, f) != 2048) return -1;
    return 0;
}
int ide_insert(amiga_t *a, const char *path)
{
    FILE *f = fopen(path, "rb");
    if (!f) return -1;
    fseek(f, 0, SEEK_END);
    long n = ftell(f);
    a->ide.atapi.ctx = f;
    a->ide.atapi.read_sector = iso_read;
    a->ide.atapi.sectors = (uint32_t)(n / 2048);
    (void)be16;
    return 0;
}
