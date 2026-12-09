#!/bin/sh
# mach68 -- build AROS's Kickstart replacement ROM for the Amiga (amiga-m68k)
# from its source, as tools/emutos/build.sh does EmuTOS: build/aros/.
#
# AROS (APL, its own LICENSE) is fetched at a pinned commit; nothing of it is
# copied into mach68, only this script and the ROM images it makes.
#
# AROS's build makes its own m68k-aros compiler (binutils, gcc, gmp, mpfr,
# isl) from GNU's sources, and fetches Unicode's tables; put those archives
# in SOURCES (default build/aros/Sources) if the network cannot reach them
# (the build looks there first). The Unicode tables come from Ubuntu's
# unicode-data package when it is installed. Host packages: netpbm,
# libpng-dev, zlib1g-dev, python3-mako, bison, flex.
#
# NOT YET BUILT HERE: the session that wrote this reaches only GitHub
# (docs/amiga.md). Until it is, AROS's released ROM images are the way in.
set -e
COMMIT=${AROS_COMMIT:-HEAD}
TOP=$(pwd)
DST=build/aros
SOURCES=${SOURCES:-$TOP/$DST/Sources}
mkdir -p "$DST/build" "$SOURCES"
[ -d "$DST/src/.git" ] || git clone -q --depth 1 https://github.com/aros-development-team/AROS "$DST/src"
[ "$COMMIT" = HEAD ] || { git -C "$DST/src" fetch -q --depth 1 origin "$COMMIT" && git -C "$DST/src" checkout -q "$COMMIT"; }
for f in SpecialCasing.txt UnicodeData.txt; do
    [ -f "$SOURCES/$f" ] || [ ! -f "/usr/share/unicode/$f" ] || cp "/usr/share/unicode/$f" "$SOURCES/"
done
cd "$DST/build"
[ -f config.status ] || ../src/configure --target=amiga-m68k --with-portssources="$SOURCES" > configure.log 2>&1 \
    || { tail -20 configure.log; exit 1; }
make -j"$(nproc)" kernel-link-amiga-m68k > make.log 2>&1 || { tail -30 make.log; exit 1; }
cd "$TOP"
ls -l "$DST"/build/bin/amiga-m68k/gen/boot/*rom* 2>/dev/null || find "$DST/build/bin/amiga-m68k" -name "*rom*" -newer "$DST/build/config.status" | head
