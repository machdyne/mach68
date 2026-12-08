/*
 * mach68 -- the arithmetic a compiler calls for on RV32I, which has no
 * multiply or divide: the ST's I/O processor is built without them
 * (shell/rtl/sh_iop68.v: room on the 25F), and there is no libgcc here.
 * Shift-and-add and shift-and-subtract; nothing here is in a hurry.
 * Sources: none.
 */
#include <stdint.h>

uint32_t __mulsi3(uint32_t a, uint32_t b);
uint64_t __muldi3(uint64_t a, uint64_t b);
uint32_t __udivsi3(uint32_t n, uint32_t d);
uint32_t __umodsi3(uint32_t n, uint32_t d);
int32_t __divsi3(int32_t n, int32_t d);
int32_t __modsi3(int32_t n, int32_t d);
uint64_t __udivdi3(uint64_t n, uint64_t d);
uint64_t __umoddi3(uint64_t n, uint64_t d);

uint32_t __mulsi3(uint32_t a, uint32_t b)
{
	uint32_t r = 0;
	while (b) { if (b & 1) r += a; a <<= 1; b >>= 1; }
	return r;
}
uint64_t __muldi3(uint64_t a, uint64_t b)
{
	uint64_t r = 0;
	while (b) { if (b & 1) r += a; a <<= 1; b >>= 1; }
	return r;
}
static uint32_t udivmod(uint32_t n, uint32_t d, uint32_t *rem)
{
	uint32_t q = 0, r = 0;
	if (!d) { *rem = n; return ~0u; }
	for (int i = 31; i >= 0; i--) {
		r = r << 1 | ((n >> i) & 1);
		if (r >= d) { r -= d; q |= 1u << i; }
	}
	*rem = r;
	return q;
}
uint32_t __udivsi3(uint32_t n, uint32_t d) { uint32_t r; return udivmod(n, d, &r); }
uint32_t __umodsi3(uint32_t n, uint32_t d) { uint32_t r; udivmod(n, d, &r); return r; }
int32_t __divsi3(int32_t n, int32_t d)
{
	uint32_t r, q = udivmod(n < 0 ? -(uint32_t)n : (uint32_t)n, d < 0 ? -(uint32_t)d : (uint32_t)d, &r);
	return (n < 0) != (d < 0) ? -(int32_t)q : (int32_t)q;
}
int32_t __modsi3(int32_t n, int32_t d)
{
	uint32_t r;
	udivmod(n < 0 ? -(uint32_t)n : (uint32_t)n, d < 0 ? -(uint32_t)d : (uint32_t)d, &r);
	return n < 0 ? -(int32_t)r : (int32_t)r;
}
static uint64_t udivmod64(uint64_t n, uint64_t d, uint64_t *rem)
{
	uint64_t q = 0, r = 0;
	if (!d) { *rem = n; return ~0ull; }
	for (int i = 63; i >= 0; i--) {
		r = r << 1 | ((n >> i) & 1);
		if (r >= d) { r -= d; q |= 1ull << i; }
	}
	*rem = r;
	return q;
}
uint64_t __udivdi3(uint64_t n, uint64_t d) { uint64_t r; return udivmod64(n, d, &r); }
uint64_t __umoddi3(uint64_t n, uint64_t d) { uint64_t r; udivmod64(n, d, &r); return r; }
