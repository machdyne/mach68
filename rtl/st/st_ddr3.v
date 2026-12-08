// mach68 -- the ST's RAM and ROM in DDR3 (the Mozart ML2), answering inside the
// 68000's bus cycles: the same answers at the same times as rtl/st/st_mem.v on
// SDRAM, through Zeitlos's PHY and, for the start, its controller
// (shell/ext/zeitlos/ddr3: ddr3_m65.v, ddr3_ctrl.v, ddr3_phy_ecp5.v).
//
// Two clocks, both from one PLL: the ST's (`pclk`, 32.085 MHz) and the DDR3
// side's (`clk`, 64.17 MHz, exactly twice it: CLKDIVF of the DRAM's 128.34 MHz
// edge clock, so its phase against `pclk` is one of two, 0 or 7.8 ns, and not
// known). Nothing here depends on which.
//
// -- the slow way and the engine --
//
// While the ST is held (the I/O processor trains the PHY and loads the ROM)
// Zeitlos's controller has the PHY: one 32-bit word at a time, its registers,
// handed across with a four-phase handshake (as mach65's sh_ddr3mem.v). When
// the ST is to run (`fast_want`), this module's engine takes the PHY's command
// side from the controller (`eng_own`, ddr3_m65.v) and does everything itself,
// on a timetable, until it gives the PHY back.
//
// -- the timetable --
//
// The ST's memory works in periods of 16 CLKs (docs/st.md#the-memory-in-sdram):
// at most one access of the 68000 (landing at the edge that ends the period's
// first CPU clock; its word taken at the end of the third, P0 + 343 ns, P0 being
// the start of the period's first CLK), one video fetch (at the edge that ends
// the period, P0 + 468), and room for more. Here a period is 32 cycles of
// `clk`. A command decided in cycle s goes to the PHY at the edge that ends
// it, E(s+1); E1 is 15.6 to 39 ns after P0 (how the count is started: see
// `synced`), so what the ST launched at P0 has stood 15.6 ns or more by
// then. The PHY answers a READ in cycle s + 15 (RD_LAT); masked writes never
// worked on it (Zeitlos's ddr3_ctrl.v), so every write is a read of the
// block, the word put in, and the whole block written back:
//
//   E1   the 68000's ACTIVATE; E2 its READ (auto-precharge); its block in
//        cycle 17, the word to the 68000 at E18 (P0 + 281..304 ns: 39 ns or
//        more to spare); a write: ACTIVATE at E19, the block WRITTEN at E20
//   E3   the video's ACTIVATE, E4 its READ; or, when its bank is the 68000's,
//        E5 and E6 (the bank is closed again by then), and no host
//   E5   the host's ACTIVATE, E6 its READ; a write: ACTIVATE E22, WRITE E23
//   E5   or a REFRESH (tRFC to E22) when one is owed, and then no video and no
//        host; a write of the 68000's goes back after it, at E22/E23
//   E11  the video's word of this period to the ST (v_q; taken at P0 + 468),
//        and what it reads next is decided
//
// The video reads ahead: two blocks of 16 bytes kept, the one its next fetch
// is in (v_next) and the one after; a line of picture is ten blocks one after
// the other, and the next line follows on, so a block is read some eight
// periods before its first word is wanted. Only at the frame's start does the
// next fetch jump (to the video base), and lines without picture go by first.
// A write of the 68000 or the host to a block the video holds goes into the
// held block too.
//
// Banks: the controller's map (2 words, 7 block, 3 bank, row bits of a 32-bit
// word address), so the engine and the slow way see the same memory. The
// video waits for the 68000's bank to close, the host gives way to both; a
// refresh needs all banks closed. Times in cycles of 15.6 ns:
// tRCD 1, READ to ACTIVATE 3 (tRTP 2, tRP 1), WRITE to ACTIVATE 9 (CWL 3, the
// burst 2, WR 3, tRP 1), tRC 4, tRRD 2, tCCD 2, tWTR 7, tRFC 17, tREFI 500.
//
// `late` (sticky, to the I/O processor and the benches): a word not there in
// time (the 68000's after s 17, the video's block not held at s 10), or nine
// refreshes owed. Nothing stops; the machine reads what is there.
//
// NOT RUN ON A BOARD.
// Sources: Zeitlos's ddr3_ctrl.v and ddr3.v (the PHY's contract, the address
// map, the command encodings, the timings it names; JEDEC DDR3, Micron
// MT41K); mach65's sh_ddr3mem.v (the slow way, the handover).

`default_nettype none

module st_ddr3 #(
    parameter RD_LAT = 15,                      // READ to the PHY's rvalid, cycles of clk
    parameter HANDOVER = 6'd40                  // idle cycles before the PHY changes hands
) (
    // ---- the ST's side, pixel clock ----
    input  wire        pclk,
    input  wire        prst,
    input  wire        fast_want,               // the ST is to run: the engine takes the PHY
    output reg         fast_ok,                 // ... it has, and its periods are counted
    output reg  [3:0]  kp,                      // the period's CLK, free-running: the ST starts in step with it
    input  wire        c_req,                   // md_req: a level, stable from P0
    input  wire        c_we,
    input  wire [1:0]  c_be,
    input  wire [23:0] c_wa,
    input  wire [15:0] c_wd,
    output wire [15:0] c_q,                     // straight from the engine's register (see the timetable)
    input  wire [21:0] v_wa,                    // q_vidx: this period's fetch, bit 21 a word there
    input  wire [21:0] v_nx,                    // v_next: the next
    output wire [15:0] v_q,
    // the host's port, while the ST runs: a word, held until i_done
    input  wire        i_req,
    input  wire        i_we,
    input  wire [1:0]  i_be,
    input  wire [23:0] i_wa,
    input  wire [15:0] i_wd,
    output wire [15:0] i_q,
    output reg         i_done,
    // the slow way, while it is held: `s_req` held with the rest until `s_ack`
    input  wire        s_req,
    input  wire        s_reg,                   // 1: a register of Zeitlos's (0-2) or this module's (3); 0: a 32-bit word
    input  wire        s_we,
    input  wire [26:0] s_addr,
    input  wire [31:0] s_wdata,
    input  wire [3:0]  s_sel,
    output reg         s_ack,
    output reg  [31:0] s_rdata,
    output wire        late_o,
    // ---- the DDR3 side ----
    input  wire        clk,
    input  wire        rst,
    output reg  [26:0] wb_adr,
    output reg  [31:0] wb_dat_w,
    input  wire [31:0] wb_dat_r,
    output reg         wb_we,
    output reg  [3:0]  wb_sel,
    output reg         wb_stb,
    input  wire        wb_ack,
    output reg  [1:0]  reg_adr,
    output reg  [31:0] reg_dat_w,
    input  wire [31:0] reg_dat_r,
    output reg         reg_we,
    output reg         reg_stb,
    input  wire        reg_ack,
    output reg         eng_own,
    output reg  [3:0]  eng_cmd,
    output reg  [15:0] eng_a,
    output reg  [2:0]  eng_ba,
    output reg         eng_rden,
    output reg         eng_wren,
    output reg  [127:0] eng_wdata,
    input  wire        eng_rvalid,
    input  wire [127:0] eng_rdata,
    input  wire        init_done
);
    localparam [3:0] CMD_REF = 4'b0001, CMD_ACT = 4'b0011, CMD_RD = 4'b0101, CMD_WR = 4'b0100, CMD_DES = 4'b1111;
    localparam [8:0] REFI = 9'd500;             // 7.8 us

    // a word of the ST (big-endian) in a block (bytes in address order, the first in bits 7:0)
    function [15:0] wget; input [127:0] b; input [2:0] n;
        wget = {b[{n, 4'd0} +: 8], b[{n, 4'd0} + 8 +: 8]};
    endfunction
    // a write of a word into a block, as a mask and the word in every place (worked out a cycle
    // ahead, so that putting it in is one gate a bit)
    function [127:0] wmask; input [2:0] n; input [1:0] be;
        integer j; begin for (j = 0; j < 8; j = j + 1) wmask[16 * j +: 16] = (n == j) ? {{8{be[0]}}, {8{be[1]}}} : 16'd0; end
    endfunction
    function [127:0] wdata; input [15:0] d; wdata = {8{d[7:0], d[15:8]}}; endfunction

    // =====================================================================
    // pixel clock
    // =====================================================================
    always @(posedge pclk) kp <= prst ? 4'd0 : kp + 4'd1;
    reg  [1:0] own_s, late_s;
    reg        own_c, ok_c, late_c;             // on clk
    always @(posedge pclk) begin own_s <= {own_s[0], ok_c}; late_s <= {late_s[0], late_c}; fast_ok <= own_s[1] && fast_want; end
    assign late_o = late_s[1];
    // the host's port: done is a toggle from clk
    reg        hd_t; reg [2:0] hd_s;
    always @(posedge pclk) begin
        hd_s <= {hd_s[1:0], hd_t};
        i_done <= hd_s[2] ^ hd_s[1];
    end
    // the slow way
    reg         x_req; reg x_ack_c; reg [31:0] x_rdata_c; reg [1:0] xa_s;
    reg         late_clr_t;
    wire        own_reg = s_reg && s_addr[1:0] == 2'd3;
    always @(posedge pclk) begin
        xa_s <= {xa_s[0], x_ack_c};
        s_ack <= 1'b0;
        if (prst) begin x_req <= 1'b0; late_clr_t <= 1'b0; end
        else if (s_req && !s_ack && own_reg) begin
            // this module's register: bit 0 the slow way is open (the engine does not own the PHY), 1 late; a write clears late
            s_ack <= 1'b1; s_rdata <= {30'd0, late_s[1], !own_s[1]};
            if (s_we) late_clr_t <= ~late_clr_t;
        end
        else if (s_req && !s_ack && !x_req && !xa_s[1]) x_req <= 1'b1;
        else if (x_req && xa_s[1]) begin x_req <= 1'b0; s_ack <= 1'b1; s_rdata <= x_rdata_c; end
    end

    // =====================================================================
    // clk: the crossings in
    // =====================================================================
    reg [2:0] xr_s, lclr_s; reg [1:0] fw_s, ir_s;
    reg [2:0] kq0, kq1, kq2;                    // kp[3:1] sampled, three edges running
    always @(posedge clk) begin
        xr_s <= {xr_s[1:0], x_req}; fw_s <= {fw_s[0], fast_want}; ir_s <= {ir_s[0], i_req};
        lclr_s <= {lclr_s[1:0], late_clr_t};
        kq0 <= kp[3:1]; kq1 <= kq0; kq2 <= kq1;
    end

    // =====================================================================
    // clk: the engine
    // =====================================================================
    // The period's cycles: a command decided in cycle s goes to the PHY at the
    // edge that ends it, E(s+1). The 68000's access is looked at in cycle 0
    // and its ACTIVATE goes at E1: E1 is 15.6 to 39 ns after P0 (see `synced`).
    reg  [4:0]  s;
    reg         synced;
    reg  [5:0]  hand;
    reg         x_busy;
    // the 68000's access of the period
    reg         cp, cw;
    reg  [1:0]  cbe; reg [20:0] cblk; reg [2:0] cn; reg [15:0] cwd;
    reg  [15:0] cq;
    assign c_q = cq;
    // the video
    reg  [17:0] vtag0, vtag1; reg vval0, vval1; reg [127:0] vbuf0, vbuf1;
    reg         vfl; reg [17:0] vfltag;         // a read of the video's on its way
    reg         vgo, vlt; reg vvic; reg [17:0] vblk;   // vlt: after the 68000's read (its bank)
    reg         vwant; reg [17:0] vwblk; reg vwvic;
    reg  [15:0] vq;
    assign v_q = vq;
    // the host
    reg         hp, hgo, hw, ir_seen; reg [1:0] hbe; reg [20:0] hblk; reg [2:0] hn; reg [15:0] hwd; reg [15:0] hq;
    assign i_q = hq;
    // refresh
    reg  [8:0]  refi; reg [3:0] owed; reg rgo;
    // the reads on their way, oldest first: 0 the 68000's, 1 the video's, 2 the host's
    reg  [1:0]  rf0, rf1, rf2; reg [1:0] rn;
    reg  [127:0] cblock, hblock;
    reg  [127:0] cm, cd, hm, hd;                // the 68000's write, the host's: mask, data
    reg          sn0, sn1;                      // the 68000's write is to a block the video holds
    reg          vmerge;                        // ... to the block the video is reading this period
    function [127:0] mput; input [127:0] b; input [127:0] m; input [127:0] d; mput = (b & ~m) | (d & m); endfunction
    reg         cwr_go, hwr_go;

    function [2:0] bnk; input [20:0] b; bnk = b[9:7]; endfunction
    function [15:0] rowof; input [20:0] b; rowof = {5'd0, b[20:10]}; endfunction
    function [15:0] colof; input [20:0] b; colof = {5'd0, 1'b1, b[6:0], 3'b000}; endfunction   // A10: auto-precharge
    function [20:0] vb; input [17:0] v; vb = {3'd0, v}; endfunction                           // the video reads RAM only

    wire [17:0] vblk_now = v_wa[20:3], vblk_nx = v_nx[20:3];
    wire [17:0] vnx1 = vblk_nx + 18'd1;
    wire        h0nx = vval0 && vtag0 == vblk_nx, h1nx = vval1 && vtag1 == vblk_nx;
    wire        h0n1 = vval0 && vtag0 == vnx1,   h1n1 = vval1 && vtag1 == vnx1;
    wire        held_nx = h0nx || h1nx || (vfl && vfltag == vblk_nx);
    wire        held_n1 = h0n1 || h1n1 || (vfl && vfltag == vnx1);
    // cycle 0's decisions
    wire [20:0] c_blk = c_wa[23:3];
    wire        c_wr = c_req && c_we;
    wire        ref_now = owed != 4'd0;
    wire        v_now = vwant && !ref_now;
    wire        v_late = c_req && bnk(c_blk) == bnk(vb(vwblk));
    wire        h_now = hp && !hwr_go && !ref_now && !(v_now && v_late) && !(c_req && (bnk(c_blk) == bnk(hblk) || c_blk == hblk))
                        && !(v_now && bnk(vb(vwblk)) == bnk(hblk));
    wire        refi_end = refi == REFI - 9'd1;
    // a READ goes in the queue as it is decided: the 68000's at 1, the video's at 3 (or 5 when late),
    // the host's at 5 (never with the video's late one: h_now)
    wire        rd_push = synced && ((s == 5'd1 && cp) || (s == 5'd3 && vgo && !vlt) || (s == 5'd5 && ((vgo && vlt) || hgo)));
    wire [1:0]  rd_tag = s == 5'd1 ? 2'd0 : (s == 5'd3 || (vgo && vlt)) ? 2'd1 : 2'd2;
    wire [1:0]  rn_at = eng_rvalid ? rn - 2'd1 : rn;

`ifdef VERILATOR
    integer nlate = 0;
`endif
    always @(posedge clk) begin
        eng_cmd <= CMD_DES; eng_rden <= 1'b0; eng_wren <= 1'b0;
        wb_stb <= wb_stb & ~wb_ack; reg_stb <= reg_stb & ~reg_ack;
        if (lclr_s[2] ^ lclr_s[1]) late_c <= 1'b0;
        refi <= refi_end ? 9'd0 : refi + 9'd1;

        // ---- who owns the PHY ----
        if (!eng_own) begin
            ok_c <= 1'b0; synced <= 1'b0;
            if (fw_s[1] && init_done && !x_busy && !xr_s[1] && !wb_stb && !reg_stb) begin
                if (hand == HANDOVER) begin eng_own <= 1'b1; hand <= 6'd0; end else hand <= hand + 6'd1;
            end else hand <= 6'd0;
        end else if (!fw_s[1] && rn == 2'd0 && !cwr_go && !hwr_go && (!synced || s == 5'd31)) begin
            eng_own <= 1'b0; ok_c <= 1'b0; synced <= 1'b0;
        end

        // ---- the period: counted from kp's 0, once, then on by itself ----
        // kp[3:1] read 0 at the last two edges and not at the one before: the second
        // of those edges is 15.6 to 39 ns after kp became 0 (it is at a cycle's
        // distance from the change, or more, whatever the clocks' phase, and the
        // edge before it may have caught the change itself). Call it E1.
        s <= s + 5'd1;
        if (eng_own && !synced && kq0 == 3'd0 && kq1 == 3'd0 && kq2 != 3'd0) begin s <= 5'd2; synced <= 1'b1; ok_c <= 1'b1; end

        // refreshes owed: one more each 7.8 us, one less each REFRESH; nine owed is late
        owed <= owed + {3'd0, eng_own && synced && refi_end && owed != 4'd8} - {3'd0, synced && s == 5'd4 && rgo};
        if (eng_own && synced && refi_end && owed == 4'd8) late_c <= 1'b1;
        // taking the PHY over, the engine owes as many refreshes as the controller may have put
        // off (it gives them at once: a refresh early does no harm)
        if (!eng_own) owed <= 4'd7;

        if (eng_own && synced) begin
            case (s)
            5'd0: begin
                cp <= c_req; cw <= c_wr; cbe <= c_be; cblk <= c_blk; cn <= c_wa[2:0]; cwd <= c_wd;
                cm <= wmask(c_wa[2:0], c_be); cd <= wdata(c_wd);
                sn0 <= c_wr && vval0 && vb(vtag0) == c_blk; sn1 <= c_wr && vval1 && vb(vtag1) == c_blk;
                vmerge <= c_wr && v_now && vb(vwblk) == c_blk;
                rgo <= ref_now; vgo <= v_now; vlt <= v_late; vblk <= vwblk; vvic <= vwvic; hgo <= h_now;
                if (c_req) begin eng_cmd <= CMD_ACT; eng_ba <= bnk(c_blk); eng_a <= rowof(c_blk); end
            end
            5'd1: begin
                if (cp) begin eng_cmd <= CMD_RD; eng_rden <= 1'b1; eng_ba <= bnk(cblk); eng_a <= colof(cblk); end
                // the 68000's write into the video's blocks
                if (sn0) vbuf0 <= mput(vbuf0, cm, cd);
                if (sn1) vbuf1 <= mput(vbuf1, cm, cd);
            end
            5'd2, 5'd4: begin
                // the video's ACTIVATE: at 2, or at 4 when its bank is the 68000's (closed again by then);
                // or at 4 a refresh, or the host's ACTIVATE
                if (vgo && vlt == (s == 5'd4)) begin
                    eng_cmd <= CMD_ACT; eng_ba <= bnk(vb(vblk)); eng_a <= rowof(vb(vblk));
                    if (vvic) vval1 <= 1'b0; else vval0 <= 1'b0;
                    vfl <= 1'b1; vfltag <= vblk;
                end else if (s == 5'd4 && rgo) begin eng_cmd <= CMD_REF; eng_ba <= 3'd0; eng_a <= 16'd0; end
                else if (s == 5'd4 && hgo) begin eng_cmd <= CMD_ACT; eng_ba <= bnk(hblk); eng_a <= rowof(hblk); end
            end
            5'd3, 5'd5: begin
                if (vgo && vlt == (s == 5'd5)) begin eng_cmd <= CMD_RD; eng_rden <= 1'b1; eng_ba <= bnk(vb(vblk)); eng_a <= colof(vb(vblk)); end
                else if (s == 5'd5 && hgo) begin eng_cmd <= CMD_RD; eng_rden <= 1'b1; eng_ba <= bnk(hblk); eng_a <= colof(hblk); hp <= 1'b0; end
            end
            5'd10: begin
                // this period's fetch (taken by the ST at P0 + 468) and what to read next
                vq <= 16'hffff;
                if (v_wa[21]) begin
                    if (vval0 && vtag0 == vblk_now) vq <= wget(vbuf0, v_wa[2:0]);
                    else if (vval1 && vtag1 == vblk_now) vq <= wget(vbuf1, v_wa[2:0]);
                    else begin
                        late_c <= 1'b1;
`ifdef VERILATOR
                        if (nlate < 10) $display("st_ddr3: the video's block %05x not held (held %05x %0d, %05x %0d; in flight %0d %05x; next %05x)",
                            vblk_now, vtag0, vval0, vtag1, vval1, vfl, vfltag, vblk_nx);
                        nlate <= nlate + 1;
`endif
                    end
                end
                vwant <= 1'b0;
                if (v_nx[21]) begin
                    if (!held_nx) begin vwant <= 1'b1; vwblk <= vblk_nx; vwvic <= h0n1; end
                    else if (!held_n1) begin vwant <= 1'b1; vwblk <= vnx1; vwvic <= h0nx; end
                end
            end
            // the 68000's write: its block back at E19/E20; in a period with a refresh, after it, at
            // E22/E23 (where the host's write would go: the host waits in such a period)
            5'd18: if (cwr_go && !rgo) begin eng_cmd <= CMD_ACT; eng_ba <= bnk(cblk); eng_a <= rowof(cblk); end
            5'd19: if (cwr_go && !rgo) begin eng_cmd <= CMD_WR; eng_wren <= 1'b1; eng_wdata <= cblock; eng_ba <= bnk(cblk); eng_a <= colof(cblk); cwr_go <= 1'b0; end
            5'd21: if (cwr_go && rgo) begin eng_cmd <= CMD_ACT; eng_ba <= bnk(cblk); eng_a <= rowof(cblk); end
                   else if (hwr_go || (hgo && hw)) begin eng_cmd <= CMD_ACT; eng_ba <= bnk(hblk); eng_a <= rowof(hblk); end
            5'd22: if (cwr_go && rgo) begin eng_cmd <= CMD_WR; eng_wren <= 1'b1; eng_wdata <= cblock; eng_ba <= bnk(cblk); eng_a <= colof(cblk); cwr_go <= 1'b0; end
                   else if (hwr_go) begin eng_cmd <= CMD_WR; eng_wren <= 1'b1; eng_wdata <= hblock; eng_ba <= bnk(hblk); eng_a <= colof(hblk); hwr_go <= 1'b0; end
            5'd31: begin cp <= 1'b0; cw <= 1'b0; vgo <= 1'b0; hgo <= 1'b0; rgo <= 1'b0; end
            default: ;
            endcase
        end

        // ---- the reads coming back (in the order they went) ----
        if (eng_rvalid) begin
            case (rf0)
            2'd0: begin                         // the 68000's: to it at E18, and a write's block back
                cq <= wget(eng_rdata, cn);
                if (s != 5'd17) begin
                    late_c <= 1'b1;
`ifdef VERILATOR
                    if (nlate < 10) $display("st_ddr3: the 68000's block at cycle %0d", s);
                    nlate <= nlate + 1;
`endif
                end
                if (cw) begin cblock <= mput(eng_rdata, cm, cd); cwr_go <= 1'b1; end
            end
            2'd1: begin                         // the video's (the 68000's write of this period goes in after)
                if (vvic) begin vbuf1 <= vmerge ? mput(eng_rdata, cm, cd) : eng_rdata; vtag1 <= vblk; vval1 <= 1'b1; end
                else      begin vbuf0 <= vmerge ? mput(eng_rdata, cm, cd) : eng_rdata; vtag0 <= vblk; vval0 <= 1'b1; end
                vfl <= 1'b0;
            end
            default: begin                      // the host's
                hq <= wget(eng_rdata, hn);
                if (hw) begin
                    hblock <= mput(eng_rdata, hm, hd); hwr_go <= 1'b1;
                    if (vval0 && vb(vtag0) == hblk) vbuf0 <= mput(vbuf0, hm, hd);
                    if (vval1 && vb(vtag1) == hblk) vbuf1 <= mput(vbuf1, hm, hd);
                end
                hd_t <= ~hd_t;
            end
            endcase
            rf0 <= rf1; rf1 <= rf2;
        end
        if (rd_push) case (rn_at) 2'd0: rf0 <= rd_tag; 2'd1: rf1 <= rd_tag; default: rf2 <= rd_tag; endcase
        rn <= rn + {1'b0, rd_push} - {1'b0, eng_rvalid};
`ifdef VERILATOR
        if (eng_rvalid && rn == 2'd0) begin late_c <= 1'b1; $display("st_ddr3: a block came back that no READ was queued for"); end
`endif

        // ---- the host's port: a request seen (its fields have stood since it was raised) ----
        if (ir_s[1] && !ir_seen && !hp) begin
            hp <= 1'b1; ir_seen <= 1'b1; hw <= i_we; hbe <= i_be; hblk <= i_wa[23:3]; hn <= i_wa[2:0]; hwd <= i_wd;
            hm <= wmask(i_wa[2:0], i_be); hd <= wdata(i_wd);
        end
        if (!ir_s[1]) ir_seen <= 1'b0;

        // ---- the slow way, while the controller has the PHY ----
        if (!x_busy && xr_s[1] && !x_ack_c && !eng_own && !fw_s[1]) begin
            x_busy <= 1'b1;
            if (s_reg) begin reg_adr <= s_addr[1:0]; reg_dat_w <= s_wdata; reg_we <= s_we; reg_stb <= 1'b1; end
            else begin wb_adr <= s_addr; wb_dat_w <= s_wdata; wb_we <= s_we; wb_sel <= s_sel; wb_stb <= 1'b1; end
        end
        if (x_busy && (wb_ack || reg_ack)) begin x_busy <= 1'b0; x_ack_c <= 1'b1; x_rdata_c <= wb_ack ? wb_dat_r : reg_dat_r; end
        if (x_ack_c && !xr_s[1]) x_ack_c <= 1'b0;

        if (rst) begin
            eng_own <= 1'b0; hand <= 6'd0; synced <= 1'b0; ok_c <= 1'b0; late_c <= 1'b0; s <= 5'd0;
            refi <= 9'd0; owed <= 4'd0; rn <= 2'd0; cp <= 1'b0; cw <= 1'b0; vgo <= 1'b0; hgo <= 1'b0; rgo <= 1'b0;
            vval0 <= 1'b0; vval1 <= 1'b0; vfl <= 1'b0; vwant <= 1'b0; hp <= 1'b0; cwr_go <= 1'b0; hwr_go <= 1'b0;
            hd_t <= 1'b0; ir_seen <= 1'b0;
            x_busy <= 1'b0; x_ack_c <= 1'b0; wb_stb <= 1'b0; reg_stb <= 1'b0;
            wb_adr <= 27'd0; wb_dat_w <= 32'd0; wb_we <= 1'b0; wb_sel <= 4'd0; reg_adr <= 2'd0; reg_dat_w <= 32'd0; reg_we <= 1'b0;
            eng_a <= 16'd0; eng_ba <= 3'd0; eng_wdata <= 128'd0; cq <= 16'hffff; vq <= 16'hffff; hq <= 16'd0;
        end
    end
endmodule

`default_nettype wire
