/*
 * mach65 -- the settings kept on the card: for now, how each kind of
 * game pad's inputs map to each machine's buttons.
 * Sources: none but our own code.
 */
#ifndef M65_SETTINGS_H
#define M65_SETTINGS_H
#include <stdint.h>
#include "hidpad.h"
#include "fat.h"

#ifdef MACHINE_A2600
#define SET_MACHINE 2
#else
#define SET_MACHINE 1
#endif

/* \SYS\MACH65\PADS.CFG: 512 bytes, little-endian.
 *   0   "M65PADS1"
 *   8   the number of records (0 to SET_MAX), then three bytes of 0
 *  12   the records, the most recently changed first, 40 bytes each:
 *         vendor (2), product (2), machine (1: NES, 2: 2600), three of 0,
 *         then for each of the machine's eight buttons (hw.h's PAD_ bits,
 *         bit 0 first) the inputs that press it (4: hidpad.h's HIDIN_ bits)
 *   the rest 0
 * One record for each kind of pad (by its USB vendor and product) and
 * machine; a pad without one gets hidpad_default_map(). */
#define SET_FILE_SIZE 512
#define SET_REC_SIZE 40
#define SET_MAX 12

typedef struct {
	uint16_t vid, pid;
	uint8_t machine;
	padmap_t map;
} padrec_t;

/* the records, from the file's bytes (0: not such a file; then none) */
int settings_decode(const uint8_t *file, int len);
/* the file's bytes for the records as they are */
void settings_encode(uint8_t *file);
/* the record of this pad for this machine: 1 and *m if there is one */
int settings_find(uint16_t vid, uint16_t pid, padmap_t *m);
/* keep a mapping (the record moves to the front; the oldest goes if
   there is no room), or forget it (m 0) */
void settings_put(uint16_t vid, uint16_t pid, const padmap_t *m);
/* how many records (all machines') */
int settings_count(void);

/* The machine's own settings: a record of vendor 0000, product 0000
   (no USB device has those numbers), its first button's word. The
   2600's: bit 0 the colour switch at B/W, bit 1 the left difficulty
   switch at A, bit 2 the right one at A. 0 when there is no record. */
uint32_t settings_console(void);
void settings_set_console(uint32_t v);

/* from and to the card (0: read; 0: written, else fatw.h's error) */
int settings_load(fat_vol_t *v);
int settings_save(fat_vol_t *v);

#endif
