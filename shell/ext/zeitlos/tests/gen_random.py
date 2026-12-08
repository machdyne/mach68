#!/usr/bin/env python3
"""
Randomised differential test for zeitlos32.

Generates a long straight-line RV32IM program, executes it against a
golden model written here in Python, and emits an assembly file that
checks every architectural register against the model's answer.

Why this exists alongside the directed tests in prog/: a directed test
only finds bugs someone thought of. This finds the ones nobody did --
operand patterns, shift amounts and sign combinations that no hand
written test would bother with, in sequences long enough that a
register left stale by one instruction shows up in the next fifty.

What it deliberately does NOT do:

  - branches or jumps. Control flow is covered directly by
    prog/t_branch.S, and modelling it here would mean either
    generating loops that may not terminate or generating branches
    that are always taken, neither of which is worth the complexity.
  - x31 is never touched, so the epilogue has a base register to dump
    through.
  - x30 is a read-only scratch base pointer, so loads and stores have
    somewhere safe to go.

The random body is emitted as raw .word encodings rather than
mnemonics. That is on purpose: it pins the exact instruction bits the
core must decode, keeps the program counter exactly predictable (no
pseudo-instruction expanding to one word here and two words there),
and means the assembler cannot quietly "help".

Usage:
  ./gen_random.py --seed 1 --count 400 > prog/t_random1.S
"""

import argparse
import random

M32 = 0xffffffff

SCRATCH = 0x8000          # base for loads/stores, well clear of the code
DUMP = 0x9000             # where the epilogue writes the register file
BODY_ORG = 0x400          # fixed address of the random body

BASE_REG = 30             # holds SCRATCH, never written
DUMP_REG = 31             # untouched by the body, used by the epilogue


def s32(v):
    v &= M32
    return v - (1 << 32) if v & 0x80000000 else v


def u32(v):
    return v & M32


# ---------------------------------------------------------------- encode

def r_type(f7, rs2, rs1, f3, rd, op):
    return (f7 << 25) | (rs2 << 20) | (rs1 << 15) | (f3 << 12) | (rd << 7) | op


def i_type(imm, rs1, f3, rd, op):
    return ((imm & 0xfff) << 20) | (rs1 << 15) | (f3 << 12) | (rd << 7) | op


def s_type(imm, rs2, rs1, f3, op):
    imm &= 0xfff
    return ((imm >> 5) << 25) | (rs2 << 20) | (rs1 << 15) | (f3 << 12) | \
           ((imm & 0x1f) << 7) | op


def u_type(imm20, rd, op):
    return ((imm20 & 0xfffff) << 12) | (rd << 7) | op


# ---------------------------------------------------------------- model

class Model:
    def __init__(self):
        self.x = [0] * 32
        self.mem = bytearray(1024)      # the scratch region only
        self.pc = BODY_ORG

    def rd(self, r):
        return 0 if r == 0 else self.x[r]

    def wr(self, r, v):
        if r != 0:
            self.x[r] = u32(v)

    def load(self, addr, size, signed):
        off = addr - SCRATCH
        assert 0 <= off < len(self.mem) - 4, "generator produced a bad address"
        v = int.from_bytes(self.mem[off:off + size], "little")
        if signed and v & (1 << (size * 8 - 1)):
            v -= 1 << (size * 8)
        return u32(v)

    def store(self, addr, size, val):
        off = addr - SCRATCH
        assert 0 <= off < len(self.mem) - 4, "generator produced a bad address"
        self.mem[off:off + size] = (val & ((1 << (size * 8)) - 1)).to_bytes(size, "little")


def alu_rr(f3, f7, a, b):
    if f7 == 0x01:                              # RV32M
        sa, sb = s32(a), s32(b)
        if f3 == 0:
            return u32(a * b)
        if f3 == 1:
            return u32((sa * sb) >> 32)
        if f3 == 2:
            return u32((sa * b) >> 32)
        if f3 == 3:
            return u32((a * b) >> 32)
        if f3 == 4:                             # div
            if b == 0:
                return M32
            if a == 0x80000000 and b == M32:
                return 0x80000000
            q = abs(sa) // abs(sb)
            return u32(-q if (sa < 0) != (sb < 0) else q)
        if f3 == 5:                             # divu
            return M32 if b == 0 else u32(a // b)
        if f3 == 6:                             # rem
            if b == 0:
                return u32(a)
            if a == 0x80000000 and b == M32:
                return 0
            r = abs(sa) % abs(sb)
            return u32(-r if sa < 0 else r)
        return u32(a) if b == 0 else u32(a % b)  # remu

    sub = (f7 == 0x20)
    if f3 == 0:
        return u32(a - b) if sub else u32(a + b)
    if f3 == 1:
        return u32(a << (b & 31))
    if f3 == 2:
        return 1 if s32(a) < s32(b) else 0
    if f3 == 3:
        return 1 if a < b else 0
    if f3 == 4:
        return a ^ b
    if f3 == 5:
        return u32(s32(a) >> (b & 31)) if sub else (a >> (b & 31))
    if f3 == 6:
        return a | b
    return a & b


# ------------------------------------------------- compressed (--compressed)
#
# RV32C as the 32-bit instructions it stands for, per the RISC-V manual's
# "C" chapter, written apart from ../zeitlos32_cexp.v (which is checked
# against LLVM's tables; mach65's sim/zeitlos32c checks the two agree).
# Used backwards: a body instruction that some parcel expands to may be
# emitted as that parcel. HINTs (rd = x0) and reserved forms are left
# out, so every parcel used is one the manual defines.

def _bits(v, hi, lo):
    return (v >> lo) & ((1 << (hi - lo + 1)) - 1)

def _sx(v, n):
    return v - (1 << n) if v & (1 << (n - 1)) else v

def cexpand(c):
    """The 32-bit instruction a defined, non-HINT RV32C parcel stands for, or None."""
    op, f3 = c & 3, c >> 13
    rd = _bits(c, 11, 7); rs2 = _bits(c, 6, 2)
    rdp = 8 + _bits(c, 4, 2); rs1p = 8 + _bits(c, 9, 7)
    imm6 = _sx((_bits(c, 12, 12) << 5) | _bits(c, 6, 2), 6)
    if op == 0:
        if f3 == 0:                                         # c.addi4spn
            nz = (_bits(c, 10, 7) << 6) | (_bits(c, 12, 11) << 4) | (_bits(c, 5, 5) << 3) | (_bits(c, 6, 6) << 2)
            return i_type(nz, 2, 0, rdp, 0x13) if nz else None
        off = (_bits(c, 5, 5) << 6) | (_bits(c, 12, 10) << 3) | (_bits(c, 6, 6) << 2)
        if f3 == 2: return i_type(off, rs1p, 2, rdp, 0x03)  # c.lw
        if f3 == 6: return s_type(off, rdp, rs1p, 2, 0x23)  # c.sw
        return None
    if op == 1:
        if f3 == 0:                                         # c.addi
            return i_type(imm6, rd, 0, rd, 0x13) if rd and imm6 else None
        if f3 == 2:                                         # c.li
            return i_type(imm6, 0, 0, rd, 0x13) if rd else None
        if f3 == 3:
            if rd == 2:                                     # c.addi16sp
                nz = _sx((_bits(c, 12, 12) << 9) | (_bits(c, 4, 3) << 7) | (_bits(c, 5, 5) << 6) |
                         (_bits(c, 2, 2) << 5) | (_bits(c, 6, 6) << 4), 10)
                return i_type(nz, 2, 0, 2, 0x13) if nz else None
            return u_type(imm6 & 0xfffff, rd, 0x37) if rd and imm6 else None   # c.lui
        if f3 == 4:
            f2 = _bits(c, 11, 10); sh = _bits(c, 6, 2)
            if f2 in (0, 1):                                # c.srli, c.srai
                if _bits(c, 12, 12) or not sh: return None
                return i_type(((0x20 if f2 else 0) << 5) | sh, rs1p, 5, rs1p, 0x13)
            if f2 == 2: return i_type(imm6, rs1p, 7, rs1p, 0x13)      # c.andi
            if _bits(c, 12, 12): return None
            f3r, f7 = [(0, 0x20), (4, 0), (6, 0), (7, 0)][_bits(c, 6, 5)]  # c.sub c.xor c.or c.and
            return r_type(f7, rdp, rs1p, f3r, rs1p, 0x33)
        return None                                         # jumps and branches: the body has none
    if op == 2:
        if f3 == 0:                                         # c.slli
            sh = _bits(c, 6, 2)
            return i_type(sh, rd, 1, rd, 0x13) if rd and sh and not _bits(c, 12, 12) else None
        if f3 == 4 and rs2 and rd:
            if _bits(c, 12, 12): return r_type(0, rs2, rd, 0, rd, 0x33)   # c.add
            return r_type(0, rs2, 0, 0, rd, 0x33)                         # c.mv
        return None                                         # sp loads and stores: the body has none
    return None

def run_c(m, w):
    """The model runs a parcel's 32-bit form (the kinds cparcel() picks)."""
    op, rd, f3 = w & 0x7f, _bits(w, 11, 7), _bits(w, 14, 12)
    a, b = m.rd(_bits(w, 19, 15)), m.rd(_bits(w, 24, 20))
    if op == 0x37:
        m.wr(rd, u32((w >> 12) << 12))
    elif op == 0x33:
        m.wr(rd, alu_rr(f3, w >> 25, a, b))
    elif f3 in (1, 5):
        m.wr(rd, alu_rr(f3, w >> 25, a, _bits(w, 24, 20)))
    else:
        m.wr(rd, alu_rr(f3, 0x00, a, u32(_sx(w >> 20, 12))))

def cparcel(crnd):
    """A random parcel the body can use: a register form (no loads or
    stores, whose base would be a random register), and none of the two
    harness registers."""
    while True:
        c = crnd.randrange(0, 65536)
        w = cexpand(c) if c & 3 != 3 else None
        if w is None or (w & 0x7f) not in (0x13, 0x33, 0x37):
            continue
        if _bits(w, 11, 7) >= 30 or _bits(w, 19, 15) >= 30 or ((w & 0x7f) == 0x33 and _bits(w, 24, 20) >= 30):
            continue
        return c, w

_CINV = None
def compress(word):
    """A parcel standing for `word`, or None."""
    global _CINV
    if _CINV is None:
        _CINV = {}
        for c in range(65536):
            if c & 3 != 3:
                w = cexpand(c)
                if w is not None:
                    _CINV.setdefault(w, c)
    return _CINV.get(word)


# ---------------------------------------------------------------- generate

RR = [(0, 0x00), (0, 0x20), (1, 0x00), (2, 0x00), (3, 0x00),
      (4, 0x00), (5, 0x00), (5, 0x20), (6, 0x00), (7, 0x00)]
RM = [(f3, 0x01) for f3 in range(8)]
II = [0, 2, 3, 4, 6, 7]
LD = [(0, 1, True), (1, 2, True), (2, 4, True), (4, 1, False), (5, 2, False)]
ST = [(0, 1), (1, 2), (2, 4)]


def pick_rd(rnd):
    # never x0 (writes vanish and the check would be vacuous), never
    # the two harness registers
    return rnd.choice([r for r in range(1, 30)])


def pick_rs(rnd):
    return rnd.randrange(0, 30)


def generate(seed, count, use_m, compressed=0.0):
    rnd = random.Random(seed)
    crnd = random.Random(seed * 7919 + 1)     # --compressed's own choices
    m = Model()

    # seed the register file with values chosen to hit the interesting
    # cases far more often than uniform randomness would
    interesting = [0, 1, 2, 0xffffffff, 0x80000000, 0x7fffffff,
                   0xffff, 0x10000, 0xdeadbeef, 0xaaaaaaaa, 0x55555555,
                   31, 32, 33]
    init = {}
    for r in range(1, 30):
        init[r] = rnd.choice(interesting) if rnd.random() < 0.4 \
            else rnd.getrandbits(32)
        m.x[r] = init[r]
    m.x[BASE_REG] = SCRATCH

    body = []
    for _ in range(count):
        # --compressed: besides the main stream, instructions shaped for
        # RV32C (random registers seldom fit it), from crnd
        if compressed and crnd.random() < 0.5:
            c, w = cparcel(crnd)
            run_c(m, w)
            body.append(("h", c))
            m.pc += 2
        pc = m.pc
        kind = rnd.random()

        if kind < 0.34:                                     # OP
            f3, f7 = rnd.choice(RM if (use_m and rnd.random() < 0.35) else RR)
            rd, rs1, rs2 = pick_rd(rnd), pick_rs(rnd), pick_rs(rnd)
            word = r_type(f7, rs2, rs1, f3, rd, 0x33)
            m.wr(rd, alu_rr(f3, f7, m.rd(rs1), m.rd(rs2)))

        elif kind < 0.60:                                   # OP-IMM
            rd, rs1 = pick_rd(rnd), pick_rs(rnd)
            if rnd.random() < 0.3:                          # shift-immediate
                f3 = rnd.choice([1, 5])
                sh = rnd.randrange(0, 32)
                f7 = 0x20 if (f3 == 5 and rnd.random() < 0.5) else 0x00
                word = i_type((f7 << 5) | sh, rs1, f3, rd, 0x13)
                m.wr(rd, alu_rr(f3, f7, m.rd(rs1), sh))
            else:
                f3 = rnd.choice(II)
                imm = rnd.randrange(-2048, 2048)
                word = i_type(imm, rs1, f3, rd, 0x13)
                m.wr(rd, alu_rr(f3, 0x00, m.rd(rs1), u32(imm)))

        elif kind < 0.68:                                   # LUI
            rd, imm20 = pick_rd(rnd), rnd.getrandbits(20)
            word = u_type(imm20, rd, 0x37)
            m.wr(rd, u32(imm20 << 12))

        elif kind < 0.74:                                   # AUIPC
            rd, imm20 = pick_rd(rnd), rnd.getrandbits(20)
            word = u_type(imm20, rd, 0x17)
            m.wr(rd, u32(pc + (imm20 << 12)))

        elif kind < 0.87:                                   # LOAD
            f3, size, signed = rnd.choice(LD)
            rd = pick_rd(rnd)
            off = rnd.randrange(0, 256) & ~(size - 1)
            word = i_type(off, BASE_REG, f3, rd, 0x03)
            m.wr(rd, m.load(SCRATCH + off, size, signed))

        else:                                               # STORE
            f3, size = rnd.choice(ST)
            rs2 = pick_rs(rnd)
            off = rnd.randrange(0, 256) & ~(size - 1)
            word = s_type(off, rs2, BASE_REG, f3, 0x23)
            m.store(SCRATCH + off, size, m.rd(rs2))

        # --compressed: the same program (the main stream of choices is
        # untouched), with the instructions RV32C can say said in 16 bits
        c = compress(word) if compressed else None
        if c is not None and crnd.random() < compressed:
            body.append(("h", c))
            m.pc += 2
        else:
            body.append(("w", word))
            m.pc += 4

    return init, body, m


# ---------------------------------------------------------------- emit

def emit(seed, count, init, body, m, use_m):
    out = []
    a = out.append

    a("/*")
    a(" * zeitlos32 -- randomised differential test.")
    a(" *")
    a(" * GENERATED by tests/gen_random.py -- do not edit. Regenerate with:")
    a(f" *   ./gen_random.py --seed {seed} --count {count}"
      f"{'' if use_m else ' --no-m'} > this-file")
    a(" *")
    a(f" * {count} straight-line instructions against a golden model, then a")
    a(" * check of all 30 architectural registers the body may write, plus")
    a(" * the scratch memory it wrote through.")
    a(" *")
    a(" * A failing check id is the register number that disagreed (1-30) or")
    a(" * 100 + the word index for a memory mismatch. To see WHICH")
    a(" * instruction did it, disassemble: `make dis T=<this test>`.")
    a(" */")
    a("")
    a('#include "test.h"')
    a("")
    a(f"#define SCRATCH 0x{SCRATCH:08x}")
    a(f"#define DUMP    0x{DUMP:08x}")
    a("")
    a("\t.section .text")
    a("\t.globl _start")
    a("_start:")
    a("\tj\t_test_main")
    a("\tnop")
    a("\tnop")
    a("\tnop")
    a("\t.org 0x10")
    a("_irq_vec:")
    a("\tli\tt0, TEST_PORT")
    a("\tli\tt1, 9999")
    a("\tsw\tt1, 0(t0)")
    a(".Lirqhang:")
    a("\tj\t.Lirqhang")
    a("")
    a("\t.org 0x100")
    a("_test_main:")
    a("")
    a("\t/* clear the scratch region: the model starts it at zero */")
    a(f"\tli\tx{BASE_REG}, SCRATCH")
    a("\tli\tt0, 0")
    a(".Lclr:")
    a(f"\tadd\tt1, x{BASE_REG}, t0")
    a("\tsw\tx0, 0(t1)")
    a("\taddi\tt0, t0, 4")
    a("\tli\tt2, 512")
    a("\tblt\tt0, t2, .Lclr")
    a("")
    a("\t/* seed the register file */")
    for r in sorted(init):
        if r == BASE_REG:
            continue
        a(f"\tli\tx{r}, 0x{init[r]:08x}")
    a(f"\tli\tx{BASE_REG}, SCRATCH")
    a("")
    a("\t/* Jump over the padding .org leaves behind -- it is zero")
    a("\t * filled, and a word of zeroes is not a valid instruction. */")
    a("\tj\t.Lbody")
    a("")
    a("\t/* ---- the random body ---- */")
    a("\t/* At a fixed address so the model can predict auipc. */")
    a(f"\t.org 0x{BODY_ORG:x}")
    a(".Lbody:")
    for k, w in body:
        a(f"\t.hword\t0x{w:04x}" if k == "h" else f"\t.word\t0x{w:08x}")
    a("")
    a("\t/* ---- dump and compare ---- */")
    a(f"\tli\tx{DUMP_REG}, DUMP")
    for r in range(1, 30):
        a(f"\tsw\tx{r}, {r * 4}(x{DUMP_REG})")
    a(f"\tsw\tx{BASE_REG}, {BASE_REG * 4}(x{DUMP_REG})")
    a("")
    for r in list(range(1, 30)) + [BASE_REG]:
        a(f"\tlw\ta0, {r * 4}(x{DUMP_REG})")
        a(f"\tCHECK_EQ {r}, a0, 0x{m.rd(r):08x}")
    a("")
    a("\t/* ---- and the memory the stores went to ---- */")
    a(f"\tli\tx{DUMP_REG}, SCRATCH")
    for i in range(64):
        want = int.from_bytes(m.mem[i * 4:i * 4 + 4], "little")
        a(f"\tlw\ta0, {i * 4}(x{DUMP_REG})")
        a(f"\tCHECK_EQ {100 + i}, a0, 0x{want:08x}")
    a("")
    a("\tTEST_PASS")
    return "\n".join(out) + "\n"


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--seed", type=int, default=1)
    p.add_argument("--count", type=int, default=400)
    p.add_argument("--no-m", action="store_true",
                   help="omit RV32M, for testing an ENABLE_MUL=0 build")
    p.add_argument("--compressed", type=float, default=0.0, metavar="P",
                   help="say an instruction in 16 bits, where RV32C can, with probability P "
                        "(for a core built with ENABLE_COMPRESSED)")
    args = p.parse_args()

    use_m = not args.no_m
    init, body, m = generate(args.seed, args.count, use_m, args.compressed)
    print(emit(args.seed, args.count, init, body, m, use_m), end="")


if __name__ == "__main__":
    main()
