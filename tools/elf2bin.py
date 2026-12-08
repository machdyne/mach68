#!/usr/bin/env python3
# mach65 -- turns the firmware's ELF file into a flat binary image, as
# `llvm-objcopy -O binary` does, for computers without llvm-objcopy:
#   elf2bin.py in.elf out.bin
# The image starts at the lowest loaded address; each loadable segment's
# bytes from the file go at their physical address, gaps are zeros, and
# what is only in memory (.bss) is left out.
# Sources: ELF-SPEC.
import struct
import sys

def main():
    if len(sys.argv) != 3:
        sys.exit("usage: elf2bin.py in.elf out.bin")
    elf = open(sys.argv[1], "rb").read()
    if elf[:4] != b"\x7fELF" or elf[4] != 1 or elf[5] != 1:
        sys.exit("elf2bin: not a 32-bit little-endian ELF file: " + sys.argv[1])
    # the ELF header: where the program headers are, their size and number
    phoff, = struct.unpack_from("<I", elf, 28)
    phentsize, phnum = struct.unpack_from("<HH", elf, 42)
    parts = []
    for i in range(phnum):
        p_type, p_offset, _vaddr, p_paddr, p_filesz = struct.unpack_from(
            "<IIIII", elf, phoff + i * phentsize)
        if p_type == 1 and p_filesz:          # PT_LOAD, with bytes in the file
            parts.append((p_paddr, elf[p_offset:p_offset + p_filesz]))
    if not parts:
        sys.exit("elf2bin: nothing to load in " + sys.argv[1])
    base = min(a for a, _ in parts)
    out = bytearray(max(a + len(b) for a, b in parts) - base)
    for a, b in parts:
        out[a - base:a - base + len(b)] = b
    open(sys.argv[2], "wb").write(out)

main()
