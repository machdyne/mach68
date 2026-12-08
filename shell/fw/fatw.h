/*
 * mach65 -- writing to a FAT16 or FAT32 volume, as little of it as
 * saves need: one file of a fixed size in a directory, made if it is
 * not there, written over in place if it is; and a directory made if
 * it is not there. Beside machboot's fat.c, which only reads.
 */
#ifndef M65_FATW_H
#define M65_FATW_H

#include <stdint.h>
#include "fat.h"

enum {
	FATW_OK = 0,
	FATW_IO,		/* the card did not read or write */
	FATW_KIND,		/* not FAT16 or FAT32, or a volume this does not understand */
	FATW_FULL,		/* no room */
	FATW_EXISTS,		/* the name is there as something else: a directory for a file, another size */
	FATW_NAME,		/* not a short name */
	FATW_CHANGED,		/* (the caller's) the card is not the one the game came from */
};

/* The volume's serial number as the card has it now, 0 if it cannot be
 * read: to tell that the card is still the one that was mounted. */
uint32_t fatw_serial(fat_vol_t *v);

/* The directory `name` (a short name, "SAVES") in the directory at
 * `parent` (a cluster; not a FAT16 root directory): its cluster in
 * *cluster, made if it was not there. */
int fatw_mkdir(fat_vol_t *v, uint32_t parent, const char *name, uint32_t *cluster);

/* The file `name` in the directory at `dir`, `size` bytes (a multiple
 * of 512), its contents from `fill`, which is asked for one sector at
 * a time, in order: fill(ctx, sector number, 512 bytes to fill). */
int fatw_save(fat_vol_t *v, uint32_t dir, const char *name, uint32_t size,
	      void (*fill)(void *ctx, uint32_t n, uint8_t *sec), void *ctx);

#endif
