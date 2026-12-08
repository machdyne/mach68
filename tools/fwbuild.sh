#!/bin/sh
# mach65 -- builds the I/O processor's firmware for one kind of main memory:
#   fwbuild.sh sdram|ddr3[:machine] out.hex "compiler and flags" linker objcopy sources...
# (the Makefile's `firmware` calls it; with a machine, e.g. ddr3:a2600, it builds in a directory
# of its own and the flags carry the machine's define)
# Sources: none.
set -e
kind=${1%%:*}; tag=$1; out=$2; cc=$3; ld=$4; oc=$5; shift 5
d=build/fw/$(echo $tag | tr : -)
mkdir -p $d
objs=""
for f in "$@" shell/fw/mem_$kind.c; do
    o=$d/$(basename "${f%.*}").o
    $cc -c -o $o $f
    objs="$objs $o"
done
$ld -m elf32lriscv -T shell/fw/link.ld --gc-sections -o $d/iop.elf $objs
# the flat image: with the given objcopy if this computer has it, otherwise
# with tools/elf2bin.py, which makes the same bytes (llvm-objcopy comes in
# LLVM's own package, which a clang install does not always bring along)
if command -v ${oc%% *} >/dev/null 2>&1; then
    $oc -O binary $d/iop.elf $d/iop.bin
else
    python3 tools/elf2bin.py $d/iop.elf $d/iop.bin
fi
python3 tools/bin2hex32.py $d/iop.bin $out 16384
