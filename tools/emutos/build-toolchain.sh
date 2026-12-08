#!/bin/sh
# mach68 -- build the m68k-elf gcc that EmuTOS is built with (tools/emutos/build.sh).
#
# Why: Ubuntu's m68k-linux-gnu gcc makes size_t 16 bits wide under -mshort
# (its SIZE_TYPE is "unsigned int"), while EmuTOS's own routines take 32-bit
# sizes, so the calls gcc makes itself (struct copies, memcpy) get the wrong
# arguments. An m68k-elf gcc has the 32-bit size_t EmuTOS expects.
#
# What: gcc 13.2 for m68k-elf, C only, its libgcc for the 68000, installed in
# /opt/m68k-elf. It uses Ubuntu's m68k binutils (apt install binutils-m68k-linux-gnu)
# under m68k-elf names, and needs libgmp-dev libmpfr-dev libmpc-dev flex bison
# texinfo. About 40 minutes on two cores.
set -e
PREFIX=${PREFIX:-/opt/m68k-elf}
SRC=${SRC:-build/toolchain}
mkdir -p "$SRC" "$PREFIX/bin"
for t in as ld ar ranlib nm objcopy objdump strip readelf size; do
    ln -sf /usr/bin/m68k-linux-gnu-$t "$PREFIX/bin/m68k-elf-$t"
done
[ -d "$SRC/gcc" ] || git clone -q --depth 1 --branch releases/gcc-13.2.0 https://github.com/gcc-mirror/gcc "$SRC/gcc"
mkdir -p "$SRC/build-gcc"
cd "$SRC/build-gcc"
PATH="$PREFIX/bin:$PATH"; export PATH
../gcc/configure --target=m68k-elf --prefix="$PREFIX" --enable-languages=c --disable-nls \
    --disable-libssp --disable-libquadmath --disable-threads --disable-shared --with-cpu=m68000 \
    --without-headers --with-newlib --disable-multilib \
    --with-as="$PREFIX/bin/m68k-elf-as" --with-ld="$PREFIX/bin/m68k-elf-ld" > configure.log 2>&1
make -j"$(nproc)" all-gcc > build.log 2>&1
make -j"$(nproc)" all-target-libgcc >> build.log 2>&1
make install-gcc install-target-libgcc >> build.log 2>&1
echo "m68k-elf gcc in $PREFIX/bin ($("$PREFIX/bin/m68k-elf-gcc" -dumpversion))"
