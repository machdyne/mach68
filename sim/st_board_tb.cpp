// mach68 -- the ST as a system (boards/st/st_board.v) from power-on, in
// Verilator: the I/O processor's firmware (shell/fw/st_main.c) finds the ROM
// and the disk images on a card, loads the ROM into the SDRAM, lets the
// machine go and serves its floppy; the picture is taken from the display's
// pins (before the DVI encoder) as a monitor would put it together.
//
//   st_board_tb card.img [-n frames] [-s script] [-o last.ppm]
//
// Frames are the display's (between two vertical syncs), counted from the
// one in which the machine starts. The script's lines: "N expect x y rrggbb"
// (a pixel of the picture at frame N), "N shot file.ppm". The card is a
// model of an SD card in SPI mode (sim/sdcard_model.h), the SDRAM the one of
// sim/sdram_model.h with its timing rules. No USB devices: the I/O
// processor is built without its USB host here (USB_HOST=0).
// Sources: none but our own code.
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cstdint>
#include <ctime>
#include <vector>
#include "Vst_board.h"
#include "Vst_board___024root.h"
#include "sdcard_model.h"
#ifdef ST_DDR3
// MEM_DDR3: the memory is DDR3 (rtl/st/st_sysd.v), with sim/ddr3_phy_model.v as Zeitlos's PHY and the
// DRAM; the firmware trains it (the model has one right setting) and loads the ROM the slow way
#define MEMG(x) R->st_board__DOT__ddr__DOT__st__DOT__##x
#else
#include "sdram_model.h"
#define MEMG(x) R->st_board__DOT__sdram__DOT__st__DOT__##x
#endif

static Vst_board *top;
#ifndef ST_DDR3
static Sdram<Vst_board> sdram;
#endif
static Card<Vst_board> card;
static long clk;

// the display
enum { W = 640, H = 400 };
static uint32_t scr[W * H];
static int sx, sy = -1, de_p, vs_p, hs_p, hcnt, hlen, lines, flines, bad;
static long dframes;
static int counting;        // from the machine's third frame: before, the display changes from its own lines to the machine's
static void display()
{
    // the frame's shape from its lines' length (docs/display.md): the shown width and lines, the picture's place
    int ha = hlen == 896 ? 747 : hlen == 784 ? 640 : 711, va = hlen == 896 ? 576 : 480;
    int px0 = (ha - W) / 2, py0 = (va - H) / 2;
    if (!top->vvs && vs_p) {
        if (sy >= 0 && sy != va && counting) bad++;
        dframes++; flines = lines; lines = 0; sy = -1;
    }
    if (!top->vhs && hs_p) { hlen = hcnt; hcnt = 0; lines++; }
    hcnt++;
    if (top->vde) {
        if (sy < 0) sy = 0;
        int x = sx - px0, y = sy - py0;
        if (x >= 0 && x < W && y >= 0 && y < H) scr[y * W + x] = (top->vr << 16) | (top->vg << 8) | top->vb;
        sx++;
    } else if (de_p) { if (sx != ha && counting) bad++; sy++; sx = 0; }
    de_p = top->vde; hs_p = top->vhs; vs_p = top->vvs;
}
static void save_ppm(const char *name)
{
    FILE *f = fopen(name, "wb"); if (!f) return;
    fprintf(f, "P6\n%d %d\n255\n", W, H);
    for (int i = 0; i < W * H; i++) { fputc(scr[i] >> 16, f); fputc(scr[i] >> 8, f); fputc(scr[i], f); }
    fclose(f);
}

static long floppies, hold_clocks;
static void tick()
{
#ifdef ST_DDR3
    for (int q = 0; q < 4; q++) {
        top->pclk = q < 2; top->dclk = (q & 1) == 0; top->eclk = !top->eclk;
        top->eval();
        if (q == 0) card.step();
    }
#else
    top->sd_dq_i = sdram.dq();
    top->pclk = 1; top->eval();
    sdram.step(top); card.step();
    top->sd_dq_i = sdram.dq_fall();
    top->pclk = 0; top->eval();
#endif
    // the display's clock: 7 of its cycles in 8 of the ST's
    static int vacc;
    if ((vacc += 7) >= 8) { vacc -= 8; top->vclk = 1; top->eval(); top->vclk = 0; top->eval(); display(); }
    auto *R = top->rootp;
    if (R->st_board__DOT__hreq) floppies++;
    if (MEMG(hwait)) hold_clocks++;
    clk++;
}

struct act_t { long frame; char what[16]; char arg[256]; int a, b; unsigned c; };

int main(int argc, char **argv)
{
    if (argc < 2) { fprintf(stderr, "st_board_tb card.img [-n frames] [-s script] [-o last.ppm]\n"); return 2; }
    long frames = 100; const char *script = 0, *out = 0;
    for (int i = 2; i < argc; i++) {
        if (!strcmp(argv[i], "-n") && i + 1 < argc) frames = atol(argv[++i]);
        else if (!strcmp(argv[i], "-s") && i + 1 < argc) script = argv[++i];
        else if (!strcmp(argv[i], "-o") && i + 1 < argc) out = argv[++i];
        else { fprintf(stderr, "st_board_tb: %s?\n", argv[i]); return 2; }
    }
    FILE *f = fopen(argv[1], "rb"); if (!f) { perror(argv[1]); return 2; }
    fseek(f, 0, SEEK_END); long csz = ftell(f); fseek(f, 0, SEEK_SET);
    card.img.resize(csz); if (fread(card.img.data(), 1, csz, f) != (size_t)csz) return 2; fclose(f);
    std::vector<act_t> acts;
    if (script) {
        FILE *s = fopen(script, "r"); if (!s) { perror(script); return 2; }
        char line[512];
        while (fgets(line, sizeof line, s)) {
            if (line[0] == '#' || line[0] == '\n') continue;
            act_t a = {}; if (sscanf(line, "%ld %15s", &a.frame, a.what) < 2) continue;
            if (!strcmp(a.what, "expect")) sscanf(line, "%*ld %*s %d %d %x", &a.a, &a.b, &a.c);
            else if (!strcmp(a.what, "shot")) sscanf(line, "%*ld %*s %255s", a.arg);
            else continue;
            acts.push_back(a);
        }
        fclose(s);
    }
#ifndef ST_DDR3
    std::fill(sdram.mem.begin(), sdram.mem.end(), 0);
#endif

    top = new Vst_board;
    card.top = top;
    top->pclk = 0; top->bclk = 0; top->locked = 1; top->menu_key = 0; top->clk48 = 0; top->sd_miso = 1;
#ifdef ST_DDR3
    top->d_locked = 1; top->phy_ready = 1; top->ddrdel = 0; top->d_pause = 0; top->phy_rst = 0;
#endif
    top->eval();
    clock_t t0 = clock();
    int fails = 0;
    // power-on to the machine's start
    while (!top->running) {
        tick();
        if (clk > 32084988L * 5) { printf("the machine did not start in 5 s (%ld blocks read from the card)\n", card.blocks); return 1; }
    }
    printf("the machine starts %.1f ms after power-on, %ld blocks read from the card\n", clk / 32084.988, card.blocks);
#ifdef ST_DDR3
    // the training holds refreshes back on purpose: count nine owed from the machine's start
    unsigned held0 = top->rootp->st_board__DOT__ddr__DOT__st__DOT__dram__DOT__phy__DOT__ref_held;
    top->rootp->st_board__DOT__ddr__DOT__st__DOT__dram__DOT__phy__DOT__max_debt = 0;
#endif
    long f0 = dframes;
    for (long fr = 1; fr <= frames; fr++) {
        while (dframes - f0 < fr) tick();
        if (fr == 3) counting = 1;
        for (auto &a : acts) {
            if (a.frame != fr) continue;
            if (!strcmp(a.what, "shot")) { save_ppm(a.arg); printf("frame %ld: %s\n", fr, a.arg); }
            else {
                uint32_t c = scr[a.b * W + a.a];
                printf("frame %ld: pixel %d,%d is %06x: %s\n", fr, a.a, a.b, c, c == a.c ? "ok" : "WRONG");
                if (c != a.c) fails++;
            }
        }
        if (fr % 100 == 0) { printf("frame %ld: %ld floppy requests, the 68000 held %.1f ms for them\n", fr, floppies, hold_clocks / 32084.988); fflush(stdout); }
    }
    if (out) save_ppm(out);
    auto *R = top->rootp;
    printf("display: %ld frames, %d lines of %d clocks the last; %d timing faults\n", dframes, flines, hlen, bad);
#ifdef ST_DDR3
#define PHYM(x) R->st_board__DOT__ddr__DOT__st__DOT__dram__DOT__phy__DOT__##x
    printf("DDR3: %u writes, %u reads, %u refreshes (at most %u owed since the start, %u times nine), %u errors; engine late %d; card: %ld blocks read, %ld errors\n",
           PHYM(writes), PHYM(reads), PHYM(refreshes), PHYM(max_debt), PHYM(ref_held) - held0, PHYM(errors), (int)top->mem_late, card.blocks, card.errors);
    if (bad || PHYM(errors) || top->mem_late || PHYM(ref_held) != held0 || card.errors) fails++;
#else
    printf("SDRAM: %ld writes, %ld reads, %ld refreshes (longest gap %.2f us), %ld errors; card: %ld blocks read, %ld errors\n",
           sdram.writes, sdram.reads, sdram.refs, sdram.max_ref_gap * 0.03117, sdram.errors, card.blocks, card.errors);
    if (bad || sdram.errors || card.errors) fails++;
#endif
    if (MEMG(phase_err)) { printf("the ST's memory periods are not its memory's\n"); fails++; }
    printf("%.1f s of board time in %.0f s; %s\n", clk / 32084988.0, (double)(clock() - t0) / CLOCKS_PER_SEC, fails ? "FAILED" : "passed");
    return fails ? 1 : 0;
}
