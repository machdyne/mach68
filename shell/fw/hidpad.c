/*
 * mach65 -- game pads by their HID report descriptors.
 *
 * A pad says in its report descriptor what each bit of its reports
 * is. This reads that far enough to find, in the first report that
 * has buttons: the X and Y axes, a hat switch, a direction pad given
 * as four buttons of its own, and buttons 1 to 16. What a descriptor
 * says of a mouse or a keyboard (a collection of that use) is left
 * alone.
 *
 * Which button is which is nobody's standard. The rule here is the
 * one the small HID host this replaces had built in, for the common
 * pads with four face buttons numbered X, A, B, Y:
 *
 *      A       button 2
 *      B       buttons 1, 3 and 4
 *      Select  button 9        (a pad with fewer than ten buttons:
 *      Start   button 10        its last but one, and its last)
 *
 * and the directions from whichever of direction pad, hat and axes
 * the pad has (an axis: its lowest and its highest quarter).
 *
 * Sources: USB-HID (Device Class Definition for HID 1.11, 6.2.2; the
 * usage tables' Generic Desktop page: 30h X, 31h Y, 39h hat switch,
 * 90h to 93h direction pad up, down, right, left; the Button page).
 */
#include "hidpad.h"
#include "hw.h"

static int32_t sext(uint32_t v, int bytes)
{
	if (bytes == 1) return (int8_t)v;
	if (bytes == 2) return (int16_t)v;
	return (int32_t)v;
}

int hidpad_parse(const uint8_t *d, int len, hidpad_t *p)
{
	/* global items */
	uint16_t page = 0;
	int32_t lmin = 0, lmax = 0;
	uint32_t size = 0, count = 0;
	uint8_t id = 0;
	/* local items */
	uint16_t usage[16];
	int nusage = 0;
	uint16_t umin = 0, umax = 0;
	int have_range = 0;
	/* where the next field of each report starts; only two reports are followed */
	uint8_t rid[2] = { 0, 0 };
	uint16_t roff[2] = { 0, 0 };
	int nrep = 0;
	int found = 0;
	int depth = 0, skip = 0;	/* inside a mouse's or a keyboard's collection: not ours */
	int i = 0;

	for (int k = 0; k < (int)sizeof(*p); k++)
		((uint8_t *)p)[k] = 0;
	for (int k = 0; k < HIDPAD_BUTTONS; k++)
		p->button[k] = 0xffff;
	p->id = 0xff;			/* not chosen yet */

	while (i < len) {
		uint8_t b = d[i++];
		int n, type, tag;
		uint32_t v = 0;
		if (b == 0xfe) {		/* a long item: skipped */
			if (i + 1 >= len) break;
			i += 2 + d[i];
			continue;
		}
		n = b & 3; if (n == 3) n = 4;
		type = (b >> 2) & 3; tag = b >> 4;
		if (i + n > len) break;
		for (int k = 0; k < n; k++)
			v |= (uint32_t)d[i + k] << (8 * k);
		i += n;

		if (type == 1) {		/* global */
			switch (tag) {
			case 0: page = (uint16_t)v; break;
			case 1: lmin = sext(v, n); break;
			case 2: lmax = sext(v, n); break;
			case 7: size = v; break;
			case 8: id = (uint8_t)v; break;
			case 9: count = v; break;
			default: break;
			}
		} else if (type == 2) {		/* local */
			if (tag == 0 && nusage < 16) usage[nusage++] = (uint16_t)v;
			else if (tag == 1) { umin = (uint16_t)v; have_range = 1; }
			else if (tag == 2) { umax = (uint16_t)v; have_range = 1; }
		} else if (type == 0) {		/* main */
			if (tag == 10) {	/* collection */
				if (depth == 0)
					skip = page == 1 && nusage && (usage[0] == 1 || usage[0] == 2 || usage[0] == 6 || usage[0] == 7);
				depth++;
			} else if (tag == 12) {	/* end collection */
				if (depth) depth--;
			}
			if (tag == 8) {		/* input */
				int r;
				for (r = 0; r < nrep; r++)
					if (rid[r] == id) break;
				if (r == nrep) {
					if (nrep == 2) r = -1;
					else { rid[nrep] = id; roff[nrep] = 0; nrep++; }
				}
				if (r >= 0 && size <= 32 && count <= 1024) {
					for (uint32_t c = 0; c < count; c++) {
						uint16_t off = (uint16_t)(roff[r] + c * size);
						uint16_t u = 0;
						hidfield_t f;
						if ((int)c < nusage) u = usage[c];
						else if (nusage) u = usage[nusage - 1];
						else if (have_range) u = (umin + c <= umax) ? (uint16_t)(umin + c) : umax;
						if ((v & 1) || !u || skip)	/* constant: padding */
							continue;
						if (p->id != 0xff && p->id != id)
							continue;
						f.off = off; f.size = (uint8_t)size; f.min = lmin; f.max = lmax;
						if (page == 9 && u >= 1 && u <= HIDPAD_BUTTONS && size == 1) {
							p->button[u - 1] = off;
							if (u > p->nbuttons) p->nbuttons = (uint8_t)u;
							p->id = id; found = 1;
						} else if (page == 1 && u == 0x30 && !p->x.size) { p->x = f; p->id = id; found = 1; }
						else if (page == 1 && u == 0x31 && !p->y.size) { p->y = f; p->id = id; found = 1; }
						else if (page == 1 && u == 0x39 && !p->hat.size) { p->hat = f; p->id = id; found = 1; }
						else if (page == 1 && u >= 0x90 && u <= 0x93 && size == 1) { p->dpad[u - 0x90] = f; p->id = id; found = 1; }
					}
					roff[r] = (uint16_t)(roff[r] + count * size);
					if (p->id == id) p->bits = roff[r];
				}
			}
			/* a main item ends the local items */
			nusage = 0; have_range = 0; umin = umax = 0;
		}
	}
	if (!found)
		return 0;
	if (p->id == 0xff) p->id = 0;
	return p->nbuttons >= 2 || p->x.size || p->hat.size || p->dpad[0].size;
}

static uint32_t field(const uint8_t *r, int n, uint16_t off, int size)
{
	uint32_t v = 0;
	for (int k = 0; k < size; k++) {
		int bit = off + k;
		if ((bit >> 3) < n && (r[bit >> 3] >> (bit & 7)) & 1)
			v |= 1u << k;
	}
	return v;
}

/* -1, 0, 1: an axis in its lowest quarter, its middle, its highest */
static int axis(const hidfield_t *f, const uint8_t *r, int n)
{
	int32_t v, span;
	uint32_t raw;
	if (!f->size)
		return 0;
	raw = field(r, n, f->off, f->size);
	if (f->min < 0 && f->size < 32 && (raw >> (f->size - 1)))
		raw |= ~0u << f->size;		/* a signed field */
	v = (int32_t)raw;
	span = f->max - f->min;
	if (span <= 0)
		return 0;
	if (v - f->min < (span + 1) / 4) return -1;
	if (f->max - v < (span + 1) / 4) return 1;
	return 0;
}

uint32_t hidpad_inputs(const hidpad_t *p, const uint8_t *r, int n)
{
	uint32_t in = 0;
	int a;
	if (p->id) {
		if (n < 1 || r[0] != p->id)
			return HIDIN_NONE;
		r++; n--;
	}
	for (int k = 0; k < HIDPAD_BUTTONS; k++)
		if (p->button[k] != 0xffff && field(r, n, p->button[k], 1))
			in |= HIDIN_BUTTON(k);
	a = axis(&p->x, r, n);
	if (a < 0) in |= HIDIN_X_LO;
	if (a > 0) in |= HIDIN_X_HI;
	a = axis(&p->y, r, n);
	if (a < 0) in |= HIDIN_Y_LO;
	if (a > 0) in |= HIDIN_Y_HI;
	if (p->hat.size) {
		/* eight directions clockwise from up, counted from the logical minimum; anything else is the middle */
		int32_t h = (int32_t)field(r, n, p->hat.off, p->hat.size) - p->hat.min;
		static const uint8_t dir[8] = { 1, 1 | 8, 8, 8 | 2, 2, 2 | 4, 4, 4 | 1 };	/* up 1 down 2 left 4 right 8 */
		if (h >= 0 && h < 8)
			in |= (uint32_t)dir[h] << 16;
	}
	if (p->dpad[0].size && field(r, n, p->dpad[0].off, 1)) in |= HIDIN_DPAD_UP;
	if (p->dpad[1].size && field(r, n, p->dpad[1].off, 1)) in |= HIDIN_DPAD_DOWN;
	if (p->dpad[2].size && field(r, n, p->dpad[2].off, 1)) in |= HIDIN_DPAD_RIGHT;
	if (p->dpad[3].size && field(r, n, p->dpad[3].off, 1)) in |= HIDIN_DPAD_LEFT;
	return in;
}

void hidpad_default_map(const hidpad_t *p, padmap_t *m)
{
	int sel, sta;
	uint32_t ab = 0;
	for (int i = 0; i < 8; i++)
		m->in[i] = 0;
	if (p->nbuttons >= 10) { sel = 8; sta = 9; }
	else { sel = p->nbuttons - 2; sta = p->nbuttons - 1; }
	if (sel >= 0) m->in[2] = HIDIN_BUTTON(sel);
	if (sta >= 0) m->in[3] = HIDIN_BUTTON(sta);
	/* A and B from the buttons Select and Start are not */
	for (int k = 0; k < 4; k++)
		if (k != sel && k != sta)
			ab |= HIDIN_BUTTON(k);
	m->in[0] = ab & HIDIN_BUTTON(1);
	m->in[1] = ab & (HIDIN_BUTTON(0) | HIDIN_BUTTON(2) | HIDIN_BUTTON(3));
	m->in[4] = HIDIN_HAT_UP | HIDIN_DPAD_UP | HIDIN_Y_LO;
	m->in[5] = HIDIN_HAT_DOWN | HIDIN_DPAD_DOWN | HIDIN_Y_HI;
	m->in[6] = HIDIN_HAT_LEFT | HIDIN_DPAD_LEFT | HIDIN_X_LO;
	m->in[7] = HIDIN_HAT_RIGHT | HIDIN_DPAD_RIGHT | HIDIN_X_HI;
}

uint8_t hidpad_apply(const padmap_t *m, uint32_t in)
{
	uint8_t out = 0;
	for (int i = 0; i < 8; i++)
		if (in & m->in[i])
			out |= (uint8_t)(1u << i);
	/* never both ways at once: a real pad cannot, and games misbehave */
	if ((out & (PAD_UP | PAD_DOWN)) == (PAD_UP | PAD_DOWN)) out &= ~(PAD_UP | PAD_DOWN);
	if ((out & (PAD_LEFT | PAD_RIGHT)) == (PAD_LEFT | PAD_RIGHT)) out &= ~(PAD_LEFT | PAD_RIGHT);
	return out;
}

const char *hidpad_input_name(int bit)
{
	static char b[12];
	static const char *const other[12] = {
		"hat up", "hat down", "hat left", "hat right",
		"pad up", "pad down", "pad left", "pad right",
		"stick left", "stick right", "stick up", "stick down" };
	if (bit < 16) {
		/* (no printf here: the host test builds this file alone) */
		int i = 0;
		const char *w = "button ";
		while (*w) b[i++] = *w++;
		if (bit + 1 >= 10) b[i++] = '1';
		b[i++] = (char)('0' + (bit + 1) % 10);
		b[i] = 0;
		return b;
	}
	return bit < 28 ? other[bit - 16] : "?";
}

uint8_t hidpad_buttons(const hidpad_t *p, const uint8_t *r, int n)
{
	padmap_t m;
	uint32_t in = hidpad_inputs(p, r, n);
	if (in == HIDIN_NONE)
		return 0xff;		/* another report: no news (never a real answer: all eight at once) */
	hidpad_default_map(p, &m);
	return hidpad_apply(&m, in);
}
