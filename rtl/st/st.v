// mach68 -- the Atari ST (520/1040 STF) in gateware: the 68000 and its chips.
//
// As model/st.c, clock for clock. CLK is four times the CPU clock (32 MHz on the
// board; ce marks the CPU clock). Every chip advances at the CPU clock's edges,
// taking the others' state as the edge before left it; the CPU's access to a
// chip lands at the edge after its wait clocks and comes before that edge's
// advance, as the model's bus functions do between its clocks. Here:
//  - the GLUE: the address decode (RAM, ROM, I/O, bus errors), the wait states
//    (cycles start on a 4-clock boundary; the ACIAs and autovectors wait for the
//    E clock; a bus error after 60 clocks), HBL and VBL, the interrupt level;
//  - the MMU: the bank configuration and its address folding, the video base
//    and counter;
//  - the video timing and the Shifter: a word fetched every 4 clocks during
//    display, a group of 16 pixels shown in the next group period, in the
//    palette of the moment;
//  - the PSG's registers (port A selects the floppy drive and side); its sound
//    comes later;
//  - st_mfp, two st_acia, st_fdc.
// RAM and ROM are in SDRAM behind rtl/st/st_mem.v (rtl/st/st_sys.v joins the
// two). The keyboard processor's end of its line and the disk images are
// ports: the bench's in simulation (sim/st_vl.cpp), the shell's on a board.
//
// Sources: ST-HW, M68K-UM (VPA, the E clock), MFP-DS; model/st.c; docs/st.md.

`default_nettype none

module st #(parameter HZ = 8021247, parameter MEM_DIRECT = 0) (
    input  wire        clk,
    input  wire        rst,
    // configuration
    input  wire        mono,
    input  wire [1:0]  bank0, bank1,    // fitted: 0 none, 1 128 KB, 2 512 KB, 3 2 MB
    input  wire        rom_e0,          // a 256 KB ROM at E00000 (else 192 KB at FC0000)
    input  wire        cpu_hold,        // the 68000's bus cycles do not end (while the host moves a sector)
    output wire [3:0]  memconf_o,       // the MMU's configuration, for the host to fold its RAM addresses
    // memory (rtl/st/st_mem.v): words, RAM at 0, ROM at 0x400000; periods of
    // four CPU clocks, each starting in the CLK after the edge to t = 0 mod 4
    output wire        m_pstart,        // the period's first CLK (the CPU's request is sampled in it)
    output wire        m_req,           // ... an access of the CPU this period
    output wire        m_we,
    output wire [1:0]  m_be,
    output wire [23:0] m_wa,
    output wire [15:0] m_wd,
    input  wire [15:0] m_q,
    input  wire        m_qv,            // one CLK, before the period's third CPU clock ends
    output wire        v_req,           // sampled in the period's sixth CLK: the video's word
    output wire [23:0] v_wa,
    input  wire [15:0] v_q,             // from the period's twelfth CLK
    // memory on DDR3 (rtl/st/st_ddr3.v, MEM_DIRECT = 1): the same access as m_*, from registers
    // set as its bus event starts (stable from the period's first CLK, or before); the word read
    // goes straight to the 68000 (m_q, there by the end of the period's third CPU clock)
    output wire        md_req,          // a level: the access lands in this period
    output reg         md_we,
    output reg  [1:0]  md_be,
    output reg  [23:0] md_wa,
    output reg  [15:0] md_wd,
    output wire [21:0] v_next,          // the video's next fetch but this one: its word (21:0), 21 a word there
    output wire        v_fetch,         // this period's fetch (v_wa) happens
    // the keyboard processor's end of the keyboard ACIA's line
    input  wire        kb_rx_v,
    input  wire [7:0]  kb_rx_d,
    output wire        kb_tx_v,
    output wire [7:0]  kb_tx_d,
    // the disk images
    input  wire [1:0]  d_present, d_disk, d_wprot,
    input  wire [3:0]  d_spt0, d_spt1,
    input  wire [1:0]  d_sides0, d_sides1,
    input  wire [7:0]  d_tracks0, d_tracks1,
    output wire        hreq,
    output wire [1:0]  hop,
    output wire        hdrive,
    output wire [31:0] hoff,
    output wire [23:0] haddr,
    output wire [7:0]  hid0, hid1,
    // the picture: up to four pixels a CPU clock
    output reg         vo_en,
    output reg  [9:0]  vo_x,            // the first pixel's x (0..639)
    output reg  [8:0]  vo_y,            // its line (0..399)
    output reg  [2:0]  vo_n,            // pixels
    output reg         vo_wide,         // each two wide (low resolution)
    output reg         vo_dbl,          // on lines y and y+1 (low and medium)
    output reg  [95:0] vo_c,            // their colours, 0xRRGGBB each, first in the low bits
    // the lines, for the display (rtl/st/st_disp.v): one CLK as a line begins
    output reg         vl_start,
    output reg  [9:0]  vl_line,         // its number (0 at the frame's first)
    output reg  [9:0]  vl_len,          // its length in CPU clocks: 512, 508, 224 (monochrome)
    output reg  [9:0]  vl_df,           // the frame's first line of picture
    output reg  [23:0] vl_bc,           // its border's colour: colour 0 as the line begins (black in monochrome)
    output reg         frame,           // one CLK: a frame begins (VBL)
    output reg         chips_reset,     // one CLK: the RESET instruction resets the chips
    output reg  [63:0] t,               // CPU clocks since power on
    output reg  [63:0] t_evend,         // ... when the bus event in progress ends
    output wire        tick_o,          // this CLK's edge is a CPU clock of the running machine
    output wire        cpu_boundary
);

// ------------------------------------------------------------------ clocks
reg [1:0] div;
wire ce = div == 2'd3;
reg on;                                // the machine runs: from the CPU's first bus event
wire tick = ce && on;
assign tick_o = tick;

// ------------------------------------------------------------------ the 68000
wire        b_cyc, b_start, b_end, cpu_reset_out, cpu_at_decode, cpu_halted;
wire [2:0]  b_kind, b_fc;
wire [23:0] b_addr;
wire        b_uds, b_lds;
wire [15:0] b_dout;
wire [7:0]  b_n;
wire [15:0] b_din;
wire        b_rdy, b_berr, b_avec;
reg  [2:0]  ipl_ev;                    // the interrupt level as the last bus event started (the CPU decides by it)
wire [2:0]  ipl_now;
m68 cpu (
    .clk(clk), .rst(rst), .ce(ce), .run(1'b1), .step(1'b0), .ipl(b_start ? ipl_now : ipl_ev),
    .bus_cyc(b_cyc), .bus_kind(b_kind), .bus_addr(b_addr), .bus_fc(b_fc), .bus_uds(b_uds), .bus_lds(b_lds),
    .bus_dout(b_dout), .bus_n(b_n), .bus_start(b_start), .bus_end(b_end), .bus_din(b_din), .bus_rdy(b_rdy),
    .bus_berr(b_berr), .bus_avec(b_avec), .reset_out(cpu_reset_out), .at_decode(cpu_at_decode),
    .boundary(cpu_boundary), .halted(cpu_halted)
);
localparam K_IDLE = 3'd1, K_RD = 3'd2, K_WR = 3'd3, K_IACK = 3'd4;

// ------------------------------------------------------------------ GLUE, MMU, Shifter state
reg [3:0]  memconf;
assign memconf_o = memconf;
reg [5:0]  vbase_hi; reg [7:0] vbase_mid;
reg [23:0] vcount;
reg [1:0]  sync, res;
reg [10:0] pal [0:15];                 // 0RRR0GGG0BBB, as 11 bits (bit 3, 7 unused)
reg [9:0]  line, lcyc, line_len, nlines, de_first, de_last, de_start, de_end;
reg        hbl_p, vbl_p;
reg [15:0] vbuf [0:3], vdisp [0:3];
reg [7:0]  psg [0:15]; reg [3:0] psg_sel;
reg [7:0]  dma_hi;
reg [3:0]  t10;                        // t mod 10, for the E clock
reg        rst_req;                    // the RESET instruction asked; the chips reset as its idle clocks start

// ------------------------------------------------------------------ the bus cycle in progress
localparam DEV_RAM = 3'd0, DEV_ROM = 3'd1, DEV_IO = 3'd2, DEV_ACIA = 3'd3, DEV_BERR = 3'd4, DEV_NONE = 3'd5;
reg        bc_v;                       // an access is due
reg [2:0]  bc_k, bc_dev, bc_fc;
reg [23:0] bc_a;
reg        bc_u, bc_l;
reg [15:0] bc_wd;
reg [7:0]  bc_w;                       // wait clocks
reg [7:0]  bc_cnt;                     // CPU clocks since it started
reg        bc_done;
reg [15:0] bc_rd;
reg        bc_berr, bc_avec;

function [2:0] device; input [23:0] a; input [2:0] fc; input wr; input rome0;
    begin
        if (a < 24'h400000) device = (!fc[2] && a < 24'h000800) ? DEV_BERR : DEV_RAM;
        else if (a >= 24'hff8000) device = !fc[2] ? DEV_BERR : (a >= 24'hfffc00 && a < 24'hfffc08) ? DEV_ACIA : DEV_IO;
        else if (rome0 ? (a >= 24'he00000 && a < 24'he40000) : (a >= 24'hfc0000)) device = wr ? DEV_BERR : DEV_ROM;
        else if (a >= 24'hfa0000 && a < 24'hfc0000) device = wr ? DEV_BERR : DEV_ROM;
        else device = DEV_BERR;
    end
endfunction
wire [7:0] glue_w = t[1:0] != 2'd0 ? {6'd0, 2'd0 - t[1:0]} : 8'd0;
wire [7:0] e_w = 8'd8 + (t10 == 4'd0 ? 8'd0 : 8'd10 - {4'd0, t10});

// the RAM word a byte address reaches through the MMU (as model/st.c ram_index)
function [21:0] ram_index; input [21:0] a; input [3:0] mc; input [1:0] f0, f1;   // {valid, bank, word}
    reg [22:0] b0, b1; reg [3:0] kc, kf; reg bank; reg [21:0] off; reg [20:0] w, cm, mf, col, row, pw; reg ok;
    begin
        b0 = mc[3:2] == 2'd0 ? 23'h20000 : mc[3:2] == 2'd1 ? 23'h80000 : 23'h200000;
        b1 = mc[1:0] == 2'd0 ? 23'h20000 : mc[1:0] == 2'd1 ? 23'h80000 : 23'h200000;
        ok = 1'b1; bank = 1'b0; off = 0; kc = 0;
        if ({1'b0, a} < b0) begin bank = 1'b0; off = a; kc = mc[3:2] == 2'd0 ? 4'd8 : mc[3:2] == 2'd1 ? 4'd9 : 4'd10; end
        else if ({1'b0, a} < b0 + b1) begin bank = 1'b1; off = a - b0[21:0]; kc = mc[1:0] == 2'd0 ? 4'd8 : mc[1:0] == 2'd1 ? 4'd9 : 4'd10; end
        else ok = 1'b0;
        kf = (bank ? f1 : f0) == 2'd1 ? 4'd8 : (bank ? f1 : f0) == 2'd2 ? 4'd9 : (bank ? f1 : f0) == 2'd3 ? 4'd10 : 4'd0;
        if (kf == 4'd0) ok = 1'b0;
        w = off[21:1]; cm = (21'd1 << kc) - 21'd1; mf = (21'd1 << kf) - 21'd1;
        col = w & cm; row = (w >> kc) & cm;
        pw = ((row & mf) << kf) | (col & mf);
        ram_index = {ok, bank, pw[19:0]};
    end
endfunction

// the CPU's access, this CPU clock (lands at the next edge)
wire acc_now = bc_v && !bc_done && bc_cnt == bc_w && on;
wire acc_rd  = bc_k == K_RD, acc_wr = bc_k == K_WR, acc_iack = bc_k == K_IACK;
wire [23:0] a_hi = {bc_a[23:1], 1'b0}, a_lo = {bc_a[23:1], 1'b1};
// which chip, and the register
wire in_mfp  = a_hi >= 24'hfffa00 && a_hi < 24'hfffa40;
wire in_acia = a_hi >= 24'hfffc00 && a_hi < 24'hfffc08;
wire in_dma  = a_hi >= 24'hff8600 && a_hi < 24'hff8610;
wire in_psg  = a_hi >= 24'hff8800 && a_hi < 24'hff8900;
wire in_vid  = a_hi >= 24'hff8200 && a_hi < 24'hff8300;
wire is_io   = bc_dev == DEV_IO || bc_dev == DEV_ACIA;
wire mfp_acc_n = acc_now && ((is_io && in_mfp && bc_l && (acc_rd || acc_wr)) || (acc_iack && bc_a[3:1] == 3'd6));
wire kb_acc_n  = acc_now && is_io && in_acia && bc_u && !a_hi[2] && (acc_rd || acc_wr);
wire midi_acc_n = acc_now && is_io && in_acia && bc_u && a_hi[2] && (acc_rd || acc_wr);
wire [3:0] dma_reg = (a_hi[3:0] == 4'h4 || a_hi[3:0] == 4'h6) ? a_hi[3:0] : a_lo[3:0];
wire dma_ok = (a_hi[3:0] == 4'h4 || a_hi[3:0] == 4'h6) ? 1'b1 : (bc_l && (a_lo[3:0] == 4'h9 || a_lo[3:0] == 4'hb || a_lo[3:0] == 4'hd));
// a byte write to the high half of 8604/8606 only latches it
wire dma_acc_n = acc_now && is_io && in_dma && dma_ok && (acc_rd || (acc_wr && (bc_l || (a_hi[3:0] != 4'h4 && a_hi[3:0] != 4'h6))));
wire psg_sel_we_n = acc_now && is_io && in_psg && acc_wr && bc_u && a_hi[1] && psg_sel == 4'd14;
wire [15:0] dma_wd = (a_hi[3:0] == 4'h4 || a_hi[3:0] == 4'h6) ? {bc_u ? bc_wd[15:8] : dma_hi, bc_wd[7:0]} : {8'd0, bc_wd[7:0]};

// the access's strobes, decided a CLK before the CPU clock's edge they land at
reg mfp_acc, kb_acc, midi_acc, dma_acc, psg_sel_we;

// ------------------------------------------------------------------ the chips
wire [7:0] mfp_rd, mfp_vec, kb_rd, midi_rd; wire mfp_vok, mfp_irq, kb_irq, midi_irq;
wire [15:0] dma_rd; wire fdc_irq;
wire de_line = line >= de_first && line <= de_last;
wire de_end_seen = de_line && lcyc == de_end;
st_mfp #(.HZ(HZ)) mfp (
    .clk(clk), .rst(rst || chips_reset), .por(rst), .pins_init({~mono, 7'h7f}), .ce(tick),
    .acc(mfp_acc), .iack(acc_iack), .reg_i(a_lo[5:1]), .we(acc_wr), .wd(bc_wd[7:0]), .rd(mfp_rd),
    .vec(mfp_vec), .vec_ok(mfp_vok), .pin4(!(kb_irq || midi_irq)), .pin5(!fdc_irq), .tb_event(de_end_seen), .irq(mfp_irq)
);
st_acia #(.LINE(1), .CPB(HZ * 100 / 78125)) acia_kb (
    .clk(clk), .rst(rst || chips_reset), .ce(tick), .acc(kb_acc), .reg_i(a_hi[1]), .we(acc_wr), .wd(bc_wd[15:8]),
    .rd(kb_rd), .rx_v(kb_rx_v), .rx_d(kb_rx_d), .tx_v(kb_tx_v), .tx_d(kb_tx_d), .irq(kb_irq)
);
st_acia #(.LINE(0)) acia_midi (
    .clk(clk), .rst(rst || chips_reset), .ce(tick), .acc(midi_acc), .reg_i(a_hi[1]), .we(acc_wr), .wd(bc_wd[15:8]),
    .rd(midi_rd), .rx_v(1'b0), .rx_d(8'd0), .tx_v(), .tx_d(), .irq(midi_irq)
);
st_fdc #(.HZ(HZ)) fdc (
    .clk(clk), .rst(rst || chips_reset), .ce(tick), .acc(dma_acc || psg_sel_we), .reg_i(dma_reg), .we(acc_wr), .wd(dma_wd),
    .rd(dma_rd), .sel_we(psg_sel_we), .porta(bc_wd[15:8]), .irq(fdc_irq),
    .d_present(d_present), .d_disk(d_disk), .d_wprot(d_wprot), .d_spt0(d_spt0), .d_spt1(d_spt1),
    .d_sides0(d_sides0), .d_sides1(d_sides1), .d_tracks0(d_tracks0), .d_tracks1(d_tracks1),
    .hreq(hreq), .hop(hop), .hdrive(hdrive), .hoff(hoff), .haddr(haddr), .hid0(hid0), .hid1(hid1)
);
assign ipl_now = mfp_irq ? 3'd6 : vbl_p ? 3'd4 : hbl_p ? 3'd2 : 3'd0;

// ------------------------------------------------------------------ reads
function [7:0] io_rd; input [23:0] a;
    reg [10:0] c; reg [23:0] vc;
    begin
        vc = vcount + ((de_line && lcyc >= de_start && lcyc < de_end) ? {14'd0, (lcyc - de_start) >> 2, 1'b0} : 24'd0);
        io_rd = 8'hff;
        if (a == 24'hff8001) io_rd = {4'd0, memconf};
        else if (a >= 24'hff8200 && a < 24'hff8300) begin
            io_rd = 8'd0;
            case (a[7:0])
            8'h01: io_rd = {2'd0, vbase_hi}; 8'h03: io_rd = vbase_mid;
            8'h05: io_rd = vc[23:16]; 8'h07: io_rd = vc[15:8]; 8'h09: io_rd = vc[7:0];
            8'h0a: io_rd = {6'h3f, sync}; 8'h60: io_rd = {6'h3f, res};
            default: if (a[7:0] >= 8'h40 && a[7:0] < 8'h60) begin
                c = pal[a[4:1]] & 11'h777;
                io_rd = a[0] ? c[7:0] : {5'd0, c[10:8]};
            end
            endcase
        end
        else if (a >= 24'hff8600 && a < 24'hff8610) begin
            if (a[3:0] >= 4'h4 && a[3:0] <= 4'h7) io_rd = a[0] ? dma_rd[7:0] : dma_rd[15:8];
            else if (a[3:0] == 4'h9 || a[3:0] == 4'hb || a[3:0] == 4'hd) io_rd = dma_rd[7:0];
        end
        else if (a >= 24'hff8800 && a < 24'hff8900) io_rd = a[0] ? 8'hff : psg[psg_sel];
        else if (a >= 24'hfffa00 && a < 24'hfffa40) io_rd = a[0] ? mfp_rd : 8'hff;
        else if (a >= 24'hfffc00 && a < 24'hfffc08) io_rd = a[0] ? 8'hff : a[2] ? midi_rd : kb_rd;
    end
endfunction
function io_known; input [23:0] a;
    io_known = a == 24'hff8001 || (a >= 24'hff8200 && a < 24'hff8300) || (a >= 24'hff8600 && a < 24'hff8610) ||
               (a >= 24'hff8800 && a < 24'hff8900) || (a >= 24'hfffa00 && a < 24'hfffa40) || (a >= 24'hfffc00 && a < 24'hfffc08);
endfunction
// memory: the CPU's access, asked for in the period's first CLK (one CLK after
// the access's CPU clock begins; its data on m_q by its third CPU clock's end)
wire [21:0] cidx = ram_index(bc_a[21:0], memconf, bank0, bank1);
wire [23:0] rom_base = rom_e0 ? 24'he00000 : 24'hfc0000;
wire [23:0] rom_off = bc_a - rom_base;
wire rom_in = rom_e0 ? (bc_a >= 24'he00000 && bc_a < 24'he40000) : (bc_a >= 24'hfc0000);
wire lo8 = bc_a < 24'd8;               // the first 8 bytes at 0 are ROM's
wire mem_acc = bc_dev == DEV_RAM ? (lo8 ? acc_rd : cidx[21] && (acc_rd || acc_wr))
             : bc_dev == DEV_ROM && rom_in && acc_rd;
assign m_pstart = div == 2'd1 && t[1:0] == 2'd0 && on;
assign m_req = m_pstart && acc_now && mem_acc;
assign m_we = acc_wr;
assign m_be = {bc_u, bc_l};
assign m_wa = bc_dev == DEV_RAM && !lo8 ? {3'd0, cidx[20:0]} : {7'b0100000, lo8 ? {14'd0, bc_a[3:1]} : rom_off[17:1]};
assign m_wd = bc_wd;
// the same, from the bus event's own signals as it starts (for md_*)
wire [2:0]  b_dev = device(b_addr, b_fc, b_kind == K_WR, rom_e0);
wire [21:0] b_cidx = ram_index(b_addr[21:0], memconf, bank0, bank1);
wire [23:0] b_rom_off = b_addr - rom_base;
wire b_rom_in = rom_e0 ? (b_addr >= 24'he00000 && b_addr < 24'he40000) : (b_addr >= 24'hfc0000);
wire b_lo8 = b_addr < 24'd8;
wire b_mem = b_kind == K_IACK ? 1'b0 :
             b_dev == DEV_RAM ? (b_lo8 ? b_kind == K_RD : b_cidx[21] && (b_kind == K_RD || b_kind == K_WR))
           : b_dev == DEV_ROM && b_rom_in && b_kind == K_RD;
reg md_acc, md_rd_ev;
assign md_req = acc_now && md_acc;

// the video fetch: a word at the period's last edge (lcyc_n = 0 mod 4), through the
// memory configuration of the clock before. Its address is worked out in the
// period's second CPU clock, after the CPU's access of the period: only the
// line's wrap changes vcount between, and a fetch is never that close to it.
// The CPU's RAM write of the period comes first in the SDRAM, so the fetch sees it.
wire [9:0]  lcyc_n0 = lcyc + 10'd1;
wire        wrap = lcyc_n0 >= line_len;
wire [9:0]  lcyc_n = wrap ? 10'd0 : lcyc_n0;
wire [2:0]  planes = res == 2'd0 ? 3'd4 : res == 2'd1 ? 3'd2 : 3'd1;
wire [5:0]  G = {planes, 2'b00};
wire signed [10:0] vc_c = $signed({1'b0, lcyc + 10'd3}) - $signed({1'b0, de_start});   // lcyc_n at the period's last edge
wire [23:0] vf_a = vcount + {13'd0, vc_c[10:2], 1'b0};
wire [21:0] vidx = ram_index(vf_a[21:0], memconf, bank0, bank1);
reg  [21:0] q_vidx; reg q_vv;
// the next period's fetch: in a line of picture, the word after this one, or the next line's first
wire signed [10:0] vn_c = $signed({1'b0, lcyc + 10'd7}) - $signed({1'b0, de_start});
wire [10:0] de_len = {1'b0, de_end} - {1'b0, de_start};
wire [23:0] vn_a = !de_line ? vcount
                 : vn_c < 0 ? vcount
                 : vn_c < $signed(de_len) ? vcount + {13'd0, vn_c[10:2], 1'b0}
                 : vcount + (res == 2'd2 ? 24'd80 : 24'd160);
wire [21:0] vnidx = ram_index(vn_a[21:0], memconf, bank0, bank1);
reg  [21:0] q_vnext; reg q_vf;
assign v_next = q_vnext;
assign v_fetch = q_vf;
assign v_req = q_vidx[21];
assign v_wa = {3'd0, q_vidx[20:0]};
wire [15:0] vf_d = q_vv ? v_q : 16'hffff;
// worked out a CLK before the edge (they depend only on registers that change at the edges)
reg [9:0] q_lcyc_n, q_nline; reg q_wrap, q_frame; reg signed [10:0] q_c;

function [23:0] rgb; input [10:0] c;
    reg [7:0] r, g, b;
    begin
        r = {c[10:8], c[10:8], c[10:9]}; g = {c[6:4], c[6:4], c[6:5]}; b = {c[2:0], c[2:0], c[2:1]};
        rgb = {r, g, b};
    end
endfunction

// ------------------------------------------------------------------ the clocked part
integer i, k;
reg [15:0] rw;                         // a read's word
reg        be;                         // ... a bus error in it
reg [3:0]  m_conf; reg [5:0] m_vbh; reg [7:0] m_vbm; reg [1:0] m_sync, m_res; reg [10:0] m_pal [0:15];
reg        m_hbl, m_vbl;
reg [7:0]  m_dhi; reg [7:0] m_psg [0:15]; reg [3:0] m_psel;
reg [9:0]  n_line, n_lcyc; reg [23:0] n_vc;
reg [9:0]  c_len, c_nl, c_df, c_dl, c_ds, c_de;
reg signed [10:0] c;
reg [5:0]  gg; reg [4:0] j; integer gi, px, bit_, ci, p;
reg [23:0] col;
reg [2:0]  m_planes; reg [5:0] m_G;
reg [3:0]  s_conf; reg [5:0] s_vbh; reg [7:0] s_vbm; reg [1:0] s_sync, s_res; reg [10:0] s_pal [0:15];   // after the access
reg        s_hbl, s_vbl; reg [7:0] s_dhi; reg [7:0] s_psg [0:15]; reg [3:0] s_psel; reg [2:0] cgs; reg signed [10:0] cgm;

task set_timing; input [1:0] r_; input [1:0] s_;
    begin
        if (r_ == 2'd2) begin c_len = 224; c_nl = 501; c_df = 34; c_dl = 433; c_ds = 4; c_de = 164; end
        else if (s_[1]) begin c_len = 512; c_nl = 313; c_df = 63; c_dl = 262; c_ds = 56; c_de = 376; end
        else begin c_len = 508; c_nl = 263; c_df = 34; c_dl = 233; c_ds = 52; c_de = 372; end
    end
endtask

always @(posedge clk) begin
    vo_en <= 1'b0; frame <= 1'b0; chips_reset <= 1'b0; vl_start <= 1'b0;
    if (rst) begin
        vl_line <= 10'd0; vl_len <= 10'd512; vl_df <= 10'd63; vl_bc <= 24'd0;
        div <= 2'd0; on <= 1'b0; t <= 64'd0; t10 <= 4'd0;
        memconf <= 4'd0; vbase_hi <= 0; vbase_mid <= 0; vcount <= 0; sync <= 2'd2; res <= mono ? 2'd2 : 2'd0;
        line <= 0; lcyc <= 0; hbl_p <= 1'b0; vbl_p <= 1'b0; dma_hi <= 0; psg_sel <= 0; rst_req <= 1'b0;
        set_timing(mono ? 2'd2 : 2'd0, 2'd2);
        line_len <= c_len; nlines <= c_nl; de_first <= c_df; de_last <= c_dl; de_start <= c_ds; de_end <= c_de;
        for (i = 0; i < 16; i = i + 1) begin pal[i] <= 0; psg[i] <= i == 7 ? 8'hff : 8'h00; end
        for (i = 0; i < 4; i = i + 1) begin vbuf[i] <= 0; vdisp[i] <= 0; end
        bc_v <= 1'b0; ipl_ev <= 3'd0;
    end else begin
        div <= div + 2'd1;
        // ---------------------------------------------------------- a bus event starts (the CLK after its edge)
        if (b_start) begin
            on <= 1'b1;
            ipl_ev <= ipl_now;
            if (rst_req && b_kind == K_IDLE) begin rst_req <= 1'b0; chips_reset <= 1'b1; psg_sel <= 0; dma_hi <= 0;
                for (i = 0; i < 16; i = i + 1) psg[i] <= i == 7 ? 8'hff : 8'h00; end
            bc_v <= b_kind == K_RD || b_kind == K_WR || b_kind == K_IACK;
            bc_k <= b_kind; bc_a <= b_addr; bc_fc <= b_fc; bc_u <= b_uds; bc_l <= b_lds; bc_wd <= b_dout;
            bc_cnt <= 8'd0; bc_done <= 1'b0; bc_berr <= 1'b0; bc_avec <= 1'b0;
            md_acc <= b_mem; md_we <= b_kind == K_WR; md_be <= {b_uds, b_lds}; md_wd <= b_dout; md_rd_ev <= 1'b0;
            md_wa <= b_dev == DEV_RAM && !b_lo8 ? {3'd0, b_cidx[20:0]} : {7'b0100000, b_lo8 ? {14'd0, b_addr[3:1]} : b_rom_off[17:1]};
            t_evend <= t + (b_kind == K_IDLE ? {56'd0, b_n} : b_kind >= 3'd5 ? 64'd4 :
                            64'd4 + {56'd0, b_kind == K_IACK ? (b_addr[3:1] == 3'd6 ? glue_w + 8'd8 : e_w) :
                                     device(b_addr, b_fc, b_kind == K_WR, rom_e0) == DEV_BERR ? 8'd60 :
                                     device(b_addr, b_fc, b_kind == K_WR, rom_e0) == DEV_ACIA ? e_w : glue_w});
            if (b_kind == K_IACK) begin
                bc_dev <= DEV_NONE;
                bc_w <= b_addr[3:1] == 3'd6 ? glue_w + 8'd8 : e_w;
            end else begin
                bc_dev <= device(b_addr, b_fc, b_kind == K_WR, rom_e0);
                case (device(b_addr, b_fc, b_kind == K_WR, rom_e0))
                DEV_BERR: bc_w <= 8'd60;
                DEV_ACIA: bc_w <= e_w;
                default:  bc_w <= glue_w;
                endcase
            end
        end
        if (cpu_reset_out) rst_req <= 1'b1;

        // ---------------------------------------------------------- the CPU's access, worked out a CLK before the edge it lands at
        if (div == 2'd2) begin
            m_conf = memconf; m_vbh = vbase_hi; m_vbm = vbase_mid; m_sync = sync; m_res = res;
            for (i = 0; i < 16; i = i + 1) begin m_pal[i] = pal[i]; m_psg[i] = psg[i]; end
            m_hbl = hbl_p; m_vbl = vbl_p; m_dhi = dma_hi; m_psel = psg_sel;
            if (acc_now) begin
                bc_done <= 1'b1;
                rw = 16'hffff; be = 1'b0;
                if (acc_iack) begin
                    if (bc_a[3:1] == 3'd6) begin rw = {8'd0, mfp_vok ? mfp_vec : 8'd24}; end
                    else begin bc_avec <= 1'b1; if (bc_a[3:1] == 3'd4) m_vbl = 1'b0; if (bc_a[3:1] == 3'd2) m_hbl = 1'b0; end
                end else if (bc_dev == DEV_BERR) be = 1'b1;
                else if (bc_dev == DEV_RAM || bc_dev == DEV_ROM) begin
                    // a read's word comes on m_q (m_qv), or there is none
                end else if (acc_rd) begin
                    if (bc_u) begin rw[15:8] = io_rd(a_hi); if (!io_known(a_hi)) be = 1'b1; end
                    if (bc_l) begin rw[7:0] = io_rd(a_lo); if (!io_known(a_lo)) be = 1'b1; end
                end else begin
                    // writes: the high byte, then the low byte (not after a bus error)
                    for (k = 0; k < 2; k = k + 1) if ((k == 0 && bc_u) || (k == 1 && bc_l && !be)) begin : wr_byte
                        reg [23:0] a; reg [7:0] v;
                        a = k == 0 ? a_hi : a_lo; v = k == 0 ? bc_wd[15:8] : bc_wd[7:0];
                        if (!io_known(a)) be = 1'b1;
                        else if (a == 24'hff8001) m_conf = v[3:0];
                        else if (a >= 24'hff8200 && a < 24'hff8300) begin
                            case (a[7:0])
                            8'h01: m_vbh = v[5:0]; 8'h03: m_vbm = v;
                            8'h0a: m_sync = v[1:0];
                            8'h60: m_res = v[1:0] == 2'd3 ? 2'd2 : v[1:0];
                            default: if (a[7:0] >= 8'h40 && a[7:0] < 8'h60)
                                m_pal[a[4:1]] = (a[0] ? {m_pal[a[4:1]][10:8], v} : {v[2:0], m_pal[a[4:1]][7:0]}) & 11'h777;
                            endcase
                        end
                        else if (a >= 24'hff8600 && a < 24'hff8610) begin
                            if (a[3:0] == 4'h4 || a[3:0] == 4'h6) m_dhi = v;
                            else if (a[3:0] == 4'h5 || a[3:0] == 4'h7) m_dhi = 8'd0;
                        end
                        else if (a >= 24'hff8800 && a < 24'hff8900 && !a[0]) begin
                            if (a[1]) m_psg[m_psel] = v & (m_psel == 4'd1 || m_psel == 4'd3 || m_psel == 4'd5 || m_psel == 4'd13 ? 8'h0f :
                                                          m_psel == 4'd6 || m_psel == 4'd8 || m_psel == 4'd9 || m_psel == 4'd10 ? 8'h1f : 8'hff);
                            else m_psel = v[3:0];
                        end
                    end
                end
                bc_rd <= rw; bc_berr <= be;
            end
            s_conf <= m_conf; s_vbh <= m_vbh; s_vbm <= m_vbm; s_sync <= m_sync; s_res <= m_res;
            for (i = 0; i < 16; i = i + 1) begin s_pal[i] <= m_pal[i]; s_psg[i] <= m_psg[i]; end
            s_hbl <= m_hbl; s_vbl <= m_vbl; s_dhi <= m_dhi; s_psel <= m_psel;
            mfp_acc <= mfp_acc_n; kb_acc <= kb_acc_n; midi_acc <= midi_acc_n; dma_acc <= dma_acc_n; psg_sel_we <= psg_sel_we_n;
            q_lcyc_n <= lcyc_n; q_wrap <= wrap; q_frame <= wrap && line + 10'd1 >= nlines;
            q_nline <= wrap ? (line + 10'd1 >= nlines ? 10'd0 : line + 10'd1) : line;
            q_c <= $signed({1'b0, lcyc_n}) - $signed({1'b0, de_start});
        end
        if (tick) begin
            mfp_acc <= 1'b0; kb_acc <= 1'b0; midi_acc <= 1'b0; dma_acc <= 1'b0; psg_sel_we <= 1'b0;
            t <= t + 64'd1; t10 <= t10 == 4'd9 ? 4'd0 : t10 + 4'd1;
            m_conf = s_conf; m_vbh = s_vbh; m_vbm = s_vbm; m_sync = s_sync; m_res = s_res;
            for (i = 0; i < 16; i = i + 1) begin m_pal[i] = s_pal[i]; m_psg[i] = s_psg[i]; end
            m_hbl = s_hbl; m_vbl = s_vbl; m_dhi = s_dhi; m_psel = s_psel;
            if (bc_v) bc_cnt <= bc_cnt + 8'd1;
            // ------------------------------------------------------ then the clock: the video timing
            n_line = line; n_vc = vcount;
            c_len = line_len; c_nl = nlines; c_df = de_first; c_dl = de_last; c_ds = de_start; c_de = de_end;
            if (q_wrap) begin
                if (de_line) n_vc = n_vc + (m_res == 2'd2 ? 24'd80 : 24'd160);
                if (q_frame) begin
                    n_line = 0;
                    set_timing(m_res, m_sync);
                    n_vc = {2'b00, m_vbh, m_vbm, 8'd0};
                    m_vbl = 1'b1;
                    frame <= 1'b1;
                end else n_line = q_nline;
                m_hbl = 1'b1;
                vl_start <= 1'b1; vl_line <= n_line; vl_len <= c_len; vl_df <= c_df;
                vl_bc <= m_res == 2'd2 ? 24'd0 : rgb(m_pal[0]);
            end
            n_lcyc = q_lcyc_n;
            // the Shifter (as model/st.c video_pixels): with the counters of this clock
            if (n_line >= c_df && n_line <= c_dl) begin
                c = q_c;
                cgs = res == 2'd0 ? 3'd4 : res == 2'd1 ? 3'd3 : 3'd2;   // log2 of the group's clocks
                cgm = {5'd0, G} - 11'sd1;
                if (c >= 0) begin
                    if (c >= $signed({5'd0, G}) && c < $signed({1'b0, c_de - c_ds}) + $signed({5'd0, G}) && (c & cgm) == 0)
                        for (i = 0; i < 4; i = i + 1) vdisp[i] <= vbuf[i];
                    if (c < $signed({1'b0, c_de - c_ds}) && c[1:0] == 2'b00)
                        vbuf[(c[4:2] & (planes - 3'd1))] <= vf_d;
                    if (c >= $signed({5'd0, G}) && c < $signed({1'b0, c_de - c_ds}) + $signed({5'd0, G})) begin : pixels
                        reg [15:0] d0, d1, d2, d3;
                        // the group shown: vdisp after this edge's copy
                        if ((c & cgm) == 0) begin d0 = vbuf[0]; d1 = vbuf[1]; d2 = vbuf[2]; d3 = vbuf[3]; end
                        else begin d0 = vdisp[0]; d1 = vdisp[1]; d2 = vdisp[2]; d3 = vdisp[3]; end
                        gi = (c >>> cgs) - 1; j = c & cgm;
                        vo_en <= 1'b1;
                        if (res == 2'd2) begin
                            vo_y <= n_line - c_df; vo_x <= gi * 16 + 4 * j; vo_n <= 3'd4; vo_wide <= 1'b0; vo_dbl <= 1'b0;
                            for (k = 0; k < 4; k = k + 1) begin
                                bit_ = 15 - (4 * j + k);
                                vo_c[k * 24 +: 24] <= (d0[bit_] ^ pal[0][0]) ? 24'hffffff : 24'h000000;
                            end
                            if (n_line - c_df >= 10'd400) vo_en <= 1'b0;
                        end else begin
                            vo_y <= (n_line - c_df) * 2; vo_dbl <= 1'b1;
                            vo_wide <= res == 2'd0;
                            vo_n <= res == 2'd0 ? 3'd1 : 3'd2;
                            vo_x <= res == 2'd0 ? (gi * 16 + j) * 2 : gi * 16 + 2 * j;
                            for (k = 0; k < 2; k = k + 1) begin
                                px = (res == 2'd0 ? 1 : 2) * j + k; bit_ = 15 - px;
                                ci = {28'd0, d3[bit_] & (planes > 3'd3), d2[bit_] & (planes > 3'd2), d1[bit_] & (planes > 3'd1), d0[bit_]};
                                vo_c[k * 24 +: 24] <= rgb(pal[ci]);
                            end
                            if ((n_line - c_df) * 2 + 1 >= 10'd400) vo_en <= 1'b0;
                        end
                    end
                end
            end
            line <= n_line; lcyc <= n_lcyc; vcount <= n_vc;
            line_len <= c_len; nlines <= c_nl; de_first <= c_df; de_last <= c_dl; de_start <= c_ds; de_end <= c_de;
            memconf <= m_conf; vbase_hi <= m_vbh; vbase_mid <= m_vbm; sync <= m_sync; res <= m_res;
            for (i = 0; i < 16; i = i + 1) begin pal[i] <= m_pal[i]; psg[i] <= m_psg[i]; end
            hbl_p <= m_hbl; vbl_p <= m_vbl; dma_hi <= m_dhi; psg_sel <= m_psel;
        end
        if (b_end && !b_start) bc_v <= 1'b0;
        if (m_qv) bc_rd <= m_q;
        if (MEM_DIRECT != 0 && md_req && m_pstart && !md_we) md_rd_ev <= 1'b1;   // the 68000 takes m_q for this event
`ifdef VERILATOR
        if (m_req != (md_req && m_pstart) || (m_req && (m_wa != md_wa || m_we != md_we))) $display("st: md_* differ from m_*");
`endif
        if (div == 2'd1) begin q_vidx <= vidx; q_vnext <= vnidx; q_vf <= de_line && vc_c >= 0 && vc_c < $signed(de_len); end      // (in the period's sixth CLK, sampled)
        if (div == 2'd2 && t[1:0] == 2'd1) q_vv <= q_vidx[21];
    end
end

// the CPU's side of the cycle: data, and ready after the wait clocks
assign b_din = md_rd_ev ? m_q : bc_rd;
assign b_rdy = bc_cnt >= bc_w + 8'd2 && !cpu_hold;
assign b_berr = bc_berr;
assign b_avec = bc_avec;

endmodule

`default_nettype wire
