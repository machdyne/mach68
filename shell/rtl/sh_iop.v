/*
 * mach65 shell -- the I/O processor: a small RISC-V (Zeitlos's
 * zeitlos32, the multi-cycle one) with its firmware in block RAM,
 * beside the machine and never seen by it. It reads the card, shows
 * the menu, fills main memory, says what cartridge is plugged in, and
 * switches the machine on and off. Everything on the pixel clock.
 *
 *   0000_0000  64 KB of memory, the firmware (shell/fw) in it from the start
 *   2000_0000  the text's cells, a word each, write only (sh_text.v)
 *   3000_0000  registers:
 *        00  r   "M65I"
 *        04  r   milliseconds since reset
 *        08  rw  bit 0 the machine is off (1 after reset), bit 1 the text
 *                is shown (1 after reset), bit 2 the LED
 *        0c  r   7:0 and 15:8 the two controllers, 16 the reset key,
 *                17 the menu key (each: the module's inputs, or what
 *                the firmware wrote to 28), 24 main memory is ready
 *        10  w   the cartridge: 2:0 kind, 3 mirroring, 4 patterns in RAM,
 *                5 memory at 6000h, 13:8 and 23:16 the ROMs' address masks
 *        14  w   main memory: where the next byte goes
 *        18  w   a byte to main memory (the access waits until it is
 *                written); the address counts up
 *        1c  w   the machine's own memory that is to be kept (the NES:
 *                the 8 KB at 6000h): the address of the next access
 *        20  rw  a byte of it, read or written (the access waits); the
 *                address counts up
 *        24  r   bit 0: the machine has written to that memory since
 *                this was last read
 *        28  rw  the controllers as the firmware found them on USB: the
 *                bits of 0c; they go to the machine with the inputs
 *   4000_0000  main memory the slow way, where it has one (DDR3:
 *              sh_ddr3mem.v): 32-bit words
 *   5000_0000  the card: SPI (Zeitlos's spim.v)
 *   6000_0000  main memory's own registers, where it has some (DDR3:
 *              Zeitlos's STATUS, TUNE, CTRL, and sh_ddr3mem.v's)
 *   7000_0000  the USB host controller, where there is one (sh_usb.v:
 *              Zeitlos's, its registers at the offsets its
 *              documentation gives)
 * Anything else answers at once and reads as nothing.
 *
 * Sources: Zeitlos (the core, the SPI master) and machboot (how its
 * SoC wires them: rtl/mb_soc.v, rtl/mb_ram.v), both ours.
 */
`default_nettype none
module sh_iop #(
    parameter FIRMWARE = "build/fw/iop.hex",
    parameter CLK_HZ = 25193651,
    parameter RAM_KB = 64           // the processor's memory (the stack starts at its top)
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
    // the machine
    output reg         off,
    output reg         show_text,
    output reg         led,
    output reg  [31:0] cart,
    input  wire [7:0]  pad1,
    input  wire [7:0]  pad2,
    input  wire        reset_key,
    input  wire        menu_key,
    // the controllers as the machine and the menu get them: those inputs, or what the firmware
    // found on USB (register 28h)
    output wire [7:0]  pad1_o,
    output wire [7:0]  pad2_o,
    output wire        reset_o,
    // main memory's write port (sh_sdram.v)
    input  wire        mem_ready,
    output reg         w_req,
    output reg  [24:0] w_addr,
    output reg  [7:0]  w_data,
    input  wire        w_done,
    // the machine's memory that is kept (rtl/nes/nes.v's `sav_` port)
    output reg         s_req,
    output reg         s_we,
    output reg  [12:0] s_addr,
    output reg  [7:0]  s_data,
    input  wire [7:0]  s_q,
    input  wire        s_ack,
    input  wire        s_dirty,
    // main memory the slow way (tie x_ack to x_req where there is none)
    output wire        x_req,
    output wire        x_reg,
    output wire        x_usb,       // not memory: the USB host controller's bus (answer at once where there is none)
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
        .ENABLE_MUL(1), .ENABLE_DIV(1), .FAST_MUL(0), .ENABLE_COUNTERS(0),
        .ENABLE_COMPRESSED(1),          // RV32IMC: the firmware is a quarter smaller (mach65's fork, docs/reuse.md)
        .ENABLE_FETCH_BUFFER(1),        // (nothing but the core writes its memory)
        .MASKED_IRQ(32'hffff_ffff)      // no interrupts: the firmware polls
    ) cpu (
        .wb_clk_i(clk), .wb_rst_i(rst),
        .wbm_adr_o(adr), .wbm_dat_o(dat_o), .wbm_dat_i(dat_i), .wbm_we_o(we), .wbm_sel_o(sel),
        .wbm_stb_o(stb), .wbm_ack_i(ack), .wbm_cyc_o(cyc),
        .mtu_base(32'h0000_0000), .mem_instr(), .irq(32'h0000_0000), .eoi(), .trap()
    );
    wire [3:0] page = adr[31:28];
    wire cs_ram = (page == 4'h0), cs_text = (page == 4'h2), cs_io = (page == 4'h3), cs_sd = (page == 4'h5);
    wire req = cyc && stb;
    wire cs_x = (page == 4'h4) || (page == 4'h6) || (page == 4'h7);
    reg  x_done;
    assign x_req = req && cs_x && !x_done;
    assign x_reg = (page == 4'h6);
    assign x_usb = (page == 4'h7);
    assign x_we = we;
    assign x_addr = adr[28:2];
    assign x_wdata = dat_o;
    assign x_sel = sel;
    reg [31:0] x_q;
    always @(posedge clk) begin
        x_done <= !rst && x_req && x_ack;
        if (x_ack) x_q <= x_rdata;
    end

    // ---- memory: words, written a byte at a time, one clock to answer ----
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
    spim_wb #(.DEFAULT_DIV(8'd31)) sd (      // 394 kHz until the firmware says otherwise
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
    wire io_req = req && cs_io && !io_ack;
    wire is_ldata = (adr[7:2] == 6'h06);
    wire is_sdata = (adr[7:2] == 6'h08);
    reg  dirty;
    reg  [17:0] fw_pads;           // from the firmware: 7:0 and 15:8 the controllers, 16 the reset button, 17 the menu key
    assign pad1_o = pad1 | fw_pads[7:0];
    assign pad2_o = pad2 | fw_pads[15:8];
    assign reset_o = reset_key | fw_pads[16];
    always @(posedge clk) begin
        io_ack <= 1'b0;
        other_ack <= !rst && req && !(cs_ram || cs_io || cs_sd || cs_x) && !other_ack;
        if (msdiv == MS_CLKS[15:0] - 16'd1) begin msdiv <= 16'd0; ms <= ms + 32'd1; end
        else msdiv <= msdiv + 16'd1;
        if (w_req && w_done) begin w_req <= 1'b0; w_addr <= w_addr + 25'd1; io_ack <= 1'b1; end
        if (s_req && s_ack) begin s_req <= 1'b0; s_addr <= s_addr + 13'd1; io_ack <= 1'b1; end
        if (s_dirty) dirty <= 1'b1;
        if (rst) begin
            off <= 1'b1; show_text <= 1'b1; led <= 1'b0; cart <= 32'd0;
            w_req <= 1'b0; w_addr <= 25'd0; w_data <= 8'd0; msdiv <= 16'd0; ms <= 32'd0; io_ack <= 1'b0;
            s_req <= 1'b0; s_we <= 1'b0; s_addr <= 13'd0; s_data <= 8'd0; dirty <= 1'b0; fw_pads <= 18'd0;
        end else if (io_req && !w_req && !s_req) begin
            if (we && is_ldata) begin
                if (!w_done) begin w_req <= 1'b1; w_data <= dat_o[7:0]; end
            end else if (is_sdata) begin
                if (!s_ack) begin s_req <= 1'b1; s_we <= we; s_data <= dat_o[7:0]; end
            end else begin
                io_ack <= 1'b1;
                if (we) case (adr[7:2])
                    6'h02: begin off <= dat_o[0]; show_text <= dat_o[1]; led <= dat_o[2]; end
                    6'h04: cart <= dat_o;
                    6'h05: w_addr <= dat_o[24:0];
                    6'h07: s_addr <= dat_o[12:0];
                    6'h0a: fw_pads <= dat_o[17:0];
                    default: ;
                endcase
                if (!we && adr[7:2] == 6'h09) dirty <= s_dirty;     // read: cleared
            end
        end
        case (adr[7:2])
        6'h00: io_q <= 32'h4d36_3549;
        6'h01: io_q <= ms;
        6'h02: io_q <= {29'd0, led, show_text, off};
        6'h03: io_q <= {7'd0, mem_ready, 6'd0, menu_key | fw_pads[17], reset_o, pad2_o, pad1_o};
        6'h0a: io_q <= {14'd0, fw_pads};
        6'h08: io_q <= {24'd0, s_q};
        6'h09: io_q <= {31'd0, dirty};
        default: io_q <= 32'd0;
        endcase
    end

    always @* begin
        ack = ram_ack | sd_ack | io_ack | other_ack | x_done;
        dat_i = cs_ram ? mem_q : cs_sd ? sd_q : cs_io ? io_q : cs_x ? x_q : 32'd0;
    end
endmodule
`default_nettype wire
