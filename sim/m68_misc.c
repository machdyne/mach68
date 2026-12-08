/* mach68 -- what the single-step tests do not cover: reset, interrupts (masked,
 * taken, autovectored, level 7's edge), STOP and the interrupt that ends it,
 * trace, and wait states added by the bus. Each check prints one line;
 * the program fails if any is wrong.
 *
 * The clock counts are Motorola's (M68K-UM section 8: reset 40, interrupt
 * 44, trace 34); the order of an interrupt's cycles is not checked against
 * anything yet (docs/m68.md).
 *
 * Sources: M68K-UM (sections 6 and 8), M68K-PRM.
 */
#include <stdio.h>
#include <string.h>
#include "../model/m68.h"

static uint8_t mem[0x10000];
static int vec_ret = -1, iacks, waitn;
static m68_t m;

static uint16_t rd(void *c, int k, uint32_t a, int fc, int u, int l) { (void)c; (void)k; (void)fc; (void)u; (void)l; if (a >= 0xf00000 && a < 0xf10000) { m.berr = 1; m.wait += 60; return 0xffff; } a &= 0xfffe; m.wait += waitn; return mem[a] << 8 | mem[a + 1]; }
static void wr(void *c, int k, uint32_t a, int fc, int u, int l, uint16_t d) { (void)c; (void)k; (void)fc; a &= 0xfffe; if (u) mem[a] = d >> 8; if (l) mem[a + 1] = d; m.wait += waitn; }
static void idl(void *c, int n) { (void)c; (void)n; }
static void ae(void *c, int k, uint32_t a, int fc, int u, int l) { (void)c; (void)k; (void)a; (void)fc; (void)u; (void)l; }
static int iack(void *c, int lvl) { (void)c; (void)lvl; iacks++; return vec_ret; }
static void rst(void *c) { (void)c; }
static const m68_bus_t bus = { rd, wr, idl, ae, iack, rst };

static void w16(uint32_t a, uint16_t v) { mem[a] = v >> 8; mem[a + 1] = v; }
static void w32(uint32_t a, uint32_t v) { w16(a, v >> 16); w16(a + 2, v); }
static uint16_t r16(uint32_t a) { return mem[a] << 8 | mem[a + 1]; }
static uint32_t r32(uint32_t a) { return (uint32_t)r16(a) << 16 | r16(a + 2); }

static int fails;
static void check(const char *what, long got, long want)
{
    printf("%-58s %s", what, got == want ? "ok" : "WRONG");
    if (got != want) { printf(" (got %lx, want %lx)", got, want); fails++; }
    printf("\n");
}

int main(void)
{
    w32(0, 0x8000); w32(4, 0x1000);             /* reset: SSP, PC */
    w32(27 * 4, 0x2000);                        /* level 3 autovector */
    w32(31 * 4, 0x2100);                        /* level 7 autovector */
    w32(64 * 4, 0x2200);                        /* vector 64 */
    w32(9 * 4, 0x3000);                         /* trace */
    w16(0x1000, 0x4e71); w16(0x1002, 0x4e71);   /* NOP NOP */
    w16(0x1004, 0x4e72); w16(0x1006, 0x2000);   /* STOP #$2000 */
    w16(0x1008, 0x4e71); w16(0x100a, 0x4e71); w16(0x100c, 0x4e71); w16(0x100e, 0x4e71);
    w16(0x2000, 0x4e73); w16(0x2100, 0x4e73); w16(0x2200, 0x4e73); w16(0x3000, 0x4e73);

    m68_init(&m, &bus, 0);
    m68_reset(&m);
    check("reset: 40 clocks", (long)m.clocks, 40);
    check("reset: SSP from 0", m.a[7], 0x8000);
    check("reset: running at 4, SR 2700", m.au - 4, 0x1000);
    check("NOP: 4 clocks", m68_step(&m), 4);

    m.ipl = 3;
    check("level 3 under mask 7: not taken, NOP runs", m68_step(&m), 4);
    m68_set_sr(&m, 0x2000);
    int c = m68_step(&m);
    check("level 3 under mask 0: 44 clocks", c, 44);
    check("... at the autovector's handler", m.au - 4, 0x2000);
    check("... stacked PC is the next instruction", r32(m.a[7] + 2), 0x1004);
    check("... stacked SR", r16(m.a[7]), 0x2000);
    check("... SR now has mask 3", m.sr, 0x2300);
    check("... one acknowledge", iacks, 1);
    m.ipl = 0;
    check("RTE: 20 clocks", m68_step(&m), 20);
    check("... back at 1004", m.au - 4, 0x1004);

    check("STOP #$2000: 4 clocks", m68_step(&m), 4);
    check("... stopped", m.stopped, 1);
    m68_step(&m); m68_step(&m);
    check("... still stopped", m.stopped, 1);
    m.ipl = 3; vec_ret = 64;
    c = m68_step(&m);
    check("vectored interrupt ends STOP: 44 clocks", c, 44);
    check("... at vector 64's handler", m.au - 4, 0x2200);
    check("... stacked PC after the STOP", r32(m.a[7] + 2), 0x1008);
    m.ipl = 0; m68_step(&m);

    m.ipl = 7; vec_ret = -1;
    m68_set_sr(&m, 0x2700);
    m68_step(&m);
    check("level 7 under mask 7: taken (edge)", m.au - 4, 0x2100);
    m68_step(&m);                               /* RTE, level 7 still held */
    check("... RTE", m.au - 4, 0x1008);
    m68_step(&m);
    check("... level 7 held: not taken again", m.au - 4, 0x100a);
    m.ipl = 0;

    m68_set_sr(&m, 0xa700);
    m68_step(&m);                               /* NOP with T set */
    check("trace: after the instruction", m.trace_pending, 1);
    c = m68_step(&m);
    check("trace: 34 clocks", c, 34);
    check("... at the trace handler", m.au - 4, 0x3000);
    check("... T cleared", m.sr & 0x8000, 0);
    check("... stacked PC is the next instruction", r32(m.a[7] + 2), 0x100c);

    /* DBF D0 with D0.W = 0: the count runs out; on after the displacement */
    w16(0x3100, 0x51c8); w16(0x3102, 0xfffe); w16(0x3104, 0x4e71);
    m.au = 0x3104; m.ir = 0x51c8; m.irc = 0xfffe; m.d[0] = 0x12340000;
    c = m68_step(&m);
    check("DBF with the count out: 14 clocks", c, 14);
    check("... D0.W is $FFFF, the upper word kept", m.d[0], 0x1234ffff);
    check("... on at the next instruction", m.au - 4, 0x3104);
    m.d[0] = 0x00000002; m.au = 0x3104; m.ir = 0x51c8; m.irc = 0xfffe;
    check("DBF with count left: 10 clocks", m68_step(&m), 10);
    check("... back to the branch target", m.au - 4, 0x3100);

    /* a bus error: TST.B $F00000 */
    w32(2 * 4, 0x2400);
    w16(0x2400, 0x60fe);                        /* BRA * */
    w16(0x3000, 0x4a39); w16(0x3002, 0x00f0); w16(0x3004, 0x0000);
    m68_set_sr(&m, 0x2700);
    m.au = 0x3004; m.ir = 0x4a39; m.irc = 0x00f0;
    uint32_t sp0 = m.a[7];
    m68_step(&m);
    check("bus error: at vector 2's handler", m.au - 4, 0x2400);
    check("... 14-byte frame", sp0 - m.a[7], 14);
    check("... access address in the frame", r32(m.a[7] + 2), 0xf00000);
    check("... status word: read, supervisor data", r16(m.a[7]) & 0x1f, 0x15);
    check("... stacked SR", r16(m.a[7] + 8), 0x2700);
    m.au = 0x3000 + 4; m.ir = 0x4e73; m.irc = 0x4e73;
    w16(0x3000, 0x4e73); w16(0x3002, 0x4e73);
    m.a[7] = sp0 - 6; w16(m.a[7], 0x2700); w32(m.a[7] + 2, 0x3000);

    waitn = 2;
    check("RTE with two wait clocks in each of its 5 cycles: 30 clocks", m68_step(&m), 20 + 2 * 5);
    waitn = 0;

    printf("%s\n", fails ? "FAILED" : "all passed");
    return fails != 0;
}
