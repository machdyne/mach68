// mach68 -- the gateware 68000 (rtl/cpu/m68/m68.v) against the single-step tests.
//
//   m68_rtl_vec [-v N] [-c DIV] [-p] [-x list] file.json.bin ...
//
// Like sim/m68_vec.c, but the core is the Verilog one, built by Verilator. For
// every test: reset, then the registers, the prefetch and the memory loaded
// into the core and the bench's memory; one instruction started; every bus
// event recorded with the CPU clock it starts at. Compared: the registers,
// both prefetch words, the memory words the test names, every bus cycle (kind,
// function code, address, byte lanes, data, clocks), the total clocks, and
// that each event starts the clock the one before it ends (a gap would mean
// the sequencer fell behind the bus). -c DIV sets how many CLKs make a CPU
// clock (4, as on the ST, by default, and the fewest the sequencer keeps up
// with). -p starts each test with two idle clocks already on the bus, as after
// an instruction that ends with them: the tightest the decode has to be.
//
// Sources: SST-68K (its decode.py for the file format; MIT licence).
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cstdint>
#include "Vm68.h"
#include "Vm68___024root.h"
#include "verilated.h"
#include "../rtl/cpu/m68/m68_ucode.h"

#ifndef PRE_N
#define PRE_N 2
#endif
enum { K_IDLE = 1, K_RD = 2, K_WR = 3, K_IACK = 4, K_AER = 5, K_AEW = 6 };
enum { T_IDLE = 0, T_RD = 1, T_WR = 2, T_TAS = 3, T_RDAE = 4, T_WRAE = 5 };   // model/m68.h numbering

static uint8_t *mem;
static uint32_t touched[8192]; static int ntouched;
static Vm68 *top;
static uint64_t cpu_clk;    // CPU clock edges since the test started
static int div_ = 4, phase, pre_idle;   // -p: each test starts with a 2-clock idle already on the bus

struct tr_t { int kind, clk, fc, uds, lds; uint32_t addr; uint16_t data; };
static tr_t got[512]; static int ngot;
static long gap_at; static int gaps;

static void rec(int kind, int clk, int fc, uint32_t addr, int uds, int lds, uint16_t data)
{
    if (kind == 0 && ngot && got[ngot - 1].kind == 0) { got[ngot - 1].clk += clk; return; }
    if (ngot < 512) { tr_t *t = &got[ngot++]; t->kind = kind; t->clk = clk; t->fc = fc; t->addr = addr & 0xfffffe; t->uds = uds; t->lds = lds; t->data = data; }
}

// one CLK; the memory answers at once (no wait clocks)
static long ev_start_clk, ev_len; static int ev_kind;
static uint64_t first_start; static int any_ev;
static void tick()
{
    uint32_t a = top->bus_addr & 0xfffffe;
    top->bus_din = (uint16_t)(mem[a] << 8 | mem[a + 1]);
    top->bus_rdy = 1; top->bus_berr = 0; top->bus_avec = 1;
    top->ce = (phase == div_ - 1);
    top->clk = 0; top->eval();
    top->clk = 1; top->eval();
    if (top->ce) cpu_clk++;
    phase = (phase + 1) % div_;
    if (top->bus_start) {
        // an event started at this CPU clock edge
        if (any_ev && (long)cpu_clk != ev_start_clk + ev_len) gaps++;
        if (!any_ev) first_start = cpu_clk;
        any_ev = 1;
        int k = top->bus_kind; uint32_t ad = top->bus_addr & 0xfffffe;
        int u = top->bus_uds, l = top->bus_lds;
        uint16_t lanes = (u ? 0xff00 : 0) | (l ? 0xff : 0);
        ev_start_clk = cpu_clk; ev_kind = k;
        switch (k) {
        case K_IDLE: ev_len = top->bus_n; rec(T_IDLE, top->bus_n, 0, 0, 0, 0, 0); break;
        case K_RD: { ev_len = 4; uint16_t v = (uint16_t)(mem[ad] << 8 | mem[ad + 1]); rec(T_RD, 4, top->bus_fc, ad, u, l, v & lanes); break; }
        case K_WR: {
            ev_len = 4; uint16_t w = top->bus_dout;
            if (u) mem[ad] = w >> 8;
            if (l) mem[ad + 1] = w & 0xff;
            if (ntouched < 8192) touched[ntouched++] = ad;
            rec(T_WR, 4, top->bus_fc, ad, u, l, w & lanes); break;
        }
        case K_AER: ev_len = 4; rec(T_RDAE, 4, top->bus_fc, ad, u, l, 0); break;
        case K_AEW: ev_len = 4; rec(T_WRAE, 4, top->bus_fc, ad, u, l, 0); break;
        default: ev_len = 4; rec(9, 4, top->bus_fc, ad, u, l, 0); break;
        }
    }
}

// ---- the file format ----
static const uint8_t *p;
static uint32_t u32() { uint32_t v = p[0] | p[1] << 8 | p[2] << 16 | (uint32_t)p[3] << 24; p += 4; return v; }
static uint8_t u8() { return *p++; }
struct state_t { uint32_t r[19]; uint32_t pf[2]; int nram; uint32_t ra[600]; uint16_t rd[600]; };
static void rd_state(state_t *s)
{
    u32(); if (u32() != 0x01234567) { fprintf(stderr, "bad state\n"); exit(2); }
    for (int i = 0; i < 19; i++) s->r[i] = u32();
    s->pf[0] = u32(); s->pf[1] = u32();
    s->nram = u32();
    for (int i = 0; i < s->nram; i++) { s->ra[i] = u32(); s->rd[i] = p[0] | p[1] << 8; p += 2; }
}
static const char *RN[19] = { "d0","d1","d2","d3","d4","d5","d6","d7","a0","a1","a2","a3","a4","a5","a6","usp","ssp","sr","pc" };
static const char *KN[] = { "n", "r", "w", "t", "re", "we", "?", "?", "?", "x" };
static void pr_tr(const char *who, tr_t *t, int n)
{
    printf("  %s:", who);
    for (int i = 0; i < n; i++) {
        if (t[i].kind == 0) printf(" n%d", t[i].clk);
        else printf(" %s%d@%06x%s%s=%04x", KN[t[i].kind], t[i].fc, t[i].addr, t[i].uds ? "U" : "", t[i].lds ? "L" : "", t[i].data);
    }
    printf("\n");
}
static char excl[256][64]; static int nexcl;

int main(int argc, char **argv)
{
    Verilated::commandArgs(argc, argv);
    top = new Vm68;
    auto *r = top->rootp;
    int verbose = 0, allpass = 1; long tot = 0, totfail = 0;
    mem = (uint8_t *)calloc(1, 1 << 24);
    for (int ai = 1; ai < argc; ai++) {
        if (!strcmp(argv[ai], "-v")) { verbose = atoi(argv[++ai]); continue; }
        if (!strcmp(argv[ai], "-p")) { pre_idle = 1; continue; }
        if (!strcmp(argv[ai], "-c")) { div_ = atoi(argv[++ai]); if (div_ < 1) div_ = 1; continue; }
        if (!strcmp(argv[ai], "-x")) {
            FILE *f = fopen(argv[++ai], "r"); char line[256];
            while (f && fgets(line, sizeof line, f)) { if (line[0] == '#' || line[0] == '\n') continue; sscanf(line, "%63s", excl[nexcl]); if (nexcl < 255) nexcl++; }
            if (f) fclose(f);
            continue;
        }
        if (argv[ai][0] == '+') continue;
        FILE *f = fopen(argv[ai], "rb");
        if (!f) { perror(argv[ai]); return 2; }
        fseek(f, 0, SEEK_END); long sz = ftell(f); fseek(f, 0, SEEK_SET);
        uint8_t *buf = (uint8_t *)malloc(sz); if (fread(buf, 1, sz, f) != (size_t)sz) return 2; fclose(f);
        p = buf;
        const char *base = strrchr(argv[ai], '/'); base = base ? base + 1 : argv[ai];
        char fname[64]; snprintf(fname, sizeof fname, "%s", base); char *dot = strstr(fname, ".json"); if (dot) *dot = 0;
        int skip = 0; for (int i = 0; i < nexcl; i++) if (!strcmp(excl[i], fname)) skip = 1;
        if (u32() != 0x1A3F5D71) { fprintf(stderr, "%s: not a test file\n", argv[ai]); return 2; }
        int n = u32(), fail = 0, shown = 0;
        static state_t in, out;
        for (int ti = 0; ti < n; ti++) {
            char name[256];
            u32(); if (u32() != 0xABC12367) { fprintf(stderr, "bad test\n"); return 2; }
            u32(); u32(); int sl = u32(); memcpy(name, p, sl < 255 ? sl : 255); name[sl < 255 ? sl : 255] = 0; p += sl;
            rd_state(&in); rd_state(&out);
            u32(); u32(); int ncyc = u32(); int ntr = u32();
            static tr_t want[512]; int nwant = 0;
            for (int i = 0; i < ntr; i++) {
                int kind = u8(); int clk = u32();
                tr_t t = { 0, clk, 0, 0, 0, 0, 0 };
                if (kind) {
                    t.kind = kind == 1 ? T_WR : kind == 2 ? T_RD : kind == 3 ? T_TAS : kind == 4 ? T_RDAE : T_WRAE;
                    t.fc = u32(); t.addr = u32() & 0xfffffe; t.data = u32(); t.uds = u32(); t.lds = u32();
                    t.data &= (t.uds ? 0xff00 : 0) | (t.lds ? 0xff : 0);
                }
                if (t.kind == 0 && nwant && want[nwant - 1].kind == 0) { want[nwant - 1].clk += clk; continue; }
                if (t.kind == 0 && clk == 0) continue;
                if (nwant < 512) want[nwant++] = t;
            }
            if (skip) continue;
            // memory
            for (int i = 0; i < ntouched; i++) mem[touched[i]] = mem[touched[i] + 1] = 0;
            ntouched = 0;
            for (int i = 0; i < in.nram; i++) { uint32_t a = in.ra[i] & 0xfffffe; mem[a] = in.rd[i] >> 8; mem[a + 1] = in.rd[i]; if (ntouched < 8192) touched[ntouched++] = a; }
            // reset, then the state
            top->rst = 1; top->run = 0; top->step = 0; top->ipl = 0; phase = 0;
            tick(); tick();
            top->rst = 0;
            for (int i = 0; i < 8; i++) r->m68__DOT__RF[i] = in.r[i];
            for (int i = 0; i < 7; i++) r->m68__DOT__RF[8 + i] = in.r[8 + i];
            int s = (in.r[17] >> 13) & 1;
            r->m68__DOT__SP = s ? in.r[16] : in.r[15];
            r->m68__DOT__OSP = s ? in.r[15] : in.r[16];
            r->m68__DOT__SR = in.r[17];
            r->m68__DOT__AU = in.r[18];
            r->m68__DOT__IR = in.pf[0]; r->m68__DOT__IRC = in.pf[1];
            r->m68__DOT__upc = UA_DEC; r->m68__DOT__uir = r->m68__DOT__urom[UA_DEC]; r->m68__DOT__uf = r->m68__DOT__urom_f[UA_DEC];
            r->m68__DOT__last_ipl = 0;
            top->eval();
            // one instruction
            ngot = 0; gaps = 0; any_ev = 0; cpu_clk = 0; ev_len = 0;
            if (pre_idle) {
                // the instruction before ended with two idle clocks, the shortest last event there is:
                // the bus has just started them (at a CPU clock edge) when the step is decided
                while (phase != 0) tick();
                r->m68__DOT__cur_v = 1; r->m68__DOT__cur_k = K_IDLE; r->m68__DOT__cur_n = PRE_N; r->m68__DOT__cur_cnt = 0;
                any_ev = 1; first_start = cpu_clk; ev_start_clk = cpu_clk; ev_len = PRE_N;
                top->eval();
            }
            top->step = 1;
            tick();
            top->step = 0;
            int started = r->m68__DOT__upc != UA_DEC, limit = 0;
            while (limit++ < 200000) {
                tick();
                if (r->m68__DOT__upc != UA_DEC) started = 1;
                if (top->halted && !top->bus_cyc) break;
                if (started && top->at_decode) break;
            }
            uint64_t clk_total = any_ev ? (uint64_t)(ev_start_clk + ev_len - first_start) : 0;
            if (pre_idle) clk_total -= PRE_N;
            // compare
            uint32_t rr[19];
            for (int i = 0; i < 15; i++) rr[i] = r->m68__DOT__RF[i];
            uint16_t sr = r->m68__DOT__SR;
            if (sr & 0x2000) { rr[15] = r->m68__DOT__OSP; rr[16] = r->m68__DOT__SP; }
            else { rr[15] = r->m68__DOT__SP; rr[16] = r->m68__DOT__OSP; }
            rr[17] = sr; rr[18] = r->m68__DOT__AU;
            char why[600]; int wl = 0; why[0] = 0;
            for (int i = 0; i < 19; i++) if (rr[i] != out.r[i] && wl < 400) wl += sprintf(why + wl, " %s=%x(want %x)", RN[i], rr[i], out.r[i]);
            uint16_t ir = r->m68__DOT__IR, irc = r->m68__DOT__IRC;
            if (ir != out.pf[0] || irc != out.pf[1]) wl += sprintf(why + wl, " pf=%04x,%04x(want %04x,%04x)", ir, irc, out.pf[0], out.pf[1]);
            for (int i = 0; i < out.nram && wl < 400; i++) {
                uint32_t a = out.ra[i] & 0xfffffe; uint16_t v = mem[a] << 8 | mem[a + 1];
                if (v != out.rd[i]) wl += sprintf(why + wl, " mem[%06x]=%04x(want %04x)", a, v, out.rd[i]);
            }
            int trbad = ngot != nwant;
            for (int i = 0; !trbad && i < nwant; i++) {
                tr_t *a = &got[i], *b = &want[i];
                int bk = b->kind == T_TAS ? T_RD : b->kind;
                if (a->kind != bk || a->clk != b->clk) trbad = 1;
                else if (a->kind && (a->fc != b->fc || a->addr != b->addr || a->uds != b->uds || a->lds != b->lds)) trbad = 1;
                else if ((a->kind == T_RD || a->kind == T_WR) && a->data != b->data) trbad = 1;
            }
            if (trbad) wl += sprintf(why + wl, " bus");
            if (gaps) wl += sprintf(why + wl, " gaps=%d", gaps);
            if ((int)clk_total != ncyc) wl += sprintf(why + wl, " clocks=%d(want %d)", (int)clk_total, ncyc);
            if (limit >= 200000) wl += sprintf(why + wl, " hung(upc=%d)", (int)r->m68__DOT__upc);
            if (wl) {
                fail++;
                if (shown < verbose) {
                    shown++;
                    printf("%s: %s:%s\n", fname, name, why);
                    printf("  sr %04x->%04x pc %x ir %04x irc %04x\n", in.r[17], out.r[17], in.r[18], in.pf[0], in.pf[1]);
                    printf("  in:"); for (int i = 0; i < 17; i++) printf(" %s=%x", RN[i], in.r[i]); printf("\n");
                    if (trbad) { pr_tr("got ", got, ngot); pr_tr("want", want, nwant); }
                }
            }
        }
        tot += n; totfail += fail;
        if (skip) printf("%-16s left out (docs/m68.md)\n", fname);
        else printf("%-16s %5d of %5d pass\n", fname, n - fail, n);
        if (fail && !skip) allpass = 0;
        free(buf);
    }
    printf("%ld tests, %ld fail\n", tot, totfail);
    delete top;
    return allpass ? 0 : 1;
}
