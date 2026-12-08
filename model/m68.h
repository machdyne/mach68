/* mach68 -- the 68000, a model that is exact to the bus cycle.
 *
 * One call of m68_step() runs one instruction, or one exception's processing,
 * and reports every bus cycle and every idle clock through the callbacks, in
 * order: a machine model advances its own chips from them, and the test
 * harnesses compare them with the vectors.
 *
 * Sources: M68K-UM (sections 5, 6, 8), M68K-PRM, SST-68K (observed behaviour);
 * docs/cleanroom.md.
 */
#ifndef M68_H
#define M68_H
#include <stdint.h>

/* function codes */
enum { FC_UD = 1, FC_UP = 2, FC_SD = 5, FC_SP = 6, FC_IACK = 7 };

/* what a bus cycle was */
enum { M68_RD = 1, M68_WR = 2, M68_TAS = 3, M68_RD_AE = 4, M68_WR_AE = 5 };

typedef struct m68 m68_t;

typedef struct {
    /* A read cycle: returns the 16-bit data bus. addr is the full 24-bit byte
       address with A0 cleared; uds/lds say which halves are wanted. Four
       clocks, plus whatever wait the callee adds by returning it in *wait. */
    uint16_t (*read)(void *ctx, int kind, uint32_t addr, int fc, int uds, int lds);
    /* A write cycle: data is on the half or halves uds/lds select. */
    void (*write)(void *ctx, int kind, uint32_t addr, int fc, int uds, int lds, uint16_t data);
    /* n clocks without a bus cycle. */
    void (*idle)(void *ctx, int n);
    /* An access that was not made because its address was odd (the vectors list it). */
    void (*aerr)(void *ctx, int kind, uint32_t addr, int fc, int uds, int lds);
    /* Interrupt acknowledge: returns the vector number, or -1 for an autovector
       (the machine adds the E-clock synchronisation through m->wait). */
    int (*iack)(void *ctx, int level);
    /* RESET's 124-clock output. */
    void (*reset_out)(void *ctx);
} m68_bus_t;

struct m68 {
    uint32_t d[8], a[8];        /* a[7] is the stack pointer of the current mode */
    uint32_t usp, ssp;          /* the other one is kept here (only the inactive one is valid) */
    uint16_t sr;
    uint32_t au;                /* the next prefetch address (the vectors' "pc") */
    uint16_t ir, irc;           /* the instruction and the word after it */
    uint32_t pc;                /* the program counter as an address error frame shows it */
    int ipl;                    /* the interrupt priority level at the pins, 0..7 */
    int nmi_edge;               /* level 7 is edge-triggered */
    int stopped, halted;
    int trace_pending;
    int wait;                   /* clocks a bus callback adds to the cycle it is in (DTACK, VPA/E) */
    int berr;                   /* a bus callback sets it to end its cycle with a bus error */
    int last_ipl;               /* for level 7's edge */
    uint64_t clocks;            /* clocks so far */
    const m68_bus_t *bus;
    void *ctx;
    /* internal */
    int ird_valid;
    uint16_t ird;               /* the instruction being executed */
};

void m68_init(m68_t *m, const m68_bus_t *bus, void *ctx);
void m68_reset(m68_t *m);               /* the reset exception: SSP and PC from 0 and 4 */
int  m68_step(m68_t *m);                /* one instruction or exception; returns clocks */
void m68_set_sr(m68_t *m, uint16_t sr); /* swaps the stack pointers as the S bit says */

#endif
