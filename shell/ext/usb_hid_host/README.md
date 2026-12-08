# usb_hid_host

A USB HID host in gateware, by nand2mario (based on work by hi631):
https://github.com/nand2mario/usb_hid_host. **Apache License 2.0**
(`LICENSE` here): third-party, not under this repository's licence.
`README-upstream.txt` is its own README.

This copy is Mach86's (rtl/ext/usb_hid_host at Mach86 commit
`b06aa90`), which is Zeitlos's with two array declarations written as
plain Verilog. One change here: `usb_hid_host_rom.v` reads its program
by its path from the repository's root, where our builds run.

As it matters to mach65:

- One device a port, **low speed only** (1.5 Mbit/s). Many plain
  keyboards and simple pads are; many newer ones are full speed and
  will not be seen. No hubs.
- Keyboards in boot protocol: the modifier byte and the first four
  keys held (so: two directions and two buttons at once, no more).
- Pads: the few layouts the core knows by their reports; which pad
  gives which button is the core's, and untried by us.
- It needs a 12 MHz clock and 15 kOhm pull-downs on D+ and D-.

It is the stopgap for controllers until the I/O processor runs
Zeitlos's USB stack. It is not simulated here beyond being compiled;
what turns its outputs into buttons, `shell/rtl/sh_pad.v`, is ours
and is tested.
