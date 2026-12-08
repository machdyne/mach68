// mach68 -- the ST's floppy controller WD1772 and DMA chip, with two drives.
//
// As model/st_fdc.c, clock for clock: at a CPU clock edge the CPU's access
// first (the DMA chip's registers, the controller's through it, the drive and
// side select from the PSG's port A), then the clock (the motor, the phases of
// a command: spin-up, steps, settling, the sector).
//
// The disk images are the host's (on the board, the shell's firmware and the
// card; in simulation, the bench): it gives each drive's geometry, and when a
// sector is read or written (or an address read) at the clock the model does
// it, the core asks (hreq for one CLK) and the host moves the 512 bytes between
// the image and RAM before the next CPU clock. That the DMA moves a sector at
// once is the model's estimate (docs/st.md); the DMA's bus cycles come later.
//
// Sources: WD1772-DS, ST-HW (the DMA chip); docs/st.md.

`default_nettype none

module st_fdc #(parameter HZ = 8021247) (
    input  wire        clk,
    input  wire        rst,
    input  wire        ce,
    input  wire        acc,            // with ce: the CPU's access to the DMA chip
    input  wire [3:0]  reg_i,          // 4 data/controller, 6 mode/status, 9 b d address bytes
    input  wire        we,
    input  wire [15:0] wd,
    output reg  [15:0] rd,
    input  wire        sel_we,         // with ce: the PSG's port A written (drive and side)
    input  wire [7:0]  porta,
    output wire        irq,
    // the drives, as the host says
    input  wire [1:0]  d_present, d_disk, d_wprot,
    input  wire [3:0]  d_spt0, d_spt1,
    input  wire [1:0]  d_sides0, d_sides1,
    input  wire [7:0]  d_tracks0, d_tracks1,
    // the host's part of a sector
    output reg         hreq,
    output reg  [1:0]  hop,            // 0 read a sector to RAM, 1 write one from RAM, 2 an address (6 bytes) to RAM
    output reg         hdrive,
    output reg  [31:0] hoff,           // the byte in the image
    output reg  [23:0] haddr,          // the RAM address
    output reg  [7:0]  hid0, hid1      // read address: the track and side it gives
);

localparam MS2000 = 2 * HZ, MS1000 = HZ, MS200 = HZ * 200 / 1000, MS115 = HZ * 115 / 1000, MS100 = HZ * 100 / 1000,
           MS16 = HZ * 16 / 1000, MS15 = HZ * 15 / 1000, MS6 = HZ * 6 / 1000, MS12 = HZ * 12 / 1000,
           MS2 = HZ * 2 / 1000, MS3 = HZ * 3 / 1000;
localparam S_BUSY = 8'h01, S_INDEX = 8'h02, S_TR00 = 8'h04, S_LOST = 8'h04, S_RNF = 8'h10, S_SEEKERR = 8'h10,
           S_SPINUP = 8'h20, S_WPROT = 8'h40, S_MOTOR = 8'h80;
localparam P_IDLE = 3'd0, P_SPINUP = 3'd1, P_STEP = 3'd2, P_SETTLE = 3'd3, P_SECTOR = 3'd4, P_DONE_WAIT = 3'd5, P_HANG = 3'd6;

reg [7:0]  status, track, sector, data, cmd;
reg signed [31:0] busy;                // >0 clocks to the next phase, -1 forever, 0 none
reg        dirn;                       // last step direction: 1 in, 0 out
reg [31:0] motor;
reg        firq;
reg [2:0]  phase;
reg [8:0]  steps_left;
reg [15:0] mode;
reg [23:0] addr;
reg [7:0]  count;
reg        dma_err;
reg [7:0]  dtrack [0:1];
initial begin dtrack[0] = 8'd0; dtrack[1] = 8'd0; end
reg        sel_v, sel_n, side;          // a drive selected, which, the side

assign irq = firq;

wire       dv = sel_v && d_present[sel_n];          // cur(): a selected drive that is there
wire       dk = dv && d_disk[sel_n];                // has_disk()
wire [7:0] dtr = dtrack[sel_n];
wire       dwp = d_wprot[sel_n];
wire [3:0] spt = sel_n ? d_spt1 : d_spt0;
wire [1:0] sides = sel_n ? d_sides1 : d_sides0;
wire [7:0] tracks = sel_n ? d_tracks1 : d_tracks0;

// the CPU's reads (their one side effect, clearing INTRQ, is with the access below)
always @* begin
    case (reg_i)
    4'h4: if (mode[4]) rd = {8'd0, count};
          else if (mode[3]) rd = 16'h00ff;
          else case (mode[2:1])
          2'd0: rd = {8'd0, (!status[0] && !cmd[7]) ? ((status & ~(S_TR00 | S_INDEX | S_WPROT)) | (dv && dtr == 8'd0 ? S_TR00 : 8'd0) | (dv && dwp ? S_WPROT : 8'd0)) : status};
          2'd1: rd = {8'd0, track};
          2'd2: rd = {8'd0, sector};
          default: rd = {8'd0, data};
          endcase
    4'h6: rd = {14'd0, count != 8'd0, !dma_err};
    4'h9: rd = {8'd0, addr[23:16]};
    4'hb: rd = {8'd0, addr[15:8]};
    4'hd: rd = {8'd0, addr[7:0]};
    default: rd = 16'hffff;
    endcase
end

function [7:0] type1; input dv_; input [7:0] tr; input wp;
    type1 = S_SPINUP | (dv_ && tr == 8'd0 ? S_TR00 : 8'd0) | (dv_ && wp ? S_WPROT : 8'd0);
endfunction
function [31:0] steprate; input [1:0] r;
    case (r) 2'd0: steprate = MS6; 2'd1: steprate = MS12; 2'd2: steprate = MS2; default: steprate = MS3; endcase
endfunction
function [31:0] per_sector; input [3:0] n;      // MS(200) / spt
    case (n) 4'd8: per_sector = MS200 / 8; 4'd9: per_sector = MS200 / 9; 4'd10: per_sector = MS200 / 10;
             4'd11: per_sector = MS200 / 11; default: per_sector = MS200 / 9; endcase
endfunction

task finish; input [7:0] flags;
    begin status = (status & S_MOTOR) | flags; busy = 0; phase = P_IDLE; firq = 1'b1; motor = MS2000; end
endtask
task do_step;
    begin
        if (cdv) begin
            if (dirn) dtrack[sel_n] = dtrack[sel_n] == 8'd83 ? 8'd83 : dtrack[sel_n] + 8'd1;
            else dtrack[sel_n] = dtrack[sel_n] == 8'd0 ? 8'd0 : dtrack[sel_n] - 8'd1;
        end
    end
endtask

reg [3:0] t;
reg       verify, wr, cdv, cdk, cwp;
reg [3:0] cspt; reg [1:0] csides; reg [7:0] ctracks;
reg [31:0] off;
reg       ok_off;

always @(posedge clk) begin
    hreq <= 1'b0;
    if (rst) begin
        status = 0; track = 0; sector = 0; data = 0; cmd = 0; busy = 0; dirn = 1'b1; motor = 0; firq = 1'b0;
        phase = P_IDLE; steps_left = 0; mode = 0; addr = 0; count = 0; dma_err = 1'b0;
        sel_v = 1'b0; sel_n = 1'b0; side = 1'b0;
    end else if (ce) begin
        // ---------------------------------------------------------- the CPU's access
        if (acc && sel_we) begin
            side = !porta[0];
            sel_v = !porta[1] || !porta[2]; sel_n = porta[1];
        end
        if (acc && !sel_we) begin
            if (!we) begin
                if (reg_i == 4'h4 && !mode[4] && !mode[3] && mode[2:1] == 2'd0) firq = 1'b0;
            end else case (reg_i)
            4'h4: if (mode[4]) count = wd[7:0];
                  else if (!mode[3]) case (mode[2:1])
                  2'd0: begin
                      firq = 1'b0;
                      if (wd[7:4] == 4'hd) begin
                          verify = status[0];
                          busy = 0; phase = P_IDLE; status = status & ~S_BUSY;
                          if (!verify) status = (status & S_MOTOR) | type1(dv, dtr, dwp);
                          if (wd[3:0] != 4'd0) firq = 1'b1;
                      end else if (!status[0]) begin
                          cmd = wd[7:0];
                          status = (status & S_MOTOR) | S_BUSY;
                          verify = !wd[3] && !status[7];          // spin up
                          status = status | S_MOTOR; motor = MS2000;
                          phase = P_SPINUP;
                          if (verify) busy = dk ? MS1000 : -1; else busy = 1;
                          steps_left = 9'd255;
                      end
                  end
                  2'd1: if (!status[0]) track = wd[7:0];
                  2'd2: if (!status[0]) sector = wd[7:0];
                  default: data = wd[7:0];
                  endcase
            4'h6: begin if (wd[8] != mode[8]) begin dma_err = 1'b0; count = 0; end mode = wd; end
            4'h9: addr = {2'b00, wd[5:0], addr[15:0]};
            4'hb: addr = {addr[23:16], wd[7:0], addr[7:0]};
            4'hd: addr = {addr[23:8], wd[7:1], 1'b0};
            default: ;
            endcase
        end
        // ---------------------------------------------------------- the clock
        cdv = sel_v && d_present[sel_n]; cdk = cdv && d_disk[sel_n]; cwp = d_wprot[sel_n];
        cspt = sel_n ? d_spt1 : d_spt0; csides = sel_n ? d_sides1 : d_sides0; ctracks = sel_n ? d_tracks1 : d_tracks0;
        if (motor != 0 && !status[0]) begin motor = motor - 1; if (motor == 0) status = status & ~S_MOTOR; end
        if (busy > 0) begin
            busy = busy - 1;
            if (busy == 0) begin
                t = cmd[7:4];
                verify = 1'b0;
                case (phase)
                P_SPINUP: if (t >= 4'd8) begin
                        phase = P_SETTLE; busy = cmd[2] ? MS15 : 1;
                    end else begin
                        phase = P_STEP;
                        if (t == 4'd0) begin track = 8'hff; data = 8'd0; end
                        if (t == 4'd4 || t == 4'd5) dirn = 1'b1;
                        if (t == 4'd6 || t == 4'd7) dirn = 1'b0;
                        busy = 1;
                    end
                P_STEP:
                    if (t == 4'd0) begin                        // restore
                        if (cdv && dtrack[sel_n] == 8'd0) begin track = 8'd0; verify = 1'b1; end
                        else if (steps_left == 9'd0) finish(type1(cdv, dtrack[sel_n], cwp) | S_SEEKERR);
                        else begin steps_left = steps_left - 9'd1; dirn = 1'b0; do_step; busy = steprate(cmd[1:0]); end
                    end else if (t == 4'd1) begin               // seek
                        if (track == data) verify = 1'b1;
                        else begin dirn = data > track; track = dirn ? track + 8'd1 : track - 8'd1; do_step; busy = steprate(cmd[1:0]); end
                    end else if (steps_left == 9'd255) begin     // step, step in, step out
                        steps_left = 9'd0;
                        if (cmd[4]) track = dirn ? track + 8'd1 : track - 8'd1;
                        if (!(!dirn && cdv && dtrack[sel_n] == 8'd0)) do_step;
                        busy = steprate(cmd[1:0]);
                    end else verify = 1'b1;
                P_DONE_WAIT: finish(type1(cdv, dtrack[sel_n], cwp) | (data == 8'hff ? S_SEEKERR : 8'd0));
                P_SETTLE:
                    if (!cdk) begin phase = P_HANG; busy = -1; end
                    else if (t != 4'hd) begin
                        phase = P_SECTOR;
                        if (cmd[7:4] == 4'hf || cmd[7:4] == 4'he) busy = MS200;
                        else busy = MS100 + MS16;
                    end
                P_SECTOR:
                    if (cmd[7:5] == 3'b100 || cmd[7:5] == 3'b101) begin      // read, write sector
                        wr = cmd[7:5] == 3'b101;
                        ok_off = cdk && track < ctracks && {1'b0, side} < {1'b0, csides} && sector >= 8'd1 && sector <= {4'd0, cspt};
                        off = ((({24'd0, track} * csides + side) * cspt) + sector - 1) * 512;
                        if (!ok_off || dtrack[sel_n] != track) finish(S_RNF);
                        else if (wr && cwp) finish(S_WPROT);
                        else if (wr && count == 8'd0) finish(S_LOST);
                        else begin
                            if (count != 8'd0) begin
                                hreq <= 1'b1; hop <= {1'b0, wr}; hdrive <= sel_n; hoff <= off; haddr <= addr;
                                addr = addr + 24'd512; count = count - 8'd1;
                            end
                            if (cmd[4] && sector < {4'd0, cspt}) begin sector = sector + 8'd1; busy = per_sector(cspt); end
                            else finish(8'd0);
                        end
                    end else if (cmd[7:4] == 4'hc) begin                     // read address
                        if (count != 8'd0) begin
                            hreq <= 1'b1; hop <= 2'd2; hdrive <= sel_n; haddr <= addr; hid0 <= cdv ? dtrack[sel_n] : 8'd0; hid1 <= {7'd0, side};
                        end
                        sector = cdv ? dtrack[sel_n] : 8'd0;
                        finish(8'd0);
                    end else if (cmd[7:4] == 4'hf && cdv && cwp) finish(S_WPROT);
                    else finish(8'd0);
                default: ;
                endcase
                if (verify) begin
                    if (cmd[2]) begin
                        phase = P_DONE_WAIT;
                        if (!cdk || dtrack[sel_n] != track) begin busy = MS1000; data = 8'hff; end
                        else begin busy = MS115; data = 8'd0; end
                    end else finish(type1(cdv, dtrack[sel_n], cwp));
                end
            end
        end
    end
end

endmodule

`default_nettype wire
