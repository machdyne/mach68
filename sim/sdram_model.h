// mach68 -- an SDRAM for the benches (sim/st_vl.cpp), with the data sheet's
// minimum times. Copied from mach65 (sim/sdram_model.h, Machdyne's own) with
// the clock changed to the ST's: 31.2 ns (32.085 MHz) instead of 39.7 ns.
// Sources: the SDRAM parts' data sheets (rtl/st/st_mem.v names them).
#ifndef M68_SDRAM_MODEL_H
#define M68_SDRAM_MODEL_H
#include <cstdio>
#include <cstdint>
#include <vector>

// ---- an SDRAM, as the controller's pins see it (W9825G6KH class: four
// banks of 8192 rows of 512 words). Commands are taken at the part's
// clock edge, half a pixel clock after the gateware sets them; a read's
// word is on the pins from two of the part's clocks after the command
// (CAS latency 2) for one clock: at one rising edge of ours and the
// falling edge after it, and rubbish at every other edge.
// It also keeps the data sheet's minimum times, in clocks of 31.2 ns,
// and counts what breaks them. (In clocks of 31.2 ns the same counts hold:
// tRCD, tRP 18 ns; tRAS 42; tRC, tRFC 60; tWR 15.)
template <class TOP> struct Sdram {
    // the minimum times in our clocks: the ST's 31.2 ns by default; Sdram(2, 2, 3, 4, 4, 11350) for 17.6 ns
    // (the Amiga's controller at twice its 28.375 MHz: rtl/amiga/amiga_mem.v)
    int c_rcd = 1, c_rp = 1, c_ras = 2, c_rc = 3, c_rfc = 3; long c_init = 6417;
    Sdram() {}
    Sdram(int rcd, int rp, int ras, int rc, int rfc, long init) : c_rcd(rcd), c_rp(rp), c_ras(ras), c_rc(rc), c_rfc(rfc), c_init(init) {}
    std::vector<uint16_t> mem = std::vector<uint16_t>(1 << 24, 0x5a5a);
    long t = 0, errors = 0, refs = 0, reads = 0, writes = 0, first_cmd = -1, last_ref = 0, max_ref_gap = 0;
    bool mode_set = false; int init_refs = 0;
    long act_t[4] = { -100, -100, -100, -100 }, pre_t[4] = { -100, -100, -100, -100 }, close_at[4] = { -1, -1, -1, -1 };
    int row[4] = { -1, -1, -1, -1 };
    long ref_t = -100, any_act = -100;
    long due = -1; uint16_t due_data = 0;
    void err(const char *m) { if (errors++ < 10) fprintf(stderr, "sdram, clock %ld: %s\n", t, m); }
    uint16_t dq() { return t == due ? due_data : (uint16_t)(0xdead ^ t); }   // what the pins show at our rising edge t
    bool fall_ok = false; uint16_t fall_data = 0;
    uint16_t dq_fall() { return fall_ok ? fall_data : (uint16_t)(0xbeef ^ t); }     // ... and at the falling edge after it (call after step())
    void step(TOP *top) {     // after our edge t: the command now on the pins
        fall_ok = (t == due); fall_data = due_data;     // (a read in this very clock will set the next `due`)
        for (int b = 0; b < 4; b++) if (close_at[b] >= 0 && t >= close_at[b]) {
            if (close_at[b] - act_t[b] < c_ras) err("row closed before tRAS");
            row[b] = -1; pre_t[b] = close_at[b]; close_at[b] = -1;
        }
        int cmd = top->sd_cs_n ? 7 : (top->sd_ras_n << 2) | (top->sd_cas_n << 1) | top->sd_we_n;
        int ba = top->sd_ba, a = top->sd_a;
        if (cmd != 7) {
            if (first_cmd < 0) { first_cmd = t; if (t < c_init) err("a command within 200 us of power-on"); }
            if (!top->sd_cke) err("command with CKE low");
        }
        switch (cmd) {
        case 3:     // ACT
            if (!mode_set) err("ACT before the mode is set");
            if (row[ba] >= 0) err("ACT on an open bank");
            if (t - pre_t[ba] < c_rp) err("ACT before tRP");
            if (t - act_t[ba] < c_rc) err("ACT before tRC");
            if (t - ref_t < c_rfc) err("ACT before tRFC");
            if (t - any_act < 1) err("ACT before tRRD");
            row[ba] = a; act_t[ba] = t; any_act = t; break;
        case 5: case 4: {   // READ, WRITE
            if (row[ba] < 0) { err("READ or WRITE on a closed bank"); break; }
            if (t - act_t[ba] < c_rcd) err("READ or WRITE before tRCD");
            uint32_t w = ((uint32_t)ba << 22) | ((uint32_t)row[ba] << 9) | (a & 0x1ff);
            if (cmd == 5) {
                if (top->sd_dm) err("READ with a byte masked");
                due = t + 3; due_data = mem[w]; reads++;
                if (a & 0x400) close_at[ba] = t + 1;
            } else {
                if (!top->sd_dq_oe) err("WRITE without data");
                uint16_t d = top->sd_dq_o, m = mem[w];
                if (!(top->sd_dm & 1)) m = (m & 0xff00) | (d & 0xff);
                if (!(top->sd_dm & 2)) m = (m & 0x00ff) | (d & 0xff00);
                mem[w] = m; writes++;
                if (a & 0x400) close_at[ba] = t + 3;        // tWR is two clocks
            }
            if (!(a & 0x400)) err("an access that leaves its row open");
            break; }
        case 2:     // PRE
            for (int b = 0; b < 4; b++) if ((a & 0x400) || b == ba) { if (row[b] >= 0 && t - act_t[b] < c_ras) err("PRE before tRAS"); row[b] = -1; pre_t[b] = t; close_at[b] = -1; }
            break;
        case 1:     // REF
            for (int b = 0; b < 4; b++) { if (row[b] >= 0) err("REF with a bank open"); if (t - pre_t[b] < c_rp) err("REF before tRP"); }
            if (t - ref_t < c_rfc) err("REF before tRFC");
            if (mode_set) { if (t - last_ref > max_ref_gap) max_ref_gap = t - last_ref; } else init_refs++;
            last_ref = t; ref_t = t; refs++; break;
        case 0:     // MRS
            for (int b = 0; b < 4; b++) if (row[b] >= 0) err("MRS with a bank open");
            if (init_refs < 2) err("mode set before two refreshes");
            if ((a & 0x3ff) != 0x220) err("mode: not CAS latency 2, bursts of one, single writes");
            if (t - ref_t < c_rfc) err("MRS before tRFC");
            mode_set = true; last_ref = t; break;
        case 6: err("burst stop: unexpected"); break;
        default: break;
        }
        if (top->sd_dq_oe && cmd != 4) err("data driven outside a WRITE");
        t++;
    }
};
#endif
