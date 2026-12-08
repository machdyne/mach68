/* mach68 -- the 68000 model against the single-step tests.
 *
 *   m68_vec [-v N] [-x list] file.json.bin ...
 *
 * For every test: the registers, the prefetch and the memory as the test
 * gives them; one m68_step(); then every register, both prefetch words, every
 * memory word the test names, every bus cycle (kind, function code, address,
 * byte lanes, data on the lanes used, clocks) and the total clocks compared.
 * -v N prints the first N failures of each file in full. -x names a file
 * of tests to leave out (docs/m68.md says why each is there).
 *
 * Sources: SST-68K (its decode.py for the file format; MIT licence).
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include "../model/m68.h"

static uint8_t *mem;            /* 16 MB */
static uint32_t touched[4096]; static int ntouched;

typedef struct { int kind, clk, fc, uds, lds; uint32_t addr; uint16_t data; } tr_t;
static tr_t got[512]; static int ngot;

static void rec(int kind, int clk, int fc, uint32_t addr, int uds, int lds, uint16_t data)
{
    if (kind == 0 && ngot && got[ngot - 1].kind == 0) { got[ngot - 1].clk += clk; return; }
    if (ngot < 512) { tr_t *t = &got[ngot++]; t->kind = kind; t->clk = clk; t->fc = fc; t->addr = addr & 0xfffffe; t->uds = uds; t->lds = lds; t->data = data; }
}
static uint16_t b_read(void *ctx, int kind, uint32_t addr, int fc, int uds, int lds)
{
    (void)ctx; addr &= 0xfffffe;
    uint16_t v = (mem[addr] << 8) | mem[addr + 1];
    uint16_t lanes = (uds ? 0xff00 : 0) | (lds ? 0x00ff : 0);
    rec(kind, 4, fc, addr, uds, lds, v & lanes);
    return v;
}
static void b_write(void *ctx, int kind, uint32_t addr, int fc, int uds, int lds, uint16_t data)
{
    (void)ctx; addr &= 0xfffffe;
    if (uds) mem[addr] = data >> 8;
    if (lds) mem[addr + 1] = data;
    if (ntouched < 4096) touched[ntouched++] = addr;
    uint16_t lanes = (uds ? 0xff00 : 0) | (lds ? 0x00ff : 0);
    rec(kind, 4, fc, addr, uds, lds, data & lanes);
}
static void b_idle(void *ctx, int n) { (void)ctx; rec(0, n, 0, 0, 0, 0, 0); }
static void b_aerr(void *ctx, int kind, uint32_t addr, int fc, int uds, int lds) { (void)ctx; rec(kind, 4, fc, addr, uds, lds, 0); }
static int b_iack(void *ctx, int level) { (void)ctx; (void)level; return -1; }
static void b_reset(void *ctx) { (void)ctx; }
static const m68_bus_t bus = { b_read, b_write, b_idle, b_aerr, b_iack, b_reset };

/* ---- the file format ---- */
static const uint8_t *p, *pend;
static uint32_t u32(void) { uint32_t v = p[0] | p[1] << 8 | p[2] << 16 | (uint32_t)p[3] << 24; p += 4; return v; }
static uint8_t u8(void) { return *p++; }

typedef struct { uint32_t r[19]; uint32_t pf[2]; int nram; uint32_t ra[600]; uint16_t rd[600]; } state_t;
static void rd_state(state_t *s)
{
    u32(); if (u32() != 0x01234567) { fprintf(stderr, "bad state\n"); exit(2); }
    for (int i = 0; i < 19; i++) s->r[i] = u32();
    s->pf[0] = u32(); s->pf[1] = u32();
    s->nram = u32();
    for (int i = 0; i < s->nram; i++) { s->ra[i] = u32(); s->rd[i] = p[0] | p[1] << 8; p += 2; }
}
static const char *RN[19] = { "d0","d1","d2","d3","d4","d5","d6","d7","a0","a1","a2","a3","a4","a5","a6","usp","ssp","sr","pc" };
static const char *KN[] = { "n", "r", "w", "t", "re", "we" };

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
    int verbose = 0, files = 0, allpass = 1;
    long tot = 0, totfail = 0;
    mem = calloc(1, 1 << 24);
    for (int ai = 1; ai < argc; ai++) {
        if (!strcmp(argv[ai], "-v")) { verbose = atoi(argv[++ai]); continue; }
        if (!strcmp(argv[ai], "-x")) {
            FILE *f = fopen(argv[++ai], "r"); char line[256];
            while (f && fgets(line, sizeof line, f)) { if (line[0] == '#' || line[0] == '\n') continue; sscanf(line, "%63s", excl[nexcl]); if (nexcl < 255) nexcl++; }
            if (f) fclose(f);
            continue;
        }
        FILE *f = fopen(argv[ai], "rb");
        if (!f) { perror(argv[ai]); return 2; }
        fseek(f, 0, SEEK_END); long sz = ftell(f); fseek(f, 0, SEEK_SET);
        uint8_t *buf = malloc(sz); if (fread(buf, 1, sz, f) != (size_t)sz) return 2; fclose(f);
        p = buf; pend = buf + sz;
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
                    t.kind = kind == 1 ? M68_WR : kind == 2 ? M68_RD : kind == 3 ? M68_TAS : kind == 4 ? M68_RD_AE : M68_WR_AE;
                    t.fc = u32(); t.addr = u32() & 0xfffffe; t.data = u32(); t.uds = u32(); t.lds = u32();
                    t.data &= (t.uds ? 0xff00 : 0) | (t.lds ? 0xff : 0);
                }
                if (t.kind == 0 && nwant && want[nwant - 1].kind == 0) { want[nwant - 1].clk += clk; continue; }
                if (t.kind == 0 && clk == 0) continue;
                if (nwant < 512) want[nwant++] = t;
            }
            if (skip) continue;
            /* set up */
            for (int i = 0; i < ntouched; i++) mem[touched[i]] = mem[touched[i] + 1] = 0;
            ntouched = 0;
            for (int i = 0; i < in.nram; i++) { uint32_t a = in.ra[i] & 0xfffffe; mem[a] = in.rd[i] >> 8; mem[a + 1] = in.rd[i]; if (ntouched < 4096) touched[ntouched++] = a; }
            m68_t m; m68_init(&m, &bus, 0);
            for (int i = 0; i < 8; i++) m.d[i] = in.r[i];
            for (int i = 0; i < 7; i++) m.a[i] = in.r[8 + i];
            m.usp = in.r[15]; m.ssp = in.r[16];
            m.sr = in.r[17]; m.a[7] = (m.sr & 0x2000) ? m.ssp : m.usp;
            m.au = in.r[18]; m.ir = in.pf[0]; m.irc = in.pf[1];
            ngot = 0;
            int clk = m68_step(&m);
            /* compare */
            uint32_t r[19];
            for (int i = 0; i < 8; i++) r[i] = m.d[i];
            for (int i = 0; i < 7; i++) r[8 + i] = m.a[i];
            if (m.sr & 0x2000) { r[15] = m.usp; r[16] = m.a[7]; } else { r[15] = m.a[7]; r[16] = m.ssp; }
            r[17] = m.sr; r[18] = m.au;
            char why[512]; int wl = 0; why[0] = 0;
            for (int i = 0; i < 19; i++) if (r[i] != out.r[i] && wl < 400) wl += sprintf(why + wl, " %s=%x(want %x)", RN[i], r[i], out.r[i]);
            if (m.ir != out.pf[0] || m.irc != out.pf[1]) wl += sprintf(why + wl, " pf=%04x,%04x(want %04x,%04x)", m.ir, m.irc, out.pf[0], out.pf[1]);
            for (int i = 0; i < out.nram && wl < 400; i++) {
                uint32_t a = out.ra[i] & 0xfffffe; uint16_t v = mem[a] << 8 | mem[a + 1];
                if (v != out.rd[i]) wl += sprintf(why + wl, " mem[%06x]=%04x(want %04x)", a, v, out.rd[i]);
            }
            int trbad = ngot != nwant;
            for (int i = 0; !trbad && i < nwant; i++) {
                tr_t *a = &got[i], *b = &want[i];
                if (a->kind != b->kind || a->clk != b->clk) trbad = 1;
                else if (a->kind && (a->fc != b->fc || a->addr != b->addr || a->uds != b->uds || a->lds != b->lds)) trbad = 1;
                else if ((a->kind == M68_RD || a->kind == M68_WR || a->kind == M68_TAS) && a->data != b->data) trbad = 1;
            }
            if (trbad) wl += sprintf(why + wl, " bus");
            if (clk != ncyc) wl += sprintf(why + wl, " clocks=%d(want %d)", clk, ncyc);
            if (wl) {
                fail++;
                if (shown < verbose) {
                    shown++;
                    printf("%s: %s:%s\n", fname, name, why);
                    printf("  sr %04x->%04x pc %x ir %04x irc %04x\n", in.r[17], out.r[17], in.r[18], in.pf[0], in.pf[1]);
                    if (trbad) { pr_tr("got ", got, ngot); pr_tr("want", want, nwant); }
                }
            }
        }
        tot += n; totfail += fail;
        if (skip) printf("%-16s left out (docs/m68.md)\n", fname);
        else printf("%-16s %5d of %5d pass\n", fname, n - fail, n);
        if (fail && !skip) allpass = 0;
        free(buf); files++;
    }
    printf("%ld tests, %ld fail\n", tot, totfail);
    return allpass ? 0 : 1;
}
