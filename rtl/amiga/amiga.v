// mach68 -- the Amiga (A500: OCS, PAL) in gateware: the 68000 and its chips,
// as model/amiga.c, clock for clock.
//
// CLK is four times the CPU clock (the Amiga's master clock, 28.375 MHz, on a
// board); a colour clock (CCK, one chip-bus slot) is eight CLKs. The model's
// tick (t counts CPU clocks) is the CE edge; the CCK's work (the model's cck)
// is committed at the edges that make t even. Between two such edges are the
// eight CLKs ph 0..7 (ph = {t[0], div}; ph 0 is the CLK after the commit):
//   ph 0    the 68000's access, if one is due: a chip-bus one (its slot was
//           granted at the commit), a custom register's, a CIA's (after its
//           E clock wait); its effects at this CLK's edge. At the same edge
//           Denise takes her copy of the registers she draws with, as the
//           commit left them (as the model's denise() saw them), and she
//           draws the CCK's four hires pixels from it in ph 1..4.
//   ph 1    the 68000's access to the ROM (or to nothing) at its event's
//           start. The coming CCK's slot: its owner and, for a read, its
//           address on port B. A 68000 event that starts at the edge after
//           ph 3 may still take the slot from the blitter, which only loses
//           a read; when the 68000 is the owner here, its read is the one on
//           port B.
//   ph 6    the word under the drive's head asked for (dk_*).
//   ph 7    the commit (at its edge), with port B's word, in the model's
//           order: the disk's word, the keyboard, the bitplanes or the slot's
//           own channel, the audio channels, the copper's wait, the copper,
//           the 68000's grant or the blitter, the beam. A DMA write goes out on port B the CLK
//           after.
// Memory is one space of 16-bit words, a bank of the SDRAM for each kind
// (rtl/amiga/amiga_mem.v): chip RAM in bank 0, slow RAM in 1, the ROM and the
// extended ROM in 2 (at word 0x800000 and 0x840000). A request is high for one
// CLK. Port B carries the chip bus's: in ph 0 the access the commit leaves
// (a DMA write, or the 68000's access to chip or slow RAM in the slot it was
// granted: pb_x high), in ph 2 the coming slot's read, whose word must be on
// pb_q in ph 7. Port A carries the 68000's reads of the ROM (in ph 2 or 6).
// A read's word for the 68000 (port A's, or a pb_x read's) comes on cq with
// cqv, within five CLKs (it takes it at the end of its cycle's third clock;
// a chip read it waited for comes in its slot instead, on pb_q).
//
// Sources: AMIGA-HRM, CIA-DS, M68K-UM (VPA, the E clock); model/amiga.c;
// docs/amiga.md.

`default_nettype none

module amiga #(parameter HZ = 7093790, parameter FAST = 1) (   // FAST 0: no Fast RAM board (its logic left out)
    input  wire        clk,
    input  wire        rst,
    input  wire [20:0] chip_mask,       // chip RAM's size - 1 (bytes): 512 KB 0x7ffff
    input  wire [1:0]  slow_sz,         // slow RAM at $C00000: 0, 512 KB, 1 MB, 1.5 MB
    input  wire        fast_en,         // a Zorro II Fast RAM board: 4 MB, AutoConfig at $E80000
    input  wire        ext_en,          // an extended ROM at $E00000
    input  wire [19:0] rom_mask,        // the ROM's size - 1 (256 KB or 512 KB)
    input  wire        ide_en,          // the A600's Gayle IDE port, an ATAPI CD-ROM drive on it (rtl/amiga/amiga_ide.v)
    // the drive's questions to the I/O processor, its answers
    output wire        io_req,
    output wire [1:0]  io_kind,
    output wire [95:0] io_pkt,
    output wire [15:0] io_limit,
    input  wire        io_bwe,
    input  wire [9:0]  io_ba,
    input  wire [15:0] io_bd,
    input  wire        io_done,
    input  wire [19:0] io_res,
    // memory: port B (the slots' DMA)
    output reg         pb_req,
    output reg         pb_x,            // ph 0's: the commit's access (else ph 2's: the slot's read)
    output reg         pb_we,
    output reg  [1:0]  pb_be,
    output reg  [23:0] pb_a,
    output reg  [15:0] pb_wd,
    input  wire [15:0] pb_q,
    // memory: port A (the 68000's reads of the ROM)
    output reg         pa_req,
    output reg  [23:0] pa_a,
    output reg         pa_we,           // (Fast RAM's writes: the word and its bytes held through the bus cycle)
    output wire [1:0]  pa_be,
    output wire [15:0] pa_wd,
    // the 68000's word (port A's, or a pb_x read's)
    input  wire [15:0] cq,
    input  wire        cqv,             // cq is the word (one CLK)
    // DF0's disk: the word at dk_rpos of track dk_track (cylinder * 2 + side) on dk_q the CLK after dk_req
    output reg         dk_req,
    output wire [7:0]  dk_track,
    output wire [12:0] dk_rpos,
    input  wire [15:0] dk_q,
    input  wire        dk_present,
    input  wire        dk_wprot,
    output reg         dk_we,           // a word written at dk_pos of dk_track (the motor on, a disk in, not protected)
    output reg  [12:0] dk_pos,          // the word under the head
    output reg  [15:0] dk_wd,
    output wire        dk_motor,
    // the keyboard (a byte as the keyboard sends it: rotated, inverted) and the mouse
    input  wire        kb_push,
    input  wire [7:0]  kb_byte,
    input  wire        ms_v,            // the mouse moved (one CLK)
    input  wire [7:0]  ms_dx, ms_dy,
    input  wire [1:0]  ms_btn,          // 1 left, 2 right
    // the picture: four hires pixels a CCK, one a CLK in ph 3..6
    output reg         px_en,
    output reg  [9:0]  px_x,
    output reg  [8:0]  px_y,
    output reg  [12:0] px_c,            // {half-brite, the colour register's 12 bits}
    output reg         frame,           // one CLK: a frame begins
    output reg         ln_start,        // one CLK: a line begins, ln_v (0: a frame's first), the frame ln_fl lines long
    output reg  [8:0]  ln_v,
    output reg  [8:0]  ln_fl,
    output reg  signed [15:0] aud_l,    // the sound: channels 0 and 3, each its byte times its volume (0..64)
    output reg  signed [15:0] aud_r,    // channels 1 and 2
    output reg  [63:0] t,               // CPU clocks since power on
    output wire        commit_o,        // this CLK's edge commits a CCK
    output wire        cpu_boundary,
    output wire        cpu_halted
);

// ------------------------------------------------------------------ clocks
reg  [1:0]  div;
wire        ce = div == 2'd3;
reg         on;
wire        tick = ce && on;
wire [2:0]  ph = {t[0], div};
wire        commit = tick && t[0];      // this edge makes t even: a CCK
assign      commit_o = commit;
reg  [3:0]  ediv;
wire        eclk = tick && ediv == 4'd9;

// ------------------------------------------------------------------ the 68000
wire        b_cyc, b_start, b_end, cpu_reset_out, cpu_at_decode;
wire [2:0]  b_kind, b_fc;
wire [23:0] b_addr;
wire        b_uds, b_lds;
wire [15:0] b_dout;
wire [7:0]  b_n;
wire        b_rdy;
reg  [2:0]  ipl_ev;
wire [2:0]  ipl_now;
reg  [15:0] bc_rd;
m68 cpu (
    .clk(clk), .rst(rst), .ce(ce), .run(1'b1), .step(1'b0), .ipl(b_start ? ipl_now : ipl_ev),
    .bus_cyc(b_cyc), .bus_kind(b_kind), .bus_addr(b_addr), .bus_fc(b_fc), .bus_uds(b_uds), .bus_lds(b_lds),
    .bus_dout(b_dout), .bus_n(b_n), .bus_start(b_start), .bus_end(b_end), .bus_din(bc_rd), .bus_rdy(b_rdy),
    .bus_berr(1'b0), .bus_avec(1'b1), .reset_out(cpu_reset_out), .at_decode(cpu_at_decode),
    .boundary(cpu_boundary), .halted(cpu_halted)
);
localparam K_IDLE = 3'd1, K_RD = 3'd2, K_WR = 3'd3, K_IACK = 3'd4;

// ------------------------------------------------------------------ the registers
reg  [15:0] dmacon, intena, intreq, adkcon, bplcon0, bplcon1, bplcon2, diwstrt, diwstop, copcon;
reg  [7:0]  ddfstrt, ddfstop;
reg  [15:0] bpl1mod, bpl2mod;
reg  [20:0] bplpt [0:5];
reg  [15:0] bpldat [0:5], shift [0:5], shift_old [0:5];
reg  [9:0]  shift_start; reg shift_valid;
reg  [20:0] cop1lc, cop2lc, cop_pc;
reg  [11:0] color [0:31];
reg  [2:0]  cop_state;                  // 0 IR1, 1 IR2, 2 waiting, 3 stopped, 4 woken
reg  [15:0] cop_ir1, cop_ir2;
reg         cop_skip;
reg         lof;
reg  [8:0]  vpos, frame_lines;
reg  [7:0]  hpos;
reg         fetch_on, fetch_last, vdiw;
// the blitter
reg  [15:0] bltcon0, bltcon1, bltafwm, bltalwm;
reg  [20:0] bltpt [0:3];                // A, B, C, D
reg  [15:0] bltmod [0:3];
reg  [15:0] bltdat [0:3];
reg  [15:0] blt_aold, blt_bold;
reg  [6:0]  blt_w, blt_x;
reg  [10:0] blt_h, blt_y;
reg         blt_busy, blt_zero, blt_fill, blt_sing_done;
reg  [2:0]  blt_seq [0:3];
reg  [2:0]  blt_nseq, blt_step;
reg  [1:0]  blt_run;                    // slots in a row the blitter took while the 68000 waited (to 3)
// the sprites
reg  [15:0] spr_pos [0:7], spr_ctl [0:7], spr_data [0:7], spr_datb [0:7];
reg  [20:0] spr_pt [0:7];
reg  [2:0]  spr_state [0:7];
reg  [7:0]  spr_armed;
// the disk
reg  [20:0] dskpt;
reg  [15:0] dsklen_prev, dsksync, dskbyt;
reg         dsk_on, dsk_wsync, dsk_write;
reg  [13:0] dsk_left, dsk_len, dsk_taken, dsk_fetched;
reg  [15:0] dsk_fifo [0:7];
reg  [2:0]  dsk_fh; reg [3:0] dsk_fn;
reg  signed [9:0] dk_rem;               // the clocks to the next word under the head (the model's dsk_next - t)
reg  [6:0]  d_cyl; reg d_side, d_motor, d_sel, d_step, d_chng;
assign dk_track = {d_cyl, d_side};
assign dk_motor = d_motor;
assign dk_rpos = dk_pos == 13'd6333 ? 13'd0 : dk_pos + 13'd1;
// Paula's audio: the four channels (model/amiga.c's audio())
reg  [20:0] aud_lc [0:3], aud_pt [0:3];
reg  [15:0] aud_len [0:3], aud_per [0:3], aud_dat [0:3], aud_buf [0:3], aud_lenctr [0:3], aud_perctr [0:3];
reg  [6:0]  aud_vol [0:3];
reg  [2:0]  aud_state [0:3];
reg  [3:0]  aud_req, aud_datw;
// the keyboard and the mouse
reg  [7:0]  kb_q [0:15];                // the bytes waiting (LUT RAM: no reset)
reg  [3:0]  kb_head, kb_tail;
reg  [1:0]  kb_pup;                     // the power-up stream's bytes still to send first: $FD, $FE
reg         kb_wait, kb_hs;
reg  signed [23:0] kb_rem;              // the clocks to when the keyboard may send (the model's kb_next - t)
reg  [7:0]  ms_x, ms_y; reg [1:0] ms_b;
integer i;

// the values several steps of one CLK change, worked out in order (blocking), stored at the CLK's end
reg  [15:0] n_intreq, n_bplcon0;
reg  [20:0] n_bplpt [0:5];
reg  [20:0] n_cop1lc;
reg  [9:0]  n_shift_start; reg n_shift_valid;
reg  [2:0]  n_fh; reg [3:0] n_fn; reg [13:0] n_left, n_taken; reg n_on, n_wsync;
reg         pushed; reg [15:0] pushed_w;

function dma_on; input [15:0] dc; input integer b; dma_on = dc[9] && dc[b]; endfunction

// ------------------------------------------------------------------ the 68000's bus cycle (its state)
localparam DEV_CHIP = 4'd0, DEV_SLOW = 4'd1, DEV_CUSTOM = 4'd2, DEV_CIA = 4'd3, DEV_ROM = 4'd4, DEV_EXT = 4'd5, DEV_NONE = 4'd6, DEV_IDE = 4'd7,
           DEV_FAST = 4'd8, DEV_ACFG = 4'd9;
reg         bc_v, bc_done, bc_wants, bc_got, bc_rdv, bc_spec;
reg  [2:0]  bc_k;
reg  [3:0]  bc_dev;
// the Fast RAM board: unconfigured (its AutoConfig at $E80000), configured (at fast_base), or shut up
reg  [1:0]  fast_cfg; reg [3:0] fast_base;
assign pa_be = {bc_u, bc_l};
assign pa_wd = bc_wd;
reg  [23:0] bc_a;
reg         bc_u, bc_l;
reg  [15:0] bc_wd;
reg  [15:0] bc_cnt, bc_x;
reg  [7:0]  bc_w;
reg         rst_req;

// ------------------------------------------------------------------ the CIAs
wire [7:0]  ciaa_pa, ciaa_pb, ciab_pa, ciab_pb, ciaa_cra, ciaa_rd, ciab_rd;
wire        ciaa_irq, ciab_irq;
wire        ide_int2;
wire [15:0] cia_bits = {2'b00, ciab_irq, 9'd0, ciaa_irq | ide_int2, 3'd0};   // (and Gayle's line, on PORTS too)
wire [3:0]  d_status = d_sel ? {~d_motor, d_cyl != 7'd0, ~(dk_present && dk_wprot), d_chng} : 4'hf;
wire [7:0]  ciaa_pa_in = {1'b1, ~ms_b[0], d_status, 2'b11};
reg         rst_now;
wire        chips_rst = rst || rst_now;
wire        ovl = ciaa_pa[0];
wire        acc_now;
wire        cia_acc = acc_now && bc_k != K_IACK && bc_dev == DEV_CIA;
wire        cia_we = bc_k == K_WR;
wire        ciaa_acc = cia_acc && !bc_a[12] && (!cia_we || bc_l);
wire        ciab_acc = cia_acc && !bc_a[13] && (!cia_we || bc_u);
// the commit's events for them: a line's sync (CIA B's TOD), a frame's (CIA A's), the keyboard's byte, the index
wire        line_end = hpos == 8'd226;
wire        tod_b = commit && line_end;
wire        tod_a = tod_b && vpos + 9'd1 >= frame_lines;
wire [1:0]  to_cck = t[0] ? 2'd1 : 2'd2; // clocks to the coming CCK
wire        kb_due = kb_rem <= $signed({22'd0, to_cck});
wire        kb_send = !kb_wait && !ciaa_cra[6] && (kb_pup != 2'd0 || kb_head != kb_tail) && kb_due;
wire [7:0]  kb_byte_n = kb_pup == 2'd2 ? 8'h04 : kb_pup == 2'd1 ? 8'h02 : kb_q[kb_head];   // ($FD, $FE as sent: rotated, inverted)
wire        dk_due = dk_rem <= $signed({8'd0, to_cck});
wire        dk_index = dk_due && dk_rpos == 13'd0 && dk_present && d_motor;
amiga_cia cia_a (
    .clk(clk), .rst(chips_rst), .acc(ciaa_acc), .we(cia_we), .rs(bc_a[11:8]), .wd(bc_wd[7:0]), .rd(ciaa_rd),
    .eclk(eclk), .tod(tod_a), .sp_in(commit && kb_send), .sp_byte(kb_byte_n), .flag(1'b0),
    .pa_in(ciaa_pa_in), .pb_in(8'hff), .pa_out(ciaa_pa), .pb_out(ciaa_pb), .cra_o(ciaa_cra), .irq(ciaa_irq)
);
amiga_cia cia_b (
    .clk(clk), .rst(chips_rst), .acc(ciab_acc), .we(cia_we), .rs(bc_a[11:8]), .wd(bc_wd[15:8]), .rd(ciab_rd),
    .eclk(eclk), .tod(tod_b), .sp_in(1'b0), .sp_byte(8'h00), .flag(commit && dk_index),
    .pa_in(8'hff), .pb_in(8'hff), .pa_out(ciab_pa), .pb_out(ciab_pb), .cra_o(), .irq(ciab_irq)
);

// ------------------------------------------------------------------ Gayle's IDE port and its CD-ROM drive (a setting)
wire [15:0] ide_rd;
amiga_ide ide (
    .clk(clk), .rst(rst || !ide_en), .step(commit),
    .acc(acc_now && bc_dev == DEV_IDE && bc_k != K_IACK), .we(bc_k == K_WR), .a(bc_a), .uds(bc_u), .lds(bc_l), .wd(bc_wd),
    .rd(ide_rd), .int2(ide_int2),
    .io_req(io_req), .io_kind(io_kind), .io_pkt(io_pkt), .io_limit(io_limit),
    .io_bwe(io_bwe), .io_ba(io_ba), .io_bd(io_bd), .io_done(io_done), .io_res(io_res)
);

// ------------------------------------------------------------------ Paula's interrupts
function [2:0] level_of; input [13:0] b;
    level_of = b[13] ? 3'd6 : |b[12:11] ? 3'd5 : |b[10:7] ? 3'd4 : |b[6:4] ? 3'd3 : b[3] ? 3'd2 : |b[2:0] ? 3'd1 : 3'd0;
endfunction
wire [15:0] intreq_eff = intreq | cia_bits;
assign ipl_now = intena[14] ? level_of(intena[13:0] & intreq_eff[13:0]) : 3'd0;

// ------------------------------------------------------------------ the 68000's bus cycle
wire [7:0]  e_w = 8'd8 + (ediv == 4'd0 ? 8'd0 : 8'd10 - {4'd0, ediv});
function [3:0] device; input [23:0] a; input wr; input ov; input [1:0] ss; input ee; input ie; input [1:0] fc; input [3:0] fb;
    reg [3:0] fo;
    begin
        fo = a[23:20] - fb;
        if (a < 24'h200000) device = (!wr && ov) ? DEV_ROM : DEV_CHIP;
        else if (fc == 2'd1 && fo[3:2] == 2'b00) device = DEV_FAST;
        else if (fc == 2'd0 && a[23:16] == 8'he8) device = DEV_ACFG;
        else if (a[23:16] == 8'hbf) device = DEV_CIA;
        else if (a >= 24'hc00000 && a < 24'hd80000) device = (a[20:19] < ss) ? DEV_SLOW : DEV_NONE;
        else if (a[23:16] == 8'hdf) device = DEV_CUSTOM;
        else if (ie && ((a >= 24'hda0000 && a < 24'hdc0000) || a[23:16] == 8'hde)) device = DEV_IDE;
        else if (a >= 24'hf80000) device = wr ? DEV_NONE : DEV_ROM;
        else if (a >= 24'he00000 && a < 24'he80000 && ee) device = wr ? DEV_NONE : DEV_EXT;
        else device = DEV_NONE;
    end
endfunction
wire [3:0]  b_dev = device(b_addr, b_kind == K_WR, ovl, slow_sz, ext_en, ide_en, (FAST != 0 && fast_en) ? fast_cfg : 2'd2, fast_base);
wire        b_chipbus = (b_kind == K_RD || b_kind == K_WR) && (b_dev == DEV_CHIP || b_dev == DEV_SLOW || b_dev == DEV_CUSTOM);
wire        b_evia = b_kind == K_IACK || b_dev == DEV_CIA;
// the access: a chip-bus one at ph 0 after its grant, a CIA's (or an acknowledge's) at ph 0 after its wait, any other at its first ph 1
assign      acc_now = bc_v && !bc_done && on &&
                      (bc_wants ? (div == 2'd0 && bc_got) :
                       (bc_k == K_IACK || bc_dev == DEV_CIA || bc_dev == DEV_IDE) ? (div == 2'd0 && bc_cnt == {8'd0, bc_w}) : div == 2'd1);
wire        cpu_wants = bc_v && bc_wants && !bc_got;
wire [8:0]  a_reg = {bc_a[8:1], 1'b0};
wire [15:0] cw_val = bc_u && bc_l ? bc_wd : bc_u ? {bc_wd[15:8], bc_wd[15:8]} : {bc_wd[7:0], bc_wd[7:0]};
// the Fast RAM board's AutoConfig nibble at a word (model/amiga.c's acfg_read): its bytes, two words each, in
// D15-D12, all but the first byte's inverted. Zorro II, to be added to the free list, 4 MB; product 1 of $0D68.
function [3:0] acfg_nib; input [6:0] w;
    reg [7:0] v;
    begin
        case (w[6:1])
        6'd0: v = 8'he7;  6'd1: v = 8'h01;  6'd2: v = 8'h80;  6'd4: v = 8'h0d;  6'd5: v = 8'h68;  6'd9: v = 8'h68;
        default: v = 8'h00;
        endcase
        acfg_nib = (w[0] ? v[3:0] : v[7:4]) ^ ((w >= 7'd2 && !(w >= 7'h20 && w < 7'h22)) ? 4'hf : 4'h0);
    end
endfunction
// the word a byte address of a device is at
// (bank 0 chip RAM; 1 slow RAM; 2 the ROMs at 0, the extended ROM at 512 KB, Fast RAM at 4 MB)
function [23:0] mem_a; input [3:0] d; input [23:0] a; input [20:0] cm; input [19:0] rm; input [3:0] fb;
    reg [20:0] c; reg [19:0] r; reg [3:0] fo;
    begin
        c = a[20:0] & cm; r = a[19:0] & rm; fo = a[23:20] - fb;
        case (d)
        DEV_CHIP: mem_a = {4'b0000, c[20:1]};
        DEV_SLOW: mem_a = {4'b0100, a[20:1]};
        DEV_EXT:  mem_a = {6'b100001, a[18:1]};
        DEV_FAST: mem_a = {3'b101, fo[1:0], a[19:1]};
        default:  mem_a = {5'b10000, r[19:1]};
        endcase
    end
endfunction
function [23:0] chip_w; input [20:0] a; input [20:0] cm; reg [20:0] c; begin c = a & cm; chip_w = {4'b0000, c[20:1]}; end endfunction
assign b_rdy = bc_done && bc_cnt >= bc_x && !bc_rdv;

// ------------------------------------------------------------------ custom registers: reads
function [15:0] custom_rd; input [8:0] r;
    case (r)
    9'h002: custom_rd = dmacon | (blt_busy ? 16'h4000 : 16'h0) | (blt_zero ? 16'h2000 : 16'h0);
    9'h004: custom_rd = {lof, 14'd0, vpos[8]};
    9'h006: custom_rd = {vpos[7:0], hpos};
    9'h00a: custom_rd = {ms_y, ms_x};
    9'h00c: custom_rd = 16'h0000;
    9'h010: custom_rd = adkcon;
    9'h016: custom_rd = ms_b[1] ? 16'hfb00 : 16'hff00;
    9'h018: custom_rd = 16'h3000;
    9'h01a: custom_rd = {1'b1, dsk_on, dsk_write, dskbyt == dsksync, 4'h0, dskbyt[7:0]};
    9'h01c: custom_rd = intena;
    9'h01e: custom_rd = intreq_eff;
    default: custom_rd = 16'hffff;
    endcase
endfunction

// ------------------------------------------------------------------ the coming CCK's slot (in ph 4..7 its inputs hold still)
wire [8:0]  vdiw_start = {1'b0, diwstrt[15:8]};
wire [8:0]  vdiw_stop  = {~diwstop[15], diwstop[15:8]};
wire        vdiw_n = vpos >= vdiw_start && vpos < vdiw_stop;
wire [2:0]  planes = bplcon0[14:12];
wire        hires = bplcon0[15];
wire        fstart = !fetch_on && hpos == ddfstrt && vdiw_n && planes != 3'd0 && dma_on(dmacon, 8);
wire        fon = fetch_on || fstart;
wire [7:0]  foff8 = hpos - ddfstrt;
wire [2:0]  foff = foff8[2:0];
reg  [2:0]  fplane;                     // 7: none
always @* begin
    if (hires) case (foff[1:0]) 2'd0: fplane = 3'd3; 2'd1: fplane = 3'd1; 2'd2: fplane = 3'd2; default: fplane = 3'd0; endcase
    else case (foff) 3'd1: fplane = 3'd3; 3'd2: fplane = 3'd5; 3'd3: fplane = 3'd1; 3'd5: fplane = 3'd2;
                     3'd6: fplane = 3'd4; 3'd7: fplane = 3'd0; default: fplane = 3'd7; endcase
end
wire        bpl_take = fon && fplane != 3'd7 && fplane < planes;
wire        fixed = hpos == 8'he2 || hpos == 8'h01 || hpos == 8'h03 || hpos == 8'h05 || (hpos >= 8'h07 && hpos <= 8'h33 && hpos[0]);
wire        is_spr = hpos >= 8'h15 && hpos <= 8'h33;
wire [7:0]  sprh = hpos - 8'h15;
wire [2:0]  spn = sprh[4:2];
wire        sp2 = sprh[1];
wire        is_dsk = hpos == 8'h07 || hpos == 8'h09 || hpos == 8'h0b;
wire        is_aud = hpos == 8'h0d || hpos == 8'h0f || hpos == 8'h11 || hpos == 8'h13;
wire [7:0]  audh = hpos - 8'h0d;
wire [1:0]  aun = audh[2:1];
wire        aud_rd = dmacon[9] && dmacon[aun] && aud_req[aun];
wire        spr_dma = dma_on(dmacon, 5) && vpos >= 9'd25 && vpos < frame_lines - 9'd1;
wire [8:0]  s_vstart = {spr_ctl[spn][2], spr_pos[spn][15:8]};
wire [8:0]  s_vstop  = {spr_ctl[spn][1], spr_ctl[spn][15:8]};
wire [2:0]  s_st1 = (spr_state[spn] == 3'd2 && vpos == s_vstop) ? 3'd0 : spr_state[spn];
wire [2:0]  s_st0 = (s_st1 == 3'd1 && vpos == s_vstart) ? 3'd2 : s_st1;      // the first word's state
wire        spr_rd = sp2 ? (spr_state[spn] == 3'd4 || spr_state[spn] == 3'd5) : (s_st0 == 3'd0 || s_st0 == 3'd2);
// the disk: its word this CCK (before the slot), then the slot
wire        dsk_dma = dsk_on && dma_on(dmacon, 4);
wire        d_pop = dk_due && dsk_dma && dsk_write && dsk_fn != 4'd0;
wire        d_on_after = dsk_on && !(d_pop && dsk_left == 14'd1);
wire [3:0]  d_fn_after = dsk_fn - {3'd0, d_pop};
wire        dsk_rd = dsk_write && d_on_after && dma_on(dmacon, 4) && dsk_fetched < dsk_len && d_fn_after < 4'd8;
// the copper: its wait, then its slot
function cop_ge; input [15:0] ir1, ir2; input [8:0] v; input [7:0] h;
    reg [7:0] vm, hm;
    begin
        vm = {1'b1, ir2[14:8]}; hm = {ir2[7:1], 1'b0};
        cop_ge = (v[7:0] & vm) > (ir1[15:8] & vm) || ((v[7:0] & vm) == (ir1[15:8] & vm) && ({h[6:0], 1'b0} & hm) >= ({ir1[7:1], 1'b0} & hm));
    end
endfunction
wire [2:0]  cop_st = (cop_state == 3'd2 && cop_ge(cop_ir1, cop_ir2, vpos, hpos)) ? 3'd4 : cop_state;
wire        cop_take = dma_on(dmacon, 7) && (cop_st == 3'd0 || cop_st == 3'd1 || cop_st == 3'd4);
wire        blt_can = blt_busy && dma_on(dmacon, 6);
wire        cpu_ok = !blt_busy || !dma_on(dmacon, 6) || (!dmacon[10] && blt_run == 2'd3);
localparam BS_IDLE = 3'd0, BS_A = 3'd1, BS_B = 3'd2, BS_C = 3'd3, BS_D = 3'd4;
wire [2:0]  blt_kind = blt_seq[blt_step[1:0]];
localparam O_NONE = 3'd0, O_BPL = 3'd1, O_SPR = 3'd2, O_DSK = 3'd3, O_COP = 3'd4, O_CPU = 3'd5, O_BLT = 3'd6, O_FIX = 3'd7;
reg  [2:0]  owner;
reg         own_rd;
reg  [20:0] own_a;
always @* begin
    owner = O_NONE; own_rd = 1'b0; own_a = 21'd0;
    if (bpl_take) begin owner = O_BPL; own_rd = 1'b1; own_a = bplpt[fplane]; end
    else if (fixed) begin
        owner = O_FIX;
        if (is_spr && spr_dma) begin owner = O_SPR; own_rd = spr_rd; own_a = spr_pt[spn]; end
        else if (is_dsk) begin owner = O_DSK; own_rd = dsk_rd; own_a = dskpt; end
        else if (is_aud) begin own_rd = aud_rd; own_a = aud_pt[aun]; end
    end else if (!hpos[0] && cop_take) begin owner = O_COP; own_rd = cop_st != 3'd4; own_a = cop_pc; end
    else if (!hpos[0] && cpu_wants && cpu_ok) owner = O_CPU;
    else if (blt_can) begin
        owner = O_BLT;
        case (blt_kind)
        BS_A: begin own_rd = 1'b1; own_a = bltpt[0]; end
        BS_B: begin own_rd = 1'b1; own_a = bltpt[1]; end
        BS_C: begin own_rd = 1'b1; own_a = bltpt[2]; end
        default: ;
        endcase
    end
end

// ------------------------------------------------------------------ the blitter's arithmetic (its D slot)
function [15:0] minterm; input [7:0] lf; input [15:0] a, b, c;
    minterm = (lf[0] ? ~a & ~b & ~c : 16'h0) | (lf[1] ? ~a & ~b & c : 16'h0) | (lf[2] ? ~a & b & ~c : 16'h0) | (lf[3] ? ~a & b & c : 16'h0)
            | (lf[4] ?  a & ~b & ~c : 16'h0) | (lf[5] ?  a & ~b & c : 16'h0) | (lf[6] ?  a & b & ~c : 16'h0) | (lf[7] ?  a & b & c : 16'h0);
endfunction
wire        b_desc = bltcon1[1];
wire [3:0]  b_ash = bltcon0[15:12], b_bsh = bltcon1[15:12];
wire [15:0] b_am = bltdat[0] & (blt_x == 7'd0 ? bltafwm : 16'hffff) & (blt_x == blt_w - 7'd1 ? bltalwm : 16'hffff);
// a funnel: ascending, the low half of {old, new} >> shift; descending, the high half of {new, old} << shift,
// which is the low half of {new, old} >> (16 - shift)
wire [31:0] b_ac = (b_desc ? {b_am, blt_aold} : {blt_aold, b_am}) >> (b_desc ? 5'd16 - {1'b0, b_ash} : {1'b0, b_ash});
wire [31:0] b_bc = (b_desc ? {bltdat[1], blt_bold} : {blt_bold, bltdat[1]}) >> (b_desc ? 5'd16 - {1'b0, b_bsh} : {1'b0, b_bsh});
wire [15:0] b_as = b_ac[15:0];
wire [15:0] b_bs = b_bc[15:0];
wire [15:0] b_d0 = minterm(bltcon0[7:0], b_as, b_bs, bltdat[2]);
reg  [15:0] b_dfill; reg bf_c;
integer fi;
always @* begin
    bf_c = blt_fill; b_dfill = 16'h0;
    for (fi = 0; fi < 16; fi = fi + 1) begin
        if (b_d0[fi]) bf_c = ~bf_c;
        b_dfill[fi] = bltcon1[3] ? (bf_c | b_d0[fi]) : bf_c;
    end
end
wire        b_filling = b_desc && (bltcon1[4] || bltcon1[3]);
wire [15:0] b_d = b_filling ? b_dfill : b_d0;
wire [15:0] l_dot = bltdat[0] >> b_ash;
wire [15:0] l_tex = bltdat[1][4'd15 - b_bsh] ? 16'hffff : 16'h0;
wire [15:0] l_d = minterm(bltcon0[7:0], l_dot, l_tex, bltdat[2]);
function [20:0] sx; input [15:0] m; sx = {{5{m[15]}}, m}; endfunction

// ------------------------------------------------------------------ Denise: the CCK committed, its pixels in ph 1..4
reg  [7:0]  dn_h; reg [8:0] dn_v; reg dn_go, dn_valid; reg [9:0] dn_start;
// Denise's copy of what she draws with, taken at ph 0 (at the edge the 68000's custom write lands at: she keeps the old values)
reg  [11:0] d_color [0:31];
reg  [15:0] d_bplcon0, d_bplcon1, d_bplcon2, d_diwstrt, d_diwstop;
reg  [15:0] d_spos [0:7], d_sctl [0:7], d_sdata [0:7], d_sdatb [0:7];
reg  [7:0]  d_armed;
reg  [15:0] d_shift [0:5], d_shold [0:5];
wire [2:0]  d_planes = d_bplcon0[14:12];
wire        d_hires = d_bplcon0[15];
reg  [1:0]  dn_i; reg dn_on;
reg         dp_en; reg [9:0] dp_x; reg [8:0] dp_y; reg [5:0] dp_ci;   // a pixel whose colour is looked up next
// one pixel at hires x (the CCK committed: its vdiw is live, its shifters' start in dn_start): {half-brite, the colour
// register's number}; the colour is looked up a CLK later (a register between the two keeps synthesis from copying all
// of this into the 32-way choice)
function [5:0] pixel; input [9:0] dx;
    reg in_win; reg signed [11:0] rel0, rel, pke, pko; reg [4:0] je, jo; reg ve, vo; reg [31:0] w;
    reg [5:0] pf; reg [4:0] sc; reg [2:0] spair; reg spr; integer k;
    reg [9:0] sd; reg [3:0] si; reg [15:0] sbits;
    begin
        in_win = vdiw && dx >= {1'b0, d_diwstrt[7:0], 1'b0} && dx < {1'b1, d_diwstop[7:0], 1'b0};
        // the playfield: one subtraction for the odd planes' scroll, one for the even's; a plane's bit is bit 15 - k of
        // {the word before, the word} for k = (x - the shifters' start, in the mode's pixels) - scroll, in -16..15
        rel0 = $signed({2'b00, dx}) - $signed({2'b00, dn_start});
        rel = d_hires ? rel0 : (rel0 >>> 1);
        pke = rel - $signed({7'd0, d_hires ? {d_bplcon1[3:0], 1'b0} : {1'b0, d_bplcon1[3:0]}});
        pko = rel - $signed({7'd0, d_hires ? {d_bplcon1[7:4], 1'b0} : {1'b0, d_bplcon1[7:4]}});
        ve = pke >= -16 && pke < 16; vo = pko >= -16 && pko < 16;
        je = 5'd15 - pke[4:0]; jo = 5'd15 - pko[4:0];
        for (k = 0; k < 6; k = k + 1) begin
            w = {d_shold[k], d_shift[k]};
            pf[k] = in_win && dn_valid && k < d_planes && (k[0] ? (vo && w[jo]) : (ve && w[je]));
        end
        // the sprites: each one's two bits here (0..15 lores pixels from its start, armed)
        for (k = 0; k < 8; k = k + 1) begin
            sd = {1'b0, dx[9:1]} - {1'b0, d_spos[k][7:0], d_sctl[k][0]};
            si = 4'd15 - sd[3:0];
            sbits[2*k +: 2] = (d_armed[k] && sd[9:4] == 6'd0) ? {d_sdatb[k][si], d_sdata[k][si]} : 2'd0;
        end
        // the first pair with a pixel (inside the window)
        sc = 5'd0; spair = 3'd4;
        for (k = 3; k >= 0; k = k - 1)
            if (in_win) begin
                if (d_sctl[2*k+1][7]) begin
                    if (sbits[4*k +: 4] != 4'd0) begin sc = {1'b1, sbits[4*k+2 +: 2], sbits[4*k +: 2]}; spair = k[2:0]; end
                end else if (sbits[4*k +: 2] != 2'd0) begin sc = {1'b1, k[1:0], sbits[4*k +: 2]}; spair = k[2:0]; end
                else if (sbits[4*k+2 +: 2] != 2'd0) begin sc = {1'b1, k[1:0], sbits[4*k+2 +: 2]}; spair = k[2:0]; end
            end
        // one colour register: the sprite's or the playfield's (extra half-brite: half of it)
        spr = sc != 5'd0 && (spair < d_bplcon2[2:0] || pf == 6'd0);
        pixel = {!spr && d_planes == 3'd6 && !d_bplcon0[11] && !d_hires && pf[5], spr ? sc : pf[4:0]};
    end
endfunction

// ------------------------------------------------------------------ the custom registers written (the 68000's at ph 4, the copper's at the commit)
task blit_start; input [6:0] w; input [10:0] h;
    reg [2:0] n; reg [2:0] q0, q1, q2, q3;
    begin
        blt_w <= w; blt_h <= h; blt_x <= 0; blt_y <= 0;
        blt_busy <= 1'b1; blt_zero <= 1'b1; blt_aold <= 0; blt_bold <= 0;
        blt_fill <= bltcon1[2]; blt_sing_done <= 1'b0; blt_step <= 0;
        n = 0; q0 = BS_IDLE; q1 = BS_IDLE; q2 = BS_IDLE; q3 = BS_IDLE;
        if (bltcon1[0]) begin q0 = BS_C; q1 = BS_D; n = 3'd4; end
        else begin
            if (bltcon0[11]) begin q0 = BS_A; n = 3'd1; end
            if (bltcon0[10]) begin if (n == 3'd0) q0 = BS_B; else q1 = BS_B; n = n + 3'd1; end
            if (bltcon0[9]) begin case (n) 3'd0: q0 = BS_C; 3'd1: q1 = BS_C; default: q2 = BS_C; endcase n = n + 3'd1; end
            if (n == 3'd0) n = 3'd1;
            case (n) 3'd1: q1 = BS_D; 3'd2: q2 = BS_D; default: q3 = BS_D; endcase
            n = n + 3'd1;
        end
        blt_seq[0] <= q0; blt_seq[1] <= q1; blt_seq[2] <= q2; blt_seq[3] <= q3; blt_nseq <= n;
    end
endtask

task load_shifters; input [15:0] w0;
    begin
        for (i = 0; i < 6; i = i + 1) begin shift_old[i] <= shift[i]; shift[i] <= i == 0 ? w0 : bpldat[i]; end
        n_shift_start = {hpos, 2'b00} + 10'd6; n_shift_valid = 1'b1;
    end
endtask

task custom_write; input [8:0] r; input [15:0] v;
    begin
        case (r)
        9'h020: dskpt[20:16] <= v[4:0];
        9'h022: dskpt[15:0] <= {v[15:1], 1'b0};
        9'h024: begin
            if (v[15] && dsklen_prev[15]) begin
                dsk_on <= 1'b1; dsk_left <= v[13:0]; dsk_len <= v[13:0]; dsk_write <= v[14];
                dsk_fh <= 0; dsk_fn <= 0; dsk_taken <= 0; dsk_fetched <= 0;
                dsk_wsync <= !v[14] && adkcon[10];
            end else if (!v[15]) dsk_on <= 1'b0;
            dsklen_prev <= v;
        end
        9'h02a: lof <= v[15];
        9'h02e: copcon <= v;
        9'h036: begin ms_x <= v[7:0]; ms_y <= v[15:8]; end
        9'h040: bltcon0 <= v;
        9'h042: bltcon1 <= v;
        9'h044: bltafwm <= v;
        9'h046: bltalwm <= v;
        9'h048: bltpt[2][20:16] <= v[4:0];  9'h04a: bltpt[2][15:0] <= {v[15:1], 1'b0};
        9'h04c: bltpt[1][20:16] <= v[4:0];  9'h04e: bltpt[1][15:0] <= {v[15:1], 1'b0};
        9'h050: bltpt[0][20:16] <= v[4:0];  9'h052: bltpt[0][15:0] <= {v[15:1], 1'b0};
        9'h054: bltpt[3][20:16] <= v[4:0];  9'h056: bltpt[3][15:0] <= {v[15:1], 1'b0};
        9'h058: blit_start(v[5:0] == 6'd0 ? 7'd64 : {1'b0, v[5:0]}, v[15:6] == 10'd0 ? 11'd1024 : {1'b0, v[15:6]});
        9'h060: bltmod[2] <= {v[15:1], 1'b0};
        9'h062: bltmod[1] <= {v[15:1], 1'b0};
        9'h064: bltmod[0] <= {v[15:1], 1'b0};
        9'h066: bltmod[3] <= {v[15:1], 1'b0};
        9'h070: bltdat[2] <= v;
        9'h072: bltdat[1] <= v;
        9'h074: bltdat[0] <= v;
        9'h07e: dsksync <= v;
        9'h080: n_cop1lc[20:16] = v[4:0];   9'h082: n_cop1lc[15:0] = {v[15:1], 1'b0};
        9'h084: cop2lc[20:16] <= v[4:0];    9'h086: cop2lc[15:0] <= {v[15:1], 1'b0};
        9'h088: begin cop_pc <= n_cop1lc; cop_state <= 3'd0; end
        9'h08a: begin cop_pc <= cop2lc; cop_state <= 3'd0; end
        9'h08e: diwstrt <= v;
        9'h090: diwstop <= v;
        9'h092: ddfstrt <= v[7:0] & 8'hfc;
        9'h094: ddfstop <= v[7:0] & 8'hfc;
        9'h096: dmacon <= v[15] ? (dmacon | (v & 16'h07ff)) : (dmacon & ~(v & 16'h07ff));
        9'h09a: intena <= v[15] ? (intena | (v & 16'h7fff)) : (intena & ~(v & 16'h7fff));
        9'h09c: n_intreq = (v[15] ? (n_intreq | (v & 16'h7fff)) : (n_intreq & ~(v & 16'h7fff))) | cia_bits;
        9'h09e: adkcon <= v[15] ? (adkcon | (v & 16'h7fff)) : (adkcon & ~(v & 16'h7fff));
        9'h100: n_bplcon0 = v;
        9'h102: bplcon1 <= v;
        9'h104: bplcon2 <= v;
        9'h108: bpl1mod <= {v[15:1], 1'b0};
        9'h10a: bpl2mod <= {v[15:1], 1'b0};
        default: begin
            if (r >= 9'h0e0 && r < 9'h0f8) begin
                if (r[1]) n_bplpt[(r - 9'h0e0) >> 2][15:0] = {v[15:1], 1'b0};
                else n_bplpt[(r - 9'h0e0) >> 2][20:16] = v[4:0];
            end else if (r >= 9'h110 && r < 9'h11c) begin
                bpldat[(r - 9'h110) >> 1] <= v;
                if (r == 9'h110) load_shifters(v);
            end else if (r >= 9'h0a0 && r < 9'h0e0) begin
                case (r[3:1])
                3'd0: aud_lc[r[5:4] ^ 2'b10][20:16] <= v[4:0];
                3'd1: aud_lc[r[5:4] ^ 2'b10][15:0] <= {v[15:1], 1'b0};
                3'd2: aud_len[r[5:4] ^ 2'b10] <= v;
                3'd3: aud_per[r[5:4] ^ 2'b10] <= v;
                3'd4: aud_vol[r[5:4] ^ 2'b10] <= v[6:0];
                3'd5: begin aud_dat[r[5:4] ^ 2'b10] <= v; if (!cw_dma) aud_datw[r[5:4] ^ 2'b10] <= 1'b1; end
                default: ;
                endcase
            end else if (r >= 9'h120 && r < 9'h140) begin
                if (r[1]) spr_pt[r[4:2]][15:0] <= {v[15:1], 1'b0};
                else spr_pt[r[4:2]][20:16] <= v[4:0];
            end else if (r >= 9'h140 && r < 9'h180) begin
                case (r[2:1])
                2'd0: spr_pos[r[5:3]] <= v;
                2'd1: begin spr_ctl[r[5:3]] <= v; spr_armed[r[5:3]] <= 1'b0; end
                2'd2: begin spr_data[r[5:3]] <= v; if (!cw_dma) spr_armed[r[5:3]] <= 1'b1; end
                default: begin spr_datb[r[5:3]] <= v; if (cw_dma) spr_armed[r[5:3]] <= 1'b1; end
                endcase
            end else if (r >= 9'h180 && r < 9'h1c0) color[r[5:1]] <= v[11:0];
        end
        endcase
    end
endtask

// ------------------------------------------------------------------ the blitter's D slot
task blit_area_word;
    reg [20:0] inc;
    begin
        inc = b_desc ? 21'h1ffffe : 21'd2;
        blt_aold <= b_am; blt_bold <= bltdat[1];
        if (b_filling) blt_fill <= bf_c;
        if (b_d != 16'd0) blt_zero <= 1'b0;
        bltdat[3] <= b_d;
        if (bltcon0[8]) begin
            pb_req <= 1'b1; pb_x <= 1'b1; pb_we <= 1'b1; pb_be <= 2'b11; pb_a <= chip_w(bltpt[3], chip_mask); pb_wd <= b_d;
        end
        if (blt_x + 7'd1 >= blt_w) begin
            blt_x <= 7'd0;
            if (bltcon0[11]) bltpt[0] <= bltpt[0] + (b_desc ? -sx(bltmod[0]) : sx(bltmod[0]));
            if (bltcon0[10]) bltpt[1] <= bltpt[1] + (b_desc ? -sx(bltmod[1]) : sx(bltmod[1]));
            if (bltcon0[9])  bltpt[2] <= bltpt[2] + (b_desc ? -sx(bltmod[2]) : sx(bltmod[2]));
            if (bltcon0[8])  bltpt[3] <= bltpt[3] + inc + (b_desc ? -sx(bltmod[3]) : sx(bltmod[3]));
            blt_fill <= bltcon1[2];
            if (blt_y + 11'd1 >= blt_h) begin blt_busy <= 1'b0; n_intreq = n_intreq | 16'h0040; end
            blt_y <= blt_y + 11'd1;
        end else begin
            blt_x <= blt_x + 7'd1;
            if (bltcon0[8]) bltpt[3] <= bltpt[3] + inc;
        end
    end
endtask

task blit_line_pixel;
    reg signed [16:0] err; reg minor, up, down, left, right; reg [4:0] ash; reg [20:0] c; reg sd;
    begin
        if (l_d != 16'd0) blt_zero <= 1'b0;
        if (!(bltcon1[1] && blt_sing_done)) begin
            pb_req <= 1'b1; pb_x <= 1'b1; pb_we <= 1'b1; pb_be <= 2'b11; pb_a <= chip_w(bltpt[2], chip_mask); pb_wd <= l_d;
        end
        sd = blt_sing_done | bltcon1[1];
        err = $signed({bltpt[0][15], bltpt[0][15:0]});
        minor = !err[16];
        err = err + (minor ? $signed({bltmod[0][15], bltmod[0]}) : $signed({bltmod[1][15], bltmod[1]}));
        up = 0; down = 0; left = 0; right = 0;
        if (bltcon1[4]) begin
            if (bltcon1[2]) up = 1; else down = 1;
            if (minor) begin if (bltcon1[3]) left = 1; else right = 1; end
        end else begin
            if (bltcon1[2]) left = 1; else right = 1;
            if (minor) begin if (bltcon1[3]) up = 1; else down = 1; end
        end
        c = bltpt[2]; ash = {1'b0, b_ash};
        if (up) begin c = c - sx(bltmod[2]); sd = 1'b0; end
        if (down) begin c = c + sx(bltmod[2]); sd = 1'b0; end
        if (right) begin ash = ash + 5'd1; if (ash == 5'd16) begin ash = 5'd0; c = c + 21'd2; end end
        if (left) begin if (ash == 5'd0) begin ash = 5'd15; c = c - 21'd2; end else ash = ash - 5'd1; end
        blt_sing_done <= sd;
        bltpt[0][15:0] <= err[15:0];
        bltpt[2] <= c; bltpt[3] <= c;
        bltcon0[15:12] <= ash[3:0];
        bltcon1[15:12] <= b_bsh - 4'd1;
        if (blt_y + 11'd1 >= blt_h) begin blt_busy <= 1'b0; n_intreq = n_intreq | 16'h0040; end
        blt_y <= blt_y + 11'd1;
    end
endtask

// ------------------------------------------------------------------ Paula's audio: a channel's CCK (the model's audio()): the word its slot
// brought, then its state machine (0 idle, 1 the first word awaited, 5 the second, 2 the high byte played, 3 the low)
task audio_ch; input [1:0] n; input [15:0] q;
    reg en; reg [15:0] dat, old, lenctr, perctr, wb; reg [20:0] pt; reg [2:0] st; reg req, datw;
    begin
        en = dmacon[9] && dmacon[n];
        dat = aud_dat[n]; old = dat; lenctr = aud_lenctr[n]; perctr = aud_perctr[n]; wb = aud_buf[n];
        pt = aud_pt[n]; st = aud_state[n]; req = aud_req[n]; datw = aud_datw[n];
        if (is_aud && aun == n && en && req) begin
            dat = q; pt = pt + 21'd2; req = 1'b0;
            if (lenctr == 16'd1) begin lenctr = aud_len[n]; pt = aud_lc[n]; n_intreq = n_intreq | (16'h0080 << n); end
            else lenctr = lenctr - 16'd1;
        end
        case (st)
        3'd0:
            if (en) begin lenctr = aud_len[n]; pt = aud_lc[n]; req = 1'b1; st = 3'd1; end
            else if (datw) begin datw = 1'b0; wb = dat; perctr = aud_per[n]; st = 3'd2; n_intreq = n_intreq | (16'h0080 << n); end
        3'd1:
            if (!en) begin st = 3'd0; req = 1'b0; end
            else if (is_aud && aun == n && aud_req[n]) begin req = 1'b1; st = 3'd5; n_intreq = n_intreq | (16'h0080 << n); end
        3'd5:
            if (!en) begin st = 3'd0; req = 1'b0; end
            else if (is_aud && aun == n && aud_req[n]) begin wb = old; perctr = aud_per[n]; st = 3'd2; end
        3'd2:
            if (perctr == 16'd1) begin perctr = aud_per[n]; st = 3'd3; end else perctr = perctr - 16'd1;
        3'd3:
            if (perctr != 16'd1) perctr = perctr - 16'd1;
            else begin
                perctr = aud_per[n];
                if (en) begin wb = dat; req = 1'b1; st = 3'd2; end
                else if (datw) begin datw = 1'b0; wb = dat; st = 3'd2; n_intreq = n_intreq | (16'h0080 << n); end
                else st = 3'd0;
            end
        default: ;
        endcase
        aud_lenctr[n] <= lenctr; aud_perctr[n] <= perctr; aud_buf[n] <= wb;   // (AUDxDAT: on the register bus)
        aud_pt[n] <= pt; aud_state[n] <= st; aud_req[n] <= req; aud_datw[n] <= datw;
    end
endtask

// ------------------------------------------------------------------ the sound: each channel's byte times its volume (the model's aud_out)
function signed [14:0] smp; input [2:0] st; input [15:0] b; input [6:0] v;
    reg signed [7:0] by; reg [6:0] vol;
    begin
        by = st == 3'd2 ? b[15:8] : st == 3'd3 ? b[7:0] : 8'd0;
        vol = v[6] ? 7'd64 : {1'b0, v[5:0]};
        smp = by * $signed({1'b0, vol});
    end
endfunction
// (the four products in the FPGA's multipliers: no logic)
always @(posedge clk) begin
    aud_l <= smp(aud_state[0], aud_buf[0], aud_vol[0]) + smp(aud_state[3], aud_buf[3], aud_vol[3]);
    aud_r <= smp(aud_state[1], aud_buf[1], aud_vol[1]) + smp(aud_state[2], aud_buf[2], aud_vol[2]);
end

// ------------------------------------------------------------------ the commit: the model's cck(), to the copper's write
task cck_commit;
    reg [15:0] q, w; reg [20:0] inc;
    begin
        q = pb_q;
        vdiw <= vdiw_n;
        // the disk's word
        n_fh = dsk_fh; n_fn = dsk_fn; n_left = dsk_left; n_taken = dsk_taken; n_on = dsk_on; n_wsync = dsk_wsync;
        pushed = 1'b0; pushed_w = 16'h0;
        if (dk_due) begin
            dk_pos <= dk_rpos;
            if (dsk_dma && dsk_write) begin
                if (n_fn != 4'd0) begin
                    dk_we <= dk_present && d_motor && !dk_wprot; dk_wd <= dsk_fifo[n_fh];
                    n_fh = n_fh + 3'd1; n_fn = n_fn - 4'd1;
                    n_left = n_left - 14'd1;
                    if (n_left == 14'd0) begin n_on = 1'b0; n_intreq = n_intreq | 16'h0002; end
                end
            end else begin
                w = (dk_present && d_motor) ? dk_q : 16'h0000;
                dskbyt <= w;
                if (w == dsksync) n_intreq = n_intreq | 16'h1000;
                if (w == dsksync && n_wsync) n_wsync = 1'b0;
                else if (dsk_dma && !n_wsync && n_taken < dsk_len && n_fn < 4'd8) begin
                    dsk_fifo[n_fh + n_fn[2:0]] <= w; pushed = 1'b1; pushed_w = w;
                    n_fn = n_fn + 4'd1; n_taken = n_taken + 14'd1;
                end
            end
        end
        // the keyboard
        if (kb_send) begin
            if (kb_pup != 2'd0) kb_pup <= kb_pup - 2'd1; else kb_head <= kb_head + 4'd1;
            kb_wait <= 1'b1; kb_rem <= HZ / 7;
        end
        else if (kb_wait && kb_due) kb_wait <= 1'b0;
        // the bitplanes
        if (fon) begin
            if (fstart) begin fetch_on <= 1'b1; fetch_last <= 1'b0; end
            if (bpl_take) begin
                n_bplpt[fplane] = n_bplpt[fplane] + 21'd2;                         // (the word: BPLxDAT on the register bus)
            end
            if (foff == 3'd0 && hpos >= ddfstop) fetch_last <= 1'b1;
            if (foff == 3'd7 && fetch_last) begin
                fetch_on <= 1'b0;
                for (i = 0; i < 6; i = i + 1) if (i < planes) n_bplpt[i] = n_bplpt[i] + sx(i[0] ? bpl2mod : bpl1mod);
            end
        end
        // the slot's own channel
        case (owner)
        O_SPR: if (!sp2) begin
            if (s_st0 == 3'd0) begin spr_pt[spn] <= spr_pt[spn] + 21'd2; spr_state[spn] <= 3'd4; end         // (POS: on the register bus)
            else if (s_st0 == 3'd2) begin spr_pt[spn] <= spr_pt[spn] + 21'd2; spr_state[spn] <= 3'd5; end    // (DATA)
            else spr_state[spn] <= s_st0;
        end else if (spr_state[spn] == 3'd4) begin
            spr_pt[spn] <= spr_pt[spn] + 21'd2;                                                              // (CTL)
            spr_state[spn] <= (spr_pos[spn] | q) == 16'd0 ? 3'd3 : ({q[2], spr_pos[spn][15:8]} == vpos ? 3'd2 : 3'd1);
        end else if (spr_state[spn] == 3'd5) begin
            spr_pt[spn] <= spr_pt[spn] + 21'd2; spr_state[spn] <= 3'd2;                                    // (DATB)
        end
        O_DSK: if (n_on && dma_on(dmacon, 4)) begin
            if (dsk_write) begin
                if (dsk_fetched < dsk_len && n_fn < 4'd8) begin
                    dsk_fifo[n_fh + n_fn[2:0]] <= q; n_fn = n_fn + 4'd1;
                    dskpt <= dskpt + 21'd2; dsk_fetched <= dsk_fetched + 14'd1;
                end
            end else if (n_fn != 4'd0) begin
                pb_req <= 1'b1; pb_x <= 1'b1; pb_we <= 1'b1; pb_be <= 2'b11; pb_a <= chip_w(dskpt, chip_mask);
                pb_wd <= (pushed && n_fn == 4'd1) ? pushed_w : dsk_fifo[n_fh];
                n_fh = n_fh + 3'd1; n_fn = n_fn - 4'd1;
                dskpt <= dskpt + 21'd2;
                n_left = n_left - 14'd1;
                if (n_left == 14'd0) begin n_on = 1'b0; n_intreq = n_intreq | 16'h0002; end
            end
        end
        default: ;
        endcase
        dsk_fh <= n_fh; dsk_fn <= n_fn; dsk_left <= n_left; dsk_taken <= n_taken; dsk_on <= n_on; dsk_wsync <= n_wsync;
        // the audio channels
        audio_ch(2'd0, q); audio_ch(2'd1, q); audio_ch(2'd2, q); audio_ch(2'd3, q);
        // the copper's wait
        if (cop_st == 3'd4 && cop_state == 3'd2) cop_state <= 3'd4;
        // the copper, the 68000, the blitter
        case (owner)
        O_COP: case (cop_st)
            3'd0: begin cop_ir1 <= q; cop_pc <= cop_pc + 21'd2; cop_state <= 3'd1; end
            3'd1: begin
                cop_ir2 <= q; cop_pc <= cop_pc + 21'd2;
                if (!cop_ir1[0]) begin
                    if ({cop_ir1[8:1], 1'b0} < 9'h040 || ({cop_ir1[8:1], 1'b0} < 9'h080 && !copcon[1])) cop_state <= 3'd3;
                    else begin
                        cop_state <= 3'd0;
                        if (cop_skip) cop_skip <= 1'b0;       // (else the write: cw_* below)
                    end
                end else if (!q[0]) cop_state <= 3'd2;
                else begin cop_skip <= cop_ge(cop_ir1, q, vpos, hpos); cop_state <= 3'd0; end
            end
            default: cop_state <= 3'd0;
            endcase
        O_CPU: begin
            bc_got <= 1'b1;
            if (bc_spec) bc_rd <= q;
            else if (bc_dev != DEV_CUSTOM) begin            // its access to chip or slow RAM goes out now
                pb_req <= 1'b1; pb_x <= 1'b1; pb_we <= bc_k == K_WR; pb_be <= {bc_u, bc_l};
                pb_a <= mem_a(bc_dev, bc_a, chip_mask, rom_mask, fast_base); pb_wd <= bc_wd;
            end bc_x <= bc_cnt + 16'd1 > 16'd2 ? bc_cnt + 16'd1 : 16'd2; blt_run <= 2'd0; end
        O_BLT: begin
            if (cpu_wants && blt_run != 2'd3) blt_run <= blt_run + 2'd1;
            inc = b_desc ? 21'h1ffffe : 21'd2;
            case (blt_kind)
            BS_A: begin bltdat[0] <= q; bltpt[0] <= bltpt[0] + inc; end
            BS_B: begin bltdat[1] <= q; bltpt[1] <= bltpt[1] + inc; end
            BS_C: begin bltdat[2] <= q; if (!bltcon1[0]) bltpt[2] <= bltpt[2] + inc; end
            BS_D: if (bltcon1[0]) blit_line_pixel; else blit_area_word;
            default: ;
            endcase
            blt_step <= blt_step + 3'd1 >= blt_nseq ? 3'd0 : blt_step + 3'd1;
        end
        default: ;
        endcase
    end
endtask

// ... then (after the copper's write, if it made one) Denise's start and the beam
task cck_commit_end;
    reg [8:0] nv; reg nlof;
    begin
        // Denise: this CCK's pixels in the next four CLKs
        dn_go <= 1'b1; dn_h <= hpos; dn_v <= vpos; dn_valid <= n_shift_valid; dn_start <= n_shift_start;
        // the beam
        if (line_end) begin
            hpos <= 8'd0;
            fetch_on <= 1'b0; n_shift_valid = 1'b0;
            nv = vpos + 9'd1;
            ln_start <= 1'b1; ln_v <= nv; ln_fl <= frame_lines;
            if (nv >= frame_lines) begin
                vpos <= 9'd0;
                nlof = n_bplcon0[2] ? ~lof : 1'b1;
                lof <= nlof;
                frame_lines <= nlof ? 9'd313 : 9'd312;
                ln_v <= 9'd0; ln_fl <= nlof ? 9'd313 : 9'd312;
                n_intreq = n_intreq | 16'h0020;
                frame <= 1'b1;
                cop_pc <= n_cop1lc; cop_state <= 3'd0; cop_skip <= 1'b0;
                for (i = 0; i < 8; i = i + 1) spr_state[i] <= 3'd0;
            end else vpos <= nv;
        end else hpos <= hpos + 8'd1;
    end
endtask

always @(posedge clk) if (kb_push && kb_tail + 4'd1 != kb_head) kb_q[kb_tail] <= kb_byte;

// ------------------------------------------------------------------ a custom register written: the 68000's (ph 0) or the copper's MOVE (the commit), one place
wire [8:0]  cop_mr = {cop_ir1[8:1], 1'b0};
wire        cop_mv = commit && owner == O_COP && cop_st == 3'd1 && !cop_ir1[0] && !cop_skip &&
                     !(cop_mr < 9'h040 || (cop_mr < 9'h080 && !copcon[1]));
wire        cpu_cw = acc_now && bc_dev == DEV_CUSTOM && bc_k == K_WR;
// the DMA's words for registers go the same way, as Agnus puts them on the register bus: a bitplane's BPLxDAT, a
// sprite's POS, CTL, DATA, DATB, an audio channel's AUDxDAT (cw_dma: a DMA's word, which does not arm a sprite at
// DATA but at DATB, and is not a word the 68000 gave a channel without DMA)
wire        aud_arr = is_aud && dmacon[9] && dmacon[aun] && aud_req[aun];
wire        spr_w = owner == O_SPR && (sp2 ? (spr_state[spn] == 3'd4 || spr_state[spn] == 3'd5) : (s_st0 == 3'd0 || s_st0 == 3'd2));
wire [8:0]  spr_r = {3'b101, spn, sp2 ? (spr_state[spn] == 3'd4 ? 2'd1 : 2'd3) : (s_st0 == 3'd0 ? 2'd0 : 2'd2), 1'b0};
wire        cw_dma = commit && (owner == O_BPL || spr_w || (owner == O_FIX && aud_arr));
wire [8:0]  dma_r = owner == O_BPL ? {5'b10001, fplane, 1'b0} : owner == O_SPR ? spr_r : {1'b0, 4'ha + {2'b00, aun}, 4'b1010};
wire        cw_en = cpu_cw || cop_mv || cw_dma;
wire [8:0]  cw_r = cpu_cw ? a_reg : cop_mv ? cop_mr : dma_r;
wire [15:0] cw_d = cpu_cw ? cw_val : pb_q;

// ------------------------------------------------------------------ the clock
reg cia_acc_q;                          // a CIA was written: its port lines the CLK after
always @(posedge clk) begin
    pa_req <= 1'b0; pa_we <= 1'b0; pb_req <= 1'b0; pb_x <= 1'b0; pb_we <= 1'b0; dk_req <= 1'b0; dk_we <= 1'b0;
    px_en <= 1'b0; dp_en <= 1'b0; frame <= 1'b0; rst_now <= 1'b0; ln_start <= 1'b0;
    cia_acc_q <= cia_acc && cia_we;
    n_intreq = intreq | cia_bits; n_bplcon0 = bplcon0; n_cop1lc = cop1lc;
    n_shift_start = shift_start; n_shift_valid = shift_valid;
    for (i = 0; i < 6; i = i + 1) n_bplpt[i] = bplpt[i];
    if (rst) begin
        div <= 2'd0; on <= 1'b0; t <= 64'd0; ediv <= 4'd0; cia_acc_q <= 1'b0;
        bc_v <= 1'b0; bc_done <= 1'b0; bc_got <= 1'b0; bc_wants <= 1'b0; bc_rdv <= 1'b0; bc_spec <= 1'b0; bc_rd <= 16'hffff;
        fast_cfg <= 2'd0; fast_base <= 4'd0;
        bc_cnt <= 0; bc_x <= 0; bc_w <= 0; bc_k <= 0; bc_dev <= 0; bc_a <= 0; bc_u <= 0; bc_l <= 0; bc_wd <= 0;
        ipl_ev <= 3'd0; rst_req <= 1'b0;
        dmacon <= 0; intena <= 0; adkcon <= 0; bplcon1 <= 0; bplcon2 <= 0; copcon <= 0;
        diwstrt <= 0; diwstop <= 0; ddfstrt <= 0; ddfstop <= 0; bpl1mod <= 0; bpl2mod <= 0;
        n_intreq = 16'h0; n_bplcon0 = 16'h0; n_cop1lc = 21'h0; n_shift_start = 10'd0; n_shift_valid = 1'b0;
        cop2lc <= 0; cop_pc <= 0; cop_state <= 3'd3; cop_ir1 <= 0; cop_ir2 <= 0; cop_skip <= 0;
        lof <= 1'b1; vpos <= 0; hpos <= 0; frame_lines <= 9'd313;
        fetch_on <= 0; fetch_last <= 0; vdiw <= 0;
        bltcon0 <= 0; bltcon1 <= 0; bltafwm <= 0; bltalwm <= 0; blt_busy <= 0; blt_zero <= 0; blt_run <= 0;
        blt_aold <= 0; blt_bold <= 0; blt_fill <= 0; blt_sing_done <= 0; blt_step <= 0; blt_nseq <= 3'd1;
        blt_w <= 0; blt_h <= 0; blt_x <= 0; blt_y <= 0;
        for (i = 0; i < 4; i = i + 1) begin blt_seq[i] <= BS_IDLE; bltpt[i] <= 0; bltmod[i] <= 0; bltdat[i] <= 0; end
        for (i = 0; i < 6; i = i + 1) begin n_bplpt[i] = 0; bpldat[i] <= 0; shift[i] <= 0; shift_old[i] <= 0; end
        for (i = 0; i < 32; i = i + 1) color[i] <= 0;
        for (i = 0; i < 8; i = i + 1) begin spr_pos[i] <= 0; spr_ctl[i] <= 0; spr_data[i] <= 0; spr_datb[i] <= 0; spr_pt[i] <= 0; spr_state[i] <= 0; dsk_fifo[i] <= 0; end
        spr_armed <= 0;
        for (i = 0; i < 4; i = i + 1) begin
            aud_lc[i] <= 0; aud_pt[i] <= 0; aud_len[i] <= 0; aud_per[i] <= 0; aud_dat[i] <= 0; aud_buf[i] <= 0;
            aud_lenctr[i] <= 0; aud_perctr[i] <= 0; aud_vol[i] <= 0; aud_state[i] <= 0;
        end
        aud_req <= 0; aud_datw <= 0;
        dskpt <= 0; dsklen_prev <= 0; dsksync <= 0; dskbyt <= 0; dsk_on <= 0; dsk_wsync <= 0; dsk_write <= 0;
        dsk_left <= 0; dsk_len <= 0; dsk_taken <= 0; dsk_fetched <= 0; dsk_fh <= 0; dsk_fn <= 0; dk_rem <= 10'sd227; dk_pos <= 0;
        d_cyl <= 0; d_side <= 0; d_motor <= 0; d_sel <= 0; d_step <= 0; d_chng <= 0;
        kb_pup <= 2'd2; kb_head <= 0; kb_tail <= 0; kb_wait <= 0; kb_hs <= 0; kb_rem <= HZ;
        ms_x <= 0; ms_y <= 0; ms_b <= 0;
        dn_go <= 1'b0; dn_valid <= 1'b0; dn_start <= 0; dn_h <= 0; dn_v <= 0; dn_on <= 1'b0; dn_i <= 2'd0;
    end else begin
        div <= div + 2'd1;
        if (kb_push && kb_tail + 4'd1 != kb_head) kb_tail <= kb_tail + 4'd1;
        if (ms_v) begin ms_x <= ms_x + ms_dx; ms_y <= ms_y + ms_dy; ms_b <= ms_btn; end

        // ---------------------------------------------------------- a bus event starts (the CLK after its edge: ph 0 or 4)
        if (b_start) begin
            on <= 1'b1;
            ipl_ev <= ipl_now;
            if (rst_req && b_kind == K_IDLE) begin rst_req <= 1'b0; rst_now <= 1'b1; end
            bc_v <= b_kind == K_RD || b_kind == K_WR || b_kind == K_IACK;
            bc_k <= b_kind; bc_a <= b_addr; bc_u <= b_uds; bc_l <= b_lds; bc_wd <= b_dout;
            bc_cnt <= 16'd0; bc_done <= 1'b0; bc_got <= 1'b0; bc_rdv <= 1'b0; bc_spec <= 1'b0;
            bc_dev <= b_kind == K_IACK ? DEV_NONE : b_dev;
            bc_wants <= b_chipbus;
            bc_w <= b_evia ? e_w : b_dev == DEV_IDE ? 8'd2 : 8'd0;           // (Gayle's port: two clocks' wait)
            bc_x <= b_chipbus ? 16'hffff : b_evia ? {8'd0, e_w} + 16'd2 : b_dev == DEV_IDE ? 16'd4 : 16'd2;
        end
        if (cpu_reset_out) rst_req <= 1'b1;
        // the RESET instruction: the CIAs (chips_rst) and the custom chips
        if (rst_now) begin
            dmacon <= 0; intena <= 0; adkcon <= 0; n_intreq = 16'h0; n_bplcon0 = 16'h0;
            fast_cfg <= 2'd0;                                           // (the reset line: the board unconfigured)
        end

        // ---------------------------------------------------------- ph 0 (1): the 68000's access
        if (bc_rdv && cqv) begin bc_rd <= cq; bc_rdv <= 1'b0; end
        if (acc_now) begin
            bc_done <= 1'b1;
            case (bc_dev)
            DEV_CHIP, DEV_SLOW: bc_rdv <= bc_k == K_RD && !bc_spec;    // (its access went out at the commit)
            DEV_ROM, DEV_EXT: begin
                pa_req <= 1'b1; pa_a <= mem_a(bc_dev, bc_a, chip_mask, rom_mask, fast_base); bc_rdv <= 1'b1;
            end
            DEV_FAST: begin
                pa_req <= 1'b1; pa_a <= mem_a(bc_dev, bc_a, chip_mask, rom_mask, fast_base);
                pa_we <= FAST != 0 && bc_k == K_WR; bc_rdv <= bc_k == K_RD;
            end
            DEV_ACFG: if (bc_k == K_RD) bc_rd <= {acfg_nib(bc_a[7:1]), 12'hfff};
                      else if (bc_a[7:1] == 7'h24) begin fast_base <= bc_wd[15:12]; fast_cfg <= 2'd1; end
                      else if (bc_a[7:1] == 7'h26) fast_cfg <= 2'd2;
            DEV_CUSTOM: if (bc_k == K_RD) bc_rd <= custom_rd(a_reg);        // (a write: cw_* below)
            DEV_IDE: if (bc_k == K_RD) bc_rd <= ide_rd;
            DEV_CIA: if (bc_k == K_RD) bc_rd <= {bc_a[13] ? 8'hff : ciab_rd, bc_a[12] ? 8'hff : ciaa_rd};
                     else if (ciaa_acc && bc_a[11:8] == 4'd14) begin
                         // the keyboard's handshake: SPMODE out (KDAT low) and back
                         if (bc_wd[6]) kb_hs <= 1'b1;
                         else if (kb_hs) begin kb_hs <= 1'b0; kb_wait <= 1'b0; kb_rem <= HZ / 5000; end
                     end
            default: bc_rd <= 16'hffff;
            endcase
        end
        // the drive's lines after a CIA write (the model's port_lines), from CIA B's port B
        if (cia_acc_q) begin
            if (!ciab_pb[3] && !d_sel) d_motor <= !ciab_pb[7];
            if (!ciab_pb[3] && ciab_pb[0] && !d_step) begin
                if (ciab_pb[1]) begin if (d_cyl != 7'd0) d_cyl <= d_cyl - 7'd1; end
                else if (d_cyl < 7'd83) d_cyl <= d_cyl + 7'd1;
                if (dk_present) d_chng <= 1'b1;
            end
            d_sel <= !ciab_pb[3]; d_step <= ciab_pb[0];
            if (!ciab_pb[3]) d_side <= !ciab_pb[2];
        end

        // ---------------------------------------------------------- ph 0: Denise's copy; ph 1..4: her pixels
        if (dn_go && ph == 3'd0) begin
            for (i = 0; i < 32; i = i + 1) d_color[i] <= color[i];
            d_bplcon0 <= bplcon0; d_bplcon1 <= bplcon1; d_bplcon2 <= bplcon2; d_diwstrt <= diwstrt; d_diwstop <= diwstop;
            for (i = 0; i < 8; i = i + 1) begin d_spos[i] <= spr_pos[i]; d_sctl[i] <= spr_ctl[i]; d_sdata[i] <= spr_data[i]; d_sdatb[i] <= spr_datb[i]; end
            d_armed <= spr_armed;
            for (i = 0; i < 6; i = i + 1) begin d_shift[i] <= shift[i]; d_shold[i] <= shift_old[i]; end
            dn_on <= 1'b1; dn_i <= 2'd0;
        end
        if (dn_on) begin
            dp_en <= 1'b1; dp_x <= {dn_h, dn_i}; dp_y <= dn_v; dp_ci <= pixel({dn_h, dn_i});
            dn_i <= dn_i + 2'd1;
            if (dn_i == 2'd3) dn_on <= 1'b0;
        end
        // the pixel's colour, a CLK later (ph 2..5: her copy of the colours still holds)
        if (dp_en) begin px_en <= 1'b1; px_x <= dp_x; px_y <= dp_y; px_c <= {dp_ci[5], d_color[dp_ci[4:0]]}; end

        // ---------------------------------------------------------- ph 1: the coming CCK's read (the 68000's, when it is the owner); ph 6: the drive's word
        if (ph == 3'd1) begin
            if (owner == O_CPU && bc_k == K_RD && bc_dev != DEV_CUSTOM) begin
                pb_req <= 1'b1; pb_a <= mem_a(bc_dev, bc_a, chip_mask, rom_mask, fast_base); bc_spec <= 1'b1;
            end else if (own_rd) begin pb_req <= 1'b1; pb_a <= chip_w(own_a, chip_mask); end
        end
        if (ph == 3'd6 && dk_due) dk_req <= 1'b1;

        // ---------------------------------------------------------- the CPU clock's edge
        if (tick) begin
            t <= t + 64'd1;
            dk_rem <= dk_rem - 10'sd1 + ((commit && dk_due) ? 10'sd227 : 10'sd0);
            if (kb_rem > -24'sd4) kb_rem <= kb_rem - 24'sd1;
            ediv <= ediv == 4'd9 ? 4'd0 : ediv + 4'd1;
            if (bc_v) bc_cnt <= bc_cnt + 16'd1;
            if (commit) cck_commit;
        end
        if (cw_en) custom_write(cw_r, cw_d);
        if (commit) cck_commit_end;
        if (b_end && !b_start) bc_v <= 1'b0;
    end
    intreq <= n_intreq; bplcon0 <= n_bplcon0; cop1lc <= n_cop1lc;
    shift_start <= n_shift_start; shift_valid <= n_shift_valid;
    for (i = 0; i < 6; i = i + 1) bplpt[i] <= n_bplpt[i];
end

endmodule

`default_nettype wire
