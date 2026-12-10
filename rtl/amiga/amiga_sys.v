// mach68 -- the Amiga with its memory: rtl/amiga/amiga.v and rtl/amiga/amiga_mem.v,
// and the host's port into the SDRAM (to load the ROM; the disk's tracks).
//
// The display (rtl/amiga/amiga_disp.v) runs on the machine's clock, which is
// its pixel clock.
//
// The machine is held in reset while the SDRAM starts and while `hold` is
// high (the host loads the ROM then), and let go at a CLK chosen so that its
// colour clocks are the controller's: its 68000 comes out of reset in a fixed
// number of clocks, and so its first bus event, its clock t and its CCKs fall
// in a fixed place. phase_err says they did not (sim/amiga_vl.cpp checks it).

`default_nettype none

module amiga_sys #(parameter HZ = 7093790, parameter [3:0] K0 = 4'd8, parameter [14:0] WAIT = 15'd11400, parameter FAST = 1) (
    input  wire        clk,             // the machine's (28.375 MHz)
    input  wire        mclk,            // twice clk, its rising edges on clk's
    input  wire        rst,
    input  wire        hold,
    output wire        mem_ready,
    output reg         phase_err,
    output reg         running,
    input  wire [20:0] chip_mask,
    input  wire [1:0]  slow_sz,
    input  wire        fast_en,
    input  wire        ext_en,
    input  wire [19:0] rom_mask,
    input  wire        ide_en,
    output wire signed [15:0] aud_l,
    output wire signed [15:0] aud_r,
    output wire        io_req,
    output wire [1:0]  io_kind,
    output wire [95:0] io_pkt,
    output wire [15:0] io_limit,
    input  wire        io_bwe,
    input  wire [9:0]  io_ba,
    input  wire [15:0] io_bd,
    input  wire        io_done,
    input  wire [19:0] io_res,
    // the host's port (bank 3 only while the machine runs)
    input  wire        i_req,
    input  wire        i_we,
    input  wire [1:0]  i_be,
    input  wire [23:0] i_wa,
    input  wire [15:0] i_wd,
    output wire [15:0] i_q,
    output wire        i_done,
    // the SDRAM
    output wire        sd_cke, sd_cs_n, sd_ras_n, sd_cas_n, sd_we_n,
    output wire [1:0]  sd_ba,
    output wire [12:0] sd_a,
    output wire [1:0]  sd_dm,
    output wire [15:0] sd_dq_o,
    output wire        sd_dq_oe,
    input  wire [15:0] sd_dq_i,
    // the machine's own
    output wire        dk_req,
    output wire [7:0]  dk_track,
    output wire [12:0] dk_rpos,
    input  wire [15:0] dk_q,
    input  wire        dk_present,
    input  wire        dk_wprot,
    output wire        dk_we,
    output wire [12:0] dk_pos,
    output wire [15:0] dk_wd,
    output wire        dk_motor,
    input  wire        kb_push,
    input  wire [7:0]  kb_byte,
    input  wire        ms_v,
    input  wire [7:0]  ms_dx, ms_dy,
    input  wire [1:0]  ms_btn,
    output wire        px_en,
    output wire [9:0]  px_x,
    output wire [8:0]  px_y,
    output wire [12:0] px_c,
    // the picture for the DVI encoder, at clk; the shell's text over it
    output wire [7:0]  dv_r, dv_g, dv_b,
    output wire        dv_de, dv_hs, dv_vs,
    input  wire        ov_show, ov_on, ov_hl,
    output wire [9:0]  ov_x,
    output wire [8:0]  ov_y,
    output wire        frame,
    output wire        ln_start,
    output wire [8:0]  ln_v, ln_fl,
    output wire [63:0] t,
    output wire        cpu_boundary,
    output wire        cpu_halted
);

wire [3:0] jpos;
initial begin running = 1'b0; phase_err = 1'b0; end
// let go when the controller's j is K0 (at this CLK's edge: j goes from K0 to K0 + 1)
always @(posedge clk)
    if (rst || !mem_ready || hold) running <= 1'b0;
    else if (jpos == K0) running <= 1'b1;

wire pb_req, pb_x, pb_we, pa_req, pa_we, cqv, commit; wire [1:0] pb_be, pa_be; wire [23:0] pb_a, pa_a; wire [15:0] pb_wd, pb_q, cq, pa_wd;
// the machine's commits must come at j = 0
always @(posedge clk)
    if (rst) phase_err <= 1'b0;
    else if (commit && jpos != 4'd0) phase_err <= 1'b1;
reg ctog = 1'b0;
always @(posedge clk) ctog <= ~ctog;

amiga_mem #(.WAIT(WAIT)) mem (
    .mclk(mclk), .rst(rst), .ready(mem_ready), .jpos(jpos), .ctog(ctog),
    .pb_req(pb_req), .pb_x(pb_x), .pb_we(pb_we), .pb_be(pb_be), .pb_a(pb_a), .pb_wd(pb_wd), .pb_q(pb_q),
    .pa_req(pa_req), .pa_a(pa_a), .pa_we(pa_we), .pa_be(pa_be), .pa_wd(pa_wd), .cq(cq), .cqv(cqv),
    .i_req(i_req), .i_we(i_we), .i_be(i_be), .i_wa(i_wa), .i_wd(i_wd), .i_q(i_q), .i_done(i_done),
    .sd_cke(sd_cke), .sd_cs_n(sd_cs_n), .sd_ras_n(sd_ras_n), .sd_cas_n(sd_cas_n), .sd_we_n(sd_we_n),
    .sd_ba(sd_ba), .sd_a(sd_a), .sd_dm(sd_dm), .sd_dq_o(sd_dq_o), .sd_dq_oe(sd_dq_oe), .sd_dq_i(sd_dq_i)
);

amiga #(.HZ(HZ), .FAST(FAST)) top (
    .clk(clk), .rst(!running), .chip_mask(chip_mask), .slow_sz(slow_sz), .fast_en(fast_en), .ext_en(ext_en), .rom_mask(rom_mask),
    .aud_l(aud_l), .aud_r(aud_r),
    .ide_en(ide_en), .io_req(io_req), .io_kind(io_kind), .io_pkt(io_pkt), .io_limit(io_limit),
    .io_bwe(io_bwe), .io_ba(io_ba), .io_bd(io_bd), .io_done(io_done), .io_res(io_res),
    .pb_req(pb_req), .pb_x(pb_x), .pb_we(pb_we), .pb_be(pb_be), .pb_a(pb_a), .pb_wd(pb_wd), .pb_q(pb_q),
    .pa_req(pa_req), .pa_a(pa_a), .pa_we(pa_we), .pa_be(pa_be), .pa_wd(pa_wd), .cq(cq), .cqv(cqv),
    .dk_req(dk_req), .dk_track(dk_track), .dk_rpos(dk_rpos), .dk_q(dk_q), .dk_present(dk_present), .dk_wprot(dk_wprot),
    .dk_we(dk_we), .dk_pos(dk_pos), .dk_wd(dk_wd), .dk_motor(dk_motor),
    .kb_push(kb_push), .kb_byte(kb_byte), .ms_v(ms_v), .ms_dx(ms_dx), .ms_dy(ms_dy), .ms_btn(ms_btn),
    .px_en(px_en), .px_x(px_x), .px_y(px_y), .px_c(px_c), .frame(frame), .ln_start(ln_start), .ln_v(ln_v), .ln_fl(ln_fl), .t(t),
    .commit_o(commit), .cpu_boundary(cpu_boundary), .cpu_halted(cpu_halted)
);

amiga_disp disp (
    .clk(clk), .rst(rst), .px_en(px_en), .px_x(px_x), .px_y(px_y), .px_c(px_c), .ln_start(ln_start), .ln_v(ln_v), .ln_fl(ln_fl),
    .ov_show(ov_show), .ov_x(ov_x), .ov_y(ov_y), .ov_on(ov_on), .ov_hl(ov_hl),
    .r(dv_r), .g(dv_g), .b(dv_b), .de(dv_de), .hsync(dv_hs), .vsync(dv_vs)
);

endmodule

`default_nettype wire
