/* mach68 -- the Amiga test ROM: checks the machine without an operating system.
 *
 * It starts from reset at 0xFC0000 (a 256 KB ROM's place; the overlay shows it
 * at 0 for the reset vectors), turns the overlay off, and puts a two-plane
 * low-resolution screen (320 x 200 at DIWSTRT $2C81) in chip RAM, its pointers
 * set by a copper list every frame, and draws a row of result squares, green
 * for a pass, red for a fail:
 *      0  chip RAM: a pattern written and read back over $10000-$1FFFF
 *      1  the overlay is off (RAM at 0) and the ROM shows at $F80000 as at $FC0000
 *      2  CIA A's timer A, one-shot: its ICR bit comes, and a second read finds it cleared
 *      3  VERTB (level 3) 50 times: CIA A's event counter (vertical syncs) moved 50
 *      4  the beam: VHPOSR moves, VPOSR says a long frame
 *      5  the copper: its MOVE to INTREQ set COPER
 *      6  CIA B's event counter (horizontal syncs) counts a PAL frame's 313 lines
 *      7  CIA A's timer A interrupt reaches the 68000 at level 2 (PORTS), once
 *      8  audio: channels 0 and 1 play waveforms by DMA (4 words at period 124,
 *         1 word at period 300) and interrupt at level 4 as each starts again;
 *         channel 3, without DMA, plays one word written to AUD3DAT and
 *         interrupts once; with their DMA off, 0 and 1 stop interrupting
 *  - then a blue square after them: all tests ran.
 * Result squares: 16 pixels wide, at x = 16 + 24 * n, y = 160 to 175.
 * The copper also paints the background: dark grey above the picture, dark
 * blue below it.
 *
 * Written for mach68; sources: the Amiga Hardware Reference Manual (the
 * registers and the copper), the 8520 data sheet, M68K-PRM.
 */
        .text
        .org    0
rom:    .long   0x00040000              /* reset: SSP */
        .long   start                   /* reset: PC (linked at 0xFC0000) */

        .equ    CUSTOM, 0xdff000
        .equ    CIAA,   0xbfe001
        .equ    CIAB,   0xbfd000
        .equ    PL0,    0x20000         /* the two planes, 8000 bytes each */
        .equ    PL1,    0x22000
        .equ    COPL,   0x30000         /* the copper list */
        .equ    VBCNT,  0x400           /* counters in low RAM */
        .equ    L2CNT,  0x404
        .equ    A0CNT,  0x408           /* audio interrupts, channels 0 to 3 */
        .equ    A1CNT,  0x40c
        .equ    A2CNT,  0x410
        .equ    A3CNT,  0x414
        .equ    WAVE,   0x24000         /* audio waveforms */

        /* custom register offsets */
        .equ    DMACONR,0x002
        .equ    VPOSR,  0x004
        .equ    VHPOSR, 0x006
        .equ    INTENAR,0x01c
        .equ    INTREQR,0x01e
        .equ    COP1LC, 0x080
        .equ    COPJMP1,0x088
        .equ    DIWSTRT,0x08e
        .equ    DIWSTOP,0x090
        .equ    DDFSTRT,0x092
        .equ    DDFSTOP,0x094
        .equ    DMACON, 0x096
        .equ    INTENA, 0x09a
        .equ    INTREQ, 0x09c
        .equ    BPL1PTH,0x0e0
        .equ    BPL1PTL,0x0e2
        .equ    BPL2PTH,0x0e4
        .equ    BPL2PTL,0x0e6
        .equ    BPLCON0,0x100
        .equ    BPLCON1,0x102
        .equ    BPLCON2,0x104
        .equ    BPL1MOD,0x108
        .equ    BPL2MOD,0x10a
        .equ    COLOR00,0x180
        .equ    AUD0LCH,0x0a0           /* + 0x10 a channel: LCH, LCL, LEN, PER, VOL, DAT */
        .equ    AUD0LEN,0x0a4
        .equ    AUD0PER,0x0a6
        .equ    AUD0VOL,0x0a8
        .equ    AUD0DAT,0x0aa

        /* CIA register offsets (a register every $100) */
        .equ    PRA,    0x000
        .equ    DDRA,   0x200
        .equ    TALO,   0x400
        .equ    TAHI,   0x500
        .equ    TODLO,  0x800
        .equ    TODMID, 0x900
        .equ    TODHI,  0xa00
        .equ    ICR,    0xd00
        .equ    CRA,    0xe00

start:  move.w  #0x2700,%sr
        /* the overlay off: CIA A port A bit 0 an output, low (bit 1, the LED, too) */
        move.b  #0x03,CIAA+DDRA
        move.b  #0x00,CIAA+PRA
        lea     0x40000,%sp
        lea     CUSTOM,%a6
        move.w  #0x7fff,DMACON(%a6)
        move.w  #0x7fff,INTENA(%a6)
        move.w  #0x7fff,INTREQ(%a6)
        /* vectors: everything unexpected to a red screen */
        lea     8.w,%a0
        move.w  #253,%d0
1:      move.l  #unexpected,(%a0)+
        dbra    %d0,1b
        move.l  #level3,0x6c.w
        move.l  #level2,0x68.w
        move.l  #level4,0x70.w
        clr.l   VBCNT.w
        clr.l   L2CNT.w
        clr.l   A0CNT.w
        clr.l   A1CNT.w
        clr.l   A2CNT.w
        clr.l   A3CNT.w

        /* the screen */
        lea     PL0,%a0
        move.w  #(16384/4)-1,%d0
1:      clr.l   (%a0)+
        dbra    %d0,1b
        move.w  #0x000,COLOR00(%a6)
        move.w  #0x0f0,COLOR00+2(%a6)
        move.w  #0xf00,COLOR00+4(%a6)
        move.w  #0x00f,COLOR00+6(%a6)
        move.w  #0x2200,BPLCON0(%a6)    /* two planes, colour */
        clr.w   BPLCON1(%a6)
        clr.w   BPLCON2(%a6)
        clr.w   BPL1MOD(%a6)
        clr.w   BPL2MOD(%a6)
        move.w  #0x2c81,DIWSTRT(%a6)
        move.w  #0xf4c1,DIWSTOP(%a6)
        move.w  #0x0038,DDFSTRT(%a6)
        move.w  #0x00d0,DDFSTOP(%a6)
        /* the copper list, copied to chip RAM */
        lea     coplist(%pc),%a0
        lea     COPL,%a1
        move.w  #(coplist_end-coplist)/2-1,%d0
1:      move.w  (%a0)+,(%a1)+
        dbra    %d0,1b
        move.l  #COPL,COP1LC(%a6)
        move.w  #0,COPJMP1(%a6)
        move.w  #0x8380,DMACON(%a6)     /* DMA on: bitplanes, copper */

        /* 0: chip RAM */
        lea     0x10000,%a0
        move.w  #(0x10000/4)-1,%d0
        move.l  #0x12345678,%d1
1:      move.l  %d1,(%a0)+
        rol.l   #3,%d1
        dbra    %d0,1b
        lea     0x10000,%a0
        move.w  #(0x10000/4)-1,%d0
        move.l  #0x12345678,%d1
        moveq   #0,%d2
1:      cmp.l   (%a0)+,%d1
        beq.s   2f
        moveq   #1,%d2
2:      rol.l   #3,%d1
        dbra    %d0,1b
        moveq   #0,%d0
        bsr     result

        /* 1: the overlay off; the ROM's mirror */
        move.w  #0x1234,0x100.w
        moveq   #0,%d2
        cmp.w   #0x1234,0x100.w
        beq.s   1f
        moveq   #1,%d2
1:      move.l  0xf80008,%d1
        cmp.l   0xfc0008,%d1
        beq.s   1f
        moveq   #1,%d2
1:      moveq   #1,%d0
        bsr     result

        /* 2: CIA A timer A, one-shot */
        move.b  #0x7f,CIAA+ICR          /* no CIA interrupts */
        tst.b   CIAA+ICR
        move.b  #0x08,CIAA+CRA          /* one-shot, stopped */
        move.b  #0x00,CIAA+TALO
        move.b  #0x02,CIAA+TAHI         /* 512 E clocks: starts */
        moveq   #1,%d2
        move.l  #100000,%d1
1:      btst    #0,CIAA+ICR
        bne.s   2f
        subq.l  #1,%d1
        bne.s   1b
        bra.s   3f
2:      moveq   #0,%d2
        btst    #0,CIAA+ICR             /* read again: cleared */
        beq.s   3f
        moveq   #1,%d2
3:      moveq   #2,%d0
        bsr     result

        /* 3: VERTB 50 times; CIA A's event counter */
        move.b  CIAA+TODHI,%d3          /* latch, then read low (unlatches) */
        lsl.l   #8,%d3
        move.b  CIAA+TODMID,%d3
        lsl.l   #8,%d3
        move.b  CIAA+TODLO,%d3
        clr.l   VBCNT.w
        move.w  #0xc020,INTENA(%a6)     /* master, VERTB */
        move.w  #0x2000,%sr
1:      cmp.l   #50,VBCNT.w
        blt.s   1b
        move.w  #0x2700,%sr
        move.b  CIAA+TODHI,%d4
        lsl.l   #8,%d4
        move.b  CIAA+TODMID,%d4
        lsl.l   #8,%d4
        move.b  CIAA+TODLO,%d4
        sub.l   %d3,%d4
        moveq   #1,%d2
        cmp.l   #49,%d4
        blt.s   1f
        cmp.l   #51,%d4
        bgt.s   1f
        moveq   #0,%d2
1:      moveq   #3,%d0
        bsr     result

        /* 4: the beam */
        moveq   #1,%d2
        move.w  VHPOSR(%a6),%d1
        nop
        nop
        nop
        nop
        cmp.w   VHPOSR(%a6),%d1
        beq.s   1f
        move.w  VPOSR(%a6),%d1
        btst    #15,%d1                 /* a long frame */
        beq.s   1f
        moveq   #0,%d2
1:      moveq   #4,%d0
        bsr     result

        /* 5: the copper set COPER */
        moveq   #1,%d2
        move.w  INTREQR(%a6),%d1
        btst    #4,%d1
        beq.s   1f
        moveq   #0,%d2
1:      moveq   #5,%d0
        bsr     result

        /* 6: CIA B's event counter over one frame: 313 lines */
        clr.l   VBCNT.w
        move.w  #0x2000,%sr
1:      tst.l   VBCNT.w                 /* to a frame's start */
        beq.s   1b
        move.b  CIAB+TODHI,%d3
        lsl.l   #8,%d3
        move.b  CIAB+TODMID,%d3
        lsl.l   #8,%d3
        move.b  CIAB+TODLO,%d3
1:      cmp.l   #2,VBCNT.w
        blt.s   1b
        move.b  CIAB+TODHI,%d4
        lsl.l   #8,%d4
        move.b  CIAB+TODMID,%d4
        lsl.l   #8,%d4
        move.b  CIAB+TODLO,%d4
        move.w  #0x2700,%sr
        sub.l   %d3,%d4
        moveq   #1,%d2
        cmp.l   #313,%d4
        bne.s   1f
        moveq   #0,%d2
1:      moveq   #6,%d0
        bsr     result

        /* 7: CIA A timer A interrupt at level 2 */
        clr.l   L2CNT.w
        move.b  #0x08,CIAA+CRA          /* one-shot, stopped */
        tst.b   CIAA+ICR
        move.w  #0x0008,INTREQ(%a6)
        move.b  #0x81,CIAA+ICR          /* timer A may interrupt */
        move.w  #0xc008,INTENA(%a6)     /* master, PORTS */
        move.w  #0x2000,%sr
        move.b  #0x00,CIAA+TALO
        move.b  #0x01,CIAA+TAHI         /* 256 E clocks: starts */
        move.l  #50000,%d1
1:      subq.l  #1,%d1
        bne.s   1b
        move.w  #0x2700,%sr
        moveq   #1,%d2
        cmp.l   #1,L2CNT.w
        bne.s   1f
        moveq   #0,%d2
1:      moveq   #7,%d0
        bsr     result

        /* 8: audio */
        move.l  #0x7f80c040,WAVE        /* a waveform of 4 words */
        move.l  #0x00c08040,WAVE+4
        move.l  #0x20e010f0,WAVE+8
        move.l  #0x30d040c0,WAVE+12
        move.l  #WAVE,AUD0LCH(%a6)      /* channel 0: 4 words, period 124 */
        move.w  #4,AUD0LEN(%a6)
        move.w  #124,AUD0PER(%a6)
        move.w  #64,AUD0VOL(%a6)
        move.l  #WAVE+8,AUD0LCH+0x10(%a6)   /* channel 1: 1 word, period 300 */
        move.w  #1,AUD0LEN+0x10(%a6)
        move.w  #300,AUD0PER+0x10(%a6)
        move.w  #32,AUD0VOL+0x10(%a6)
        move.w  #200,AUD0PER+0x30(%a6)  /* channel 3: no DMA */
        move.w  #40,AUD0VOL+0x30(%a6)
        clr.l   A0CNT.w
        clr.l   A1CNT.w
        clr.l   A3CNT.w
        move.w  #0x0780,INTREQ(%a6)
        move.w  #0xc780,INTENA(%a6)     /* master, AUD0..3 */
        move.w  #0x2000,%sr
        move.w  #0x8203,DMACON(%a6)     /* DMA: master, AUD0, AUD1 */
        move.w  #0x1234,AUD0DAT+0x30(%a6)   /* channel 3: one word */
        move.l  VBCNT.w,%d1
        addq.l  #2,%d1
1:      cmp.l   VBCNT.w,%d1             /* two frames */
        bne.s   1b
        move.w  #0x0003,DMACON(%a6)     /* AUD0, AUD1 off */
        move.l  VBCNT.w,%d1
        addq.l  #1,%d1
1:      cmp.l   VBCNT.w,%d1             /* a frame to finish */
        bne.s   1b
        move.l  A0CNT.w,%d3             /* then nothing more */
        move.l  A1CNT.w,%d4
        move.l  VBCNT.w,%d1
        addq.l  #1,%d1
1:      cmp.l   VBCNT.w,%d1
        bne.s   1b
        move.w  #0x2700,%sr
        moveq   #1,%d2
        cmp.l   #10,%d3                 /* channel 0: at least 10 */
        blt.s   1f
        cmp.l   #10,%d4                 /* channel 1: at least 10 */
        blt.s   1f
        cmp.l   A0CNT.w,%d3             /* none after the DMA stopped */
        bne.s   1f
        cmp.l   A1CNT.w,%d4
        bne.s   1f
        cmp.l   #1,A3CNT.w              /* channel 3: once */
        bne.s   1f
        moveq   #0,%d2
1:      moveq   #8,%d0
        bsr     result
        move.w  #0x0780,INTENA(%a6)

        /* done: blue */
        moveq   #9,%d0
        moveq   #2,%d2
        bsr     result
        move.w  #0x2000,%sr
idle:   bra.s   idle

/* result: square d0 green (d2 = 0), red (d2 = 1), blue (d2 = 2) */
result: movem.l %d0-%d3/%a0-%a1,-(%sp)
        mulu    #3,%d0
        addq.w  #2,%d0                  /* byte of x = 16 + 24 n */
        lea     PL0+160*40,%a0
        lea     PL1+160*40,%a1
        add.w   %d0,%a0
        add.w   %d0,%a1
        moveq   #15,%d3
1:      cmp.w   #1,%d2
        beq.s   2f
        st      (%a0)                   /* green or blue: plane 0 */
        st      1(%a0)
2:      tst.w   %d2
        beq.s   3f
        st      (%a1)                   /* red or blue: plane 1 */
        st      1(%a1)
3:      lea     40(%a0),%a0
        lea     40(%a1),%a1
        dbra    %d3,1b
        movem.l (%sp)+,%d0-%d3/%a0-%a1
        rts

level3: move.l  %d0,-(%sp)
        move.w  CUSTOM+INTREQR,%d0
        btst    #5,%d0
        beq.s   1f
        addq.l  #1,VBCNT.w
1:      move.w  #0x0020,CUSTOM+INTREQ   /* VERTB seen (COPER stays: test 5 reads it) */
        move.l  (%sp)+,%d0
        rte

level2: tst.b   CIAA+ICR                /* clears the CIA's request */
        addq.l  #1,L2CNT.w
        move.w  #0x0008,CUSTOM+INTREQ
        rte

level4: movem.l %d0/%a0,-(%sp)
        move.w  CUSTOM+INTREQR,%d0
        lea     A0CNT.w,%a0
        btst    #7,%d0
        beq.s   1f
        addq.l  #1,(%a0)
1:      btst    #8,%d0
        beq.s   1f
        addq.l  #1,4(%a0)
1:      btst    #9,%d0
        beq.s   1f
        addq.l  #1,8(%a0)
1:      btst    #10,%d0
        beq.s   1f
        addq.l  #1,12(%a0)
1:      and.w   #0x0780,%d0
        move.w  %d0,CUSTOM+INTREQ
        movem.l (%sp)+,%d0/%a0
        rte

unexpected:
        move.w  #0x2700,%sr
        move.w  #0x0f00,CUSTOM+COLOR00
        bra.s   unexpected

        .even
coplist:
        .word   BPL1PTH, PL0>>16, BPL1PTL, PL0&0xffff
        .word   BPL2PTH, PL1>>16, BPL2PTL, PL1&0xffff
        .word   COLOR00, 0x0222         /* dark grey above the picture */
        .word   0x2c01, 0xfffe          /* WAIT line $2C */
        .word   COLOR00, 0x0000
        .word   0x4001, 0xfffe          /* WAIT line $40 */
        .word   INTREQ, 0x8010          /* COPER */
        .word   0xf401, 0xfffe          /* WAIT line $F4 */
        .word   COLOR00, 0x0006         /* dark blue below it */
        .word   0xffff, 0xfffe          /* the end */
coplist_end:
