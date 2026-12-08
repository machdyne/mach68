> Copied from mach65 at commit `ee790d0`, unchanged except for links to mach65 pages not copied here. It describes the shell as mach65 uses it; mach68's changes are in [../shell.md](../shell.md).

# Main memory on DDR3 (Mozart ML2)

A machine's ROMs live in main memory and are read as if they were its
own, to the cycle ([shell.md](shell.md)). On Lakritz that memory is
SDRAM with a controller of ours. On Mozart with a Sechzig ML2 it is
DDR3, and this page says how: what is Zeitlos's, what is new, the
timetable, and what is still uncertain. What the messages at power-on
mean, and how to test the memory on a board, is in
[getting-started.md](https://github.com/machdyne/mach65/blob/ee790d0/docs/getting-started.md).

It has run games on a Mozart ML2; it has not yet been tried on many
boards.

## What is Zeitlos's

Everything that touches the DRAM's pins, and everything that happens
before a game starts ([reuse.md](https://github.com/machdyne/mach65/blob/ee790d0/docs/reuse.md) has the files and the
commit):

- the PHY (`ddr3_phy_ecp5.v`, `ddr3_rdasm.v`, `ddr3_phy_init.v`) and
  the clocks (`ddr3_clk.v`, `pll2.v`), unchanged: 96 MHz at the DRAM,
  48 MHz for everything else on that side;
- the controller (`ddr3_ctrl.v`), unchanged: the start-up of the part,
  and every read and write the I/O processor makes (the training, the
  loader);
- the training, ported from Zeitlos's BIOS into the I/O processor's
  firmware (`shell/fw/mem_ddr3.c`): the same scans in the same order
  through the same registers, the same choice of a setting. Its maps
  go to the screen instead of a serial port.

`ddr3_m65.v` is Zeitlos's `ddr3.v` with a second master on the PHY's
command side (57 lines differ): while the second master has the PHY,
the controller's refresh is held and the PHY's answers go to the
other side. That is the whole fork.

## What is new

The controller answers when it is ready: a read takes about ten of
its cycles from idle, longer behind a refresh. A machine needs its
byte at a fixed time. So while a game runs, the controller stands
aside and an engine of ours has the PHY (`shell/rtl/sh_ddr3mem.v`). It
does three things only: reads for the processor, reads for the
picture unit, refreshes; each by a timetable.

A read brings 16 bytes (the DRAM's burst of eight). Each of the two
ports keeps the block it read last, and a read happens only when an
address leaves it: an instruction's bytes one after another are one
read.

The program ROM is in bank 0 of the DRAM and the pattern ROM in bank
1, so neither waits for the other's row to close.

## The timetable

In cycles of the 48 MHz clock (20.8 ns). The NES's processor cycle is
26.7 of them; a dot of the picture is 8.9.

| | |
|---|---|
| **The processor** | its address is looked at as soon as its cycle begins; the read starts at once and nothing is ever in its way. The block is there 22 or 23 cycles after the cycle began (480 ns); the byte is taken at 26.7 (556 ns) |
| **The picture unit** | says early which pattern address comes next (`pre_addr` in `rtl/nes/nes_ppu.v`: when a tile's number has arrived from the name table), 913 ns or more before the first byte is taken: 43 cycles. Its read may start in 16 of every 26.7 cycles (the others are the processor's); it waits 12 at most, the read takes 20, the crossings 3. Worst seen in simulation: 33 from the request. Late would be 40 |
| **Refresh** | keeps the memory for 14 cycles and must never meet a picture read. While the picture unit fetches, its early addresses come by the clock, 62 cycles apart or more, and a refresh goes into the gap after one. While it does not fetch, a read it makes for the processor (the data port at 2007h) has two processor cycles, and a refresh fits before it; and since fetching can begin by a write of the processor's, no refresh starts in a write cycle. `sh_ddr3mem.v`'s head has the arithmetic |

The DRAM allows eight refreshes to be put off. In simulation the
engine never owed more than three, with the busiest cartridge we
have.

Two clocks meet here that share nothing: the pixel clock (25.2 MHz,
the machine's) and the DDR3's 48 MHz. Requests cross as toggles
through two registers; a block crosses back by being written at a
time the timetable puts well before its use.

If the timetable does not hold, the machine is not stopped: it reads
the block before. The engine notices (a block not there when its time
was up, or eight refreshes owed) and keeps a **late mark** for each
port. The firmware shows it when you come back to the menu: "Main
memory was LATE". It should never appear; if it does, please report
the board and the game.

## Before a game, and after

At power-on the firmware waits for the controller's start-up, trains
(a second or two), and checks a word through the normal path. The
result stays on the menu's second line:

```
DDR3 tune 09832334 L0:C L1:C
```

The number is Zeitlos's tuning register: from the right, the write
delay; the gate of lane 0, of lane 1; the read phase of lane 0, of
lane 1; the offset of lane 0, of lane 1. `C` says the lane's setting
was found in the middle of a window, `e` at its edge. (The value above
is the stand-in PHY's in simulation, not a board's.)

If the training fails, its maps stay on the screen with "Main memory
is not usable." and nothing else happens.

The loader writes through the controller, and reads each ROM back
whole against a sum; "Main memory does not read
back what was written." is its complaint.

With the machine off (the menu), the controller has the PHY again.

## What is still uncertain

1. **Whether the training finds a setting on every board.** It does
   under Zeitlos, and on the board mach65 has run on.
2. **Reads close together.** Under Zeitlos one read is over before
   the next starts. The engine's reads can be five 48 MHz cycles
   apart (six was the closest seen), with the first one's data still
   on its way through the PHY. The PHY's read path is a plain pipeline
   and there is no reason in its code for this to fail.
3. **The 23 cycles.** The processor's margin is 3 to 4 cycles of
   26.7. It rests on the PHY answering 15 cycles after the read
   command, which is what its code says and what the stand-in in
   simulation does.
4. **The crossing back.** The processor's byte comes straight from
   the block register on the other clock, 70 ns or more after the
   block changed. Place and route does not time this path; the
   reasoning does.

## What it is not

- Two read ports, ROM only, blocks of 16 bytes: enough for the NES
  and the 2600. A machine that needs writes or a third port while
  running would need more of the engine.
- No write while a game runs. Saves are not in main memory.
- A read of pattern ROM through 2007h less than two processor cycles
  after its address changed gets the block before. No program has a
  reason to do it (an instruction that reads is four cycles long); on
  SDRAM and in block RAM it works.
