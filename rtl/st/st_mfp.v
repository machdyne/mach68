// mach68 -- the ST's MFP 68901: interrupt controller, GPIP, four timers.
//
// As model/st_mfp.c, clock for clock: at a CPU clock edge (ce) the CPU's access
// (acc) is applied first, then the clock: GPIP edges, timer B's event input,
// the timers' prescalers on the MFP clock (2.4576 MHz, made from CPU clocks by
// an accumulator). The USART's registers are kept, without a line.
//
// Sources: MFP-DS; ST-HW (its inputs on the ST); docs/st.md.

`default_nettype none

module st_mfp #(parameter HZ = 8021247) (
    input  wire       clk,
    input  wire       rst,             // the chip's reset (power on, RESET instruction)
    input  wire       por,             // ... at power on: the inputs too
    input  wire [7:0] pins_init,       // the GPIP inputs at reset (bit 7: monochrome monitor)
    input  wire       ce,              // a CPU clock
    input  wire       acc,             // with ce: the CPU's access, applied before the clock
    input  wire       iack,            // ... an interrupt acknowledge
    input  wire [4:0] reg_i,           // register 0..23
    input  wire       we,
    input  wire [7:0] wd,
    output reg  [7:0] rd,              // the register's value now
    output wire [7:0] vec,             // the vector an acknowledge now gives, or ...
    output wire       vec_ok,          // ... 0: none (spurious)
    input  wire       pin4,            // GPIP 4: the ACIAs' interrupt (low active)
    input  wire       pin5,            // GPIP 5: the floppy controller's
    input  wire       tb_event,        // timer B's event input (display end)
    output wire       irq
);

reg [7:0] gpip, aer, ddr, iera, ierb, ipra, iprb, isra, isrb, imra, imrb, vr, pins;
reg [4:0] tcra, tcrb; reg [2:0] tcrc, tcrd;
reg [7:0] tdr [0:3];
reg [8:0] cnt [0:3];
reg [7:0] pre [0:3];
reg [7:0] scr, ucr, rsr, tsr, udr;
reg [31:0] acc_q;

wire [15:0] ipr = {ipra, iprb}, imr = {imra, imrb}, isr = {isra, isrb}, ier = {iera, ierb};
function [4:0] top; input [15:0] v;     // the highest set bit, 16: none
    integer i;
    begin top = 5'd16; for (i = 0; i < 16; i = i + 1) if (v[i]) top = i[4:0]; end
endfunction
wire [4:0] tp = top(ipr & imr), ti = top(isr);
assign irq = tp != 5'd16 && (!vr[3] || ti == 5'd16 || tp > ti);
assign vec_ok = irq;
assign vec = {vr[7:4], tp[3:0]};

always @* begin
    case (reg_i)
    5'd0: rd = (pins & ~ddr) | (gpip & ddr);
    5'd1: rd = aer;  5'd2: rd = ddr;  5'd3: rd = iera; 5'd4: rd = ierb;
    5'd5: rd = ipra; 5'd6: rd = iprb; 5'd7: rd = isra; 5'd8: rd = isrb;
    5'd9: rd = imra; 5'd10: rd = imrb; 5'd11: rd = vr;
    5'd12: rd = {3'd0, tcra}; 5'd13: rd = {3'd0, tcrb}; 5'd14: rd = {1'b0, tcrc, 1'b0, tcrd};
    5'd15: rd = cnt[0][7:0]; 5'd16: rd = cnt[1][7:0]; 5'd17: rd = cnt[2][7:0]; 5'd18: rd = cnt[3][7:0];
    5'd19: rd = scr; 5'd20: rd = ucr; 5'd21: rd = rsr; 5'd22: rd = tsr; 5'd23: rd = udr;
    default: rd = 8'hff;
    endcase
end

function [7:0] prescale; input [2:0] m;
    case (m) 3'd1: prescale = 4; 3'd2: prescale = 10; 3'd3: prescale = 16; 3'd4: prescale = 50;
             3'd5: prescale = 64; 3'd6: prescale = 100; 3'd7: prescale = 200; default: prescale = 0; endcase
endfunction
// GPIP n -> channel 0 1 2 3 6 7 14 15; timers A B C D -> 13 8 5 4
function [3:0] gch; input [2:0] n; gch = n < 3'd4 ? {1'b0, n} : n < 3'd6 ? {1'b0, n} + 4'd2 : {1'b0, n} + 4'd8; endfunction

integer i, t;
reg [15:0] p, s;                       // pending, in service (A:B)
reg [7:0]  a_aer, a_pins, a_ddr;
reg [15:0] a_ier;
reg [4:0]  tc [0:3];
reg [8:0]  c [0:3];
reg [7:0]  pr [0:3];
reg        e0, e1;
reg [31:0] aq;
reg [3:0]  mo;
reg [3:0]  ch;

always @(posedge clk) begin
    if (rst) begin
        gpip <= 0; aer <= 0; ddr <= 0; iera <= 0; ierb <= 0; ipra <= 0; iprb <= 0; isra <= 0; isrb <= 0;
        imra <= 0; imrb <= 0; vr <= 0; tcra <= 0; tcrb <= 0; tcrc <= 0; tcrd <= 0;
        scr <= 0; ucr <= 0; rsr <= 0; tsr <= 8'h80; udr <= 0; acc_q <= 0; if (por) pins <= pins_init;
        for (i = 0; i < 4; i = i + 1) begin tdr[i] <= 0; cnt[i] <= 9'd256; pre[i] <= 0; end
    end else if (ce) begin
        p = ipr; s = isr; a_aer = aer; a_pins = pins; a_ddr = ddr; a_ier = ier;
        tc[0] = {1'b0, tcra[3:0]}; tc[1] = {1'b0, tcrb[3:0]}; tc[2] = {2'b0, tcrc}; tc[3] = {2'b0, tcrd};
        for (i = 0; i < 4; i = i + 1) begin c[i] = cnt[i]; pr[i] = pre[i]; end
        // ---- the CPU's access
        if (acc && iack) begin
            if (irq) begin
                p[tp[3:0]] = 1'b0;
                if (vr[3]) s[tp[3:0]] = 1'b1;
            end
        end else if (acc && we) begin
            case (reg_i)
            5'd0: gpip <= wd;
            5'd1: begin
                a_aer = wd;
                for (i = 0; i < 8; i = i + 1)
                    if (!ddr[i] && (pins[i] ^ aer[i]) && !(pins[i] ^ wd[i]) && ier[gch(i)]) p[gch(i)] = 1'b1;
            end
            5'd2: a_ddr = wd;
            5'd3: begin a_ier[15:8] = wd; p[15:8] = p[15:8] & wd; end
            5'd4: begin a_ier[7:0] = wd; p[7:0] = p[7:0] & wd; end
            5'd5: p[15:8] = p[15:8] & wd;
            5'd6: p[7:0] = p[7:0] & wd;
            5'd7: s[15:8] = s[15:8] & wd;
            5'd8: s[7:0] = s[7:0] & wd;
            5'd9: imra <= wd; 5'd10: imrb <= wd;
            5'd11: begin vr <= wd; if (!wd[3]) s = 16'd0; end
            5'd12: begin if (tcra[3:0] == 4'd0 && wd[3:0] != 4'd0) pr[0] = 0; tc[0] = {1'b0, wd[3:0]}; tcra <= wd[4:0]; end
            5'd13: begin if (tcrb[3:0] == 4'd0 && wd[3:0] != 4'd0) pr[1] = 0; tc[1] = {1'b0, wd[3:0]}; tcrb <= wd[4:0]; end
            5'd14: begin tc[2] = {2'b0, wd[6:4]}; tc[3] = {2'b0, wd[2:0]}; tcrc <= wd[6:4]; tcrd <= wd[2:0]; end
            5'd15, 5'd16, 5'd17, 5'd18: begin
                t = reg_i - 5'd15;
                tdr[t] <= wd;
                if (tc[t] == 5'd0) c[t] = wd == 8'd0 ? 9'd256 : {1'b0, wd};
            end
            5'd19: scr <= wd; 5'd20: ucr <= wd; 5'd21: rsr <= {7'd0, wd[0]};
            5'd22: tsr <= 8'h80 | {4'd0, wd[3:0]}; 5'd23: udr <= wd;
            default: ;
            endcase
        end
        // ---- the clock: GPIP 4 and 5
        e0 = !(a_pins[4] ^ a_aer[4]); e1 = !(pin4 ^ a_aer[4]);
        if (!a_ddr[4] && !e0 && e1 && a_ier[6]) p[6] = 1'b1;
        e0 = !(a_pins[5] ^ a_aer[5]); e1 = !(pin5 ^ a_aer[5]);
        if (!a_ddr[5] && !e0 && e1 && a_ier[7]) p[7] = 1'b1;
        a_pins[4] = pin4; a_pins[5] = pin5;
        // timer B's event count
        if (tb_event && tc[1] == 5'd8) begin
            if (c[1] == 9'd1) begin c[1] = tdr[1] == 8'd0 ? 9'd256 : {1'b0, tdr[1]}; if (a_ier[8]) p[8] = 1'b1; end
            else c[1] = c[1] - 9'd1;
        end
        // the MFP clock
        aq = acc_q + 32'd2457600;
        if (aq >= HZ) begin
            aq = aq - HZ;
            for (t = 0; t < 4; t = t + 1) begin
                mo = tc[t][3:0];
                if (mo != 4'd0 && mo != 4'd8) begin
                    if (pr[t] + 8'd1 >= prescale(mo > 4'd8 ? mo[2:0] : mo[2:0])) begin
                        pr[t] = 0;
                        ch = t == 0 ? 4'd13 : t == 1 ? 4'd8 : t == 2 ? 4'd5 : 4'd4;
                        if (c[t] == 9'd1) begin c[t] = tdr[t] == 8'd0 ? 9'd256 : {1'b0, tdr[t]}; if (a_ier[ch]) p[ch] = 1'b1; end
                        else c[t] = c[t] - 9'd1;
                    end else pr[t] = pr[t] + 8'd1;
                end
            end
        end
        acc_q <= aq;
        {ipra, iprb} <= p; {isra, isrb} <= s; aer <= a_aer; pins <= a_pins; ddr <= a_ddr; {iera, ierb} <= a_ier;
        for (i = 0; i < 4; i = i + 1) begin cnt[i] <= c[i]; pre[i] <= pr[i]; end
    end
end

endmodule

`default_nettype wire
