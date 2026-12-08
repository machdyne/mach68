/* mach65: machboot's sd.c and usb.c talk to its console; the I/O processor has none,
 * and what they would say goes nowhere. */
#ifndef M65_CONSOLE_H
#define M65_CONSOLE_H
static inline void con_printf(const char *f, ...) { (void)f; }
#define con_puts(s) ((void)0)
#endif
