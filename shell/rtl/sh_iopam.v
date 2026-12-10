/*
 * mach68 shell -- the I/O processor for the Amiga: mach65's (shell/rtl/sh_iop.v:
 * Zeitlos's zeitlos32 with its firmware in block RAM, the card, the text,
 * the outside bus for USB) with the Amiga's registers, as sh_iop68.v has the
 * ST's. It reads the card, loads the ROMs into the SDRAM through
 * rtl/amiga/amiga_sys.v's host port, keeps DF0's track in the track buffer
 * (rtl/amiga/amiga_track.v: the MFM words the drive's head passes over),
 * brings keys and the mouse to the machine, and switches it on and off.
 *
 *   0000_0000  RAM_KB of memory, the firmware (shell/fw, amiga_main.c) in it from the start
 *   2000_0000  the text's cells, a word each, write only (sh_text.v)
 *   3000_0000  registers:
 *        00  r   "AM68"
 *        04  r   milliseconds since reset
 *        08  rw  bit 0 the machine is held (1 after reset), 1 the text is
 *                shown, 2 the LED
 *        0c  r   bit 0 the machine runs, 1 DF0's track is not the buffer's
 *                (or the buffer was written since it was filled), 2 the CD
 *                drive asks (34), 3 the menu key, 24 the SDRAM is ready
 *        10  rw  the machine: 1:0 chip RAM (0 512 KB, 1 1 MB, 2 2 MB),
 *                2 slow RAM (512 KB at C00000), 3 an extended ROM at
 *                E00000, 4 a 512 KB ROM (else 256 KB), 5 Gayle's IDE port
 *                with the CD-ROM drive (rtl/amiga/amiga_ide.v), 6 more
 *                slow RAM (with 2: 6:2 = 1 1 MB, 1 1 1.5 MB, to D7FFFF),
 *                7 a 4 MB Fast RAM board (AutoConfig at E80000; reads
 *                back 0 on a build without one)
 *        14  rw  the host port: the SDRAM's word address (24 bits); it
 *                counts up after each access of 18
 *        18  rw  a 16-bit word of the SDRAM, written or read (the access
 *                waits for its turn: one a colour clock; bank 3 only while
 *                the machine runs)
 *        1c  r   DF0 as the machine has it: 7:0 its track (cylinder * 2 +
 *                side), 8 the motor; 31 the buffer was written since 20 was
 *                last written
 *        20  rw  the track buffer: 7:0 the track it holds, 8 the disk is in,
 *                9 write-protected, 10 the buffer is being filled (the head
 *                reads nothing meanwhile); writing clears bit 31 of 1c
 *        24  rw  the track buffer's word address for 28 (13 bits); it counts
 *                up after each access of 28
 *        28  rw  a word of the track buffer
 *        2c  w   a byte for the machine's keyboard line, as the keyboard
 *                sends it (rotated, inverted)
 *        30  w   the mouse: 7:0 dx, 15:8 dy, 17:16 the buttons (1 left, 2 right)
 *        34  r   the CD drive's question: 31 it asks, 25:24 what (0 a packet's
 *                command, 1 the next block, 2 IDENTIFY PACKET DEVICE), 15:0
 *                the byte count limit
 *        38  r   the packet's bytes 0-3 (byte 0 in 31:24); 3c 4-7; 40 8-11
 *        44  w   the drive's buffer: the word address (10 bits) for 48
 *        48  w   a word of the drive's buffer (the address counts up)
 *        4c  w   the answer: 19 the block's read failed, 18 more blocks
 *                follow, 17 sectors, 15:12 the sense key (the packet's, or
 *                the failed read's), 11:0 the block's bytes
 *   7000_0000  the USB host controller, where there is one (sh_usb.v, sh_hid2.v)
 *   5000_0000  the card: SPI (Zeitlos's spim.v)
 * Anything else answers at once and reads as nothing.
 *
 * Sources: Zeitlos (the core, the SPI master) and machboot (how its SoC
 * wires them), both ours; mach65's sh_iop.v; sh_iop68.v.
 */
`default_nettype none
module sh_iopam #(
    parameter FIRMWARE = "build/fw/amiga/iop.hex",
    parameter CLK_HZ = 28363636,
    parameter RAM_KB = 64,
    parameter FAST = 1                  // the machine has a Fast RAM board (else bit 7 of 10 stays 0)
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
    // the machine (rtl/amiga/amiga_sys.v)
    output reg         hold,
    output reg         show_text,
    output reg         led,
    output reg  [7:0]  mach,
    // the CD drive (rtl/amiga/amiga_ide.v)
    input  wire        cd_req,
    input  wire [1:0]  cd_kind,
    input  wire [95:0] cd_pkt,
    input  wire [15:0] cd_limit,
    output reg         cd_bwe,
    output reg  [9:0]  cd_ba,
    output reg  [15:0] cd_bd,
    output reg         cd_done,
    output reg  [19:0] cd_res,
    input  wire        running,
    input  wire        menu_key,
    input  wire        mem_ready,
    output reg         i_req,
    output reg         i_we,
    output reg  [23:0] i_wa,
    output reg  [15:0] i_wd,
    input  wire [15:0] i_q,
    input  wire        i_done,
    // DF0 and its track buffer
    input  wire [7:0]  dk_track,
    input  wire        dk_motor,
    input  wire        dk_we,
    output reg  [7:0]  tb_track,
    output reg         tb_present,
    output reg         tb_wprot,
    output reg         tb_filling,
    output reg         tb_req,
    output reg         tb_we,
    output reg  [12:0] tb_a,
    output reg  [15:0] tb_wd,
    input  wire [15:0] tb_q,           // the CLK after tb_req
    // the keyboard and the mouse
    output reg         kb_push,
    output reg  [7:0]  kb_byte,
    output reg         ms_v,
    output reg  [7:0]  ms_dx, ms_dy,
    output reg  [1:0]  ms_btn,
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

    // ---- registers ----
    localparam [31:0] MS_CLKS = CLK_HZ / 1000;
    reg [15:0] msdiv;
    reg [31:0] ms;
    reg        io_ack;
    reg [31:0] io_q;
    reg        tb_dirty;
    reg [1:0]  tb_wait;                 // a track buffer read: its word the CLK after
    wire io_req = req && cs_io && !io_ack;
    wire is_hdata = (adr[7:2] == 6'h06);
    wire is_tdata = (adr[7:2] == 6'h0a);
    always @(posedge clk) begin
        io_ack <= 1'b0; tb_req <= 1'b0; tb_we <= 1'b0; kb_push <= 1'b0; ms_v <= 1'b0; cd_done <= 1'b0;
        if (cd_bwe) cd_ba <= cd_ba + 10'd1;
        cd_bwe <= 1'b0;
        other_ack <= !rst && req && !(cs_ram || cs_io || cs_sd || cs_x) && !other_ack;
        if (msdiv == MS_CLKS[15:0] - 16'd1) begin msdiv <= 16'd0; ms <= ms + 32'd1; end
        else msdiv <= msdiv + 16'd1;
        if (i_req && i_done) begin i_req <= 1'b0; i_wa <= i_wa + 24'd1; io_ack <= 1'b1; io_q <= {16'd0, i_q}; end
        if (dk_we) tb_dirty <= 1'b1;
        if (tb_wait != 2'd0) begin
            tb_wait <= tb_wait - 2'd1;
            if (tb_wait == 2'd1) begin io_ack <= 1'b1; io_q <= {16'd0, tb_q}; tb_a <= tb_a + 13'd1; end
        end
        if (rst) begin
            hold <= 1'b1; show_text <= 1'b1; led <= 1'b0; mach <= 8'b00000100; cd_ba <= 10'd0; cd_bd <= 16'd0; cd_res <= 20'd0;
            i_req <= 1'b0; i_we <= 1'b0; i_wa <= 24'd0; i_wd <= 16'd0; msdiv <= 16'd0; ms <= 32'd0; io_ack <= 1'b0;
            tb_track <= 8'd0; tb_present <= 1'b0; tb_wprot <= 1'b0; tb_filling <= 1'b1; tb_dirty <= 1'b0; tb_a <= 13'd0; tb_wait <= 2'd0;
            kb_byte <= 8'd0; ms_dx <= 8'd0; ms_dy <= 8'd0; ms_btn <= 2'd0;
        end else if (io_req && !i_req && tb_wait == 2'd0) begin
            if (is_hdata) begin
                if (!i_done) begin i_req <= 1'b1; i_we <= we; i_wd <= dat_o[15:0]; end
            end else if (is_tdata) begin
                tb_req <= 1'b1; tb_we <= we; tb_wd <= dat_o[15:0];
                if (we) begin io_ack <= 1'b1; tb_a <= tb_a + 13'd1; end else tb_wait <= 2'd2;
            end else begin
                io_ack <= 1'b1;
                if (we) case (adr[7:2])
                    6'h02: begin hold <= dat_o[0]; show_text <= dat_o[1]; led <= dat_o[2]; end
                    6'h04: mach <= dat_o[7:0] & {FAST != 0, 7'h7f};
                    6'h11: cd_ba <= dat_o[9:0];
                    6'h12: begin cd_bwe <= 1'b1; cd_bd <= dat_o[15:0]; end
                    6'h13: begin cd_done <= 1'b1; cd_res <= dat_o[19:0]; end
                    6'h05: i_wa <= dat_o[23:0];
                    6'h08: begin tb_track <= dat_o[7:0]; tb_present <= dat_o[8]; tb_wprot <= dat_o[9]; tb_filling <= dat_o[10]; tb_dirty <= 1'b0; end
                    6'h09: tb_a <= dat_o[12:0];
                    6'h0b: begin kb_push <= 1'b1; kb_byte <= dat_o[7:0]; end
                    6'h0c: begin ms_v <= 1'b1; ms_dx <= dat_o[7:0]; ms_dy <= dat_o[15:8]; ms_btn <= dat_o[17:16]; end
                    default: ;
                endcase
                case (adr[7:2])
                6'h00: io_q <= 32'h414d_3638;
                6'h01: io_q <= ms;
                6'h02: io_q <= {29'd0, led, show_text, hold};
                6'h03: io_q <= {7'd0, mem_ready, 20'd0, menu_key, cd_req, dk_track != tb_track || tb_dirty, running};
                6'h04: io_q <= {24'd0, mach};
                6'h0d: io_q <= {cd_req, 5'd0, cd_kind, 8'd0, cd_limit};
                6'h0e: io_q <= cd_pkt[95:64];
                6'h0f: io_q <= cd_pkt[63:32];
                6'h10: io_q <= cd_pkt[31:0];
                6'h05: io_q <= {8'd0, i_wa};
                6'h07: io_q <= {tb_dirty, 22'd0, dk_motor, dk_track};
                6'h08: io_q <= {21'd0, tb_filling, tb_wprot, tb_present, tb_track};
                6'h09: io_q <= {19'd0, tb_a};
                default: io_q <= 32'd0;
                endcase
            end
        end
    end

    always @* begin
        ack = ram_ack | sd_ack | io_ack | other_ack | x_done;
        dat_i = cs_ram ? mem_q : cs_sd ? sd_q : cs_io ? io_q : cs_x ? x_q : 32'd0;
    end
endmodule
`default_nettype wire
