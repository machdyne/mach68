#!/usr/bin/env python3
# mach65 -- a binary as 32-bit words, low byte first, one a line, for
# $readmemh:  bin2hex32.py in.bin out.hex words
import sys
d = open(sys.argv[1], "rb").read()
n = int(sys.argv[3])
assert len(d) <= 4 * n, "the firmware is larger than its memory"
d += b"\0" * (4 * n - len(d))
open(sys.argv[2], "w").write("".join("%08x\n" % int.from_bytes(d[i:i + 4], "little") for i in range(0, 4 * n, 4)))
