#!/usr/bin/env python3
# (copied from mach65 ee790d0 with the 68000 machines added; docs/reuse.md)
# mach65/mach68 -- PLL settings for the locked display.
#
# The display is the master: a machine line is exactly K display lines
# of H pixel clocks, so the pixel clock a machine needs is
#     pclk = (machine's line rate) * K * H
# and the PLL has to make five times that (the DVI bit clock) from the
# board's 48 MHz. H may move a little off the standard's 800; this
# looks for the H and the dividers that come closest, for one PLL
# (feedback from CLKOP, as Mach86 and Zeitlos use it) and for two in a
# row, and prints the error in parts per million.
#
#   pllfind.py            for every machine: the best with one PLL, the best with two, and H = 800
#   pllfind.py nes        one machine, more candidates
#
# Sources: ECP5-PLL (the limits: phase detector 3.125 to 400 MHz, VCO
# 400 to 800 MHz, the divider ranges); the machines' clocks in
# docs/timing.md.
import sys
from fractions import Fraction as F

FIN = 48e6
NTSC = F(315_000_000, 88)           # the colour subcarrier, 3.579545... MHz
MACHINES = {
    # name: (master clock, master clocks a line, display lines a machine line, lines a frame, note)
    "nes":     (NTSC * 6, 1364, 2, 262, "NES, SNES (NTSC): 341 dots of 4 clocks"),
    "a2600":   (NTSC,      228, 2, 262, "Atari 2600 (NTSC): 228 colour clocks; lines a frame are the game's"),
    "apple2e": (NTSC * 4,  912, 2, 262, "Apple IIe (NTSC): 65 cycles, one of them long"),
    "pce":     (NTSC * 6, 1365, 2, 263, "PC Engine: 1365 clocks"),
    # mach68 (docs/timing.md): the master clocks and line lengths are from the machines' published
    # figures as remembered; the ST's line counts are to be confirmed against Atari's documents in Phase 2.
    "st_pal":  (F(32_084_988), 2048, 2, 313, "Atari ST (PAL colour): 512 CPU cycles of 4 clocks a line"),
    "st_ntsc": (F(32_042_450), 2032, 2, 263, "Atari ST (NTSC colour): 508 CPU cycles a line"),
    "st_mono": (F(32_084_988),  896, 1, 501, "Atari ST (monochrome, PAL machine): 224 CPU cycles a line, not doubled"),
    "amiga_pal":  (F(28_375_160), 1816, 2, 313, "Amiga (PAL): 227 colour clocks of 8 clocks a line"),
    "amiga_ntsc": (NTSC * 8,      1820, 2, 263, "Amiga (NTSC): 227.5 colour clocks a line on average"),
}
PFD_MIN, PFD_MAX = 3.125e6, 400e6
VCO_MIN, VCO_MAX = 400e6, 800e6
PFD2_MIN = 6e6          # the second PLL of two: not too slow a phase detector, for its jitter

def one_pll(fin, want, out_mult=1, pfd_min=PFD_MIN):
    """Best fin*FB/I for `want`, with an output divider OP so that the VCO is in range.
    out_mult: the VCO must also divide down to want/out_mult (the pixel clock)."""
    best = []
    for i in range(1, 129):
        pfd = fin / i
        if not (pfd_min <= pfd <= PFD_MAX): continue
        fb = round(want * i / fin)
        for f in (fb - 1, fb, fb + 1):
            if not 1 <= f <= 80: continue
            out = fin * f / i
            ops = [op for op in range(1, 129) if VCO_MIN <= out * op <= VCO_MAX and op * out_mult <= 128]
            if not ops: continue
            best.append((abs(out / want - 1), out, i, f, ops[len(ops) // 2]))
    best.sort()
    return best

def two_plls(fin, want):
    best = []
    for i1 in range(1, 16):
        for f1 in range(1, 81):
            mid = fin * f1 / i1
            if not (10e6 <= mid <= 200e6): continue
            ops1 = [op for op in range(1, 129) if VCO_MIN <= mid * op <= VCO_MAX]
            if not ops1: continue
            c = one_pll(mid, want, 5, PFD2_MIN)
            if c:
                e, out, i2, f2, op2 = c[0]
                best.append((e, out, (i1, f1, ops1[len(ops1) // 2]), (i2, f2, op2), mid))
    best.sort()
    return best

def report(name, verbose):
    mclk, per_line, k, lines, note = MACHINES[name]
    line_rate = float(mclk / per_line)
    print("%s -- %s" % (name, note))
    print("  line rate %.4f Hz, frame rate %.4f Hz at %d lines" % (line_rate, line_rate / lines, lines))
    rows = []
    for h in range(790, 811):
        pclk = line_rate * k * h
        if pclk < 25_000_000: continue
        c1 = one_pll(FIN, pclk * 5, 5)
        if c1: rows.append((c1[0][0], h, 1, c1[0], pclk))
        c2 = two_plls(FIN, pclk * 5)
        if c2: rows.append((c2[0][0], h, 2, c2[0], pclk))
    one = sorted(r for r in rows if r[2] == 1)[: (4 if verbose else 1)]
    two = sorted(r for r in rows if r[2] == 2)[: (6 if verbose else 1)]
    std = [r for r in rows if r[1] == 800]
    for e, h, n, c, pclk in one + two + ([] if verbose else [r for r in std if r not in one + two]):
        if n == 1:
            _, out, i, f, op = c
            print("  H=%d pclk %.6f MHz: one PLL  CLKI_DIV=%d CLKFB_DIV=%d CLKOP_DIV=%d CLKOS_DIV=%d -> %.6f MHz, %+.1f ppm"
                  % (h, pclk / 1e6, i, f, op, op * 5, out / 5e6, (out / (pclk * 5) - 1) * 1e6))
        else:
            _, out, a, b, mid = c
            print("  H=%d pclk %.6f MHz: two PLLs 48 -> %.4f MHz (I=%d FB=%d OP=%d) -> (I=%d FB=%d OP=%d OS=%d) -> %.6f MHz, %+.1f ppm"
                  % (h, pclk / 1e6, mid / 1e6, a[0], a[1], a[2], b[0], b[1], b[2], b[2] * 5, out / 5e6, (out / (pclk * 5) - 1) * 1e6))
    print()

if __name__ == "__main__":
    names = sys.argv[1:] or list(MACHINES)
    for n in names: report(n, len(sys.argv) > 1)
