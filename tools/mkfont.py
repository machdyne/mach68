#!/usr/bin/env python3
# mach65 -- the 8 x 8 font as a ROM for the menu's text:
#   mkfont.py roms/common/font8x8.mem out.hex
# 256 characters of eight rows, a byte a row, the left dot the top bit;
# the font's 192 glyphs are characters 20h to DFh, the rest blank.
import sys
rows = [l.split() for l in open(sys.argv[1]) if l.strip()]
assert len(rows) == 192 * 8
out = ["00"] * (256 * 8)
for i, r in enumerate(rows):
    out[0x20 * 8 + i] = "%02x" % int("".join(r), 2)
open(sys.argv[2], "w").write("\n".join(out) + "\n")
