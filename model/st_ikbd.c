/* mach68 -- the ST's keyboard ACIA (MC6850) and the intelligent keyboard
 * controller behind it.
 *
 * The real IKBD is an HD6301 running Atari's firmware, which mach68 does not
 * use (it is copyrighted). What is here speaks the IKBD's published command
 * set over the serial line instead: reset and its version byte, the mouse in
 * relative, absolute and keycode modes, joysticks, the time-of-day clock, the
 * status inquiries, and key make and break codes. Bytes travel at the line's
 * 7812.5 baud in both directions, one per 1.28 ms.
 *
 * Programs that load their own code into the 6301 (command 0x20 followed by
 * 0x22) are not served: the bytes are accepted and ignored (docs/st.md).
 *
 * Sources: ACIA-DS (the MC6850: control and status bits, master reset,
 * interrupts); IKBD-PROT (Atari, "Intelligent Keyboard (ikbd) Protocol":
 * every command, its parameters and its answers).
 */
#include <string.h>
#include "st_chips.h"

/* ---------------------------------------------------------------- the ACIA */

static void acia_status(acia_t *a)
{
    int irq = ((a->ctrl & 0x80) && (a->status & 0x21)) || (((a->ctrl >> 5) & 3) == 1 && (a->status & 2));
    if (irq) a->status |= 0x80; else a->status &= ~0x80;
}
int acia_irq(acia_t *a) { return (a->status & 0x80) != 0; }

uint8_t acia_read(acia_t *a, int reg)
{
    if (reg == 0) return a->status;
    uint8_t v = a->rdr;
    a->status &= ~0x21;                     /* RDRF, and the overrun reported with it */
    acia_status(a);
    return v;
}

void acia_write(acia_t *a, int reg, uint8_t v)
{
    if (reg == 0) {
        a->ctrl = v;
        if ((v & 3) == 3) { a->reset = 1; a->status = 0; a->tdr_full = 0; a->tx_busy = 0; }
        else { a->reset = 0; if (!a->tdr_full) a->status |= 2; }
        acia_status(a);
        return;
    }
    a->tdr = v; a->tdr_full = 1;
    a->status &= ~2;
    acia_status(a);
}

/* a byte arrives from the line into RDR */
void acia_rx(acia_t *a, uint8_t v)
{
    if (a->reset) return;
    if (a->status & 1) a->status |= 0x20;   /* overrun: the byte is lost */
    else { a->rdr = v; a->status |= 1; }
    acia_status(a);
}

/* advance the transmitter; returns a byte that has left on the line, or -1 */
int acia_tx_tick(acia_t *a)
{
    if (a->reset) return -1;
    if (a->tx_busy) {
        if (--a->tx_busy == 0) return a->shift;
        return -1;
    }
    if (a->tdr_full) {
        a->tdr_full = 0;
        a->shift = a->tdr;
        a->tx_busy = a->clocks_per_byte;
        a->status |= 2;
        acia_status(a);
    }
    return -1;
}

/* ---------------------------------------------------------------- the IKBD */

static void send(ikbd_t *k, uint8_t v)
{
    if (((k->ot + 1) & 255) == k->oh) return;   /* full: dropped, as the 6301's buffer would */
    k->out[k->ot] = v; k->ot = (k->ot + 1) & 255;
}

static int params(uint8_t c)
{
    switch (c) {
    case 0x07: case 0x17: case 0x80: return 1;
    case 0x0a: case 0x0b: case 0x0c: case 0x21: case 0x22: return 2;
    case 0x20: return 3;
    case 0x09: return 4;
    case 0x0e: return 5;
    case 0x19: case 0x1b: return 6;
    default: return 0;
    }
}

static uint8_t bcd_inc(uint8_t v, int max, int wrap, int *carry)
{
    int n = (v >> 4) * 10 + (v & 15) + 1;
    *carry = 0;
    if (n > max) { n = wrap; *carry = 1; }
    return (n / 10) << 4 | (n % 10);
}

static void clock_second(ikbd_t *k)
{
    int c;
    k->clock[5] = bcd_inc(k->clock[5], 59, 0, &c); if (!c) return;
    k->clock[4] = bcd_inc(k->clock[4], 59, 0, &c); if (!c) return;
    k->clock[3] = bcd_inc(k->clock[3], 23, 0, &c); if (!c) return;
    k->clock[2] = bcd_inc(k->clock[2], 31, 1, &c); if (!c) return;   /* months of 31 days: as simple as the 6301's */
    k->clock[1] = bcd_inc(k->clock[1], 12, 1, &c); if (!c) return;
    k->clock[0] = bcd_inc(k->clock[0], 99, 0, &c);
}

static void defaults(ikbd_t *k)
{
    k->mouse_mode = 0; k->joy_mode = 0; k->paused = 0; k->ybottom = 0;
    k->abs_x = k->abs_y = 0; k->abs_max_x = k->abs_max_y = 0;
}

static void execute(ikbd_t *k)
{
    uint8_t *c = k->cmd;
    switch (c[0]) {
    case 0x80: if (c[1] == 0x01) { defaults(k); k->oh = k->ot = 0; k->reset_wait = (int)(300000ull * k->hz / 8021247); }   /* 37.4 ms; in clocks of k->hz (the shell's firmware ticks at 1 kHz) */ break;
    case 0x08: k->mouse_mode = 0; k->paused = 0; break;
    case 0x09: k->mouse_mode = 1; k->abs_max_x = c[1] << 8 | c[2]; k->abs_max_y = c[3] << 8 | c[4]; k->paused = 0; break;
    case 0x0a: k->mouse_mode = 2; k->paused = 0; break;
    case 0x0d: {
        int b = 0;
        if (k->buttons & 1) b |= 4; else b |= 8;    /* left: down / up since last */
        if (k->buttons & 2) b |= 1; else b |= 2;
        send(k, 0xf7); send(k, b);
        send(k, k->abs_x >> 8); send(k, k->abs_x); send(k, k->abs_y >> 8); send(k, k->abs_y);
        break;
    }
    case 0x0e: k->abs_x = c[2] << 8 | c[3]; k->abs_y = c[4] << 8 | c[5]; break;
    case 0x0f: k->ybottom = 1; break;
    case 0x10: k->ybottom = 0; break;
    case 0x11: k->paused = 0; break;
    case 0x12: k->mouse_mode = -1; break;
    case 0x13: k->paused = 1; break;
    case 0x14: k->joy_mode = 0; k->paused = 0; break;
    case 0x15: k->joy_mode = 1; break;
    case 0x16: send(k, 0xfd); send(k, 0); send(k, 0); break;
    case 0x1a: k->joy_mode = -1; break;
    case 0x1b:
        for (int i = 0; i < 6; i++) {   /* a digit that is not BCD leaves that field unchanged */
            if ((c[1 + i] >> 4) < 10 && (c[1 + i] & 15) < 10) k->clock[i] = c[1 + i];
        }
        break;
    case 0x1c: send(k, 0xfc); for (int i = 0; i < 6; i++) send(k, k->clock[i]); break;
    case 0x21: send(k, 0xf6); send(k, 0x20); for (int i = 0; i < 6; i++) send(k, 0); break;
    default:
        if (c[0] >= 0x87 && c[0] <= 0x9a) {   /* status inquiries: the setting, in the set command's form */
            send(k, 0xf6);
            switch (c[0]) {
            case 0x88: case 0x89: case 0x8a:
                send(k, k->mouse_mode == 1 ? 0x09 : k->mouse_mode == 2 ? 0x0a : 0x08);
                for (int i = 0; i < 6; i++) send(k, 0); break;
            default: for (int i = 0; i < 7; i++) send(k, 0); break;
            }
        }
        break;
    }
}

static void ikbd_byte(ikbd_t *k, uint8_t v)
{
    if (k->ncmd == 0) {
        if (v == 0x20) { k->cmd[0] = v; k->ncmd = 1; k->need = 3; return; }
        k->cmd[0] = v; k->ncmd = 1; k->need = params(v);
    } else if (k->ncmd < 64) {
        k->cmd[k->ncmd++] = v;
        if (k->cmd[0] == 0x20 && k->ncmd == 4) { k->need = 3 + k->cmd[3]; }
    }
    if (k->ncmd - 1 >= k->need) { execute(k); k->ncmd = 0; }
}

void ikbd_reset_all(ikbd_t *k, uint32_t cpu_hz)
{
    memset(k, 0, sizeof *k);
    k->hz = cpu_hz;
    k->acia.clocks_per_byte = (int)((uint64_t)cpu_hz * 100 / 78125);   /* 10 bits at 7812.5 baud: 1.28 ms */
    k->clocks_per_byte = k->acia.clocks_per_byte;
    k->tx_latch = k->rx_latch = -1;
    k->acia.status = 2;
    defaults(k);
    uint8_t c[6] = { 0x26, 0x12, 0x07, 0x12, 0x00, 0x00 };
    memcpy(k->clock, c, 6);
    k->clock_tick = cpu_hz;
}

/* The keyboard processor's side of the serial line, one CPU clock: `tx` is the
   byte the ACIA finished sending in the clock before (-1: none); the result is
   the byte that reaches the ACIA in the next clock (-1: none). The gateware's
   bench calls this for its ACIA (sim/st_vl.cpp); ikbd_tick for the model's. */
int ikbd_host_tick(ikbd_t *k, int tx)
{
    int rx = -1;
    if (tx >= 0) ikbd_byte(k, tx);
    if (k->reset_wait && --k->reset_wait == 0) send(k, 0xf1);
    if (--k->clock_tick == 0) { k->clock_tick = k->hz; clock_second(k); }
    if (k->rx_wait) {
        if (--k->rx_wait == 0) { rx = k->out[k->oh]; k->oh = (k->oh + 1) & 255; }
    } else if (k->oh != k->ot && !k->paused) {
        k->rx_wait = k->clocks_per_byte;
    }
    return rx;
}

/* the ACIA, and the line: a byte takes a clock each way between the two */
void ikbd_tick(ikbd_t *k)
{
    if (k->rx_latch >= 0) acia_rx(&k->acia, (uint8_t)k->rx_latch);
    int b = acia_tx_tick(&k->acia);
    k->rx_latch = ikbd_host_tick(k, k->tx_latch);
    k->tx_latch = b;
}

uint8_t ikbd_acia_read(ikbd_t *k, int reg) { return acia_read(&k->acia, reg); }
void ikbd_acia_write(ikbd_t *k, int reg, uint8_t v) { acia_write(&k->acia, reg, v); }

void ikbd_key(ikbd_t *k, int scancode, int down) { send(k, (scancode & 0x7f) | (down ? 0 : 0x80)); }

void ikbd_mouse(ikbd_t *k, int dx, int dy, int buttons)
{
    k->buttons = buttons;
    if (k->mouse_mode == 1) {
        k->abs_x += dx; k->abs_y += k->ybottom ? -dy : dy;
        if (k->abs_x < 0) k->abs_x = 0; if (k->abs_x > k->abs_max_x) k->abs_x = k->abs_max_x;
        if (k->abs_y < 0) k->abs_y = 0; if (k->abs_y > k->abs_max_y) k->abs_y = k->abs_max_y;
        return;
    }
    if (k->mouse_mode != 0) return;
    /* relative packets: header F8 + buttons (bit 1 left, bit 0 right), dx, dy; large moves in pieces */
    do {
        int x = dx > 127 ? 127 : dx < -128 ? -128 : dx;
        int y = dy > 127 ? 127 : dy < -128 ? -128 : dy;
        send(k, 0xf8 | ((buttons & 1) ? 2 : 0) | ((buttons & 2) ? 1 : 0));
        send(k, x); send(k, k->ybottom ? -y : y);
        dx -= x; dy -= y;
    } while (dx || dy);
}

void ikbd_set_time(ikbd_t *k, int yy, int mo, int dd, int hh, int mi, int ss)
{
    int v[6] = { yy % 100, mo, dd, hh, mi, ss };
    for (int i = 0; i < 6; i++) k->clock[i] = (v[i] / 10) << 4 | (v[i] % 10);
}
