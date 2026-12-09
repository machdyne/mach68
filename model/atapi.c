/* mach68 -- an ATAPI CD-ROM drive's answers (model/atapi.h).
 *
 * Commands: TEST UNIT READY, REQUEST SENSE, INQUIRY, START STOP UNIT, PREVENT ALLOW MEDIUM REMOVAL, READ
 * CAPACITY, READ(10), READ(12), SEEK, READ TOC (format 0), READ SUB-CHANNEL (no audio playing), MODE SENSE
 * (6 and 10: an empty header, or the capabilities page), GET CONFIGURATION (the profile: CD-ROM), GET EVENT
 * STATUS NOTIFICATION (nothing changed), READ DISC INFORMATION, MECHANISM STATUS, SET CD SPEED; any other is
 * ILLEGAL REQUEST, INVALID COMMAND OPERATION CODE. A read past the disc's end is ILLEGAL REQUEST, LOGICAL
 * BLOCK ADDRESS OUT OF RANGE; a sector the image cannot give, MEDIUM ERROR. No disc: NOT READY, MEDIUM NOT
 * PRESENT.
 *
 * Written for mach68 from the standards named in atapi.h; nothing in it is taken from another drive's or
 * emulator's code.
 */
#include <string.h>
#include "atapi.h"

static uint32_t be32(const uint8_t *p) { return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3]; }
static void put32(uint8_t *p, uint32_t v) { p[0] = v >> 24; p[1] = v >> 16; p[2] = v >> 8; p[3] = v; }
static void put16(uint8_t *p, uint32_t v) { p[0] = v >> 8; p[1] = v; }

static int check(atapi_t *d, uint8_t key, uint8_t asc, uint8_t ascq)
{
    d->sense_key = key; d->asc = asc; d->ascq = ascq;
    d->total = 0; d->reading = 0;
    return key;
}

/* small data: at most the allocation length the packet gave */
static int reply(atapi_t *d, int len, int alloc)
{
    d->small_len = (uint16_t)(len < alloc ? len : alloc);
    d->small_pos = 0;
    d->total = d->small_len;
    d->reading = 0;
    d->sense_key = d->asc = d->ascq = 0;
    return 0;
}

/* the MSF of an LBA (the TOC's MSF form; 150 frames before LBA 0) */
static void msf(uint8_t *p, uint32_t lba)
{
    lba += 150;
    p[0] = 0; p[1] = (uint8_t)(lba / (60 * 75)); p[2] = (uint8_t)(lba / 75 % 60); p[3] = (uint8_t)(lba % 75);
}

int atapi_packet(atapi_t *d, const uint8_t c[12])
{
    uint8_t *s = d->small;
    memset(s, 0, sizeof d->small);
    d->total = 0; d->reading = 0;
    switch (c[0]) {
    case 0x03: {                                                    /* REQUEST SENSE */
        s[0] = 0x70; s[2] = d->sense_key; s[7] = 10; s[12] = d->asc; s[13] = d->ascq;
        int r = reply(d, 18, c[4]);
        return r;
    }
    case 0x12:                                                      /* INQUIRY */
        if (c[1] & 1) return check(d, 5, 0x24, 0);                  /* (vital product data: none) */
        s[0] = 0x05; s[1] = 0x80; s[2] = 0x00; s[3] = 0x21; s[4] = 31;
        memcpy(s + 8, "MACH68  ", 8); memcpy(s + 16, "CD-ROM DRIVE    ", 16); memcpy(s + 32, "1.0 ", 4);
        return reply(d, 36, c[4]);
    case 0x1a:                                                      /* MODE SENSE (6) */
    case 0x5a: {                                                    /* MODE SENSE (10) */
        int ten = c[0] == 0x5a, h = ten ? 8 : 4, page = c[2] & 0x3f, n = h;
        if (page == 0x2a || page == 0x3f) {                         /* the CD capabilities page */
            uint8_t *p = s + h;
            p[0] = 0x2a; p[1] = 18; p[2] = 0x01; p[4] = 0x00; p[6] = 0x29; p[7] = 0x03;
            put16(p + 8, 706); put16(p + 12, 2); put16(p + 14, 706);
            n += 20;
        } else if (page != 0) return check(d, 5, 0x24, 0);
        if (ten) { put16(s, n - 2); s[2] = 0x01; }                  /* (medium type: a data CD) */
        else { s[0] = (uint8_t)(n - 1); s[1] = 0x01; }
        return reply(d, n, ten ? (c[7] << 8 | c[8]) : c[4]);
    }
    case 0x46: {                                                    /* GET CONFIGURATION: the current profile */
        put32(s, 12 - 4 + 4); put16(s + 6, d->sectors ? 0x0008 : 0x0000);
        put16(s + 8, 0x0000); s[10] = 0x03; s[11] = 4;              /* the profile list feature */
        put16(s + 12, 0x0008); s[14] = d->sectors ? 1 : 0;
        put32(s, 16 - 4);
        return reply(d, 16, c[7] << 8 | c[8]);
    }
    case 0x4a:                                                      /* GET EVENT STATUS NOTIFICATION */
        if (!(c[1] & 1)) return check(d, 5, 0x24, 0);               /* (polled only) */
        put16(s, 6); s[2] = 0x04; s[3] = 0x10;                      /* the media class: no change */
        s[5] = d->sectors ? 0x02 : 0x00;
        return reply(d, 8, c[7] << 8 | c[8]);
    case 0xbd:                                                      /* MECHANISM STATUS */
        return reply(d, 8, c[8] << 8 | c[9]);
    case 0x1b: case 0x1e: case 0xbb: case 0x2b:                     /* START STOP, PREVENT ALLOW, SET SPEED, SEEK */
        d->sense_key = d->asc = d->ascq = 0;
        return 0;
    default:
        break;
    }
    /* the rest need a disc */
    if (!d->sectors) return check(d, 2, 0x3a, 0);
    switch (c[0]) {
    case 0x00:                                                      /* TEST UNIT READY */
        d->sense_key = d->asc = d->ascq = 0;
        return 0;
    case 0x25:                                                      /* READ CAPACITY */
        put32(s, d->sectors - 1); put32(s + 4, 2048);
        return reply(d, 8, 8);
    case 0x28: case 0xa8: {                                         /* READ (10), READ (12) */
        uint32_t lba = be32(c + 2), n = c[0] == 0x28 ? (uint32_t)(c[7] << 8 | c[8]) : be32(c + 6);
        if (lba > d->sectors || n > d->sectors - lba) return check(d, 5, 0x21, 0);
        d->lba = lba; d->reading = 1; d->total = n * 2048;
        d->sense_key = d->asc = d->ascq = 0;
        return 0;
    }
    case 0x43: {                                                    /* READ TOC */
        int fmt = (c[2] & 0x0f) ? (c[2] & 0x0f) : (c[9] >> 6), time = c[1] & 2;
        if (fmt == 1) {                                             /* the first session: track 1 */
            put16(s, 10); s[2] = 1; s[3] = 1;
            s[5] = 0x14; s[6] = 1;
            if (time) msf(s + 8, 0); else put32(s + 8, 0);
            return reply(d, 12, c[7] << 8 | c[8]);
        }
        if (fmt != 0) return check(d, 5, 0x24, 0);
        /* track 1 (data), then the lead-out */
        put16(s, 2 + 8 * 2); s[2] = 1; s[3] = 1;
        s[5] = 0x14; s[6] = 1;
        if (time) msf(s + 8, 0); else put32(s + 8, 0);
        s[13] = 0x14; s[14] = 0xaa;
        if (time) msf(s + 16, d->sectors); else put32(s + 16, d->sectors);
        return reply(d, 20, c[7] << 8 | c[8]);
    }
    case 0x42:                                                      /* READ SUB-CHANNEL: no audio */
        s[1] = 0x15; put16(s + 2, 0);
        return reply(d, 4, c[7] << 8 | c[8]);
    case 0x51:                                                      /* READ DISC INFORMATION */
        put16(s, 32); s[2] = 0x0e; s[3] = 1; s[4] = 1; s[5] = 1; s[6] = 1; s[8] = 0x00;
        put32(s + 16, 0xffffffffu); put32(s + 20, 0xffffffffu);
        return reply(d, 34, c[7] << 8 | c[8]);
    default:
        return check(d, 5, 0x20, 0);
    }
}

int atapi_block(atapi_t *d, uint8_t *buf, int max)
{
    if (!d->total) return 0;
    if (!d->reading) {
        int n = d->small_len - d->small_pos;
        if (n > max) n = max & ~1;
        memcpy(buf, d->small + d->small_pos, (size_t)n);
        if (n & 1) buf[n++] = 0;                                    /* (an odd length padded) */
        d->small_pos = (uint16_t)(d->small_pos + n);
        d->total = d->total > (uint32_t)n ? d->total - (uint32_t)n : 0;
        return n;
    }
    /* whole sectors: as many as fit (the drive's buffer holds one) */
    if (max < 2048) return 0;
    if (d->read_sector(d->ctx, d->lba, buf)) { check(d, 3, 0x11, 0); return -1; }
    d->lba++; d->total -= 2048;
    return 2048;
}

/* a string field: characters in pairs, the first of each pair in the word's high byte */
static void idstr(uint8_t *w, int words, const char *s)
{
    for (int i = 0; i < words * 2; i++) {
        char ch = *s ? *s++ : ' ';
        w[i ^ 1] = (uint8_t)ch;                                     /* (the bytes: low byte first) */
    }
}
static void idw(uint8_t *b, int word, uint16_t v) { b[2 * word] = (uint8_t)v; b[2 * word + 1] = (uint8_t)(v >> 8); }

void atapi_identify(uint8_t b[512])
{
    memset(b, 0, 512);
    idw(b, 0, 0x85c0);          /* ATAPI, CD-ROM, removable, 50 us to DRQ, 12-byte packets */
    idstr(b + 20, 10, "MACH68-0001");
    idstr(b + 46, 4, "1.0");
    idstr(b + 54, 20, "MACH68 ATAPI CD-ROM");
    idw(b, 49, 0x0200);         /* LBA (no DMA) */
    idw(b, 53, 0x0002);         /* words 64-70 valid */
    idw(b, 64, 0x0003);         /* PIO modes 3 and 4 */
    idw(b, 65, 120); idw(b, 66, 120); idw(b, 67, 120); idw(b, 68, 120);
    idw(b, 71, 0); idw(b, 72, 0);
    idw(b, 80, 0x0030);         /* ATA/ATAPI-4 and -5 */
    idw(b, 82, 0x4214);         /* PACKET, removable media, power management (feature sets) */
    idw(b, 85, 0x4214);
    idw(b, 126, 0);
}
