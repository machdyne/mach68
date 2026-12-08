# Copied from Mach86

Mach86 is ours (docs/cleanroom.md). Files here are copies, unchanged,
so that fixes can move both ways. Mach86 commit `b06aa90`.

| File here | In Mach86 | What |
|---|---|---|
| `shell/ext/mach86/m86_dvi.v` | rtl/soc/m86_dvi.v | DVI: the TMDS encoder and the two-bits-a-clock serialiser, proven on Lakritz and the Sechzig boards through Zeitlos's gpu_ddmi.v, which it follows |
| `shell/ext/mach86/tools/ecp5_bram_sim.py` | tools/ecp5_bram_sim.py | A simulation model of the ECP5's block RAM as Yosys maps memories to it, for the gate-level test (`make check-gate`) |
