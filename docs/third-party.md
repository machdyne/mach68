# What is not ours

| What | Where | Terms | Shipped? |
|---|---|---|---|
| SingleStepTests, *m68000* (commit `64b2531`) | fetched by `tools/fetch_vectors.sh` into `build/`, never in the repository | MIT | no |
| EmuTOS (commit `05285e5`) | fetched and built by `tools/emutos/build.sh` into `build/emutos/`, never in the repository | GPL-2 | not yet: when it is on the card, its exact source goes with each release |
| GCC 13.2 for m68k-elf | built by `tools/emutos/build-toolchain.sh` into /opt/m68k-elf, a build tool | GPL-3 with the runtime exception | no |
| nand2mario's `usb_hid_host` (based on work by hi631) | `shell/ext/usb_hid_host/`, by way of mach65, Zeitlos and Mach86 | Apache 2.0 (`LICENSE` beside it) | in the Lakritz's bitstream (`shell/rtl/sh_hid2.v`), when one is shipped; its licence goes with it |
| Daniel Hepper's 8 x 8 font | `roms/common/font8x8.mem` (by way of mach65, Zeitlos and Mach86): the shell's text | public domain | in the bitstreams |
| Yosys, nextpnr, Project Trellis, Verilator, Icarus Verilog | build and test tools | ISC, LGPL, GPL | no |
| GNU binutils for m68k (Ubuntu's m68k-linux-gnu): the test ROM, and under m68k-elf names for EmuTOS | build tools | GPL | no |
| mtools (optional, to look into disk images) | a tool | GPL | no |

Everything else in the repository is ours, under the Lone Dynamics Open
License (`LICENSE.md` at the root), including what is copied from
mach65, Zeitlos, Kakao, Mach86 and machboot ([reuse.md](reuse.md)).

No ROM, operating system or game of any manufacturer is in the
repository or fetched by it. The free firmware the proposal plans to
put on the card (EmuTOS, GPL-2; the AROS ROM, AROS Public License)
will be listed here, with how its source is offered, when it is added.
