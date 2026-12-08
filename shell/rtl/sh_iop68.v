/*
 * mach68 shell -- the I/O processor for the Atari ST: mach65's
 * (shell/rtl/sh_iop.v: Zeitlos's zeitlos32 with its firmware in block
 * RAM, the card, the text, the outside bus for USB) with the ST's
 * registers in place of the NES's. It reads the card, loads the ROM into
 * the SDRAM through st_sys's host port, serves the floppy's sectors from
 * the disk images, is the keyboard processor at the other end of the
 * keyboard line (the protocol is in its firmware; the line's pace is
 * here), and switches the machine on and off.
 *
 *   0000_0000  RAM_KB of memory, the firmware (shell/fw, st_main.c) in it from the start
 *   2000_0000  the text's cells, a word each, write only (sh_text.v)
 *   3000_0000  registers:
 *        00  r   "M68I"
 *        04  r   milliseconds since reset
 *        08  rw  bit 0 the machine is held (1 after reset), 1 the text is
 *                shown, 2 the LED
 *        0c  r   bit 0 the machine runs, 1 a floppy request is waiting,
 *                2 the machine reset its chips since this was last read
 *                (RESET: the keyboard processor starts again),
 *                3 the menu key, 24 the SDRAM is ready
 *        10  rw  the machine: bit 0 monochrome, 2:1 and 4:3 the banks
 *                fitted (1 128 KB, 2 512 KB, 3 2 MB), 5 a 256 KB ROM at
 *                E00000 (else 192 KB at FC0000)
 *        14  rw  the host port: the SDRAM's word address (24 bits); it
 *                counts up after each access of 18
 *        18  rw  a 16-bit word of the SDRAM, written or read (the access
 *                waits for its turn: a slot every 500 ns)
 *        1c  r   the floppy request: bit 31 waiting, 30 the drive, 29:28
 *                the kind (0 read a sector into RAM, 1 write one from
 *                RAM, 2 an address's 6 bytes into RAM), 15:8 and 7:0
 *                what an address gives (side, track)
 *        20  r   ... the byte in the image
 *        24  r   ... the ST's RAM address
 *        28  w   ... done: the machine goes on
 *        2c  r   the MMU's configuration (3:0), for the firmware to fold
 *                the ST's RAM addresses as the machine does
 *        30  rw  drive 0: 7:0 tracks, 9:8 sides, 13:10 sectors a track,
 *                16 a drive, 17 a disk in it, 18 write-protected
 *        34  rw  drive 1, the same
 *        38  r   a byte from the ST to its keyboard: bit 8 there is one
 *                (reading takes it); 16 bytes are kept
 *        3c  w   a byte from the keyboard to the ST; 16 are kept, and
 *                they go one each 1.28 ms (the line's 7812.5 baud);
 *            r   the bytes not sent yet
 *   4000_0000  main memory the slow way, where it is DDR3 (rtl/st/st_ddr3.v: Zeitlos's
 *              controller), while the machine is held: 32-bit words
 *   6000_0000  ... its registers: Zeitlos's STATUS, TUNE, CTRL, and st_ddr3.v's
 *              (mach65's shell/fw/mem_ddr3.c trains the PHY through them)
 *   7000_0000  the USB host controller, where there is one (sh_usb.v)
 *   5000_0000  the card: SPI (Zeitlos's spim.v)
 * Anything else answers at once and reads as nothing.
 *
 * Sources: Zeitlos (the core, the SPI master) and machboot (how its SoC
 * wires them), both ours; mach65's sh_iop.v; IKBD-PROT (the line's rate).
 */
`default_nettype none
module sh_iop68 #(
    parameter FIRMWARE = "build/fw/st/iop.hex",
    parameter CLK_HZ = 32084988,
    parameter CPU_HZ = 8021247,
    parameter RAM_KB = 64
) (
    input  wire        clk,
    input  wire        rst,
    // the card
    output wire        sd_ss,
    output wire        sd_sck,
    output wire        sd_mosi,
    input  wire        sd_miso,
    // the text
    output wire        text_wr,
    output wire [10:0] text_addr,
    output wire [8:0]  text_data,
    // the machine (rtl/st/st_sys.v)
    output reg         hold,
    output reg         show_text,
    output reg         led,
    output reg         mono,
    output reg  [1:0]  bank0, bank1,
    output reg         rom_e0,
    input  wire        running,
    input  wire        menu_key,
    input  wire        mem_ready,
    output reg         i_req,
    output reg         i_we,
    output reg  [23:0] i_wa,
    output reg  [15:0] i_wd,
    input  wire [15:0] i_q,
    input  wire        i_done,
    input  wire        hreq,
    input  wire [1:0]  hop,
    input  wire        hdrive,
    input  wire [31:0] hoff,
    input  wire [23:0] haddr,
    input  wire [7:0]  hid0, hid1,
    output reg         hdone,
    input  wire [3:0]  memconf,
    output reg  [18:0] drv0, drv1,
    input  wire        tick,           // the ST's CPU clock edge
    input  wire        chips_reset,
    input  wire        kb_tx_v,
    input  wire [7:0]  kb_tx_d,
    output reg         kb_rx_v,
    output reg  [7:0]  kb_rx_d,
    // DDR3 the slow way (tie d_ack to d_req where there is none)
    output wire        d_req,
    output wire        d_reg,
    output wire        d_we,
    output wire [26:0] d_addr,
    output wire [31:0] d_wdata,
    output wire [3:0]  d_sel,
    input  wire        d_ack,
    input  wire [31:0] d_rdata,
    // the outside bus: the USB host controller (tie x_ack to x_req where there is none)
    output wire        x_req,
    output wire        x_we,
    output wire [26:0] x_addr,
    output wire [31:0] x_wdata,
    output wire [3:0]  x_sel,
    input  wire        x_ack,
    input  wire [31:0] x_rdata
);
    wire [31:0] adr, dat_o;
    reg  [31:0] dat_i;
    wire [3:0]  sel;
    wire        we, stb, cyc;
    reg         ack;
    zeitlos32_wb #(
        .PROGADDR_RESET(32'h0000_0000), .PROGADDR_IRQ(32'h0000_0010), .STACKADDR(RAM_KB * 1024),
        // RV32I: no multiply, divide or compressed instructions (the firmware brings its own
        // arithmetic, shell/fw/rt_rv32i.c): 1,300 cells fewer, for the 25F
        .ENABLE_MUL(0), .ENABLE_DIV(0), .FAST_MUL(0), .ENABLE_COUNTERS(0),
        .ENABLE_COMPRESSED(0), .ENABLE_FETCH_BUFFER(0),
        .MASKED_IRQ(32'hffff_ffff)
    ) cpu (
        .wb_clk_i(clk), .wb_rst_i(rst),
        .wbm_adr_o(adr), .wbm_dat_o(dat_o), .wbm_dat_i(dat_i), .wbm_we_o(we), .wbm_sel_o(sel),
        .wbm_stb_o(stb), .wbm_ack_i(ack), .wbm_cyc_o(cyc),
        .mtu_base(32'h0000_0000), .mem_instr(), .irq(32'h0000_0000), .eoi(), .trap()
    );
    wire [3:0] page = adr[31:28];
    wire cs_ram = (page == 4'h0), cs_text = (page == 4'h2), cs_io = (page == 4'h3), cs_sd = (page == 4'h5);
    wire cs_x = (page == 4'h7);
    wire cs_d = (page == 4'h4) || (page == 4'h6);
    reg  d_done; reg [31:0] d_q;
    assign d_req = req && cs_d && !d_done;
    assign d_reg = page == 4'h6;
    assign d_we = we;
    assign d_addr = page == 4'h6 ? {25'd0, adr[3:2]} : adr[28:2];
    assign d_wdata = dat_o;
    assign d_sel = sel;
    always @(posedge clk) begin
        d_done <= !rst && d_req && d_ack;
        if (d_ack) d_q <= d_rdata;
    end
    wire req = cyc && stb;
    reg  x_done;
    assign x_req = req && cs_x && !x_done;
    assign x_we = we;
    assign x_addr = adr[28:2];
    assign x_wdata = dat_o;
    assign x_sel = sel;
    reg [31:0] x_q;
    always @(posedge clk) begin
        x_done <= !rst && x_req && x_ack;
        if (x_ack) x_q <= x_rdata;
    end

    // ---- memory ----
    reg [31:0] mem [0:RAM_KB * 256 - 1];
    initial $readmemh(FIRMWARE, mem);
    reg [31:0] mem_q;
    reg        ram_ack;
    wire [13:0] ma = adr[15:2];
    wire ram_wr = req && cs_ram && we && !ram_ack;
    always @(posedge clk) begin
        if (ram_wr && sel[0]) mem[ma][7:0]   <= dat_o[7:0];
        if (ram_wr && sel[1]) mem[ma][15:8]  <= dat_o[15:8];
        if (ram_wr && sel[2]) mem[ma][23:16] <= dat_o[23:16];
        if (ram_wr && sel[3]) mem[ma][31:24] <= dat_o[31:24];
        mem_q <= mem[ma];
        ram_ack <= !rst && req && cs_ram && !ram_ack;
    end

    // ---- the card ----
    wire [31:0] sd_q;
    wire        sd_ack;
    spim_wb #(.DEFAULT_DIV(8'd39)) sd (      // 401 kHz until the firmware says otherwise
        .wb_clk_i(clk), .wb_rst_i(rst), .wb_adr_i({6'd0, adr[27:2]}), .wb_dat_i(dat_o), .wb_dat_o(sd_q),
        .wb_we_i(we), .wb_sel_i(sel), .wb_stb_i(stb), .wb_ack_o(sd_ack), .wb_cyc_i(cyc && cs_sd),
        .spi_cs_n(sd_ss), .spi_miso(sd_miso), .spi_mosi(sd_mosi), .spi_sck(sd_sck), .spi_int(1'b1)
    );

    // ---- the text ----
    reg other_ack;
    assign text_wr = req && cs_text && we && !other_ack;
    assign text_addr = adr[12:2];
    assign text_data = dat_o[8:0];

    // ---- the keyboard line ----
    localparam [15:0] CPB = (CPU_HZ * 100) / 78125;       // CPU clocks a byte: 10 bits at 7812.5 baud
    reg [7:0] kin [0:15];  reg [3:0] kin_h, kin_t;  reg [4:0] kin_n;   // from the ST
    reg [7:0] kout [0:15]; reg [3:0] kout_h, kout_t; reg [4:0] kout_n; // to the ST
    reg [15:0] kgap;

    // ---- registers ----
    localparam [31:0] MS_CLKS = CLK_HZ / 1000;
    reg [15:0] msdiv;
    reg [31:0] ms;
    reg        io_ack;
    reg [31:0] io_q;
    reg        hpend, creset;
    reg [1:0]  r_hop; reg r_hdrive; reg [31:0] r_hoff; reg [23:0] r_haddr; reg [7:0] r_hid0, r_hid1;
    wire io_req = req && cs_io && !io_ack;
    wire is_hdata = (adr[7:2] == 6'h06);
    wire kin_pop  = io_req && !we && adr[7:2] == 6'h0e && kin_n != 5'd0;
    wire kout_push = io_req && we && adr[7:2] == 6'h0f && kout_n != 5'd16;
    always @(posedge clk) begin
        io_ack <= 1'b0; hdone <= 1'b0;
        other_ack <= !rst && req && !(cs_ram || cs_io || cs_sd || cs_x || cs_d) && !other_ack;
        if (msdiv == MS_CLKS[15:0] - 16'd1) begin msdiv <= 16'd0; ms <= ms + 32'd1; end
        else msdiv <= msdiv + 16'd1;
        if (i_req && i_done) begin i_req <= 1'b0; i_wa <= i_wa + 24'd1; io_ack <= 1'b1; io_q <= {16'd0, i_q}; end
        if (hreq) begin hpend <= 1'b1; r_hop <= hop; r_hdrive <= hdrive; r_hoff <= hoff; r_haddr <= haddr; r_hid0 <= hid0; r_hid1 <= hid1; end
        if (chips_reset) creset <= 1'b1;
        // the line: a byte from the ST (kb_tx_v: one CLK, the one after its clock edge);
        // one to it each CPB clocks, held for one CPU clock from an edge
        if (kb_tx_v && kin_n != 5'd16) begin kin[kin_t] <= kb_tx_d; kin_t <= kin_t + 4'd1; end
        if (tick) begin
            kb_rx_v <= 1'b0;
            if (kgap != 16'd0) kgap <= kgap - 16'd1;
            else if (kout_n != 5'd0 && running) begin
                kb_rx_v <= 1'b1; kb_rx_d <= kout[kout_h]; kout_h <= kout_h + 4'd1; kgap <= CPB - 16'd1;
            end
        end
        kin_n <= kin_n + {4'd0, kb_tx_v && kin_n != 5'd16} - {4'd0, kin_pop};
        kout_n <= kout_n + {4'd0, kout_push} - {4'd0, tick && kgap == 16'd0 && kout_n != 5'd0 && running};
        if (kin_pop) kin_h <= kin_h + 4'd1;
        if (kout_push) begin kout[kout_t] <= dat_o[7:0]; kout_t <= kout_t + 4'd1; end
        if (rst) begin
            hold <= 1'b1; show_text <= 1'b1; led <= 1'b0; mono <= 1'b0; bank0 <= 2'd3; bank1 <= 2'd3; rom_e0 <= 1'b0;
            i_req <= 1'b0; i_we <= 1'b0; i_wa <= 24'd0; i_wd <= 16'd0; msdiv <= 16'd0; ms <= 32'd0; io_ack <= 1'b0;
            hpend <= 1'b0; creset <= 1'b0; drv0 <= 19'd0; drv1 <= 19'd0;
            kin_h <= 0; kin_t <= 0; kin_n <= 0; kout_h <= 0; kout_t <= 0; kout_n <= 0; kgap <= 0; kb_rx_v <= 1'b0; kb_rx_d <= 8'd0;
        end else if (io_req && !i_req) begin
            if (is_hdata) begin
                if (!i_done) begin i_req <= 1'b1; i_we <= we; i_wd <= dat_o[15:0]; end
            end else begin
                io_ack <= 1'b1;
                if (we) case (adr[7:2])
                    6'h02: begin hold <= dat_o[0]; show_text <= dat_o[1]; led <= dat_o[2]; end
                    6'h04: begin mono <= dat_o[0]; bank0 <= dat_o[2:1]; bank1 <= dat_o[4:3]; rom_e0 <= dat_o[5]; end
                    6'h05: i_wa <= dat_o[23:0];
                    6'h0a: begin hpend <= 1'b0; hdone <= 1'b1; end
                    6'h0c: drv0 <= dat_o[18:0];
                    6'h0d: drv1 <= dat_o[18:0];
                    default: ;
                endcase
                case (adr[7:2])
                6'h00: io_q <= 32'h4d36_3849;
                6'h01: io_q <= ms;
                6'h02: io_q <= {29'd0, led, show_text, hold};
                6'h03: io_q <= {7'd0, mem_ready, 20'd0, menu_key, creset, hpend, running};
                6'h04: io_q <= {26'd0, rom_e0, bank1, bank0, mono};
                6'h05: io_q <= {8'd0, i_wa};
                6'h07: io_q <= {hpend, r_hdrive, r_hop, 12'd0, r_hid1, r_hid0};
                6'h08: io_q <= r_hoff;
                6'h09: io_q <= {8'd0, r_haddr};
                6'h0b: io_q <= {28'd0, memconf};
                6'h0c: io_q <= {13'd0, drv0};
                6'h0d: io_q <= {13'd0, drv1};
                6'h0e: io_q <= {23'd0, kin_n != 5'd0, kin[kin_h]};
                6'h0f: io_q <= {27'd0, kout_n};
                default: io_q <= 32'd0;
                endcase
                if (!we && adr[7:2] == 6'h03) creset <= chips_reset;
            end
        end
    end

    always @* begin
        ack = ram_ack | sd_ack | io_ack | other_ack | x_done | d_done;
        dat_i = cs_ram ? mem_q : cs_sd ? sd_q : cs_io ? io_q : cs_x ? x_q : cs_d ? d_q : 32'd0;
    end
endmodule
`default_nettype wire
