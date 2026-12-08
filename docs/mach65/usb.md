> Copied from mach65 at commit `ee790d0`, unchanged except for links to mach65 pages not copied here. It describes the shell as mach65 uses it; mach68's changes are in [../shell.md](../shell.md).

# USB: keyboards and game pads

The controllers come through **Zeitlos's USB host controller**,
served by the I/O processor's firmware: full-speed devices as well as
low-speed ones, hubs, and pads read by what they say of themselves
instead of by guessing. (The test bitstreams use a smaller HID host
that sees low-speed devices only.)

The controller is proven under Zeitlos and machboot on these boards
and pins; in mach65 it has run with a few keyboards and pads so far.

## What is whose

| | |
|---|---|
| The host controller: `shell/ext/zeitlos/usb/` | Zeitlos's, five files, **unchanged** ([reuse.md](https://github.com/machdyne/mach65/blob/ee790d0/docs/reuse.md)). It does the wire, the transactions, the port's reset and its timers, and polls a device's interrupt endpoint by itself once it is told to |
| `shell/rtl/sh_usb.v` | ours: the controller on the board's 48 MHz, and the crossing between that clock and the I/O processor's (the pixel clock) |
| `shell/fw/usb.c`, `usb.h` | machboot's small stack (enumeration, hubs, keyboards, flash drives), **forked by one addition: game pads**, marked where it touches the file |
| `shell/fw/hidpad.c` | ours: reading a pad's HID report descriptor |
| `shell/fw/pads.c` | ours: keyboards and pads to the machine's two controllers, the reset button and the menu key |

Why machboot's stack and not Zeitlos's own: Zeitlos's is 6,700 lines
for a kernel with processes (serial adapters, ethernet, mass storage
with a file system); machboot's is its small sibling, 1,250 lines made
for a processor exactly like this one that polls and has no
interrupts, and it keeps the rules Zeitlos's learnt on hardware (its
head lists them). The controller's gateware is Zeitlos's current one,
which is newer than machboot's copy by one fix (a stuffed bit before
the end of a packet).

## What works

| | |
|---|---|
| Keyboards | two, at low or full speed. Boot protocol; the controller keeps the keys, the firmware reads them |
| Game pads | two, at low or full speed, anything that is HID and whose report descriptor shows directions or buttons. The first found is controller 1, the second controller 2 |
| Hubs | **carried over, not tried here**: machboot's code for them is in, unchanged (two hubs, one behind the other, six devices in all), and a pad behind one takes the same path as a keyboard; but no bench of ours has a hub in it |
| Flash drives | machboot's code is in and `fat.c` can read one; the menu does not look at them yet |
| Settings | a pad set up on the Controllers screen, kept on the card, read back at power-on, put back as made; the game sees the buttons as set (`make check-settings`, NES; the 2600's in `make check-a2600`) |

A keyboard's keys: arrows, X = A, Z = B, Enter = Start,
Tab or Shift = Select, F12 = the reset button, Esc = the menu. Both
keyboards are controller 1.

## Which button is which

A pad's report descriptor says where its buttons are and how they are
numbered, not what is printed on them. The rule here is the one the
small HID host has built in, which suits the common pads with four
face buttons numbered X, A, B, Y:

| NES | Pad |
|---|---|
| A | button 2 |
| B | buttons 1, 3 and 4 |
| Select, Start | buttons 9 and 10; on a pad with fewer than ten buttons, its last but one and its last |
| Directions | a direction pad, a hat switch, or the X and Y axes (pushed into their outer quarter); all that the pad has count |
| Back to the menu | Select and Start held for a second |

That is the mapping a pad has **as made**. Any pad can be set up
otherwise:

## Setting a pad up (Controllers)

The menu's last row, after the images, is **Controllers...**. Its
screen shows the two pads with their USB vendor and product numbers,
and for the one chosen (Up, Down) what presses each of the machine's
controls:

| | |
|---|---|
| A | set the pad up: the screen asks for each control in turn ("Press for Up"); press what should be it. A stick, the hat, a direction pad or any of 16 buttons will do; two pressed together are both kept. Nothing within 5 s leaves the control as it was |
| | then its **new** A (on the 2600: Fire) keeps the mapping, and its new Select (Game Select) starts again; nothing for 10 s, or Esc, keeps the old one. So a mapping is only kept once it has been shown to work |
| Select | put the pad back as made |
| B, Esc | back to the list (the card is read again) |

The controls are the machine's: on the NES Up, Down, Left, Right, A,
B, Select, Start; on the 2600 Up, Down, Left, Right, Fire, Game Reset,
Game Select (Fire is then that alone; as made, the 2600's fire button
is A or B).

A mapping is kept for that **kind** of pad (its vendor and product
numbers) and that machine, in `\SYS\MACH65\PADS.CFG` on the card
(512 bytes, `shell/fw/settings.h` gives the layout;
`tools/padscfg.py` prints it): two pads of one kind share it, and a
pad of another kind keeps its own. Twelve are kept; the one changed
longest ago goes first. The file is written the moment a mapping is
kept, as saves are (`fatw.c`); without a card, or if the write fails,
the screen says so and the mapping lasts until power-off.

The keyboard's keys are fixed (above), and work on every screen; Esc
always brings the menu back. On the pad, Select and Start held for a
second do, as the pad's mapping has them.

What the screen can map is what the pad's report descriptor describes
(`hidpad.c`): buttons 1 to 16, one hat, a direction pad, the X and Y
axes. A button the descriptor does not describe, or describes wrongly,
cannot be mapped: please report the pad.

Not handled: a pad whose report is longer than one packet of its
endpoint (none of the plain ones); pads that are not HID at all (the
Xbox 360's own protocol); a pad that hides its buttons behind a
vendor's page until it is sent a command.

## How it fits together

The I/O processor reaches the controller at `7000_0000h`, at the
offsets Zeitlos's documentation gives. The controller's clock is the
board's 48 MHz oscillator on both boards; an access crosses from the
pixel clock and back and costs the processor about eight of its
clocks.

The firmware calls `pads_step()` wherever it waits or loops: the
menu, while loading, while a game runs. That runs machboot's state
machines a step (plugging, unplugging, enumeration, hubs), reads the
keyboards' keys from the controller's two "compat" blocks and the
pads' latest reports from its packet buffer, and writes the result to
one register (`28h`: the two controllers, reset, menu). From that
register the buttons go to the machine and to the menu alike, together
with the pad inputs the benches use.

A game sees a button a few milliseconds after the device reported it:
the device is polled every 8 ms or oftener (its own interval, cut to
8), and the firmware's loop while a game runs comes round every
millisecond or two (an estimate, not measured).

The firmware with the stack is 39 KB of code and 14 KB of data; the
I/O processor has 64 KB now (40 before).

## Known unknowns

- **Devices.** The simulation has one keyboard and one pad of its own
  making ([verification.md](https://github.com/machdyne/mach65/blob/ee790d0/docs/verification.md)); real ones answer
  slower, stall requests, and describe themselves in ways the
  specification allows and nobody expects. Reports of pads that do or
  do not work are welcome.
- **Hubs**: carried over from machboot, not tested here.
- **The default button rule** on real pads: if yours comes out wrong,
  map it on the Controllers screen.
