// mach68 -- DF0's track on a board: the MFM words of the track under the
// head, in block RAM (6,334 of 8,192 words), for rtl/amiga/amiga.v's drive
// port, filled and emptied by the I/O processor (shell/rtl/sh_iopam.v; its
// firmware makes the words from the .ADF and back).
//
// The machine reads the word the head reaches next (dk_rpos; its word on
// dk_q while dk_req is high) and writes one (dk_we, dk_pos). While the buffer
// does not hold the drive's track (the head has stepped or turned to the
// other side and the firmware has not filled it yet), or is being filled,
// the head reads nothing (zeros: no sync word), as from an unformatted
// track, and writes go nowhere. On the model (model/amiga_disk.c) the new
// track is there at once; a real drive's head needs milliseconds to
// settle after a step, and AmigaDOS waits for it, so the firmware's few
// milliseconds of filling are not seen by software that waits as AmigaDOS
// does.
//
// Sources: docs/amiga.md.

`default_nettype none

module amiga_track (
    input  wire        clk,
    // the machine's drive port
    input  wire        dk_req,
    input  wire [7:0]  dk_track,
    input  wire [12:0] dk_rpos,
    output wire [15:0] dk_q,
    input  wire        dk_we,
    input  wire [12:0] dk_pos,
    input  wire [15:0] dk_wd,
    // what the buffer holds (the I/O processor's registers)
    input  wire [7:0]  tb_track,
    input  wire        tb_filling,
    // the I/O processor's port
    input  wire        tb_req,
    input  wire        tb_we,
    input  wire [12:0] tb_a,
    input  wire [15:0] tb_wd,
    output reg  [15:0] tb_q             // the CLK after tb_req (a read)
);

// One write port and one read port (block RAM's simplest kind): the I/O processor writes only while it
// fills the buffer, when the head reads nothing and writes nowhere; it reads only while the buffer is
// marked as being filled too (shell/fw/amiga_main.c), so the head's word is not wanted then.
reg [15:0] mem [0:8191];
wire here = dk_track == tb_track && !tb_filling;
reg  here_q;
reg  [15:0] q;
assign dk_q = here_q ? q : 16'h0000;
always @(*) tb_q = q;
wire        w_en = (dk_we && here) || (tb_req && tb_we);
wire [12:0] w_a  = (dk_we && here) ? dk_pos : tb_a;
wire [15:0] w_d  = (dk_we && here) ? dk_wd : tb_wd;
wire [12:0] r_a  = (tb_req && !tb_we) ? tb_a : dk_rpos;
always @(posedge clk) begin
    if (w_en) mem[w_a] <= w_d;
    q <= mem[r_a];
    here_q <= here;
end
// (the machine asks at the edge that ends its ph 6, dk_req high in ph 7, and takes the word at the edge
// that ends ph 7: the word is read at every edge from the head's next position, which holds still from
// one commit to the next, so it is there by then)

endmodule

`default_nettype wire
