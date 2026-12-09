# mach68 -- everything that needs no board.  `make help` says what there is.
CFLAGS := -O2 -Wall -Wextra
VEC := build/vec/m68000/v1

help:
	@echo "make check        every test below, in order"
	@echo "make check-docs   documents name files that exist"
	@echo "make check-model  the 68000 model against the single-step tests (needs make vectors)"
	@echo "make check-misc   the 68000 model where the single-step tests do not look: reset, interrupts, STOP, trace, wait states"
	@echo "make vectors      fetch the single-step tests (182 MB)"
	@echo "make check-st     mach68's ST test ROM in the ST model: every check green"
	@echo "make emutos       build EmuTOS from its source (needs an m68k-elf gcc: tools/emutos/build-toolchain.sh)"
	@echo "make check-emutos EmuTOS boots to its desktop in the ST model and opens drive A with the mouse"
	@echo "make check-amiga   the Amiga test ROM in the A500 model"
	@echo "make check-aros-floppy  AROS boots from its boot floppy in the A500 model"
	@echo "make check-aros    AROS's ROM in the A500 model, to its boot screen (needs build/aros/: docs/amiga.md)"
	@echo "make st-disk      build/test.st, a 720 KB disk with tests/st/README.TXT on it"
	@echo "make check-rtl-m68  the gateware 68000 (Verilator) against the single-step tests"
	@echo "make check-st-rtl   the ST test ROM with the gateware 68000, in lockstep with the model"
	@echo "make check-emutos-rtl  EmuTOS to its desktop with the gateware 68000, in lockstep with the model (long)"
	@echo "make check-st-vl    the ST test ROM on the whole ST in gateware, in lockstep with the model"
	@echo "make check-emutos-vl  EmuTOS on the whole ST in gateware, in lockstep with the model (long)"
	@echo "make synth-st     the whole ST in gateware through yosys and nextpnr for the 25F: size and speed"
	@echo "make synth-amiga  the gateware Amiga with its SDRAM controller through yosys and nextpnr for the 25F: size and speed"
	@echo "make synth-m68    the gateware 68000 alone through yosys and nextpnr for the 25F: size and speed"
	@echo "make firmware     the I/O processor's firmware for the ST (needs clang and ld.lld for RISC-V)"
	@echo "make check-board  the ST as a system from power-on: the firmware loads EmuTOS from a card image, the desktop comes up (long)"
	@echo "make bit-st-lakritz  the bitstream for the Lakritz (runs EmuTOS on a board)"
	@echo "make bit-amiga-lakritz  the Amiga's (A500) bitstream for the Lakritz"
	@echo "make check-amiga-board  the Amiga as a system from power-on: AROS's ROMs from a card image to its boot screen (long)"
	@echo "make bit-st-ml2   the bitstream for the Mozart ML2, memory in DDR3 (not yet run on a board)"
	@echo "make check-st-vld the ST with its memory in DDR3, in lockstep with the model (slow)"

check: check-docs check-model check-misc check-st check-amiga
	@echo "all passed"

check-docs:
	python3 tools/checkdocs.py

vectors:
	sh tools/fetch_vectors.sh

# ---- the 68000 ----
build/m68_vec: sim/m68_vec.c model/m68.c model/m68.h
	@mkdir -p build
	$(CC) $(CFLAGS) -o $@ sim/m68_vec.c model/m68.c
build/m68_misc: sim/m68_misc.c model/m68.c model/m68.h
	@mkdir -p build
	$(CC) $(CFLAGS) -o $@ sim/m68_misc.c model/m68.c
check-model: build/m68_vec
	@test -d $(VEC) || { echo "no vectors: make vectors"; exit 1; }
	./build/m68_vec $(VEC)/*.json.bin
check-misc: build/m68_misc
	./build/m68_misc

# ---- the ST ----
ST_SRC := model/st.c model/st_mfp.c model/st_ikbd.c model/st_psg.c model/st_fdc.c model/m68.c
ST_HDR := model/st.h model/st_chips.h model/m68.h
AS68 ?= m68k-linux-gnu-as
LD68 ?= m68k-linux-gnu-ld
build/st_run: sim/st_run.c $(ST_SRC) $(ST_HDR)
	@mkdir -p build
	$(CC) $(CFLAGS) -o $@ sim/st_run.c $(ST_SRC)
build/roms/sttest.img: roms/st/sttest.S
	@mkdir -p build/roms
	$(AS68) -m68000 -o build/roms/sttest.o $<
	$(LD68) -e 0xfc0000 -Ttext=0xfc0000 --oformat binary -o $@ build/roms/sttest.o
AMIGA_SRC := model/amiga.c model/amiga_cia.c model/amiga_disk.c model/amiga_ide.c model/atapi.c model/m68.c
AMIGA_HDR := model/amiga.h model/atapi.h model/m68.h
build/amiga_run: sim/amiga_run.c $(AMIGA_SRC) $(AMIGA_HDR)
	@mkdir -p build
	$(CC) $(CFLAGS) -o $@ sim/amiga_run.c $(AMIGA_SRC)
build/roms/atest.img: roms/amiga/atest.S
	@mkdir -p build/roms
	$(AS68) -m68000 -o build/roms/atest.o $<
	$(LD68) -e 0xfc0000 -Ttext=0xfc0000 --oformat binary -o $@ build/roms/atest.o
check-amiga: build/amiga_run build/roms/atest.img
	./build/amiga_run -r build/roms/atest.img -n 150 -s tests/atest.script
check-aros: build/amiga_run
	@test -f build/aros/aros-rom.bin || { echo "no AROS ROM: build/aros/aros-rom.bin and aros-ext.bin (docs/amiga.md)"; exit 1; }
	./build/amiga_run -r build/aros/aros-rom.bin -x build/aros/aros-ext.bin -n 700 -s tests/aros.script
check-aros-floppy: build/amiga_run
	@test -f build/aros/bootdisk-amiga-m68k.adf || { echo "no AROS boot floppy: build/aros/bootdisk-amiga-m68k.adf (docs/amiga.md)"; exit 1; }
	./build/amiga_run -r build/aros/aros-rom.bin -x build/aros/aros-ext.bin -a build/aros/bootdisk-amiga-m68k.adf -n 3300 -s tests/aros-floppy.script
check-st: build/st_run build/roms/sttest.img
	./build/st_run -r build/roms/sttest.img -n 400 -s tests/sttest.script
st-disk: build/test.st
build/test.st: tools/mkstdisk.py tests/st/README.TXT
	python3 tools/mkstdisk.py $@ tests/st/README.TXT
emutos:
	sh tools/emutos/build.sh
check-emutos: build/st_run build/test.st
	@test -f build/emutos/etos192us.img || { echo "no EmuTOS: make emutos"; exit 1; }
	python3 tools/mkstdisk.py build/test.st tests/st/README.TXT
	./build/st_run -r build/emutos/etos192us.img -a build/test.st -n 1250 -s tests/emutos.script
# ---- the Amiga in gateware (Verilator), in lockstep with the model ----
RTL_AMIGA := rtl/amiga/amiga.v rtl/amiga/amiga_cia.v rtl/amiga/amiga_ide.v
RTL_AMIGA_SYS := $(RTL_AMIGA) rtl/amiga/amiga_mem.v rtl/amiga/amiga_disp.v rtl/amiga/amiga_sys.v
AMIGA_OBJ := $(patsubst model/%.c,build/obj/%.o,$(AMIGA_SRC))
build/obj/amiga%.o: model/amiga%.c $(AMIGA_HDR)
	@mkdir -p build/obj
	$(CC) $(CFLAGS) -c -o $@ $<
build/amiga_vl: $(RTL_M68) $(UCODE) $(RTL_AMIGA) sim/amiga_vl.cpp $(AMIGA_OBJ)
	@mkdir -p build/vl_amiga; rm -f build/vl_amiga/amiga_vl
	$(VERILATOR) -Irtl/cpu/m68 --cc --exe --build -O3 --public-flat-rw -Wno-fatal -Wno-WIDTH -Wno-BLKSEQ --top-module amiga -CFLAGS -O2 -j 8 \
		-Mdir build/vl_amiga -o amiga_vl $(abspath $(RTL_AMIGA) $(RTL_M68) sim/amiga_vl.cpp) -LDFLAGS "$(abspath $(AMIGA_OBJ))" > build/vl_amiga.log 2>&1 || { grep -E "%Error" build/vl_amiga.log | head -20; exit 1; }
	cp build/vl_amiga/amiga_vl $@
# ... with its memory in SDRAM (rtl/amiga/amiga_sys.v, sim/sdram_model.h)
build/amiga_svl: $(RTL_M68) $(UCODE) $(RTL_AMIGA_SYS) sim/amiga_vl.cpp sim/sdram_model.h $(AMIGA_OBJ)
	@mkdir -p build/vl_amigas; rm -f build/vl_amigas/amiga_svl
	$(VERILATOR) -Irtl/cpu/m68 --cc --exe --build -O3 --public-flat-rw -Wno-fatal -Wno-WIDTH -Wno-BLKSEQ --top-module amiga_sys -CFLAGS "-O2 -DAMIGA_SYS" -j 8 \
		-Mdir build/vl_amigas -o amiga_svl $(abspath $(RTL_AMIGA_SYS) $(RTL_M68) sim/amiga_vl.cpp) -LDFLAGS "$(abspath $(AMIGA_OBJ))" > build/vl_amigas.log 2>&1 || { grep -E "%Error" build/vl_amigas.log | head -20; exit 1; }
	cp build/vl_amigas/amiga_svl $@
check-amiga-svl: build/amiga_svl build/roms/atest.img
	./build/amiga_svl -r build/roms/atest.img -n 150 -s tests/atest.script
check-amiga-vl: build/amiga_vl build/roms/atest.img
	./build/amiga_vl -r build/roms/atest.img -n 150 -s tests/atest.script
check-aros-vl: build/amiga_vl
	@test -f build/aros/aros-rom.bin || { echo "no AROS ROM: build/aros/aros-rom.bin and aros-ext.bin (docs/amiga.md)"; exit 1; }
	./build/amiga_vl -r build/aros/aros-rom.bin -x build/aros/aros-ext.bin -n 700 -s tests/aros.script
check-aros-floppy-vl: build/amiga_vl
	@test -f build/aros/bootdisk-amiga-m68k.adf || { echo "no AROS boot floppy: build/aros/bootdisk-amiga-m68k.adf (docs/amiga.md)"; exit 1; }
	./build/amiga_vl -r build/aros/aros-rom.bin -x build/aros/aros-ext.bin -a build/aros/bootdisk-amiga-m68k.adf -n 3300 -s tests/aros-floppy.script

# ---- the gateware 68000 (Verilator) ----
RTL_M68 := rtl/cpu/m68/m68.v
UCODE := rtl/cpu/m68/m68_ucode.vh
$(UCODE) rtl/cpu/m68/m68_ucode.h: tools/m68uc.py
	python3 tools/m68uc.py
VERILATOR ?= verilator
VFLAGS := -Irtl/cpu/m68 --cc --exe --build -O3 --public-flat-rw -Wno-fatal -Wno-WIDTH -Wno-BLKSEQ --top-module m68 -CFLAGS -O2 -j 8
build/m68_rtl_vec: $(RTL_M68) $(UCODE) sim/m68_rtl_vec.cpp
	@mkdir -p build/vl_vec
	$(VERILATOR) $(VFLAGS) -Mdir build/vl_vec -o m68_rtl_vec $(abspath $(RTL_M68) sim/m68_rtl_vec.cpp)
	cp build/vl_vec/m68_rtl_vec $@
check-rtl-m68: build/m68_rtl_vec
	@test -d $(VEC) || { echo "no vectors: make vectors"; exit 1; }
	./build/m68_rtl_vec $(VEC)/*.json.bin
ST_OBJ := $(patsubst model/%.c,build/obj/%.o,$(ST_SRC))
build/obj/%.o: model/%.c $(ST_HDR)
	@mkdir -p build/obj
	$(CC) $(CFLAGS) -c -o $@ $<
build/st_rtl: $(RTL_M68) $(UCODE) sim/st_rtl.cpp $(ST_OBJ)
	@mkdir -p build/vl_st
	$(VERILATOR) $(VFLAGS) -Mdir build/vl_st -o st_rtl $(abspath $(RTL_M68) sim/st_rtl.cpp) -LDFLAGS "$(abspath $(ST_OBJ))"
	cp build/vl_st/st_rtl $@
check-st-rtl: build/st_rtl build/roms/sttest.img
	./build/st_rtl -r build/roms/sttest.img -n 400 -s tests/sttest.script
# ---- the whole ST in gateware (Verilator), in lockstep with the model ----
RTL_ST := rtl/st/st.v rtl/st/st_mfp.v rtl/st/st_acia.v rtl/st/st_fdc.v rtl/st/st_mem.v rtl/st/st_disp.v rtl/st/st_sys.v
build/st_vl: $(RTL_M68) $(UCODE) $(RTL_ST) sim/sdram_model.h sim/st_vl.cpp $(ST_OBJ)
	@mkdir -p build/vl_stv
	$(VERILATOR) -Irtl/cpu/m68 --cc --exe --build -O3 --public-flat-rw -Wno-fatal -Wno-WIDTH -Wno-BLKSEQ --top-module st_sys -CFLAGS -O2 -j 8 \
		-Mdir build/vl_stv -o st_vl $(abspath $(RTL_ST) $(RTL_M68) sim/st_vl.cpp) -LDFLAGS "$(abspath $(ST_OBJ))"
	cp build/vl_stv/st_vl $@
# the same ST with its memory in DDR3 (rtl/st/st_sysd.v, rtl/st/st_ddr3.v, Zeitlos's controller, and
# sim/ddr3_phy_model.v in place of its PHY and the DRAM); ST_PH=1 in the environment runs the DDR3 clock
# half a cycle off the ST's
RTL_DDR3 := rtl/st/st_ddr3.v rtl/st/st_sysd.v shell/ext/zeitlos/ddr3/ddr3_m65.v shell/ext/zeitlos/ddr3/ddr3_ctrl.v sim/ddr3_phy_model.v
build/st_vld: $(RTL_M68) $(UCODE) $(RTL_ST) $(RTL_DDR3) sim/st_vl.cpp $(ST_OBJ)
	@mkdir -p build/vl_stvd
	$(VERILATOR) -Irtl/cpu/m68 --cc --exe --build -O3 --public-flat-rw -Wno-fatal -Wno-WIDTH -Wno-BLKSEQ -Wno-UNOPTFLAT -Wno-CASEOVERLAP -Wno-MULTIDRIVEN \
		--top-module st_sysd --flatten -GINIT_DIV=100 -CFLAGS -O2 -CFLAGS -DST_DDR3 -j 8 \
		-Mdir build/vl_stvd -o st_vld $(abspath $(RTL_ST) $(RTL_DDR3) $(RTL_M68) sim/st_vl.cpp) -LDFLAGS "$(abspath $(ST_OBJ))" > build/vl_stvd.log 2>&1 || { grep -E "%Error" build/vl_stvd.log | head -20; exit 1; }
	cp build/vl_stvd/st_vld $@
check-st-vld: build/st_vld build/roms/sttest.img
	./build/st_vld -r build/roms/sttest.img -n 400 -s tests/sttest.script
	ST_PH=1 ./build/st_vld -r build/roms/sttest.img -n 100
check-emutos-vld: build/st_vld build/test.st
	@test -f build/emutos/etos192us.img || { echo "no EmuTOS: make emutos"; exit 1; }
	./build/st_vld -r build/emutos/etos192us.img -a build/test.st -n 1250 -s tests/emutos.script
check-st-vl: build/st_vl build/roms/sttest.img
	./build/st_vl -r build/roms/sttest.img -n 400 -s tests/sttest.script
check-emutos-vl: build/st_vl build/test.st
	@test -f build/emutos/etos192us.img || { echo "no EmuTOS: make emutos"; exit 1; }
	./build/st_vl -r build/emutos/etos192us.img -a build/test.st -n 1250 -s tests/emutos.script

# the core alone, ports on pins: a measure of its size and speed, not a design to load
synth-m68: $(RTL_M68) $(UCODE)
	@mkdir -p build/synth
	yosys -q -p "read_verilog -Irtl/cpu/m68 $(RTL_M68); synth_ecp5 -top m68 -json build/synth/m68.json; tee -o build/synth/m68.stat stat"
	timeout 900 nextpnr-ecp5 --25k --package CABGA256 --speed 6 --json build/synth/m68.json --freq 32 --seed 1 2> build/synth/nextpnr.log || echo "(nextpnr did not finish in 15 minutes)"
	@grep -E "TRELLIS_COMB|TRELLIS_FF|MULT18X18D|Max frequency" build/synth/nextpnr.log | tail -5
# the whole ST in gateware, in a harness that folds its ports onto a few pins: size and speed
synth-st: $(RTL_M68) $(UCODE) $(RTL_ST) tools/synth/st_pins.v
	@mkdir -p build/synth_st
	yosys -q -p "read_verilog -Irtl/cpu/m68 tools/synth/st_pins.v $(RTL_ST) $(RTL_M68); synth_ecp5 -top st_pins -json build/synth_st/st_pins.json; tee -o build/synth_st/st_pins.stat stat"
	timeout 1200 nextpnr-ecp5 --25k --package CABGA256 --speed 6 --json build/synth_st/st_pins.json --freq 32 --seed 1 --timing-allow-fail 2> build/synth_st/nextpnr.log || echo "(nextpnr failed or did not finish in 20 minutes)"
	@grep -E "TRELLIS_COMB|TRELLIS_FF|DP16KD|MULT18X18D|Max frequency" build/synth_st/nextpnr.log | tail -5
# the gateware Amiga with its SDRAM controller, in a harness that folds its ports onto a few pins: size and speed
synth-amiga: $(RTL_M68) $(UCODE) $(RTL_AMIGA_SYS) tools/synth/amiga_sys_pins.v tools/synth/amiga_sys_pins.lpf
	@mkdir -p build/synth_amiga
	yosys -q -p "read_verilog -Irtl/cpu/m68 tools/synth/amiga_sys_pins.v $(RTL_AMIGA_SYS) $(RTL_M68); synth_ecp5 -abc9 -top amiga_sys_pins -json build/synth_amiga/amiga_sys_pins.json; tee -o build/synth_amiga/amiga_sys_pins.stat stat"
	timeout 1800 nextpnr-ecp5 --25k --package CABGA256 --speed 6 --json build/synth_amiga/amiga_sys_pins.json --lpf tools/synth/amiga_sys_pins.lpf --lpf-allow-unconstrained --seed 1 --timing-allow-fail 2> build/synth_amiga/nextpnr.log || echo "(nextpnr failed or did not finish in 30 minutes)"
	@grep -E "TRELLIS_COMB|TRELLIS_FF|DP16KD|MULT18X18D|Max frequency" build/synth_amiga/nextpnr.log | tail -6
check-emutos-rtl: build/st_rtl build/test.st
	@test -f build/emutos/etos192us.img || { echo "no EmuTOS: make emutos"; exit 1; }
	./build/st_rtl -r build/emutos/etos192us.img -a build/test.st -n 1250 -s tests/emutos.script

# ---- the shell: the I/O processor's firmware for the ST (RISC-V, RV32I; clang and lld) ----
FW_CC ?= clang --target=riscv32-unknown-elf
FW_LD ?= ld.lld
FW_OBJCOPY ?= llvm-objcopy
FW_FLAGS := -march=rv32i -mabi=ilp32 -Os -ffreestanding -fno-builtin -nostdlib -Wall -Wextra -ffunction-sections -fdata-sections \
            -Ishell/fw/st_inc -Ishell/fw -Imodel
FW_ST_SRC := shell/fw/start.S shell/fw/st_main.c shell/fw/rt_rv32i.c shell/fw/sd.c shell/fw/fat.c shell/fw/lib.c shell/fw/usb.c shell/fw/hidpad.c model/st_ikbd.c
build/fw/st/iop.hex: $(FW_ST_SRC) $(wildcard shell/fw/*.h shell/fw/st_inc/*.h) model/st_chips.h shell/fw/link.ld tools/bin2hex32.py tools/fwbuild.sh
	@mkdir -p $(dir $@)
	sh tools/fwbuild.sh ddr3:st $@ "$(FW_CC) $(FW_FLAGS)" "$(FW_LD)" "$(FW_OBJCOPY)" $(FW_ST_SRC)
build/font8x8.hex: roms/common/font8x8.mem tools/mkfont.py
	@mkdir -p build
	python3 tools/mkfont.py $< $@
FW_AM_SRC := shell/fw/start.S shell/fw/amiga_main.c shell/fw/rt_rv32i.c shell/fw/sd.c shell/fw/fat.c shell/fw/lib.c shell/fw/usb.c shell/fw/hidpad.c model/atapi.c
build/fw/amiga/iop.hex: $(FW_AM_SRC) $(wildcard shell/fw/*.h) model/atapi.h shell/fw/link.ld tools/bin2hex32.py tools/fwbuild.sh
	@mkdir -p build/fw/amiga
	sh tools/fwbuild.sh sdram:amiga $@ "$(FW_CC) $(FW_FLAGS)" "$(FW_LD)" "$(FW_OBJCOPY)" $(FW_AM_SRC)
firmware: build/fw/st/iop.hex build/fw/amiga/iop.hex build/font8x8.hex

# ---- the ST as a system on a board with SDRAM (boards/st/st_board.v), in Verilator: from the card to EmuTOS ----
SHELL_RTL := shell/rtl/sh_iop68.v shell/rtl/sh_text.v shell/rtl/sh_usb.v shell/ext/mach86/m86_dvi.v \
             $(addprefix shell/ext/zeitlos/usb/,usb_host.v usb_port.v usb_sie.v usb_xact.v usb_hid_compat.v) \
             shell/ext/zeitlos/zeitlos32.v shell/ext/zeitlos/zeitlos32_alu.v shell/ext/zeitlos/zeitlos32_decode.v \
             shell/ext/zeitlos/zeitlos32_lsu.v shell/ext/zeitlos/zeitlos32_muldiv.v shell/ext/zeitlos/zeitlos32_cexp.v shell/ext/zeitlos/spim.v
HID_RTL := shell/ext/usb_hid_host/usb_hid_host.v shell/ext/usb_hid_host/usb_hid_host_rom.v
BOARD_RTL := boards/st/st_board.v $(RTL_ST) $(SHELL_RTL)
build/vboard/st_board_tb: Makefile $(RTL_M68) $(UCODE) $(BOARD_RTL) sim/st_board_tb.cpp sim/sdram_model.h sim/sdcard_model.h
	verilator -Irtl/cpu/m68 --cc --exe --build -O3 --public-flat-rw -Wno-fatal -Wno-WIDTH -Wno-BLKSEQ -Wno-UNOPTFLAT -Wno-CASEOVERLAP \
		--top-module st_board --flatten -GRCNT_BITS=4 -GUSB_HOST=0 -CFLAGS -O2 -j 8 \
		-Mdir build/vboard -o st_board_tb $(abspath $(BOARD_RTL) $(RTL_DDR3) $(RTL_M68) sim/st_board_tb.cpp) > build/vboard.log 2>&1 || { tail -30 build/vboard.log; exit 1; }
build/vboardd/st_board_tb: Makefile $(RTL_M68) $(UCODE) $(BOARD_RTL) $(RTL_DDR3) sim/st_board_tb.cpp sim/sdcard_model.h
	verilator -Irtl/cpu/m68 --cc --exe --build -O3 --public-flat-rw -Wno-fatal -Wno-WIDTH -Wno-BLKSEQ -Wno-UNOPTFLAT -Wno-CASEOVERLAP -Wno-MULTIDRIVEN \
		--top-module st_board --flatten -GRCNT_BITS=4 -GUSB_HOST=0 -GMEM_DDR3=1 -GDDR3_INIT_DIV=100 -CFLAGS -O2 -CFLAGS -DST_DDR3 -j 8 \
		-Mdir build/vboardd -o st_board_tb $(abspath $(BOARD_RTL) $(RTL_DDR3) $(RTL_M68) sim/st_board_tb.cpp) > build/vboardd.log 2>&1 || { grep %Error build/vboardd.log | head -20; exit 1; }
check-board-ddr3: build/vboardd/st_board_tb build/card.img firmware
	./build/vboardd/st_board_tb build/card.img -n 1000 -s tests/board.script
build/card.img: build/emutos/etos192us.img build/test.st tools/mkfatimg.py
	python3 tools/mkfatimg.py $@ -p MACH68 -d ST TOS.IMG=build/emutos/etos192us.img A.ST=build/test.st
# the Amiga as a system on the Lakritz: from power-on with a card (AROS's ROMs, its boot floppy as DF0)
AMIGA_BOARD_RTL := boards/amiga/amiga_board.v $(RTL_AMIGA_SYS) rtl/amiga/amiga_track.v shell/rtl/sh_iopam.v $(filter-out shell/rtl/sh_iop68.v,$(SHELL_RTL))
build/amiga_card.img: tools/mkfatimg.py
	@test -f build/aros/aros-rom.bin || { echo "no AROS ROM: build/aros/aros-rom.bin and aros-ext.bin (docs/amiga.md)"; exit 1; }
	python3 tools/mkfatimg.py $@ -p MACH68 -d AMIGA KICK.ROM=build/aros/aros-rom.bin EXT.ROM=build/aros/aros-ext.bin
build/amiga_card_df0.img: tools/mkfatimg.py
	@test -f build/aros/bootdisk-amiga-m68k.adf || { echo "no AROS boot floppy: build/aros/bootdisk-amiga-m68k.adf (docs/amiga.md)"; exit 1; }
	python3 tools/mkfatimg.py $@ -p MACH68 -d AMIGA KICK.ROM=build/aros/aros-rom.bin EXT.ROM=build/aros/aros-ext.bin DF0.ADF=build/aros/bootdisk-amiga-m68k.adf
build/vamboard/amiga_board_tb: Makefile $(RTL_M68) $(UCODE) $(AMIGA_BOARD_RTL) sim/amiga_board_tb.cpp sim/sdram_model.h sim/sdcard_model.h build/fw/amiga/iop.hex build/font8x8.hex
	@mkdir -p build/vamboard; rm -f build/vamboard/amiga_board_tb
	verilator -Irtl/cpu/m68 --cc --exe --build -O3 --public-flat-rw -Wno-fatal -Wno-WIDTH -Wno-BLKSEQ -Wno-UNOPTFLAT -Wno-CASEOVERLAP -Wno-MULTIDRIVEN \
		--top-module amiga_board -GUSB_HOST=0 -GSD_WAIT=11400 -GRCNT_BITS=4 -CFLAGS -O2 -j 8 \
		-Mdir build/vamboard -o amiga_board_tb $(abspath $(AMIGA_BOARD_RTL) $(RTL_M68) sim/amiga_board_tb.cpp) > build/vamboard.log 2>&1 || { grep %Error build/vamboard.log | head -20; exit 1; }
check-amiga-board: build/vamboard/amiga_board_tb build/amiga_card.img
	./build/vamboard/amiga_board_tb build/amiga_card.img -n 700 -s tests/amiga-board.script
check-board: build/vboard/st_board_tb build/card.img firmware
	./build/vboard/st_board_tb build/card.img -n 1000 -s tests/board.script

# ---- the bitstream for the Lakritz (Yosys, nextpnr-ecp5, ecppack). Runs EmuTOS on a board (docs/board.md). ----
SEED ?= 1
# nextpnr-ecp5 0.6 (Ubuntu's) places and routes the Mozart's design and then crashes writing it, as it
# does with Zeitlos's own DDR3 subsystem alone: a newer one is needed there (NEXTPNR=...)
NEXTPNR ?= nextpnr-ecp5
bit-st-lakritz: $(RTL_M68) $(UCODE) $(BOARD_RTL) boards/st/top.v boards/st/st_clk_lakritz.v shell/rtl/sh_hid2.v $(HID_RTL) boards/lakritz.lpf firmware
	@mkdir -p build/lakritz
	yosys -q -l build/lakritz/st.yosys.log -p "read_verilog -Irtl/cpu/m68 boards/st/top.v boards/st/st_clk_lakritz.v shell/rtl/sh_hid2.v $(HID_RTL) $(BOARD_RTL) $(RTL_M68); synth_ecp5 -top top -json build/lakritz/st.json"
	$(NEXTPNR) --25k --package CABGA256 --speed 6 --seed $(SEED) --lpf boards/lakritz.lpf --json build/lakritz/st.json \
	    --textcfg build/lakritz/st.config --timing-allow-fail -q -l build/lakritz/st.pnr.log
	ecppack --compress build/lakritz/st.config build/lakritz/mach68-st-lakritz.bit
	@grep -E "TRELLIS_COMB|TRELLIS_FF|DP16KD|MULT18X18D|EHXPLLL|Max frequency" build/lakritz/st.pnr.log | tail -9

# ---- the Amiga's bitstream for the Lakritz (run on a board: docs/amiga.md, docs/status.md) ----
# abc9's delay target (ps), about two thirds of the memory's clock period (56.7 MHz). Left to itself abc9 makes every path as fast as it can and
# copies logic to do it (the Amiga's chips were 15% bigger so).
ABC9_D ?= 12000
bit-amiga-lakritz: $(RTL_M68) $(UCODE) $(AMIGA_BOARD_RTL) boards/amiga/top_lakritz.v boards/amiga/amiga_clk_lakritz.v shell/rtl/sh_hid2.v $(HID_RTL) boards/lakritz.lpf build/fw/amiga/iop.hex build/font8x8.hex
	@mkdir -p build/lakritz
	yosys -q -l build/lakritz/amiga.yosys.log -p "read_verilog -Irtl/cpu/m68 boards/amiga/top_lakritz.v boards/amiga/amiga_clk_lakritz.v shell/rtl/sh_hid2.v $(HID_RTL) $(AMIGA_BOARD_RTL) $(RTL_M68); scratchpad -set abc9.D $(ABC9_D); synth_ecp5 -abc9 -top top -json build/lakritz/amiga.json"
	$(NEXTPNR) --25k --package CABGA256 --speed 6 --seed $(SEED) --lpf boards/lakritz.lpf --json build/lakritz/amiga.json \
	    --textcfg build/lakritz/amiga.config --timing-allow-fail -q -l build/lakritz/amiga.pnr.log
	ecppack --compress build/lakritz/amiga.config build/lakritz/mach68-amiga-lakritz.bit
	@grep -E "TRELLIS_COMB|TRELLIS_FF|DP16KD|MULT18X18D|EHXPLLL|Max frequency" build/lakritz/amiga.pnr.log | tail -9

# ---- the display test (a test card in the timings to come: docs/display.md) ----
bit-disptest-lakritz: boards/disptest/disptest.v boards/disptest/top_lakritz.v boards/st/st_clk_lakritz.v shell/ext/mach86/m86_dvi.v boards/lakritz.lpf
	@mkdir -p build/disptest
	yosys -q -l build/disptest/yosys.log -p "read_verilog boards/disptest/top_lakritz.v boards/disptest/disptest.v boards/st/st_clk_lakritz.v shell/ext/mach86/m86_dvi.v; synth_ecp5 -top top -json build/disptest/dt.json"
	$(NEXTPNR) --25k --package CABGA256 --speed 6 --seed $(SEED) --lpf boards/lakritz.lpf --lpf-allow-unconstrained --json build/disptest/dt.json \
	    --textcfg build/disptest/dt.config -q -l build/disptest/pnr.log
	ecppack --compress build/disptest/dt.config build/disptest/mach68-disptest-lakritz.bit
	@grep -E "Max frequency" build/disptest/pnr.log | tail -4

# ---- the bitstream for the Mozart with a Sechzig ML2 (45F, DDR3). NOT RUN ON A BOARD. ----
ZDDR := shell/ext/zeitlos/ddr3
ML2_RTL := boards/st/top_ml2.v boards/st/st_clk_ml2.v shell/rtl/sh_pll_ecp5.v rtl/st/st_ddr3.v rtl/st/st_sysd.v \
           $(ZDDR)/ddr3_m65.v $(ZDDR)/ddr3_ctrl.v $(ZDDR)/ddr3_phy_ecp5.v $(ZDDR)/ddr3_rdasm.v $(ZDDR)/ddr3_phy_init.v
bit-st-ml2: $(RTL_M68) $(UCODE) $(BOARD_RTL) $(ML2_RTL) boards/mozart_ml2.lpf firmware
	@mkdir -p build/ml2
	yosys -q -l build/ml2/st.yosys.log -p "read_verilog -Irtl/cpu/m68 $(ML2_RTL) shell/rtl/sh_hid2.v $(HID_RTL) $(BOARD_RTL) $(RTL_M68); synth_ecp5 -top top -json build/ml2/st.json"
	$(NEXTPNR) --45k --package CABGA256 --speed 6 --seed $(SEED) --lpf boards/mozart_ml2.lpf --json build/ml2/st.json \
	    --textcfg build/ml2/st.config --timing-allow-fail -q -l build/ml2/st.pnr.log
	ecppack --compress build/ml2/st.config build/ml2/mach68-st-ml2.bit
	@grep -E "TRELLIS_COMB|TRELLIS_FF|DP16KD|MULT18X18D|EHXPLLL|Max frequency" build/ml2/st.pnr.log | tail -12

.PHONY: bit-amiga-lakritz check-amiga-board check-amiga check-aros check-aros-floppy check-amiga-svl check-amiga-vl check-aros-vl check-aros-floppy-vl bit-disptest-lakritz firmware check-board check-board-ddr3 bit-st-lakritz bit-st-ml2 check-st-vld check-emutos-vld help check check-docs vectors check-model check-misc check-st emutos check-emutos st-disk check-rtl-m68 check-st-rtl check-emutos-rtl synth-m68 check-st-vl check-emutos-vl synth-st synth-amiga
