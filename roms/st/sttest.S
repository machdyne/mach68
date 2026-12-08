/* mach68 -- the ST test ROM: checks the machine without an operating system.
 *
 * It starts from reset at 0xFC0000 (a 192 KB ROM's place), configures 1 MB
 * of RAM, puts a low-resolution screen at 0x78000 and draws:
 *  - sixteen bars, one in each palette colour (the Shifter's planes and palette);
 *  - a row of result squares, green for a pass, red for a fail:
 *      0  RAM: a pattern written and read back over 0x10000-0x30000
 *      1  a bus error from an address with nothing there (0xFF8A00, a blitter's)
 *      2  the video address counter equals the screen base in the vertical blank
 *      3  the PSG keeps what is written to a register
 *      4  the IKBD answers a reset with 0xF1
 *      5  MFP timer C at 200 Hz: 196 to 204 interrupts in 50 VBLs
 *      6  MFP timer B counting display lines: one interrupt every 200 lines
 *      7  the VBL interrupt (level 4) arrives 50 times a second, timed by timer C
 *  - then a blue square after them: all tests ran.
 * Result squares: 16 pixels wide, at x = 16 + 24 * n, y = 160 to 175.
 *
 * Written for mach68; sources: ST-HW (the registers), MFP-DS, IKBD-PROT,
 * PSG-DS, M68K-PRM.
 */
        .text
        .org    0
rom:    .long   0x00008000              /* reset: SSP */
        .long   start                   /* reset: PC (linked at 0xFC0000) */

        .equ    SCREEN, 0x78000
        .equ    VBLCNT, 0x400           /* counters in low RAM */
        .equ    TCCNT,  0x404
        .equ    TBCNT,  0x408
        .equ    BERRF,  0x40c
        .equ    MFP,    0xfffffa01

start:  move.w  #0x2700,%sr
        move.b  #0x05,0xffff8001.w      /* two banks of 512 KB */
        lea     0x8000,%sp
        /* vectors: everything unexpected to a red screen */
        lea     8.w,%a0
        move.w  #253,%d0
1:      move.l  #unexpected,(%a0)+
        dbra    %d0,1b
        move.l  #vbl,0x70.w
        move.l  #hbl,0x68.w
        move.l  #timer_c,0x114.w        /* MFP vector base 0x40: channel 5 -> vector 0x45 */
        move.l  #timer_b,0x120.w        /* channel 8 -> vector 0x48 */
        clr.l   VBLCNT.w
        clr.l   TCCNT.w
        clr.l   TBCNT.w

        /* the screen: base, low resolution, 50 Hz, the palette */
        move.b  #SCREEN>>16,0xffff8201.w
        move.b  #(SCREEN>>8)&0xff,0xffff8203.w
        clr.b   0xffff8260.w
        move.b  #2,0xffff820a.w
        lea     0xffff8240.w,%a0
        lea     palette(%pc),%a1
        moveq   #15,%d0
1:      move.w  (%a1)+,(%a0)+
        dbra    %d0,1b
        lea     SCREEN,%a0                      /* clear: colour 0 */
        move.w  #8000-1,%d0
1:      clr.l   (%a0)+
        dbra    %d0,1b
        /* sixteen bars, 20 pixels each, lines 20..99: colour c in 4 planes */
        moveq   #0,%d7                          /* colour */
bars:   move.w  %d7,%d0
        mulu    #20,%d0                         /* first pixel */
        moveq   #19,%d6
bar_px: moveq   #20,%d1                         /* line */
bar_ln: move.w  %d0,%d2
        move.w  %d1,%d3
        bsr     plot
        addq.w  #1,%d1
        cmp.w   #100,%d1
        bne.s   bar_ln
        addq.w  #1,%d0
        dbra    %d6,bar_px
        addq.w  #1,%d7
        cmp.w   #16,%d7
        bne.s   bars

        /* the MFP: vector base 0x40, automatic end of interrupt, everything masked */
        lea     MFP,%a0
        clr.b   6(%a0)                          /* IERA */
        clr.b   8(%a0)                          /* IERB */
        move.b  #0x40,22(%a0)                   /* VR */

        /* ---- test 0: RAM ---- */
        moveq   #0,%d5                          /* test number */
        lea     0x10000,%a0
        move.l  #(0x20000/4)-1,%d0
        move.l  #0x12345678,%d1
1:      move.l  %d1,(%a0)+
        add.l   #0x01010101,%d1
        subq.l  #1,%d0
        bpl.s   1b
        lea     0x10000,%a0
        move.l  #(0x20000/4)-1,%d0
        move.l  #0x12345678,%d1
        moveq   #1,%d4                          /* pass */
1:      cmp.l   (%a0)+,%d1
        beq.s   2f
        moveq   #0,%d4
2:      add.l   #0x01010101,%d1
        subq.l  #1,%d0
        bpl.s   1b
        bsr     result

        /* ---- test 1: a bus error ---- */
        moveq   #1,%d5
        clr.l   BERRF.w
        move.l  8.w,-(%sp)
        move.l  #berr,8.w
        move.l  %sp,%a6
        tst.b   0xffff8a00.w
berr_back:
        move.l  %a6,%sp
        move.l  (%sp)+,8.w
        move.l  BERRF.w,%d4
        bsr     result

        /* ---- interrupts on: VBL (level 4) ---- */
        move.w  #0x2300,%sr

        /* ---- test 2: the video counter in the vertical blank ---- */
        moveq   #2,%d5
        bsr     wait_vbl
        moveq   #0,%d0
        move.b  0xffff8205.w,%d0
        swap    %d0
        move.b  0xffff8207.w,%d0
        lsl.w   #8,%d0
        move.b  0xffff8209.w,%d0
        moveq   #0,%d4
        cmp.l   #SCREEN,%d0
        bne.s   1f
        moveq   #1,%d4
1:      bsr     result

        /* ---- test 3: the PSG ---- */
        moveq   #3,%d5
        move.b  #2,0xffff8800.w                 /* register 2: channel B's fine period */
        move.b  #0xa5,0xffff8802.w
        move.b  #2,0xffff8800.w
        moveq   #0,%d4
        cmp.b   #0xa5,0xffff8800.w
        bne.s   1f
        moveq   #1,%d4
1:      bsr     result

        /* ---- test 4: the IKBD answers a reset ---- */
        moveq   #4,%d5
        move.b  #3,0xfffffc00.w                 /* ACIA master reset */
        move.b  #0x16,0xfffffc00.w              /* /64, 8N1, no interrupts */
        move.b  #0x80,%d0
        bsr     ikbd_send
        move.b  #0x01,%d0
        bsr     ikbd_send
        moveq   #0,%d4
        move.l  #50,%d3                         /* up to a second of VBLs */
        move.l  VBLCNT.w,%d2
        add.l   %d2,%d3
2:      btst    #0,0xfffffc00.w
        beq.s   3f
        cmp.b   #0xf1,0xfffffc02.w
        bne.s   3f
        moveq   #1,%d4
        bra.s   4f
3:      cmp.l   VBLCNT.w,%d3
        bne.s   2b
4:      bsr     result

        /* ---- test 5: timer C at 200 Hz over 50 VBLs ---- */
        moveq   #5,%d5
        lea     MFP,%a0
        move.b  #192,34(%a0)                    /* TCDR */
        move.b  #0x50,28(%a0)                   /* TCDCR: C /64 */
        bset    #5,8(%a0)                       /* IERB: timer C */
        bset    #5,20(%a0)                      /* IMRB */
        move.w  #0x2300,%sr                     /* level 6 above the mask */
        bsr     wait_vbl
        clr.l   TCCNT.w
        move.l  VBLCNT.w,%d3
        add.l   #50,%d3
1:      cmp.l   VBLCNT.w,%d3
        bne.s   1b
        move.l  TCCNT.w,%d0
        moveq   #0,%d4
        cmp.l   #196,%d0
        blt.s   2f
        cmp.l   #204,%d0
        bgt.s   2f
        moveq   #1,%d4
2:      bsr     result

        /* ---- test 6: timer B counts 200 display lines a frame ---- */
        moveq   #6,%d5
        lea     MFP,%a0
        move.b  #200,32(%a0)                    /* TBDR */
        move.b  #8,26(%a0)                      /* TBCR: event count */
        bset    #0,6(%a0)                       /* IERA: timer B */
        bset    #0,18(%a0)                      /* IMRA */
        bsr     wait_vbl
        clr.l   TBCNT.w
        move.l  VBLCNT.w,%d3
        add.l   #10,%d3
1:      cmp.l   VBLCNT.w,%d3
        bne.s   1b
        move.l  TBCNT.w,%d0
        moveq   #0,%d4
        cmp.l   #9,%d0
        blt.s   2f
        cmp.l   #11,%d0
        bgt.s   2f
        moveq   #1,%d4
2:      bsr     result

        /* ---- test 7: 50 VBLs a second, by timer C (200 ticks) ---- */
        moveq   #7,%d5
        clr.l   VBLCNT.w
        clr.l   TCCNT.w
1:      cmp.l   #200,TCCNT.w
        blt.s   1b
        move.l  VBLCNT.w,%d0
        moveq   #0,%d4
        cmp.l   #49,%d0
        blt.s   2f
        cmp.l   #51,%d0
        bgt.s   2f
        moveq   #1,%d4
2:      bsr     result

        /* all ran: a blue square after the results */
        moveq   #8,%d5
        moveq   #2,%d4
        bsr     result
done:   stop    #0x2300
        bra.s   done

/* ---- helpers ---- */

/* result: square number d5, green (d4 = 1), red (0) or blue (2) */
result: movem.l %d0-%d7,-(%sp)
        moveq   #3,%d7                          /* red */
        cmp.w   #1,%d4
        bne.s   1f
        moveq   #2,%d7                          /* green */
1:      cmp.w   #2,%d4
        bne.s   2f
        moveq   #4,%d7                          /* blue */
2:      move.w  %d5,%d0
        mulu    #24,%d0
        add.w   #16,%d0
        moveq   #15,%d6
3:      move.w  #160,%d1
4:      move.w  %d0,%d2
        move.w  %d1,%d3
        bsr     plot
        addq.w  #1,%d1
        cmp.w   #176,%d1
        bne.s   4b
        addq.w  #1,%d0
        dbra    %d6,3b
        movem.l (%sp)+,%d0-%d7
        rts

/* plot: pixel (d2, d3) in colour d7; low resolution, 4 interleaved planes */
plot:   movem.l %d0-%d4/%a0,-(%sp)
        lea     SCREEN,%a0
        mulu    #160,%d3
        add.l   %d3,%a0
        move.w  %d2,%d0
        lsr.w   #4,%d0
        lsl.w   #3,%d0                          /* 8 bytes a group of 16 pixels */
        add.w   %d0,%a0
        move.w  %d2,%d1
        and.w   #15,%d1
        move.w  #0x8000,%d4
        lsr.w   %d1,%d4                         /* the pixel's bit */
        moveq   #3,%d0                          /* plane */
        move.w  %d7,%d1
1:      btst    #0,%d1
        beq.s   2f
        or.w    %d4,(%a0)
        bra.s   3f
2:      not.w   %d4
        and.w   %d4,(%a0)
        not.w   %d4
3:      addq.l  #2,%a0
        lsr.w   #1,%d1
        dbra    %d0,1b
        movem.l (%sp)+,%d0-%d4/%a0
        rts

wait_vbl:
        move.l  %d0,-(%sp)
        move.l  VBLCNT.w,%d0
1:      cmp.l   VBLCNT.w,%d0
        beq.s   1b
        move.l  (%sp)+,%d0
        rts

ikbd_send:
1:      btst    #1,0xfffffc00.w                 /* TDRE */
        beq.s   1b
        move.b  %d0,0xfffffc02.w
        rts

vbl:    addq.l  #1,VBLCNT.w
        rte
hbl:    rte
timer_c:
        addq.l  #1,TCCNT.w
        rte
timer_b:
        addq.l  #1,TBCNT.w
        rte
berr:   move.l  #1,BERRF.w
        jmp     berr_back

unexpected:
        move.w  #0x700,0xffff8240.w             /* red background */
1:      bra.s   1b

/* white, then the bars' colours; 2 green, 3 red, 4 blue */
palette:
        .word   0x777, 0x000, 0x070, 0x700, 0x007, 0x770, 0x077, 0x707
        .word   0x333, 0x444, 0x555, 0x666, 0x123, 0x321, 0x246, 0x642
