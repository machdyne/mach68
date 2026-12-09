// mach68 -- the Amiga as a system (boards/amiga/amiga_board.v) from power-on,
// in Verilator: the I/O processor's firmware (shell/fw/amiga_main.c) finds the
// ROMs and DF0's disk on a card, loads them into the SDRAM, lets the machine
// go and keeps DF0's track; the picture is taken from the display's pins
// (before the DVI encoder) as a monitor would put it together.
//
//   amiga_board_tb card.img [-n frames] [-s script] [-o last.ppm]
//
// Frames are the display's (between two vertical syncs), counted from the
// one in which the machine starts. The script's lines: "N expect x y rrggbb"
// (a pixel, in the model's picture's places: hires x, line y; shown at
// column x - 218, rows 2 (y - 28) and the one after), "N shot file.ppm"
// (the shown 720 x 576). The card is a model of an SD card in SPI mode
// (sim/sdcard_model.h), the SDRAM the one of sim/sdram_model.h with its
// timing rules at twice the machine's clock. No USB devices: the I/O
// processor is built without its USB host here (USB_HOST=0).
// Sources: none but our own code.
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cstdint>
#include <ctime>
#include <vector>
#include "Vamiga_board.h"
#include "Vamiga_board___024root.h"
#include "sdcard_model.h"
#include "sdram_model.h"

static Vamiga_board *top;
static Sdram<Vamiga_board> sdram(2, 2, 3, 4, 4, 11350);
static Card<Vamiga_board> card;
static long clk;

// the display
enum { W = 720, H = 576 };
static uint32_t scr[W * H];
static int sx, sy = -1, de_p, vs_p, hs_p, hcnt, hlen, lines, flines, bad;
static long dframes;
static int counting;
static void display()
{
    if (!top->vvs && vs_p) {
        if (sy >= 0 && sy != H && counting) bad++;
        dframes++; flines = lines; lines = 0; sy = -1;
    }
    if (!top->vhs && hs_p) { hlen = hcnt; hcnt = 0; lines++; }
    hcnt++;
    if (top->vde) {
        if (sy < 0) sy = 0;
        if (sx < W && sy < H) scr[sy * W + sx] = (top->vr << 16) | (top->vg << 8) | top->vb;
        sx++;
    } else if (de_p) { if (sx != W && counting) bad++; sy++; sx = 0; }
    de_p = top->vde; hs_p = top->vhs; vs_p = top->vvs;
}
static void save_ppm(const char *name)
{
    FILE *f = fopen(name, "wb"); if (!f) return;
    fprintf(f, "P6\n%d %d\n255\n", W, H);
    for (int i = 0; i < W * H; i++) { fputc(scr[i] >> 16, f); fputc(scr[i] >> 8, f); fputc(scr[i], f); }
    fclose(f);
}

// one CLK of the machine: two of the SDRAM's (the first rises with it)
static long cd_asks, cd_answers, cd_words; static int cd_req_was;
static void tick()
{
    {   // the CD drive's questions and the firmware's answers
        auto *R = top->rootp;
        int req = R->amiga_board__DOT__cd_req;
        if (req && !cd_req_was) cd_asks++;
        cd_req_was = req;
        if (R->amiga_board__DOT__cd_done) cd_answers++;
        if (R->amiga_board__DOT__cd_bwe) cd_words++;
    }
    top->sd_dq_i = sdram.dq(); top->mclk = 1; top->pclk = 1; top->eval();
    sdram.step(top); card.step();
    top->sd_dq_i = sdram.dq_fall(); top->mclk = 0; top->eval();
    display();
    top->sd_dq_i = sdram.dq(); top->mclk = 1; top->pclk = 0; top->eval();
    sdram.step(top);
    top->sd_dq_i = sdram.dq_fall(); top->mclk = 0; top->eval();
    clk++;
}

struct act_t { long frame; char what[16]; char arg[256]; int a, b; unsigned c; };

int main(int argc, char **argv)
{
    if (argc < 2) { fprintf(stderr, "amiga_board_tb card.img [-n frames] [-s script] [-o last.ppm]\n"); return 2; }
    long frames = 100; const char *script = 0, *out = 0;
    for (int i = 2; i < argc; i++) {
        if (!strcmp(argv[i], "-n") && i + 1 < argc) frames = atol(argv[++i]);
        else if (!strcmp(argv[i], "-s") && i + 1 < argc) script = argv[++i];
        else if (!strcmp(argv[i], "-o") && i + 1 < argc) out = argv[++i];
        else { fprintf(stderr, "amiga_board_tb: %s?\n", argv[i]); return 2; }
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
    std::fill(sdram.mem.begin(), sdram.mem.end(), 0);

    top = new Vamiga_board;
    card.top = top;
    top->pclk = 0; top->mclk = 0; top->bclk = 0; top->locked = 1; top->menu_key = 0; top->clk48 = 0; top->sd_miso = 1;
    top->eval();
    clock_t t0 = clock();
    int fails = 0;
    while (!top->running) {
        tick();
        if (clk > 28363636L * 6) { printf("the machine did not start in 6 s (%ld blocks read from the card)\n", card.blocks); return 1; }
    }
    printf("the machine starts %.1f ms after power-on, %ld blocks read from the card; its settings %02x (chip %d KB%s)\n", clk / 28363.636,
           card.blocks, (int)top->rootp->amiga_board__DOT__mach, 512 << (top->rootp->amiga_board__DOT__mach & 3),
           (top->rootp->amiga_board__DOT__mach & 4) ? ", slow RAM" : "");
    long f0 = dframes;
    for (long fr = 1; fr <= frames; fr++) {
        while (dframes - f0 < fr) tick();
        if (fr == 3) counting = 1;
        for (auto &a : acts) {
            if (a.frame != fr) continue;
            if (!strcmp(a.what, "shot")) { save_ppm(a.arg); printf("frame %ld: %s\n", fr, a.arg); }
            else {
                int x = a.a - 218, y = 2 * (a.b - 28);
                uint32_t c = x >= 0 && x < W && y >= 0 && y < H ? scr[y * W + x] : 0xffffffffu;
                printf("frame %ld: pixel %d,%d is %06x: %s\n", fr, a.a, a.b, c, c == a.c ? "ok" : "WRONG");
                if (c != a.c) fails++;
            }
        }
        if (fr % 100 == 0) { printf("frame %ld\n", fr); fflush(stdout); }
    }
    if (out) save_ppm(out);
    auto *R = top->rootp;
    printf("display: %ld frames, %d lines of %d clocks the last; %d timing faults\n", dframes, flines, hlen, bad);
    if (cd_asks) printf("CD drive: %ld questions, %ld answers from the firmware, %ld words into its buffer\n", cd_asks, cd_answers, cd_words);
    printf("SDRAM: %ld writes, %ld reads, %ld refreshes (longest gap %.2f us), %ld errors; card: %ld blocks read, %ld errors\n",
           sdram.writes, sdram.reads, sdram.refs, sdram.max_ref_gap * 0.01762, sdram.errors, card.blocks, card.errors);
    long owed = (sdram.t - sdram.first_cmd) / 443 - 16;
    if (sdram.refs < owed) printf("SDRAM: %ld refreshes, fewer than the %ld owed\n", sdram.refs, owed);
    // (an interlaced picture's short fields are 624 display lines, not 626: counted as faults, not failed on yet)
    if (sdram.errors || card.errors || sdram.refs < owed) fails++;
    if (R->amiga_board__DOT__am__DOT__phase_err) { printf("the machine's colour clocks are not its memory's\n"); fails++; }
    printf("%.1f s of board time in %.0f s; %s\n", clk / 28363636.0, (double)(clock() - t0) / CLOCKS_PER_SEC, fails ? "FAILED" : "passed");
    return fails ? 1 : 0;
}
