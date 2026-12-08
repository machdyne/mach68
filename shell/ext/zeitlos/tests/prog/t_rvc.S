/*
 * zeitlos32 -- compressed instructions (ENABLE_COMPRESSED).
 *
 * Check ids 1000-1099. Run only on a core built with the option
 * (make COMPRESSED=1): on one without, the first compressed
 * instruction is illegal.
 *
 * Every RV32C instruction, its results checked against the 32-bit
 * instructions around it; 32-bit instructions that straddle a word
 * (starting at an address 2 past a multiple of 4: two fetches); jumps
 * and branches to such addresses; the link address of c.jal and
 * c.jalr (pc + 2) and of a straddling jal (pc + 4); the illegal parcels
 * (all zeroes, a reserved encoding, a floating-point one) and c.ebreak,
 * each skipped by 2; an interrupt taken just before a straddling
 * instruction, returning to it; and a store over the parcel after it
 * in the same word (the fetch buffer must forget the word).
 */

#include "test.h"

#define IRQ_PULSE  0xe0000010

#define r_type_insn(_f7, _rs2, _rs1, _f3, _rd, _opc) \
	.word (((_f7) << 25) | ((_rs2) << 20) | ((_rs1) << 15) | ((_f3) << 12) | ((_rd) << 7) | ((_opc) << 0))

#define getq(_rd, _qs)     r_type_insn(0b0000000, 0, _qs, 0b100, _rd, 0b0001011)
#define setq(_qd, _rs)     r_type_insn(0b0000001, 0, _rs, 0b010, _qd, 0b0001011)
#define retirq()           r_type_insn(0b0000010, 0,   0, 0b000,   0, 0b0001011)
#define maskirq(_rd, _rs)  r_type_insn(0b0000011, 0, _rs, 0b110, _rd, 0b0001011)

	.option norvc
	.section .text
	.globl _start
_start:
	j	_test_main
	nop
	nop
	nop

	.org 0x10
irq_vec:
	/* as prog/t_illegal.S's: the delivered mask to fault_log, and a count */
	setq(2, 1)
	setq(3, 2)
	la	x1, fault_log
	getq(2, 1)
	sw	x2, 0(x1)
	lw	x2, 4(x1)
	addi	x2, x2, 1
	sw	x2, 4(x1)
	getq(1, 2)
	getq(2, 3)
	retirq()

	.org 0x100
_test_main:
	la	a0, fault_log
	sw	x0, 0(a0)
	sw	x0, 4(a0)
	li	a0, 0
	maskirq(0, 10)

	.option rvc

	/* ---- the register forms ---- */

	c.li	a0, 5
	CHECK_EQ 1000, a0, 5
	c.li	a1, -32
	CHECK_EQ 1001, a1, -32
	c.lui	a2, 1
	CHECK_EQ 1002, a2, 0x1000
	c.lui	a3, 0xfffff
	CHECK_EQ 1003, a3, 0xfffff000
	c.addi	a0, 3
	CHECK_EQ 1004, a0, 8
	c.addi	a0, -9
	CHECK_EQ 1005, a0, -1
	c.mv	a4, a2
	CHECK_EQ 1006, a4, 0x1000
	c.add	a4, a0
	CHECK_EQ 1007, a4, 0xfff
	c.slli	a4, 4
	CHECK_EQ 1008, a4, 0xfff0
	li	a5, 0x80000000
	c.srai	a5, 4
	CHECK_EQ 1009, a5, 0xf8000000
	li	a5, 0x80000000
	c.srli	a5, 31
	CHECK_EQ 1010, a5, 1
	li	a3, 0xff
	c.andi	a3, -16
	CHECK_EQ 1011, a3, 0xf0
	li	s0, 12
	li	s1, 5
	c.sub	s0, s1
	CHECK_EQ 1012, s0, 7
	li	s0, 12
	c.xor	s0, s1
	CHECK_EQ 1013, s0, 9
	li	s0, 12
	c.or	s0, s1
	CHECK_EQ 1014, s0, 13
	li	s0, 12
	c.and	s0, s1
	CHECK_EQ 1015, s0, 4
	c.nop

	/* ---- the stack pointer's forms, and the loads and stores ---- */

	mv	s1, sp
	la	sp, scratch
	c.addi16sp sp, 32
	mv	a0, sp
	la	a1, scratch + 32
	CHECK_REG 1020, a0, a1
	c.addi16sp sp, -32
	c.addi4spn a0, sp, 8
	la	a1, scratch + 8
	CHECK_REG 1021, a0, a1
	li	a1, 0x12345678
	c.swsp	a1, 4(sp)
	c.lwsp	a2, 4(sp)
	CHECK_EQ 1022, a2, 0x12345678
	la	a0, scratch
	li	a1, 0x5a5a
	c.sw	a1, 8(a0)
	c.lw	a3, 8(a0)
	CHECK_EQ 1023, a3, 0x5a5a
	.option push
	.option norvc
	lw	a4, 8(a0)				/* the 32-bit load sees the same word */
	.option pop
	CHECK_EQ 1024, a4, 0x5a5a
	mv	sp, s1

	/* ---- jumps and branches ---- */

	c.j	1f
	TEST_FAIL 1030
1:
	li	s0, 0
	c.beqz	s0, 1f
	TEST_FAIL 1031
1:
	li	s0, 1
	c.beqz	s0, 1f
	c.j	2f
1:
	TEST_FAIL 1032
2:
	c.bnez	s0, 1f
	TEST_FAIL 1033
1:
	li	s0, 3
1:
	c.addi	s0, -1
	c.bnez	s0, 1b				/* backward, twice taken */
	CHECK_Z 1034, s0

	c.jal	1f
2:
	TEST_FAIL 1036
1:
	la	a0, 2b					/* the link is the c.jal's address + 2 */
	CHECK_REG 1035, ra, a0

	la	a1, 1f
	c.jalr	a1
2:
	TEST_FAIL 1037
1:
	la	a0, 2b
	CHECK_REG 1038, ra, a0

	la	a1, 1f
	c.jr	a1
	TEST_FAIL 1039
1:

	/* ---- 32-bit instructions that straddle two words ---- */

	la	a1, scratch
	li	a2, 0x0badf00d
	sw	a2, 12(a1)

	.balign 4
	c.nop
	.option push
	.option norvc
	lui	a0, 0x12345			/* at 4n + 2: both halves fetched */
	addi	a0, a0, 0x678		/* and again */
	lw	a3, 12(a1)
	beq	zero, zero, 1f			/* a taken branch, straddling */
	j	9f
1:
	.option pop
	CHECK_EQ 1040, a0, 0x12345678
	CHECK_EQ 1041, a3, 0x0badf00d

	.balign 4
	c.nop
	.option push
	.option norvc
	jal	ra, 1f				/* straddling: the link is its address + 4 */
2:
	j	9f
1:
	.option pop
	la	a0, 2b
	CHECK_REG 1042, ra, a0

	/* a jump and a branch to an address 4n + 2, which must not fault */
	la	a0, fault_log
	sw	x0, 4(a0)
	la	a1, 1f
	jr	a1
	TEST_FAIL 1043
	.balign 4
	c.nop
1:
	beq	zero, zero, 2f
	TEST_FAIL 1044
	.balign 4
	c.nop
2:
	la	a0, fault_log
	lw	a1, 4(a0)
	CHECK_Z 1045, a1

	/* ---- the illegal parcels: IRQ 1 each, skipped by 2 ---- */

	la	a0, fault_log
	sw	x0, 4(a0)
	sw	x0, 0(a0)
	.hword	0x0000				/* all zeroes */
	la	a0, fault_log
	lw	a1, 4(a0)
	CHECK_EQ 1050, a1, 1
	lw	a1, 0(a0)
	CHECK_EQ 1051, a1, 0x00000002
	.hword	0x6281				/* c.lui t0, 0: reserved */
	.hword	0x2000				/* c.fld: no floating point here */
	.hword	0x9002				/* c.ebreak */
	la	a0, fault_log
	lw	a1, 4(a0)
	CHECK_EQ 1052, a1, 4

	/* an illegal 32-bit instruction at 4n + 2 is skipped by 4 */
	sw	x0, 4(a0)
	.balign 4
	c.nop
	.hword	0xffff, 0xffff
	la	a0, fault_log
	lw	a1, 4(a0)
	CHECK_EQ 1053, a1, 1

	/* ---- an interrupt between a compressed store and a straddling
	 * instruction: q0 is 4n + 2, and retirq goes back there ---- */

	sw	x0, 4(a0)
	sw	x0, 0(a0)
	li	s0, IRQ_PULSE
	li	s1, 0x8				/* IRQ 3 */
	li	a2, 0
	.balign 4
	c.sw	s1, 0(s0)			/* at 4n: the next is at 4n + 2 */
	.option push
	.option norvc
	addi	a2, zero, 77		/* straddling; the interrupt comes before it */
	.option pop
	CHECK_EQ 1060, a2, 77
	la	a0, fault_log
	lw	a1, 4(a0)
	CHECK_EQ 1061, a1, 1
	lw	a1, 0(a0)
	CHECK_EQ 1062, a1, 0x00000008

	/* ---- code that changes itself: a store over the next parcel, in
	 * the word just fetched (with ENABLE_FETCH_BUFFER, the store must
	 * empty the buffer, or the old parcel runs) ---- */

	li	a0, 0
	la	s0, 1f
	lw	s1, 0(s0)
	li	t2, 0xffff
	and	s1, s1, t2
	li	t2, 0x451d0000		/* c.li a0, 7 in the upper half */
	or	s1, s1, t2
	.balign 4
1:
	c.sw	s1, 0(s0)			/* at 4n: writes its own word */
	c.li	a0, 1				/* at 4n + 2: becomes c.li a0, 7 */
	CHECK_EQ 1070, a0, 7

	li	a0, 0xffffffff
	.option push
	.option norvc
	.balign 4
	maskirq(0, 10)
	.option pop
	TEST_PASS
9:
	TEST_FAIL 1099

/* ------------------------------------------------------------ */

	.data
	.balign 16
fault_log:
	.word 0			/* 0: last delivered bitmask */
	.word 0			/* 4: fault count */
	.word 0, 0
scratch:
	.fill 16, 4, 0
