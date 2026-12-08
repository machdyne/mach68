/* mach68 -- the YM2149 sound generator of the Atari ST: its sixteen registers,
 * three tone channels, the noise generator, the envelope, and the mixed
 * output. Port A (register 14) selects the floppy drive and side; the
 * machine model reads it from reg[14].
 *
 * The PSG is clocked at 2 MHz (a quarter of the CPU's clock). Output levels
 * are linear here; the chip's are logarithmic (to follow with the gateware).
 *
 * Sources: PSG-DS (the YM2149 / AY-3-8910 data sheet: registers, periods,
 * envelope shapes); ST-HW (the port A wiring).
 */
#include <string.h>
#include "st_chips.h"

void psg_reset(psg_t *p) { memset(p, 0, sizeof *p); p->noise_lfsr = 1; p->reg[7] = 0xff; }

uint8_t psg_read(psg_t *p) { return p->sel < 16 ? p->reg[p->sel] : 0xff; }
void psg_write_sel(psg_t *p, uint8_t v) { p->sel = v & 15; }

void psg_write_data(psg_t *p, uint8_t v)
{
    static const uint8_t m[16] = { 0xff, 0x0f, 0xff, 0x0f, 0xff, 0x0f, 0x1f, 0xff, 0x1f, 0x1f, 0x1f, 0xff, 0xff, 0x0f, 0xff, 0xff };
    if (p->sel > 15) return;
    p->reg[p->sel] = v & m[p->sel];
    if (p->sel == 13) {                     /* a new envelope shape restarts it */
        p->env_step = 0; p->env_cnt = 0; p->env_hold = 0;
        p->env_att = (v & 4) ? 1 : 0; p->env_alt = 0;
    }
}

static int env_level(psg_t *p) { int s = p->env_step & 15; return (p->env_att ^ p->env_alt) ? s : 15 - s; }

void psg_tick(psg_t *p)
{
    if (++p->div < 32) return;              /* the PSG's 2 MHz divided by 8: tone and noise counters at 250 kHz */
    p->div = 0;
    for (int c = 0; c < 3; c++) {
        int per = p->reg[c * 2] | (p->reg[c * 2 + 1] << 8);
        if (per == 0) per = 1;
        if (++p->tone_cnt[c] >= per) { p->tone_cnt[c] = 0; p->tone_out[c] ^= 1; }
    }
    int np = p->reg[6] ? p->reg[6] : 1;
    if (++p->noise_cnt >= np * 2) {
        p->noise_cnt = 0;
        int bit = (p->noise_lfsr ^ (p->noise_lfsr >> 3)) & 1;
        p->noise_lfsr = (p->noise_lfsr >> 1) | (bit << 16);
        p->noise_out = p->noise_lfsr & 1;
    }
    int ep = p->reg[11] | (p->reg[12] << 8); if (!ep) ep = 1;
    if (!p->env_hold && ++p->env_cnt >= ep * 2) {
        p->env_cnt = 0;
        if (++p->env_step == 16) {
            int shape = p->reg[13];
            if (!(shape & 8)) { p->env_hold = 1; p->env_att = 0; p->env_alt = 0; p->env_step = 15; }
            else if (shape & 1) { p->env_hold = 1; if (shape & 2) p->env_alt ^= 1; p->env_step = 15; }
            else { p->env_step = 0; if (shape & 2) p->env_alt ^= 1; }
        }
    }
    int sum = 0;
    for (int c = 0; c < 3; c++) {
        int tone_off = (p->reg[7] >> c) & 1, noise_off = (p->reg[7] >> (c + 3)) & 1;
        int on = (p->tone_out[c] | tone_off) & (p->noise_out | noise_off);
        int vol = (p->reg[8 + c] & 16) ? env_level(p) : (p->reg[8 + c] & 15);
        sum += on ? vol : 0;
    }
    p->out = sum;
}
