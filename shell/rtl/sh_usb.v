/*
 * mach65 -- Zeitlos's USB host controller for the I/O processor.
 *
 * The controller (shell/ext/zeitlos/usb/, unchanged) counts USB's bit
 * times off a 48 MHz clock and has a Wishbone port on that clock. The
 * I/O processor runs on the pixel clock. This module is the controller
 * and the crossing: a request is held on the pixel clock's side until
 * the answer has come back, the level seen through two registers each
 * way (as sh_ddr3mem.v's slow way does). An access costs the I/O
 * processor about eight of its clocks; the firmware makes a few
 * hundred a millisecond at the most.
 *
 * Nothing but the bus crosses: the controller polls keyboards and
 * pads by itself and the firmware reads what it found (shell/fw/usb.c,
 * pads.c). No interrupt.
 *
 * NOT RUN ON A BOARD (the controller has, under Zeitlos and machboot,
 * on these boards and these pins).
 *
 * Sources: Zeitlos's usb_host.v (its ports) and docs/usb_host.md.
 */
`default_nettype none
module sh_usb (
    // the I/O processor's side
    input  wire        pclk,
    input  wire        prst,
    input  wire        s_req,       // held with the rest until s_ack
    input  wire        s_we,
    input  wire [10:0] s_addr,      // a word of the controller's 8 KB
    input  wire [31:0] s_wdata,
    input  wire [3:0]  s_sel,
    output reg         s_ack,
    output reg  [31:0] s_rdata,
    // the controller's side
    input  wire        clk48,
    inout  wire [1:0]  usb_dp,
    inout  wire [1:0]  usb_dm
);
    // reset on the 48 MHz clock: the pixel clock's, taken over and held a little
    reg [3:0] rs = 4'hf;
    always @(posedge clk48) rs <= {rs[2:0], prst};
    wire rst48 = rs[3];

    // pclk -> clk48: the request; clk48 -> pclk: done, with the data standing
    reg        x_req;               // pclk
    reg        x_done;              // clk48
    reg [31:0] x_q;                 // clk48, still while x_done
    reg [1:0]  req_s, done_s;
    reg        busy;
    wire [31:0] wb_q;
    wire        wb_ack;
    reg         wb_stb;
    always @(posedge pclk) begin
        done_s <= {done_s[0], x_done};
        s_ack <= 1'b0;
        if (prst) x_req <= 1'b0;
        else if (s_req && !s_ack && !x_req && !done_s[1]) x_req <= 1'b1;
        else if (x_req && done_s[1]) begin x_req <= 1'b0; s_ack <= 1'b1; s_rdata <= x_q; end
    end
    always @(posedge clk48) begin
        req_s <= {req_s[0], x_req};
        if (rst48) begin busy <= 1'b0; x_done <= 1'b0; wb_stb <= 1'b0; end
        else begin
            if (!busy && !x_done && req_s[1]) begin busy <= 1'b1; wb_stb <= 1'b1; end
            if (busy && wb_ack) begin busy <= 1'b0; wb_stb <= 1'b0; x_done <= 1'b1; x_q <= wb_q; end
            if (x_done && !req_s[1]) x_done <= 1'b0;
        end
    end

    usb_host #(.PORTS(2), .T_MS(32'd48000), .T_FRAME(32'd48000)) host (
        .wb_clk_i(clk48), .wb_rst_i(rst48),
        // address, data and direction stand from before the request to after the answer
        .wb_adr_i(s_addr), .wb_dat_i(s_wdata), .wb_dat_o(wb_q), .wb_we_i(s_we), .wb_sel_i(s_sel),
        .wb_stb_i(wb_stb), .wb_ack_o(wb_ack), .wb_cyc_i(wb_stb),
        .usb_dp(usb_dp), .usb_dm(usb_dm),
        .curs_x0(), .curs_y0(), .curs_x1(), .curs_y1(), .curs_max_x(11'd639), .curs_max_y(10'd479),
        .typ0(), .typ1(), .hid0_int_o(), .hid1_int_o(), .tx_active_o(), .tx_port_o(), .line0_o(), .int_o()
    );
endmodule
`default_nettype wire
