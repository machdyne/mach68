// mach68 -- the 8520 CIA, as model/amiga_cia.c (the same rules, register for
// register): two ports, timers A and B at the E clock (B also at A's
// underflows), the 24-bit event counter with its latch and alarm, the serial
// port's byte, the interrupt control register.
//
// The CPU's access lands at the CLK `acc` is high in (a read's data are in
// `rd` in the same CLK, combinational: the machine latches them there; its side
// effects, the ICR cleared, the TOD unlatched, happen at that CLK's edge).
// `eclk` is an E clock's edge (the timers), `tod` an event (a sync), `sp_in` a
// byte shifted in, `flag` /FLAG's falling edge.
//
// Sources: CIA-DS; model/amiga_cia.c; docs/amiga.md.

`default_nettype none

module amiga_cia (
    input  wire        clk,
    input  wire        rst,
    input  wire        acc,
    input  wire        we,
    input  wire [3:0]  rs,
    input  wire [7:0]  wd,
    output reg  [7:0]  rd,
    input  wire        eclk,
    input  wire        tod,
    input  wire        sp_in,
    input  wire [7:0]  sp_byte,
    input  wire        flag,
    input  wire [7:0]  pa_in,
    input  wire [7:0]  pb_in,
    output wire [7:0]  pa_out,          // (pins: outputs driven, inputs pulled high)
    output wire [7:0]  pb_out,
    output wire [7:0]  cra_o,
    output wire        irq
);

reg  [7:0]  pra, prb, ddra, ddrb, cra, crb, sdr, icr, icr_mask;
reg  [15:0] ta, tb, ta_latch, tb_latch;
reg  [23:0] tod_c, tod_alarm, tod_latch;
reg         tod_latched, tod_stopped;
assign pa_out = (pra & ddra) | ~ddra;
assign pb_out = (prb & ddrb) | ~ddrb;
assign cra_o = cra;
assign irq = (icr & icr_mask & 8'h1f) != 8'd0;

always @* begin
    case (rs)
    4'd0:  rd = (pra & ddra) | (pa_in & ~ddra);
    4'd1:  rd = (prb & ddrb) | (pb_in & ~ddrb);
    4'd2:  rd = ddra;
    4'd3:  rd = ddrb;
    4'd4:  rd = ta[7:0];
    4'd5:  rd = ta[15:8];
    4'd6:  rd = tb[7:0];
    4'd7:  rd = tb[15:8];
    4'd8:  rd = tod_latched ? tod_latch[7:0] : tod_c[7:0];
    4'd9:  rd = tod_latched ? tod_latch[15:8] : tod_c[15:8];
    4'd10: rd = tod_latched ? tod_latch[23:16] : tod_c[23:16];
    4'd11: rd = 8'hff;
    4'd12: rd = sdr;
    4'd13: rd = {irq, 2'b00, icr[4:0]};
    4'd14: rd = cra & 8'hef;
    default: rd = crb & 8'hef;
    endcase
end

// the timers this E clock
wire        ta_run = cra[0] && !cra[5];
wire        ta_under = eclk && ta_run && ta == 16'd0;
wire [1:0]  tb_in = crb[6:5];
wire        tb_cnt = tb_in == 2'd0 ? 1'b1 : tb_in == 2'd2 ? ta_under : 1'b0;
wire        tb_run = crb[0] && tb_cnt;
wire        tb_under = eclk && tb_run && tb == 16'd0;

always @(posedge clk) begin
    if (rst) begin
        pra <= 0; prb <= 0; ddra <= 0; ddrb <= 0; cra <= 0; crb <= 0; sdr <= 0; icr <= 0; icr_mask <= 0;
        ta <= 16'hffff; tb <= 16'hffff; ta_latch <= 16'hffff; tb_latch <= 16'hffff;
        tod_c <= 0; tod_alarm <= 0; tod_latch <= 0; tod_latched <= 0; tod_stopped <= 0;
    end else begin
        // the E clock: the timers (the model's cia_eclock)
        if (eclk) begin
            if (ta_run) begin
                if (ta == 16'd0) begin ta <= ta_latch; icr[0] <= 1'b1; if (cra[3]) cra[0] <= 1'b0; end
                else ta <= ta - 16'd1;
            end
            if (tb_run) begin
                if (tb == 16'd0) begin tb <= tb_latch; icr[1] <= 1'b1; if (crb[3]) crb[0] <= 1'b0; end
                else tb <= tb - 16'd1;
            end
        end
        if (tod && !tod_stopped) begin
            tod_c <= tod_c + 24'd1;
            if (tod_c + 24'd1 == tod_alarm) icr[2] <= 1'b1;
        end
        if (sp_in) begin sdr <= sp_byte; icr[3] <= 1'b1; end
        if (flag) icr[4] <= 1'b1;
        // the CPU's access (after the clock's events, as the model's bus comes between its clocks)
        if (acc && !we) begin
            case (rs)
            4'd8:  tod_latched <= 1'b0;
            4'd10: if (!tod_latched) begin tod_latch <= tod_c; tod_latched <= 1'b1; end
            4'd13: icr <= 8'd0;
            default: ;
            endcase
        end
        if (acc && we) begin
            case (rs)
            4'd0: pra <= wd;
            4'd1: prb <= wd;
            4'd2: ddra <= wd;
            4'd3: ddrb <= wd;
            4'd4: ta_latch[7:0] <= wd;
            4'd5: begin
                ta_latch[15:8] <= wd;
                if (!cra[0]) ta <= {wd, ta_latch[7:0]};
                if (cra[3]) begin ta <= {wd, ta_latch[7:0]}; cra[0] <= 1'b1; end
            end
            4'd6: tb_latch[7:0] <= wd;
            4'd7: begin
                tb_latch[15:8] <= wd;
                if (!crb[0]) tb <= {wd, tb_latch[7:0]};
                if (crb[3]) begin tb <= {wd, tb_latch[7:0]}; crb[0] <= 1'b1; end
            end
            4'd8, 4'd9, 4'd10: begin
                if (crb[7]) case (rs)
                    4'd8: tod_alarm[7:0] <= wd; 4'd9: tod_alarm[15:8] <= wd; default: tod_alarm[23:16] <= wd;
                endcase
                else begin
                    case (rs)
                    4'd8: tod_c[7:0] <= wd; 4'd9: tod_c[15:8] <= wd; default: tod_c[23:16] <= wd;
                    endcase
                    tod_stopped <= rs != 4'd8;
                end
            end
            4'd12: begin sdr <= wd; if (cra[6]) icr[3] <= 1'b1; end
            4'd13: if (wd[7]) icr_mask <= icr_mask | {3'd0, wd[4:0]}; else icr_mask <= icr_mask & ~{3'd0, wd[4:0]};
            4'd14: begin if (wd[4]) ta <= ta_latch; cra <= wd & 8'hef; end
            4'd15: begin if (wd[4]) tb <= tb_latch; crb <= wd & 8'hef; end
            default: ;
            endcase
        end
    end
end

endmodule

`default_nettype wire
