// mach68 -- the Amiga in gateware (rtl/amiga/amiga.v with rtl/cpu/m68), in lockstep with the model.
//
//   amiga_vl -r rom.img [-x ext.img] [-a disk.adf] [-i cd.iso] [-c KB] [-w KB] [-n frames] [-s script] [-o last.ppm] [-q]
// (-i: the Gayle IDE port with the CD-ROM drive in both; the bench answers for B's I/O processor)
//
// Built with AMIGA_SYS, B is rtl/amiga/amiga_sys.v instead: the machine with its
// memory in SDRAM (rtl/amiga/amiga_mem.v, at twice the machine's clock) and
// sim/sdram_model.h as the part, which checks its minimum times; the ROMs are
// put straight into the part's array before the machine is let go.
//
// Machine A is the Amiga model (model/amiga.c); machine B is the gateware Amiga
// built by Verilator, its memory the bench's array of words (laid out as in
// the SDRAM: rtl/amiga/amiga.v), its drive's disk the bench's copy of the
// image (the model's MFM code, model/amiga_disk.c). A slot's word comes as
// late as the machine allows (in the CLK of the commit, a wrong word
// before), the 68000's after PA_LAT CLKs (4; AMIGA_VL_PALAT). After every step of the CPU (as
// m68_step counts them) the two are compared: D0-D7, A0-A6, USP, SSP, SR, the
// prefetch address, IR, and the machine's clock at the end of the step's last
// bus event (when that event has ended in B); at every frame, the two
// pictures, each as it was at the CCK that ended the frame. The first
// difference stops the run. -q: B alone, faster.
//
// Options and script as sim/amiga_run.c; a script's key or mouse action
// reaches B at the machine clock the model has reached when it gets it.
//
// Sources: docs/amiga.md.
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <vector>
#include <deque>
#include "verilated.h"
#ifdef AMIGA_SYS
#include "Vamiga_sys.h"
#include "Vamiga_sys___024root.h"
#include "sdram_model.h"
typedef Vamiga_sys Top;
#define CPU(x) (B->rootp->amiga_sys__DOT__top__DOT__cpu__DOT__##x)
#define AM(x) (B->rootp->amiga_sys__DOT__top__DOT__##x)
static Sdram<Vamiga_sys> sdram(2, 2, 3, 4, 4, 11350);
#else
#include "Vamiga.h"
#include "Vamiga___024root.h"
typedef Vamiga Top;
#define CPU(x) (B->rootp->amiga__DOT__cpu__DOT__##x)
#define AM(x) (B->rootp->amiga__DOT__##x)
#endif
extern "C" {
#include "../model/amiga.h"
}


static amiga_t A;
static Top *B;
static std::vector<uint16_t> mem(1 << 24);
static drive_t dB;                       // B's disk
static uint32_t fb[AM_W * AM_H];         // B's picture as it is drawn
static uint32_t shotB[AM_W * AM_H];      // ... at its last frame's end
static uint32_t ringB[4][AM_W * AM_H];   // ... at the ends of its last four frames (by number, modulo 4)
static long framesB, shot_cd = -1;
static long disp_rows, disp_bad;
static uint64_t ev_started, ev_ended;
static uint64_t ev_end_t[1024];          // the clock each event ended at (by its number, modulo 1024)
static uint64_t steps;

struct pend_t { uint64_t t; int kind; int a, b, c; };   // kind 0 key byte, 1 mouse
static std::deque<pend_t> pend;
// AMIGA_VL_CCK: the chips' state compared at every CCK too (the model's cck_hook, B's commits)
struct cst_t { uint64_t t; int h, v, dmacon, intena, intreq, busy, bx, by, step, cop; uint32_t bpt[4], coppc; int s0pos, s0ctl, s0data, s0datb, s0armed, s0state; uint32_t s0pt;
                int au_st[4], au_req[4], au_len[4], au_per[4], au_dat[4], au_buf[4]; uint32_t au_pt[4]; };
static std::deque<cst_t> csA, csB; static int cck_check, cck_bad; static uint64_t lastBt;
static int dbg_x = -1, dbg_y = -1; static long dbg_f = -1;
// A's picture at the CCK that ends each frame (a step of its 68000 can run on well into the next frame:
// a long wait for a blit), by the frames' own numbers, modulo 4
static uint32_t ringA[4][AM_W * AM_H];
static void hookA(amiga_t *a)
{
    if (a->vpos == 0 && a->hpos == 0) memcpy(ringA[a->frames & 3], a->fb, sizeof ringA[0]);
    if (dbg_f >= 0 && (long)a->frames == dbg_f && a->vpos == dbg_y && (a->hpos == dbg_x / 4 || a->hpos == dbg_x / 4 + 1)) {
        printf("model at v %d h %d (t %llu): vdiw %d diw %04x %04x bplcon0 %04x con2 %04x shift_start %d\n", a->vpos, a->hpos, (unsigned long long)a->t, a->vdiw,
               a->diwstrt, a->diwstop, a->bplcon0, a->bplcon2, a->shift_start);
        for (int n = 0; n < 8; n++) printf("   spr %d pos %04x ctl %04x data %04x datb %04x armed %d state %d\n", n, a->spr[n].pos, a->spr[n].ctl, a->spr[n].data, a->spr[n].datb, a->spr[n].armed, a->spr[n].state);
        printf("   shift %04x %04x old %04x %04x bpldat %04x %04x con1 %04x colours %03x %03x %03x %03x hpos-1 %d\n", a->shift[0], a->shift[1], a->bpldat_old[0], a->bpldat_old[1],
               a->bpldat[0], a->bpldat[1], a->bplcon1, a->color[0], a->color[1], a->color[2], a->color[3], a->hpos - 1);
    }
    if (!cck_check) return;
    cst_t c = { a->t, a->hpos, a->vpos, a->dmacon, a->intena, a->intreq & 0xdff7, a->blt_busy, a->blt_x, a->blt_y, a->blt_step, a->cop_state,
                { a->bltpt[0] & 0x1ffffe, a->bltpt[1] & 0x1ffffe, a->bltpt[2] & 0x1ffffe, a->bltpt[3] & 0x1ffffe }, a->cop_pc & 0x1ffffe,
                a->spr[0].pos, a->spr[0].ctl, a->spr[0].data, a->spr[0].datb, a->spr[0].armed, a->spr[0].state, a->spr[0].pt & 0x1ffffe };
    for (int n = 0; n < 4; n++) {
        c.au_st[n] = a->aud[n].state; c.au_req[n] = a->aud[n].dmareq; c.au_len[n] = a->aud[n].lenctr; c.au_per[n] = a->aud[n].perctr;
        c.au_dat[n] = a->aud[n].dat; c.au_buf[n] = a->aud[n].buf; c.au_pt[n] = a->aud[n].pt & 0x1ffffe;
    }
    csA.push_back(c);
}
static void show_cst(const char *w, const cst_t &c)
{
    printf("  %s t %llu: v %3d h %3d dmacon %04x intena %04x intreq %04x blt %d at %d,%d step %d pt %06x %06x %06x %06x cop %d %06x\n", w,
           (unsigned long long)c.t, c.v, c.h, c.dmacon, c.intena, c.intreq, c.busy, c.bx, c.by, c.step, c.bpt[0], c.bpt[1], c.bpt[2], c.bpt[3], c.cop, c.coppc);
    printf("      sprite 0: pos %04x ctl %04x data %04x datb %04x armed %d state %d pt %06x\n", c.s0pos, c.s0ctl, c.s0data, c.s0datb, c.s0armed, c.s0state, c.s0pt);
    for (int n = 0; n < 4; n++)
        printf("      audio %d: state %d req %d pt %06x lenctr %04x perctr %04x dat %04x buf %04x\n", n, c.au_st[n], c.au_req[n], c.au_pt[n], c.au_len[n], c.au_per[n], c.au_dat[n], c.au_buf[n]);
}
static void cck_compare()
{
    static cst_t prevA;
    while (!csA.empty() && !csB.empty() && !cck_bad) {
        cst_t a = csA.front(), b = csB.front();
        if (a.t < b.t) { csA.pop_front(); continue; }
        if (b.t < a.t) { csB.pop_front(); continue; }
        csA.pop_front(); csB.pop_front();
        auto same = [](const cst_t &x, const cst_t &y) {
            return x.h == y.h && x.v == y.v && x.dmacon == y.dmacon && x.intena == y.intena && x.intreq == y.intreq && x.busy == y.busy &&
                   x.bx == y.bx && x.by == y.by && x.step == y.step && x.cop == y.cop && x.coppc == y.coppc && !memcmp(x.bpt, y.bpt, sizeof x.bpt) &&
                   x.s0pos == y.s0pos && x.s0ctl == y.s0ctl && x.s0data == y.s0data && x.s0datb == y.s0datb && x.s0armed == y.s0armed &&
                   x.s0state == y.s0state && x.s0pt == y.s0pt && !memcmp(x.au_st, y.au_st, sizeof x.au_st) && !memcmp(x.au_req, y.au_req, sizeof x.au_req) &&
                   !memcmp(x.au_len, y.au_len, sizeof x.au_len) && !memcmp(x.au_per, y.au_per, sizeof x.au_per) && !memcmp(x.au_dat, y.au_dat, sizeof x.au_dat) &&
                   !memcmp(x.au_buf, y.au_buf, sizeof x.au_buf) && !memcmp(x.au_pt, y.au_pt, sizeof x.au_pt);
        };
        if (!same(a, b)) { printf("the chips differ at clock %llu:\n", (unsigned long long)a.t); show_cst("before", prevA); show_cst("model", a); show_cst("gate ", b); cck_bad = 1; }
        prevA = a;
    }
}
static int pa_lat = 4, pa_left = -1, pb_left = -1; static uint16_t pa_word, pb_word;
static void wr16(uint32_t a, uint16_t d, int be) { uint16_t &m = mem[a & 0xffffff]; if (be & 2) m = (m & 0x00ff) | (d & 0xff00); if (be & 1) m = (m & 0xff00) | (d & 0x00ff); }

// a pixel as Denise gives it, {half-brite, colour register}, as the model's picture has it (0xRRGGBB)
static uint32_t rgb13(uint32_t p)
{
    uint32_t c = (p >> 8 & 15) * 0x110000 + (p >> 4 & 15) * 0x1100 + (p & 15) * 0x11;
    return (p & 0x1000) ? (c >> 1) & 0x7f7f7f : c;
}
static uint16_t rd16(uint32_t a) { return mem[a & 0xffffff]; }

// one CLK of B, then its requests answered for the next
// the CD drive's answers, as the I/O processor gives them (model/atapi.c on the ISO, a word a CLK into the drive's
// buffer, then the result)
static atapi_t cdB; static int cd_left = -1, cd_n; static uint8_t cd_buf[2048]; static uint32_t cd_res;
static int iso_rd(void *ctx, uint32_t lba, uint8_t *buf)
{
    FILE *f = (FILE *)ctx;
    return fseek(f, (long)lba * 2048, SEEK_SET) || fread(buf, 1, 2048, f) != 2048 ? -1 : 0;
}
static void cd_iop()
{
    B->io_bwe = 0; B->io_done = 0;
    if (cd_left < 0) {
        if (!B->io_req) return;
        int kind = B->io_kind, n = 0, key = 0, err = 0;
        if (kind == 2) { atapi_identify(cd_buf); n = 512; }
        else {
            if (kind == 0) {
                uint8_t pkt[12];
                for (int i = 0; i < 12; i++) pkt[i] = (uint8_t)(B->io_pkt[2 - i / 4] >> (24 - 8 * (i % 4)));
                key = atapi_packet(&cdB, pkt);
            }
            if (!key && cdB.total) {
                int lim = B->io_limit ? B->io_limit : 0xfffe;
                if (lim > 2048) lim = 2048;
                n = atapi_block(&cdB, cd_buf, cdB.reading ? 2048 : (lim & ~1));
                if (n < 0) { err = 1; key = cdB.sense_key; n = 0; }
            }
        }
        cd_n = (n + 1) / 2; cd_left = cd_n;
        cd_res = (uint32_t)err << 19 | (cdB.total != 0) << 18 | cdB.reading << 17 | (uint32_t)(key & 15) << 12 | (uint32_t)(kind == 2 ? 0 : n);
        B->io_ba = 0;
    }
    if (cd_left > 0) {
        int i = cd_n - cd_left;
        B->io_ba = i; B->io_bd = cd_buf[2 * i] << 8 | cd_buf[2 * i + 1]; B->io_bwe = 1;
        cd_left--;
    } else { B->io_res = cd_res; B->io_done = 1; cd_left = -1; }
}

static void clk1()
{
    // the script's actions, at the clock the model had
    B->kb_push = 0; B->ms_v = 0;
    if (B->ide_en) cd_iop();
#ifndef AMIGA_SYS
    B->cqv = 0;
    if (pa_left > 0 && --pa_left == 0) { B->cq = pa_word; B->cqv = 1; pa_left = -1; }
    if (pb_left > 0 && --pb_left == 0) { B->pb_q = pb_word; pb_left = -1; }
#endif
    if (!pend.empty() && B->t >= pend.front().t) {
        pend_t p = pend.front(); pend.pop_front();
        if (p.kind == 0) { B->kb_push = 1; B->kb_byte = p.a; }
        else { B->ms_v = 1; B->ms_dx = p.a; B->ms_dy = p.b; B->ms_btn = p.c; }
    }
#ifdef AMIGA_SYS
    // two MCLKs: the first rises with CLK
    B->sd_dq_i = sdram.dq(); B->mclk = 1; B->clk = 1; B->eval();
    sdram.step(B); B->sd_dq_i = sdram.dq_fall(); B->mclk = 0; B->eval();
#else
    B->clk = 0; B->eval();
    B->clk = 1; B->eval();
#endif
    if (CPU(ev_end)) { ev_ended++; ev_end_t[ev_ended & 1023] = B->t; }
    if (CPU(ev_start)) ev_started++;
#ifndef AMIGA_SYS
    static long long trace_t = getenv("AMIGA_VL_TRACE") ? atoll(getenv("AMIGA_VL_TRACE")) : -1;
    if (trace_t >= 0 && (long long)B->t >= trace_t && (B->pa_req || (B->pb_req && B->pb_x)))
        printf("  t %llu: %s %06x %04x\n", (unsigned long long)B->t, B->pa_req ? "ROM" : B->pb_we ? "write" : "read", B->pa_req ? (unsigned)B->pa_a : (unsigned)B->pb_a,
               B->pa_req ? rd16(B->pa_a) : B->pb_we ? B->pb_wd : rd16(B->pb_a));
    if (B->pa_req && B->pa_we) wr16(B->pa_a, B->pa_wd, B->pa_be);
    else if (B->pa_req) { pa_word = rd16(B->pa_a); pa_left = pa_lat; B->cq = 0xdead; }
    if (B->pb_req) {
        uint32_t a = B->pb_a;
        if (B->pb_we) wr16(a, B->pb_wd, B->pb_be);
        else if (B->pb_x) { pa_word = rd16(a); pa_left = pa_lat; B->cq = 0xdead; }
        else { pb_word = rd16(a); pb_left = 6; B->pb_q = 0xbeef; }
    }
#endif
    if (B->dk_req) {
        dB.cyl = B->dk_track >> 1; dB.side = B->dk_track & 1; dB.motor = 1;
        B->dk_q = disk_read_word(&dB, B->dk_rpos);
    }
    if (B->dk_we) {
        dB.cyl = B->dk_track >> 1; dB.side = B->dk_track & 1; dB.motor = 1;
        disk_write_word(&dB, B->dk_pos, B->dk_wd);
        dB.dirty = 1;
    }
    if (cck_check && B->t != lastBt && !(B->t & 1)) {
        cst_t c = { B->t, AM(hpos), AM(vpos), AM(dmacon), AM(intena), AM(intreq) & 0xdff7, AM(blt_busy), AM(blt_x), AM(blt_y), AM(blt_step), AM(cop_state),
                    { AM(bltpt)[0] & 0x1ffffe, AM(bltpt)[1] & 0x1ffffe, AM(bltpt)[2] & 0x1ffffe, AM(bltpt)[3] & 0x1ffffe }, AM(cop_pc) & 0x1ffffe,
                    AM(spr_pos)[0], AM(spr_ctl)[0], AM(spr_data)[0], AM(spr_datb)[0], (int)(AM(spr_armed) & 1), AM(spr_state)[0], AM(spr_pt)[0] & 0x1ffffe };
        for (int n = 0; n < 4; n++) {
            c.au_st[n] = AM(aud_state)[n]; c.au_req[n] = AM(aud_req) >> n & 1; c.au_len[n] = AM(aud_lenctr)[n]; c.au_per[n] = AM(aud_perctr)[n];
            c.au_dat[n] = AM(aud_dat)[n]; c.au_buf[n] = AM(aud_buf)[n]; c.au_pt[n] = AM(aud_pt)[n] & 0x1ffffe;
        }
        csB.push_back(c);
    }
    lastBt = B->t;
    if (dbg_f >= 0 && B->px_en && B->px_x == dbg_x && B->px_y == dbg_y && framesB == dbg_f) {
        printf("gate  at v %d x %d (t %llu): vdiw %d diw %04x %04x bplcon0 %04x con2 %04x dn_start %d valid %d colour %06x\n", (int)B->px_y, (int)B->px_x,
               (unsigned long long)B->t, (int)AM(vdiw), (int)AM(d_diwstrt), (int)AM(d_diwstop), (int)AM(d_bplcon0), (int)AM(d_bplcon2), (int)AM(dn_start),
               (int)AM(dn_valid), (unsigned)B->px_c);
        for (int n = 0; n < 8; n++) printf("   spr %d pos %04x ctl %04x data %04x datb %04x armed %d\n", n, (int)AM(d_spos)[n], (int)AM(d_sctl)[n], (int)AM(d_sdata)[n],
                                           (int)AM(d_sdatb)[n], (int)((AM(d_armed) >> n) & 1));
        printf("   shift %04x %04x old %04x %04x con1 %04x colours %03x %03x %03x %03x\n", (int)AM(d_shift)[0], (int)AM(d_shift)[1], (int)AM(d_shold)[0], (int)AM(d_shold)[1],
               (int)AM(d_bplcon1), (int)AM(d_color)[0], (int)AM(d_color)[1], (int)AM(d_color)[2], (int)AM(d_color)[3]);
    }
    if (B->px_en && B->px_x < AM_W && B->px_y < AM_H) fb[B->px_y * AM_W + B->px_x] = rgb13(B->px_c);
    if (shot_cd > 0 && --shot_cd == 0) { memcpy(shotB, fb, sizeof fb); framesB++; memcpy(ringB[framesB & 3], fb, sizeof fb); shot_cd = -1; }
    if (B->frame) shot_cd = 6;          // the frame's last four pixels come in the four CLKs after the next but one
#ifdef AMIGA_SYS
    // the display: each shown line against the line of B's picture it shows (28 + row / 2; x from 218)
    {
        static int row = -1, col, vs_prev = 1, de_prev; static uint32_t line[1024];
        if (!B->dv_vs && vs_prev) row = -1;                      // a frame's sync begins
        vs_prev = B->dv_vs;
        if (B->dv_de) { if (!de_prev) { row++; col = 0; } if (col < 1024) line[col++] = B->dv_r << 16 | B->dv_g << 8 | B->dv_b; }
        else if (de_prev && row >= 0 && row < 576) {
            disp_rows++;
            // the line shown: 28 + row / 2 (black past the frame's last line, 312), x from 218 (black past 907)
            static uint32_t src[720];
            int ln = 28 + row / 2;
            for (int x = 0; x < 720; x++) src[x] = ln < 313 && 218 + x < AM_W ? fb[ln * AM_W + 218 + x] : 0;
            if (col != 720 || memcmp(line, src, 720 * 4)) {
                if (disp_bad++ < 3) {
                    int x = 0; while (x < col && x < 720 && line[x] == src[x]) x++;
                    printf("the display's row %d (line %d) differs from the picture: %d shown, first at %d: %06x, the picture %06x\n", row, ln, col, x,
                           line[x], src[x]);
                }
            }
        }
        de_prev = B->dv_de;
    }
    B->sd_dq_i = sdram.dq(); B->mclk = 1; B->clk = 0; B->eval();
    sdram.step(B); B->sd_dq_i = sdram.dq_fall(); B->mclk = 0; B->eval();
#endif
}

static int step_b()
{
    static int dbg = getenv("AMIGA_VL_DBG") != 0;
    for (long i = 0; i < 400000000; i++) {
        clk1(); if (B->cpu_boundary) { steps++; return 0; }
#ifdef AMIGA_SYS
        static int shown;
        if (dbg && B->rootp->amiga_sys__DOT__commit && shown++ < 3) printf("  a commit with j %d\n", (int)B->rootp->amiga_sys__DOT__jpos);
        if (dbg && i % 20000 == 0) printf("  clk %ld: running %d ready %d phase_err %d t %llu pc %06x\n", i, B->running, B->mem_ready, B->phase_err,
                                         (unsigned long long)B->t, (unsigned)CPU(AU));
#endif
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
static void show_chips()
{
    printf("  chips  model: v %3d h %3d dmacon %04x intena %04x intreq %04x cop %d pc %06x blt %d\n", A.vpos, A.hpos, A.dmacon, A.intena,
           A.intreq, A.cop_state, A.cop_pc, A.blt_busy);
    printf("      gateware: v %3d h %3d dmacon %04x intena %04x intreq %04x cop %d pc %06x blt %d\n", (int)AM(vpos), (int)AM(hpos), (int)AM(dmacon),
           (int)AM(intena), (int)AM(intreq), (int)AM(cop_state), (unsigned)AM(cop_pc), (int)AM(blt_busy));
}

// the clock at a step's end: checked once the event in progress at the boundary has ended in B
struct tcheck_t { long step; uint64_t t, ev; };
static std::deque<tcheck_t> tq;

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
    int bad = A.cpu.ir != CPU(IR);
    for (int i = 0; i < 19; i++) if (ra[i] != rb[i]) bad = 1;
    if (cck_check) { cck_compare(); if (cck_bad) { show_hist(); return 1; } }
    tq.push_back({ step, A.t, ev_started });
    while (!tq.empty() && tq.front().ev <= ev_ended) {
        tcheck_t c = tq.front(); tq.pop_front();
        uint64_t tb = ev_end_t[c.ev & 1023];
        if (c.ev == 0) continue;
        if (tb != c.t) {
            printf("step %ld: the clocks differ at the step's end: model %llu, gateware %llu (now at step %ld)\n", c.step,
                   (unsigned long long)c.t, (unsigned long long)tb, step);
            show_hist(); show_chips();
            return 1;
        }
    }
    if (!bad) return 0;
    printf("step %ld: the two differ (frame %llu, clock %llu)\n", step, (unsigned long long)A.frames, (unsigned long long)A.t);
    printf("  %-4s %8s %8s\n", "", "model", "gateware");
    for (int i = 0; i < 19; i++) printf("  %-4s %08x %08x%s\n", nm[i], ra[i], rb[i], ra[i] != rb[i] ? "  <" : "");
    printf("  ir   %8x %8x%s\n", A.cpu.ir, (unsigned)CPU(IR), A.cpu.ir != CPU(IR) ? "  <" : "");
    show_hist(); show_chips();
    return 1;
}

static int save_ppm(const char *path, const uint32_t *p)
{
    FILE *f = fopen(path, "wb");
    if (!f) { perror(path); return -1; }
    fprintf(f, "P6\n%d %d\n255\n", AM_W, AM_H);
    for (int i = 0; i < AM_W * AM_H; i++) { uint32_t c = p[i]; fputc(c >> 16, f); fputc(c >> 8, f); fputc(c, f); }
    fclose(f);
    return 0;
}

struct act_t { long frame; char what[16]; char arg[256]; int a, b, c; };
static uint8_t key_byte(int code, int down)
{
    uint8_t v = (code & 0x7f) | (down ? 0 : 0x80);
    return ~(uint8_t)((v << 1) | (v >> 7));
}

int main(int argc, char **argv)
{
    amiga_config_t cfg; memset(&cfg, 0, sizeof cfg);
    cfg.chip_kb = 512; cfg.slow_kb = 512;
    long frames = 100; const char *out = 0, *script = 0, *adf = 0, *iso = 0; int quick = 0;
    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "-r") && i + 1 < argc) cfg.rom = argv[++i];
        else if (!strcmp(argv[i], "-x") && i + 1 < argc) cfg.ext = argv[++i];
        else if (!strcmp(argv[i], "-a") && i + 1 < argc) adf = argv[++i];
        else if (!strcmp(argv[i], "-c") && i + 1 < argc) cfg.chip_kb = atoi(argv[++i]);
        else if (!strcmp(argv[i], "-w") && i + 1 < argc) cfg.slow_kb = atoi(argv[++i]);
        else if (!strcmp(argv[i], "-f") && i + 1 < argc) cfg.fast_kb = atoi(argv[++i]);
        else if (!strcmp(argv[i], "-n") && i + 1 < argc) frames = atol(argv[++i]);
        else if (!strcmp(argv[i], "-o") && i + 1 < argc) out = argv[++i];
        else if (!strcmp(argv[i], "-s") && i + 1 < argc) script = argv[++i];
        else if (!strcmp(argv[i], "-q")) quick = 1;
        else if (!strcmp(argv[i], "-i") && i + 1 < argc) { iso = argv[++i]; cfg.ide = 1; }
        else if (argv[i][0] == '+') continue;
        else { fprintf(stderr, "usage: see the comment at the top of sim/amiga_vl.cpp\n"); return 2; }
    }
    if (!cfg.rom) { fprintf(stderr, "amiga_vl: no ROM (-r)\n"); return 2; }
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
            else if (!strcmp(a->what, "key")) sscanf(rest, "%x %d", &a->a, &a->b);
            else if (!strcmp(a->what, "mouse")) sscanf(rest, "%d %d %d", &a->a, &a->b, &a->c);
            else sscanf(rest, "%d %d %x", &a->a, &a->b, &a->c);
            nacts++;
        }
        fclose(f);
    }
    // A (the model also gives B its ROM images, as it read them)
    if (amiga_init(&A, &cfg)) { fprintf(stderr, "amiga_vl: cannot start (ROM %s)\n", cfg.rom); return 2; }
    if (adf && disk_insert(&A.df0, adf)) { fprintf(stderr, "amiga_vl: cannot read %s\n", adf); return 2; }
    if (adf && disk_insert(&dB, adf)) { fprintf(stderr, "amiga_vl: cannot read %s\n", adf); return 2; }
    if (iso) {
        if (ide_insert(&A, iso)) { fprintf(stderr, "amiga_vl: cannot read %s\n", iso); return 2; }
        FILE *f = fopen(iso, "rb"); fseek(f, 0, SEEK_END);
        cdB.sectors = (uint32_t)(ftell(f) / 2048); cdB.ctx = f; cdB.read_sector = iso_rd;
    }
#ifdef AMIGA_SYS
    std::vector<uint16_t> &mem = sdram.mem;
    std::fill(mem.begin(), mem.end(), 0);           // the model's RAM starts as zeros
#endif
    for (uint32_t i = 0; i < A.rom_size; i += 2) mem[0x800000 + i / 2] = A.rom[i] << 8 | A.rom[i + 1];
    if (A.has_ext) for (uint32_t i = 0; i < sizeof A.ext; i += 2) mem[0x840000 + i / 2] = A.ext[i] << 8 | A.ext[i + 1];
    A.cck_hook = hookA;
    if (getenv("AMIGA_VL_PIX")) sscanf(getenv("AMIGA_VL_PIX"), "%ld,%d,%d", &dbg_f, &dbg_x, &dbg_y);
    if (getenv("AMIGA_VL_CCK")) cck_check = 1;
    if (getenv("AMIGA_VL_PALAT")) pa_lat = atoi(getenv("AMIGA_VL_PALAT"));
    Verilated::commandArgs(argc, argv);
    B = new Top;
    B->chip_mask = cfg.chip_kb * 1024 - 1; B->slow_sz = cfg.slow_kb / 512; B->fast_en = cfg.fast_kb != 0; B->ext_en = A.has_ext; B->rom_mask = A.rom_size - 1;
    B->dk_present = dB.present; B->dk_wprot = dB.wprot;
    B->ide_en = cfg.ide; B->io_bwe = 0; B->io_done = 0;
    B->rst = 1;
#ifdef AMIGA_SYS
    B->hold = 1; B->i_req = 0; B->ov_show = 0; B->ov_on = 0; B->ov_hl = 0;
    for (int i = 0; i < 8; i++) clk1();
    B->rst = 0;
    for (long i = 0; i < 100000 && !B->mem_ready; i++) clk1();
    if (!B->mem_ready) { printf("the SDRAM did not start\n"); return 1; }
    B->hold = 0;
#else
    for (int i = 0; i < 8; i++) clk1();
    B->rst = 0;
#endif
    clock_t t0 = clock();
    int fails = 0; long step = 0;
    static uint32_t shotA[AM_W * AM_H];
    if (step_b()) { printf("the gateware did not come out of reset\n"); return 1; }
    if (!quick && compare(0)) return 1;
    // A's frame whose picture waits for B's, by the frames' own numbers (A.frames): a step of the 68000 can
    // take in more than one frame's end (a long blit that shuts it out), where frame_done, which the
    // script's numbers count, comes once
    long pending = 0, pending_fr = 0;
    auto frame_actions = [&](long fr, int inputs, int outputs) {
        for (int i = 0; i < nacts; i++) {
            if (acts[i].frame != fr) continue;
            act_t *a = &acts[i];
            uint64_t when = quick ? B->t : A.t;
            if (inputs && !strcmp(a->what, "key")) { if (!quick) amiga_key(&A, a->a, a->b); pend.push_back({ when, 0, key_byte(a->a, a->b), 0, 0 }); }
            else if (inputs && !strcmp(a->what, "mouse")) { if (!quick) amiga_mouse(&A, a->a, a->b, a->c); pend.push_back({ when, 1, a->a & 255, a->b & 255, a->c }); }
            else if (outputs && !strcmp(a->what, "shot")) { save_ppm(a->arg, shotB); printf("frame %ld: %s\n", fr, a->arg); }
            else if (outputs && !strcmp(a->what, "expect")) {
                uint32_t c = shotB[a->b * AM_W + a->a];
                int ok = c == (uint32_t)a->c;
                printf("frame %ld: pixel %d,%d is %06x: %s\n", fr, a->a, a->b, c, ok ? "ok" : "WRONG");
                if (!ok) fails++;
            }
        }
    };
    auto frame_check = [&]() {
        if (!pending || framesB < pending) return 0;
        long fr = pending_fr; uint32_t *pb = ringB[pending & 3];
        if (framesB - pending > 3) { printf("frame %ld: the gateware's picture is gone\n", fr); return 1; }
        memcpy(shotB, pb, sizeof shotB);
        memcpy(shotA, ringA[pending & 3], sizeof shotA);
        pending = 0;
        if (memcmp(shotA, shotB, sizeof shotA)) {
            int y0 = -1, x0 = -1;
            for (int y = 0; y < AM_H && y0 < 0; y++) for (int x = 0; x < AM_W; x++) if (shotA[y * AM_W + x] != shotB[y * AM_W + x]) { y0 = y; x0 = x; break; }
            printf("frame %ld: the pictures differ, first at %d,%d: model %06x, gateware %06x\n", fr, x0, y0, shotA[y0 * AM_W + x0], shotB[y0 * AM_W + x0]);
            save_ppm("build/amiga_vl_model.ppm", shotA); save_ppm("build/amiga_vl_gate.ppm", shotB);
            return 1;
        }
        frame_actions(fr, 0, 1);
        return 0;
    };
    for (long fr = 1; fr <= frames && !fails; fr++) {
        if (quick) {
            while (framesB < fr) if (step_b()) { printf("the gateware hung\n"); return 1; }
            frame_actions(fr, 1, 1);
        } else {
            A.frame_done = 0;
            while (!A.frame_done) {
                amiga_step(&A); step++;
                if (step_b()) { printf("the gateware hung at step %ld\n", step); return 1; }
                if (compare(step)) { fails++; break; }
                remember(step);
                if (frame_check()) { fails++; break; }
            }
            if (fails) break;
            pending = A.frames; pending_fr = fr;
#ifndef AMIGA_SYS
            // chip RAM, the two machines' (B may be a few clocks behind: a difference that stays is the one to look at)
            {
                static int reported;
                long nd = 0; uint32_t first = 0;
                for (uint32_t w = 0; w < (uint32_t)A.cfg.chip_kb * 512; w++) {
                    uint16_t va = A.chip[2 * w] << 8 | A.chip[2 * w + 1];
                    if (va != mem[w]) { if (!nd) first = w; nd++; }
                }
                if (nd && reported++ < 4) printf("frame %ld: chip RAM differs in %ld words, first at %06x: model %04x, gateware %04x\n", fr, nd, first * 2,
                                                 A.chip[2 * first] << 8 | A.chip[2 * first + 1], mem[first]);
            }
#endif
            frame_actions(fr, 1, 0);
            if (frame_check()) { fails++; break; }
        }
        if (fr % 50 == 0) { printf("frame %ld: %llu steps, pc %06x\n", fr, (unsigned long long)steps, (unsigned)CPU(AU)); fflush(stdout); }
        if (B->cpu_halted) { printf("frame %ld: the gateware 68000 has halted (double fault)\n", fr); fails++; break; }
    }
    if (!fails && pending) {
        for (long i = 0; i < 100000 && framesB < pending; i++) clk1();
        if (frame_check()) fails++;
    }
#ifdef AMIGA_SYS
    printf("SDRAM: %ld writes, %ld reads, %ld refreshes, the longest gap %.2f us; %ld errors; the phases %s\n", sdram.writes, sdram.reads,
           sdram.refs, sdram.max_ref_gap * 0.01762, sdram.errors, B->phase_err ? "OUT OF STEP" : "in step");
    printf("display: %ld rows shown, %ld unlike the picture\n", disp_rows, disp_bad);
    // 8192 refreshes in 64 ms: one owed every 443 MCLKs since the part was set up (a few may wait)
    long owed = (sdram.t - sdram.first_cmd) / 443 - 16;
    if (sdram.refs < owed) printf("SDRAM: %ld refreshes, fewer than the %ld owed\n", sdram.refs, owed);
    if (sdram.errors || B->phase_err || sdram.refs < owed || disp_bad) fails++;
#endif
    double secs = (double)(clock() - t0) / CLOCKS_PER_SEC;
    printf("%llu steps, %.1f s of Amiga time, in %.1f s; %s\n", (unsigned long long)steps, (double)B->t / 7093790.0, secs,
           fails ? "FAILED" : quick ? "ran" : "the same throughout");
    if (out) save_ppm(out, shotB);
    delete B;
    return fails ? 1 : 0;
}
