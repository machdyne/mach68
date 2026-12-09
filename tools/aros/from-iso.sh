#!/bin/sh
# mach68 -- AROS's two ROM images from its amiga-m68k boot CD (a nightly's
# amiga-m68k-boot-iso archive, from aros.org's download pages):
# boot/amiga/aros-rom.bin (512 KB at $F80000) and aros-ext.bin (512 KB at
# $E00000), into build/aros/, where make check-aros finds them.
#
#   sh tools/aros/from-iso.sh AROS-YYYYMMDD-amiga-m68k-boot-iso.zip   (or the .iso)
#
# Needs bsdtar (Ubuntu: libarchive-tools) and unzip. (The boot floppy's
# boot/amiga/aros.rom.gz is the same ROM linked for RAM, for AROSBootstrap on
# an Amiga already running a Kickstart: not what the model starts from.)
set -e
[ -n "$1" ] || { echo "usage: sh tools/aros/from-iso.sh <boot-iso zip or iso>"; exit 2; }
TMP=$(mktemp -d)
case "$1" in
    *.zip) unzip -q -o "$1" -d "$TMP"; ISO=$(find "$TMP" -name '*.iso' | head -1) ;;
    *) ISO=$1 ;;
esac
mkdir -p build/aros
bsdtar -xf "$ISO" -C build/aros --strip-components 2 boot/amiga/aros-rom.bin boot/amiga/aros-ext.bin
chmod u+w build/aros/aros-rom.bin build/aros/aros-ext.bin
rm -rf "$TMP"
ls -l build/aros/aros-rom.bin build/aros/aros-ext.bin
