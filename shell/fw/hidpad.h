/*
 * mach65 -- a game pad's report, from its HID report descriptor: where
 * the directions and the buttons are in it.
 * Sources: USB-HID (Device Class Definition for HID 1.11, 6.2.2: the
 * report descriptor's items; the usage tables: Generic Desktop, Button).
 */
#ifndef M65_HIDPAD_H
#define M65_HIDPAD_H
#include <stdint.h>

#define HIDPAD_BUTTONS 16

typedef struct {
	uint16_t off;		/* bit offset in the report (after the report's number, if it has one) */
	uint8_t size;		/* bits; 0: not there */
	int32_t min, max;	/* logical */
} hidfield_t;

typedef struct {
	uint8_t id;		/* the report's number; 0: reports carry none */
	uint8_t nbuttons;	/* the highest button found, at most HIDPAD_BUTTONS */
	uint16_t bits;		/* the report's length in bits, without its number */
	hidfield_t x, y, hat;
	hidfield_t dpad[4];	/* up, down, right, left as buttons of their own */
	uint16_t button[HIDPAD_BUTTONS];	/* bit offset of button n + 1; 0xffff: not there */
} hidpad_t;

/* 1 if the descriptor describes something with directions or buttons */
int hidpad_parse(const uint8_t *d, int len, hidpad_t *p);
/* A pad's inputs, as a set of bits (what the settings map to the
   machine's buttons, shell/fw/settings.c): */
#define HIDIN_BUTTON(k)	(1u << (k))	/* button k + 1, k 0 to 15 */
#define HIDIN_HAT_UP	(1u << 16)	/* the hat; a diagonal is two of these */
#define HIDIN_HAT_DOWN	(1u << 17)
#define HIDIN_HAT_LEFT	(1u << 18)
#define HIDIN_HAT_RIGHT	(1u << 19)
#define HIDIN_DPAD_UP	(1u << 20)	/* a direction pad given as four buttons */
#define HIDIN_DPAD_DOWN	(1u << 21)
#define HIDIN_DPAD_LEFT	(1u << 22)
#define HIDIN_DPAD_RIGHT (1u << 23)
#define HIDIN_X_LO	(1u << 24)	/* the stick: X in its lowest quarter (left) */
#define HIDIN_X_HI	(1u << 25)
#define HIDIN_Y_LO	(1u << 26)	/* up */
#define HIDIN_Y_HI	(1u << 27)
#define HIDIN_NONE	0xffffffffu	/* (hidpad_inputs) a report of another number: no news */

/* the inputs down in a report of n bytes */
uint32_t hidpad_inputs(const hidpad_t *p, const uint8_t *report, int n);
/* A mapping: for each of the machine's eight buttons (bit i of hw.h's
   PAD_ bits), the inputs that press it. */
typedef struct { uint32_t in[8]; } padmap_t;
/* the mapping a pad gets when none is kept for it: the rule the small HID host
   had (A = button 2; B = buttons 1, 3, 4; Select, Start = buttons 9 and
   10, or the last two of fewer than ten; the directions from the hat,
   the direction pad and the stick) */
void hidpad_default_map(const hidpad_t *p, padmap_t *m);
/* the machine's eight buttons from a set of inputs; never both ways at once */
uint8_t hidpad_apply(const padmap_t *m, uint32_t in);
/* an input's name, "button 3", "hat up", "stick left"... (bit 0 to 27) */
const char *hidpad_input_name(int bit);
/* the NES's eight buttons out of a report by the default mapping: 0xff for a report of another number */
uint8_t hidpad_buttons(const hidpad_t *p, const uint8_t *report, int n);

#endif
