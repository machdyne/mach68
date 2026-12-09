#!/bin/sh
# mach68 -- AROS's boot floppy (a nightly's amiga-m68k-boot-floppy archive, an
# .lha, from aros.org's download pages): its disk image into
# build/aros/bootdisk-amiga-m68k.adf, where make check-aros-floppy finds it.
#
#   sh tools/aros/from-floppy.sh AROS-YYYYMMDD-amiga-m68k-boot-floppy.lha
#
# Needs lha (Ubuntu: lhasa).
set -e
[ -n "$1" ] || { echo "usage: sh tools/aros/from-floppy.sh <boot-floppy .lha>"; exit 2; }
TMP=$(mktemp -d)
ARC=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
(cd "$TMP" && lha xqf "$ARC")
mkdir -p build/aros
cp "$(find "$TMP" -name '*.adf' | head -1)" build/aros/bootdisk-amiga-m68k.adf
rm -rf "$TMP"
ls -l build/aros/bootdisk-amiga-m68k.adf
