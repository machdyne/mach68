// mach68 -- a harness to measure the gateware Amiga's size and speed on a
// board's FPGA without its memory controller or shell (rtl/amiga/amiga.v):
// its inputs come from a shift register fed by one pin, and every output is
// folded into a few registered pins, so that nothing is optimised away. Not a
// design to load (`make synth-amiga`).

`default_nettype none

module amiga_pins (
    input  wire       clk,
    input  wire       rst,
    input  wire       din,
    output reg  [7:0] dout
);

wire io_req; wire [1:0] io_kind; wire [95:0] io_pkt; wire [15:0] io_limit;
reg [127:0] sr;
always @(posedge clk) sr <= {sr[126:0], din};

wire pb_req, pb_x, pb_we, pa_req, dk_req, dk_we, dk_motor, px_en, frame, bnd, halted;
wire [23:0] pb_a, pa_a; wire [15:0] pb_wd, dk_wd, pa_wd; wire [1:0] pb_be, pa_be; wire pa_we;
wire [7:0] dk_track; wire [12:0] dk_rpos, dk_pos; wire [9:0] px_x; wire [8:0] px_y; wire [12:0] px_c; wire [63:0] t;

amiga am (
    .clk(clk), .rst(rst), .chip_mask(21'h07ffff), .slow_sz(sr[122:121]), .fast_en(sr[123]), .ext_en(sr[0]), .rom_mask(20'h3ffff),
    .ide_en(sr[90]), .io_req(io_req), .io_kind(io_kind), .io_pkt(io_pkt), .io_limit(io_limit),
    .io_bwe(sr[91]), .io_ba(sr[101:92]), .io_bd(sr[117:102]), .io_done(sr[118]), .io_res(sr[120:101]),
    .pb_req(pb_req), .pb_x(pb_x), .pb_we(pb_we), .pb_be(pb_be), .pb_a(pb_a), .pb_wd(pb_wd), .pb_q(sr[16:1]),
    .pa_req(pa_req), .pa_a(pa_a), .pa_we(pa_we), .pa_be(pa_be), .pa_wd(pa_wd), .cq(sr[32:17]), .cqv(sr[79]),
    .dk_req(dk_req), .dk_track(dk_track), .dk_rpos(dk_rpos), .dk_q(sr[48:33]), .dk_present(sr[49]), .dk_wprot(sr[50]),
    .dk_we(dk_we), .dk_pos(dk_pos), .dk_wd(dk_wd), .dk_motor(dk_motor),
    .kb_push(sr[51]), .kb_byte(sr[59:52]), .ms_v(sr[60]), .ms_dx(sr[68:61]), .ms_dy(sr[76:69]), .ms_btn(sr[78:77]),
    .px_en(px_en), .px_x(px_x), .px_y(px_y), .px_c(px_c), .frame(frame), .t(t), .cpu_boundary(bnd), .cpu_halted(halted)
);

wire [255:0] all = {pb_req, pb_x, pb_we, pa_req, dk_req, dk_we, dk_motor, px_en, frame, bnd, halted,
                    pb_a, pa_a ^ {pa_we, pa_be, pa_wd, 5'd0}, pb_wd, dk_wd, pb_be, dk_track, dk_rpos, dk_pos, px_x, px_y, px_c, t[0]};
integer i;
reg [7:0] f;
wire [114:0] io_all = {io_req, io_kind, io_pkt, io_limit};
always @* begin f = 8'd0; for (i = 0; i < 256; i = i + 1) f[i % 8] = f[i % 8] ^ all[i]; for (i = 0; i < 115; i = i + 1) f[i % 8] = f[i % 8] ^ io_all[i]; end
always @(posedge clk) dout <= f;

endmodule

`default_nettype wire
