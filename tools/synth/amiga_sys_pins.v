// mach68 -- a harness to measure the gateware Amiga with its SDRAM controller
// (rtl/amiga/amiga_sys.v) on a board's FPGA without the shell: its inputs come
// from a shift register fed by one pin, and every output is folded into a few
// registered pins, so that nothing is optimised away. Not a design to load
// (`make synth-amiga`).

`default_nettype none

module amiga_sys_pins (
    input  wire       clk,
    input  wire       mclk,
    input  wire       rst,
    input  wire       din,
    output reg  [7:0] dout
);

wire io_req; wire [1:0] io_kind; wire [95:0] io_pkt; wire [15:0] io_limit;
reg [127:0] sr;
always @(posedge clk) sr <= {sr[126:0], din};

wire mem_ready, phase_err, running, i_done; wire [15:0] i_q;
wire sd_cke, sd_cs_n, sd_ras_n, sd_cas_n, sd_we_n, sd_dq_oe; wire [1:0] sd_ba, sd_dm; wire [12:0] sd_a; wire [15:0] sd_dq_o;
wire dk_req, dk_we, dk_motor, px_en, frame, bnd, halted;
wire [7:0] dk_track; wire [12:0] dk_rpos, dk_pos; wire [15:0] dk_wd; wire [9:0] px_x; wire [8:0] px_y; wire [12:0] px_c; wire [63:0] t;

amiga_sys sys (
    .clk(clk), .mclk(mclk), .rst(rst), .hold(sr[0]), .mem_ready(mem_ready), .phase_err(phase_err), .running(running),
    .chip_mask(21'h07ffff), .slow_sz(sr[122:121]), .fast_en(sr[123]), .ext_en(sr[1]), .rom_mask(20'h3ffff),
    .ide_en(sr[90]), .io_req(io_req), .io_kind(io_kind), .io_pkt(io_pkt), .io_limit(io_limit),
    .io_bwe(sr[91]), .io_ba(sr[101:92]), .io_bd(sr[117:102]), .io_done(sr[118]), .io_res(sr[120:101]),
    .i_req(sr[2]), .i_we(sr[3]), .i_be(sr[5:4]), .i_wa(sr[29:6]), .i_wd(sr[45:30]), .i_q(i_q), .i_done(i_done),
    .sd_cke(sd_cke), .sd_cs_n(sd_cs_n), .sd_ras_n(sd_ras_n), .sd_cas_n(sd_cas_n), .sd_we_n(sd_we_n),
    .sd_ba(sd_ba), .sd_a(sd_a), .sd_dm(sd_dm), .sd_dq_o(sd_dq_o), .sd_dq_oe(sd_dq_oe), .sd_dq_i(sr[61:46]),
    .dk_req(dk_req), .dk_track(dk_track), .dk_rpos(dk_rpos), .dk_q(sr[77:62]), .dk_present(sr[78]), .dk_wprot(sr[79]),
    .dk_we(dk_we), .dk_pos(dk_pos), .dk_wd(dk_wd), .dk_motor(dk_motor),
    .kb_push(sr[80]), .kb_byte(sr[88:81]), .ms_v(sr[89]), .ms_dx(sr[97:90]), .ms_dy(sr[105:98]), .ms_btn(sr[107:106]),
    .dv_r(), .dv_g(), .dv_b(), .dv_de(), .dv_hs(), .dv_vs(), .ov_show(1'b0), .ov_on(1'b0), .ov_hl(1'b0), .ov_x(), .ov_y(),
    .px_en(px_en), .px_x(px_x), .px_y(px_y), .px_c(px_c), .frame(frame), .ln_start(), .ln_v(), .ln_fl(), .t(t), .cpu_boundary(bnd), .cpu_halted(halted)
);

wire [255:0] all = {mem_ready, phase_err, running, i_done, i_q, sd_cke, sd_cs_n, sd_ras_n, sd_cas_n, sd_we_n, sd_dq_oe, sd_ba, sd_dm, sd_a, sd_dq_o,
                    dk_req, dk_we, dk_motor, px_en, frame, bnd, halted, dk_track, dk_rpos, dk_pos, dk_wd, px_x, px_y, px_c, t[0]};
integer i;
reg [7:0] f;
wire [114:0] io_all = {io_req, io_kind, io_pkt, io_limit};
always @* begin f = 8'd0; for (i = 0; i < 256; i = i + 1) f[i % 8] = f[i % 8] ^ all[i]; for (i = 0; i < 115; i = i + 1) f[i % 8] = f[i % 8] ^ io_all[i]; end
always @(posedge clk) dout <= f;

endmodule

`default_nettype wire
