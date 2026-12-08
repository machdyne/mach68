// mach68 -- the gateware 68000 in the ST model, in lockstep with the model's own.
//
//   st_rtl -r rom.img [-a disk.st] [-2] [-m] [-k KB] [-n frames] [-s script] [-o last.ppm] [-q]
//
// Two machines: A is the ST model as it is (model/st.c with model/m68.c); B is
// the same model with the CPU taken out and rtl/cpu/m68/m68.v (built by
// Verilator) in its place. B's bus is the model's (st_bus_ops): when the
// gateware starts a bus event, the model's read, write, idle or acknowledge runs
// for it and says how many wait clocks the cycle takes, whether it ends in a bus
// error, and the data; the gateware then takes those clocks. B's interrupt level
// is the model's.
//
// After every step (an instruction, an exception, an interrupt, STOP's idle
// clocks), as m68_step counts them, the two are compared: D0-D7, A0-A6, USP,
// SSP, SR, the prefetch address, IR and the machine's clock. At the end, the
// two screens. The first difference stops the run with both states printed.
// -q: compare the screens only (B runs alone, faster).
//
// Options and script as sim/st_run.c; script actions go to both machines.
//
// Sources: docs/st.md, docs/m68.md.
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include "Vm68.h"
#include "Vm68___024root.h"
#include "verilated.h"
#include "../rtl/cpu/m68/m68_ucode.h"
extern "C" {
#include "../model/st.h"
}

enum { K_IDLE = 1, K_RD = 2, K_WR = 3, K_IACK = 4, K_AER = 5, K_AEW = 6 };

static st_t A, B;
static Vm68 *top;
static const m68_bus_t *ops;
static int phase;
static uint64_t gaps, steps_b; static int bus_on;   // the first event has started (clocks before are before power on)
// the answer to the event in progress
static int waitleft, resp_berr, resp_avec; static uint16_t resp_din;

static void begin_event()
{
    int k = top->bus_kind; uint32_t a = top->bus_addr; int fc = top->bus_fc, u = top->bus_uds, l = top->bus_lds;
    resp_berr = 0; resp_avec = 0; waitleft = 0; resp_din = 0xffff;
    uint64_t w0 = B.cpu.wait; B.cpu.berr = 0;
    switch (k) {
    case K_IDLE: ops->idle(&B, top->bus_n); break;
    case K_RD: resp_din = ops->read(&B, M68_RD, a & 0xfffffe, fc, u, l); break;
    case K_WR: ops->write(&B, M68_WR, a & 0xfffffe, fc, u, l, top->bus_dout); break;
    case K_AER: case K_AEW: ops->aerr(&B, k == K_AER ? M68_RD_AE : M68_WR_AE, a & 0xfffffe, fc, u, l); break;
    case K_IACK: {
        int v = ops->iack(&B, (a >> 1) & 7);
        if (v < 0) resp_avec = 1; else resp_din = v & 0xff;
        break;
    }
    }
    waitleft = (int)(B.cpu.wait - w0);
    B.cpu.wait = 0;
    resp_berr = B.cpu.berr; B.cpu.berr = 0;
}

// one CLK of B
static void tick()
{
    top->ipl = B.cpu.ipl & 7;
    top->bus_din = resp_din; top->bus_avec = resp_avec; top->bus_berr = resp_berr;
    top->bus_rdy = waitleft == 0;
    int ce = phase == 3;
    top->ce = ce;
    auto *r = top->rootp;
    int was_cyc = r->m68__DOT__cur_v, was_cnt = r->m68__DOT__cur_cnt, was_k = r->m68__DOT__cur_k;
    top->clk = 0; top->eval();
    top->clk = 1; top->eval();
    phase = (phase + 1) & 3;
    if (ce && was_cyc && (was_k == K_RD || was_k == K_WR || was_k == K_IACK) && was_cnt == 2 && waitleft > 0) waitleft--;
    if (top->bus_start) { bus_on = 1; begin_event(); }
    else if (ce && !top->bus_cyc && bus_on) {
        ops->idle(&B, 1); gaps++;
        if (gaps <= 8) printf("  a clock with no bus event: upc %d, last event kind %d, pc %06x, ir %04x, op %04x, wait %d\n", (int)r->m68__DOT__upc, was_k,
                              (unsigned)r->m68__DOT__AU, (unsigned)r->m68__DOT__IR, (unsigned)r->m68__DOT__OP, (int)(B.cpu.wait));
    }
    if (top->reset_out) ops->reset_out(&B);
}

// B to the end of its next step
static int step_b()
{
    for (long i = 0; i < 100000000; i++) {
        tick();
        if (top->boundary) { steps_b++; return 0; }
    }
    return -1;
}

static struct { long step; uint32_t pc; uint16_t ir, sr; uint64_t t; int ipl; } hist[16]; static int nh;
static void remember(long step)
{
    auto &h = hist[nh++ & 15];
    h.step = step; h.pc = A.cpu.au - 4; h.ir = A.cpu.ir; h.sr = A.cpu.sr; h.t = A.t; h.ipl = A.cpu.ipl;
}
static void show_hist()
{
    printf("  the steps before (model): step, pc of the next instruction, its opcode, sr, clock, ipl\n");
    for (int i = nh - 16 < 0 ? 0 : nh - 16; i < nh; i++) { auto &h = hist[i & 15]; printf("    %8ld %06x %04x %04x %llu %d\n", h.step, h.pc, h.ir, h.sr, (unsigned long long)h.t, h.ipl); }
}

static int compare(long step)
{
    auto *r = top->rootp;
    uint32_t ra[19], rb[19]; const char *nm[19] = { "d0","d1","d2","d3","d4","d5","d6","d7","a0","a1","a2","a3","a4","a5","a6","usp","ssp","sr","pc" };
    for (int i = 0; i < 8; i++) ra[i] = A.cpu.d[i];
    for (int i = 0; i < 7; i++) ra[8 + i] = A.cpu.a[i];
    if (A.cpu.sr & 0x2000) { ra[15] = A.cpu.usp; ra[16] = A.cpu.a[7]; } else { ra[15] = A.cpu.a[7]; ra[16] = A.cpu.ssp; }
    ra[17] = A.cpu.sr; ra[18] = A.cpu.au;
    for (int i = 0; i < 15; i++) rb[i] = r->m68__DOT__RF[i];
    uint16_t sr = r->m68__DOT__SR;
    if (sr & 0x2000) { rb[15] = r->m68__DOT__OSP; rb[16] = r->m68__DOT__SP; } else { rb[15] = r->m68__DOT__SP; rb[16] = r->m68__DOT__OSP; }
    rb[17] = sr; rb[18] = r->m68__DOT__AU;
    int bad = 0;
    for (int i = 0; i < 19; i++) if (ra[i] != rb[i]) bad = 1;
    if (A.cpu.ir != r->m68__DOT__IR) bad = 1;
    if (A.t != B.t) bad = 1;
    if (!bad) return 0;
    printf("step %ld: the two differ (frame %llu, clock %llu)\n", step, (unsigned long long)A.frames, (unsigned long long)A.t);
    printf("  %-4s %8s %8s\n", "", "model", "gateware");
    for (int i = 0; i < 19; i++) printf("  %-4s %08x %08x%s\n", nm[i], ra[i], rb[i], ra[i] != rb[i] ? "  <" : "");
    printf("  ir   %8x %8x%s\n", A.cpu.ir, (unsigned)r->m68__DOT__IR, A.cpu.ir != r->m68__DOT__IR ? "  <" : "");
    printf("  t    %8llu %8llu%s\n", (unsigned long long)A.t, (unsigned long long)B.t, A.t != B.t ? "  <" : "");
    show_hist();
    return 1;
}

static int save_ppm(const char *path, st_t *s)
{
    FILE *f = fopen(path, "wb");
    if (!f) { perror(path); return -1; }
    fprintf(f, "P6\n%d %d\n255\n", ST_W, ST_H);
    for (int i = 0; i < ST_W * ST_H; i++) { uint32_t c = s->fb[i]; fputc(c >> 16, f); fputc(c >> 8, f); fputc(c, f); }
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
        else { fprintf(stderr, "usage: see the comment at the top of sim/st_rtl.cpp\n"); return 2; }
    }
    if (!cfg.rom) { fprintf(stderr, "st_rtl: no ROM (-r)\n"); return 2; }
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
    // two separate disk images would be needed for writes; A and B only read here
    if (!quick && st_init(&A, &cfg)) { fprintf(stderr, "st_rtl: cannot start (ROM %s)\n", cfg.rom); return 2; }
    st_config_t cb = cfg; cb.extcpu = 1;
    if (st_init(&B, &cb)) { fprintf(stderr, "st_rtl: cannot start (ROM %s)\n", cfg.rom); return 2; }
    ops = st_bus_ops();
    Verilated::commandArgs(argc, argv);
    top = new Vm68;
    top->run = 1; top->step = 0; top->rst = 1;
    for (int i = 0; i < 8; i++) tick();
    top->rst = 0;
    clock_t t0 = clock();
    int fails = 0; long step = 0;
    if (step_b()) { printf("the gateware did not come out of reset\n"); return 1; }
    if (!quick && compare(0)) return 1;
    for (long fr = 1; fr <= frames && !fails; fr++) {
        if (quick) {
            B.frame_done = 0;
            while (!B.frame_done) if (step_b()) { printf("the gateware hung\n"); return 1; }
        } else {
            A.frame_done = 0;
            while (!A.frame_done) {
                st_step(&A); step++;
                if (step_b()) { printf("the gateware hung at step %ld\n", step); return 1; }
                if (compare(step)) { fails++; break; }
                remember(step);
            }
            if (fails) break;
            if (memcmp(A.fb, B.fb, sizeof A.fb)) { printf("frame %ld: the screens differ\n", fr); fails++; break; }
        }
        for (int i = 0; i < nacts; i++) {
            if (acts[i].frame != fr) continue;
            act_t *a = &acts[i];
            if (!strcmp(a->what, "mouse")) { if (!quick) st_mouse(&A, a->a, a->b, a->c); st_mouse(&B, a->a, a->b, a->c); }
            else if (!strcmp(a->what, "key")) { if (!quick) st_key(&A, a->a, a->b); st_key(&B, a->a, a->b); }
            else if (!strcmp(a->what, "shot")) { save_ppm(a->arg, &B); printf("frame %ld: %s\n", fr, a->arg); }
            else if (!strcmp(a->what, "expect")) {
                uint32_t c = B.fb[a->b * ST_W + a->a];
                int ok = c == (uint32_t)a->c;
                printf("frame %ld: pixel %d,%d is %06x: %s\n", fr, a->a, a->b, c, ok ? "ok" : "WRONG");
                if (!ok) fails++;
            }
        }
        if (fr % 50 == 0) { printf("frame %ld: %llu steps, pc %06x\n", fr, (unsigned long long)steps_b, (unsigned)top->rootp->m68__DOT__AU); fflush(stdout); }
        if (top->halted) { printf("frame %ld: the gateware 68000 has halted (double fault)\n", fr); fails++; break; }
    }
    double secs = (double)(clock() - t0) / CLOCKS_PER_SEC;
    printf("%llu steps, %.1f s of ST time, in %.1f s; %llu clocks with no bus event; %s\n", (unsigned long long)steps_b,
           (double)B.t / B.hz, secs, (unsigned long long)gaps, fails ? "FAILED" : quick ? "ran" : "the same throughout");
    if (out) save_ppm(out, &B);
    delete top;
    return fails ? 1 : 0;
}
