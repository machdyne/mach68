/*
 * mach68 -- the Amiga (A500) as a system on a board with SDRAM (the
 * Lakritz): the machine with its memory and display (rtl/amiga/amiga_sys.v),
 * DF0's track buffer (rtl/amiga/amiga_track.v), the I/O processor with the
 * card, the text and USB (shell/rtl/sh_iopam.v), DVI out. No ROM is built
 * in: the I/O processor's firmware (shell/fw/amiga_main.c) loads one from
 * the card (AROS's, or the user's own Kickstart), keeps DF0's track in the
 * buffer from the card's .ADF, and lets the machine go.
 *
 * The machine's master clock `pclk` (28.375 MHz, 400 ppm less on the
 * Lakritz) is the display's pixel clock too; `mclk` is twice it, for the
 * SDRAM, its rising edges on pclk's; `bclk` (five times pclk) only
 * serialises the DVI.
 */
`default_nettype none
module amiga_board #(
    parameter CLK_HZ = 28363636,
    parameter CPU_HZ = 7090909,
    parameter USB_HOST = 2,                   // 1 Zeitlos's controller (sh_usb.v), 2 two small HID hosts (sh_hid2.v), 0 none
    parameter [14:0] SD_WAIT = 15'd11400,     // the SDRAM's 200 us at power-on (shorter in simulation)
    parameter RCNT_BITS = 16,                 // the reset after the PLL's lock: 2^(bits-1) clocks
    parameter FAST = 1,                       // the Fast RAM board (0 on the 25F: no room)
    parameter FIRMWARE = "build/fw/amiga/iop.hex",
    parameter FONT = "build/font8x8.hex"
) (
    input  wire        pclk,
    input  wire        mclk,
    input  wire        bclk,
    input  wire        locked,
    input  wire        menu_key,
    input  wire        clk48,
    inout  wire [1:0]  usb_dp,
    inout  wire [1:0]  usb_dm,
    output wire [1:0]  tmds_r, tmds_g, tmds_b, tmds_c,
    output wire        led,
    // the sound: a first-order sigma-delta stream each side (the board's RC filter makes it a voltage)
    output reg         audio_l,
    output reg         audio_r,
    // the card, SPI
    output wire        sd_ss, sd_sck, sd_mosi,
    input  wire        sd_miso,
    // the SDRAM; its clock is mclk inverted
    output wire        sd_cke, sd_cs_n, sd_ras_n, sd_cas_n, sd_we_n,
    output wire [1:0]  sd_ba,
    output wire [12:0] sd_a,
    output wire [1:0]  sd_dm,
    output wire [15:0] sd_dq_o,
    output wire        sd_dq_oe,
    input  wire [15:0] sd_dq_i,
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
    wire        hold, io_led, text_wr, mem_ready, i_req, i_we, i_done, phase_err;
    wire [7:0]  mach;
    wire signed [15:0] snd_l, snd_r;
    // the sound out: each side's sample, offset to unsigned, into an accumulator whose carry is the pin
    reg  [16:0] sd_l, sd_r;
    always @(posedge pclk) begin
        sd_l <= {1'b0, sd_l[15:0]} + {1'b0, snd_l[15] ^ 1'b1, snd_l[14:0]};
        sd_r <= {1'b0, sd_r[15:0]} + {1'b0, snd_r[15] ^ 1'b1, snd_r[14:0]};
        audio_l <= sd_l[16]; audio_r <= sd_r[16];
    end
    wire        cd_req, cd_bwe, cd_done; wire [1:0] cd_kind; wire [95:0] cd_pkt; wire [15:0] cd_limit, cd_bd; wire [9:0] cd_ba; wire [19:0] cd_res;
    wire [10:0] text_addr;
    wire [8:0]  text_data;
    wire [23:0] i_wa;
    wire [15:0] i_wd, i_q;
    wire        x_req, x_we, x_ack;
    wire [26:0] x_addr;
    wire [31:0] x_wdata, x_rdata;
    wire [3:0]  x_sel;
    wire        dk_req, dk_we, dk_motor, tb_present, tb_wprot, tb_filling, tb_req, tb_we, kb_push, ms_v;
    wire [7:0]  dk_track, tb_track, kb_byte, ms_dx, ms_dy;
    wire [12:0] dk_rpos, dk_pos, tb_a;
    wire [15:0] dk_q, dk_wd, tb_wd, tb_q;
    wire [1:0]  ms_btn;
    sh_iopam #(.FIRMWARE(FIRMWARE), .CLK_HZ(CLK_HZ), .FAST(FAST)) iop (
        .clk(pclk), .rst(rst),
        .sd_ss(sd_ss), .sd_sck(sd_sck), .sd_mosi(sd_mosi), .sd_miso(sd_miso),
        .text_wr(text_wr), .text_addr(text_addr), .text_data(text_data),
        .hold(hold), .show_text(show_text), .led(io_led), .mach(mach),
        .cd_req(cd_req), .cd_kind(cd_kind), .cd_pkt(cd_pkt), .cd_limit(cd_limit),
        .cd_bwe(cd_bwe), .cd_ba(cd_ba), .cd_bd(cd_bd), .cd_done(cd_done), .cd_res(cd_res),
        .running(running), .menu_key(menu_key), .mem_ready(mem_ready),
        .i_req(i_req), .i_we(i_we), .i_wa(i_wa), .i_wd(i_wd), .i_q(i_q), .i_done(i_done),
        .dk_track(dk_track), .dk_motor(dk_motor), .dk_we(dk_we),
        .tb_track(tb_track), .tb_present(tb_present), .tb_wprot(tb_wprot), .tb_filling(tb_filling),
        .tb_req(tb_req), .tb_we(tb_we), .tb_a(tb_a), .tb_wd(tb_wd), .tb_q(tb_q),
        .kb_push(kb_push), .kb_byte(kb_byte), .ms_v(ms_v), .ms_dx(ms_dx), .ms_dy(ms_dy), .ms_btn(ms_btn),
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

    // ---- the Amiga ----
    wire        ov_on, ov_hl;
    wire [9:0]  ov_x;
    wire [8:0]  ov_y;
    amiga_sys #(.HZ(CPU_HZ), .WAIT(SD_WAIT), .FAST(FAST)) am (
        .clk(pclk), .mclk(mclk), .rst(rst), .hold(hold), .mem_ready(mem_ready), .phase_err(phase_err), .running(running),
        .chip_mask(mach[1:0] == 2'd0 ? 21'h07ffff : mach[1:0] == 2'd1 ? 21'h0fffff : 21'h1fffff),
        .slow_sz({mach[6], mach[2]}), .fast_en(mach[7]), .ext_en(mach[3]), .rom_mask(mach[4] ? 20'h7ffff : 20'h3ffff),
        .aud_l(snd_l), .aud_r(snd_r),
        .ide_en(mach[5]), .io_req(cd_req), .io_kind(cd_kind), .io_pkt(cd_pkt), .io_limit(cd_limit),
        .io_bwe(cd_bwe), .io_ba(cd_ba), .io_bd(cd_bd), .io_done(cd_done), .io_res(cd_res),
        .i_req(i_req), .i_we(i_we), .i_be(2'b11), .i_wa(i_wa), .i_wd(i_wd), .i_q(i_q), .i_done(i_done),
        .sd_cke(sd_cke), .sd_cs_n(sd_cs_n), .sd_ras_n(sd_ras_n), .sd_cas_n(sd_cas_n), .sd_we_n(sd_we_n),
        .sd_ba(sd_ba), .sd_a(sd_a), .sd_dm(sd_dm), .sd_dq_o(sd_dq_o), .sd_dq_oe(sd_dq_oe), .sd_dq_i(sd_dq_i),
        .dk_req(dk_req), .dk_track(dk_track), .dk_rpos(dk_rpos), .dk_q(dk_q), .dk_present(tb_present), .dk_wprot(tb_wprot),
        .dk_we(dk_we), .dk_pos(dk_pos), .dk_wd(dk_wd), .dk_motor(dk_motor),
        .kb_push(kb_push), .kb_byte(kb_byte), .ms_v(ms_v), .ms_dx(ms_dx), .ms_dy(ms_dy), .ms_btn(ms_btn),
        .px_en(), .px_x(), .px_y(), .px_c(),
        .dv_r(vr), .dv_g(vg), .dv_b(vb), .dv_de(vde), .dv_hs(vhs), .dv_vs(vvs),
        .ov_show(show_text), .ov_x(ov_x), .ov_y(ov_y), .ov_on(ov_on), .ov_hl(ov_hl),
        .frame(), .ln_start(), .ln_v(), .ln_fl(), .t(t), .cpu_boundary(cpu_boundary), .cpu_halted()
    );
    amiga_track track (
        .clk(pclk), .dk_req(dk_req), .dk_track(dk_track), .dk_rpos(dk_rpos), .dk_q(dk_q), .dk_we(dk_we), .dk_pos(dk_pos), .dk_wd(dk_wd),
        .tb_track(tb_track), .tb_filling(tb_filling), .tb_req(tb_req), .tb_we(tb_we), .tb_a(tb_a), .tb_wd(tb_wd), .tb_q(tb_q)
    );
    sh_text #(.FONT(FONT)) text (
        .clk(pclk), .wclk(pclk), .wr(text_wr), .wr_addr(text_addr), .wr_data(text_data),
        .x(ov_x), .y(ov_y), .on(ov_on), .hl(ov_hl)
    );
    m86_dvi dvi (
        .pclk(pclk), .bclk(bclk), .r(vr), .g(vg), .b(vb), .de(vde), .hsync(vhs), .vsync(vvs),
        .tmds_r(tmds_r), .tmds_g(tmds_g), .tmds_b(tmds_b), .tmds_c(tmds_c)
    );
    assign led = io_led | phase_err;
endmodule
`default_nettype wire
