/* mach68 -- the Amiga's floppy drive (DF0) and its disks: an .ADF image
 * (880 KB: 80 cylinders, 2 heads, 11 sectors of 512 bytes) made into the
 * MFM tracks the drive would read, in AmigaDOS's track format, and written
 * MFM decoded back into the image.
 *
 * The drive, as Paula and the CIAs see it: CIA B's port B drives it (/STEP,
 * DIR, /SIDE, /SEL0, /MTR latched as /SEL0 falls); CIA A's port A reads it
 * (/CHNG, /WPRO, /TK0, /RDY, only while it is selected); the index pulse
 * comes once a revolution on CIA B's /FLAG. A double-density disk turns at
 * 300 rpm with an MFM cell of 2 us: a word of 16 cells every 32 us (227
 * CPU clocks on a PAL machine), 6,334 words a track as written by AmigaDOS
 * (the rest of 200 ms a turn is gap).
 *
 * A track as AmigaDOS writes it: eleven sectors, each two words of $AAAA,
 * the sync $4489 twice, the header (format $FF, track, sector, sectors until
 * the gap) and a 16-byte label, the header's and the data's checksums (XOR of
 * the MFM longs, data bits only), and the 512 bytes: odd bits of every long
 * first, then even bits; then the gap.
 *
 * Sources: the Amiga Hardware Reference Manual (the disk controller, the
 * drive's lines, the MFM format); AmigaDOS's track and sector layout as
 * documented with trackdisk.device (Commodore's ROM Kernel Reference
 * Manual: Devices); docs/amiga.md.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "amiga.h"

#define ADF_SIZE (80 * 2 * 11 * 512)

/* ---- MFM */

static uint32_t mfm_long(uint32_t x, uint32_t *prev)
{
    x &= 0x55555555;
    uint32_t c = ~((x << 1) | (x >> 1) | ((*prev & 1) << 31)) & 0xaaaaaaaa;
    *prev = x;
    return x | c;
}

static void put_long(uint16_t *t, int *n, uint32_t v) { t[(*n)++] = v >> 16; t[(*n)++] = v; }

static void encode_track(drive_t *d, int track)
{
    uint16_t *t = d->mfm[track];
    const uint8_t *src = d->adf + (size_t)track * 11 * 512;
    int n = 0;
    uint32_t prev = 0;
    for (int s = 0; s < 11; s++) {
        t[n++] = 0xaaaa; t[n++] = 0xaaaa;
        t[n++] = 0x4489; t[n++] = 0x4489;
        prev = 1;                                   /* the sync ends in a data 1 */
        uint32_t info = 0xff000000u | (uint32_t)track << 16 | s << 8 | (11 - s);
        uint32_t hsum = 0, dsum = 0;
        uint32_t odd = info >> 1 & 0x55555555, even = info & 0x55555555;
        hsum ^= odd ^ even;
        put_long(t, &n, mfm_long(odd, &prev)); put_long(t, &n, mfm_long(even, &prev));
        for (int i = 0; i < 8; i++) put_long(t, &n, mfm_long(0, &prev));      /* the label: zeros */
        put_long(t, &n, mfm_long(hsum >> 1, &prev)); put_long(t, &n, mfm_long(hsum, &prev));
        const uint8_t *sec = src + s * 512;
        for (int i = 0; i < 128; i++) {
            uint32_t v = (uint32_t)sec[4*i] << 24 | sec[4*i+1] << 16 | sec[4*i+2] << 8 | sec[4*i+3];
            dsum ^= (v >> 1 & 0x55555555) ^ (v & 0x55555555);
        }
        put_long(t, &n, mfm_long(dsum >> 1, &prev)); put_long(t, &n, mfm_long(dsum, &prev));
        for (int half = 0; half < 2; half++)
            for (int i = 0; i < 128; i++) {
                uint32_t v = (uint32_t)sec[4*i] << 24 | sec[4*i+1] << 16 | sec[4*i+2] << 8 | sec[4*i+3];
                put_long(t, &n, mfm_long(half ? v : v >> 1, &prev));
            }
    }
    while (n < DISK_TRACK_WORDS) t[n++] = 0xaaaa;
    d->encoded[track] = 1;
}

/* written MFM back into the image: every sector found whose checksums hold */
static void decode_track(drive_t *d, int track)
{
    uint16_t *t = d->mfm[track];
    int tw = DISK_TRACK_WORDS;
#define W(i) t[((i) % tw + tw) % tw]
#define L(i) ((uint32_t)W(i) << 16 | W((i) + 1))
    for (int i = 0; i < tw; i++) {
        if (W(i) != 0x4489 || W(i + 1) != 0x4489) continue;
        int p = i + 2;
        uint32_t info = (L(p) & 0x55555555) << 1 | (L(p + 2) & 0x55555555);
        int trk = info >> 16 & 0xff, sec = info >> 8 & 0xff;
        if ((info >> 24) != 0xff || trk != track || sec > 10) continue;
        uint32_t dsum = (L(p + 24) & 0x55555555) << 1 | (L(p + 26) & 0x55555555), sum = 0;
        uint8_t buf[512];
        for (int k = 0; k < 128; k++) {
            uint32_t o = L(p + 28 + 2 * k) & 0x55555555, e = L(p + 28 + 256 + 2 * k) & 0x55555555;
            sum ^= o ^ e;
            uint32_t v = o << 1 | e;
            buf[4*k] = v >> 24; buf[4*k+1] = v >> 16; buf[4*k+2] = v >> 8; buf[4*k+3] = v;
        }
        if (sum != dsum) continue;
        memcpy(d->adf + ((size_t)track * 11 + sec) * 512, buf, 512);
        d->dirty = 1;
        i = p + 28 + 512 - 1;
    }
#undef W
#undef L
}

int disk_insert(drive_t *d, const char *path)
{
    FILE *f = fopen(path, "rb");
    if (!f) return -1;
    if (!d->adf) d->adf = malloc(ADF_SIZE);
    size_t n = fread(d->adf, 1, ADF_SIZE, f);
    fclose(f);
    if (n != ADF_SIZE) return -1;
    memset(d->encoded, 0, sizeof d->encoded);
    d->present = 1; d->chng = 0;                    /* /CHNG stays low until a step with the disk in */
    snprintf(d->path, sizeof d->path, "%s", path);
    return 0;
}

int disk_save(drive_t *d, const char *path)
{
    if (!d->adf) return -1;
    FILE *f = fopen(path, "wb");
    if (!f) return -1;
    fwrite(d->adf, 1, ADF_SIZE, f);
    fclose(f);
    return 0;
}

int disk_track(const drive_t *d) { return d->cyl * 2 + d->side; }

uint16_t disk_read_word(drive_t *d, int pos)
{
    if (!d->present || !d->motor) return 0;
    int tr = disk_track(d);
    if (tr >= 160) return 0xaaaa;
    if (d->wdirty[tr]) { decode_track(d, tr); d->wdirty[tr] = 0; }
    if (!d->encoded[tr]) encode_track(d, tr);
    return d->mfm[tr][pos];
}

void disk_write_word(drive_t *d, int pos, uint16_t w)
{
    if (!d->present || !d->motor || d->wprot) return;
    int tr = disk_track(d);
    if (tr >= 160) return;
    if (!d->encoded[tr]) encode_track(d, tr);
    d->mfm[tr][pos] = w;
    d->wdirty[tr] = 1;
}

/* the drive's control lines from CIA B's port B (as the pins are: inputs pulled high) */
void disk_control(drive_t *d, uint8_t prb)
{
    int sel = !(prb & 0x08), step = prb & 0x01;
    if (sel && !d->sel) d->motor = !(prb & 0x80);       /* /MTR latched as /SEL0 falls */
    if (d->wdirty[disk_track(d)]) { decode_track(d, disk_track(d)); d->wdirty[disk_track(d)] = 0; }
    if (sel && step && !d->step) {                      /* /STEP's rising edge */
        if (prb & 0x02) { if (d->cyl > 0) d->cyl--; }   /* DIR high: outward */
        else if (d->cyl < 83) d->cyl++;
        if (d->present) d->chng = 1;
    }
    d->sel = sel; d->step = step;
    if (sel) d->side = !(prb & 0x04);
}

/* the drive's lines on CIA A's port A (bits 2..5), high when not selected */
uint8_t disk_status(const drive_t *d)
{
    if (!d->sel) return 0x3c;
    uint8_t v = 0;
    if (d->chng) v |= 0x04;                             /* /CHNG: high once a disk is in and stepped */
    if (!(d->present && d->wprot)) v |= 0x08;           /* /WPRO */
    if (d->cyl != 0) v |= 0x10;                         /* /TK0 */
    if (!d->motor) v |= 0x20;                           /* /RDY: low while turning */
    return v;
}
