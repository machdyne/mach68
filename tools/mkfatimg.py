#!/usr/bin/env python3
# mach65 -- a card image for the tests: one FAT16 or FAT32 volume with
# the given files in \SYS\MACH65\NES (a name that is not a short one
# gets a long-name entry and an alias, as other systems make):
#   mkfatimg.py out.img [options] [NAME.NES=]file ...
#     -d DIR    another directory under \SYS\MACH65 than NES
#     -p NAME   another directory under \SYS than MACH65 (mach68: -p MACH68 -d ST)
#     -t 32     FAT32 (default 16)
#     -c N      sectors a cluster (default 2 for FAT16, 1 for FAT32); the
#               volume is 8,100 clusters (FAT16) or 70,000 (FAT32)
#     -n        no partition table: the volume starts at sector 0
#     -j N      first N junk files of a cluster and a half in the root,
#               every other one then deleted: free space in pieces
#     -u N      N more junk files in \SYS\MACH65\NES's directory itself,
#               so that it fills its clusters (for a directory that has
#               to grow)
# Not a tool for real cards: format those as usual and copy the files.
# Sources: FAT-SPEC (the boot sector's fields, the directory entry, the
# FAT chains, FAT32's information sector).
import sys, struct, os
out = sys.argv[1]; args = sys.argv[2:]
proj = "MACH65"; sub = "NES"; ftype = 16; spc = None; part = 63; junk = 0; stuff = 0
while args and args[0].startswith("-"):
    o = args.pop(0)
    if o == "-d": sub = args.pop(0)
    elif o == "-p": proj = args.pop(0)
    elif o == "-t": ftype = int(args.pop(0))
    elif o == "-c": spc = int(args.pop(0))
    elif o == "-n": part = 0
    elif o == "-j": junk = int(args.pop(0))
    elif o == "-u": stuff = int(args.pop(0))
    else: sys.exit("mkfatimg: " + o + "?")
SEC = 512
if ftype == 16:
    SPC = spc or 2; RES = 1; NFAT = 2; ROOT = 512; FATSZ = 64; NSEC = RES + NFAT * FATSZ + 32 + 8100 * SPC
else:
    SPC = spc or 1; RES = 32; NFAT = 2; ROOT = 0; FATSZ = 640; NSEC = RES + NFAT * FATSZ + 70000 * SPC
root_secs = ROOT * 32 // SEC
data0 = RES + NFAT * FATSZ + root_secs
nclus = (NSEC - data0) // SPC
assert (4085 <= nclus < 65525) if ftype == 16 else nclus >= 65525, nclus
assert (nclus + 2) * (2 if ftype == 16 else 4) <= FATSZ * SEC
CB = SPC * SEC
vol = bytearray(NSEC * SEC)
EOC = 0xffff if ftype == 16 else 0x0fffffff
fat = [0xfff8 if ftype == 16 else 0x0ffffff8, EOC]

def alloc(n):
    first = len(fat)
    for i in range(n): fat.append(EOC if i == n - 1 else first + i + 1)
    return first
def put(first, data):
    off = (data0 + (first - 2) * SPC) * SEC
    vol[off:off + len(data)] = data
def store(data):
    n = max(1, (len(data) + CB - 1) // CB)
    c = alloc(n); put(c, data); return c
def name83(n):
    b, _, e = n.upper().partition(".")
    assert 0 < len(b) <= 8 and len(e) <= 3, "not a short name: " + n
    return b.ljust(8).encode() + e.ljust(3).encode()
def is83(n):
    b, _, e = n.partition(".")
    return 0 < len(b) <= 8 and len(e) <= 3 and n == n.upper() and n.count(".") <= 1 \
        and all(c.isascii() and (c.isalnum() or c in "_-~.") for c in n)
def short(n83, attr, clus, size):
    return n83 + bytes([attr]) + b"\0" * 8 + struct.pack("<H", clus >> 16) + b"\0" * 4 + struct.pack("<HI", clus & 0xffff, size)
aliases = [0]
def entry(n, attr, clus, size):
    if is83(n): return short(name83(n), attr, clus, size)
    # a long name: its pieces, the last first, before a short entry with a made-up alias
    aliases[0] += 1
    base, _, ext = n.rpartition(".")
    stem = "".join(c for c in base.upper() if c.isascii() and c.isalnum())[:6] or "FILE"
    s83 = name83("%s~%d.%s" % (stem[:8 - 1 - len(str(aliases[0]))], aliases[0], ext[:3]))
    ck = 0
    for c in s83: ck = (((ck & 1) << 7) + (ck >> 1) + c) & 0xff
    u = [ord(c) for c in n] + [0]
    while len(u) % 13: u.append(0xffff)
    pieces = [u[i:i + 13] for i in range(0, len(u), 13)]
    o = b""
    for k in range(len(pieces), 0, -1):
        q = pieces[k - 1]
        o += bytes([k | (0x40 if k == len(pieces) else 0)]) + struct.pack("<5H", *q[0:5]) + bytes([0x0f, 0, ck]) \
           + struct.pack("<6H", *q[5:11]) + b"\0\0" + struct.pack("<2H", *q[11:13])
    return o + short(s83, attr, clus, size)
def dots(me, parent):
    return short(b".          ", 0x10, me, 0) + short(b"..         ", 0x10, parent, 0)

files = []
for a in args:
    name, _, path = a.rpartition("=")
    data = open(path, "rb").read()
    files.append((name or os.path.basename(path), data))
root_ents = b""
root_c = alloc(max(1, ((junk + 1) * 32 + CB - 1) // CB)) if ftype == 32 else 0
# junk in the root, every other one deleted afterwards
junk_c = []
for i in range(junk):
    d = bytes([65 + i % 26]) * (CB + CB // 2)
    c = store(d); junk_c.append((c, len(d)))
    root_ents += short(name83("JUNK%d.BIN" % i), 0x20, c, len(d))
ents = [entry(n, 0x20, store(d), len(d)) for n, d in files]
for i in range(stuff):
    ents.append(short(name83("FILL%d.BIN" % i), 0x20, store(b"fill"), 4))
body = b"".join(ents)
nes_n = max(1, (64 + len(body) + CB - 1) // CB)
c_sys = alloc(1); c_m65 = alloc(1); c_nes = alloc(nes_n)
put(c_sys, dots(c_sys, 0) + short(name83(proj), 0x10, c_m65, 0))
put(c_m65, dots(c_m65, c_sys) + short(name83(sub), 0x10, c_nes, 0))
put(c_nes, dots(c_nes, c_m65) + body)
root_ents += short(name83("SYS"), 0x10, c_sys, 0)
for i, (c, n) in enumerate(junk_c):
    if i % 2 == 0:
        k = c
        while True:
            nx = fat[k]; fat[k] = 0
            if nx >= (0xfff8 if ftype == 16 else 0x0ffffff8): break
            k = nx
        root_ents = root_ents[:i * 32] + b"\xe5" + root_ents[i * 32 + 1:]
if ftype == 32:
    put(root_c, root_ents)
else:
    off = (RES + NFAT * FATSZ) * SEC
    vol[off:off + len(root_ents)] = root_ents
assert len(fat) <= nclus + 2

bs = bytearray(SEC)
bs[0:3] = b"\xeb\x58\x90"; bs[3:11] = b"MACH65  "
struct.pack_into("<HBHBHHBHHHII", bs, 11, SEC, SPC, RES, NFAT, ROOT, NSEC if NSEC < 65536 else 0, 0xf8,
                 FATSZ if ftype == 16 else 0, 63, 255, part, NSEC if NSEC >= 65536 else 0)
if ftype == 16:
    bs[36] = 0x80; bs[38] = 0x29; bs[39:43] = b"M65T"; bs[43:54] = b"MACH65 TEST"; bs[54:62] = b"FAT16   "
else:
    struct.pack_into("<IHHIHH", bs, 36, FATSZ, 0, 0, root_c, 1, 6)
    bs[64] = 0x80; bs[66] = 0x29; bs[67:71] = b"M65T"; bs[71:82] = b"MACH65 TEST"; bs[82:90] = b"FAT32   "
    info = bytearray(SEC)
    free = nclus + 2 - len(fat) + fat.count(0)
    struct.pack_into("<I", info, 0, 0x41615252); struct.pack_into("<III", info, 484, 0x61417272, free, len(fat))
    info[510:512] = b"\x55\xaa"
    vol[SEC:2 * SEC] = info
    vol[6 * SEC:7 * SEC] = bs[:510] + b"\x55\xaa"
bs[510:512] = b"\x55\xaa"
vol[0:SEC] = bs
fb = b"".join(struct.pack("<H" if ftype == 16 else "<I", x) for x in fat)
for k in range(NFAT):
    off = (RES + k * FATSZ) * SEC
    vol[off:off + len(fb)] = fb
img = bytes(vol)
if part:
    mbr = bytearray(SEC)
    struct.pack_into("<BBBBBBBBII", mbr, 446, 0, 1, 1, 0, 0x06 if ftype == 16 else 0x0c, 254, 63, 0, part, NSEC)
    mbr[510:512] = b"\x55\xaa"
    img = bytes(mbr) + b"\0" * ((part - 1) * SEC) + img
open(out, "wb").write(img)
print("mkfatimg: %s, FAT%d, %d file(s) in \\SYS\\%s\\%s" % (out, ftype, len(files), proj, sub))
