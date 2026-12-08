/* mach68 -- for the firmware: model/st_chips.h names FILE (the model's disk
 * images); the I/O processor has no stdio, and the keyboard processor's code
 * it takes from the model (model/st_ikbd.c) uses none of it. */
#ifndef M68_FW_STDIO_H
#define M68_FW_STDIO_H
typedef struct m68_no_file FILE;
#endif
