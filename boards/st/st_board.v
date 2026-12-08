/*
 * mach68 -- the Atari ST as a system on a board with SDRAM (the Lakritz):
 * the ST with its memory and display (rtl/st/st_sys.v), the I/O processor
 * with the card, the text and USB (shell/rtl/sh_iop68.v), DVI out. No ROM is
 * built in: the I/O processor's firmware (shell/fw/st_main.c) loads one from
 * the card, says which disk images are in the drives, and lets the machine
 * go.
 *
 * Everything runs on the ST's master clock (`pclk`, 32.0856 MHz) but the
 * display's side: its pixel clock `vclk` is 7/8 of it, locked (the line
 * buffer and the text cross over: docs/display.md), and `bclk` (five times
 * vclk) only serialises.
 *
 * MEM_DDR3 = 1 (the Mozart ML2): the memory is DDR3 instead (rtl/st/st_sysd.v),
 * whose side runs on `dclk` (twice the pixel clock; boards/st/st_clk_ml2.v
 * makes them), and the I/O processor trains it and loads the ROM the slow
 * way while the machine is held.
 */
`default_nettype none
module st_board #(
    parameter CLK_HZ = 32084988,
    parameter CPU_HZ = 8021247,
    parameter MEM_DDR3 = 0,
    parameter DDR3_INIT_DIV = 1,              // the controller's power-on waits divided (simulation)
    parameter USB_HOST = 1,                   // 1 Zeitlos's controller (sh_usb.v), 2 two small HID hosts (sh_hid2.v), 0 none
    parameter [13:0] SD_WAIT = 14'd6500,      // the SDRAM's 200 us at power-on (shorter in simulation)
    parameter RCNT_BITS = 16,                 // the reset after the PLL's lock: 2^(bits-1) clocks
    parameter FIRMWARE = "build/fw/st/iop.hex",
    parameter FONT = "build/font8x8.hex"
) (
    input  wire        pclk,
    input  wire        vclk,                  // the display's pixel clock: 7/8 of pclk, locked (docs/display.md)
    input  wire        bclk,                  // five times vclk, from the same PLL: the DVI's bits
    input  wire        locked,
    input  wire        menu_key,
    input  wire        clk48,
    inout  wire [1:0]  usb_dp,
    inout  wire [1:0]  usb_dm,
    output wire [1:0]  tmds_r, tmds_g, tmds_b, tmds_c,
    output wire        led,
    // the card, SPI
    output wire        sd_ss, sd_sck, sd_mosi,
    input  wire        sd_miso,
    // the SDRAM; its clock is this clock inverted
    output wire        sd_cke, sd_cs_n, sd_ras_n, sd_cas_n, sd_we_n,
    output wire [1:0]  sd_ba,
    output wire [12:0] sd_a,
    output wire [1:0]  sd_dm,
    output wire [15:0] sd_dq_o,
    output wire        sd_dq_oe,
    input  wire [15:0] sd_dq_i,
    // DDR3 (MEM_DDR3), and its clocks
    input  wire        dclk, eclk, ddrdel, d_pause, phy_rst, phy_ready, d_locked,
    output wire [15:0] ddr3_a,
    output wire [2:0]  ddr3_ba,
    output wire        ddr3_ras_n, ddr3_cas_n, ddr3_we_n, ddr3_cs_n, ddr3_cke, ddr3_odt, ddr3_reset_n,
    output wire [1:0]  ddr3_dm,
    inout  wire [15:0] ddr3_dq,
    inout  wire [1:0]  ddr3_dqs_p,
    output wire        ddr3_clk_p,
    output wire        mem_late,
    // for the simulation
    output wire [7:0]  vr, vg, vb,
    output wire        vde, vhs, vvs,
    output wire        running,
    output wire        show_text,
    output wire [63:0] t,
    output wire        cpu_boundary
);
    reg [RCNT_BITS-1:0] rcnt = 0;
    reg rst = 1'b1;
    always @(posedge pclk) begin
        if (!locked) begin rcnt <= 0; rst <= 1'b1; end
        else if (!rcnt[RCNT_BITS-1]) rcnt <= rcnt + 1'b1;
        else rst <= 1'b0;
    end

    // ---- the I/O processor ----
    wire        hold, io_led, text_wr, mono, rom_e0, mem_ready, i_req, i_we, i_done, hdone, kb_rx_v;
    wire [1:0]  bank0, bank1;
    wire [10:0] text_addr;
    wire [8:0]  text_data;
    wire [23:0] i_wa;
    wire [15:0] i_wd, i_q;
    wire [18:0] drv0, drv1;
    wire [7:0]  kb_rx_d;
    wire        x_req, x_we, x_ack;
    wire        dm_req, dm_reg, dm_we, dm_ack; wire [26:0] dm_addr; wire [31:0] dm_wdata, dm_rdata; wire [3:0] dm_sel;
    wire [26:0] x_addr;
    wire [31:0] x_wdata, x_rdata;
    wire [3:0]  x_sel;
    // the ST's side
    wire        hreq, hdrive, kb_tx_v, chips_reset, tick, frame, phase_err;
    wire [1:0]  hop;
    wire [31:0] hoff;
    wire [23:0] haddr;
    wire [7:0]  hid0, hid1, kb_tx_d;
    wire [3:0]  memconf;
    sh_iop68 #(.FIRMWARE(FIRMWARE), .CLK_HZ(CLK_HZ), .CPU_HZ(CPU_HZ)) iop (
        .clk(pclk), .rst(rst),
        .sd_ss(sd_ss), .sd_sck(sd_sck), .sd_mosi(sd_mosi), .sd_miso(sd_miso),
        .text_wr(text_wr), .text_addr(text_addr), .text_data(text_data),
        .hold(hold), .show_text(show_text), .led(io_led), .mono(mono), .bank0(bank0), .bank1(bank1), .rom_e0(rom_e0),
        .running(running), .menu_key(menu_key), .mem_ready(mem_ready),
        .i_req(i_req), .i_we(i_we), .i_wa(i_wa), .i_wd(i_wd), .i_q(i_q), .i_done(i_done),
        .hreq(hreq), .hop(hop), .hdrive(hdrive), .hoff(hoff), .haddr(haddr), .hid0(hid0), .hid1(hid1), .hdone(hdone),
        .memconf(memconf), .drv0(drv0), .drv1(drv1),
        .tick(tick), .chips_reset(chips_reset), .kb_tx_v(kb_tx_v), .kb_tx_d(kb_tx_d), .kb_rx_v(kb_rx_v), .kb_rx_d(kb_rx_d),
        .d_req(dm_req), .d_reg(dm_reg), .d_we(dm_we), .d_addr(dm_addr), .d_wdata(dm_wdata), .d_sel(dm_sel), .d_ack(dm_ack), .d_rdata(dm_rdata),
        .x_req(x_req), .x_we(x_we), .x_addr(x_addr), .x_wdata(x_wdata), .x_sel(x_sel), .x_ack(x_ack), .x_rdata(x_rdata)
    );
    generate if (USB_HOST == 1) begin : usb
        sh_usb host (
            .pclk(pclk), .prst(rst), .s_req(x_req), .s_we(x_we), .s_addr(x_addr[10:0]), .s_wdata(x_wdata), .s_sel(x_sel),
            .s_ack(x_ack), .s_rdata(x_rdata), .clk48(clk48), .usb_dp(usb_dp), .usb_dm(usb_dm));
    end else if (USB_HOST == 2) begin : hid
        sh_hid2 host (
            .pclk(pclk), .prst(rst), .s_req(x_req), .s_addr(x_addr[10:0]),
            .s_ack(x_ack), .s_rdata(x_rdata), .clk48(clk48), .usb_dp(usb_dp), .usb_dm(usb_dm));
    end else begin : nousb
        assign x_ack = x_req; assign x_rdata = 32'd0;
    end endgenerate

    // ---- the ST ----
    wire        ov_on, ov_hl;
    wire [9:0]  ov_x;
    wire [8:0]  ov_y;
    // the DDR3 side's reset: held while its clocks are not ready
    reg [7:0] d_rc = 8'd0;
    wire rst_d = !d_rc[7];
    always @(posedge dclk) if (!d_locked || !phy_ready) d_rc <= 8'd0; else if (!d_rc[7]) d_rc <= d_rc + 8'd1;
    generate if (MEM_DDR3) begin : ddr
    st_sysd #(.HZ(CPU_HZ), .INIT_DIV(DDR3_INIT_DIV), .HOST_WAIT(1)) st (
            .clk(pclk), .vclk(vclk), .rst(rst), .hold(hold), .mem_ready(mem_ready), .phase_err(phase_err), .running(running),
            .mono(mono), .bank0(bank0), .bank1(bank1), .rom_e0(rom_e0),
            .i_req(i_req), .i_we(i_we), .i_be(2'b11), .i_wa(i_wa), .i_wd(i_wd), .i_q(i_q), .i_done(i_done),
            .mem_late(mem_late),
            .s_req(dm_req), .s_reg(dm_reg), .s_we(dm_we), .s_addr(dm_addr), .s_wdata(dm_wdata), .s_sel(dm_sel), .s_ack(dm_ack), .s_rdata(dm_rdata),
            .dclk(dclk), .drst(rst_d), .eclk(eclk), .ddrdel(ddrdel), .pause(d_pause), .phy_rst(phy_rst), .phy_ready(phy_ready), .pll_locked(d_locked),
            .ddr3_a(ddr3_a), .ddr3_ba(ddr3_ba), .ddr3_ras_n(ddr3_ras_n), .ddr3_cas_n(ddr3_cas_n), .ddr3_we_n(ddr3_we_n),
            .ddr3_cs_n(ddr3_cs_n), .ddr3_cke(ddr3_cke), .ddr3_odt(ddr3_odt), .ddr3_reset_n(ddr3_reset_n),
            .ddr3_dm(ddr3_dm), .ddr3_dq(ddr3_dq), .ddr3_dqs_p(ddr3_dqs_p), .ddr3_clk_p(ddr3_clk_p),
            .kb_rx_v(kb_rx_v), .kb_rx_d(kb_rx_d), .kb_tx_v(kb_tx_v), .kb_tx_d(kb_tx_d),
            .d_present({drv1[16], drv0[16]}), .d_disk({drv1[17], drv0[17]}), .d_wprot({drv1[18], drv0[18]}),
            .d_spt0(drv0[13:10]), .d_spt1(drv1[13:10]), .d_sides0(drv0[9:8]), .d_sides1(drv1[9:8]),
            .d_tracks0(drv0[7:0]), .d_tracks1(drv1[7:0]),
            .hreq(hreq), .hop(hop), .hdrive(hdrive), .hoff(hoff), .haddr(haddr), .hid0(hid0), .hid1(hid1),
            .hdone(hdone), .memconf(memconf),
            .vo_en(), .vo_x(), .vo_y(), .vo_n(), .vo_wide(), .vo_dbl(), .vo_c(),
            .dv_r(vr), .dv_g(vg), .dv_b(vb), .dv_de(vde), .dv_hs(vhs), .dv_vs(vvs),
            .ov_show(show_text), .ov_x(ov_x), .ov_y(ov_y), .ov_on(ov_on), .ov_hl(ov_hl),
            .frame(frame), .chips_reset(chips_reset), .t(t), .t_evend(), .tick(tick), .cpu_boundary(cpu_boundary)
        );
        assign sd_cke = 1'b0; assign sd_cs_n = 1'b1; assign sd_ras_n = 1'b1; assign sd_cas_n = 1'b1; assign sd_we_n = 1'b1;
        assign sd_ba = 2'd0; assign sd_a = 13'd0; assign sd_dm = 2'd0; assign sd_dq_o = 16'd0; assign sd_dq_oe = 1'b0;
    end else begin : sdram
    st_sys #(.HZ(CPU_HZ), .WAIT(SD_WAIT), .HOST_WAIT(1)) st (
            .clk(pclk), .vclk(vclk), .rst(rst), .hold(hold), .mem_ready(mem_ready), .phase_err(phase_err), .running(running),
            .mono(mono), .bank0(bank0), .bank1(bank1), .rom_e0(rom_e0),
            .i_req(i_req), .i_we(i_we), .i_be(2'b11), .i_wa(i_wa), .i_wd(i_wd), .i_q(i_q), .i_done(i_done),
            .sd_cke(sd_cke), .sd_cs_n(sd_cs_n), .sd_ras_n(sd_ras_n), .sd_cas_n(sd_cas_n), .sd_we_n(sd_we_n),
            .sd_ba(sd_ba), .sd_a(sd_a), .sd_dm(sd_dm), .sd_dq_o(sd_dq_o), .sd_dq_oe(sd_dq_oe), .sd_dq_i(sd_dq_i),
            .kb_rx_v(kb_rx_v), .kb_rx_d(kb_rx_d), .kb_tx_v(kb_tx_v), .kb_tx_d(kb_tx_d),
            .d_present({drv1[16], drv0[16]}), .d_disk({drv1[17], drv0[17]}), .d_wprot({drv1[18], drv0[18]}),
            .d_spt0(drv0[13:10]), .d_spt1(drv1[13:10]), .d_sides0(drv0[9:8]), .d_sides1(drv1[9:8]),
            .d_tracks0(drv0[7:0]), .d_tracks1(drv1[7:0]),
            .hreq(hreq), .hop(hop), .hdrive(hdrive), .hoff(hoff), .haddr(haddr), .hid0(hid0), .hid1(hid1),
            .hdone(hdone), .memconf(memconf),
            .vo_en(), .vo_x(), .vo_y(), .vo_n(), .vo_wide(), .vo_dbl(), .vo_c(),
            .dv_r(vr), .dv_g(vg), .dv_b(vb), .dv_de(vde), .dv_hs(vhs), .dv_vs(vvs),
            .ov_show(show_text), .ov_x(ov_x), .ov_y(ov_y), .ov_on(ov_on), .ov_hl(ov_hl),
            .frame(frame), .chips_reset(chips_reset), .t(t), .t_evend(), .tick(tick), .cpu_boundary(cpu_boundary)
        );
        assign dm_ack = dm_req; assign dm_rdata = 32'd0; assign mem_late = 1'b0;
        assign ddr3_a = 16'd0; assign ddr3_ba = 3'd0; assign ddr3_ras_n = 1'b1; assign ddr3_cas_n = 1'b1; assign ddr3_we_n = 1'b1;
        assign ddr3_cs_n = 1'b1; assign ddr3_cke = 1'b0; assign ddr3_odt = 1'b0; assign ddr3_reset_n = 1'b0; assign ddr3_dm = 2'd0;
        assign ddr3_clk_p = 1'b0;
    end endgenerate
    sh_text #(.FONT(FONT)) text (
        .clk(vclk), .wclk(pclk), .wr(text_wr), .wr_addr(text_addr), .wr_data(text_data),
        .x(ov_x), .y(ov_y), .on(ov_on), .hl(ov_hl)
    );
    m86_dvi dvi (
        .pclk(vclk), .bclk(bclk), .r(vr), .g(vg), .b(vb), .de(vde), .hsync(vhs), .vsync(vvs),
        .tmds_r(tmds_r), .tmds_g(tmds_g), .tmds_b(tmds_b), .tmds_c(tmds_c)
    );
    assign led = io_led | phase_err;
endmodule
`default_nettype wire
