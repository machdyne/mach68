/* mach68 -- the 8520 CIA as the Amiga has two of them: two ports, two 16-bit
 * timers counted at the E clock (or B at A's underflows), the 24-bit event
 * counter ("TOD": vertical syncs on CIA A, horizontal syncs on CIA B) with its
 * alarm, the serial port (the keyboard's, on CIA A) and the interrupt control
 * register.
 *
 * A timer counts N, N-1, ... 0 and then underflows: it reloads its latch and
 * says so in the ICR; one-shot timers stop there. Writing the high byte of a
 * stopped timer loads it from the latch; in one-shot mode it also starts it.
 * Timing finer than an E clock (the 8520's start-up delays) is not modelled
 * yet.
 *
 * Sources: the 8520 data sheet (Commodore/MOS); the Amiga Hardware Reference
 * Manual (the CIAs as the Amiga wires them).
 */
#include <string.h>
#include "amiga.h"

enum { ICR_TA = 1, ICR_TB = 2, ICR_ALRM = 4, ICR_SP = 8, ICR_FLG = 16 };

static void update_irq(cia_t *c) { c->irq = (c->icr & c->icr_mask & 0x1f) != 0; }

void cia_reset(cia_t *c)
{
    uint8_t pa = c->pa_in, pb = c->pb_in;
    memset(c, 0, sizeof *c);
    c->pa_in = pa; c->pb_in = pb;
    c->ta = c->tb = c->ta_latch = c->tb_latch = 0xffff;
}

uint8_t cia_read(cia_t *c, int reg)
{
    switch (reg & 15) {
    case 0: return (c->pra & c->ddra) | (c->pa_in & ~c->ddra);
    case 1: return (c->prb & c->ddrb) | (c->pb_in & ~c->ddrb);
    case 2: return c->ddra;
    case 3: return c->ddrb;
    case 4: return c->ta & 0xff;
    case 5: return c->ta >> 8;
    case 6: return c->tb & 0xff;
    case 7: return c->tb >> 8;
    case 8: { uint32_t v = c->tod_latched ? c->tod_latch : c->tod; c->tod_latched = 0; return v & 0xff; }
    case 9: return ((c->tod_latched ? c->tod_latch : c->tod) >> 8) & 0xff;
    case 10: if (!c->tod_latched) { c->tod_latch = c->tod; c->tod_latched = 1; } return (c->tod_latch >> 16) & 0xff;
    case 11: return 0xff;
    case 12: return c->sdr;
    case 13: { uint8_t v = (c->icr & 0x1f) | (c->irq ? 0x80 : 0); c->icr = 0; update_irq(c); return v; }
    case 14: return c->cra & ~0x10;
    default: return c->crb & ~0x10;
    }
}

void cia_write(cia_t *c, int reg, uint8_t v)
{
    switch (reg & 15) {
    case 0: c->pra = v; break;
    case 1: c->prb = v; break;
    case 2: c->ddra = v; break;
    case 3: c->ddrb = v; break;
    case 4: c->ta_latch = (c->ta_latch & 0xff00) | v; break;
    case 5:
        c->ta_latch = (c->ta_latch & 0x00ff) | v << 8;
        if (!(c->cra & 1)) c->ta = c->ta_latch;
        if (c->cra & 8) { c->ta = c->ta_latch; c->cra |= 1; }       /* one-shot: start */
        break;
    case 6: c->tb_latch = (c->tb_latch & 0xff00) | v; break;
    case 7:
        c->tb_latch = (c->tb_latch & 0x00ff) | v << 8;
        if (!(c->crb & 1)) c->tb = c->tb_latch;
        if (c->crb & 8) { c->tb = c->tb_latch; c->crb |= 1; }
        break;
    case 8: case 9: case 10: {
        int sh = (reg - 8) * 8;
        uint32_t *t = (c->crb & 0x80) ? &c->tod_alarm : &c->tod;
        *t = (*t & ~(0xffu << sh)) | (uint32_t)v << sh;
        if (!(c->crb & 0x80)) c->tod_stopped = reg != 8;           /* the MSB stops it, the LSB starts it */
        break;
    }
    case 11: break;
    case 12:
        c->sdr = v;
        if (c->cra & 0x40) { c->icr |= ICR_SP; update_irq(c); }    /* sent (at once, for now) */
        break;
    case 13:
        if (v & 0x80) c->icr_mask |= v & 0x1f; else c->icr_mask &= ~v;
        update_irq(c);
        break;
    case 14:
        if (v & 0x10) c->ta = c->ta_latch;
        c->cra = v & ~0x10;
        break;
    default:
        if (v & 0x10) c->tb = c->tb_latch;
        c->crb = v & ~0x10;
        break;
    }
}

static int timer_b_count(cia_t *c, int ta_under)
{
    int in = (c->crb >> 5) & 3;
    return in == 0 ? 1 : in == 2 ? ta_under : 0;       /* CNT is not driven on the Amiga's CIAs (yet) */
}

void cia_eclock(cia_t *c)
{
    int ta_under = 0;
    if ((c->cra & 1) && !(c->cra & 0x20)) {
        if (c->ta == 0) {
            ta_under = 1;
            c->ta = c->ta_latch;
            c->icr |= ICR_TA;
            if (c->cra & 8) c->cra &= ~1;
        } else c->ta--;
    }
    if ((c->crb & 1) && timer_b_count(c, ta_under)) {
        if (c->tb == 0) {
            c->tb = c->tb_latch;
            c->icr |= ICR_TB;
            if (c->crb & 8) c->crb &= ~1;
        } else c->tb--;
    }
    update_irq(c);
}

void cia_tod(cia_t *c)
{
    if (c->tod_stopped) return;
    c->tod = (c->tod + 1) & 0xffffff;
    if (c->tod == c->tod_alarm) { c->icr |= ICR_ALRM; update_irq(c); }
}

void cia_flag(cia_t *c) { c->icr |= ICR_FLG; update_irq(c); }

void cia_serial_in(cia_t *c, uint8_t byte)
{
    c->sdr = byte;
    c->icr |= ICR_SP;
    update_irq(c);
}
