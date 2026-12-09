/* mach68 -- an ATAPI CD-ROM drive's answers (model/atapi.c): what each packet command returns, from an ISO
 * image's 2,048-byte sectors. The same file is the model's (model/amiga_ide.c) and the I/O processor's
 * (shell/fw/amiga_main.c), which answers the gateware's drive (rtl/amiga/amiga_ide.v); the ATA side (the
 * registers, the phases, the interrupt, the time each takes) is the model's and the gateware's own.
 *
 * Sources: ATA/ATAPI-5 (T13/1321D: the PACKET command, the device's signature, IDENTIFY PACKET DEVICE);
 * MMC-2 (T10/1228-D: the CD-ROM commands); SPC-2 (T10/1236-D: INQUIRY, REQUEST SENSE, MODE SENSE).
 */
#ifndef MACH68_ATAPI_H
#define MACH68_ATAPI_H
#include <stdint.h>

typedef struct {
    /* the medium: its 2,048-byte sectors; read_sector returns 0, or -1 when it cannot */
    uint32_t sectors;                   /* 0: no disc */
    int (*read_sector)(void *ctx, uint32_t lba, uint8_t *buf);
    void *ctx;
    /* the last error, for REQUEST SENSE */
    uint8_t sense_key, asc, ascq;
    /* the transfer the last packet asked for */
    uint32_t total;                     /* bytes still to send */
    uint32_t lba;                       /* a read's next sector */
    int reading;                        /* 1: sectors from lba; 0: small[] */
    uint16_t small_len, small_pos;
    uint8_t small[256];
} atapi_t;

/* a packet: 0 (its data, total bytes, then atapi_block), or the sense key of a CHECK CONDITION */
int atapi_packet(atapi_t *d, const uint8_t pkt[12]);
/* the next block of the transfer, at most max bytes (a whole number of sectors for a read): its length */
int atapi_block(atapi_t *d, uint8_t *buf, int max);
/* IDENTIFY PACKET DEVICE's 512 bytes, in the order the drive sends them */
void atapi_identify(uint8_t buf[512]);

#endif
