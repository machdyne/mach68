/*
 * mach65 -- writing to a FAT16 or FAT32 volume (fatw.h).
 *
 * The order of writes is chosen so that stopping at any point leaves
 * a volume that reads as before or as after, with at worst clusters
 * marked used that nothing refers to:
 *   a new file:  its data, then its chain in the FATs, then its
 *                directory entry (one sector, written once);
 *   a file that is there: only its data sectors, in place;
 *   a directory that grows: the new cluster zeroed, its end mark, then
 *                the link from the old last cluster.
 * A file written over in place is, for the moment of the write, partly
 * old and partly new: the caller keeps that moment short.
 *
 * It keeps no state between calls and trusts nothing but the volume:
 * the boot sector is read again each time.
 *
 * Sources: FAT-SPEC (Microsoft's FAT specification: the boot sector,
 * FAT entries and their end marks, the directory entry, FAT32's
 * information sector).
 */
#include "fatw.h"
#include "sd.h"
#include "lib.h"

static uint8_t *sec;		/* fat.c's 512 bytes, borrowed for a call */

typedef struct {
	fat_vol_t *v;
	uint32_t fat_secs, nfats, info_lba;	/* info_lba 0: none */
} wvol_t;

static uint16_t le16(const uint8_t *p) { return (uint16_t)(p[0] | p[1] << 8); }
static uint32_t le32(const uint8_t *p) { return (uint32_t)p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16 | (uint32_t)p[3] << 24; }
static void put16(uint8_t *p, uint32_t x) { p[0] = (uint8_t)x; p[1] = (uint8_t)(x >> 8); }
static void put32(uint8_t *p, uint32_t x) { put16(p, x); put16(p + 2, x >> 16); }

static int wopen(fat_vol_t *v, wvol_t *w)
{
	sec = fat_scratch();
	if (v->type != 16 && v->type != 32)
		return FATW_KIND;
	if (sd_read(v->start, sec))
		return FATW_IO;
	if (sec[510] != 0x55 || sec[511] != 0xaa || le16(sec + 11) != 512)
		return FATW_KIND;
	w->v = v;
	w->nfats = sec[16];
	w->fat_secs = le16(sec + 22) ? le16(sec + 22) : le32(sec + 36);
	w->info_lba = 0;
	if (v->type == 32) {
		if (le16(sec + 40) & 0x80)	/* only one FAT is live: leave such a volume alone */
			return FATW_KIND;
		if (le16(sec + 48) && le16(sec + 48) != 0xffff)
			w->info_lba = v->start + le16(sec + 48);
	}
	if (w->nfats < 1 || w->nfats > 2 || !w->fat_secs)
		return FATW_KIND;
	/* the volume must still be the one that was mounted: every number
	   this goes by, worked out again from what the card says now */
	{
		uint32_t rootsec = (le16(sec + 17) * 32u + 511) / 512;
		uint32_t tot = le16(sec + 19) ? le16(sec + 19) : le32(sec + 32);
		uint32_t data = le16(sec + 14) + w->nfats * w->fat_secs + rootsec;
		if (v->spc != sec[13] || v->fat_lba != v->start + le16(sec + 14) || v->data_lba != v->start + data
		    || data >= tot || v->clusters != (tot - data) / v->spc
		    || (v->type == 32 && v->root_cluster != le32(sec + 44)))
			return FATW_KIND;
	}
	return FATW_OK;
}

static uint32_t per_sec(wvol_t *w) { return w->v->type == 32 ? 128 : 256; }
static int is_end(wvol_t *w, uint32_t x) { return w->v->type == 32 ? x >= 0x0ffffff8 : x >= 0xfff8; }
static int is_cluster(wvol_t *w, uint32_t c) { return c >= 2 && c < w->v->clusters + 2; }
static uint32_t lba_of(wvol_t *w, uint32_t c) { return w->v->data_lba + (c - 2) * w->v->spc; }

/* a FAT entry: read (0: ok) */
static int fat_get(wvol_t *w, uint32_t c, uint32_t *x)
{
	if (sd_read(w->v->fat_lba + c / per_sec(w), sec))
		return FATW_IO;
	*x = w->v->type == 32 ? le32(sec + 4 * (c % 128)) & 0x0fffffff : le16(sec + 2 * (c % 256));
	return FATW_OK;
}
/* ... and written, in every FAT */
static int fat_set(wvol_t *w, uint32_t c, uint32_t x)
{
	uint32_t s = c / per_sec(w);
	if (sd_read(w->v->fat_lba + s, sec))
		return FATW_IO;
	if (w->v->type == 32)
		put32(sec + 4 * (c % 128), (le32(sec + 4 * (c % 128)) & 0xf0000000u) | (x & 0x0fffffff));
	else
		put16(sec + 2 * (c % 256), x);
	for (uint32_t k = 0; k < w->nfats; k++)
		if (sd_write(w->v->fat_lba + k * w->fat_secs + s, sec))
			return FATW_IO;
	return FATW_OK;
}

/* A free cluster at or after *from (round once): found in *c. FAT32's
 * information sector says where to start, if it says anything. */
static int find_free(wvol_t *w, uint32_t *from, uint32_t *c)
{
	uint32_t total = w->v->clusters, start = is_cluster(w, *from) ? *from : 2, x = 0;
	uint32_t held = 0xffffffffu;
	for (uint32_t i = 0; i < total; i++) {
		uint32_t k = 2 + (start - 2 + i) % total, s = k / per_sec(w);
		if (s != held) {
			if (sd_read(w->v->fat_lba + s, sec))
				return FATW_IO;
			held = s;
		}
		x = w->v->type == 32 ? le32(sec + 4 * (k % 128)) & 0x0fffffff : le16(sec + 2 * (k % 256));
		if (x == 0) {
			*c = k;
			*from = k + 1;
			return FATW_OK;
		}
	}
	return FATW_FULL;
}

static uint32_t hint(wvol_t *w)
{
	if (!w->info_lba || sd_read(w->info_lba, sec))
		return 2;
	if (le32(sec) != 0x41615252 || le32(sec + 484) != 0x61417272)
		return 2;
	return le32(sec + 492);
}
/* the information sector after `used` clusters were taken: best effort */
static void info_update(wvol_t *w, uint32_t used, uint32_t next)
{
	uint32_t n;
	if (!w->info_lba || sd_read(w->info_lba, sec))
		return;
	if (le32(sec) != 0x41615252 || le32(sec + 484) != 0x61417272)
		return;
	n = le32(sec + 488);
	if (n != 0xffffffffu && n >= used && n <= w->v->clusters)
		put32(sec + 488, n - used);
	put32(sec + 492, is_cluster(w, next) ? next : 2);
	sd_write(w->info_lba, sec);
}

static int name83(const char *name, uint8_t *out)
{
	int i = 0, j;
	memset(out, ' ', 11);
	for (j = 0; name[i] && name[i] != '.'; i++, j++) {
		if (j >= 8)
			return FATW_NAME;
		out[j] = (uint8_t)name[i];
	}
	if (j == 0)
		return FATW_NAME;
	if (name[i] == '.')
		for (i++, j = 8; name[i]; i++, j++) {
			if (j >= 11)
				return FATW_NAME;
			out[j] = (uint8_t)name[i];
		}
	for (j = 0; j < 11; j++) {
		uint8_t c = out[j];
		if (c >= 'a' && c <= 'z')
			out[j] = c - 32;
		else if (!(c == ' ' || (c >= '0' && c <= '9') || (c >= 'A' && c <= 'Z') || c == '_' || c == '-' || c == '~'))
			return FATW_NAME;
	}
	return FATW_OK;
}

/* Where a name is in a directory, or where it can go.
 * found: 1 and the entry's place; 0 and a free place (lba 0 if the
 * directory is full: then `last` is its last cluster). */
typedef struct {
	int found;
	uint32_t lba, off;	/* the sector and the offset in it */
	uint32_t cluster, size;
	uint8_t attr;
	uint32_t last;
} slot_t;

static int dir_scan(wvol_t *w, uint32_t dir, const uint8_t *n83, slot_t *s)
{
	uint32_t c = dir, steps = 0;
	memset(s, 0, sizeof *s);
	if (!is_cluster(w, dir))
		return FATW_KIND;
	for (;;) {
		for (uint32_t i = 0; i < w->v->spc; i++) {
			if (sd_read(lba_of(w, c) + i, sec))
				return FATW_IO;
			for (uint32_t o = 0; o < 512; o += 32) {
				uint8_t *p = sec + o;
				if (p[0] == 0x00 || p[0] == 0xe5) {
					if (!s->lba) { s->lba = lba_of(w, c) + i; s->off = o; }
					if (p[0] == 0x00)
						return FATW_OK;		/* the end: nothing after it */
					continue;
				}
				if ((p[11] & 0x0f) == 0x0f || (p[11] & 0x08))
					continue;
				if (!memcmp(p, n83, 11)) {
					s->found = 1;
					s->lba = lba_of(w, c) + i; s->off = o;
					s->attr = p[11];
					s->cluster = le16(p + 26) | (w->v->type == 32 ? (uint32_t)le16(p + 20) << 16 : 0);
					s->size = le32(p + 28);
					return FATW_OK;
				}
			}
		}
		s->last = c;
		uint32_t x;
		int r = fat_get(w, c, &x);
		if (r)
			return r;
		if (is_end(w, x))
			return FATW_OK;
		if (!is_cluster(w, x) || ++steps > w->v->clusters)
			return FATW_KIND;	/* a chain that leads nowhere: not ours to mend */
		c = x;
	}
}

static int zero_cluster(wvol_t *w, uint32_t c)
{
	memset(sec, 0, 512);
	for (uint32_t i = 0; i < w->v->spc; i++)
		if (sd_write(lba_of(w, c) + i, sec))
			return FATW_IO;
	return FATW_OK;
}

static void entry(uint8_t *p, const uint8_t *n83, uint8_t attr, uint32_t cluster, uint32_t size)
{
	memset(p, 0, 32);
	memcpy(p, n83, 11);
	p[11] = attr;
	put16(p + 16, 0x5c21); put16(p + 18, 0x5c21); put16(p + 24, 0x5c21);	/* 2026-01-01: there is no clock */
	put16(p + 20, cluster >> 16);
	put16(p + 26, cluster);
	put32(p + 28, size);
}

/* a directory entry put into a directory (which grows by a cluster if it is full) */
static int dir_add(wvol_t *w, slot_t *s, uint32_t *from, uint32_t *taken,
		   const uint8_t *n83, uint8_t attr, uint32_t cluster, uint32_t size)
{
	int r;
	if (!s->lba) {
		uint32_t c;
		if ((r = find_free(w, from, &c)) != 0) return r;
		if ((r = zero_cluster(w, c)) != 0) return r;
		if ((r = fat_set(w, c, 0x0fffffff)) != 0) return r;
		if ((r = fat_set(w, s->last, c)) != 0) return r;
		(*taken)++;
		s->lba = lba_of(w, c); s->off = 0;
	}
	if (sd_read(s->lba, sec))
		return FATW_IO;
	entry(sec + s->off, n83, attr, cluster, size);
	return sd_write(s->lba, sec) ? FATW_IO : FATW_OK;
}

/* the volume's serial number as the card has it now (0 if it cannot be read) */
uint32_t fatw_serial(fat_vol_t *v)
{
	sec = fat_scratch();
	if (sd_read(v->start, sec) || sec[510] != 0x55 || sec[511] != 0xaa)
		return 0;
	return le32(sec + (v->type == 32 ? 67 : 39));
}

int fatw_mkdir(fat_vol_t *v, uint32_t parent, const char *name, uint32_t *cluster)
{
	wvol_t w;
	slot_t s;
	uint8_t n83[11];
	uint32_t from, c, taken = 0;
	int r;
	if ((r = wopen(v, &w)) != 0) return r;
	if ((r = name83(name, n83)) != 0) return r;
	if ((r = dir_scan(&w, parent, n83, &s)) != 0) return r;
	if (s.found) {
		if (!(s.attr & 0x10) || !is_cluster(&w, s.cluster))
			return FATW_EXISTS;
		*cluster = s.cluster;
		return FATW_OK;
	}
	from = hint(&w);
	if ((r = find_free(&w, &from, &c)) != 0) return r;
	/* the new directory's own cluster: "." and "..", the rest empty */
	if ((r = zero_cluster(&w, c)) != 0) return r;
	entry(sec, (const uint8_t *)".          ", 0x10, c, 0);
	entry(sec + 32, (const uint8_t *)"..         ", 0x10, (v->type == 32 && parent == v->root_cluster) ? 0 : parent, 0);
	if (sd_write(lba_of(&w, c), sec)) return FATW_IO;
	if ((r = fat_set(&w, c, 0x0fffffff)) != 0) return r;
	taken = 1;
	r = dir_add(&w, &s, &from, &taken, n83, 0x10, c, 0);
	info_update(&w, taken, from);
	if (r) return r;
	*cluster = c;
	return FATW_OK;
}

int fatw_save(fat_vol_t *v, uint32_t dir, const char *name, uint32_t size,
	      void (*fill)(void *ctx, uint32_t n, uint8_t *sec), void *ctx)
{
	wvol_t w;
	slot_t s;
	uint8_t n83[11];
	uint32_t secs = size / 512, need, from, first = 0, prev = 0, c, x, taken = 0;
	int r;
	if ((r = wopen(v, &w)) != 0) return r;
	if ((r = name83(name, n83)) != 0) return r;
	if (!size || (size & 511)) return FATW_KIND;
	if ((r = dir_scan(&w, dir, n83, &s)) != 0) return r;
	need = (secs + v->spc - 1) / v->spc;

	if (s.found) {
		/* there already: the same size, and a whole chain, or it is not touched */
		if ((s.attr & 0x18) || s.size != size)
			return FATW_EXISTS;
		c = s.cluster;
		for (uint32_t k = 0; k < need; k++) {
			if (!is_cluster(&w, c)) return FATW_KIND;
			if ((r = fat_get(&w, c, &x)) != 0) return r;
			if (k + 1 < need) c = x;
			else if (!is_end(&w, x)) return FATW_KIND;
		}
		c = s.cluster;
		for (uint32_t n = 0; n < secs; n++) {
			if (n && n % v->spc == 0) {
				if ((r = fat_get(&w, c, &x)) != 0) return r;
				c = x;
			}
			fill(ctx, n, sec);
			if (sd_write(lba_of(&w, c) + n % v->spc, sec)) return FATW_IO;
		}
		return FATW_OK;
	}

	/* new: the data into free clusters, each linked from the one before
	   once it is written; then the entry */
	from = hint(&w);
	for (uint32_t k = 0; k < need; k++) {
		if ((r = find_free(&w, &from, &c)) != 0) break;
		for (uint32_t i = 0; i < v->spc; i++) {
			uint32_t n = k * v->spc + i;
			if (n < secs) fill(ctx, n, sec);
			else memset(sec, 0, 512);
			if (sd_write(lba_of(&w, c) + i, sec)) { r = FATW_IO; break; }
		}
		if (r) break;
		if ((r = fat_set(&w, c, 0x0fffffff)) != 0) break;
		taken++;
		if (prev && (r = fat_set(&w, prev, c)) != 0) break;
		if (!first) first = c;
		prev = c;
	}
	if (!r)
		r = dir_add(&w, &s, &from, &taken, n83, 0x20, first, size);
	info_update(&w, taken, from);
	return r;
}
