/* mach68 -- run the ST model: boot a ROM, insert disks, move the mouse, press
 * keys, and save pictures of the screen.
 *
 *   st_run -r etos256us.img [-a disk.st] [-b disk.st] [-2] [-m] [-k KB] [-n frames]
 *          [-s script] [-o last.ppm] [-v]
 *
 * -r ROM image    -a, -b disk images for drives A and B   -2 connect drive B
 * -m monochrome monitor   -k RAM in KB (512, 1024, 2048, 2560, 4096)
 * -n frames to run (50 a second)   -o picture of the last frame (PPM)
 * -s a script, one action a line, at a frame:
 *        <frame> mouse <dx> <dy> <buttons>     buttons: 1 left, 2 right
 *        <frame> key <scancode> <down 0/1>
 *        <frame> shot <file.ppm>
 *        <frame> expect <x> <y> <rrggbb>       the pixel must have that colour
 * -v print what the machine does once a second
 *
 * Sources: docs/st.md.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include "../model/st.h"

static st_t st;

static int save_ppm(const char *path)
{
    FILE *f = fopen(path, "wb");
    if (!f) { perror(path); return -1; }
    fprintf(f, "P6\n%d %d\n255\n", ST_W, ST_H);
    for (int i = 0; i < ST_W * ST_H; i++) { uint32_t c = st.fb[i]; fputc(c >> 16, f); fputc(c >> 8, f); fputc(c, f); }
    fclose(f);
    return 0;
}

typedef struct { long frame; char what[16]; char arg[256]; int a, b, c; } act_t;

int main(int argc, char **argv)
{
    st_config_t cfg = { 0 };
    cfg.ram_kb = 1024; cfg.drives = 1;
    long frames = 250, trace = 0; const char *out = 0, *script = 0; int verbose = 0;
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
        else if (!strcmp(argv[i], "-v")) verbose = 1;
        else if (!strcmp(argv[i], "-t") && i + 1 < argc) trace = atol(argv[++i]);
        else { fprintf(stderr, "usage: see the comment at the top of sim/st_run.c\n"); return 2; }
    }
    if (!cfg.rom) { fprintf(stderr, "st_run: no ROM (-r)\n"); return 2; }
    static act_t acts[1024]; int nacts = 0;
    if (script) {
        FILE *f = fopen(script, "r"); char line[512];
        if (!f) { perror(script); return 2; }
        while (fgets(line, sizeof line, f) && nacts < 1024) {
            act_t *a = &acts[nacts];
            if (line[0] == '#' || line[0] == '\n') continue;
            a->arg[0] = 0; a->a = a->b = a->c = 0;
            int n = sscanf(line, "%ld %15s", &a->frame, a->what);
            if (n < 2) continue;
            char *rest = strstr(line, a->what) + strlen(a->what);
            if (!strcmp(a->what, "shot")) sscanf(rest, "%255s", a->arg);
            else if (!strcmp(a->what, "expect")) sscanf(rest, "%d %d %x", &a->a, &a->b, &a->c);
            else sscanf(rest, "%d %d %d", &a->a, &a->b, &a->c);
            nacts++;
        }
        fclose(f);
    }
    if (st_init(&st, &cfg)) { fprintf(stderr, "st_run: cannot start (ROM %s)\n", cfg.rom); return 2; }
    int fails = 0;
    clock_t t0 = clock();
    while (trace > 0) {       /* -t N: the first N instructions, one line each */
        uint64_t b = st.berrs;
        fprintf(stderr, "%06x %04x  d0 %08x d1 %08x d5 %08x d6 %08x a0 %08x a7 %08x sr %04x\n", st.cpu.au - 4, st.cpu.ir, st.cpu.d[0], st.cpu.d[1], st.cpu.d[5], st.cpu.d[6], st.cpu.a[0], st.cpu.a[7], st.cpu.sr);
        st_step(&st); trace--;
        if (st.berrs != b) fprintf(stderr, "  bus error\n");
    }
    for (long fr = 1; fr <= frames; fr++) {
        st_run_frame(&st);
        for (int i = 0; i < nacts; i++) {
            if (acts[i].frame != fr) continue;
            act_t *a = &acts[i];
            if (!strcmp(a->what, "mouse")) st_mouse(&st, a->a, a->b, a->c);
            else if (!strcmp(a->what, "key")) st_key(&st, a->a, a->b);
            else if (!strcmp(a->what, "shot")) { save_ppm(a->arg); printf("frame %ld: %s\n", fr, a->arg); }
            else if (!strcmp(a->what, "expect")) {
                uint32_t c = st.fb[a->b * ST_W + a->a];
                int ok = c == (uint32_t)a->c;
                printf("frame %ld: pixel %d,%d is %06x: %s\n", fr, a->a, a->b, c, ok ? "ok" : "WRONG");
                if (!ok) fails++;
            }
        }
        if (verbose && fr % 50 == 0)
            printf("%3lds: pc %06x sr %04x, %llu instructions, %llu bus errors, res %d\n", fr / 50,
                   st.cpu.au - 4, st.cpu.sr, (unsigned long long)st.instructions, (unsigned long long)st.berrs, st.res);
        if (st.cpu.halted) { printf("frame %ld: the 68000 has halted (double fault) at %06x\n", fr, st.cpu.au); fails++; break; }
    }
    double secs = (double)(clock() - t0) / CLOCKS_PER_SEC;
    printf("%ld frames (%.1f s of ST time) in %.1f s; %llu instructions\n", frames, (double)st.t / st.hz, secs,
           (unsigned long long)st.instructions);
    if (out) save_ppm(out);
    st_free(&st);
    return fails ? 1 : 0;
}
