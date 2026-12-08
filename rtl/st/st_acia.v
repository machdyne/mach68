// mach68 -- the ST's ACIA 6850 (two: the keyboard's, the MIDI port's).
//
// As model/st_ikbd.c's ACIA, clock for clock: at a CPU clock edge the CPU's
// access first, then the clock: a byte from the line (rx_v, rx_d: what the
// other end delivered in the clock before) into RDR, and the transmitter
// (a byte in TDR moves to the shift register; after CPB clocks it is on the
// line: tx_v, tx_d for one clock). LINE = 0 (the MIDI port, nothing attached):
// the transmitter never runs, as in the model.
//
// Sources: ACIA-DS; docs/st.md.

`default_nettype none

module st_acia #(parameter LINE = 1, parameter CPB = 10270) (
    input  wire       clk,
    input  wire       rst,
    input  wire       ce,
    input  wire       acc,             // with ce: the CPU's access (reg 0 control/status, 1 data)
    input  wire       reg_i,
    input  wire       we,
    input  wire [7:0] wd,
    output wire [7:0] rd,
    input  wire       rx_v,
    input  wire [7:0] rx_d,
    output reg        tx_v,
    output reg  [7:0] tx_d,
    output wire       irq
);

reg [7:0] ctrl, status, rdr, tdr, shift;
reg       tdr_full, mreset;
reg [15:0] tx_busy;

assign rd = reg_i ? rdr : status;
assign irq = status[7];

function [7:0] st_irq; input [7:0] sv; input [7:0] c;
    st_irq = ((c[7] && (sv & 8'h21) != 0) || (c[6:5] == 2'd1 && sv[1])) ? (sv | 8'h80) : (sv & 8'h7f);
endfunction

reg [7:0] s_, c_; reg tf, mr; reg [15:0] tb; reg [7:0] sh, td;

always @(posedge clk) begin
    tx_v <= 1'b0;
    if (rst) begin
        ctrl <= 0; status <= 8'h02; rdr <= 0; tdr <= 0; shift <= 0; tdr_full <= 0; mreset <= 0; tx_busy <= 0;
    end else if (ce) begin
        s_ = status; c_ = ctrl; tf = tdr_full; mr = mreset; tb = tx_busy; sh = shift; td = tdr;
        if (acc) begin
            if (!reg_i && we) begin
                c_ = wd;
                if (wd[1:0] == 2'b11) begin mr = 1'b1; s_ = 8'd0; tf = 1'b0; tb = 16'd0; end
                else begin mr = 1'b0; if (!tf) s_ = s_ | 8'h02; end
                s_ = st_irq(s_, c_);
            end else if (reg_i && we) begin
                td = wd; tf = 1'b1; s_ = st_irq(s_ & 8'hfd, c_);
            end else if (reg_i) begin
                s_ = st_irq(s_ & 8'hde, c_);
            end
        end
        if (LINE) begin
            if (rx_v && !mr) begin
                if (s_[0]) s_ = s_ | 8'h20; else begin rdr <= rx_d; s_ = s_ | 8'h01; end
                s_ = st_irq(s_, c_);
            end
            if (!mr) begin
                if (tb != 16'd0) begin
                    tb = tb - 16'd1;
                    if (tb == 16'd0) begin tx_v <= 1'b1; tx_d <= sh; end
                end else if (tf) begin
                    tf = 1'b0; sh = td; tb = CPB; s_ = st_irq(s_ | 8'h02, c_);
                end
            end
        end
        status <= s_; ctrl <= c_; tdr_full <= tf; mreset <= mr; tx_busy <= tb; shift <= sh; tdr <= td;
    end
end

endmodule

`default_nettype wire
