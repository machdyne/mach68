// mach68 -- m68: the 68000, exact to the bus cycle, microcoded.
//
// Three parts:
//  - the bus unit: carries out "events" (a bus cycle, an interrupt acknowledge,
//    the four clocks of an access an odd address stopped, idle clocks) one after
//    the other with no gap, with one more waiting in a queue. A read's data are
//    taken at the end of its third clock (BUS_RDY low there adds wait clocks).
//  - the sequencer: one microword per system clock from the control store (block
//    RAM, tools/m68uc.py writes it as m68_ucode.vh). The microprogram follows
//    model/m68.c routine by routine and queues events in the model's order.
//    A word waits while it needs read data not yet in or the queue is full.
//  - the datapath the microword steers: a register file in LUT RAM (D0-D7,
//    A0-A6; A7 is SP, beside OSP) with four read ports, one address adder, the
//    ALU, the temporaries, and units for division, shifts and multiplication.
//
// CE marks the CPU clock's edges (one CLK in four on the ST); the sequencer
// needs four CLKs per CPU clock to keep up with the bus (docs/m68.md).
//
// Sources: M68K-UM, M68K-PRM, SST-68K (through model/m68.c); docs/cleanroom.md.

`default_nettype none

module m68 (
    input  wire        clk,
    input  wire        rst,            // the RESET input: the reset exception follows
    input  wire        ce,             // a CPU clock edge (one CLK in N)
    input  wire        run,            // instructions may start (0: hold before the next one)
    input  wire        step,           // start one instruction while run is 0 (tests)
    input  wire [2:0]  ipl,            // interrupt priority level (not inverted)
    output wire        bus_cyc,        // an event is in progress
    output wire [2:0]  bus_kind,       // 1 idle, 2 read, 3 write, 4 interrupt acknowledge, 5/6 address error (read/write)
    output wire [23:0] bus_addr,
    output wire [2:0]  bus_fc,
    output wire        bus_uds,
    output wire        bus_lds,
    output wire [15:0] bus_dout,
    output wire [7:0]  bus_n,          // idle: its clocks
    output wire        bus_start,      // CLK of the CE edge an event starts at
    output wire        bus_end,        // CLK of the CE edge an event ends at
    input  wire [15:0] bus_din,
    input  wire        bus_rdy,        // at the end of the third clock: data valid / write taken
    input  wire        bus_berr,       // with bus_rdy: the cycle ends in a bus error
    input  wire        bus_avec,       // with bus_rdy on an acknowledge: autovector
    output reg         reset_out,      // the RESET instruction (one CLK)
    output wire        at_decode,      // before an instruction, nothing outstanding
    output reg         boundary,       // one CLK: the step after an instruction is decided (as model m68_step)
    output reg         halted
);

`define M68_UCODE_PARAMS
`include "m68_ucode.vh"
`undef M68_UCODE_PARAMS

localparam K_NONE = 3'd0, K_IDLE = 3'd1, K_RD = 3'd2, K_WR = 3'd3, K_IACK = 3'd4, K_AER = 3'd5, K_AEW = 3'd6;
localparam FCV_UD = 3'd1, FCV_UP = 3'd2, FCV_SD = 3'd5, FCV_SP = 3'd6;

// ------------------------------------------------------------------ the control store
reg [UW-1:0] urom [0:511];
reg [UW-1:0] uir;
reg [UA-1:0] upc;
reg [UA-1:0] unext;
`define M68_UCODE_ROM
`include "m68_ucode.vh"
`undef M68_UCODE_ROM
`define M68_UCODE_FAST
`include "m68_ucode.vh"
`undef M68_UCODE_FAST
// the ALU's fields again, in logic and flip-flops: they come out 5 ns sooner than from block RAM
reg [UFW-1:0] uf;
wire [UFW-1:0] uf_next = urom_f[unext];
always @(posedge clk) begin uir <= urom[unext]; upc <= unext; uf <= uf_next; end
`define M68_UCODE_FIELDS
`include "m68_ucode.vh"
`undef M68_UCODE_FIELDS
`define M68_UCODE_FASTFIELDS
`include "m68_ucode.vh"
`undef M68_UCODE_FASTFIELDS

// ------------------------------------------------------------------ registers
reg [31:0] RF [0:15];                  // D0-D7, A0-A6 (entry 15 unused)
reg [31:0] SP, OSP;                    // A7 of the current mode, and of the other
reg [15:0] SR, IR, IRC, OP, NIRC, OLDSR, IRS, LIST;
reg [31:0] AU, PCF, TV, TD, TX, TR, TEA, TPC;
reg [7:0]  CNT, VEC;
reg [3:0]  IDX;
reg [2:0]  em, er, efc;
reg [1:0]  esz;
reg [UA-1:0] rs0, rs1, rs2;
reg        tracing, trace_pend, stopped, group0;
reg [2:0]  last_ipl, ipl_l;
reg [31:0] ae_a; reg ae_rw; reg [2:0] ae_fc; reg [7:0] ae_vec;
// bus unit
reg        cur_v; reg [2:0] cur_k; reg [31:0] cur_a; reg [2:0] cur_fc; reg cur_u, cur_l; reg [15:0] cur_w; reg [3:0] cur_dst; reg [7:0] cur_n; reg [8:0] cur_cnt;
reg        nxt_v; reg [2:0] nxt_k; reg [31:0] nxt_a; reg [2:0] nxt_fc; reg nxt_u, nxt_l; reg [15:0] nxt_w; reg [3:0] nxt_dst; reg [7:0] nxt_n;
reg [2:0]  pending;
reg        berr_pend; reg [31:0] be_a; reg be_rw; reg [2:0] be_fc;
reg        ev_start, ev_end;
// division and shift units
reg [1:0]  dv_st; reg [31:0] dv_t, dv_hd; reg [16:0] dv_rem; reg [15:0] dv_q, dv_n, dv_s; reg [7:0] dv_mc; reg [4:0] dv_i;
reg [31:0] sh_v; reg sh_c, sh_x, sh_vf, sh_cz; reg [7:0] sh_cnt;

assign bus_cyc = cur_v;
assign bus_kind = cur_v ? cur_k : K_NONE;
assign bus_addr = cur_a[23:0];
assign bus_fc = cur_fc;
assign bus_uds = cur_u;
assign bus_lds = cur_l;
assign bus_dout = cur_w;
assign bus_n = cur_n;
assign bus_start = ev_start;
assign bus_end = ev_end;

wire [2:0] f_mode = OP[5:3], f_reg = OP[2:0], f_dreg = OP[11:9], f_dmode = OP[8:6];
wire [1:0] f_sz = OP[7:6];
wire       S = SR[13];
wire [2:0] FCD = S ? FCV_SD : FCV_UD;
wire [2:0] FCP = S ? FCV_SP : FCV_UP;
wire q_free = !nxt_v;
wire d_ok = (pending == 3'd0);
assign at_decode = (upc == UA_DEC) && !cur_v && !nxt_v && d_ok;

// ------------------------------------------------------------------ helpers
function [31:0] mask; input [1:0] sz; mask = sz == 2'd0 ? 32'hff : sz == 2'd1 ? 32'hffff : 32'hffffffff; endfunction
function [31:0] msb;  input [1:0] sz; msb  = sz == 2'd0 ? 32'h80 : sz == 2'd1 ? 32'h8000 : 32'h80000000; endfunction
function [31:0] sx16; input [15:0] v; sx16 = {{16{v[15]}}, v}; endfunction
function [31:0] dmerge; input [31:0] o, v; input [1:0] sz; dmerge = (o & ~mask(sz)) | (v & mask(sz)); endfunction
function [31:0] step_of; input [1:0] sz; input [2:0] r;
    step_of = sz == 2'd0 ? (r == 3'd7 ? 32'd2 : 32'd1) : sz == 2'd1 ? 32'd2 : 32'd4;
endfunction
function [4:0] tst; input [31:0] v; input [1:0] sz; input x;
    tst = {x, |(v & msb(sz)), (v & mask(sz)) == 32'd0, 2'b00};
endfunction
function [3:0] eak; input [2:0] m; input [2:0] r;
    eak = m != 3'd7 ? {1'b0, m} : r == 3'd0 ? 4'd7 : r == 3'd1 ? 4'd8 : r == 3'd2 ? 4'd9 : r == 3'd3 ? 4'd10 : r == 3'd4 ? 4'd11 : 4'd15;
endfunction
function [2:0] fc_of; input [2:0] m; input [2:0] r; input s;
    fc_of = (m == 3'd7 && (r == 3'd2 || r == 3'd3)) ? (s ? FCV_SP : FCV_UP) : (s ? FCV_SD : FCV_UD);
endfunction
function cond; input [3:0] c; input [15:0] sr;
    reg C, V, Z, N;
    begin
        C = sr[0]; V = sr[1]; Z = sr[2]; N = sr[3];
        case (c)
        4'd0: cond = 1'b1;  4'd1: cond = 1'b0;
        4'd2: cond = !C && !Z;  4'd3: cond = C || Z;
        4'd4: cond = !C;  4'd5: cond = C;
        4'd6: cond = !Z;  4'd7: cond = Z;
        4'd8: cond = !V;  4'd9: cond = V;
        4'd10: cond = !N; 4'd11: cond = N;
        4'd12: cond = N == V; 4'd13: cond = N != V;
        4'd14: cond = !Z && N == V;
        default: cond = Z || N != V;
        endcase
    end
endfunction
function [3:0] lowest; input [15:0] v;
    integer i; reg f;
    begin
        lowest = 4'd0; f = 1'b0;
        for (i = 0; i < 16; i = i + 1) if (v[i] && !f) begin lowest = i[3:0]; f = 1'b1; end
    end
endfunction
function [4:0] popcount16; input [15:0] v;
    integer i;
    begin popcount16 = 5'd0; for (i = 0; i < 16; i = i + 1) popcount16 = popcount16 + {4'd0, v[i]}; end
endfunction
// one step of a shift or rotate: {carry out, msb changed, new value}
function [33:0] sh1; input [1:0] kind; input left; input [31:0] v0; input x; input [1:0] sz;
    reg [31:0] m, h, v, nv; reg c, chg;
    begin
        m = mask(sz); h = msb(sz); v = v0 & m; chg = 1'b0;
        if (left) begin
            c = |(v & h);
            nv = (v << 1) & m;
            if (kind == 2'd2) nv = nv | {31'd0, x};
            else if (kind == 2'd3) nv = nv | {31'd0, c};
            if (kind == 2'd0 && |((nv ^ v) & h)) chg = 1'b1;
        end else begin
            c = v[0];
            nv = v >> 1;
            if (kind == 2'd0) nv = nv | (v & h);
            else if (kind == 2'd2) nv = nv | (x ? h : 32'd0);
            else if (kind == 2'd3) nv = nv | (c ? h : 32'd0);
        end
        sh1 = {c, chg, nv};
    end
endfunction

// the ALU: {X N Z V C, result}
function [36:0] alu; input [4:0] op; input [31:0] s, d; input [1:0] sz; input [4:0] cc; input [4:0] bitn;
    reg [31:0] m, h, sm, dm, r; reg [32:0] sum; reg c, xin, isx;
    reg [4:0] o; reg [9:0] lo, rr, r2;
    begin
        m = mask(sz); h = msb(sz); sm = s & m; dm = d & m; o = cc; r = 32'd0;
        case (op)
        ALU_ADD, ALU_ADDX: begin
            xin = (op == ALU_ADDX) ? cc[4] : 1'b0;
            sum = {1'b0, dm} + {1'b0, sm} + {32'd0, xin};
            r = sum[31:0] & m;
            c = sz == 2'd0 ? sum[8] : sz == 2'd1 ? sum[16] : sum[32];
            o[0] = c; o[4] = c;
            o[1] = |((~(sm ^ dm)) & (sm ^ r) & h);
            o[3] = |(r & h);
            o[2] = (op == ALU_ADDX) ? (cc[2] & (r == 32'd0)) : (r == 32'd0);
        end
        ALU_SUB, ALU_SUBX, ALU_CMP, ALU_NEG, ALU_NEGX: begin
            isx = (op == ALU_SUBX || op == ALU_NEGX);
            xin = isx ? cc[4] : 1'b0;
            if (op == ALU_NEG || op == ALU_NEGX) dm = 32'd0;
            sum = {1'b0, dm} - {1'b0, sm} - {32'd0, xin};
            r = sum[31:0] & m;
            c = sz == 2'd0 ? sum[8] : sz == 2'd1 ? sum[16] : sum[32];
            o[0] = c; if (op != ALU_CMP) o[4] = c;
            o[1] = |((sm ^ dm) & (r ^ dm) & h);
            o[3] = |(r & h);
            o[2] = isx ? (cc[2] & (r == 32'd0)) : (r == 32'd0);
        end
        ALU_AND, ALU_OR, ALU_EOR, ALU_NOT, ALU_PASS: begin
            r = (op == ALU_AND ? (sm & dm) : op == ALU_OR ? (sm | dm) : op == ALU_EOR ? (sm ^ dm) : op == ALU_NOT ? ~sm : sm) & m;
            o[0] = 1'b0; o[1] = 1'b0; o[3] = |(r & h); o[2] = (r == 32'd0);
        end
        ALU_CLR: begin r = 32'd0; o[3:0] = 4'b0100; end
        ALU_SWAP: begin r = {d[15:0], d[31:16]}; o = tst(r, 2'd2, cc[4]); end
        ALU_EXTW: begin r = {16'd0, {8{d[7]}}, d[7:0]}; o = tst(r, 2'd1, cc[4]); end
        ALU_EXTL: begin r = sx16(d[15:0]); o = tst(r, 2'd2, cc[4]); end
        ALU_TAS:  begin r = d | 32'h80; o = tst(d, 2'd0, cc[4]); end
        ALU_ABCD: begin
            // in ten bits: the low digit's sum, its correction, the whole sum, its correction
            lo = {5'd0, s[3:0]} + {5'd0, d[3:0]} + {9'd0, cc[4]};
            rr = lo + {2'd0, s[7:4], 4'd0} + {2'd0, d[7:4], 4'd0};
            r2 = rr + ((lo > 10'd9) ? 10'd6 : 10'd0);
            c = r2 > 10'h9f;
            if (c) r2 = r2 - 10'ha0;
            o[0] = c; o[4] = c;
            o[1] = !rr[7] & r2[7];
            r = {24'd0, r2[7:0]};
            o[3] = r[7];
            if (r[7:0] != 8'd0) o[2] = 1'b0;
        end
        default: begin   // ALU_SBCD: d - s - x, in ten bits two's complement
            lo = {5'd0, d[3:0]} - {5'd0, s[3:0]} - {9'd0, cc[4]};
            rr = {1'b0, 1'b0, d[7:0]} - {2'b00, s[7:0]} - {9'd0, cc[4]};
            r2 = rr - (lo[9] ? 10'd6 : 10'd0);
            c = r2[9] || rr[9];
            if (rr[9]) r2 = r2 - 10'h60;
            o[0] = c; o[4] = c;
            o[1] = rr[7] & ~r2[7];
            r = {24'd0, r2[7:0]};
            o[3] = r[7];
            if (r[7:0] != 8'd0) o[2] = 1'b0;
        end
        endcase
        alu = {o, r};
    end
endfunction
// a bit operation: {Z, result}; kind 0 BTST, 1 BCHG, 2 BCLR, 3 BSET
function [32:0] bitop; input [1:0] kind; input [31:0] d; input [4:0] n;
    reg [31:0] b;
    begin
        b = 32'd1 << n;
        bitop = {(d & b) == 32'd0, kind == 2'd1 ? d ^ b : kind == 2'd2 ? d & ~b : kind == 2'd3 ? d | b : d};
    end
endfunction

// ------------------------------------------------------------------ the register file's read ports
function [31:0] rget; input [3:0] a; rget = (a == 4'd15) ? SP : RF[a]; endfunction
reg [3:0] pa_i, ps_i, pd_i;
always @* begin
    case (u_aa)
    AA_ANR: pa_i = {1'b1, f_reg};  AA_AND: pa_i = {1'b1, f_dreg}; AA_ANE: pa_i = {1'b1, er};
    AA_DNE: pa_i = {1'b0, er};     AA_DNR: pa_i = {1'b0, f_reg};  AA_DND: pa_i = {1'b0, f_dreg};
    default: pa_i = 4'd15;
    endcase
    case (u_as)
    AS_DNR: ps_i = {1'b0, f_reg};  AS_AND: ps_i = {1'b1, f_dreg};
    AS_LOW: ps_i = list_low;       AS_R15L: ps_i = 4'd15 - list_low;
    default: ps_i = {1'b0, f_dreg};
    endcase
    case (u_ad)
    AD_DNR: pd_i = {1'b0, f_reg};  AD_ANR: pd_i = {1'b1, f_reg}; AD_AND: pd_i = {1'b1, f_dreg};
    default: pd_i = {1'b0, f_dreg};
    endcase
end
wire [31:0] prv = rget(pa_i);           // port A: the adder's base, when a register
wire [31:0] psv = rget(ps_i);           // port S: the ALU's first operand, MOVEM's register
wire [31:0] pdv = rget(pd_i);           // port D: the ALU's second operand, what a write merges into
wire [31:0] pxv = rget(IRC[15:12]);     // port X: the index register of an extension word
wire [31:0] idx_irc = (IRC[11] ? pxv : sx16(pxv[15:0])) + {{24{IRC[7]}}, IRC[7:0]};

reg  [3:0]  low_r;                       // lowest(LIST), kept with LIST
wire [3:0]  list_low  = low_r;
wire [3:0]  list_next = lowest(LIST & ~(16'd1 << IDX));
wire        cc_true   = cond(OP[11:8], SR);
wire [31:0] aum2 = AU - 32'd2;
wire        srcreg = f_mode < 3'd2 || (f_mode == 3'd7 && f_reg == 3'd4);
wire        srcmem = !srcreg;

// ------------------------------------------------------------------ the adder
reg [31:0] aval, bval;
always @* begin
    case (u_aa)
    AA_ZERO: aval = 32'd0; AA_TEA: aval = TEA; AA_TX: aval = TX; AA_AU: aval = AU; AA_AUM2: aval = aum2;
    AA_PCF: aval = PCF; AA_TPC: aval = TPC;
    default: aval = prv;
    endcase
    case (u_ab)
    AB_Z: bval = 32'd0; AB_P2: bval = 32'd2; AB_P4: bval = 32'd4; AB_P6: bval = 32'd6; AB_M1: bval = -32'd1;
    AB_M2: bval = -32'd2; AB_M4: bval = -32'd4; AB_M6: bval = -32'd6; AB_M8: bval = -32'd8; AB_M10: bval = -32'd10;
    AB_M12: bval = -32'd12; AB_M14: bval = -32'd14;
    AB_STE: bval = step_of(esz, er);     AB_MSTE: bval = -step_of(esz, er);
    AB_STR: bval = step_of(esz, f_reg);  AB_MSTR: bval = -step_of(esz, f_reg);
    AB_STD: bval = step_of(esz, f_dreg); AB_MSTD: bval = -step_of(esz, f_dreg);
    AB_X16: bval = sx16(IRC); AB_XIX: bval = idx_irc; AB_X8: bval = {{24{OP[7]}}, OP[7:0]}; AB_TV: bval = TV;
    AB_RTSN: bval = OP[1:0] == 2'b01 ? 32'd4 : 32'd6;
    AB_CMPS: bval = esz == 2'd2 ? 32'd2 : step_of(esz, f_reg);
    AB_P24SZ: bval = esz == 2'd2 ? 32'd4 : 32'd2;
    default: bval = esz == 2'd2 ? -32'd4 : -32'd2;   // AB_MSZ
    endcase
end
wire [31:0] add = aval + bval;
wire [31:0] tea2 = TEA + {{30{u_pa == PA_TEAM2}}, 2'b10};   // TEA + 2 or TEA - 2

// ------------------------------------------------------------------ the ALU
reg [4:0] aop; reg [31:0] as_v, ad_v; reg [1:0] azs;
always @* begin
    case (u_alu)
    ALU_FIMM: case (f_dreg) 3'd0: aop = ALU_OR; 3'd1: aop = ALU_AND; 3'd2: aop = ALU_SUB; 3'd3: aop = ALU_ADD; 3'd5: aop = ALU_EOR; default: aop = ALU_CMP; endcase
    ALU_FUN:  case (OP[10:9]) 2'd0: aop = ALU_NEGX; 2'd1: aop = ALU_CLR; 2'd2: aop = ALU_NEG; default: aop = ALU_NOT; endcase
    ALU_FLINE: case (OP[15:12]) 4'h8: aop = ALU_OR; 4'h9: aop = ALU_SUB; 4'hc: aop = ALU_AND; default: aop = ALU_ADD; endcase
    ALU_FX:   case (OP[15:12]) 4'h8: aop = ALU_SBCD; 4'h9: aop = ALU_SUBX; 4'hc: aop = ALU_ABCD; default: aop = ALU_ADDX; endcase
    ALU_FQ:   aop = OP[8] ? ALU_SUB : ALU_ADD;
    ALU_FA:   aop = OP[14] ? ALU_ADD : ALU_SUB;
    default:  aop = u_alu;
    endcase
    case (u_as)
    AS_TV: as_v = TV; AS_X8: as_v = {{24{OP[7]}}, OP[7:0]};
    AS_Q: as_v = {28'd0, OP[11:9] == 3'd0, OP[11:9]};
    AS_SXTVZ: as_v = esz == 2'd1 ? sx16(TV[15:0]) : TV;
    AS_TR: as_v = TR; AS_TD: as_v = TD;
    default: as_v = psv;
    endcase
    case (u_ad)
    AD_TD: ad_v = TD; AD_ZERO: ad_v = 32'd0; AD_IRCW: ad_v = {16'd0, IRC};
    default: ad_v = pdv;
    endcase
    case (u_az) AZ_ESZ: azs = esz; AZ_FSZ: azs = f_sz; AZ_BYTE: azs = 2'd0; AZ_WORD: azs = 2'd1; default: azs = 2'd2; endcase
end
wire [36:0] alu_o = alu(aop, as_v, ad_v, azs, SR[4:0], 5'd0);
wire        bit_k_btst = (u_alu == ALU_BTST);
wire [32:0] bit_o = bitop(bit_k_btst ? 2'd0 : f_sz, ad_v, azs == 2'd2 ? TX[4:0] : {2'b00, TX[2:0]});
wire        is_bit = (u_alu == ALU_BTST || u_alu == ALU_FBIT);
wire [31:0] alu_r = is_bit ? bit_o[31:0] : alu_o[31:0];
wire [4:0]  alu_f = is_bit ? {SR[4:3], bit_o[32], SR[1:0]} : alu_o[36:32];

// ------------------------------------------------------------------ multiplication, CHK, division's tests
wire signed [16:0] mul_a = {OP[8] & TV[15], TV[15:0]};
wire signed [16:0] mul_b = {OP[8] & pdv[15], pdv[15:0]};
wire signed [33:0] mul_p = mul_a * mul_b;
wire [15:0] chk_d = pdv[15:0];
wire [15:0] chk_diff = TV[15:0] - chk_d;
wire        chk_gt = ($signed(chk_d) > $signed(TV[15:0])) || chk_diff[15];
wire        chk_neg = chk_d[15];
wire [31:0] dv_abs = pdv[31] ? -pdv : pdv;
wire [15:0] dv_dabs = TV[15] ? -TV[15:0] : TV[15:0];
wire        div_ov_n = !OP[8] ? (pdv[31:16] >= TV[15:0]) : (dv_abs[31:16] >= dv_dabs);
// DIV2 tests the overflow: worked out a clock before, in DIV1 (TV in, Dn's port the same)
reg         div_ov;
always @(posedge clk) div_ov <= div_ov_n;
wire [33:0] sh_reg = sh1(OP[4:3], OP[8], sh_v, sh_x, esz);
wire [33:0] sh_mem = sh1(OP[10:9], OP[8], TD, SR[4], 2'd1);
// DIVS's result
wire        dv_sg = dv_t[31] ^ dv_s[15];
wire [31:0] dv_qs = dv_sg ? -{16'd0, dv_q} : {16'd0, dv_q};
wire [31:0] dv_rs = dv_t[31] ? -{16'd0, dv_rem[15:0]} : {16'd0, dv_rem[15:0]};
wire        dv_sov = (!dv_sg && dv_q[15]) || (dv_sg && dv_q > 16'h8000);

// ------------------------------------------------------------------ the decoder: the first microword of the instruction in IR
localparam C_ALL = 12'b111111111111, C_DATA = 12'b111111111101, C_MEMALT = 12'b000111111100,
           C_DATAALT = 12'b000111111101, C_ALTER = 12'b000111111111, C_CONTROL = 12'b011111100100,
           C_DATANOI = 12'b011111111101;
function ok; input [3:0] k; input [11:0] cls; ok = (k == 4'd15) ? 1'b0 : cls[k]; endfunction
reg [UA-1:0] dent;
always @* begin : decode
    reg [2:0] m, r, dm, dr; reg [1:0] sz; reg [3:0] k, kd;
    m = IR[5:3]; r = IR[2:0]; dm = IR[8:6]; dr = IR[11:9]; sz = IR[7:6]; k = eak(m, r); kd = eak(dm, dr);
    dent = UA_ILL;
    case (IR[15:12])
    4'h0: if (IR[8]) begin
            if (m == 3'd1) dent = UA_MOVEP;
            else if (ok(k, sz == 2'd0 ? C_DATA : C_DATAALT)) dent = m == 3'd0 ? UA_BITD_R : k == 4'd11 ? UA_BITD_I : UA_BITD_M;
        end else if ((dr == 3'd0 || dr == 3'd1 || dr == 3'd5) && (IR[7:0] == 8'h3c || IR[7:0] == 8'h7c))
            dent = (IR[6] && !S) ? UA_PRIV : UA_ISR;
        else if (dr == 3'd4) begin
            if (ok(k, sz == 2'd0 ? C_DATANOI : C_DATAALT)) dent = m == 3'd0 ? UA_BITS_R : UA_BITS_M;
        end else if (dr != 3'd7 && sz != 2'd3 && ok(k, C_DATAALT)) dent = m == 3'd0 ? UA_IMM_R : UA_IMM_M;
    4'h1, 4'h2, 4'h3:
        if (ok(k, C_ALL) && !(IR[13:12] == 2'd1 && m == 3'd1)) begin
            if (dm == 3'd1) begin if (IR[13:12] != 2'd1) dent = UA_MOVEA; end
            else if (ok(kd, C_DATAALT)) case (dm)
                3'd0: dent = UA_MOVE_D;
                3'd2: dent = UA_MOVE_AI;
                3'd3: dent = UA_MOVE_PI;
                3'd4: dent = IR[13:12] == 2'd2 ? UA_MOVE_PDL : UA_MOVE_PD;
                3'd7: dent = dr == 3'd0 ? UA_MOVE_AW : UA_MOVE_AL;
                default: dent = UA_MOVE_EA;
                endcase
        end
    4'h4: if (dm == 3'd6) begin if (ok(k, C_DATA)) dent = UA_CHK; end
        else if (dm == 3'd7) begin if (ok(k, C_CONTROL)) dent = UA_LEA; end
        else case (IR[11:8])
        4'h0: if (ok(k, C_DATAALT)) dent = sz == 2'd3 ? (m == 3'd0 ? UA_MFSR_R : UA_MFSR_M) : (m == 3'd0 ? UA_UN_R : UA_UN_M);
        4'h2: if (sz != 2'd3 && ok(k, C_DATAALT)) dent = m == 3'd0 ? UA_UN_R : UA_UN_M;
        4'h4: if (sz == 2'd3) begin if (ok(k, C_DATA)) dent = UA_MTSR; end
              else if (ok(k, C_DATAALT)) dent = m == 3'd0 ? UA_UN_R : UA_UN_M;
        4'h6: if (sz == 2'd3) begin if (!S) dent = UA_PRIV; else if (ok(k, C_DATA)) dent = UA_MTSR; end
              else if (ok(k, C_DATAALT)) dent = m == 3'd0 ? UA_UN_R : UA_UN_M;
        4'h8: case (sz)
            2'd0: if (ok(k, C_DATAALT)) dent = m == 3'd0 ? UA_NBCD_R : UA_NBCD_M;
            2'd1: if (m == 3'd0) dent = UA_SWAP; else if (ok(k, C_CONTROL)) dent = UA_PEA;
            default: if (m == 3'd0) dent = sz == 2'd2 ? UA_EXTW : UA_EXTL;
                     else if (ok(k, 12'b000111110100)) dent = m == 3'd4 ? UA_MM_ST_PD : UA_MM_ST_EA;
            endcase
        4'ha: if (IR == 16'h4afc) dent = UA_ILL;
              else if (ok(k, C_DATAALT)) dent = sz == 2'd3 ? (m == 3'd0 ? UA_TAS_R : UA_TAS_M) : UA_TST;
        4'hc: if (IR[7] && ok(k, 12'b011111101100)) dent = m == 3'd3 ? UA_MM_LD_PI : UA_MM_LD_EA;
        4'he: if (IR[7:4] == 4'h4) dent = UA_TRAP;
            else if (IR[7:3] == 5'b01010) dent = UA_LINK;
            else if (IR[7:3] == 5'b01011) dent = UA_UNLK;
            else if (IR[7:4] == 4'h6) dent = !S ? UA_PRIV : IR[3] ? UA_USP_FROM : UA_USP_TO;
            else if (IR == 16'h4e70) dent = !S ? UA_PRIV : UA_RESET;
            else if (IR == 16'h4e71) dent = UA_PFEND;
            else if (IR == 16'h4e72) dent = !S ? UA_PRIV : UA_STOP;
            else if (IR == 16'h4e73) dent = !S ? UA_PRIV : UA_RTE;
            else if (IR == 16'h4e75) dent = UA_RTS;
            else if (IR == 16'h4e76) dent = UA_TRAPV;
            else if (IR == 16'h4e77) dent = UA_RTE;
            else if (IR[7] && ok(k, C_CONTROL)) case (k)
                4'd2: dent = IR[6] ? UA_JMP_AI : UA_JSR_AI;
                4'd5: dent = IR[6] ? UA_JMP_D16 : UA_JSR_D16;
                4'd6: dent = IR[6] ? UA_JMP_D8X : UA_JSR_D8X;
                4'd7: dent = IR[6] ? UA_JMP_AW : UA_JSR_AW;
                4'd8: dent = IR[6] ? UA_JMP_AL : UA_JSR_AL;
                4'd9: dent = IR[6] ? UA_JMP_PC16 : UA_JSR_PC16;
                default: dent = IR[6] ? UA_JMP_PCX : UA_JSR_PCX;
                endcase
        default: dent = UA_ILL;
        endcase
    4'h5: if (sz == 2'd3) begin
            if (m == 3'd1) dent = UA_DB;
            else if (ok(k, C_DATAALT)) dent = m == 3'd0 ? UA_SCC_R : UA_SCC_M;
        end else if (ok(k, C_ALTER) && !(m == 3'd1 && sz == 2'd0))
            dent = m == 3'd1 ? UA_AQ_A : m == 3'd0 ? UA_AQ_D : UA_AQ_M;
    4'h6: dent = IR[11:8] == 4'd1 ? (IR[7:0] == 8'd0 ? UA_BSRW : UA_BSRB) : (IR[7:0] == 8'd0 ? UA_BCCW : UA_BCCB);
    4'h7: if (!IR[8]) dent = UA_MOVEQ;
    4'ha: dent = UA_LINEA;
    4'hf: dent = UA_LINEF;
    4'hb: if (dm == 3'd3 || dm == 3'd7) begin if (ok(k, C_ALL)) dent = UA_CMPA; end
        else if (!dm[2]) begin if (ok(k, C_ALL) && !(sz == 2'd0 && m == 3'd1)) dent = UA_CMP; end
        else if (m == 3'd1) dent = UA_CMPM;
        else if (ok(k, C_DATAALT)) dent = m == 3'd0 ? UA_EOR_R : UA_EOR_M;
    4'he: if (sz == 2'd3) begin if (!IR[11] && ok(k, C_MEMALT)) dent = UA_SHM; end
        else dent = UA_SHR;
    default: begin   // 8 9 C D
        if (IR[15:12] == 4'hc && (dm == 3'd3 || dm == 3'd7)) begin if (ok(k, C_DATA)) dent = UA_MUL; end
        else if (IR[15:12] == 4'hc && dm == 3'd4 && m < 3'd2) dent = IR[3] ? UA_XM_BCD : UA_XR_BCD;
        else if (IR[15:12] == 4'hc && dm == 3'd5 && m < 3'd2) dent = m == 3'd0 ? UA_EXG_DD : UA_EXG_AA;
        else if (IR[15:12] == 4'hc && dm == 3'd6 && m == 3'd1) dent = UA_EXG_DA;
        else if (IR[15:12] == 4'hc && dm >= 3'd4 && m < 3'd2) dent = UA_ILL;
        else if (IR[15:12] == 4'h8 && (dm == 3'd3 || dm == 3'd7)) begin if (ok(k, C_DATA)) dent = UA_DIV; end
        else if (IR[15:12] == 4'h8 && dm == 3'd4 && m < 3'd2) dent = IR[3] ? UA_XM_BCD : UA_XR_BCD;
        else if (IR[15:12] == 4'h8 && dm >= 3'd4 && m < 3'd2) dent = UA_ILL;
        else if (IR[15:12] != 4'h8 && dm >= 3'd4 && dm <= 3'd6 && m < 3'd2) dent = IR[3] ? UA_XM_X : UA_XR_X;
        else if (IR[15:12] != 4'h8 && (dm == 3'd3 || dm == 3'd7)) begin if (ok(k, C_ALL)) dent = UA_ADDA; end
        else if (!dm[2]) begin
            if (ok(k, (IR[15:12] == 4'h8 || IR[15:12] == 4'hc) ? C_DATA : C_ALL) && !(sz == 2'd0 && m == 3'd1)) dent = UA_AR;
        end else if (ok(k, C_MEMALT)) dent = UA_ARM;
    end
    endcase
end

// ------------------------------------------------------------------ the microword's values
reg  csv;
always @* begin
    case (u_cs)
    CS_SZL: csv = esz == 2'd2;            CS_SZFL: csv = f_sz == 2'd2;
    CS_CC: csv = cc_true;                 CS_V: csv = SR[1];
    CS_LISTZ: csv = LIST == 16'd0;        CS_LNEXTZ: csv = (LIST & ~(16'd1 << IDX)) == 16'd0;
    CS_CNT1: csv = CNT == 8'd1;           CS_OP7: csv = OP[7];
    CS_FM0: csv = f_mode == 3'd0;         CS_SRCREG: csv = srcreg;
    CS_ABS: csv = f_mode == 3'd7 && f_reg[2:1] == 2'b00;
    CS_CMPI: csv = f_dreg == 3'd6;        CS_FSZ0: csv = f_sz == 2'd0;
    CS_DIVZ: csv = TV[15:0] == 16'd0;     CS_DIVOV: csv = div_ov;
    CS_DIVDONE: csv = dv_st == 2'd2;      CS_SHDONE: csv = sh_cnt == 8'd0;
    CS_DNRW0: csv = aval[15:0] == 16'd0;
    default: csv = 1'b0;
    endcase
end
reg [3:0] disp;
always @* begin
    case (u_ds)
    DS_ESZ: disp = {2'b00, esz};
    DS_EAKS: disp = eak(f_mode, f_reg);
    DS_EAKD: disp = eak(f_dmode, f_dreg);
    DS_EAKE: disp = eak(em, er);
    DS_CHK: disp = chk_gt ? 4'd1 : chk_neg ? 4'd2 : 4'd0;
    default: disp = 4'd0;
    endcase
end
// the idle clocks
reg [7:0] ncount;
always @* begin
    case (u_ns)
    NS_K: ncount = u_n;
    NS_CNT: ncount = CNT;
    NS_L2: ncount = esz == 2'd2 ? 8'd2 : 8'd0;
    NS_L4: ncount = esz == 2'd2 ? 8'd4 : 8'd0;
    NS_IMML: ncount = esz == 2'd2 ? (f_dreg == 3'd6 ? 8'd2 : 8'd4) : 8'd0;
    NS_BITR: ncount = f_sz == 2'd0 ? 8'd2 : f_sz == 2'd2 ? (TX[4] ? 8'd6 : 8'd4) : (TX[4] ? 8'd4 : 8'd2);
    NS_ARL: ncount = esz == 2'd2 ? (srcreg ? 8'd4 : 8'd2) : 8'd0;
    NS_ADDA: ncount = (esz == 2'd1 || srcreg) ? 8'd4 : 8'd2;
    NS_LEA: ncount = (f_mode == 3'd6 || (f_mode == 3'd7 && f_reg == 3'd3)) ? 8'd2 : 8'd0;
    NS_SCC: ncount = TR[0] ? 8'd2 : 8'd0;
    NS_BCC: ncount = cc_true ? 8'd2 : 8'd4;
    NS_XR: ncount = (OP[15:12] == 4'h8 || OP[15:12] == 4'hc) ? 8'd2 : esz == 2'd2 ? 8'd4 : 8'd0;
    NS_SHIFT: ncount = (esz == 2'd2 ? 8'd4 : 8'd2) + {CNT[6:0], 1'b0};
    NS_MUL: ncount = 8'd34 + {CNT[6:0], 1'b0};
    NS_DIV0: ncount = !OP[8] ? 8'd6 : (div_ov && pdv[31]) ? 8'd14 : 8'd12;
    default: ncount = !OP[8] ? {dv_mc[6:0], 1'b0} - 8'd10 : {dv_mc[6:0], 1'b0} - 8'd16;   // NS_DIVR
    endcase
end
// the address of the event, and its kind
reg [31:0] pav; reg [2:0] pfc;
always @* begin
    case (u_pa)
    PA_AU: pav = AU; PA_TEA: pav = TEA; PA_TEAP2, PA_TEAM2: pav = tea2; PA_TX: pav = TX; PA_AV: pav = aval;
    PA_ADD: pav = add; PA_VEC0: pav = {22'd0, VEC, 2'b00}; PA_VEC2: pav = {22'd0, VEC, 2'b10};
    default: pav = {8'hff, 20'hfffff, CNT[2:0], 1'b1};   // PA_IACK
    endcase
    case (u_fc) FC_P: pfc = FCP; FC_D: pfc = FCD; FC_E: pfc = efc; FC_SP: pfc = FCV_SP; default: pfc = FCV_SD; endcase
end
wire is_rd = u_post == POST_RD16 || u_post == POST_RD8 || u_post == POST_RDSZ || u_post == POST_EXT || u_post == POST_PF;
wire is_wordpost = u_post == POST_RD16 || u_post == POST_WR16 || ((u_post == POST_RDSZ || u_post == POST_WRSZ) && esz != 2'd0);
wire is_bytepost = u_post == POST_RD8 || u_post == POST_WR8 || ((u_post == POST_RDSZ || u_post == POST_WRSZ) && esz == 2'd0);
wire idle_zero = u_post == POST_IDLE && ncount == 8'd0;
wire posting = u_post != POST_NONE && !(u_bonly && csv) && !idle_zero && !u_dec && !u_hlt;
wire stall = (u_wt && !d_ok) || (posting && !q_free);
wire exec = !stall && !berr_pend && !rst && !u_dec && !u_hlt;
wire ae_hit = exec && posting && is_wordpost && pav[0];
reg [15:0] wdv;
always @* begin
    case (u_wdat)
    WDAT_TRL: wdv = TR[15:0]; WDAT_TRH: wdv = TR[31:16]; WDAT_TRB: wdv = {TR[7:0], TR[7:0]};
    WDAT_TXL: wdv = TX[15:0]; WDAT_TXH: wdv = TX[31:16]; WDAT_TPCL: wdv = TPC[15:0]; WDAT_TPCH: wdv = TPC[31:16];
    WDAT_OLDSR: wdv = OLDSR; WDAT_IRS: wdv = IRS; WDAT_AEAL: wdv = ae_a[15:0]; WDAT_AEAH: wdv = ae_a[31:16];
    WDAT_TDL: wdv = TD[15:0]; WDAT_SRW: wdv = SR;
    WDAT_MPB: begin wdv[7:0] = pdv >> {CNT[2:0] - 3'd1, 3'b000}; wdv[15:8] = wdv[7:0]; end
    WDAT_PSL: wdv = psv[15:0]; WDAT_PSSZ: wdv = esz == 2'd2 ? psv[31:16] : psv[15:0];
    default: wdv = esz == 2'd0 ? {TV[7:0], TV[7:0]} : esz == 2'd1 ? TV[15:0] : TV[31:16];   // WDAT_TVSZ
    endcase
end
// the register file's write
reg [3:0] w_i; reg [31:0] w_v; reg w_ok;
always @* begin
    case (u_rw)
    RW_DNR: w_i = {1'b0, f_reg}; RW_DND: w_i = {1'b0, f_dreg}; RW_ANR: w_i = {1'b1, f_reg}; RW_AND: w_i = {1'b1, f_dreg};
    RW_ANE: w_i = {1'b1, er}; RW_SP: w_i = 4'd15; default: w_i = IDX;
    endcase
    case (u_rs)
    RS_ADD: w_v = add; RS_AV: w_v = aval; RS_TV: w_v = TV; RS_TX: w_v = TX; RS_TR: w_v = TR; RS_TEA: w_v = TEA; RS_OSP: w_v = OSP;
    RS_ALU: w_v = dmerge(pdv, alu_r, azs);
    RS_MRGTR: w_v = dmerge(pdv, TR, esz);
    RS_MRGTVW: w_v = dmerge(pdv, TV, 2'd1);
    RS_MRGSR: w_v = dmerge(pdv, {16'd0, SR}, 2'd1);
    RS_MMV: w_v = esz == 2'd2 ? TV : sx16(TV[15:0]);
    RS_MOVEP: w_v = OP[6] ? TD : {pdv[31:16], TD[15:0]};
    RS_SH: w_v = dmerge(pdv, sh_v, esz);
    default: w_v = !OP[8] ? {dv_rem[15:0], dv_q} : {dv_rs[15:0], dv_qs[15:0]};   // RS_DIV
    endcase
    case (u_rwc)
    RWC_AL: w_ok = 1'b1;
    RWC_NAE: w_ok = !ae_hit;
    RWC_OAE: w_ok = ae_hit;
    RWC_NLA: w_ok = !(esz == 2'd2 && aval[0]);
    RWC_NCMPI: w_ok = f_dreg != 3'd6;
    RWC_FM3: w_ok = f_mode == 3'd3;
    RWC_L: w_ok = esz == 2'd2;
    RWC_CMPM: w_ok = esz != 2'd2 || ae_hit;
    default: w_ok = !(OP[8] && dv_sov);    // RWC_NDIVF
    endcase
end
// the next microword
wire irq = ipl > SR[10:8] || (ipl == 3'd7 && last_ipl != 3'd7);
always @* begin
    if (rst) unext = UA_RST;
    else if (berr_pend) unext = group0 ? UA_HALT : UA_AE0;
    else if (u_dec) begin
        if (!q_free) unext = upc;
        else if (trace_pend && (run || step)) unext = UA_TRACE;
        else if (irq && (run || step || stopped)) unext = UA_IRQ;
        else if (stopped) unext = upc;
        else if (run || step) unext = dent;
        else unext = upc;
    end
    else if (u_hlt || stall) unext = upc;
    else if (ae_hit) unext = group0 ? UA_HALT : UA_AE0;
    else if (csv) unext = u_nb;
    else if (u_ret) unext = rs0;
    else unext = u_na | {{(UA - 4){1'b0}}, disp};
end

// ------------------------------------------------------------------ the clocked part
integer pinc, pdec;
reg [15:0] t16;
reg [4:0]  t5;
integer    ti;
reg [31:0] t32, t32b;

task set_sr; input [15:0] v;
    begin
        SR <= v & 16'ha71f;
        if (v[13] != SR[13]) begin SP <= OSP; OSP <= SP; end
    end
endtask

always @(posedge clk) begin
    pinc = 0; pdec = 0;
    ev_start <= 1'b0; ev_end <= 1'b0; reset_out <= 1'b0; boundary <= 1'b0;
    if (rst) begin
        cur_v <= 1'b0; nxt_v <= 1'b0; pending <= 3'd0; berr_pend <= 1'b0;
        SR <= 16'h2700; halted <= 1'b0; stopped <= 1'b0; trace_pend <= 1'b0; tracing <= 1'b0; group0 <= 1'b0;
        last_ipl <= 3'd0; dv_st <= 2'd0; sh_cnt <= 8'd0;
    end else begin
        // ---------------------------------------------------------- between instructions, and a halt
        if (berr_pend) begin
            berr_pend <= 1'b0;
            ae_a <= be_a; ae_rw <= be_rw; ae_fc <= be_fc; ae_vec <= 8'd2;
        end else if (u_dec && q_free) begin
            if (trace_pend && (run || step)) begin
                boundary <= 1'b1; trace_pend <= 1'b0; stopped <= 1'b0; tracing <= 1'b0;
            end else if (irq && (run || step || stopped)) begin
                boundary <= 1'b1; last_ipl <= ipl; ipl_l <= ipl; tracing <= 1'b0;
            end else if (stopped) begin
                last_ipl <= ipl;
                if (run) begin
                    boundary <= 1'b1;
                    nxt_v <= 1'b1; nxt_k <= K_IDLE; nxt_n <= 8'd4; nxt_dst <= RD_NONE;
                end
            end else if (run || step) begin
                boundary <= 1'b1; last_ipl <= ipl;
                OP <= IR; PCF <= aum2; tracing <= SR[15];
            end
        end else if (u_hlt) begin
            halted <= 1'b1;
            if (q_free && run) begin
                boundary <= 1'b1;
                nxt_v <= 1'b1; nxt_k <= K_IDLE; nxt_n <= 8'd4; nxt_dst <= RD_NONE;
            end
        end

        // ---------------------------------------------------------- the microword
        if (exec) begin
            // the bus event
            if (posting) begin
                nxt_v <= 1'b1; nxt_fc <= pfc; nxt_w <= wdv; nxt_n <= ncount;
                if (ae_hit) begin
                    nxt_k <= is_rd ? K_AER : K_AEW; nxt_a <= pav; nxt_u <= 1'b1; nxt_l <= 1'b1; nxt_dst <= RD_NONE;
                    ae_a <= pav; ae_rw <= is_rd; ae_fc <= pfc; ae_vec <= 8'd3;
                end else begin
                    nxt_a <= pav;
                    nxt_u <= is_bytepost ? !pav[0] : 1'b1;
                    nxt_l <= is_bytepost ? pav[0] : 1'b1;
                    if (u_post == POST_IDLE) nxt_k <= K_IDLE;
                    else if (u_post == POST_IACK) begin nxt_k <= K_IACK; nxt_fc <= 3'd7; end
                    else if (is_rd) nxt_k <= K_RD;
                    else nxt_k <= K_WR;
                    if (u_post == POST_RDSZ || u_rd == RD_RDSZV)
                        nxt_dst <= esz == 2'd0 ? RD_TVB : esz == 2'd1 ? RD_TVW : RD_TVH;
                    else nxt_dst <= u_rd;
                    if (is_rd || u_post == POST_IACK) pinc = pinc + 1;
                    if (u_post == POST_PF) begin IR <= IRC; PCF <= AU; end
                    if (u_au == AU_PAP2) AU <= pav + 32'd2;
                end
            end
            // the register file
            if (u_rw != RW_NONE && w_ok) begin
                if (w_i == 4'd15) SP <= w_v; else RF[w_i] <= w_v;
            end
            if (u_osp) OSP <= aval;
            // temporaries
            case (u_tea)
            TEA_ADD: TEA <= add; TEA_AV: TEA <= aval; TEA_HIIRC: TEA[31:16] <= IRC; TEA_LOIRC: TEA[15:0] <= IRC;
            TEA_TXIRC: TEA <= {TX[31:16], IRC};
            default: ;
            endcase
            case (u_tx)
            TX_ADD: TX <= add; TX_AV: TX <= aval; TX_TPC: TX <= TPC; TX_TEA: TX <= TEA; TX_TD: TX <= TD; TX_PS: TX <= psv;
            TX_IRCB: TX <= {24'd0, IRC[7:0]}; TX_HIIRC: TX[31:16] <= IRC; TX_TVIRC: TX <= {TX[31:16], IRC};
            TX_AU: TX <= AU; TX_AUM2: TX <= aum2;
            default: ;
            endcase
            case (u_tv)
            TV_AV: TV <= aval;
            TV_IMM: if (esz == 2'd2) TV[31:16] <= IRC; else TV <= esz == 2'd0 ? {24'd0, IRC[7:0]} : {16'd0, IRC};
            TV_LOIRC: TV[15:0] <= IRC; TV_HIIRC: TV[31:16] <= IRC; TV_IRCW: TV <= {16'd0, IRC};
            TV_SX16IRC: TV <= sx16(IRC); TV_Q: TV <= {28'd0, OP[11:9] == 3'd0, OP[11:9]}; TV_ADDW: TV <= {16'd0, add[15:0]};
            default: ;
            endcase
            case (u_td)
            TD_ZERO: TD <= 32'd0; TD_STAT: TD <= {16'd0, IR[15:5], ae_rw, 1'b0, ae_fc}; TD_ADD: TD <= add; TD_DNR: TD <= pdv;
            default: ;
            endcase
            case (u_tr)
            TR_ALU: TR <= alu_r; TR_TV: TR <= TV; TR_SRW: TR <= {16'd0, SR}; TR_MUL: TR <= mul_p[31:0];
            TR_SHM: TR <= {16'd0, sh_mem[15:0]}; TR_CCFF: TR <= cc_true ? 32'hff : 32'h0; TR_PS: TR <= psv;
            default: ;
            endcase
            case (u_pcf)
            PCF_AU: PCF <= AU; PCF_AUM2: PCF <= aum2; PCF_P2: PCF <= PCF + 32'd2; PCF_P4: PCF <= PCF + 32'd4;
            PCF_P2NL: if (esz != 2'd2) PCF <= PCF + 32'd2;
            PCF_P24: PCF <= PCF + (esz == 2'd2 ? 32'd4 : 32'd2);
            PCF_TPC: PCF <= TPC; PCF_TD: PCF <= TD; PCF_PAP2: PCF <= pav + 32'd2;
            default: ;
            endcase
            case (u_tpc)
            TPC_AU: TPC <= AU; TPC_AUM2: TPC <= aum2; TPC_PCF: TPC <= PCF; TPC_ADD: TPC <= add;
            TPC_IRQ: TPC <= stopped ? AU : add;
            default: ;
            endcase
            if (u_oldsr) OLDSR <= SR;
            if (u_irs) IRS <= IR;
            if (u_ir) IR <= IRC;
            if (u_irc) IRC <= NIRC;
            if (u_g0 == G0_SET) group0 <= 1'b1; else if (u_g0 == G0_CLR) group0 <= 1'b0;
            if (u_trc) tracing <= 1'b0;
            if (u_stp) stopped <= 1'b1;
            if (u_stc) stopped <= 1'b0;
            if (u_rsto) reset_out <= 1'b1;
            if (u_endi && tracing) trace_pend <= 1'b1;
            case (u_ea) EA_SRC: begin em <= f_mode; er <= f_reg; end EA_DST: begin em <= f_dmode; er <= f_dreg; end default: ; endcase
            case (u_sz)
            SZ_FSZ: esz <= f_sz; SZ_MOVE: esz <= OP[13:12] == 2'd1 ? 2'd0 : OP[13:12] == 2'd3 ? 2'd1 : 2'd2;
            SZ_BYTE: esz <= 2'd0; SZ_WORD: esz <= 2'd1; SZ_LONG: esz <= 2'd2; SZ_MM: esz <= OP[6] ? 2'd2 : 2'd1;
            SZ_DMODE: esz <= f_dmode == 3'd3 ? 2'd1 : 2'd2;
            default: ;
            endcase
            case (u_efc) EFC_FCD: efc <= FCD; EFC_FCOFS: efc <= fc_of(f_mode, f_reg, S); EFC_FCOFE: efc <= fc_of(em, er, S); default: ; endcase
            case (u_cnt)
            CNT_K: CNT <= u_k; CNT_DEC: CNT <= CNT - 8'd1; CNT_IPL: CNT <= {5'd0, ipl_l};
            CNT_MOVEP: CNT <= OP[6] ? 8'd4 : 8'd2;
            CNT_SHC: CNT <= OP[5] ? {2'd0, pdv[5:0]} : (f_dreg == 3'd0 ? 8'd8 : {5'd0, f_dreg});
            CNT_MULPOP: CNT <= {3'd0, OP[8] ? popcount16(TV[15:0] ^ {TV[14:0], 1'b0}) : popcount16(TV[15:0])};
            default: ;
            endcase
            case (u_vec) VEC_K: VEC <= u_kv; VEC_TRAP: VEC <= 8'd32 + {4'd0, OP[3:0]}; VEC_AEV: VEC <= ae_vec; default: ; endcase
            case (u_list)
            LIST_IRC: begin LIST <= IRC; low_r <= lowest(IRC); end
            LIST_CLRIDX: begin LIST <= LIST & ~(16'd1 << IDX); low_r <= list_next; end
            LIST_CLRLOW: begin LIST <= LIST & ~(16'd1 << low_r); low_r <= lowest(LIST & ~(16'd1 << low_r)); end
            default: ;
            endcase
            case (u_idx) IDX_LOW: IDX <= list_low; IDX_NEXT: IDX <= list_next; default: ; endcase
            // the status register
            case (u_sr)
            SR_SETS: set_sr((SR | 16'h2000) & 16'h7fff);
            SR_IRQ: set_sr(((SR | 16'h2000) & 16'h78ff) | {5'd0, ipl_l, 8'd0});
            SR_ISR: begin
                t16 = OP[6] ? SR : {8'd0, SR[7:0]};
                case (f_dreg) 3'd0: t16 = t16 | TV[15:0]; 3'd1: t16 = t16 & TV[15:0]; default: t16 = t16 ^ TV[15:0]; endcase
                if (OP[6]) set_sr(t16); else SR[4:0] <= t16[4:0];
            end
            SR_MT: if (OP[9]) set_sr(TV[15:0]); else SR[4:0] <= TV[4:0];
            SR_RTX: if (OP[2:0] == 3'b111) SR[4:0] <= TD[4:0]; else if (OP[2:0] == 3'b011) set_sr(TD[15:0]);
            SR_IRC: set_sr(IRC);
            default: ;
            endcase
            if (!(u_ccnae && ae_hit)) case (u_cc)
            CC_ALU: SR[4:0] <= alu_f;
            CC_ALUG: if (!(esz == 2'd2 && TEA[0])) SR[4:0] <= alu_f;
            CC_MVBLK: if (esz == 2'd2) begin
                if (srcmem) SR[4:0] <= tst(TV, (f_dmode == 3'd2 || f_dmode == 3'd3 || (f_dmode == 3'd7 && f_dreg == 3'd1)) ? 2'd1 : 2'd2, SR[4]);
                else if (f_dmode == 3'd5 || f_dmode == 3'd6) begin t5 = tst(TV, 2'd2, SR[4]); SR[3:2] <= t5[3:2]; end
                else if (f_dmode >= 3'd4) SR[4:0] <= tst(TV, 2'd2, SR[4]);
            end
            CC_MVAI: if (esz != 2'd2 || !aval[0]) SR[4:0] <= tst(TV, esz, SR[4]);
                     else if (srcmem) SR[4:0] <= tst(TV, 2'd1, SR[4]);
            CC_CHK: SR[3:0] <= {chk_gt ? chk_d[15] : chk_neg, chk_d == 16'd0, 2'b00};
            CC_DIVZ: SR[1:0] <= 2'b00;
            CC_DIVOV: SR[3:0] <= 4'b1010;
            CC_DIVF: if (!OP[8]) SR[3:0] <= {dv_q[15], dv_q == 16'd0, 2'b00};
                     else if (dv_sov) SR[3:0] <= 4'b1010;
                     else SR[3:0] <= {dv_qs[15], dv_qs[15:0] == 16'd0, 2'b00};
            CC_SHR: begin
                t16 = SR;
                t16[3] = |(sh_v & msb(esz)); t16[2] = (sh_v & mask(esz)) == 32'd0; t16[1] = sh_vf;
                if (sh_cz) begin t16[0] = (OP[4:3] == 2'd2) ? SR[4] : 1'b0; t16[1] = 1'b0; end
                else begin
                    t16[0] = sh_c;
                    if (OP[4:3] != 2'd3) t16[4] = (OP[4:3] == 2'd2) ? sh_x : sh_c;
                end
                SR[4:0] <= t16[4:0];
            end
            CC_SHM: begin
                t16 = SR;
                t16[0] = sh_mem[33];
                if (OP[10:9] != 2'd3) t16[4] = sh_mem[33];
                t16[1] = sh_mem[32];
                t16[3] = sh_mem[15]; t16[2] = sh_mem[15:0] == 16'd0;
                SR[4:0] <= t16[4:0];
            end
            default: ;
            endcase
            // the units
            if (u_unit == UNIT_DIVGO && !div_ov) begin
                dv_st <= 2'd1; dv_i <= 5'd0; dv_q <= 16'd0; dv_t <= pdv; dv_s <= TV[15:0];
                if (!OP[8]) begin dv_hd <= {TV[15:0], 16'd0}; dv_mc <= 8'd38; dv_rem <= {1'b0, pdv[31:16]}; dv_n <= pdv[15:0]; end
                else begin dv_hd <= {16'd0, dv_dabs}; dv_rem <= {1'b0, dv_abs[31:16]}; dv_n <= dv_abs[15:0]; end
            end
            if (u_unit == UNIT_SHGO) begin
                sh_v <= psv & mask(esz); sh_c <= 1'b0; sh_vf <= 1'b0; sh_x <= SR[4]; sh_cnt <= CNT;
                sh_cz <= OP[5] && CNT == 8'd0;
            end
            // the return stack
            if (!ae_hit) begin
                if (u_call || (u_callb && csv)) begin rs0 <= u_rt; rs1 <= rs0; rs2 <= rs1; end
                else if (u_ret && !csv) begin rs0 <= rs1; rs1 <= rs2; end
            end
        end

        // ---------------------------------------------------------- division: one step per CLK
        if (dv_st == 2'd1) begin
            if (!OP[8]) begin
                if (dv_i < 5'd15) begin
                    t32 = dv_t; t32b = dv_t << 1;
                    if (t32[31]) t32b = t32b - dv_hd;
                    else if (t32b >= dv_hd) begin t32b = t32b - dv_hd; dv_mc <= dv_mc + 8'd1; end
                    else dv_mc <= dv_mc + 8'd2;
                    dv_t <= t32b;
                end
            end
            if (dv_i < 5'd16) begin
                t32 = {14'd0, dv_rem, dv_n[15]};
                if (t32[16:0] >= {1'b0, OP[8] ? dv_hd[15:0] : dv_s}) begin
                    dv_rem <= t32[16:0] - {1'b0, OP[8] ? dv_hd[15:0] : dv_s}; dv_q <= {dv_q[14:0], 1'b1};
                end else begin dv_rem <= t32[16:0]; dv_q <= {dv_q[14:0], 1'b0}; end
                dv_n <= {dv_n[14:0], 1'b0};
                dv_i <= dv_i + 5'd1;
            end else begin
                if (OP[8]) begin
                    ti = 6 + (dv_t[31] ? 1 : 0) + 55;
                    if (!dv_s[15]) ti = dv_t[31] ? ti + 1 : ti - 1;
                    ti = ti + 15 - popcount16({dv_q[15:1], 1'b0});
                    dv_mc <= ti[7:0];
                end
                dv_st <= 2'd2;
            end
        end
        // ---------------------------------------------------------- shifts: one step per CLK
        if (sh_cnt != 8'd0 && !(exec && u_unit == UNIT_SHGO)) begin
            sh_v <= sh_reg[31:0]; sh_c <= sh_reg[33]; if (sh_reg[32]) sh_vf <= 1'b1;
            if (OP[4:3] == 2'd2) sh_x <= sh_reg[33];
            sh_cnt <= sh_cnt - 8'd1;
        end

        // ---------------------------------------------------------- the bus unit
        if (ce) begin
            if (cur_v) begin
                if (cur_k == K_RD || cur_k == K_WR || cur_k == K_IACK) begin
                    if (cur_cnt == 9'd2) begin
                        if (bus_rdy) begin
                            cur_cnt <= 9'd3;
                            if (cur_k != K_WR) begin
                                pdec = pdec + 1;
                                case (cur_dst)
                                RD_IRC:  IRC <= bus_din;
                                RD_NIRC: NIRC <= bus_din;
                                RD_VEC:  VEC <= bus_avec ? (8'd24 + {5'd0, CNT[2:0]}) : bus_din[7:0];
                                RD_TVW:  TV <= {16'd0, bus_din};
                                RD_TVH:  TV[31:16] <= bus_din;
                                RD_TVL:  TV[15:0] <= bus_din;
                                RD_TVB:  TV <= {24'd0, cur_u ? bus_din[15:8] : bus_din[7:0]};
                                RD_TDW:  TD <= {16'd0, bus_din};
                                RD_TDH:  TD[31:16] <= bus_din;
                                RD_TDL:  TD[15:0] <= bus_din;
                                RD_TDB:  TD <= {24'd0, cur_u ? bus_din[15:8] : bus_din[7:0]};
                                RD_TDSB: TD <= {TD[23:0], cur_u ? bus_din[15:8] : bus_din[7:0]};
                                RD_TXH:  TX[31:16] <= bus_din;
                                RD_TXL:  TX[15:0] <= bus_din;
                                default: ;
                                endcase
                            end
                            if (bus_berr) begin
                                berr_pend <= 1'b1; be_a <= cur_a; be_rw <= cur_k != K_WR; be_fc <= cur_fc;
                                if (nxt_v && (nxt_k == K_RD || nxt_k == K_IACK)) pdec = pdec + 1;
                                nxt_v <= 1'b0;
                            end
                        end
                    end else cur_cnt <= cur_cnt + 9'd1;
                end else cur_cnt <= cur_cnt + 9'd1;
            end
            if (!cur_v || ((cur_k == K_IDLE) ? (cur_cnt + 9'd1 >= {1'b0, cur_n}) : (cur_cnt == 9'd3))) begin
                if (cur_v) ev_end <= 1'b1;
                if (nxt_v && !(bus_berr && cur_v && cur_cnt == 9'd2)) begin
                    cur_v <= 1'b1; cur_k <= nxt_k; cur_a <= nxt_a; cur_fc <= nxt_fc; cur_u <= nxt_u; cur_l <= nxt_l;
                    cur_w <= nxt_w; cur_dst <= nxt_dst; cur_n <= nxt_n; cur_cnt <= 9'd0;
                    nxt_v <= 1'b0;
                    ev_start <= 1'b1;
                end else cur_v <= 1'b0;
            end
        end
        pending <= pending + pinc[2:0] - pdec[2:0];
    end
end

endmodule

`default_nettype wire
