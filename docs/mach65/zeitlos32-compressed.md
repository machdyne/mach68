> Copied from mach65 at commit `ee790d0`, unchanged except for links to mach65 pages not copied here. It describes the shell as mach65 uses it; mach68's changes are in [../shell.md](../shell.md).

# zeitlos32 with compressed instructions

An `ENABLE_COMPRESSED` option for zeitlos32: RV32IMC instead of
RV32IM, and an `ENABLE_FETCH_BUFFER` option beside it. mach65 carries
them as a fork of Zeitlos's core (`shell/ext/zeitlos/`) and uses both
for the I/O processor; they are written so that they can go back to
Zeitlos as they are.

## Why

Code for RV32C is about a quarter smaller. Where a program lives in
block RAM that is block RAM saved: mach65's I/O processor firmware
went from 35.4 KB of code to 26.7 KB (NES, SDRAM), 39.7 to 30.0 KB
(NES, DDR3), 28.0 to 21.4 KB (2600). That is the same quarter Kakao
measured for its I/O processor (a picorv32 with `COMPRESSED_ISA`).

## What changes

Zeitlos's paths, under its rtl/cpu/zeitlos32 (here: `shell/ext/zeitlos/`):

| File | Change |
|---|---|
| `zeitlos32.v` | `parameter ENABLE_COMPRESSED = 0` and `parameter ENABLE_FETCH_BUFFER = 0`; a header section for each saying what it does |
| `zeitlos32_cexp.v` | new: the RV32C expander, combinational, adapted from Kakao's `kakao64_cexp.v` |
| `tests/prog/t_rvc.S` | new: a directed test of every RV32C instruction (below) |
| `tests/gen_random.py` | `--compressed P`: random programs in part compressed. Without the flag its output is byte for byte what it was |
| `tests/Makefile` | `COMPRESSED=1` (and `t_rvc` with it), `RVC=P`, `RLAT=` for the random programs; `zeitlos32_cexp.v` in `RTL` |
| `tests/tb_zeitlos32.v` | a `COMPRESSED` parameter passed to the core |
| `tests/prog/t_illegal.S` | its illegal instruction is now `.word 0xffffffff`, not `0x00000000`: on a core with the option, all zeroes is two illegal 16-bit instructions and the count of faults would be 2. All ones is the other encoding the manual reserves as illegal, and is one instruction either way. (All zeroes is in `t_rvc.S`) |

`zeitlos32_decode.v`, `_alu.v`, `_lsu.v`, `_muldiv.v` are unchanged;
so is everything after the fetch.

## How it works

The fetch reads the word that holds `pc`; the parcel at `pc` says how
long the instruction is. A compressed one is expanded to its 32-bit
form as it is latched, so the rest of the core sees only 32-bit
instructions; its next PC and the link of `c.jal`/`c.jalr` are pc + 2.
A 32-bit instruction that starts in the upper half of a word takes a
second fetch from the next word (`ST_FETCH2`); no interrupt comes
between the two. A PC with bit 0 set faults (IRQ 2) as before; bit 1
no longer does. Illegal parcels (all zeroes, the reserved encodings,
the floating-point forms) raise IRQ 1 and are skipped by 2.

Without the fetch buffer nothing is kept between instructions: every
instruction fetches again, so stores to code, the MTU and other bus
masters need no new rule.

**The fetch buffer** (`ENABLE_FETCH_BUFFER`, a second option) keeps the
last word fetched and its physical address. A fetch from that address
(the parcel after a compressed instruction at 4n; a straddling
instruction's second half, when the next word was fetched last) takes
it from there with no bus cycle. Every store the core makes empties
it, so code the core writes runs as written; the MTU is covered, as
the address compared is the physical one. What another bus master
writes does not empty it: a system where something else writes code
this core is about to run, while it runs, must leave the option off.
Without compressed instructions it never hits.

## What it costs

- **Options off**: Yosys proves the core equivalent to the original
  (`equiv_make` / `equiv_induct`, all 4,027 points; `make check-zeitlos32-equiv`). Its LUT
  count after mapping differs from run to run of the netlist's shape
  (2,572 against 2,959 here); flip-flops and carry chains are the same.
- **Option on**: 19 flip-flops and 16 carry cells more; LUT4s about
  600 more than the same core with the option off (3,165), about 200
  more than the original's mapping.
- **Speed**: a 32-bit instruction at 4n + 2 is two bus fetches. On
  mach65's firmware, which mixes the two sizes as the compiler
  likes, that is about 10% more time where the processor is the limit
  (a 256 KB load from the card: 2.16 s, against 1.96 s as RV32IM).
  **With the fetch buffer it is 1.96 s again**, and the boot as fast as
  RV32IM's (567 ms), within the bench's resolution.
- **The fetch buffer's cost**: 64 flip-flops; LUT4s within the
  mapping's noise (here 3,014 with it, 3,273 without, 2,762 for the
  core with neither option).
- **Timing**: the expander sits between `wbm_dat_i` and `instr`, in
  the fetch's ack cycle: about four LUT levels more on that path.
  mach65 runs the core at 25 MHz, where that is nothing (below). At
  Zeitlos's 48 or 60 MHz behind its cache that path should be looked
  at; if it is too long, latching the parcel and expanding it in an
  extra state for compressed instructions only is the fallback.

## How it was tested (`make check-zeitlos32` in mach65)

1. **The expander against LLVM**, on all 49,152 16-bit parcels:
   LLVM's disassembler decodes each with its own tables, the text is
   assembled again without C, and the encodings must agree; what LLVM
   refuses must be illegal. 28,823 agree, 20,329 are illegal, none
   differ. LLVM 18 decodes 1,567 reserved encodings anyway (RV32's
   shifts by 32 or more into x0, `c.lui` with 0); the manual reserves
   them and the expander makes them illegal.
2. **Zeitlos's own suite**, with the option off and on: the directed
   tests at 0, 3 and 12 wait states and at random latency, and 20
   random programs.
3. **`t_rvc.S`**, with the option on, at all those latencies: every
   RV32C instruction checked; 32-bit instructions that straddle two
   words (loads, branches, `jal` and its link); jumps and branches to
   4n + 2; the illegal parcels and `c.ebreak`, each skipped by 2; an
   illegal 32-bit instruction at 4n + 2 skipped by 4; an interrupt
   taken just before a straddling instruction, returning to it.
   With the fetch buffer: a store over the next parcel in the same
   word (the buffer must forget it). Checked against six broken cores (the step always 4; the second
   fetch from the same word; its halves swapped; the second-fetch flag
   never cleared; the parcel always the low half; a PC at 4n + 2
   faulting): each fails it.
4. **Random programs in part compressed** (`--compressed`): the same
   golden model, about a third of the instructions as parcels, at
   0 and 12 wait states and at random latency, 20 seeds each. The
   generator's own table of RV32C is written apart from the expander
   and checked against it. The same programs fail on a core without
   the option and on a broken one.
   Everything above also runs with the fetch buffer, and three broken
   buffers (a store not emptying it; its address not compared; the
   first word kept for ever) each fail.
5. **mach65's whole system** with the firmware built as RV32IMC: the
   card, the menu, the loader, saves, USB, on SDRAM and on DDR3, every
   game cycle against the model (`make check-iop check-save check-usb
   check-a2600 check-ddr3`).

The equivalence proof is `make check-zeitlos32-equiv` (about fifteen
minutes; not part of `make check`).

The tests use LLVM's assembler and linker (`clang --target=riscv32
-x assembler`, `ld.lld`); the suite's Makefile is unchanged in that
respect and takes GNU's as well.

## Open for Zeitlos

- Whether to have it, and where it is on by default (a `CPU_RVC`
  define in its rtl/boards.vh, say), with `-march=rv32imc` for the
  software built for those boards.
- The fetch buffer, above: on by default with compressed instructions,
  or only where nothing else writes code.
- zeitlos32p and zeitlos32ps would want the same; their fetch is
  different and was not touched.

Sources: The RISC-V Instruction Set Manual, Volume I, the "C"
extension.
