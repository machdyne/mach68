#!/bin/sh
# mach68 -- build EmuTOS for the ST from its source:
# build/emutos/etos192us.img (the ST's own ROM size, at 0xFC0000) and
# build/emutos/etos256us.img (at 0xE00000).
#
# EmuTOS (GPL-2) is fetched at a pinned commit and built EmuTOS's "ELF" way
# with an m68k-elf gcc (tools/emutos/build-toolchain.sh makes one in
# /opt/m68k-elf; M68K_ELF= points elsewhere). Ubuntu's m68k-linux-gnu gcc
# cannot be used: its size_t is 16 bits under -mshort (docs/st.md).
# Nothing of EmuTOS is copied into mach68: only this script and the images it makes.
set -e
COMMIT=05285e510226c5ca4258376b8aed120cd02278a4
TOP=$(pwd)
DST=build/emutos
PATH="${M68K_ELF:-/opt/m68k-elf}/bin:$PATH"; export PATH
command -v m68k-elf-gcc >/dev/null || { echo "no m68k-elf-gcc: sh tools/emutos/build-toolchain.sh"; exit 1; }
mkdir -p build
[ -d "$DST/src/.git" ] || git clone -q https://github.com/emutos/emutos "$DST/src"
git -C "$DST/src" fetch -q origin "$COMMIT" 2>/dev/null || true
git -C "$DST/src" checkout -q "$COMMIT"
cd "$DST/src"
for size in 192 256; do
    make clean >/dev/null 2>&1 || true
    make $size ELF=1 COUNTRY=us > ../build-$size.log 2>&1 || { tail -20 ../build-$size.log; exit 1; }
    cp etos${size}us.img emutos.map ..
    mv ../emutos.map ../emutos$size.map
done
cd "$TOP"
echo "EmuTOS $(git -C $DST/src rev-parse --short HEAD): $DST/etos192us.img, $DST/etos256us.img"
