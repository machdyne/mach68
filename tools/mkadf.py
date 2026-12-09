#!/usr/bin/env python3
# mach68 -- make an Amiga floppy image (.adf, 880 KB, OFS) from files:
#
#   python3 tools/mkadf.py out.adf -n NAME [-b] path/on/disk=file ...
#   python3 tools/mkadf.py out.adf --reboot in.adf     a copy of in.adf with our boot block in place of its own
#
# Each argument puts a file at a path on the disk (directories are made as needed: "s/startup-sequence=x").
# -b makes it bootable with our own boot block: it asks exec for dos.library's resident and returns its
# init, as a boot block is to (the protocol: ROM Kernel Reference Manual, "Boot blocks"); nothing on the
# disk is anyone else's.
#
# The format (OFS: the root block at 880, its hash table, file headers, data blocks with their headers,
# extension blocks, the bitmap) as described by the ADF FAQ (L. Clevy, "The .ADF (Amiga Disk File)
# format FAQ"); docs/amiga.md.
import struct, sys, os, time

BLOCKS = 1760
ROOT = 880
BITMAP = 881

def csum(b):
    s = sum(struct.unpack('>128L', bytes(b))) & 0xffffffff
    return (-s) & 0xffffffff

def h(name):
    v = len(name)
    for c in name.upper().encode('latin-1'):
        v = (v * 13 + c) & 0x7ff
    return v % 72

class Disk:
    def __init__(self, name):
        self.img = bytearray(BLOCKS * 512)
        self.used = {0, 1, ROOT, BITMAP}
        self.next = ROOT + 2
        self.dirs = {'': ROOT}            # path -> block
        self.tables = {ROOT: [0] * 72}    # dir block -> hash table
        self.entries = {}                 # block -> (name, parent, kind, extra)
        self.name = name

    def alloc(self):
        while self.next in self.used:
            self.next += 1
            if self.next >= BLOCKS: self.next = 2
        b = self.next; self.used.add(b); return b

    def link(self, parent, block, name):
        t = self.tables[parent]; k = h(name)
        chain = t[k]
        if not chain: t[k] = block
        else:
            while self.entries[chain][4]: chain = self.entries[chain][4]
            e = self.entries[chain]; self.entries[chain] = e[:4] + (block,)
        return

    def mkdir(self, path):
        if path in self.dirs: return self.dirs[path]
        parent = self.mkdir(os.path.dirname(path))
        b = self.alloc()
        self.dirs[path] = b; self.tables[b] = [0] * 72
        self.entries[b] = (os.path.basename(path), parent, 'dir', None, 0)
        self.link(parent, b, os.path.basename(path))
        return b

    def add(self, path, data):
        parent = self.mkdir(os.path.dirname(path))
        hdr = self.alloc()
        n = (len(data) + 487) // 488
        blocks = [self.alloc() for _ in range(n)]
        for i, b in enumerate(blocks):
            chunk = data[i * 488:(i + 1) * 488]
            blk = bytearray(512)
            struct.pack_into('>6L', blk, 0, 8, hdr, i + 1, len(chunk), blocks[i + 1] if i + 1 < n else 0, 0)
            blk[24:24 + len(chunk)] = chunk
            struct.pack_into('>L', blk, 20, csum(blk))
            self.img[b * 512:(b + 1) * 512] = blk
        self.entries[hdr] = (os.path.basename(path), parent, 'file', (len(data), blocks), 0)
        self.link(parent, hdr, os.path.basename(path))

    def put_name(self, blk, name):
        nb = name.encode('latin-1')[:30]
        blk[432] = len(nb); blk[433:433 + len(nb)] = nb

    def finish(self, boot):
        d, m, t = days_mins_ticks()
        for b, (name, parent, kind, extra, chain) in self.entries.items():
            blk = bytearray(512)
            if kind == 'dir':
                struct.pack_into('>2L', blk, 0, 2, b)
                for i, v in enumerate(self.tables[b]): struct.pack_into('>L', blk, 24 + 4 * i, v)
                struct.pack_into('>l', blk, 508, 2)
            else:
                size, blocks = extra
                first = blocks[:72]; rest = blocks[72:]
                struct.pack_into('>5L', blk, 0, 2, b, len(first), 0, blocks[0] if blocks else 0)
                for i, v in enumerate(first): struct.pack_into('>L', blk, 24 + 4 * (71 - i), v)
                struct.pack_into('>L', blk, 324, size)
                struct.pack_into('>l', blk, 508, -3)
                # extension blocks for the rest
                prev = blk; prev_no = b
                while rest:
                    part, rest = rest[:72], rest[72:]
                    e = self.alloc_late()
                    eb = bytearray(512)
                    struct.pack_into('>3L', eb, 0, 16, e, len(part))
                    for i, v in enumerate(part): struct.pack_into('>L', eb, 24 + 4 * (71 - i), v)
                    struct.pack_into('>L', eb, 500, b); struct.pack_into('>l', eb, 508, -3)
                    struct.pack_into('>L', prev, 504, e)
                    if prev is not blk:
                        struct.pack_into('>L', prev, 20, 0); struct.pack_into('>L', prev, 20, csum(prev))
                        self.img[prev_no * 512:(prev_no + 1) * 512] = prev
                    prev = eb; prev_no = e
                if prev is not blk:
                    struct.pack_into('>L', prev, 20, csum(prev)); self.img[prev_no * 512:(prev_no + 1) * 512] = prev
            struct.pack_into('>3L', blk, 420, d, m, t)
            self.put_name(blk, name)
            struct.pack_into('>2L', blk, 496, chain, parent)
            struct.pack_into('>L', blk, 20, csum(blk))
            self.img[b * 512:(b + 1) * 512] = blk
        # the root
        r = bytearray(512)
        struct.pack_into('>4L', r, 0, 2, 0, 0, 72)
        for i, v in enumerate(self.tables[ROOT]): struct.pack_into('>L', r, 24 + 4 * i, v)
        struct.pack_into('>l', r, 312, -1)
        struct.pack_into('>L', r, 316, BITMAP)
        struct.pack_into('>3L', r, 420, d, m, t)
        self.put_name(r, self.name)
        struct.pack_into('>3L', r, 472, d, m, t)
        struct.pack_into('>3L', r, 484, d, m, t)
        struct.pack_into('>l', r, 508, 1)
        struct.pack_into('>L', r, 20, csum(r))
        self.img[ROOT * 512:(ROOT + 1) * 512] = r
        # the bitmap: a bit a block from 2, set when free
        bm = bytearray(512)
        words = [0] * 55
        for n in range(2, BLOCKS):
            if n not in self.used: words[(n - 2) // 32] |= 1 << ((n - 2) % 32)
        for i, w in enumerate(words): struct.pack_into('>L', bm, 4 + 4 * i, w)
        struct.pack_into('>L', bm, 0, csum(bm))
        self.img[BITMAP * 512:(BITMAP + 1) * 512] = bm
        self.img[0:1024] = boot_block(b'DOS\x00', boot)

    def alloc_late(self):
        return self.alloc()

def boot_block(dostype, boot):
    bb = bytearray(1024)
    bb[0:4] = dostype
    struct.pack_into('>L', bb, 8, ROOT)
    if boot:
        # lea name(pc),a1; jsr FindResident(a6); tst.l d0; beq fail; move.l d0,a0; move.l RT_INIT(a0),a0;
        # moveq #0,d0; rts; fail: moveq #-1,d0; rts; name: "dos.library"
        code = bytes.fromhex('43FA0018' '4EAEFFA0' '4A80' '670A' '2040' '20680016' '7000' '4E75' '70FF' '4E75') + b'dos.library\x00'
        bb[12:12 + len(code)] = code
        s = 0
        for (v,) in struct.iter_unpack('>L', bytes(bb)):
            s += v
            if s > 0xffffffff: s = (s & 0xffffffff) + 1
        struct.pack_into('>L', bb, 4, (~s) & 0xffffffff)
    return bb

def days_mins_ticks():
    t = int(os.environ.get('SOURCE_DATE_EPOCH', time.time())) - 252460800   # from 1 Jan 1978
    return t // 86400, (t % 86400) // 60, (t % 60) * 50

def main():
    args = sys.argv[1:]
    if not args or args[0].startswith('-'):
        print(__doc__ or 'usage: mkadf.py out.adf -n NAME [-b] path=file ...'); sys.exit(2)
    out = args.pop(0); name = 'Empty'; boot = False; files = []
    if args and args[0] == '--reboot':
        img = bytearray(open(args[1], 'rb').read())
        if len(img) != BLOCKS * 512 or img[0:3] != b'DOS': print('%s: not an 880 KB AmigaDOS floppy' % args[1]); sys.exit(1)
        img[0:1024] = boot_block(bytes(img[0:4]), True)
        open(out, 'wb').write(img)
        print('%s: %s with our boot block' % (out, args[1]))
        return
    while args:
        a = args.pop(0)
        if a == '-n': name = args.pop(0)
        elif a == '-b': boot = True
        else:
            p, f = a.split('=', 1); files.append((p, open(f, 'rb').read()))
    d = Disk(name)
    for p, data in files: d.add(p, data)
    d.finish(boot)
    open(out, 'wb').write(d.img)
    print('%s: %d files, %d blocks used of %d' % (out, len(files), len(d.used), BLOCKS))

if __name__ == '__main__':
    main()
