/*
 * mach65 -- the controllers from USB.
 *
 * usb.c finds keyboards and game pads on the two ports and behind
 * hubs; the controller polls them by itself. Here their state becomes
 * the machine's two controllers, the reset button and the menu key,
 * written to the I/O processor's register for them (sh_iop.v, 28h):
 *
 *   a keyboard (two at most; both are controller 1):
 *       arrows          the directions
 *       X, Z            A, B
 *       Enter           Start
 *       Tab or Shift    Select
 *       F12             the reset button
 *       Esc             the menu
 *   a game pad: the first found is controller 1, the second 2;
 *       which of its inputs press which button is its mapping: the
 *       one kept on the card for its kind (settings.c), or else
 *       hidpad.c's default
 *
 * The keys are those shell/rtl/sh_pad.v gives the small HID host,
 * which the test bitstreams still use.
 *
 * Sources: USB-HID (the usage tables' keyboard page: the keys'
 * numbers; the boot keyboard's report: modifiers, six keys);
 * Zeitlos's docs/usb_host.md (the compat block: modifiers in INFO,
 * four keys in KEYS).
 */
#include "pads.h"
#include "usb.h"
#include "hw.h"
#include "settings.h"

static uint32_t last = 0xffffffffu;
/* each pad's mapping, chosen when it is first seen (or after pads_remap) */
static struct { int have; uint16_t vid, pid; const hidpad_t *lay; padmap_t map; int kept; } pm[USB_PADS];

void pads_init(void)
{
	usb_init();
	last = 0xffffffffu;
	pads_remap();
}

void pads_remap(void)
{
	for (int n = 0; n < USB_PADS; n++)
		pm[n].have = 0;
}

/* the pad's mapping, chosen again if it is another pad than last time */
static const padmap_t *map_of(int n)
{
	uint16_t vid, pid;
	const hidpad_t *lay;
	if (!usb_pad_info(n, &vid, &pid, &lay)) {
		pm[n].have = 0;
		return 0;
	}
	if (!pm[n].have || pm[n].vid != vid || pm[n].pid != pid || pm[n].lay != lay) {
		pm[n].have = 1;
		pm[n].vid = vid; pm[n].pid = pid; pm[n].lay = lay;
		pm[n].kept = settings_find(vid, pid, &pm[n].map);
		if (!pm[n].kept)
			hidpad_default_map(lay, &pm[n].map);
	}
	return &pm[n].map;
}

int pads_pad(int n, uint16_t *vid, uint16_t *pid, padmap_t *map, int *kept, const hidpad_t **lay)
{
	const padmap_t *m = map_of(n);
	if (!m)
		return 0;
	*vid = pm[n].vid; *pid = pm[n].pid; *map = *m; *kept = pm[n].kept; *lay = pm[n].lay;
	return 1;
}

int pads_inputs(int n, uint32_t *in)
{
	return usb_pad_inputs(n, in);
}

void pads_step(void)
{
	uint32_t out = 0;
	usb_step();
	for (int blk = 0; blk < 2; blk++) {
		uint32_t info, keys;
		if (usb_keyboard_block(blk) < 0)
			continue;
		info = usbh_rd(blk ? 0x020 : 0x000);
		keys = usbh_rd(blk ? 0x024 : 0x004);
		if (info & 0x22)			/* either Shift */
			out |= PAD_SELECT;
		for (int k = 0; k < 4; k++) {
			switch ((keys >> (8 * k)) & 0xff) {
			case 0x1b: out |= PAD_A; break;		/* X */
			case 0x1d: out |= PAD_B; break;		/* Z */
			case 0x2b: out |= PAD_SELECT; break;	/* Tab */
			case 0x28: out |= PAD_START; break;	/* Enter */
			case 0x52: out |= PAD_UP; break;
			case 0x51: out |= PAD_DOWN; break;
			case 0x50: out |= PAD_LEFT; break;
			case 0x4f: out |= PAD_RIGHT; break;
			case 0x45: out |= PADS_RESET; break;	/* F12 */
			case 0x29: out |= PADS_MENU; break;	/* Esc */
			default: break;
			}
		}
	}
	for (int n = 0; n < USB_PADS; n++) {
		uint32_t in;
		const padmap_t *m = map_of(n);
		if (m && usb_pad_inputs(n, &in))
			out |= (uint32_t)hidpad_apply(m, in) << (8 * n);
	}
	if (out != last) {
		io_wr(IO_PADOUT, out);
		last = out;
	}
}
