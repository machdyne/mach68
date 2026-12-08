/* mach68 -- the MC68901 multi-function peripheral of the Atari ST.
 *
 * Registers, the 16 interrupt channels with their priorities, pending,
 * in-service and mask registers, software or automatic end of interrupt,
 * the vector it gives at an acknowledge, the eight general-purpose inputs
 * with their edge register, and the four timers (delay, event count and,
 * treated as delay, pulse width). The serial port is present only far enough
 * that software finds its transmitter empty.
 *
 * Sources: MFP-DS (the MC68901 data sheet: registers, channel priorities,
 * timer prescalers, the vector register's S bit); ST-HW (what the ST connects
 * to its inputs, its 2.4576 MHz timer clock).
 */
#include <string.h>
#include "st_chips.h"

static const int prescale[8] = { 0, 4, 10, 16, 50, 64, 100, 200 };
static const int gpip_ch[8] = { 0, 1, 2, 3, 6, 7, 14, 15 };     /* GPIP n -> channel */
static const int timer_ch[4] = { 13, 8, 5, 4 };                 /* A B C D -> channel */

static uint16_t ier(mfp_t *m) { return m->iera << 8 | m->ierb; }
static uint16_t ipr(mfp_t *m) { return m->ipra << 8 | m->iprb; }
static uint16_t isr(mfp_t *m) { return m->isra << 8 | m->isrb; }
static uint16_t imr(mfp_t *m) { return m->imra << 8 | m->imrb; }

static void pend(mfp_t *m, int ch)
{
    if (!(ier(m) & (1 << ch))) return;
    if (ch >= 8) m->ipra |= 1 << (ch - 8); else m->iprb |= 1 << ch;
}

void mfp_reset(mfp_t *m, uint32_t cpu_hz)
{
    uint8_t pins = m->pins;
    memset(m, 0, sizeof *m);
    m->pins = pins;
    m->cpu_hz = cpu_hz;
    m->tsr = 0x80;                  /* transmitter buffer empty */
    for (int i = 0; i < 4; i++) m->cnt[i] = 256;
}

/* the edge detector's input: the pin, inverted unless AER selects rising edges */
static int edge_sig(mfp_t *m, int pin) { return !(((m->pins >> pin) & 1) ^ ((m->aer >> pin) & 1)); }

void mfp_set_pin(mfp_t *m, int pin, int level)
{
    int before = edge_sig(m, pin);
    if (level) m->pins |= 1 << pin; else m->pins &= ~(1 << pin);
    if (!((m->ddr >> pin) & 1) && !before && edge_sig(m, pin)) pend(m, gpip_ch[pin]);
}

static void timer_count(mfp_t *m, int t)
{
    if (--m->cnt[t] == 0) {
        m->cnt[t] = m->tdr[t] ? m->tdr[t] : 256;
        pend(m, timer_ch[t]);
    }
}

void mfp_timer_event(mfp_t *m, int t)
{
    if (t < 2 && (m->tcr[t] & 15) == 8) timer_count(m, t);
}

static int tmode(mfp_t *m, int t) { return t < 2 ? (m->tcr[t] & 15) : m->tcr[t] & 7; }

void mfp_tick(mfp_t *m)
{
    m->acc += 2457600;
    while (m->acc >= m->cpu_hz) {
        m->acc -= m->cpu_hz;
        for (int t = 0; t < 4; t++) {
            int mo = tmode(m, t);
            if (mo == 0 || mo == 8) continue;
            int div = prescale[t < 2 ? (mo > 8 ? mo - 8 : mo) : mo];
            if (++m->pre[t] >= div) { m->pre[t] = 0; timer_count(m, t); }
        }
    }
}

static int top(uint16_t v) { for (int i = 15; i >= 0; i--) if (v & (1 << i)) return i; return -1; }

int mfp_irq(mfp_t *m)
{
    int p = top(ipr(m) & imr(m));
    if (p < 0) return 0;
    if (m->vr & 8) return p > top(isr(m));
    return 1;
}

int mfp_iack(mfp_t *m)
{
    int p = top(ipr(m) & imr(m));
    if (p < 0 || ((m->vr & 8) && p <= top(isr(m)))) return -1;
    if (p >= 8) m->ipra &= ~(1 << (p - 8)); else m->iprb &= ~(1 << p);
    if (m->vr & 8) { if (p >= 8) m->isra |= 1 << (p - 8); else m->isrb |= 1 << p; }
    return (m->vr & 0xf0) | p;
}

uint8_t mfp_read(mfp_t *m, int reg)
{
    switch (reg) {
    case 0: return (m->pins & ~m->ddr) | (m->gpip & m->ddr);
    case 1: return m->aer;   case 2: return m->ddr;
    case 3: return m->iera;  case 4: return m->ierb;
    case 5: return m->ipra;  case 6: return m->iprb;
    case 7: return m->isra;  case 8: return m->isrb;
    case 9: return m->imra;  case 10: return m->imrb;
    case 11: return m->vr;
    case 12: return m->tcr[0]; case 13: return m->tcr[1];
    case 14: return (m->tcr[2] << 4) | m->tcr[3];
    case 15: case 16: case 17: case 18: return m->cnt[reg - 15] & 0xff;
    case 19: return m->scr; case 20: return m->ucr;
    case 21: return m->rsr; case 22: return m->tsr;
    case 23: return m->udr;
    }
    return 0xff;
}

static void tdr_write(mfp_t *m, int t, uint8_t v)
{
    m->tdr[t] = v;
    if (tmode(m, t) == 0) m->cnt[t] = v ? v : 256;
}

void mfp_write(mfp_t *m, int reg, uint8_t v)
{
    switch (reg) {
    case 0: m->gpip = v; break;
    case 1: {                               /* changing an edge can itself be an edge */
        int before[8]; for (int i = 0; i < 8; i++) before[i] = edge_sig(m, i);
        m->aer = v;
        for (int i = 0; i < 8; i++) if (!((m->ddr >> i) & 1) && !before[i] && edge_sig(m, i)) pend(m, gpip_ch[i]);
        break;
    }
    case 2: m->ddr = v; break;
    case 3: m->iera = v; m->ipra &= v; break;
    case 4: m->ierb = v; m->iprb &= v; break;
    case 5: m->ipra &= v; break;            /* writing 0 clears, 1 leaves */
    case 6: m->iprb &= v; break;
    case 7: m->isra &= v; break;
    case 8: m->isrb &= v; break;
    case 9: m->imra = v; break;
    case 10: m->imrb = v; break;
    case 11: m->vr = v; if (!(v & 8)) m->isra = m->isrb = 0; break;
    case 12: if ((m->tcr[0] & 15) == 0 && (v & 15)) m->pre[0] = 0; m->tcr[0] = v & 0x1f; break;
    case 13: if ((m->tcr[1] & 15) == 0 && (v & 15)) m->pre[1] = 0; m->tcr[1] = v & 0x1f; break;
    case 14: m->tcr[2] = (v >> 4) & 7; m->tcr[3] = v & 7; break;
    case 15: case 16: case 17: case 18: tdr_write(m, reg - 15, v); break;
    case 19: m->scr = v; break; case 20: m->ucr = v; break;
    case 21: m->rsr = v & 1; break;
    case 22: m->tsr = 0x80 | (v & 0x0f); break;
    case 23: m->udr = v; break;
    }
}
