# From Zeitlos

Ours (Lone Dynamics), copied unchanged from machboot's tree at commit
`56f7ae6`, which has them from Zeitlos:

| File | What |
|---|---|
| `zeitlos32_alu.v`, `zeitlos32_decode.v`, `zeitlos32_lsu.v`, `zeitlos32_muldiv.v` | zeitlos32, the multi-cycle RV32IM core with a Wishbone bus (in machboot under rtl/cpu/zeitlos32) |
| `zeitlos32.v` | **forked** (mach65): `ENABLE_COMPRESSED`, RV32C, off by default; off, it is proven equivalent to the original. To go back to Zeitlos ([docs/zeitlos32-compressed.md](../../../docs/mach65/zeitlos32-compressed.md)) |
| `zeitlos32_cexp.v` | **new**, for that option: the RV32C expander, adapted from Kakao's `kakao64_cexp.v` (commit `030a634`) |
| `tests/` | zeitlos32's test suite, from Zeitlos at `b62a74b`, with the additions for the option (`make check-zeitlos32` runs it) |
| `spim.v` | The SPI master the card hangs on (in machboot under rtl/zeitlos) |

`shell/rtl/sh_iop.v` is what uses them.

## ddr3/

Zeitlos's DDR3 main memory, from Zeitlos itself at commit `b62a74b`
(docs/ddr3.md says how mach65 uses it):

| File | What | |
|---|---|---|
| `ddr3_ctrl.v` | the controller (in Zeitlos under rtl/mem) | unchanged |
| `ddr3_phy_ecp5.v`, `ddr3_rdasm.v`, `ddr3_phy_init.v` | the ECP5 PHY, its read assembly, its start-up | unchanged |
| `ddr3_clk.v`, `pll2.v` | the 96 MHz edge clock and the 48 MHz divided from it (pll2.v is in Zeitlos under rtl/clk; it wants `OSC48` defined) | unchanged |
| `ddr3_m65.v` | Zeitlos's `ddr3.v`, **forked**: renamed, with a second master on the PHY's command side for `shell/rtl/sh_ddr3mem.v`. With that master's inputs at rest it is `ddr3.v` | 57 lines differ |

Zeitlos's bench of the controller, its simulation PHY and its model
of the DRAM are in `sim/zeitlos/`, unchanged (in Zeitlos under
rtl/tb).

## usb/

Zeitlos's USB host controller, from Zeitlos at commit `b62a74b`,
unchanged (docs/usb.md says how mach65 uses it; Zeitlos's
docs/usb_host.md is its documentation):

| File | What |
|---|---|
| `usb_host.v` | the Wishbone front end, the packet buffer, the scheduler and its poll slots, the pins |
| `usb_xact.v`, `usb_sie.v` | the transaction engine and the serial interface engine |
| `usb_port.v` | a root port: attach, speed, reset |
| `usb_hid_compat.v` | the two blocks that hold a boot keyboard's or mouse's state |

`shell/rtl/sh_usb.v` is what uses them.
