/* mach68 -- the 68000 model (model/m68.h says what it is).
 *
 * Written from Motorola's descriptions of what each instruction does and of
 * how many bus cycles and clocks it takes (M68K-PRM; M68K-UM section 8), with
 * the order of the cycles, the program counter an address error frame shows,
 * and the undocumented flags settled against SST-68K (observed behaviour of
 * an emulator run as a program; docs/m68.md lists what was settled that way).
 *
 * Notation in the comments, per instruction: np = a prefetch (the word in IRC
 * is used, IRC is refilled from au), nr/nw = a data read/write of a word, nR/nW
 * the other word of a long, n = two idle clocks.
 *
 * Sources: M68K-UM, M68K-PRM, SST-68K (observed behaviour).
 */
#include <setjmp.h>
#include <string.h>
#include "m68.h"

static m68_t *M;
static int clk;
static jmp_buf ae_jb;
static int in_group0;               /* address error processing: another one halts */
static uint32_t ae_addr; static int ae_rw, ae_fc, ae_in, ae_vec;
static uint16_t op;                 /* the instruction being executed */

enum { CF = 1, VF = 2, ZF = 4, NF = 8, XF = 16 };
#define SR (M->sr)
#define SUPER ((M->sr >> 13) & 1)
#define FCD (SUPER ? FC_SD : FC_UD)
#define FCP (SUPER ? FC_SP : FC_UP)

/* ---------------------------------------------------------------- the bus */

static void idle(int n) { if (n) { M->bus->idle(M->ctx, n); clk += n; } }

static void addr_error(uint32_t a, int rd, int fc, int uds, int lds)
{
    M->bus->aerr(M->ctx, rd ? M68_RD_AE : M68_WR_AE, a & 0xfffffe, fc, uds, lds);
    clk += 4;
    ae_addr = a; ae_rw = rd; ae_fc = fc; ae_in = 0; ae_vec = 3;
    longjmp(ae_jb, 1);
}
/* a cycle the bus ended with BERR: the same group 0 processing, vector 2 */
static void bus_error(uint32_t a, int rd, int fc)
{
    M->berr = 0;
    ae_addr = a; ae_rw = rd; ae_fc = fc; ae_in = 0; ae_vec = 2;
    longjmp(ae_jb, 1);
}
static uint16_t rd16(uint32_t a, int fc)
{
    if (a & 1) addr_error(a, 1, fc, 1, 1);
    uint16_t v = M->bus->read(M->ctx, M68_RD, a & 0xfffffe, fc, 1, 1);
    clk += 4 + M->wait; M->wait = 0;
    if (M->berr) bus_error(a, 1, fc);
    return v;
}
static uint8_t rd8(uint32_t a, int fc)
{
    int u = !(a & 1);
    uint16_t v = M->bus->read(M->ctx, M68_RD, a & 0xfffffe, fc, u, !u);
    clk += 4 + M->wait; M->wait = 0;
    if (M->berr) bus_error(a, 1, fc);
    return u ? v >> 8 : v & 0xff;
}
static void wr16(uint32_t a, uint16_t v, int fc)
{
    if (a & 1) addr_error(a, 0, fc, 1, 1);
    M->bus->write(M->ctx, M68_WR, a & 0xfffffe, fc, 1, 1, v);
    clk += 4 + M->wait; M->wait = 0;
    if (M->berr) bus_error(a, 0, fc);
}
static void wr8(uint32_t a, uint8_t v, int fc)
{
    int u = !(a & 1);
    M->bus->write(M->ctx, M68_WR, a & 0xfffffe, fc, u, !u, v << 8 | v);
    clk += 4 + M->wait; M->wait = 0;
    if (M->berr) bus_error(a, 0, fc);
}

/* np: the word in IRC is taken (returned), IRC is refilled */
static uint16_t ext(void)
{
    uint16_t v = M->irc;
    M->irc = rd16(M->au, FCP);
    M->au += 2;
    return v;
}
/* the last np of an instruction: IR <- IRC, IRC refilled */
static void pf(void)
{
    M->ir = M->irc;
    M->pc = M->au;
    M->irc = rd16(M->au, FCP);
    M->au += 2;
}
/* the pipeline filled at a new address (branches, jumps, exceptions) */
static void refill(uint32_t a)
{
    M->irc = rd16(a, FCP);
    M->au = a + 2;
    M->ir = M->irc;
    M->pc = a;
    M->irc = rd16(M->au, FCP);
    M->au += 2;
}
/* the first half of a refill, before something else happens */
static void refill1(uint32_t a)
{
    M->irc = rd16(a, FCP);
    M->au = a + 2;
}
static void refill2(void) { M->ir = M->irc; M->pc = M->au - 2; M->irc = rd16(M->au, FCP); M->au += 2; }

/* ---------------------------------------------------------------- registers and flags */

void m68_set_sr(m68_t *m, uint16_t v)
{
    v &= 0xa71f;
    int was = (m->sr >> 13) & 1, now = (v >> 13) & 1;
    if (was != now) {
        if (was) { m->ssp = m->a[7]; m->a[7] = m->usp; }
        else     { m->usp = m->a[7]; m->a[7] = m->ssp; }
    }
    m->sr = v;
}
static void set_sr(uint16_t v) { m68_set_sr(M, v); }
static void set_ccr(uint8_t v) { SR = (SR & 0xff00) | (v & 0x1f); }
static void flag(int f, int on) { if (on) SR |= f; else SR &= ~f; }

static uint32_t mask(int sz) { return sz == 1 ? 0xff : sz == 2 ? 0xffff : 0xffffffff; }
static uint32_t msb(int sz) { return sz == 1 ? 0x80 : sz == 2 ? 0x8000 : 0x80000000; }

static void nz(uint32_t r, int sz) { r &= mask(sz); flag(NF, r & msb(sz)); flag(ZF, r == 0); }
static void logic_flags(uint32_t r, int sz) { nz(r, sz); SR &= ~(VF | CF); }

static uint32_t do_add(uint32_t s, uint32_t d, int sz, int x, int addx)
{
    uint32_t m = mask(sz), h = msb(sz);
    s &= m; d &= m;
    uint64_t r64 = (uint64_t)s + d + x;
    uint32_t r = r64 & m;
    int c = (r64 >> (sz * 8)) & 1;
    flag(CF, c); flag(XF, c);
    flag(VF, (~(s ^ d) & (s ^ r)) & h);
    flag(NF, r & h);
    if (addx) { if (r) SR &= ~ZF; } else flag(ZF, r == 0);
    return r;
}
static uint32_t do_sub(uint32_t s, uint32_t d, int sz, int x, int subx, int cmp)
{
    uint32_t m = mask(sz), h = msb(sz);
    s &= m; d &= m;
    uint64_t r64 = (uint64_t)d - s - x;
    uint32_t r = r64 & m;
    int c = (r64 >> (sz * 8)) & 1;
    flag(CF, c); if (!cmp) flag(XF, c);
    flag(VF, ((s ^ d) & (r ^ d)) & h);
    flag(NF, r & h);
    if (subx) { if (r) SR &= ~ZF; } else flag(ZF, r == 0);
    return r;
}

static int cond(int c)
{
    int C = SR & CF, V = (SR & VF) != 0, Z = SR & ZF, N = (SR & NF) != 0;
    switch (c) {
    case 0: return 1; case 1: return 0;
    case 2: return !C && !Z; case 3: return C || Z;
    case 4: return !C; case 5: return C != 0;
    case 6: return !Z; case 7: return Z != 0;
    case 8: return !V; case 9: return V;
    case 10: return !N; case 11: return N;
    case 12: return N == V; case 13: return N != V;
    case 14: return !Z && N == V; default: return Z || N != V;
    }
}

/* ---------------------------------------------------------------- exceptions */

/* the six-byte frame of group 1 and 2, the vector, the refill */
static void exception_sr(int vec, uint32_t pc_push, int pre, uint16_t old)
{
    set_sr((SR | 0x2000) & ~0x8000);
    idle(pre);
    uint32_t sp = M->a[7];
    wr16(sp - 2, pc_push, FC_SD);
    wr16(sp - 6, old, FC_SD);
    wr16(sp - 4, pc_push >> 16, FC_SD);
    M->a[7] = sp - 6;
    uint32_t hi = rd16(vec * 4, FC_SD);
    uint32_t lo = rd16(vec * 4 + 2, FC_SD);
    uint32_t a = hi << 16 | lo;
    M->irc = rd16(a, FC_SP);         /* (an odd address: an address error, through the frame above) */
    M->au = a + 2;
    idle(2);
    M->ir = M->irc;
    M->pc = M->au;
    M->irc = rd16(M->au, FC_SP);
    M->au += 2;
}

static void exception(int vec, uint32_t pc_push, int pre) { exception_sr(vec, pc_push, pre, SR); }

static void addr_error_frame(void)
{
    uint16_t old = SR;
    uint16_t status = (M->ir & 0xffe0) | (ae_rw << 4) | (ae_in << 3) | ae_fc;
    in_group0 = 1;
    set_sr((SR | 0x2000) & ~0x8000);
    idle(8);
    uint32_t sp = M->a[7], pcv = M->pc;
    wr16(sp - 2, pcv, FC_SD);
    wr16(sp - 6, old, FC_SD);
    wr16(sp - 4, pcv >> 16, FC_SD);
    wr16(sp - 8, M->ir, FC_SD);
    wr16(sp - 10, ae_addr, FC_SD);
    wr16(sp - 14, status, FC_SD);
    wr16(sp - 12, ae_addr >> 16, FC_SD);
    M->a[7] = sp - 14;
    uint32_t hi = rd16(ae_vec * 4, FC_SD);
    uint32_t lo = rd16(ae_vec * 4 + 2, FC_SD);
    uint32_t a = hi << 16 | lo;
    M->irc = rd16(a, FC_SP);
    M->au = a + 2;
    idle(2);
    M->ir = M->irc;
    M->pc = M->au;
    M->irc = rd16(M->au, FC_SP);
    M->au += 2;
    in_group0 = 0;
}

/* An interrupt: 44 clocks, five reads and three writes (M68K-UM 8). The order of
   the cycles is not covered by the vectors: docs/m68.md. */
static void interrupt(int lvl)
{
    uint16_t old = SR;
    /* after STOP the pipeline still holds STOP and its word: the next instruction is at au */
    uint32_t pcv = M->stopped ? M->au : M->au - 4;
    M->stopped = 0;
    set_sr(((SR | 0x2000) & ~0x8000 & ~0x0700) | (lvl << 8));
    idle(6);
    uint32_t sp = M->a[7];
    wr16(sp - 2, pcv, FC_SD);
    int vec = M->bus->iack(M->ctx, lvl);
    clk += 4 + M->wait; M->wait = 0;
    if (vec < 0) vec = 24 + lvl;
    idle(4);
    wr16(sp - 6, old, FC_SD);
    wr16(sp - 4, pcv >> 16, FC_SD);
    M->a[7] = sp - 6;
    uint32_t hi = rd16(vec * 4, FC_SD);
    uint32_t lo = rd16(vec * 4 + 2, FC_SD);
    uint32_t a = hi << 16 | lo;
    M->irc = rd16(a, FC_SP);
    M->au = a + 2;
    idle(2);
    M->ir = M->irc;
    M->pc = M->au;
    M->irc = rd16(M->au, FC_SP);
    M->au += 2;
}

static void illegal(int vec) { exception(vec, M->au - 4, 4); }
static int priv(void) { if (!SUPER) { illegal(8); return 1; } return 0; }

/* ---------------------------------------------------------------- effective addresses */

static uint32_t index_of(uint16_t e)
{
    uint32_t x = (e & 0x8000) ? M->a[(e >> 12) & 7] : M->d[(e >> 12) & 7];
    if (!(e & 0x800)) x = (int16_t)x;
    return x + (int8_t)(e & 0xff);
}

enum { PREDEC_IDLE = 1 };

/* The address of a memory operand (modes 2 to 7), with the extension words
   fetched and the idle clocks of the calculation. */
static uint32_t ea_addr(int mode, int reg, int sz, int flags)
{
    uint32_t a, base;
    switch (mode) {
    case 2: return M->a[reg];
    case 3: a = M->a[reg];
            if (!(sz == 4 && (a & 1))) M->a[reg] += (sz == 1 && reg == 7) ? 2 : sz;  /* a long at an odd address: unchanged */
            return a;
    case 4: if (flags & PREDEC_IDLE) idle(2);
            if (sz != 4) M->pc += 2;
            M->a[reg] -= (sz == 1 && reg == 7) ? 2 : sz; return M->a[reg];
    case 5: return M->a[reg] + (int16_t)ext();
    case 6: idle(2); return M->a[reg] + index_of(ext());
    default:
        switch (reg) {
        case 0: M->pc += 2; return (int16_t)ext();
        case 1: M->pc += 4; a = ext() << 16; return a | ext();
        case 2: base = M->au - 2; return base + (int16_t)ext();
        case 3: base = M->au - 2; idle(2); return base + index_of(ext());
        }
    }
    return 0;
}

static uint32_t rdsz(uint32_t a, int sz, int fc)
{
    if (sz == 1) return rd8(a, fc);
    if (sz == 2) return rd16(a, fc);
    uint32_t hi = rd16(a, fc);
    return hi << 16 | rd16(a + 2, fc);
}
static void wrsz(uint32_t a, uint32_t v, int sz, int fc)
{
    if (sz == 1) wr8(a, v, fc);
    else if (sz == 2) wr16(a, v, fc);
    else { wr16(a, v >> 16, fc); wr16(a + 2, v, fc); }
}
/* a long written low word first (predecrement, read-modify-write) */
static void wr32lo(uint32_t a, uint32_t v, int fc)
{
    if (a & 1) addr_error(a + 2, 0, fc, 1, 1);
    wr16(a + 2, v, fc); wr16(a, v >> 16, fc);
}
static int fc_of(int mode, int reg) { return (mode == 7 && (reg == 2 || reg == 3)) ? FCP : FCD; }

/* read an operand of any mode; *pa gets the address of a memory operand */
static uint32_t ea_read(int mode, int reg, int sz, uint32_t *pa)
{
    if (mode == 0) return M->d[reg] & mask(sz);
    if (mode == 1) return M->a[reg] & mask(sz);
    if (mode == 7 && reg == 4) {
        M->pc += sz == 4 ? 4 : 2;
        if (sz == 1) return ext() & 0xff;
        if (sz == 2) return ext();
        uint32_t hi = ext(); return hi << 16 | ext();
    }
    uint32_t a = ea_addr(mode, reg, sz, PREDEC_IDLE);
    if (pa) *pa = a;
    return rdsz(a, sz, fc_of(mode, reg));
}

static void dreg_write(int reg, uint32_t v, int sz)
{
    uint32_t m = mask(sz);
    M->d[reg] = (M->d[reg] & ~m) | (v & m);
}

/* addressing mode classes */
static int valid_ea(int mode, int reg, const char *allow)
{
    /* allow: d a m + - w x W L p P i  (Dn An (An) (An)+ -(An) d16 d8 abs.W abs.L d16PC d8PC #) */
    static const char k1[] = "dam+-wx";
    char c = mode < 7 ? k1[mode] : (reg == 0 ? 'W' : reg == 1 ? 'L' : reg == 2 ? 'p' : reg == 3 ? 'P' : reg == 4 ? 'i' : 0);
    if (!c) return 0;
    for (; *allow; allow++) if (*allow == c) return 1;
    return 0;
}
#define ALL      "dam+-wxWLpPi"
#define DATA     "dm+-wxWLpPi"
#define MEMALT   "m+-wxWL"
#define DATAALT  "dm+-wxWL"
#define ALTER    "dam+-wxWL"
#define CONTROL  "mwxWLpP"
#define CTLALT   "mwxWL"

/* ---------------------------------------------------------------- instructions */

static int size_of(int bits) { return bits == 0 ? 1 : bits == 1 ? 2 : bits == 2 ? 4 : 0; }

/* ORI ANDI SUBI ADDI EORI CMPI */
static void op_imm(int kind)
{
    int sz = size_of((op >> 6) & 3), mode = (op >> 3) & 7, reg = op & 7;
    if (!sz || !valid_ea(mode, reg, DATAALT)) { illegal(4); return; }
    uint32_t imm = sz == 4 ? (ext() << 16) : 0;
    imm |= ext(); imm &= mask(sz);
    M->pc += sz == 4 ? 4 : 2;
    uint32_t a = 0, d, r = 0;
    if (mode == 0) d = M->d[reg] & mask(sz);
    else { a = ea_addr(mode, reg, sz, PREDEC_IDLE); d = rdsz(a, sz, FCD); }
    switch (kind) {
    case 0: r = d | imm; logic_flags(r, sz); break;
    case 1: r = d & imm; logic_flags(r, sz); break;
    case 2: r = do_sub(imm, d, sz, 0, 0, 0); break;
    case 3: r = do_add(imm, d, sz, 0, 0); break;
    case 5: r = d ^ imm; logic_flags(r, sz); break;
    case 6: do_sub(imm, d, sz, 0, 0, 1); break;
    }
    pf();
    if (mode == 0) {
        if (sz == 4) idle(kind == 6 ? 2 : 4);
        if (kind != 6) dreg_write(reg, r, sz);
    } else if (kind != 6) {
        if (sz == 4) wr32lo(a, r, FCD); else wrsz(a, r, sz, FCD);
    }
}

/* ORI/ANDI/EORI to CCR and SR */
static void op_imm_sr(int kind, int to_sr)
{
    if (to_sr && priv()) return;
    uint16_t imm = ext();
    uint16_t v = to_sr ? SR : (SR & 0xff);
    if (kind == 0) v |= imm; else if (kind == 1) v &= imm; else v ^= imm;
    idle(8);
    if (to_sr) set_sr(v); else set_ccr(v);
    /* the pipeline is filled again from the word after the instruction */
    refill(M->au - 2);
}

/* BTST BCHG BCLR BSET, static (#) and dynamic (Dn) */
static void op_bit(int dynamic)
{
    int kind = (op >> 6) & 3, mode = (op >> 3) & 7, reg = op & 7;
    if (!valid_ea(mode, reg, kind == 0 ? (dynamic ? DATA : "dm+-wxWLpP") : DATAALT)) { illegal(4); return; }
    uint32_t bit = dynamic ? M->d[(op >> 9) & 7] : (ext() & 0xff);
    if (mode == 7 && reg == 4) {                        /* BTST Dn,#imm */
        uint8_t v = ext();
        M->pc += 2;
        flag(ZF, !((v >> (bit & 7)) & 1));
        pf();
        idle(2);
        return;
    }
    if (mode == 0) {
        bit &= 31;
        uint32_t v = M->d[reg];
        flag(ZF, !((v >> bit) & 1));
        pf();
        if (kind == 0) { idle(2); return; }
        if (kind == 1) v ^= 1u << bit; else if (kind == 2) v &= ~(1u << bit); else v |= 1u << bit;
        idle(kind == 2 ? (bit >= 16 ? 6 : 4) : (bit >= 16 ? 4 : 2));
        M->d[reg] = v;
        return;
    }
    bit &= 7;
    uint32_t a = ea_addr(mode, reg, 1, PREDEC_IDLE);
    uint8_t v = rd8(a, fc_of(mode, reg));
    flag(ZF, !((v >> bit) & 1));
    pf();
    if (kind == 0) return;
    if (kind == 1) v ^= 1u << bit; else if (kind == 2) v &= ~(1u << bit); else v |= 1u << bit;
    wr8(a, v, FCD);
}

static void op_movep(void)
{
    int dreg = (op >> 9) & 7, areg = op & 7, opm = (op >> 6) & 7;
    uint32_t a = M->a[areg] + (int16_t)ext();
    switch (opm) {
    case 4: { uint32_t v = rd8(a, FCD) << 8; v |= rd8(a + 2, FCD); dreg_write(dreg, v, 2); break; }
    case 5: { uint32_t v = rd8(a, FCD) << 24; v |= rd8(a + 2, FCD) << 16; v |= rd8(a + 4, FCD) << 8; v |= rd8(a + 6, FCD); M->d[dreg] = v; break; }
    case 6: wr8(a, M->d[dreg] >> 8, FCD); wr8(a + 2, M->d[dreg], FCD); break;
    case 7: wr8(a, M->d[dreg] >> 24, FCD); wr8(a + 2, M->d[dreg] >> 16, FCD); wr8(a + 4, M->d[dreg] >> 8, FCD); wr8(a + 6, M->d[dreg], FCD); break;
    }
    pf();
}

static void line0(void)
{
    if (op & 0x100) {
        if (((op >> 3) & 7) == 1) op_movep(); else op_bit(1);
        return;
    }
    int k = (op >> 9) & 7;
    if ((k == 0 || k == 1 || k == 5) && (op & 0xff) == 0x3c) { op_imm_sr(k == 0 ? 0 : k == 1 ? 1 : 2, 0); return; }
    if ((k == 0 || k == 1 || k == 5) && (op & 0xff) == 0x7c) { op_imm_sr(k == 0 ? 0 : k == 1 ? 1 : 2, 1); return; }
    if (k == 4) { if (((op >> 6) & 3) == 0 ? 1 : 1) op_bit(0); return; }
    if (k == 7) { illegal(4); return; }
    op_imm(k);
}

/* MOVE and MOVEA */
static void op_move(void)
{
    int sz = (op >> 12) == 1 ? 1 : (op >> 12) == 3 ? 2 : 4;
    int smode = (op >> 3) & 7, sreg = op & 7, dmode = (op >> 6) & 7, dreg = (op >> 9) & 7;
    if (!valid_ea(smode, sreg, ALL) || (sz == 1 && smode == 1)) { illegal(4); return; }
    if (dmode == 1) {                                     /* MOVEA */
        if (sz == 1) { illegal(4); return; }
        uint32_t v = ea_read(smode, sreg, sz, 0);
        M->a[dreg] = sz == 2 ? (uint32_t)(int16_t)v : v;
        pf();
        return;
    }
    if (!valid_ea(dmode, dreg, DATAALT)) { illegal(4); return; }
    uint32_t v = ea_read(smode, sreg, sz, 0);
    M->pc = M->au;
    if (dmode == 0) { logic_flags(v, sz); pf(); dreg_write(dreg, v, sz); return; }
    /* An address error on the first write of a long leaves the flags as the low word alone sets them */
    /* MOVE.l: an address error on the first write leaves the flags as they were (from a
       register), or as the low word alone sets them (from memory) */
    if (sz == 4) {
        int imm = smode == 7 && sreg == 4;
        if (smode >= 2 && !imm) { if (dmode == 2 || dmode == 3 || (dmode == 7 && dreg == 1)) logic_flags(v & 0xffff, 2); else logic_flags(v, 4); }
        else if (dmode == 5 || dmode == 6) nz(v, 4);
        else if (dmode >= 4) logic_flags(v, 4);
    }
    uint32_t a;
    if (dmode == 4) {                                     /* -(An): the prefetch first, a long low word first */
        if (sz == 4) {
            uint32_t na = M->a[dreg] - 4;
            uint16_t nirc = rd16(M->au, FCP);             /* IRC refilled; IR follows at the end */
            M->pc = M->au; M->au += 2;
            if (na & 1) addr_error(na + 2, 0, FCD, 1, 1);
            M->a[dreg] = na;
            logic_flags(v, 4);
            wr16(na + 2, v, FCD); wr16(na, v >> 16, FCD);
            M->ir = M->irc; M->irc = nirc;
            return;
        }
        a = ea_addr(dmode, dreg, sz, 0);
        logic_flags(v, sz);
        pf();
        wrsz(a, v, sz, FCD);
        return;
    }
    if (dmode == 7 && dreg == 1) {                        /* abs.L */
        uint32_t hi = ext();
        a = hi << 16 | M->irc;
        if (smode < 2 || (smode == 7 && sreg == 4)) {   /* from a register or #: both words first */
            ext();
            M->pc = M->au - 2;
            if (sz < 4 || !(a & 1)) logic_flags(v, sz);
            wrsz(a, v, sz, FCD);
            pf();
            return;
        }
        if (sz < 4 || !(a & 1)) logic_flags(v, sz);
        wrsz(a, v, sz, FCD);
        ext();
        pf();
        return;
    }
    if (dmode == 3) {                                     /* (An)+: An moves after the write */
        a = M->a[dreg];
        if (sz != 4) logic_flags(v, sz);
        if (a & 1 && sz > 1) { addr_error(a, 0, FCD, 1, 1); }
        logic_flags(v, sz);
        wrsz(a, v, sz, FCD);
        M->a[dreg] += (sz == 1 && dreg == 7) ? 2 : sz;
        pf();
        return;
    }
    if (dmode == 7 && dreg == 0) { a = (int16_t)ext(); }
    else a = ea_addr(dmode, dreg, sz, 0);
    if (sz < 4 || !(a & 1)) logic_flags(v, sz);
    wrsz(a, v, sz, FCD);
    pf();
}

/* NEGX CLR NEG NOT */
static void op_unary(int kind)
{
    int sz = size_of((op >> 6) & 3), mode = (op >> 3) & 7, reg = op & 7;
    if (!valid_ea(mode, reg, DATAALT)) { illegal(4); return; }
    uint32_t a = 0, d, r = 0;
    if (mode == 0) d = M->d[reg] & mask(sz);
    else { a = ea_addr(mode, reg, sz, PREDEC_IDLE); d = rdsz(a, sz, FCD); }
    switch (kind) {
    case 0: r = do_sub(d, 0, sz, (SR & XF) ? 1 : 0, 1, 0); break;
    case 1: r = 0; SR = (SR & ~(NF | VF | CF)) | ZF; break;
    case 2: r = do_sub(d, 0, sz, 0, 0, 0); break;
    case 3: r = ~d; logic_flags(r, sz); break;
    }
    pf();
    if (mode == 0) { if (sz == 4) idle(2); dreg_write(reg, r, sz); }
    else if (sz == 4) wr32lo(a, r, FCD); else wrsz(a, r, sz, FCD);
}

static uint8_t bcd_add(uint8_t s, uint8_t d, int x)
{
    int r = (s & 15) + (d & 15) + x;
    int corf = r > 9 ? 6 : 0;
    r += (s & 0xf0) + (d & 0xf0);
    int bin = r;
    r += corf;
    int c = r > 0x9f;
    if (c) r -= 0xa0;
    flag(CF, c); flag(XF, c);
    flag(VF, ~bin & r & 0x80);
    r &= 0xff;
    flag(NF, r & 0x80);
    if (r) SR &= ~ZF;
    return r;
}
static uint8_t bcd_sub(uint8_t s, uint8_t d, int x)
{
    int lo = (d & 15) - (s & 15) - x;
    int corf = lo < 0 ? 6 : 0;
    int r = d - s - x;
    int bin = r & 0xff;
    int r2 = r - corf;
    int c = r2 < 0 || r < 0;
    if (r < 0) r2 -= 0x60;
    flag(CF, c); flag(XF, c);
    flag(VF, bin & ~r2 & 0x80);
    r2 &= 0xff;
    flag(NF, r2 & 0x80);
    if (r2) SR &= ~ZF;
    return r2;
}

static void op_nbcd(void)
{
    int mode = (op >> 3) & 7, reg = op & 7;
    if (!valid_ea(mode, reg, DATAALT)) { illegal(4); return; }
    if (mode == 0) { uint8_t r = bcd_sub(M->d[reg], 0, (SR & XF) ? 1 : 0); pf(); idle(2); dreg_write(reg, r, 1); return; }
    uint32_t a = ea_addr(mode, reg, 1, PREDEC_IDLE);
    uint8_t d = rd8(a, FCD);
    uint8_t r = bcd_sub(d, 0, (SR & XF) ? 1 : 0);
    pf();
    wr8(a, r, FCD);
}

static void op_movem(int to_regs)
{
    int sz = (op & 0x40) ? 4 : 2, mode = (op >> 3) & 7, reg = op & 7;
    if (!valid_ea(mode, reg, to_regs ? "m+wxWLpP" : "m-wxWL")) { illegal(4); return; }
    uint16_t list = ext();
    M->pc = M->au;
    uint32_t a;
    if (mode == 3 || mode == 4) a = M->a[reg];
    else a = ea_addr(mode, reg, sz, 0);
    M->pc = M->au;
    int fc = fc_of(mode, reg);
    if (to_regs) {
        for (int i = 0; i < 16; i++) if (list & (1 << i)) {
            uint32_t v = sz == 2 ? (uint32_t)(int16_t)rd16(a, fc) : 0;
            if (sz == 4) { v = rd16(a, fc) << 16; v |= rd16(a + 2, fc); }
            if (i < 8) M->d[i] = v; else M->a[i - 8] = v;
            a += sz;
        }
        rd16(a, fc);                    /* one more word is read */
        if (mode == 3) M->a[reg] = a;
        pf();
    } else if (mode == 4) {
        for (int i = 0; i < 16; i++) if (list & (1 << i)) {
            int r = 15 - i;
            uint32_t v = r < 8 ? M->d[r] : M->a[r - 8];
            a -= sz;
            if (sz == 4) wr32lo(a, v, fc); else wr16(a, v, fc);
        }
        M->a[reg] = a;
        pf();
    } else {
        for (int i = 0; i < 16; i++) if (list & (1 << i)) {
            uint32_t v = i < 8 ? M->d[i] : M->a[i - 8];
            wrsz(a, v, sz, fc);
            a += sz;
        }
        pf();
    }
}

static void op_tst(void)
{
    int sz = size_of((op >> 6) & 3), mode = (op >> 3) & 7, reg = op & 7;
    if (!valid_ea(mode, reg, DATAALT)) { illegal(4); return; }
    uint32_t v = ea_read(mode, reg, sz, 0);
    logic_flags(v, sz);
    pf();
}

static void op_tas(void)
{
    int mode = (op >> 3) & 7, reg = op & 7;
    if (!valid_ea(mode, reg, DATAALT)) { illegal(4); return; }
    if (mode == 0) { uint8_t v = M->d[reg]; logic_flags(v, 1); pf(); dreg_write(reg, v | 0x80, 1); return; }
    uint32_t a = ea_addr(mode, reg, 1, PREDEC_IDLE);
    uint8_t v = rd8(a, FCD);
    logic_flags(v, 1);
    idle(2);
    wr8(a, v | 0x80, FCD);
    pf();
}

static void op_chk(void)
{
    int mode = (op >> 3) & 7, reg = op & 7, dreg = (op >> 9) & 7;
    if (!valid_ea(mode, reg, DATA)) { illegal(4); return; }
    int16_t src = ea_read(mode, reg, 2, 0);
    int16_t d = M->d[dreg];
    SR &= ~(VF | CF | ZF | NF);
    if (d == 0) SR |= ZF;
    /* "greater" is the signed comparison, or the sign of src - d where that overflows */
    if (d > src || ((uint16_t)(src - d) & 0x8000)) { flag(NF, d < 0); exception(6, M->au - 2, 8); return; }
    if (d < 0) { SR |= NF; exception(6, M->au - 2, 10); return; }
    idle(6);
    pf();
}

static void op_lea(void)
{
    int mode = (op >> 3) & 7, reg = op & 7;
    if (!valid_ea(mode, reg, CONTROL)) { illegal(4); return; }
    uint32_t a = ea_addr(mode, reg, 4, 0);
    if (mode == 6 || (mode == 7 && reg == 3)) idle(2);
    M->a[(op >> 9) & 7] = a;
    pf();
}

static void push32(uint32_t v)
{
    M->a[7] -= 4;
    wr16(M->a[7], v >> 16, FCD);
    wr16(M->a[7] + 2, v, FCD);
}

static void op_pea(void)
{
    int mode = (op >> 3) & 7, reg = op & 7;
    if (!valid_ea(mode, reg, CONTROL)) { illegal(4); return; }
    uint32_t a = ea_addr(mode, reg, 4, 0);
    if (mode == 6 || (mode == 7 && reg == 3)) idle(2);
    if (mode == 7 && (reg == 0 || reg == 1)) { push32(a); pf(); return; }
    pf();
    push32(a);
}

static void op_jmp_jsr(int jsr)
{
    int mode = (op >> 3) & 7, reg = op & 7;
    if (!valid_ea(mode, reg, CONTROL)) { illegal(4); return; }
    uint32_t a, ret;
    switch (mode) {
    case 2: a = M->a[reg]; ret = M->au - 2; break;
    case 5: idle(2); a = M->a[reg] + (int16_t)M->irc; ret = M->au; break;
    case 6: idle(6); a = M->a[reg] + index_of(M->irc); ret = M->au; break;
    default:
        switch (reg) {
        case 0: idle(2); a = (int16_t)M->irc; ret = M->au; break;
        case 1: { uint32_t hi = ext(); a = hi << 16 | M->irc; ret = M->au; break; }
        case 2: idle(2); a = M->au - 2 + (int16_t)M->irc; ret = M->au; break;
        default: idle(6); a = M->au - 2 + index_of(M->irc); ret = M->au; break;
        }
    }
    if (jsr) M->pc = ret;
    refill1(a);
    if (jsr) push32(ret);
    refill2();
}

static void op_link(void)
{
    int reg = op & 7;
    int16_t d = ext();
    uint32_t v = M->a[reg];
    push32(reg == 7 ? M->a[7] : v);
    M->a[reg] = M->a[7];
    M->a[7] += d;
    pf();
}

static void op_unlk(void)
{
    int reg = op & 7;
    uint32_t a = M->a[reg];
    M->pc += 2;
    uint32_t v = rd16(a, FCD) << 16;
    v |= rd16(a + 2, FCD);
    M->a[7] = a + 4;
    M->a[reg] = v;
    pf();
}

static void op_rts(void)
{
    uint32_t sp = M->a[7];
    uint32_t v = rd16(sp, FCD) << 16;
    v |= rd16(sp + 2, FCD);
    M->a[7] = sp + 4;
    refill(v);
}

static void op_rtr(void)
{
    uint32_t sp = M->a[7];
    uint16_t ccr = rd16(sp, FCD);
    uint32_t v = rd16(sp + 2, FCD) << 16;
    v |= rd16(sp + 4, FCD);
    M->a[7] = sp + 6;
    set_ccr(ccr);
    refill(v);
}

static void op_rte(void)
{
    if (priv()) return;
    uint32_t sp = M->a[7];
    uint16_t sr = rd16(sp, FCD);
    uint32_t v = rd16(sp + 2, FCD) << 16;
    v |= rd16(sp + 4, FCD);
    M->a[7] = sp + 6;
    set_sr(sr);
    refill(v);
}

static void line4(void)
{
    int mode = (op >> 3) & 7, reg = op & 7;
    if ((op & 0x1c0) == 0x180) { op_chk(); return; }
    if ((op & 0x1c0) == 0x1c0) { op_lea(); return; }
    switch ((op >> 8) & 0xf) {
    case 0x0:
        if ((op & 0xc0) == 0xc0) {                      /* MOVE from SR */
            if (!valid_ea(mode, reg, DATAALT)) { illegal(4); return; }
            if (mode == 0) { pf(); idle(2); dreg_write(reg, SR, 2); return; }
            uint32_t a = ea_addr(mode, reg, 2, PREDEC_IDLE);
            rd16(a, FCD);
            pf();
            wr16(a, SR, FCD);
            return;
        }
        op_unary(0); return;
    case 0x2:
        if ((op & 0xc0) == 0xc0) { illegal(4); return; }
        op_unary(1); return;
    case 0x4:
        if ((op & 0xc0) == 0xc0) {                      /* MOVE to CCR */
            if (!valid_ea(mode, reg, DATA)) { illegal(4); return; }
            uint16_t v = ea_read(mode, reg, 2, 0);
            idle(4);
            set_ccr(v);
            refill(M->au - 2);
            return;
        }
        op_unary(2); return;
    case 0x6:
        if ((op & 0xc0) == 0xc0) {                      /* MOVE to SR */
            if (priv()) return;
            if (!valid_ea(mode, reg, DATA)) { illegal(4); return; }
            uint16_t v = ea_read(mode, reg, 2, 0);
            idle(4);
            set_sr(v);
            refill(M->au - 2);
            return;
        }
        op_unary(3); return;
    case 0x8:
        switch ((op >> 6) & 3) {
        case 0: op_nbcd(); return;
        case 1:
            if (mode == 0) { uint32_t v = M->d[reg]; v = v >> 16 | v << 16; logic_flags(v, 4); M->d[reg] = v; pf(); return; }
            op_pea(); return;
        case 2:
            if (mode == 0) { uint32_t v = (uint16_t)(int8_t)M->d[reg]; logic_flags(v, 2); dreg_write(reg, v, 2); pf(); return; }
            op_movem(0); return;
        case 3:
            if (mode == 0) { uint32_t v = (int16_t)M->d[reg]; logic_flags(v, 4); M->d[reg] = v; pf(); return; }
            op_movem(0); return;
        }
        return;
    case 0xa:
        if (op == 0x4afc) { illegal(4); return; }
        if ((op & 0xc0) == 0xc0) { op_tas(); return; }
        op_tst(); return;
    case 0xc:
        if ((op & 0x80) == 0x80) { op_movem(1); return; }
        illegal(4); return;
    case 0xe:
        if ((op & 0xf0) == 0x40) { exception(32 + (op & 15), M->au - 2, 4); return; }      /* TRAP */
        if ((op & 0xf8) == 0x50) { op_link(); return; }
        if ((op & 0xf8) == 0x58) { op_unlk(); return; }
        if ((op & 0xf8) == 0x60) { if (priv()) return; M->usp = M->a[reg]; pf(); return; }
        if ((op & 0xf8) == 0x68) { if (priv()) return; M->a[reg] = M->usp; pf(); return; }
        switch (op) {
        case 0x4e70: if (priv()) return; M->bus->reset_out(M->ctx); idle(128); pf(); return;
        case 0x4e71: pf(); return;
        case 0x4e72: if (priv()) return; set_sr(M->irc); idle(4); M->stopped = 1; return;
        case 0x4e73: op_rte(); return;
        case 0x4e75: op_rts(); return;
        case 0x4e76: if (SR & VF) { uint32_t r = M->au - 2; uint16_t o = SR; set_sr((SR | 0x2000) & ~0x8000); pf(); exception_sr(7, r, 0, o); } else pf(); return;
        case 0x4e77: op_rtr(); return;
        }
        if ((op & 0xc0) == 0x80) { op_jmp_jsr(1); return; }
        if ((op & 0xc0) == 0xc0) { op_jmp_jsr(0); return; }
        illegal(4); return;
    }
    illegal(4);
}

/* ADDQ SUBQ Scc DBcc */
static void line5(void)
{
    int mode = (op >> 3) & 7, reg = op & 7;
    if (((op >> 6) & 3) == 3) {
        int c = (op >> 8) & 15;
        if (mode == 1) {                                /* DBcc */
            if (cond(c)) { idle(4); ext(); pf(); return; }
            uint16_t cnt = M->d[reg] - 1;
            idle(2);
            if (cnt != 0xffff) {
                M->pc = M->au;
                refill(M->au - 2 + (int16_t)M->irc);
                dreg_write(reg, cnt, 2);
                return;
            }
            /* the count has run out: a read at the branch target, then on after the displacement
               (no single-step test has a counter of 0; M68K-UM's 14(3/0)) */
            M->pc = M->au;
            uint32_t fall = M->au;
            refill1(M->au - 2 + (int16_t)M->irc);
            dreg_write(reg, cnt, 2);
            refill(fall);
            return;
        }
        if (!valid_ea(mode, reg, DATAALT)) { illegal(4); return; }
        int t = cond(c);
        if (mode == 0) { pf(); if (t) idle(2); dreg_write(reg, t ? 0xff : 0, 1); return; }
        uint32_t a = ea_addr(mode, reg, 1, PREDEC_IDLE);
        rd8(a, FCD);
        pf();
        wr8(a, t ? 0xff : 0, FCD);
        return;
    }
    int sz = size_of((op >> 6) & 3), sub = op & 0x100;
    uint32_t q = (op >> 9) & 7; if (!q) q = 8;
    if (!valid_ea(mode, reg, ALTER) || (mode == 1 && sz == 1)) { illegal(4); return; }
    if (mode == 1) { pf(); idle(4); M->a[reg] = sub ? M->a[reg] - q : M->a[reg] + q; return; }
    if (mode == 0) {
        uint32_t r = sub ? do_sub(q, M->d[reg], sz, 0, 0, 0) : do_add(q, M->d[reg], sz, 0, 0);
        pf(); if (sz == 4) idle(4);
        dreg_write(reg, r, sz);
        return;
    }
    uint32_t a = ea_addr(mode, reg, sz, PREDEC_IDLE);
    uint32_t d = rdsz(a, sz, FCD);
    uint32_t r = sub ? do_sub(q, d, sz, 0, 0, 0) : do_add(q, d, sz, 0, 0);
    pf();
    if (sz == 4) wr32lo(a, r, FCD); else wrsz(a, r, sz, FCD);
}

/* Bcc BRA BSR */
static void line6(void)
{
    int c = (op >> 8) & 15;
    int32_t disp = (int8_t)(op & 0xff);
    uint32_t base = M->au - 2;
    if (c == 1) {                                       /* BSR */
        uint32_t ret;
        if (disp == 0) { disp = (int16_t)M->irc; ret = M->au; } else ret = M->au - 2;
        idle(2);
        push32(ret);
        M->pc = base + disp;
        refill(base + disp);
        return;
    }
    if (c == 0 || cond(c)) {
        if (disp == 0) disp = (int16_t)M->irc;
        idle(2);
        refill(base + disp);
        return;
    }
    idle(4);
    if (disp == 0) ext();
    pf();
}

static void op_moveq(void)
{
    if (op & 0x100) { illegal(4); return; }
    uint32_t v = (int8_t)op;
    logic_flags(v, 4);
    M->d[(op >> 9) & 7] = v;
    pf();
}

/* ---- MUL and DIV ---- */
static int divu_clocks(uint32_t dividend, uint16_t divisor)
{
    int mc = 38;
    uint32_t hd = (uint32_t)divisor << 16;
    for (int i = 0; i < 15; i++) {
        uint32_t t = dividend;
        dividend <<= 1;
        if (t & 0x80000000u) dividend -= hd;
        else { mc += 2; if (dividend >= hd) { dividend -= hd; mc--; } }
    }
    return mc * 2;
}
static int divs_clocks(int32_t dividend, int16_t divisor)
{
    int mc = 6;
    if (dividend < 0) mc++;
    uint32_t ad = dividend < 0 ? -(uint32_t)dividend : (uint32_t)dividend;
    uint32_t av = divisor < 0 ? -(int32_t)divisor : divisor;
    if ((ad >> 16) >= av) return (mc + 2) * 2;
    mc += 55;
    if (divisor >= 0) { if (dividend >= 0) mc--; else mc++; }
    uint32_t q = ad / av;
    for (int i = 0; i < 15; i++) { if (!(q & 0x8000)) mc++; q <<= 1; }
    return mc * 2;
}

static void op_div(int sgn)
{
    int mode = (op >> 3) & 7, reg = op & 7, dreg = (op >> 9) & 7;
    if (!valid_ea(mode, reg, DATA)) { illegal(4); return; }
    uint16_t s = ea_read(mode, reg, 2, 0);
    uint32_t d = M->d[dreg];
    if (s == 0) {
        SR &= ~(VF | CF);
        exception(5, M->au - 2, 8);
        return;
    }
    if (!sgn) {
        int c = (d >> 16) >= s ? 10 : divu_clocks(d, s);
        idle(c - 4);
        SR &= ~CF;
        if ((d >> 16) >= s) { SR |= VF | NF; SR &= ~ZF; pf(); return; }
        uint32_t q = d / s, r = d % s;
        SR &= ~VF; flag(NF, q & 0x8000); flag(ZF, (q & 0xffff) == 0);
        M->d[dreg] = r << 16 | (q & 0xffff);
        pf();
    } else {
        int32_t sd = d; int16_t sv = s;
        int c = divs_clocks(sd, sv);
        idle(c - 4);
        SR &= ~CF;
        int64_t q = (int64_t)sd / sv, r = (int64_t)sd % sv;
        if (q > 32767 || q < -32768) { SR |= VF | NF; SR &= ~ZF; pf(); return; }
        SR &= ~VF; flag(NF, q & 0x8000); flag(ZF, (q & 0xffff) == 0);
        M->d[dreg] = ((uint32_t)r << 16) | (q & 0xffff);
        pf();
    }
}

static void op_mul(int sgn)
{
    int mode = (op >> 3) & 7, reg = op & 7, dreg = (op >> 9) & 7;
    if (!valid_ea(mode, reg, DATA)) { illegal(4); return; }
    uint16_t s = ea_read(mode, reg, 2, 0);
    int n = 0;
    uint32_t r;
    if (sgn) {
        uint32_t x = (uint32_t)s << 1;
        for (int i = 0; i < 16; i++) if (((x >> i) & 3) == 1 || ((x >> i) & 3) == 2) n++;
        r = (int32_t)(int16_t)s * (int32_t)(int16_t)M->d[dreg];
    } else {
        for (int i = 0; i < 16; i++) if (s & (1 << i)) n++;
        r = (uint32_t)s * (uint16_t)M->d[dreg];
    }
    pf();
    idle(34 + 2 * n);
    logic_flags(r, 4);
    M->d[dreg] = r;
}

/* ABCD SBCD ADDX SUBX: register and -(An) forms */
static void op_x(int kind, int sz)
{
    int rx = (op >> 9) & 7, ry = op & 7, x = (SR & XF) ? 1 : 0;
    if (!(op & 8)) {
        uint32_t r;
        if (kind == 0) r = bcd_add(M->d[ry], M->d[rx], x);
        else if (kind == 1) r = bcd_sub(M->d[ry], M->d[rx], x);
        else if (kind == 2) r = do_add(M->d[ry], M->d[rx], sz, x, 1);
        else r = do_sub(M->d[ry], M->d[rx], sz, x, 1, 0);
        pf();
        if (kind < 2) idle(2); else if (sz == 4) idle(4);
        dreg_write(rx, r, sz);
        return;
    }
    idle(2);
    M->pc += 2;
    uint32_t s, d, as, ad;
    if (sz == 4) {
        if (M->a[ry] & 1) addr_error(M->a[ry] - 2, 1, FCD, 1, 1);
        M->a[ry] -= 2; s = rd16(M->a[ry], FCD); M->a[ry] -= 2; s |= rd16(M->a[ry], FCD) << 16;
        if (M->a[rx] & 1) addr_error(M->a[rx] - 2, 1, FCD, 1, 1);
        M->a[rx] -= 2; d = rd16(M->a[rx], FCD); M->a[rx] -= 2; d |= rd16(M->a[rx], FCD) << 16; ad = M->a[rx];
        uint32_t r = kind == 2 ? do_add(s, d, 4, x, 1) : do_sub(s, d, 4, x, 1, 0);
        wr16(ad + 2, r, FCD);
        pf();
        wr16(ad, r >> 16, FCD);
        return;
    } else {
        M->a[ry] -= (sz == 1 && ry == 7) ? 2 : sz; as = M->a[ry];
        s = rdsz(as, sz, FCD);
        M->a[rx] -= (sz == 1 && rx == 7) ? 2 : sz; ad = M->a[rx];
        d = rdsz(ad, sz, FCD);
    }
    uint32_t r;
    if (kind == 0) r = bcd_add(s, d, x);
    else if (kind == 1) r = bcd_sub(s, d, x);
    else if (kind == 2) r = do_add(s, d, sz, x, 1);
    else r = do_sub(s, d, sz, x, 1, 0);
    pf();
    if (sz == 4) wr32lo(ad, r, FCD); else wrsz(ad, r, sz, FCD);
}

/* OR SUB AND ADD (lines 8, 9, C, D): <ea>,Dn and Dn,<ea>, and the A forms of SUB and ADD */
static void op_arith(int kind)
{
    int mode = (op >> 3) & 7, reg = op & 7, dreg = (op >> 9) & 7, opm = (op >> 6) & 7;
    if (opm == 3 || opm == 7) {                         /* SUBA ADDA */
        int sz = opm == 3 ? 2 : 4;
        if (!valid_ea(mode, reg, ALL)) { illegal(4); return; }
        uint32_t s = ea_read(mode, reg, sz, 0);
        if (sz == 2) s = (int16_t)s;
        pf();
        idle(sz == 2 || mode < 2 || (mode == 7 && reg == 4) ? 4 : 2);
        M->a[dreg] = kind == 1 ? M->a[dreg] - s : M->a[dreg] + s;
        return;
    }
    int sz = size_of(opm & 3);
    if (!(opm & 4)) {                                   /* <ea>,Dn */
        int logic = kind == 0 || kind == 2;
        if (!valid_ea(mode, reg, logic ? DATA : ALL) || (sz == 1 && mode == 1)) { illegal(4); return; }
        uint32_t s = ea_read(mode, reg, sz, 0), d = M->d[dreg], r;
        switch (kind) {
        case 0: r = s | d; logic_flags(r, sz); break;
        case 1: r = do_sub(s, d, sz, 0, 0, 0); break;
        case 2: r = s & d; logic_flags(r, sz); break;
        default: r = do_add(s, d, sz, 0, 0); break;
        }
        pf();
        if (sz == 4) idle(mode < 2 || (mode == 7 && reg == 4) ? 4 : 2);
        dreg_write(dreg, r, sz);
        return;
    }
    /* Dn,<ea>: memory only (the register forms are SBCD, SUBX, ABCD, EXG, ADDX) */
    if (!valid_ea(mode, reg, MEMALT)) { illegal(4); return; }
    uint32_t a = ea_addr(mode, reg, sz, PREDEC_IDLE);
    uint32_t d = rdsz(a, sz, FCD), s = M->d[dreg], r;
    switch (kind) {
    case 0: r = s | d; logic_flags(r, sz); break;
    case 1: r = do_sub(s, d, sz, 0, 0, 0); break;
    case 2: r = s & d; logic_flags(r, sz); break;
    default: r = do_add(s, d, sz, 0, 0); break;
    }
    pf();
    if (sz == 4) wr32lo(a, r, FCD); else wrsz(a, r, sz, FCD);
}

static void line8(void)
{
    int opm = (op >> 6) & 7, mode = (op >> 3) & 7;
    if (opm == 3) { op_div(0); return; }
    if (opm == 7) { op_div(1); return; }
    if (opm == 4 && mode < 2) { op_x(1, 1); return; }
    if (opm >= 4 && mode < 2) { illegal(4); return; }
    op_arith(0);
}
static void line9(void)
{
    int opm = (op >> 6) & 7, mode = (op >> 3) & 7;
    if (opm >= 4 && opm <= 6 && mode < 2) { op_x(3, size_of(opm & 3)); return; }
    op_arith(1);
}
static void lineC(void)
{
    int opm = (op >> 6) & 7, mode = (op >> 3) & 7, rx = (op >> 9) & 7, ry = op & 7;
    if (opm == 3) { op_mul(0); return; }
    if (opm == 7) { op_mul(1); return; }
    if (opm == 4 && mode < 2) { op_x(0, 1); return; }
    if (opm == 5 && mode == 0) { uint32_t t = M->d[rx]; M->d[rx] = M->d[ry]; M->d[ry] = t; pf(); idle(2); return; }
    if (opm == 5 && mode == 1) { uint32_t t = M->a[rx]; M->a[rx] = M->a[ry]; M->a[ry] = t; pf(); idle(2); return; }
    if (opm == 6 && mode == 1) { uint32_t t = M->d[rx]; M->d[rx] = M->a[ry]; M->a[ry] = t; pf(); idle(2); return; }
    if (opm >= 4 && mode < 2) { illegal(4); return; }
    op_arith(2);
}
static void lineD(void)
{
    int opm = (op >> 6) & 7, mode = (op >> 3) & 7;
    if (opm >= 4 && opm <= 6 && mode < 2) { op_x(2, size_of(opm & 3)); return; }
    op_arith(3);
}

/* CMP CMPA CMPM EOR */
static void lineB(void)
{
    int opm = (op >> 6) & 7, mode = (op >> 3) & 7, reg = op & 7, dreg = (op >> 9) & 7;
    if (opm == 3 || opm == 7) {                         /* CMPA */
        int sz = opm == 3 ? 2 : 4;
        if (!valid_ea(mode, reg, ALL)) { illegal(4); return; }
        uint32_t s = ea_read(mode, reg, sz, 0);
        if (sz == 2) s = (int16_t)s;
        do_sub(s, M->a[dreg], 4, 0, 0, 1);
        pf();
        idle(2);
        return;
    }
    int sz = size_of(opm & 3);
    if (opm < 3) {                                      /* CMP */
        if (!valid_ea(mode, reg, ALL) || (sz == 1 && mode == 1)) { illegal(4); return; }
        uint32_t s = ea_read(mode, reg, sz, 0);
        do_sub(s, M->d[dreg], sz, 0, 0, 1);
        pf();
        if (sz == 4) idle(2);
        return;
    }
    if (mode == 1) {                                    /* CMPM */
        M->pc += 2;
        uint32_t as = M->a[reg];
        if (sz == 4 && (as & 1)) { M->a[reg] += 2; addr_error(as, 1, FCD, 1, 1); }
        if (sz != 4) M->a[reg] += (sz == 1 && reg == 7) ? 2 : sz;
        uint32_t s = rdsz(as, sz, FCD);
        if (sz == 4) M->a[reg] += 4;
        uint32_t ad = M->a[dreg];
        uint32_t d = rdsz(ad, sz, FCD);
        M->a[dreg] += (sz == 1 && dreg == 7) ? 2 : sz;
        do_sub(s, d, sz, 0, 0, 1);
        pf();
        return;
    }
    if (!valid_ea(mode, reg, DATAALT)) { illegal(4); return; }  /* EOR */
    if (mode == 0) {
        uint32_t r = M->d[reg] ^ M->d[dreg];
        logic_flags(r, sz); pf(); if (sz == 4) idle(4);
        dreg_write(reg, r, sz);
        return;
    }
    uint32_t a = ea_addr(mode, reg, sz, PREDEC_IDLE);
    uint32_t r = rdsz(a, sz, FCD) ^ M->d[dreg];
    logic_flags(r, sz);
    pf();
    if (sz == 4) wr32lo(a, r, FCD); else wrsz(a, r, sz, FCD);
}

/* shifts and rotates */
static uint32_t shift(int kind, int left, uint32_t v, int cnt, int sz)
{
    uint32_t m = mask(sz), h = msb(sz);
    int bits = sz * 8;
    v &= m;
    int c = 0, vflag = 0;
    int x = (SR & XF) ? 1 : 0;
    if (cnt == 0) {
        SR &= ~(VF | CF);
        if (kind == 2) flag(CF, x);
        nz(v, sz);
        return v;
    }
    for (int i = 0; i < cnt; i++) {
        if (left) {
            c = (v & h) != 0;
            uint32_t nv = (v << 1) & m;
            if (kind == 2) nv |= x;
            else if (kind == 3) nv |= c;
            if (kind == 0 && ((nv ^ v) & h)) vflag = 1;
            v = nv;
        } else {
            c = v & 1;
            uint32_t nv = v >> 1;
            if (kind == 0) nv |= v & h;
            else if (kind == 2) nv |= x ? h : 0;
            else if (kind == 3) nv |= c ? h : 0;
            v = nv;
        }
        if (kind == 2) x = c;
    }
    (void)bits;
    flag(CF, c);
    if (kind != 3) flag(XF, kind == 2 ? x : c);
    flag(VF, vflag);
    nz(v, sz);
    return v;
}

static void lineE(void)
{
    int szb = (op >> 6) & 3, left = (op >> 8) & 1;
    if (szb == 3) {                                     /* memory, one bit */
        int kind = (op >> 9) & 7, mode = (op >> 3) & 7, reg = op & 7;
        if (kind > 3 || !valid_ea(mode, reg, MEMALT)) { illegal(4); return; }
        uint32_t a = ea_addr(mode, reg, 2, PREDEC_IDLE);
        uint32_t v = rd16(a, FCD);
        v = shift(kind, left, v, 1, 2);
        pf();
        wr16(a, v, FCD);
        return;
    }
    int sz = size_of(szb), kind = (op >> 3) & 3, reg = op & 7, c = (op >> 9) & 7;
    int cnt = (op & 0x20) ? (int)(M->d[c] & 63) : (c ? c : 8);
    uint32_t v = shift(kind, left, M->d[reg], cnt, sz);
    pf();
    idle((sz == 4 ? 4 : 2) + 2 * cnt);
    dreg_write(reg, v, sz);
}

/* ---------------------------------------------------------------- one step */

void m68_init(m68_t *m, const m68_bus_t *bus, void *ctx)
{
    memset(m, 0, sizeof *m);
    m->bus = bus; m->ctx = ctx;
    m->sr = 0x2700;
}

void m68_reset(m68_t *m)
{
    M = m; clk = 0;
    m->sr = 0x2700; m->stopped = m->halted = 0;
    idle(16);
    uint32_t v = rd16(0, FC_SP) << 16; v |= rd16(2, FC_SP);
    m->a[7] = v;
    v = rd16(4, FC_SP) << 16; v |= rd16(6, FC_SP);
    refill(v);
    m->clocks += clk;
}

int m68_step(m68_t *m)
{
    M = m; clk = 0;
    if (m->halted) { idle(4); m->clocks += clk; return clk; }
    if (setjmp(ae_jb)) {
        if (in_group0) { m->halted = 1; in_group0 = 0; m->clocks += clk; return clk; }
        if (setjmp(ae_jb)) { m->halted = 1; in_group0 = 0; m->clocks += clk; return clk; }
        addr_error_frame();
        m->clocks += clk;
        return clk;
    }
    /* trace, then interrupts, before the next instruction (M68K-UM 6.3) */
    if (m->trace_pending) {
        m->trace_pending = 0; m->stopped = 0;
        exception(9, m->au - 4, 4);
        m->clocks += clk; return clk;
    }
    int lvl = m->ipl & 7;
    int nmi = lvl == 7 && m->last_ipl != 7;
    m->last_ipl = lvl;
    if (lvl > ((m->sr >> 8) & 7) || nmi) {
        interrupt(lvl);
        m->clocks += clk; return clk;
    }
    if (m->stopped) { idle(4); m->clocks += clk; return clk; }
    int tracing = m->sr & 0x8000;
    op = m->ir;
    m->pc = m->au - 2;
    switch (op >> 12) {
    case 0x0: line0(); break;
    case 0x1: case 0x2: case 0x3: op_move(); break;
    case 0x4: line4(); break;
    case 0x5: line5(); break;
    case 0x6: line6(); break;
    case 0x7: op_moveq(); break;
    case 0x8: line8(); break;
    case 0x9: line9(); break;
    case 0xa: illegal(10); break;
    case 0xb: lineB(); break;
    case 0xc: lineC(); break;
    case 0xd: lineD(); break;
    case 0xe: lineE(); break;
    case 0xf: illegal(11); break;
    }
    if (tracing && !m->halted) m->trace_pending = 1;
    m->clocks += clk;
    return clk;
}
