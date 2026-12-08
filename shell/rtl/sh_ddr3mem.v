/*
 * mach65 shell -- main memory on DDR3, behind Zeitlos's controller and
 * PHY (shell/ext/zeitlos/ddr3), with an answer in time for a machine.
 *
 * Two clocks. The DDR3 side runs on Zeitlos's 48 MHz system clock
 * (`clk`), which belongs to its PHY. The machine runs on the pixel
 * clock (`pclk`), which has nothing to do with it. What crosses is
 * said at each crossing.
 *
 * Two ways in:
 *
 * The slow way (the I/O processor: training, loading): one access at
 * a time through Zeitlos's controller as Zeitlos uses it, memory words
 * and its three registers, handed across with a four-phase handshake.
 *
 * The fast way (the machine, while it runs): "the engine" here takes
 * the PHY's command side from the controller (ddr3_m65.v) and issues
 * ACTIVATE, READ with auto-precharge, and REFRESH itself, on a
 * timetable. A read brings a block of 16 bytes (the part's shortest
 * burst), kept per port; a byte of a block that is held is answered
 * from it.
 *
 * -- the timetable, in cycles of `clk` (20.8 ns) --
 *
 * The PHY gives a block RD_LAT cycles after the READ (15 on the ECP5
 * PHY: Zeitlos's fixed capture latency), and READ is two cycles after
 * ACTIVATE, as the controller spaces them. So a block is here 18 or 19
 * cycles after its request is seen, 2 after it was made: about 440 ns,
 * whatever else is going on -- if nothing is in its way. What could be:
 *
 *   another read: READs are kept G = 5 cycles apart or more (bursts
 *       never touch, which is all the PHY has ever been run with);
 *   a refresh: 13 cycles (tRFC, 260 ns) with every bank idle.
 *
 * The processor's request comes at a known beat: every processor
 * cycle, 26.7 cycles of `clk` or more, just after `cpu_tick`. Counting
 * from each tick T:
 *
 *     T+3 .. T+4    the processor's read starts, if it needs a block
 *                   (the tick is seen 2 or 3 cycles after it). Nothing
 *                   is ever in its way: the block is there 22 or 23
 *                   cycles after the tick, 480 ns at the worst. (It is
 *                   wanted at the next tick, 26.7 cycles, 556 ns.)
 *     T+5 .. T+20   the picture unit's read may start. Outside these
 *                   it waits for the next tick's: 12 cycles at most.
 *     T+8 .. T+12   a refresh may start (it is over before the next
 *                   tick), when the rule below lets it.
 *
 * The picture unit says what it will need early (`a_pre`: nes_ppu.v's
 * `pre_addr`), 23 pixel clocks (913 ns, 43 cycles here) or more before
 * the first byte is taken; a read takes 20 cycles from its start to
 * the block, 3 go to the crossings: it may wait 17, and no more.
 *
 * A refresh keeps the memory for 14 cycles, and after it the picture
 * unit's window is closed until the next tick's: a request that met
 * one would wait up to 25. So a refresh may never meet one:
 *
 *   - while the picture unit fetches (`a_fast`), its early addresses
 *     come by the clock, 62 cycles apart or more (`a_pre_tog` turns
 *     over with each, a new block or not). A refresh starts only 6 to
 *     52 cycles after one, and after that one's read: it is over, and
 *     the window open again, at most 15 cycles after the next can
 *     come. There is such a slot after every early address, 160 ns of
 *     memory time in every 1.3 us; one in six is needed.
 *   - while it does not, it reads only what the processor makes it
 *     read through its data port, and the byte is taken two processor
 *     cycles after the address at the earliest (53 cycles; the worst
 *     with a refresh in the way is 45). Fetching can begin under a
 *     refresh's feet in one way only, a write of the processor's: so
 *     here a refresh starts only in a processor cycle that is no
 *     write (`b_we`), and it is over before the next begins. (The
 *     other way it begins, the line before the first, `a_fast`
 *     announces 41 dots early.)
 *
 * Eight refreshes may be owed (the part allows it); the stand-in for
 * the PHY in sim/ counts them, and so does this module: `owed` at
 * eight is the timetable not holding (it sets the processor's late
 * mark: nothing was read wrong, but the memory was not kept as its
 * maker asks).
 *
 * The program ROM is in bank 0, the pattern ROM in bank 1, so the two
 * never wait for each other's row to close.
 *
 * `late` (to the I/O processor, sticky, a bit a port) is set when the
 * processor's block was still on its way at the next tick, or the
 * picture unit's 40 cycles after it was asked for (52 when it is not
 * fetching): the timetable did not hold, and what the machine then
 * read may have been the block before.
 *
 * -- crossings --
 *
 *   pclk -> clk: the tick and the picture unit's request are a toggle
 *       each, through two registers; an address changed at the same
 *       edge as its toggle and is taken when the toggle is seen. The
 *       processor has no request of its own: its address changes at
 *       the tick, and is looked at when the tick is seen.
 *   clk -> pclk: a block register changes once per read, at a time
 *       the timetable puts well before its use. The picture unit's
 *       byte is registered once on `pclk` on its way; the processor's
 *       is not (it has the time less to spare), and the machine takes
 *       it only at a tick.
 *
 * NOT RUN ON A BOARD. The PHY has run on Mozart ML2 under Zeitlos with
 * one read at a time; reads a few cycles apart, their data still on
 * its way through the PHY, are new to it.
 *
 * Sources: Zeitlos's ddr3_ctrl.v and ddr3.v (the command encodings,
 * the address split, the spacings it keeps, its registers); the DDR3
 * timings it names (JEDEC, Micron MT41K): tRCD, tRTP, tRP, tRC, tRRD,
 * tCCD, tRFC, tREFI.
 */
`default_nettype none
module sh_ddr3mem #(
    parameter RD_LAT = 15,          // cycles from READ to the PHY's rvalid (for the window's arithmetic only)
    parameter TRFC_CYC = 13
) (
    // ---- the machine's side, pixel clock ----
    input  wire        pclk,
    input  wire        prst,
    input  wire        fast_want,   // the machine is to run: the engine takes the memory
    input  wire        run,         // the machine runs: requests count
    input  wire        cpu_tick,    // one pixel clock, at each processor cycle's end
    // port a (the picture unit's ROM)
    input  wire        a_cs,
    input  wire [17:0] a_addr,
    input  wire        a_pre_cs,
    input  wire [17:0] a_pre,
    input  wire        a_pre_tog,   // turns over with every early address of the fetch pattern (nes_ppu.v)
    input  wire        a_fast,      // the picture unit fetches, or will within 41 dots
    output reg  [7:0]  a_q,
    // port b (the processor's ROM)
    input  wire        b_cs,
    input  wire [18:0] b_addr,
    input  wire        b_we,        // this processor cycle is a write (anywhere)
    output wire [7:0]  b_q,
    // the slow way: `s_req` held with the rest until `s_ack`
    input  wire        s_req,
    input  wire        s_reg,       // 1: a register (0 to 2 Zeitlos's, 3 this module's); 0: a memory word
    input  wire        s_we,
    input  wire [26:0] s_addr,
    input  wire [31:0] s_wdata,
    input  wire [3:0]  s_sel,
    output reg         s_ack,
    output reg  [31:0] s_rdata,

    // ---- the DDR3 side, Zeitlos's system clock ----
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
    input  wire        eng_rvalid,
    input  wire [127:0] eng_rdata,
    input  wire        init_done
);
    localparam [3:0] CMD_REF = 4'b0001, CMD_ACT = 4'b0011, CMD_RD = 4'b0101, CMD_DES = 4'b1111;
    localparam G = 5;               // READ to READ, at least
    localparam W0 = 5, W1 = 20;     // the picture unit's window after a tick
    localparam BANK_BUSY = 5;       // READ to the next ACTIVATE of its bank (tRTP + tRP, and one)
    localparam HANDOVER = 6'd40;    // idle cycles before the engine takes the PHY, and before it gives it back
    localparam [9:0] REFI = 10'd374;    // 7.8 us

    // =====================================================================
    // pixel clock: what the machine asks for
    // =====================================================================
    // The picture unit: a toggle when the block it wants is not the one
    // asked for last. The processor asks for nothing here: its address
    // changes at the tick and stands for a cycle, and the other side
    // looks at it when it sees the tick.
    reg [13:0] p_blk; reg p_have, p_tog;
    reg        tick_tog;
    wire p_new_pre = run && a_pre_cs && (!p_have || a_pre[17:4] != p_blk);
    wire p_new_now = run && a_cs && (!p_have || a_addr[17:4] != p_blk);
    // (clk -> pclk) the blocks, and what the other side says of itself
    reg  [127:0] blk_a, blk_b;      // on `clk`
    reg          slow_ok_c;         // on `clk`: the controller has the memory, the slow way is open
    reg          late_c /* verilator public */, late_p /* verilator public */;    // on `clk`, sticky
    reg  [1:0]   ok_s, lc_s, lp_s;
    // The processor's byte straight from its block: the block changes
    // well before the tick that takes the byte, and nothing in the
    // machine takes it at any other time.
    assign b_q = blk_b[{b_addr[3:0], 3'b000} +: 8];
    always @(posedge pclk) begin
        a_q <= blk_a[{a_addr[3:0], 3'b000} +: 8];
        ok_s <= {ok_s[0], slow_ok_c}; lc_s <= {lc_s[0], late_c}; lp_s <= {lp_s[0], late_p};
        if (cpu_tick) tick_tog <= ~tick_tog;
        // an address that is being read now and is not the block held goes before an early notice
        if (p_new_now) begin p_blk <= a_addr[17:4]; p_have <= 1'b1; p_tog <= ~p_tog; end
        else if (p_new_pre) begin p_blk <= a_pre[17:4]; p_have <= 1'b1; p_tog <= ~p_tog; end
        if (prst || !run) p_have <= 1'b0;
        if (prst) begin p_tog <= 1'b0; tick_tog <= 1'b0; end
    end

    // =====================================================================
    // the slow way, pixel clock side: hold the request, wait for the answer
    // =====================================================================
    reg         x_req;              // to `clk`
    reg         x_ack_c;            // on `clk`
    reg  [31:0] x_rdata_c;          // on `clk`, still while x_ack_c
    reg  [1:0]  xa_s;
    reg         late_clr_t;         // a toggle to `clk`: forget the late marks
    wire        own_reg = s_reg && s_addr[1:0] == 2'd3;
    always @(posedge pclk) begin
        xa_s <= {xa_s[0], x_ack_c};
        s_ack <= 1'b0;
        if (prst) begin x_req <= 1'b0; late_clr_t <= 1'b0; end
        else if (s_req && !s_ack && own_reg) begin
            // this module's own register: bit 0 the slow way is open, 1 and 2 late (processor, picture unit); written, clears them
            s_ack <= 1'b1; s_rdata <= {29'd0, lp_s[1], lc_s[1], ok_s[1]};
            if (s_we) late_clr_t <= ~late_clr_t;
        end
        else if (s_req && !s_ack && !x_req && !xa_s[1]) x_req <= 1'b1;
        else if (x_req && xa_s[1]) begin x_req <= 1'b0; s_ack <= 1'b1; s_rdata <= x_rdata_c; end
    end

    // =====================================================================
    // 48 MHz: the slow way's other side, and the engine
    // =====================================================================
    reg [2:0] xr_s, tk_s, pt_s, lclr_s, st_s; reg [1:0] fw_s, run_s, fa_s;
    always @(posedge clk) begin
        xr_s <= {xr_s[1:0], x_req}; tk_s <= {tk_s[1:0], tick_tog};
        pt_s <= {pt_s[1:0], p_tog}; fw_s <= {fw_s[0], fast_want}; run_s <= {run_s[0], run};
        lclr_s <= {lclr_s[1:0], late_clr_t}; st_s <= {st_s[1:0], a_pre_tog}; fa_s <= {fa_s[0], a_fast};
    end
    wire p_stb = st_s[2] ^ st_s[1];     // an early address of the fetch pattern went by
    wire tick = tk_s[2] ^ tk_s[1];
    wire p_ask = pt_s[2] ^ pt_s[1];
    reg [14:0] c_adr; reg [13:0] p_adr;
    // the processor's address, looked at when the tick is seen (it has stood for two cycles by then)
    reg        c_have;
    wire       c_ask = tick && run_s[1] && b_cs && (!c_have || b_addr[18:4] != c_adr);
    reg  [5:0] p_age;               // cycles a picture unit's request has been waiting for its block
    reg        p_wait;

    reg        x_busy;
    reg  [5:0] hand;                // idle cycles counted for a handover
    reg        c_pend, p_pend;
    reg  [5:0] since;               // cycles since the tick, stopping at 63
    reg  [3:0] gap;                 // cycles since the last READ, stopping at 15
    reg  [2:0] busy0, busy1;        // each bank: cycles until it may be activated again
    reg  [4:0] refw;                // cycles of a refresh left
    reg  [9:0] refi;
    reg  [3:0] owed;                // refreshes owed (the part allows eight to be put off)
    reg  [1:0] seq;                 // 0 idle, 1 the cycle after ACTIVATE, 2 READ goes out
    reg        seq_a;               // the read in hand is port a's
    reg  [3:0] fifo_v, fifo_a;      // reads on their way through the PHY, oldest at bit 0
    wire banks_idle = (busy0 == 3'd0) && (busy1 == 3'd0);
    wire quiet = (since == 6'd63);  // no ticks: the machine is not running yet
    wire win = quiet || (since >= W0 && since <= W1);
    wire gap_ok = (gap + 4'd2 >= G);
    wire can = eng_own && fw_s[1] && seq == 2'd0 && refw == 5'd0;
    wire go_c = can && c_pend && busy0 == 3'd0 && gap_ok;
    wire go_p = can && !go_c && p_pend && win && busy1 == 3'd0 && gap_ok;
    // a refresh's slot: see the head of the file
`ifdef VERILATOR
    reg  [5:0] worst_pf /* verilator public */ = 0, worst_ps /* verilator public */ = 0, worst_c /* verilator public */ = 0;
`endif
    reg  [5:0] since_p;             // cycles since an early address of the fetch pattern, stopping at 63
    reg        cyc_we;              // this processor cycle is a write
    reg        p_fast;              // the request waiting was made while fetching
    wire slot = (since >= 6'd8 && since <= 6'd12) &&
                (fa_s[1] ? (since_p >= 6'd6 && since_p <= 6'd52) : !cyc_we);
    wire due = (refi == REFI - 10'd1);
    wire go_r = can && !c_pend && !p_pend && !c_ask && !p_ask && owed != 4'd0 && banks_idle && (quiet || slot);

    always @(posedge clk) begin
        eng_cmd <= CMD_DES; eng_rden <= 1'b0;
        wb_stb <= wb_stb & ~wb_ack; reg_stb <= reg_stb & ~reg_ack;
        if (since != 6'd63) since <= since + 6'd1;
        if (tick) begin since <= 6'd0; cyc_we <= b_we; end
        if (p_stb) since_p <= 6'd0; else if (since_p != 6'd63) since_p <= since_p + 6'd1;
        if (gap != 4'd15) gap <= gap + 4'd1;
        if (busy0 != 3'd0) busy0 <= busy0 - 3'd1;
        if (busy1 != 3'd0) busy1 <= busy1 - 3'd1;
        if (refw != 5'd0) refw <= refw - 5'd1;
        if (c_ask) begin c_pend <= 1'b1; c_adr <= b_addr[18:4]; c_have <= 1'b1; end
        if (p_ask) begin p_pend <= 1'b1; p_adr <= p_blk; p_wait <= 1'b1; p_age <= 6'd0; p_fast <= fa_s[1]; end
        else if (p_wait && p_age != 6'd63) p_age <= p_age + 6'd1;
        if (!run_s[1]) c_have <= 1'b0;
        // late: the processor's block must be back by the next tick (26 cycles at the least), the picture
        // unit's within 40 cycles of its request (its 913 ns less the crossings)
        if (tick && run_s[1] && (c_pend || (seq != 2'd0 && !seq_a) || |(fifo_v & ~fifo_a))) late_c <= 1'b1;
        if (p_wait && p_age == (p_fast ? 6'd40 : 6'd52)) late_p <= 1'b1;
        if (lclr_s[2] ^ lclr_s[1]) begin late_c <= 1'b0; late_p <= 1'b0; end
        // refreshes come due whoever owns the PHY; the engine pays them while it does
        if (refi == REFI - 10'd1) refi <= 10'd0; else refi <= refi + 10'd1;
        if (eng_own) begin
            if (due && !go_r) begin if (owed != 4'd8) owed <= owed + 4'd1; else late_c <= 1'b1; end
            if (go_r && !due) owed <= owed - 4'd1;
        end

        // ---- who owns the PHY ----
        if (!eng_own) begin
            owed <= 4'd0; c_pend <= 1'b0; p_pend <= 1'b0;
            if (fw_s[1] && init_done && !x_busy && !xr_s[1] && !wb_stb && !reg_stb) begin
                if (hand == HANDOVER) begin eng_own <= 1'b1; hand <= 6'd0; end else hand <= hand + 6'd1;
            end else hand <= 6'd0;
            slow_ok_c <= !fw_s[1] && hand == 6'd0;
        end else begin
            slow_ok_c <= 1'b0;
            if (!fw_s[1] && seq == 2'd0 && refw == 5'd0 && fifo_v == 4'd0) begin
                if (hand == HANDOVER) begin eng_own <= 1'b0; hand <= 6'd0; end else hand <= hand + 6'd1;
            end else hand <= 6'd0;
        end

        // ---- the engine ----
        if (go_c || go_p) begin
            eng_cmd <= CMD_ACT;
            eng_ba <= go_c ? 3'd0 : 3'd1;
            eng_a <= go_c ? {8'd0, c_adr[14:7]} : {9'd0, p_adr[13:7]};
            seq <= 2'd1; seq_a <= go_p;
            if (go_c) c_pend <= c_ask; else p_pend <= p_ask;
        end
        if (seq == 2'd1) seq <= 2'd2;
        if (seq == 2'd2) begin
            eng_cmd <= CMD_RD; eng_rden <= 1'b1;
            eng_ba <= seq_a ? 3'd1 : 3'd0;
            eng_a <= {5'd0, 1'b1, (seq_a ? p_adr[6:0] : c_adr[6:0]), 3'b000};
            seq <= 2'd0; gap <= 4'd0;
            if (seq_a) busy1 <= BANK_BUSY; else busy0 <= BANK_BUSY;
            // into the queue behind the reads already on their way
            if (!fifo_v[0])      begin fifo_v[0] <= 1'b1; fifo_a[0] <= seq_a; end
            else if (!fifo_v[1]) begin fifo_v[1] <= 1'b1; fifo_a[1] <= seq_a; end
            else if (!fifo_v[2]) begin fifo_v[2] <= 1'b1; fifo_a[2] <= seq_a; end
            else                 begin fifo_v[3] <= 1'b1; fifo_a[3] <= seq_a; end
        end
        if (go_r) begin
            eng_cmd <= CMD_REF; eng_ba <= 3'd0; eng_a <= 16'd0;
            refw <= TRFC_CYC + 5'd1;
        end
`ifdef VERILATOR
        // for the bench: the longest a block took (the picture unit's from its request, fetching and not;
        // the processor's from the tick being seen)
        if (eng_rvalid && fifo_a[0] && p_wait) begin
            if (p_fast && p_age > worst_pf) worst_pf <= p_age;
            if (!p_fast && p_age > worst_ps) worst_ps <= p_age;
        end
        if (eng_rvalid && !fifo_a[0] && since > worst_c) worst_c <= since;
`endif
        if (eng_rvalid) begin
            if (fifo_a[0]) begin blk_a <= eng_rdata; if (!p_ask && !p_pend && !(seq != 2'd0 && seq_a)) p_wait <= 1'b0; end
            else blk_b <= eng_rdata;
            fifo_v <= {1'b0, fifo_v[3:1]}; fifo_a <= {1'b0, fifo_a[3:1]};
            // (a READ and an answer in the same cycle: the READ's entry moves down with the rest)
            if (seq == 2'd2) begin
                if (!fifo_v[1])      begin fifo_v[0] <= 1'b1; fifo_a[0] <= seq_a; end
                else if (!fifo_v[2]) begin fifo_v[1] <= 1'b1; fifo_a[1] <= seq_a; end
                else if (!fifo_v[3]) begin fifo_v[2] <= 1'b1; fifo_a[2] <= seq_a; end
                else                 begin fifo_v[3] <= 1'b1; fifo_a[3] <= seq_a; end
            end
        end
        // a request made while the last one of its port was being taken is kept (c_pend, p_pend above)

        // ---- the slow way ----
        if (!x_busy && xr_s[1] && !x_ack_c && !eng_own && !fw_s[1]) begin
            x_busy <= 1'b1;
            if (s_reg) begin reg_adr <= s_addr[1:0]; reg_dat_w <= s_wdata; reg_we <= s_we; reg_stb <= 1'b1; end
            else begin wb_adr <= s_addr; wb_dat_w <= s_wdata; wb_we <= s_we; wb_sel <= s_sel; wb_stb <= 1'b1; end
        end
        if (x_busy && (wb_ack || reg_ack)) begin
            x_busy <= 1'b0; x_ack_c <= 1'b1; x_rdata_c <= wb_ack ? wb_dat_r : reg_dat_r;
        end
        if (x_ack_c && !xr_s[1]) x_ack_c <= 1'b0;

        if (rst) begin
            eng_own <= 1'b0; hand <= 6'd0; c_pend <= 1'b0; p_pend <= 1'b0; since <= 6'd63; gap <= 4'd15;
            busy0 <= 3'd0; busy1 <= 3'd0; refw <= 5'd0; refi <= 10'd0; owed <= 4'd0; seq <= 2'd0; seq_a <= 1'b0;
            fifo_v <= 4'd0; fifo_a <= 4'd0; since_p <= 6'd63; cyc_we <= 1'b0; p_fast <= 1'b0; slow_ok_c <= 1'b0; c_have <= 1'b0; p_wait <= 1'b0; p_age <= 6'd0; late_c <= 1'b0; late_p <= 1'b0;
            x_busy <= 1'b0; x_ack_c <= 1'b0; wb_stb <= 1'b0; reg_stb <= 1'b0;
            wb_adr <= 27'd0; wb_dat_w <= 32'd0; wb_we <= 1'b0; wb_sel <= 4'd0; reg_adr <= 2'd0; reg_dat_w <= 32'd0; reg_we <= 1'b0;
            eng_a <= 16'd0; eng_ba <= 3'd0; blk_a <= 128'd0; blk_b <= 128'd0;
        end
    end
    wire _unused = &{1'b0, RD_LAT[0]};
endmodule
`default_nettype wire
