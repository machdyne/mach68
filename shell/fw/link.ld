/* mach65 I/O processor: 40 KB of block RAM at 0, the firmware in it from the start */
OUTPUT_ARCH(riscv)
ENTRY(_start)
MEMORY { RAM (rwx) : ORIGIN = 0x0, LENGTH = 0x10000 }
SECTIONS {
	.text : { *(.text.start) *(.text .text.*) } > RAM
	.rodata : { *(.rodata .rodata.* .srodata .srodata.*) } > RAM
	.data : { *(.data .data.* .sdata .sdata.*) } > RAM
	_image_end = .;
	.bss (NOLOAD) : ALIGN(4) { _bss_start = .; *(.bss .bss.* .sbss .sbss.* COMMON) . = ALIGN(4); _bss_end = .; } > RAM
	_end = .;
	ASSERT(_end <= 0xf000, "firmware and its data leave less than 4 KB of stack")
}
