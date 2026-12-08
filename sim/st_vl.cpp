// mach68 -- the whole ST in gateware (rtl/st, rtl/cpu/m68), in lockstep with the model.
//
//   st_vl -r rom.img [-a disk.st] [-b disk.st] [-2] [-m] [-k KB] [-n frames] [-s script] [-o last.ppm] [-q]
//
// Machine A is the ST model (model/st.c); machine B is the gateware ST built by
// Verilator (rtl/st/st_sys.v: rtl/st/st.v with its memory in SDRAM behind
// rtl/st/st_mem.v, and sim/sdram_model.h as the SDRAM chip, which checks the
// part's minimum times). The bench loads the ROM through st_sys's host port
// into the SDRAM before the ST starts. The bench is B's host: it runs
// the keyboard processor at the other end of B's keyboard line (the model's
// IKBD code, ikbd_host_tick), serves B's floppy requests from the disk images,
// and draws B's pixels into a picture. After every step of the CPU (as
// m68_step counts them) the two are compared: D0-D7, A0-A6, USP, SSP, SR, the
// prefetch address, IR, and the machine's clock at the end of the step's last
// bus event; at every frame, the two pictures. The first difference stops the
// run. -q: B alone (no comparison), faster.
// The floppy's sectors go between the image and B's RAM in no time, straight
// into the SDRAM model's array (the model's DMA is as quick; docs/st.md).
//
// Options and script as sim/st_run.c; script actions reach both machines' keyboard
// processors at the same machine clock.
//
// Sources: docs/st.md.
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <vector>
#include <algorithm>
#ifdef ST_DDR3
// the memory in DDR3: rtl/st/st_sysd.v, Zeitlos's controller, and sim/ddr3_phy_model.v as its PHY and DRAM
#include "Vst_sysd.h"
#include "Vst_sysd___024root.h"
typedef Vst_sysd Top;
#define SYSP(x) R->st_sysd__DOT__##x
static int PH = 0;              // the DDR3 clock's phase against the ST's: its edges on the ST's (0) or between (1)
#else
#include "Vst_sys.h"
#include "Vst_sys___024root.h"
#include "sdram_model.h"
typedef Vst_sys Top;
#define SYSP(x) R->st_sys__DOT__##x
#endif
#include "verilated.h"
extern "C" {
#include "../model/st.h"
}

static st_t A;
static Top *B;
#ifndef ST_DDR3
static Sdram<Vst_sys> sdram;
#endif
static uint32_t fb[ST_W * ST_H];
static ikbd_t kb;                      // B's keyboard processor
static fdc_t disks;                    // B's disk images (only the drives are used)
static int kb_tx_prev = -1;
static uint64_t steps;
static uint32_t held0;               // the model's nine-owed count when the engine's run starts
static int bank_kb[2];

#define R (B->rootp)
#define CPU(x) SYSP(top__DOT__cpu__DOT__##x)

static const uint32_t HZ = 8021247;

// B's RAM through its MMU (as model/st.c ram_index)
static long ram_index(uint32_t a)
{
    static const int conf_kb[4] = { 128, 512, 2048, 2048 };
    auto bits = [](int kb_) { return kb_ == 128 ? 8 : kb_ == 512 ? 9 : kb_ == 2048 ? 10 : 0; };
    int mc = SYSP(top__DOT__memconf);
    a &= 0x3fffff;
    uint32_t b0 = conf_kb[(mc >> 2) & 3] * 1024u, b1 = conf_kb[mc & 3] * 1024u;
    int bank, kc; uint32_t off;
    if (a < b0) { bank = 0; off = a; kc = bits(b0 / 1024); }
    else if (a < b0 + b1) { bank = 1; off = a - b0; kc = bits(b1 / 1024); }
    else return -1;
    int kf = bits(bank_kb[bank]);
    if (!kf) return -1;
    uint32_t w = off >> 1, cm = (1u << kc) - 1, mf = (1u << kf) - 1;
    uint32_t col = w & cm, row = (w >> kc) & cm;
    uint32_t pw = ((row & mf) << kf) | (col & mf);
    return (long)bank * 2 * 1024 * 1024 + pw * 2 + (a & 1);
}
#ifdef ST_DDR3
// a byte of the DDR3 (the ST's byte address; RAM at 0, ROM at 8 MB): the model's array is
// {bank, row, column block} of 16-byte blocks, the controller's map (st_ddr3.v)
static long blk_idx(uint32_t b) { return (long)((b >> 7) & 7) << 17 | (long)((b >> 10) & 1023) << 7 | (b & 127); }
static void ddr_wr(uint32_t byte, uint8_t v)
{
    uint32_t b = byte >> 4; int j = byte & 15;
    auto &m = SYSP(dram__DOT__phy__DOT__mem)[blk_idx(b)];
    m[j >> 2] = (m[j >> 2] & ~(0xffu << (8 * (j & 3)))) | (uint32_t)v << (8 * (j & 3));
    // a block the video holds is written there too (the engine does that for the host's port)
    if (SYSP(mem__DOT__vval0) && SYSP(mem__DOT__vtag0) == b) { auto &w = SYSP(mem__DOT__vbuf0); w[j >> 2] = (w[j >> 2] & ~(0xffu << (8 * (j & 3)))) | (uint32_t)v << (8 * (j & 3)); }
    if (SYSP(mem__DOT__vval1) && SYSP(mem__DOT__vtag1) == b) { auto &w = SYSP(mem__DOT__vbuf1); w[j >> 2] = (w[j >> 2] & ~(0xffu << (8 * (j & 3)))) | (uint32_t)v << (8 * (j & 3)); }
}
static uint8_t ddr_rd(uint32_t byte)
{
    auto &m = SYSP(dram__DOT__phy__DOT__mem)[blk_idx(byte >> 4)];
    int j = byte & 15;
    return (uint8_t)(m[j >> 2] >> (8 * (j & 3)));
}
static void ram_wr(uint32_t a, uint8_t v) { long i = ram_index(a); if (i >= 0) ddr_wr((uint32_t)i, v); }
static uint8_t ram_rd(uint32_t a) { long i = ram_index(a); return i < 0 ? 0xff : ddr_rd((uint32_t)i); }
#else
static void ram_wr(uint32_t a, uint8_t v)
{
    long i = ram_index(a); if (i < 0) return;
    uint16_t &w = sdram.mem[i >> 1];
    w = (i & 1) ? ((w & 0xff00) | v) : ((w & 0x00ff) | v << 8);
}
static uint8_t ram_rd(uint32_t a)
{
    long i = ram_index(a); if (i < 0) return 0xff;
    uint16_t w = sdram.mem[i >> 1];
    return (i & 1) ? w & 0xff : w >> 8;
}
#endif

// a floppy request: the 512 bytes (or an address's 6) between the image and RAM
static void disk_request()
{
    drive_t *d = &disks.drv[B->hdrive];
    uint32_t a = B->haddr;
    if (B->hop == 2) {
        uint8_t id[6] = { (uint8_t)B->hid0, (uint8_t)B->hid1, 1, 2, 0, 0 };
        for (int i = 0; i < 6; i++) ram_wr(a + i, id[i]);
        return;
    }
    uint8_t buf[512];
    if (B->hop == 0) {
        if (!d->f || fseek(d->f, B->hoff, SEEK_SET) || fread(buf, 1, 512, d->f) != 512) memset(buf, 0, 512);
        for (int i = 0; i < 512; i++) ram_wr(a + i, buf[i]);
    } else {
        for (int i = 0; i < 512; i++) buf[i] = ram_rd(a + i);
        if (d->f) { fseek(d->f, B->hoff, SEEK_SET); fwrite(buf, 1, 512, d->f); fflush(d->f); }
    }
}

// keyboard and mouse actions for B, at a machine clock
struct inj_t { uint64_t at; int kind, a, b, c; };
static std::vector<inj_t> injq;

// B's display (rtl/st/st_disp.v), at its pins before the DVI encoder: each
// display frame (between two vertical syncs) against B's own picture of the
// frame, and its timing
static uint32_t dfb[ST_W * ST_H];
static struct { int dx, dy, de, hs, vs, nvs, lines, hcnt, hlen, bad, fbad, mixed, was_mixed, hl0; long frames, diff, skipped; int flen[4], hl[4]; } dsp;
// the porches as a monitor sees them: clocks from the end of a horizontal sync to the picture,
// lines from the end of a vertical sync to the picture's first (counted at the horizontal syncs)
static struct { long hsince, vlines; int hbp, vbp, vseen, first; } por;
static uint32_t full[800 * 600];        // the whole shown area, border and all (ST_FULL=file.ppm saves the last)
static int full_w, full_h;
static void display_clk()
{
    int de = B->dv_de, hs = B->dv_hs, vs = B->dv_vs;
    por.hsince++;
    if (hs && !dsp.hs) por.hsince = 0;
    if (!hs && dsp.hs) por.vlines++;
    if (vs && !dsp.vs) { por.vlines = 0; por.vseen = 1; por.first = 1; }
    if (de && !dsp.de) { por.hbp = por.hsince; if (por.first && por.vseen) { por.vbp = por.vlines; por.first = 0; } }
    uint32_t c = B->dv_r << 16 | B->dv_g << 8 | B->dv_b;
    // the shape of the frame, from its lines' length (docs/display.md): the shown width and lines, the
    // picture's place in them
    int ha = dsp.hlen == 896 ? 747 : dsp.hlen == 784 ? 640 : 711;
    int va = dsp.hlen == 896 ? 576 : 480;
    int px0 = (ha - ST_W) / 2, py0 = (va - ST_H) / 2;
    if (de) {
        if (dsp.dx < 800 && dsp.dy < 600) full[dsp.dy * 800 + dsp.dx] = c;
        int x = dsp.dx - px0, y = dsp.dy - py0;
        if (x >= 0 && x < ST_W && y >= 0 && y < ST_H) dfb[y * ST_W + x] = c;
        dsp.dx++;
    }
    else if (!de && dsp.de) { if (dsp.dx != ha) dsp.fbad++; dsp.dx = 0; dsp.dy++; }
    if (!de && c) dsp.fbad++;
    dsp.hcnt++;
    if (!hs && dsp.hs) {
        dsp.hlen = dsp.hcnt; dsp.hcnt = 0;
        if (dsp.lines++ == 1) dsp.hl0 = dsp.hlen; else if (dsp.lines > 1 && dsp.hlen != dsp.hl0) dsp.mixed = 1;
    }
    if (!vs && dsp.vs) {
        if (dsp.dy != (dsp.hlen == 896 ? 576 : 480)) dsp.fbad++;
        // a frame in which the ST changed its kind of frame (its lines' length), and the one
        // after it, are as irregular as the change makes them: not counted against the display
        int skip = dsp.mixed || dsp.was_mixed || dsp.nvs == 0;      // (and the part of a frame from power-on)
        if (skip) dsp.skipped++; else { if (dsp.fbad && getenv("ST_DSPDBG")) printf("display frame %d: %d faults, %d picture lines, %d lines, hlen %d\n", dsp.nvs, dsp.fbad, dsp.dy, dsp.lines, dsp.hlen); dsp.bad += dsp.fbad; }
        dsp.was_mixed = dsp.mixed; dsp.mixed = 0; dsp.fbad = 0;
        if (dsp.nvs++ >= 2 && !skip) {
            dsp.frames++;
            if (memcmp(dfb, fb, sizeof fb)) {
                if (!dsp.diff) { int n = 0; printf("  display frame %d (from power-on) differs:\n", dsp.nvs); for (int i = 0; i < ST_W * ST_H; i++) if (dfb[i] != fb[i] && n++ < 4) printf("  display %d,%d: %06x, the picture %06x\n", i % ST_W, i / ST_W, dfb[i], fb[i]); }
                dsp.diff++;
            }
            dsp.flen[0] = dsp.lines; dsp.hl[0] = dsp.hlen;
        }
        full_w = dsp.hlen == 896 ? 747 : dsp.hlen == 784 ? 640 : 711; full_h = dsp.dy;
        dsp.dy = 0; dsp.lines = 0;
    }
    dsp.de = de; dsp.hs = hs; dsp.vs = vs;
}

// one CLK of B
static void clk1()
{
    int was_tick = B->tick;
#ifdef ST_DDR3
    // four quarters of the ST's clock; the DDR3 side's clock is twice it
    for (int q = 0; q < 4; q++) {
        B->clk = q < 2;
        B->dclk = ((q + PH) & 1) == 0;
        B->eclk = !B->eclk;
        B->eval();
    }
#else
    B->sd_dq_i = sdram.dq();
    B->clk = 1; B->eval();
    sdram.step(B);
    B->sd_dq_i = sdram.dq_fall();
    B->clk = 0; B->eval();
#endif
    // the display's clock: 7 of its cycles in 8 of the ST's (docs/display.md)
    static int vacc;
    if ((vacc += 7) >= 8) {
        vacc -= 8;
        B->vclk = 1; B->eval(); B->vclk = 0; B->eval();
        display_clk();
    }
    if (B->vo_en) {
        int n = B->vo_n;
        for (int k = 0; k < n; k++) {
            uint32_t c = 0;
            for (int bt = 0; bt < 24; bt++) { int p = k * 24 + bt; if ((B->vo_c[p / 32] >> (p % 32)) & 1) c |= 1u << bt; }
            int x = B->vo_x + (B->vo_wide ? 2 * k : k), y = B->vo_y;
            for (int r = 0; r < (B->vo_dbl ? 2 : 1); r++)
                for (int w = 0; w < (B->vo_wide ? 2 : 1); w++)
                    if (y + r < ST_H && x + w < ST_W) fb[(y + r) * ST_W + x + w] = c;
        }
    }
    if (B->hreq) disk_request();
    if (B->chips_reset) { ikbd_reset_all(&kb, HZ); kb_tx_prev = -1; B->kb_rx_v = 0; }
    if (was_tick) {
        for (size_t i = 0; i < injq.size(); )
            if (injq[i].at <= B->t) {
                if (injq[i].kind == 0) ikbd_mouse(&kb, injq[i].a, injq[i].b, injq[i].c); else ikbd_key(&kb, injq[i].a, injq[i].b);
                injq.erase(injq.begin() + i);
            } else i++;
        int tx = B->kb_tx_v ? B->kb_tx_d : -1;
        int rx = ikbd_host_tick(&kb, kb_tx_prev);
        kb_tx_prev = tx;
        B->kb_rx_v = rx >= 0; B->kb_rx_d = rx >= 0 ? rx : 0;
    }
}

static int step_b()
{
    for (long i = 0; i < 400000000; i++) { clk1(); if (B->cpu_boundary) { steps++; return 0; } }
    return -1;
}

static struct { long step; uint32_t pc; uint16_t ir, sr; uint64_t t; } hist[16]; static int nh;

static int compare(long step)
{
    uint32_t ra[19], rb[19]; const char *nm[19] = { "d0","d1","d2","d3","d4","d5","d6","d7","a0","a1","a2","a3","a4","a5","a6","usp","ssp","sr","pc" };
    for (int i = 0; i < 8; i++) ra[i] = A.cpu.d[i];
    for (int i = 0; i < 7; i++) ra[8 + i] = A.cpu.a[i];
    if (A.cpu.sr & 0x2000) { ra[15] = A.cpu.usp; ra[16] = A.cpu.a[7]; } else { ra[15] = A.cpu.a[7]; ra[16] = A.cpu.ssp; }
    ra[17] = A.cpu.sr; ra[18] = A.cpu.au;
    for (int i = 0; i < 15; i++) rb[i] = CPU(RF)[i];
    uint16_t sr = CPU(SR);
    if (sr & 0x2000) { rb[15] = CPU(OSP); rb[16] = CPU(SP); } else { rb[15] = CPU(SP); rb[16] = CPU(OSP); }
    rb[17] = sr; rb[18] = CPU(AU);
    int bad = A.cpu.ir != CPU(IR) || A.t != B->t_evend;
    for (int i = 0; i < 19; i++) if (ra[i] != rb[i]) bad = 1;
    if (!bad) return 0;
    printf("step %ld: the two differ (frame %llu, clock %llu)\n", step, (unsigned long long)A.frames, (unsigned long long)A.t);
    printf("  %-4s %8s %8s\n", "", "model", "gateware");
    for (int i = 0; i < 19; i++) printf("  %-4s %08x %08x%s\n", nm[i], ra[i], rb[i], ra[i] != rb[i] ? "  <" : "");
    printf("  ir   %8x %8x%s\n", A.cpu.ir, (unsigned)CPU(IR), A.cpu.ir != CPU(IR) ? "  <" : "");
    printf("  t    %8llu %8llu%s\n", (unsigned long long)A.t, (unsigned long long)B->t_evend, A.t != B->t_evend ? "  <" : "");
    printf("  the steps before (model): step, pc of the next instruction, its opcode, sr, clock\n");
    for (int i = nh - 16 < 0 ? 0 : nh - 16; i < nh; i++) { auto &h = hist[i & 15]; printf("    %8ld %06x %04x %04x %llu\n", h.step, h.pc, h.ir, h.sr, (unsigned long long)h.t); }
    return 1;
}

static int save_ppm(const char *path, const uint32_t *p)
{
    FILE *f = fopen(path, "wb");
    if (!f) { perror(path); return -1; }
    fprintf(f, "P6\n%d %d\n255\n", ST_W, ST_H);
    for (int i = 0; i < ST_W * ST_H; i++) { uint32_t c = p[i]; fputc(c >> 16, f); fputc(c >> 8, f); fputc(c, f); }
    fclose(f);
    return 0;
}

struct act_t { long frame; char what[16]; char arg[256]; int a, b, c; };

int main(int argc, char **argv)
{
    st_config_t cfg; memset(&cfg, 0, sizeof cfg);
    cfg.ram_kb = 1024; cfg.drives = 1;
    long frames = 100; const char *out = 0, *script = 0; int quick = 0;
    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "-r") && i + 1 < argc) cfg.rom = argv[++i];
        else if (!strcmp(argv[i], "-a") && i + 1 < argc) cfg.floppy[0] = argv[++i];
        else if (!strcmp(argv[i], "-b") && i + 1 < argc) { cfg.floppy[1] = argv[++i]; cfg.drives = 2; }
        else if (!strcmp(argv[i], "-2")) cfg.drives = 2;
        else if (!strcmp(argv[i], "-m")) cfg.mono = 1;
        else if (!strcmp(argv[i], "-k") && i + 1 < argc) cfg.ram_kb = atoi(argv[++i]);
        else if (!strcmp(argv[i], "-n") && i + 1 < argc) frames = atol(argv[++i]);
        else if (!strcmp(argv[i], "-o") && i + 1 < argc) out = argv[++i];
        else if (!strcmp(argv[i], "-s") && i + 1 < argc) script = argv[++i];
        else if (!strcmp(argv[i], "-q")) quick = 1;
        else if (argv[i][0] == '+') continue;
        else { fprintf(stderr, "usage: see the comment at the top of sim/st_vl.cpp\n"); return 2; }
    }
    if (!cfg.rom) { fprintf(stderr, "st_vl: no ROM (-r)\n"); return 2; }
    static act_t acts[1024]; int nacts = 0;
    if (script) {
        FILE *f = fopen(script, "r"); char line[512];
        if (!f) { perror(script); return 2; }
        while (fgets(line, sizeof line, f) && nacts < 1024) {
            act_t *a = &acts[nacts];
            if (line[0] == '#' || line[0] == '\n') continue;
            a->arg[0] = 0; a->a = a->b = a->c = 0;
            if (sscanf(line, "%ld %15s", &a->frame, a->what) < 2) continue;
            char *rest = strstr(line, a->what) + strlen(a->what);
            if (!strcmp(a->what, "shot")) sscanf(rest, "%255s", a->arg);
            else if (!strcmp(a->what, "expect")) sscanf(rest, "%d %d %x", &a->a, &a->b, &a->c);
            else sscanf(rest, "%d %d %d", &a->a, &a->b, &a->c);
            nacts++;
        }
        fclose(f);
    }
    if (!quick && st_init(&A, &cfg)) { fprintf(stderr, "st_vl: cannot start (ROM %s)\n", cfg.rom); return 2; }
    // machine B
    Verilated::commandArgs(argc, argv);
    B = new Top;
    B->ov_show = 0; B->hdone = 0;
#ifdef ST_DDR3
    if (getenv("ST_PH")) PH = atoi(getenv("ST_PH")) & 1;
    B->phy_ready = 1; B->pll_locked = 1; B->ddrdel = 0; B->pause = 0; B->phy_rst = 0;
#else
    std::fill(sdram.mem.begin(), sdram.mem.end(), 0);     // the model's RAM starts as zeros
#endif
    int kbt = cfg.ram_kb ? cfg.ram_kb : 1024;
    bank_kb[0] = kbt >= 2048 ? 2048 : 512;
    bank_kb[1] = kbt == 1024 ? 512 : kbt == 2560 ? 512 : kbt == 4096 ? 2048 : 0;
    auto code = [](int k) { return k == 128 ? 1 : k == 512 ? 2 : k == 2048 ? 3 : 0; };
    B->mono = cfg.mono; B->bank0 = code(bank_kb[0]); B->bank1 = code(bank_kb[1]);
    {
        FILE *f = fopen(cfg.rom, "rb"); static uint8_t rom[256 * 1024];
        if (!f) { perror(cfg.rom); return 2; }
        size_t n = fread(rom, 1, sizeof rom, f); fclose(f);
        B->rom_e0 = n > 192 * 1024;
#ifdef ST_DDR3
        // reset; the controller starts the DRAM; the PHY's settings the model wants (the
        // training's answer); the ROM in through the slow way (32-bit words, at 8 MB); RAM zeroed
        B->rst = 1; B->drst = 1; B->hold = 1; B->clk = 0; B->eval(); for (int i = 0; i < 8; i++) clk1(); B->rst = 0; B->drst = 0;
        for (long i = 0; !B->mem_ready; i++) { clk1(); if (i > 2000000) { printf("the DDR3 did not start\n"); return 1; } }
        auto slow = [&](int reg, uint32_t adr, uint32_t d, int we) -> uint32_t {
            B->s_req = 1; B->s_reg = reg; B->s_we = we; B->s_addr = adr; B->s_wdata = d; B->s_sel = 15;
            long w = 0; do { clk1(); if (++w > 10000) { printf("the slow way is stuck\n"); exit(1); } } while (!B->s_ack);
            B->s_req = 0; clk1(); return B->s_rdata;
        };
        slow(1, 1, 0x09832334, 1);
        for (size_t i = 0; i < n; i += 4)
            slow(0, (0x800000 + i) >> 2, rom[i] | rom[i + 1] << 8 | rom[i + 2] << 16 | (uint32_t)rom[i + 3] << 24, 1);
        for (size_t i = 0; i < n; i += 4 * 4099) {
            uint32_t v = slow(0, (0x800000 + i) >> 2, 0, 0);
            if (v != (rom[i] | rom[i + 1] << 8 | rom[i + 2] << 16 | (uint32_t)rom[i + 3] << 24)) { printf("ROM at %zu reads back %08x\n", i, v); return 1; }
        }
        for (uint32_t b = 0; b < 4 * 1024 * 1024 / 16; b++) { auto &m = SYSP(dram__DOT__phy__DOT__mem)[blk_idx(b)]; m[0] = m[1] = m[2] = m[3] = 0; }
        // the training holds refreshes back on purpose (as mach65's bench knows): count from here
        held0 = SYSP(dram__DOT__phy__DOT__ref_held); SYSP(dram__DOT__phy__DOT__max_debt) = 0;
    }
#else
        // reset; the SDRAM starts; the ROM goes in through the host port (word 0x400000 on)
        B->rst = 1; B->hold = 1; B->clk = 0; B->eval(); for (int i = 0; i < 8; i++) clk1(); B->rst = 0;
        for (long i = 0; !B->mem_ready; i++) { clk1(); if (i > 100000) { printf("the SDRAM did not start\n"); return 1; } }
        for (size_t i = 0; i < n / 2; i++) {
            B->i_req = 1; B->i_we = 1; B->i_be = 3; B->i_wa = 0x400000 + i; B->i_wd = rom[2 * i] << 8 | rom[2 * i + 1];
            long w = 0; do { clk1(); if (++w > 1000) { printf("the host port is stuck\n"); return 1; } } while (!B->i_done);
            B->i_req = 0;
        }
        // read back a few words through the port
        for (size_t i = 0; i < n / 2; i += 4099) {
            B->i_req = 1; B->i_we = 0; B->i_wa = 0x400000 + i;
            do clk1(); while (!B->i_done);
            B->i_req = 0;
            if (B->i_q != (uint16_t)(rom[2 * i] << 8 | rom[2 * i + 1])) { printf("ROM word %zu reads back %04x\n", i, B->i_q); return 1; }
        }
    }
#endif
    memset(&disks, 0, sizeof disks);
    int present = 0, disk = 0, wp = 0;
    for (int i = 0; i < (cfg.drives ? cfg.drives : 1) && i < 2; i++) {
        fdc_insert(&disks, i, cfg.floppy[i]);
        if (disks.drv[i].present) present |= 1 << i;
        if (disks.drv[i].f) disk |= 1 << i;
        if (disks.drv[i].wprot) wp |= 1 << i;
    }
    B->d_present = present; B->d_disk = disk; B->d_wprot = wp;
    B->d_spt0 = disks.drv[0].spt; B->d_spt1 = disks.drv[1].spt;
    B->d_sides0 = disks.drv[0].sides; B->d_sides1 = disks.drv[1].sides;
    B->d_tracks0 = disks.drv[0].tracks; B->d_tracks1 = disks.drv[1].tracks;
    ikbd_reset_all(&kb, HZ);
    B->hold = 0;
    clock_t t0 = clock();
    int fails = 0; long step = 0;
    if (step_b()) { printf("the gateware did not come out of reset\n"); return 1; }
    if (!quick && compare(0)) return 1;
    long fr_b = 0;
    for (long fr = 1; fr <= frames && !fails; fr++) {
        if (quick) {
            long f0 = fr_b;
            while (fr_b == f0) { if (step_b()) { printf("the gateware hung\n"); return 1; } if (SYSP(top__DOT__line) == 0 && SYSP(top__DOT__lcyc) < 64) fr_b = fr; }
#ifdef ST_DDR3
            // ST_HOSTTEST=frame: the host's port while the ST runs (a sector's 256 words written, read back)
            if (getenv("ST_HOSTTEST") && fr == atol(getenv("ST_HOSTTEST"))) {
                long cyc = 0, worst = 0; int bad = 0;
                for (int pass = 0; pass < 2; pass++)
                    for (uint32_t i = 0; i < 256; i++) {
                        B->i_req = 1; B->i_we = !pass; B->i_be = 3; B->i_wa = 0x30000 + i; B->i_wd = (i * 0x9e37) & 0xffff;
                        long w = 0; do { clk1(); w++; if (w > 100000) { printf("the host port is stuck\n"); return 1; } } while (!B->i_done);
                        B->i_req = 0; clk1(); clk1();
                        cyc += w; if (w > worst) worst = w;
                        if (pass && B->i_q != ((i * 0x9e37) & 0xffff)) bad++;
                    }
                printf("host port: 512 words, %.1f ST clocks each on average, %ld the longest; %d read back wrong\n", cyc / 512.0, worst, bad);
                if (bad) fails++;
            }
#endif
        } else {
            A.frame_done = 0;
            while (!A.frame_done) {
                st_step(&A); step++;
                if (step_b()) { printf("the gateware hung at step %ld\n", step); return 1; }
                if (compare(step)) { fails++; break; }
                auto &h = hist[nh++ & 15]; h.step = step; h.pc = A.cpu.au - 4; h.ir = A.cpu.ir; h.sr = A.cpu.sr; h.t = A.t;
            }
            if (fails) break;
            if (memcmp(A.fb, fb, sizeof fb)) {
                int n = 0; for (int i = 0; i < ST_W * ST_H; i++) if (A.fb[i] != fb[i]) { if (n < 4) printf("  pixel %d,%d: model %06x gateware %06x\n", i % ST_W, i / ST_W, A.fb[i], fb[i]); n++; }
                printf("frame %ld: the pictures differ in %d pixels\n", fr, n); fails++; break;
            }
        }
        for (int i = 0; i < nacts; i++) {
            if (acts[i].frame != fr) continue;
            act_t *a = &acts[i];
            uint64_t at = (quick ? B->t : A.t) + 1;
            if (!strcmp(a->what, "mouse")) { if (!quick) st_mouse(&A, a->a, a->b, a->c); injq.push_back({ at, 0, a->a, a->b, a->c }); }
            else if (!strcmp(a->what, "key")) { if (!quick) st_key(&A, a->a, a->b); injq.push_back({ at, 1, a->a, a->b, 0 }); }
            else if (!strcmp(a->what, "shot")) { save_ppm(a->arg, fb); printf("frame %ld: %s\n", fr, a->arg); }
            else if (!strcmp(a->what, "expect")) {
                uint32_t c = fb[a->b * ST_W + a->a];
                int ok = c == (uint32_t)a->c;
                printf("frame %ld: pixel %d,%d is %06x: %s\n", fr, a->a, a->b, c, ok ? "ok" : "WRONG");
                if (!ok) fails++;
            }
        }
        if (fr % 50 == 0) { printf("frame %ld: %llu steps, pc %06x\n", fr, (unsigned long long)steps, (unsigned)CPU(AU)); fflush(stdout); }
    }
    printf("display: back porches %d clocks, %d lines\n", por.hbp, por.vbp);
    if (getenv("ST_FULL") && full_w && full_h <= 600) {
        FILE *f = fopen(getenv("ST_FULL"), "wb");
        if (f) { fprintf(f, "P6\n%d %d\n255\n", full_w, full_h);
                 for (int y = 0; y < full_h; y++) for (int x = 0; x < full_w; x++) { uint32_t c = full[y * 800 + x]; fputc(c >> 16, f); fputc(c >> 8, f); fputc(c, f); }
                 fclose(f); }
    }
    printf("display: %ld frames, %d lines of %d clocks the last; %ld differ from the picture; %d timing faults (%ld frames around a change of frame not counted)\n",
           dsp.frames, dsp.flen[0], dsp.hl[0], dsp.diff, dsp.bad, dsp.skipped);
    if (dsp.diff || dsp.bad || (frames >= 4 && !dsp.frames)) fails++;
    if (B->phase_err) { printf("the ST's memory periods are not st_mem's\n"); fails++; }
#ifdef ST_DDR3
    printf("DDR3: %u writes, %u reads, %u refreshes (longest gap %.2f us, at most %u owed, %u times nine), %u errors; engine late: %d; DDR3 clock phase %d\n",
           SYSP(dram__DOT__phy__DOT__writes), SYSP(dram__DOT__phy__DOT__reads), SYSP(dram__DOT__phy__DOT__refreshes),
           SYSP(dram__DOT__phy__DOT__max_ref_gap) * 0.015584, SYSP(dram__DOT__phy__DOT__max_debt), SYSP(dram__DOT__phy__DOT__ref_held) - held0, SYSP(dram__DOT__phy__DOT__errors),
           (int)B->mem_late, PH);
    if (SYSP(dram__DOT__phy__DOT__errors) || B->mem_late || SYSP(dram__DOT__phy__DOT__ref_held) != held0) fails++;
#else
    printf("SDRAM: %ld writes, %ld reads, %ld refreshes (longest gap %.2f us), %ld errors\n",
           sdram.writes, sdram.reads, sdram.refs, sdram.max_ref_gap * 0.03117, sdram.errors);
    if (sdram.errors || sdram.max_ref_gap > 250) fails++;
#endif
    double secs = (double)(clock() - t0) / CLOCKS_PER_SEC;
    printf("%llu steps, %.1f s of ST time, in %.1f s; %s\n", (unsigned long long)steps, (double)B->t / HZ, secs,
           fails ? "FAILED" : quick ? "ran" : "the same throughout");
    if (out) save_ppm(out, fb);
    delete B;
    return fails ? 1 : 0;
}
