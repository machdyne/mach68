#!/usr/bin/env python3
# mach68 -- make an Atari ST floppy image (.ST): 720 KB (80 tracks, 2 sides,
# 9 sectors) or 360 KB (1 side), FAT12, with files copied in from the host.
#
#   mkstdisk.py out.st [--single] [--label NAME] [file ...]
#
# The boot sector is not executable (its checksum is not 0x1234), so the
# ST boots past it. Names are made 8.3 and upper case; no directories.
# Written for mach68; sources: the FAT12 layout and the BIOS parameter block
# as Microsoft's FAT specification describes them, and TOS's executable boot
# sector rule (ST-HW).
import sys, os, struct

def main():
    args = sys.argv[1:]
    if not args:
        print("usage: mkstdisk.py out.st [--single] [--label NAME] [file ...]"); return 2
    out = args.pop(0)
    sides, label, files = 2, "MACH68", []
    while args:
        a = args.pop(0)
        if a == "--single": sides = 1
        elif a == "--label": label = args.pop(0)
        else: files.append(a)
    spt, tracks, bps, spc, nfat, spf, rootn = 9, 80, 512, 2, 2, 3 if sides == 2 else 2, 112
    total = spt * tracks * sides
    img = bytearray(total * bps)
    # boot sector: BRA, OEM, serial, BPB (little-endian as on DOS disks, which TOS reads)
    bs = bytearray(512)
    bs[0:2] = b"\x60\x38"
    bs[2:8] = b"MACH68"
    bs[8:11] = os.urandom(3)
    struct.pack_into("<HBHBHHBHHH", bs, 11, bps, spc, 1, nfat, rootn, total, 0xf9 if sides == 2 else 0xf8, spf, spt, sides)
    s = sum(struct.unpack(">256H", bytes(bs))) & 0xffff
    if s == 0x1234: bs[510] ^= 1          # never executable
    img[0:512] = bs
    fat_start = 1
    root_start = fat_start + nfat * spf
    root_secs = rootn * 32 // bps
    data_start = root_start + root_secs
    nclusters = (total - data_start) // spc
    fat = [0] * (nclusters + 2)
    fat[0] = 0xff9 if sides == 2 else 0xff8
    fat[1] = 0xfff
    root = bytearray(rootn * 32)
    ent = 0
    lab = label.upper()[:11].ljust(11).encode()
    root[0:11] = lab; root[11] = 0x08; ent = 1
    nextc = 2
    for path in files:
        data = open(path, "rb").read()
        base = os.path.basename(path).upper()
        name, _, ext = base.partition(".")
        name = "".join(c for c in name if c.isalnum() or c in "_-")[:8].ljust(8)
        ext = "".join(c for c in ext if c.isalnum())[:3].ljust(3)
        need = max(1, (len(data) + spc * bps - 1) // (spc * bps)) if data else 0
        first = nextc if need else 0
        for i in range(need):
            c = nextc + i
            fat[c] = (c + 1) if i < need - 1 else 0xfff
            off = (data_start + (c - 2) * spc) * bps
            chunk = data[i * spc * bps:(i + 1) * spc * bps]
            img[off:off + len(chunk)] = chunk
        nextc += need
        e = ent * 32
        root[e:e + 11] = (name + ext).encode()
        root[e + 11] = 0x00
        struct.pack_into("<HHHI", root, e + 22, 12 << 11, (2026 - 1980) << 9 | 12 << 5 | 7, first, len(data))
        ent += 1
    fb = bytearray(spf * bps)
    for i in range(0, len(fat) - 1, 2):
        a, b = fat[i], fat[i + 1] if i + 1 < len(fat) else 0
        o = i // 2 * 3
        if o + 2 < len(fb): fb[o], fb[o + 1], fb[o + 2] = a & 0xff, (a >> 8) | (b & 0xf) << 4, b >> 4
    for k in range(nfat):
        o = (fat_start + k * spf) * bps
        img[o:o + len(fb)] = fb
    img[root_start * bps:root_start * bps + len(root)] = root
    open(out, "wb").write(img)
    print("%s: %d KB, %d file(s)" % (out, len(img) // 1024, len(files)))

if __name__ == "__main__":
    sys.exit(main())
