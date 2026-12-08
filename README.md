# mach68

**Machines built around 680x0 processors, for Machdyne FPGA computers:**
the Atari ST first, then the Amiga 500. Each machine is written from
scratch in plain Verilog against public documentation
([docs/cleanroom.md](docs/cleanroom.md)), checked cycle for cycle
against a reference model of its own, and shown on a display whose
timing follows the machine's ([docs/timing.md](docs/timing.md)).

Sister project of [mach65](https://github.com/machdyne/mach65),
[Mach86](https://github.com/machdyne/mach86),
[Zeitlos](https://github.com/machdyne/zeitlos) and
[Kakao](https://github.com/machdyne/kakao), and built on mach65's shell.

> **Status: under construction.** The Atari ST exists as a model in C and
> in gateware: the whole machine in gateware (a microcoded 68000 and the
> ST's chips, its RAM and ROM in SDRAM) boots EmuTOS to its desktop in
> simulation, the same as the model at every instruction and every frame.
> As a system (the shell's I/O processor, the card, DVI) it loads EmuTOS
> from a card image and reaches the desktop from power-on in simulation,
> and its bitstream for the Lakritz builds (92% of the 25F, 34.7 MHz for 32).
> For the Mozart with a Sechzig ML2 its memory can be DDR3: the same machine
> in lockstep with the model on a stand-in for the PHY; its design places
> and routes on the 45F, but nextpnr 0.6 crashes writing it.
> It has not been run on a board yet ([docs/status.md](docs/status.md)).

![EmuTOS on the ST model](docs/img/st-emutos-window.png)

## Firmware and operating systems

mach68 will put only free software on the card: EmuTOS for the ST,
AROS's replacement Kickstart for the Amiga, and test programs of our
own. TOS, Kickstart and Workbench are copyrighted and still licensed
today; you bring your own copies (your own machine's ROM, or AmigaOS
3.2 and Amiga Forever, which are on sale), and mach68 uses them from
your card.

## Trying what there is

```
make vectors        # the single-step tests, 182 MB, into build/
make check          # documents, the 68000 model against the tests, the ST test ROM
make emutos         # EmuTOS from its source (needs an m68k-elf gcc: docs/st.md)
make check-emutos   # EmuTOS boots in the ST model; the mouse opens drive A
make check-rtl-m68  # the gateware 68000 against the tests (needs Verilator)
make check-emutos-rtl  # EmuTOS with the gateware 68000, in lockstep with the model
make synth-m68      # the gateware 68000's size and speed on the 25F
make check-emutos-vl  # EmuTOS on the whole ST in gateware, in lockstep with the model
make firmware      # the I/O processor's firmware (clang and ld.lld for RISC-V)
make check-board   # the ST as a system from power-on: EmuTOS from a card image to its desktop (long)
make bit-st-lakritz  # the bitstream for the Lakritz (not run on a board)
make check-st-vld   # the ST with its memory in DDR3 (the Mozart ML2), in lockstep with the model (slow)
make check-board-ddr3  # the Mozart's system from power-on, its memory in DDR3 (long)
make bit-st-ml2     # the bitstream for the Mozart ML2 (needs a nextpnr newer than 0.6: NEXTPNR=...)
make synth-st       # the whole ST's size and speed on the 25F
```

Needs a C compiler, Python 3 with Pillow (pictures only), git, and
Ubuntu's `binutils-m68k-linux-gnu` for the test ROM.

## Licence

Lone Dynamics Open License ([LICENSE.md](LICENSE.md)); what is not ours
is listed in [docs/third-party.md](docs/third-party.md). Atari,
Commodore, Amiga, Motorola and Apple are their owners' names, used
here only to say what something is compatible with.
