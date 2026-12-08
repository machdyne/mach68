/*
 * Zeitlos SOC
 * Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
 *
 * Redistribution and use in source, binary or physical forms, with or
 * without modification, is permitted provided that the following
 * condition is met:
 *
 * * Redistributions of source code must retain the above copyright
 *   notice, this list of conditions and the following disclaimer.
 *
 * THIS HARDWARE, SOFTWARE, DATA AND/OR DOCUMENTATION ("THE ASSETS") IS
 * PROVIDED "AS IS" WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED,
 * INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT
 * SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM,
 * DAMAGES OR OTHER LIABILITY ARISING FROM, OUT OF OR IN CONNECTION
 * WITH THE ASSETS OR THE USE OR OTHER DEALINGS IN THE ASSETS. USE AT
 * YOUR OWN RISK.
 *
 */

/*
 * zeitlos32_cexp -- a compressed instruction (RV32C) as the 32 bit
 * instruction it stands for. Combinational. For zeitlos32's
 * ENABLE_COMPRESSED.
 *
 * Adapted from Kakao's kakao64_cexp.v (RV64C, commit 030a634): the
 * RV64-only forms (c.ld, c.sd, c.ldsp, c.sdsp, c.addiw, c.addw,
 * c.subw) give way to RV32's c.jal; the floating-point loads and
 * stores have no meaning on an RV32IM core and are illegal; a shift
 * amount with bit 5 set is reserved in RV32C and is illegal.
 *
 * What has no 32 bit form comes out as 32'd0, which zeitlos32_decode
 * calls illegal (its low bits are not 2'b11): the all-zero parcel,
 * the reserved encodings, and the floating-point forms. HINTs (c.nop
 * with an immediate, c.li / c.lui / c.mv / c.add / c.slli to x0, and
 * the like) expand to their 32-bit forms, which write x0 and do
 * nothing, as the specification has them.
 *
 * Sources: The RISC-V Instruction Set Manual, Volume I, the "C"
 * standard extension (the RVC opcode map and the expansions).
 */

module zeitlos32_cexp (
	input      [15:0] c,
	output reg [31:0] i
);

	wire [4:0] rd   = c[11:7];				// also rs1
	wire [4:0] rs2  = c[6:2];
	wire [4:0] rdp  = { 2'b01, c[4:2] };		// x8..x15
	wire [4:0] rs1p = { 2'b01, c[9:7] };

	// the immediates, as the 32 bit forms want them
	wire [11:0] i_addi4  = { 2'b00, c[10:7], c[12:11], c[5], c[6], 2'b00 };
	wire [11:0] i_lw     = { 5'd0, c[5], c[12:10], c[6], 2'b00 };
	wire [11:0] i_imm    = { {7{c[12]}}, c[6:2] };
	wire [11:0] i_16sp   = { {3{c[12]}}, c[4:3], c[5], c[2], c[6], 4'b0000 };
	wire [19:0] i_lui    = { {15{c[12]}}, c[6:2] };
	wire [11:0] i_lwsp   = { 4'd0, c[3:2], c[12], c[6:4], 2'b00 };
	wire [11:0] i_swsp   = { 4'd0, c[8:7], c[12:9], 2'b00 };
	wire  [4:0] shamt    = c[6:2];				// c[12], shamt[5], must be 0 on RV32
	// c.j, c.jal: offset[11|4|9:8|10|6|7|3:1|5] in c[12:2]
	wire [20:0] j_off    = { {10{c[12]}}, c[8], c[10:9], c[6], c[7], c[2], c[11], c[5:3], 1'b0 };
	// c.beqz, c.bnez: offset[8|4:3] in c[12:10], [7:6|2:1|5] in c[6:2]
	wire [12:0] b_off    = { {5{c[12]}}, c[6:5], c[2], c[11:10], c[4:3], 1'b0 };

	wire [31:0] j_imm = { j_off[20], j_off[10:1], j_off[11], j_off[19:12] };

	always @* begin
		i = 32'd0;
		case ({ c[1:0], c[15:13] })
			// ---- quadrant 0 ----
			5'b00_000:							// c.addi4spn (nzuimm 0: reserved, and the all-zero parcel)
				if (c[12:5] != 8'd0) i = { i_addi4, 5'd2, 3'b000, rdp, 7'b0010011 };
			5'b00_010: i = { i_lw, rs1p, 3'b010, rdp, 7'b0000011 };				// c.lw
			5'b00_110: i = { i_lw[11:5], rdp, rs1p, 3'b010, i_lw[4:0], 7'b0100011 };	// c.sw
			// (001 c.fld, 011 c.flw, 101 c.fsd, 111 c.fsw: no F or D; 100 reserved)
			// ---- quadrant 1 ----
			5'b01_000: i = { i_imm, rd, 3'b000, rd, 7'b0010011 };				// c.addi, c.nop
			5'b01_001: i = { j_imm, 5'd1, 7'b1101111 };							// c.jal
			5'b01_010: i = { i_imm, 5'd0, 3'b000, rd, 7'b0010011 };				// c.li
			5'b01_011:
				if ({ c[12], c[6:2] } == 6'd0) i = 32'd0;						// reserved
				else if (rd == 5'd2) i = { i_16sp, 5'd2, 3'b000, 5'd2, 7'b0010011 };	// c.addi16sp
				else i = { i_lui, rd, 7'b0110111 };								// c.lui
			5'b01_100:
				case (c[11:10])
					2'b00: if (!c[12]) i = { 7'b0000000, shamt, rs1p, 3'b101, rs1p, 7'b0010011 };	// c.srli
					2'b01: if (!c[12]) i = { 7'b0100000, shamt, rs1p, 3'b101, rs1p, 7'b0010011 };	// c.srai
					2'b10: i = { i_imm, rs1p, 3'b111, rs1p, 7'b0010011 };			// c.andi
					default:
						case ({ c[12], c[6:5] })
							3'b000: i = { 7'b0100000, rdp, rs1p, 3'b000, rs1p, 7'b0110011 };	// c.sub
							3'b001: i = { 7'b0000000, rdp, rs1p, 3'b100, rs1p, 7'b0110011 };	// c.xor
							3'b010: i = { 7'b0000000, rdp, rs1p, 3'b110, rs1p, 7'b0110011 };	// c.or
							3'b011: i = { 7'b0000000, rdp, rs1p, 3'b111, rs1p, 7'b0110011 };	// c.and
							default: i = 32'd0;		// c.subw, c.addw (RV64) and reserved
						endcase
				endcase
			5'b01_101: i = { j_imm, 5'd0, 7'b1101111 };							// c.j
			5'b01_110: i = { b_off[12], b_off[10:5], 5'd0, rs1p, 3'b000, b_off[4:1], b_off[11], 7'b1100011 };	// c.beqz
			5'b01_111: i = { b_off[12], b_off[10:5], 5'd0, rs1p, 3'b001, b_off[4:1], b_off[11], 7'b1100011 };	// c.bnez
			// ---- quadrant 2 ----
			5'b10_000: if (!c[12]) i = { 7'b0000000, shamt, rd, 3'b001, rd, 7'b0010011 };	// c.slli
			5'b10_010:							// c.lwsp (rd 0: reserved)
				if (rd != 5'd0) i = { i_lwsp, 5'd2, 3'b010, rd, 7'b0000011 };
			5'b10_100:
				if (!c[12]) begin
					if (rs2 == 5'd0) begin		// c.jr (rs1 0: reserved)
						if (rd != 5'd0) i = { 12'd0, rd, 3'b000, 5'd0, 7'b1100111 };
					end else
						i = { 7'd0, rs2, 5'd0, 3'b000, rd, 7'b0110011 };			// c.mv
				end else begin
					if (rs2 == 5'd0) begin
						if (rd == 5'd0) i = 32'h0010_0073;						// c.ebreak
						else i = { 12'd0, rd, 3'b000, 5'd1, 7'b1100111 };			// c.jalr
					end else
						i = { 7'd0, rs2, rd, 3'b000, rd, 7'b0110011 };			// c.add
				end
			5'b10_110: i = { i_swsp[11:5], rs2, 5'd2, 3'b010, i_swsp[4:0], 7'b0100011 };	// c.swsp
			// (001 c.fldsp, 011 c.flwsp, 101 c.fsdsp, 111 c.fswsp: no F or D)
			default: i = 32'd0;
		endcase
	end

endmodule
