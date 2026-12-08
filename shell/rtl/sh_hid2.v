/*
 * mach68 shell -- the small USB input for a board without room for
 * Zeitlos's USB host (the Lakritz's 25F, beside the ST): two of
 * nand2mario's HID hosts (shell/ext/usb_hid_host), one a port, each a
 * low-speed keyboard, mouse or pad, no hubs; on the board's 48 MHz
 * divided by four. The I/O processor reads them on its outside bus,
 * where Zeitlos's controller would be, in that controller's compat
 * blocks' places (shell/fw/usb.c), so the firmware reads keys the same
 * way:
 *
 *   port n at 20h x n:
 *     00  r   7:0 the keyboard's modifiers, 25:24 what is there (0
 *             nothing, 1 a keyboard, 2 a mouse, 3 a pad)
 *     04  r   the four keys held (usage codes), the first in 7:0
 *     08  r   a mouse: 15:0 its x moves summed, 31:16 its y moves
 *             summed (each wraps), as they came in its reports
 *     0c  r   a mouse: 7:0 its buttons (0 left, 1 right, 2 middle)
 *   40  r   "HID2": this, not Zeitlos's controller
 *
 * Each report is taken over onto the pixel clock whole (a toggle through
 * two registers, the report's bytes held while it travels).
 *
 * In the Lakritz's bitstream, which has run on a board (2026-12-08); a keyboard
 * and a mouse on it not yet tried. Sources: nand2mario's usb_hid_host (its ports).
 */
`default_nettype none
module sh_hid2 (
    input  wire        pclk,
    input  wire        prst,
    input  wire        s_req,
    input  wire [10:0] s_addr,          // a word
    output reg         s_ack,
    output reg  [31:0] s_rdata,
    input  wire        clk48,
    inout  wire [1:0]  usb_dp,
    inout  wire [1:0]  usb_dm
);
    reg [1:0] div12 = 2'd0;
    always @(posedge clk48) div12 <= div12 + 2'd1;
    wire clk12 = div12[1];
    reg [7:0] upor = 8'd0;
    always @(posedge clk12) if (!upor[7]) upor <= upor + 8'd1;

    genvar gi;
    generate for (gi = 0; gi < 2; gi = gi + 1) begin : port
        wire [1:0] typ;
        wire       report;
        wire [7:0] mod, k1, k2, k3, k4, mb;
        wire signed [7:0] dx, dy;
        usb_hid_host hid (
            .usbclk(clk12), .usbrst_n(upor[7]),
            .usb_dm(usb_dm[gi]), .usb_dp(usb_dp[gi]),
            .typ(typ), .report(report), .conerr(),
            .key_modifiers(mod), .key1(k1), .key2(k2), .key3(k3), .key4(k4),
            .mouse_btn(mb), .mouse_dx(dx), .mouse_dy(dy),
            .game_l(), .game_r(), .game_u(), .game_d(),
            .game_a(), .game_b(), .game_x(), .game_y(), .game_sel(), .game_sta(),
            .dbg_hid_report());
        // on the USB clock: each report held, and a toggle
        reg        tg = 1'b0;
        reg [1:0]  h_typ = 2'd0;
        reg [7:0]  h_mod = 8'd0, h_mb = 8'd0;
        reg [31:0] h_keys = 32'd0;
        reg signed [7:0] h_dx = 8'sd0, h_dy = 8'sd0;
        reg        was_rep = 1'b0;
        always @(posedge clk12) begin
            was_rep <= report;
            if (report && !was_rep) begin
                h_typ <= typ; h_mod <= mod; h_keys <= {k4, k3, k2, k1}; h_mb <= mb; h_dx <= dx; h_dy <= dy; tg <= !tg;
            end else if (typ != h_typ) begin
                h_typ <= typ; h_keys <= 32'd0; h_mod <= 8'd0; h_mb <= 8'd0; h_dx <= 8'sd0; h_dy <= 8'sd0; tg <= !tg;
            end
        end
        // on the pixel clock
        reg [2:0]  s = 3'd0;
        reg [15:0] ax = 16'd0, ay = 16'd0;
        reg [31:0] p_info = 32'd0, p_keys = 32'd0, p_btn = 32'd0;
        always @(posedge pclk) begin
            s <= {s[1:0], tg};
            if (prst) begin ax <= 16'd0; ay <= 16'd0; p_info <= 32'd0; p_keys <= 32'd0; p_btn <= 32'd0; end
            else if (s[2] != s[1]) begin
                p_info <= {6'd0, h_typ, 16'd0, h_mod};
                p_keys <= h_keys;
                if (h_typ == 2'd2) begin
                    ax <= ax + {{8{h_dx[7]}}, h_dx}; ay <= ay + {{8{h_dy[7]}}, h_dy};
                    p_btn <= {24'd0, h_mb};
                end
            end
        end
    end endgenerate

    always @(posedge pclk) begin
        s_ack <= s_req && !s_ack && !prst;
        case (s_addr[4:0])
        5'h00: s_rdata <= port[0].p_info;
        5'h01: s_rdata <= port[0].p_keys;
        5'h02: s_rdata <= {port[0].ay, port[0].ax};
        5'h03: s_rdata <= port[0].p_btn;
        5'h08: s_rdata <= port[1].p_info;
        5'h09: s_rdata <= port[1].p_keys;
        5'h0a: s_rdata <= {port[1].ay, port[1].ax};
        5'h0b: s_rdata <= port[1].p_btn;
        5'h10: s_rdata <= 32'h48494432;      // "HID2"
        default: s_rdata <= 32'd0;
        endcase
    end
endmodule
`default_nettype wire
