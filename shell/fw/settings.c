/*
 * mach65 -- the settings kept on the card (settings.h says the file's
 * layout). The records' encoding is plain C, so that a host test can
 * use it (sim/settings_host.c); the card is reached through fat.c and
 * fatw.c.
 * Sources: none but our own code.
 */
#ifdef SETTINGS_HOST
#include <string.h>
#else
#include "lib.h"
#include "fatw.h"
#endif
#include "settings.h"

static padrec_t recs[SET_MAX];
static int nrec;
static const char magic[8] = { 'M', '6', '5', 'P', 'A', 'D', 'S', '1' };

static uint32_t get32(const uint8_t *p) { return p[0] | p[1] << 8 | p[2] << 16 | (uint32_t)p[3] << 24; }
static void put32(uint8_t *p, uint32_t v) { p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8); p[2] = (uint8_t)(v >> 16); p[3] = (uint8_t)(v >> 24); }

int settings_decode(const uint8_t *f, int len)
{
	int n;
	nrec = 0;
	if (len < 12 || memcmp(f, magic, 8))
		return 0;
	n = f[8];
	if (n > SET_MAX || 12 + n * SET_REC_SIZE > len)
		return 0;
	for (int i = 0; i < n; i++) {
		const uint8_t *r = f + 12 + i * SET_REC_SIZE;
		padrec_t *p = &recs[nrec];
		p->vid = (uint16_t)(r[0] | r[1] << 8);
		p->pid = (uint16_t)(r[2] | r[3] << 8);
		p->machine = r[4];
		for (int b = 0; b < 8; b++)
			p->map.in[b] = get32(r + 8 + 4 * b) & 0x0fffffffu;	/* (bits 28 to 31 mean nothing yet) */
		nrec++;
	}
	return 1;
}

void settings_encode(uint8_t *f)
{
	memset(f, 0, SET_FILE_SIZE);
	memcpy(f, magic, 8);
	f[8] = (uint8_t)nrec;
	for (int i = 0; i < nrec; i++) {
		uint8_t *r = f + 12 + i * SET_REC_SIZE;
		r[0] = (uint8_t)recs[i].vid; r[1] = (uint8_t)(recs[i].vid >> 8);
		r[2] = (uint8_t)recs[i].pid; r[3] = (uint8_t)(recs[i].pid >> 8);
		r[4] = recs[i].machine;
		for (int b = 0; b < 8; b++)
			put32(r + 8 + 4 * b, recs[i].map.in[b]);
	}
}

static int find(uint16_t vid, uint16_t pid)
{
	for (int i = 0; i < nrec; i++)
		if (recs[i].vid == vid && recs[i].pid == pid && recs[i].machine == SET_MACHINE)
			return i;
	return -1;
}

int settings_find(uint16_t vid, uint16_t pid, padmap_t *m)
{
	int i = find(vid, pid);
	if (i < 0)
		return 0;
	*m = recs[i].map;
	return 1;
}

void settings_put(uint16_t vid, uint16_t pid, const padmap_t *m)
{
	int i = find(vid, pid);
	if (i >= 0) {			/* out of the list ... */
		for (int j = i; j < nrec - 1; j++)
			recs[j] = recs[j + 1];
		nrec--;
	}
	if (!m)
		return;
	if (nrec == SET_MAX)		/* ... and in at the front; the last (the oldest) goes if there is no room */
		nrec--;
	for (int j = nrec; j > 0; j--)
		recs[j] = recs[j - 1];
	recs[0].vid = vid;
	recs[0].pid = pid;
	recs[0].machine = SET_MACHINE;
	recs[0].map = *m;
	nrec++;
}

int settings_count(void)
{
	return nrec;
}

uint32_t settings_console(void)
{
	padmap_t m;
	return settings_find(0, 0, &m) ? m.in[0] : 0;
}

void settings_set_console(uint32_t v)
{
	padmap_t m;
	for (int b = 0; b < 8; b++)
		m.in[b] = 0;
	m.in[0] = v;
	settings_put(0, 0, v ? &m : 0);		/* (all at the default: no record) */
}

#ifndef SETTINGS_HOST
static uint8_t sbuf[SET_FILE_SIZE];

int settings_load(fat_vol_t *v)
{
	fat_entry_t e;
	fat_file_t f;
	nrec = 0;
	if (!v || !fat_find(v, "\\SYS\\MACH65\\PADS.CFG", &e) || (e.attr & FAT_ATTR_DIR) || e.size < 12)
		return 1;
	fat_open(v, &e, &f);
	if (fat_read(&f, sbuf, SET_FILE_SIZE) < 12)
		return 1;
	return settings_decode(sbuf, e.size < SET_FILE_SIZE ? (int)e.size : SET_FILE_SIZE) ? 0 : 1;
}

static void fill(void *ctx, uint32_t n, uint8_t *sec)
{
	(void)ctx; (void)n;
	settings_encode(sec);
}

int settings_save(fat_vol_t *v)
{
	fat_entry_t d;
	if (!v || !fat_find(v, "\\SYS\\MACH65", &d))
		return FATW_IO;
	return fatw_save(v, d.cluster, "PADS.CFG", SET_FILE_SIZE, fill, 0);
}
#endif
