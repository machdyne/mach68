/* mach68 -- run the Amiga model: boot a ROM and save pictures of the screen.
 *
 *   amiga_run -r rom.img [-x ext.img] [-a disk.adf] [-c KB] [-w KB] [-e] [-N] [-n frames] [-s script] [-o last.ppm] [-v] [-t N]
 *
 * -r ROM image (256 or 512 KB, or our test ROM)   -x extended ROM (512 KB at $E00000)
 * -a an .ADF in DF0 (written back to it when the machine wrote it, with -W)
 * -i an ISO image in an ATAPI CD-ROM drive on a Gayle IDE port (the A600's)
 * -c chip RAM in KB (512, 1024, 2048)
 * -w slow RAM in KB (0, 512, 1024, 1536)   -f Fast RAM in KB (0, 4096: a Zorro II board)   -e ECS (not the OCS setting)   -N NTSC
 * -n frames to run   -o picture of the last frame (PPM: every hires pixel of every line, 908 x 313)
 * -s a script, one action a line, at a frame:
 *        <frame> shot <file.ppm>
 *        <frame> key <raw key code (hex)> <down 0/1>
 *        <frame> mouse <dx> <dy> <buttons>     buttons: 1 left, 2 right
 *        <frame> expect <x> <y> <rrggbb>       the pixel (hires x, line y) must have that colour
 * -v print what the machine does once a second   -t N trace the first N instructions   -T F N trace N after frame F
 *
 * Debugging, by environment: AMIGA_SERIAL=1 what goes out of the serial port (SERDAT) to stderr (AROS's log);
 * AMIGA_WATCH=addr the 68000's writes to that long of slow RAM; AMIGA_DUMP=addr,len memory at the end.
 *
 * Sources: docs/amiga.md.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include "../model/amiga.h"

static amiga_t am;
static void serial_byte(amiga_t *a, int c) { (void)a; fputc(c, stderr); }

static int save_ppm(const char *path)
{
    FILE *f = fopen(path, "wb");
    if (!f) { perror(path); return -1; }
    fprintf(f, "P6\n%d %d\n255\n", AM_W, AM_H);
    for (int i = 0; i < AM_W * AM_H; i++) { uint32_t c = am.fb[i]; fputc(c >> 16, f); fputc(c >> 8, f); fputc(c, f); }
    fclose(f);
    return 0;
}

typedef struct { long frame; char what[16]; char arg[256]; int a, b, c; } act_t;

int main(int argc, char **argv)
{
    amiga_config_t cfg = { 0 };
    cfg.chip_kb = 512; cfg.slow_kb = 512;
    const char *iso = 0;
    long frames = 100, trace = 0, trace_at = -1, trace_n = 0; const char *out = 0, *script = 0, *adf = 0; int verbose = 0, writeback = 0;
    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "-r") && i + 1 < argc) cfg.rom = argv[++i];
        else if (!strcmp(argv[i], "-x") && i + 1 < argc) cfg.ext = argv[++i];
        else if (!strcmp(argv[i], "-a") && i + 1 < argc) adf = argv[++i];
        else if (!strcmp(argv[i], "-W")) writeback = 1;
        else if (!strcmp(argv[i], "-c") && i + 1 < argc) cfg.chip_kb = atoi(argv[++i]);
        else if (!strcmp(argv[i], "-w") && i + 1 < argc) cfg.slow_kb = atoi(argv[++i]);
        else if (!strcmp(argv[i], "-e")) cfg.ecs = 1;
        else if (!strcmp(argv[i], "-N")) cfg.ntsc = 1;
        else if (!strcmp(argv[i], "-n") && i + 1 < argc) frames = atol(argv[++i]);
        else if (!strcmp(argv[i], "-o") && i + 1 < argc) out = argv[++i];
        else if (!strcmp(argv[i], "-s") && i + 1 < argc) script = argv[++i];
        else if (!strcmp(argv[i], "-v")) verbose = 1;
        else if (!strcmp(argv[i], "-t") && i + 1 < argc) trace = atol(argv[++i]);
        else if (!strcmp(argv[i], "-i") && i + 1 < argc) { iso = argv[++i]; cfg.ide = 1; }
        else if (!strcmp(argv[i], "-f") && i + 1 < argc) cfg.fast_kb = atoi(argv[++i]);
        else if (!strcmp(argv[i], "-T") && i + 2 < argc) { trace_at = atol(argv[++i]); trace_n = atol(argv[++i]); }
        else { fprintf(stderr, "usage: see the comment at the top of sim/amiga_run.c\n"); return 2; }
    }
    if (!cfg.rom) { fprintf(stderr, "amiga_run: no ROM (-r)\n"); return 2; }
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
    if (amiga_init(&am, &cfg)) { fprintf(stderr, "amiga_run: cannot start (ROM %s)\n", cfg.rom); return 2; }
    if (getenv("AMIGA_SERIAL")) am.serial_out = serial_byte;
    if (iso && ide_insert(&am, iso)) { fprintf(stderr, "amiga_run: cannot read %s\n", iso); return 2; }         /* AMIGA_SERIAL: what goes out of the serial port, to stderr */
    if (adf && disk_insert(&am.df0, adf)) { fprintf(stderr, "amiga_run: cannot read %s\n", adf); return 2; }
    int fails = 0;
    clock_t t0 = clock();
    for (long fr0 = 0; ; ) {
    while (trace > 0) {
        fprintf(stderr, "%06x %04x  d0 %08x d1 %08x a0 %08x a7 %08x sr %04x  v %3d h %3d\n", am.cpu.au - 4, am.cpu.ir, am.cpu.d[0], am.cpu.d[1], am.cpu.a[0], am.cpu.a[7], am.cpu.sr, am.vpos, am.hpos);
        amiga_step(&am); trace--;
    }
    if (fr0) break;
    fr0 = 1;
    }
    for (long fr = 1; fr <= frames; fr++) {
        amiga_run_frame(&am);
        if (fr == trace_at) for (long k = 0; k < trace_n; k++) {
            fprintf(stderr, "%06x %04x  d %08x %08x %08x %08x %08x %08x %08x %08x  a %08x %08x %08x %08x %08x %08x %08x %08x sr %04x\n", am.cpu.au - 4, am.cpu.ir,
                    am.cpu.d[0], am.cpu.d[1], am.cpu.d[2], am.cpu.d[3], am.cpu.d[4], am.cpu.d[5], am.cpu.d[6], am.cpu.d[7],
                    am.cpu.a[0], am.cpu.a[1], am.cpu.a[2], am.cpu.a[3], am.cpu.a[4], am.cpu.a[5], am.cpu.a[6], am.cpu.a[7], am.cpu.sr);
            amiga_step(&am);
        }
        for (int i = 0; i < nacts; i++) {
            if (acts[i].frame != fr) continue;
            act_t *a = &acts[i];
            if (!strcmp(a->what, "key")) amiga_key(&am, a->a, a->b);
            else if (!strcmp(a->what, "mouse")) amiga_mouse(&am, a->a, a->b, a->c);
            else if (!strcmp(a->what, "shot")) { save_ppm(a->arg); printf("frame %ld: %s\n", fr, a->arg); }
            else if (!strcmp(a->what, "expect")) {
                uint32_t c = am.fb[a->b * AM_W + a->a];
                int ok = c == (uint32_t)a->c;
                printf("frame %ld: pixel %d,%d is %06x: %s\n", fr, a->a, a->b, c, ok ? "ok" : "WRONG");
                if (!ok) fails++;
            }
        }
        if (verbose && fr % 50 == 0)
            printf("%3lds: pc %06x sr %04x, %llu instructions, copper moves %llu, dmacon %04x intena %04x intreq %04x\n", fr / 50,
                   am.cpu.au - 4, am.cpu.sr, (unsigned long long)am.instructions, (unsigned long long)am.copper_moves, am.dmacon, am.intena, am.intreq);
        if (getenv("AMIGA_SPRLOG") && fr >= atol(getenv("AMIGA_SPRLOG")))     /* AMIGA_SPRLOG=F: sprite 0 (the pointer) each frame from F */
        {   uint32_t pt = ((uint32_t)am.custom[0x120 >> 1] << 16 | am.custom[0x122 >> 1]) & 0x1ffffe;
            printf("%5ld: sprite 0 at %06x: pos %02x%02x ctl %02x%02x  mouse %d,%d\n", fr, pt, am.chip[pt], am.chip[pt + 1], am.chip[pt + 2], am.chip[pt + 3], am.mouse_x, am.mouse_y); }
        if (getenv("AMIGA_PROF") && fr >= atol(getenv("AMIGA_PROF")) && fr % 50 == 0) {   /* AMIGA_PROF=F: where a second goes, from frame F */
            static uint64_t i0, c0, b0, p0, k0, w0;
            printf("%5ld: %6.0fk instr/s  slots/s: cpu %6.0fk blitter %6.0fk bitplanes %6.0fk copper %5.0fk  of 3547k; blits %llu\n", fr,
                   (am.instructions - i0) / 1e3, (am.slots_cpu - c0) / 1e3, (am.slots_blt - b0) / 1e3, (am.slots_bpl - p0) / 1e3, (am.slots_cop - k0) / 1e3,
                   (unsigned long long)(am.blits - w0));
            i0 = am.instructions; c0 = am.slots_cpu; b0 = am.slots_blt; p0 = am.slots_bpl; k0 = am.slots_cop; w0 = am.blits;
        }
        if (am.cpu.halted) { printf("frame %ld: the 68000 has halted (double fault) at %06x\n", fr, am.cpu.au); fails++; break; }
    }
    double secs = (double)(clock() - t0) / CLOCKS_PER_SEC;
    printf("%ld frames (%.1f s of Amiga time) in %.1f s; %llu instructions\n", frames, (double)am.t / am.hz, secs,
           (unsigned long long)am.instructions);
    if (getenv("AMIGA_REGS"))
        printf("blitter busy %d (%d x %d, at %d,%d; con0 %04x con1 %04x) dmacon %04x pc %06x\n", am.blt_busy, am.blt_w, am.blt_h, am.blt_x, am.blt_y, am.bltcon0, am.bltcon1, am.dmacon, am.cpu.au - 4),
        printf("bplcon0 %04x bplcon1 %04x diw %04x-%04x ddf %02x-%02x mod %d %d bpl1pt %06x cop1lc %06x colour0 %03x 1 %03x\n",
               am.bplcon0, am.bplcon1, am.diwstrt, am.diwstop, am.ddfstrt, am.ddfstop, am.bpl1mod, am.bpl2mod, am.bplpt[0], am.cop1lc, am.color[0], am.color[1]);
    if (getenv("AMIGA_DUMP")) {                                       /* AMIGA_DUMP=addr,len: memory at the end (debugging) */
        unsigned long ad = 0, n = 0; sscanf(getenv("AMIGA_DUMP"), "%lx,%lx", &ad, &n);
        for (unsigned long k = 0; k < n; k++) {
            unsigned long x = ad + k; int b = -1;
            if (x < (unsigned long)am.cfg.chip_kb * 1024) b = am.chip[x];
            else if (x >= 0xc00000 && x < 0xc00000 + (unsigned long)am.cfg.slow_kb * 1024 && am.slow) b = am.slow[x - 0xc00000];
            if (k % 32 == 0) printf("\n%06lx ", x);
            printf("%02x", b & 0xff);
        }
        printf("\n");
    }
    if (out) save_ppm(out);
    if (adf && writeback && am.df0.dirty) { disk_save(&am.df0, adf); printf("%s written back\n", adf); }
    printf("disk: %llu words by DMA; DF0 at cylinder %d\n", (unsigned long long)am.disk_words, am.df0.cyl);
    amiga_free(&am);
    return fails ? 1 : 0;
}
