// mach68 -- the A600's Gayle IDE port with an ATAPI CD-ROM drive on it, in gateware: model/amiga_ide.c's
// ATA side, step for step (the registers, the phases, the time each takes in CCKs, the interrupt). The
// drive's answers (model/atapi.c) are the I/O processor's: when the drive goes busy with a packet, a block
// or IDENTIFY, it asks (io_req, what in io_kind, the packet and the byte count limit), and the I/O processor
// writes the words into the drive's buffer (io_bwe) and gives the result (io_done with io_res); the drive
// stays busy at least its own time (as the model), and longer if the answer comes later.
//
// The 68000's access (acc, at the CLK amiga.v gives it: two clocks into its cycle) reads rd at that CLK
// and takes effect at its edge; step is the CCK (the commit).
//
// Sources: ATA/ATAPI-5 (T13/1321D); model/amiga_ide.c (the register map and its sources); docs/amiga.md.

`default_nettype none

module amiga_ide (
    input  wire        clk,
    input  wire        rst,
    input  wire        step,            // a CCK (the commit)
    // the 68000
    input  wire        acc,
    input  wire        we,
    input  wire [23:0] a,
    input  wire        uds,
    input  wire        lds,
    input  wire [15:0] wd,
    output reg  [15:0] rd,
    output wire        int2,            // Gayle's line: level 2 (PORTS)
    // the I/O processor
    output wire        io_req,
    output wire [1:0]  io_kind,         // 0 a packet's command, 1 the next block, 2 IDENTIFY PACKET DEVICE
    output wire [95:0] io_pkt,
    output wire [15:0] io_limit,
    input  wire        io_bwe,
    input  wire [9:0]  io_ba,
    input  wire [15:0] io_bd,
    input  wire        io_done,
    input  wire [19:0] io_res          // {the block's read failed, more, reading, sense key [3:0] (the packet's,
                                        // or the failed read's), the block's bytes [11:0]}
);

localparam ST_IDLE = 2'd0, ST_BUSY = 2'd1, ST_PKT = 2'd2, ST_DIN = 2'd3;
localparam A_PKTDRQ = 3'd0, A_IDENT = 3'd1, A_EXEC = 3'd2, A_BLOCK = 3'd3, A_DONE = 3'd4, A_ABORT = 3'd5, A_RESET = 3'd6, A_DIAG = 3'd7;
localparam [12:0] T_CMD = 13'd20, T_PKT = 13'd355, T_SEC = 13'd7094;

reg  [1:0]  st;
reg  [2:0]  act;
reg  [12:0] timer;
reg  [7:0]  err, feat, cnt, sec, cyl_lo, cyl_hi, devhead, status, devctl;
reg         intrq, ident, more, reading;
reg  [15:0] limit;
reg  [15:0] pkt [0:5];
reg  [10:0] words, pos;                // (a sector: 1,024 words)
reg  [7:0]  g_intreq, g_inten, g_config;
reg  [3:0]  g_idn;
// the I/O processor's answer
reg         need, done;
reg  [19:0] res;

assign io_req = need && !done;
assign io_kind = act == A_EXEC ? 2'd0 : act == A_BLOCK ? 2'd1 : 2'd2;
assign io_pkt = {pkt[0], pkt[1], pkt[2], pkt[3], pkt[4], pkt[5]};
assign io_limit = limit;
assign int2 = g_intreq[7] && g_inten[7];

// the buffer: a sector's words (the drive's byte stream, two bytes a word, the first high)
reg  [15:0] buf_ [0:1023];
reg  [15:0] bq;
always @(posedge clk) begin
    if (io_bwe) buf_[io_ba] <= io_bd;
    bq <= buf_[pos[9:0]];
end

// what the 68000 reads (the model's ide_read1, before its effects)
wire        is_id = a[23:16] == 8'hde;
wire        is_g = !is_id && a >= 24'hda8000;
wire [2:0]  r = a[4:2];
wire        cs1 = a[12];
wire        slave = devhead[4];
wire        line = intrq && !devctl[1];
reg  [7:0]  bv;
always @* begin
    if (slave) bv = r == 3'd6 ? devhead : 8'h00;
    else if (cs1) bv = r == 3'd6 ? status : 8'hff;
    else case (r)
        3'd1: bv = err;     3'd2: bv = cnt;     3'd3: bv = sec;
        3'd4: bv = cyl_lo;  3'd5: bv = cyl_hi;  3'd6: bv = devhead;
        default: bv = status;
    endcase
end
reg  [7:0]  gv;
always @* case (a[14:12])
    3'd0: gv = line ? 8'h80 : 8'h00;
    3'd1: gv = g_intreq;
    3'd2: gv = g_inten;
    default: gv = g_config;
endcase
always @* begin
    if (is_id) rd = ((8'hd0 << g_idn) & 8'h80) != 8'h00 ? 16'h8080 : 16'h0000;
    else if (is_g) rd = {gv, gv};
    else if (!cs1 && r == 3'd0) rd = (uds && st == ST_DIN) ? bq : 16'hffff;
    else rd = {bv, bv};
end

// the drive's steps, as the model's functions, on blocking copies (several may happen at one edge)
reg  [1:0]  n_st; reg [2:0] n_act; reg [12:0] n_timer;
reg  [7:0]  n_err, n_cnt, n_sec, n_cyl_lo, n_cyl_hi, n_status, n_g_intreq;
reg         n_intrq, n_ident, n_more, n_reading, n_need, n_done;
reg  [10:0] n_words, n_pos;

task irq; input on;
    reg was;
    begin
        was = n_intrq && !devctl[1];
        n_intrq = on;
        if (n_intrq && !devctl[1] && !was) n_g_intreq = n_g_intreq | 8'h80;
    end
endtask
task busy; input [2:0] ac; input [12:0] t;
    begin
        n_st = ST_BUSY; n_status = 8'h80; n_act = ac; n_timer = t;
        n_need = ac == A_EXEC || ac == A_BLOCK || ac == A_IDENT; n_done = 1'b0;
    end
endtask
task sig;           // the model's ide_reset: the ATAPI signature
    begin
        n_st = ST_IDLE; n_act = 3'd0; n_timer = 13'd0; n_intrq = 1'b0; n_ident = 1'b0;
        n_words = 11'd0; n_pos = 11'd0; n_more = 1'b0; n_reading = 1'b0;
        n_status = 8'h00;
        n_cnt = 8'h01; n_sec = 8'h01; n_cyl_lo = 8'h14; n_cyl_hi = 8'heb; n_err = 8'h01;
    end
endtask
task offer;         // a block from the answer: res {err, more, reading, key, bytes}
    begin
        if (res[19]) begin n_st = ST_IDLE; n_status = 8'h41; n_err = {res[15:12], 4'h0}; n_cnt = 8'h03; irq(1'b1); end
        else begin
            n_words = res[11:1] + {10'd0, res[0]}; n_pos = 11'd0;
            n_more = res[18]; n_reading = res[17];
            n_cyl_lo = res[7:0]; n_cyl_hi = {4'h0, res[11:8]};
            n_cnt = 8'h02; n_st = ST_DIN; n_status = 8'h48;
            irq(1'b1);
        end
    end
endtask
task finish; input [3:0] check;
    begin
        n_st = ST_IDLE; n_cnt = 8'h03;
        if (check != 4'd0) begin n_status = 8'h41; n_err = {check, 4'h4}; end
        else begin n_status = 8'h40; n_err = 8'h00; end
        irq(1'b1);
    end
endtask

wire        rd_pkt = pkt[0][15:8] == 8'h28 || pkt[0][15:8] == 8'ha8;
always @(posedge clk) begin
    n_st = st; n_act = act; n_timer = timer; n_err = err; n_cnt = cnt; n_sec = sec; n_cyl_lo = cyl_lo; n_cyl_hi = cyl_hi;
    n_status = status; n_g_intreq = g_intreq; n_intrq = intrq; n_ident = ident; n_more = more; n_reading = reading;
    n_need = need; n_done = done; n_words = words; n_pos = pos;
    if (rst) begin
        sig; n_g_intreq = 8'h00; n_need = 1'b0; n_done = 1'b0;
        feat <= 8'h00; devhead <= 8'h00; devctl <= 8'h00; limit <= 16'h0;
        g_inten <= 8'h00; g_config <= 8'h00; g_idn <= 4'd0; res <= 20'h0;
        pkt[0] <= 0; pkt[1] <= 0; pkt[2] <= 0; pkt[3] <= 0; pkt[4] <= 0; pkt[5] <= 0;
    end else begin
        if (io_done) begin n_done = 1'b1; res <= io_res; end
        // a CCK: the drive's time (the model's ide_cck); its work once its time is up and its answer is in
        if (step && st == ST_BUSY) begin
            if (timer > 13'd1) n_timer = timer - 13'd1;
            else if (!need || done) begin
                n_timer = 13'd0;
                case (act)
                A_PKTDRQ: begin n_st = ST_PKT; n_status = 8'h48; n_cnt = 8'h01; n_pos = 11'd0; n_words = 11'd6; end
                A_IDENT:  begin n_words = 11'd256; n_pos = 11'd0; n_st = ST_DIN; n_status = 8'h48; n_ident = 1'b1; irq(1'b1); end
                A_EXEC:   if (!res[19] && res[15:12] != 4'd0) finish(res[15:12]);     // the packet refused
                          else if (res[11:0] != 12'd0 || res[19]) offer;                  // a block (or its read failed)
                          else finish(4'd0);
                A_BLOCK:  offer;
                A_DONE:   finish(4'd0);
                A_ABORT:  begin n_st = ST_IDLE; n_status = 8'h41; n_err = 8'h04; n_cnt = 8'h01; n_sec = 8'h01; n_cyl_lo = 8'h14; n_cyl_hi = 8'heb; irq(1'b1); end
                A_RESET:  begin sig; feat <= 8'h00; devhead <= 8'h00; devctl <= {6'd0, devctl[1], 1'b0}; end
                default:  begin sig; feat <= 8'h00; devhead <= 8'h00; devctl <= {6'd0, devctl[1], 1'b0}; irq(1'b1); end  // A_DIAG
                endcase
                n_need = 1'b0;
            end
        end
        // the 68000's access (the model's ide_read / ide_write)
        if (acc && !we) begin
            if (is_id) begin if (g_idn != 4'd8) g_idn <= g_idn + 4'd1; end
            else if (!is_g && !(!cs1 && r == 3'd0 && !uds) && !slave && !cs1 && r == 3'd7) irq(1'b0);   // the status read
            else if (!is_g && !cs1 && r == 3'd0 && uds && st == ST_DIN) begin                         // a data word
                n_pos = pos + 11'd1;
                if (pos + 11'd1 >= words) begin
                    if (ident) begin n_ident = 1'b0; n_st = ST_IDLE; n_status = 8'h40; end
                    else if (more) busy(A_BLOCK, reading ? T_SEC : T_PKT);
                    else busy(A_DONE, T_CMD);
                end
            end
        end
        if (acc && we) begin
            if (is_id) g_idn <= 4'd0;
            else if (is_g) case (a[14:12])
                3'd1: n_g_intreq = g_intreq & (uds ? wd[15:8] : wd[7:0]);
                3'd2: g_inten <= uds ? wd[15:8] : wd[7:0];
                3'd3: g_config <= uds ? wd[15:8] : wd[7:0];
                default: ;
            endcase
            else if (cs1) begin
                if (r == 3'd6) begin                                    // device control: nIEN, SRST
                    if (devctl[2] && !(uds ? wd[10] : wd[2])) begin
                        devctl <= uds ? wd[15:8] : wd[7:0];
                        busy(A_RESET, T_CMD); irq(1'b0);
                    end else begin
                        devctl <= uds ? wd[15:8] : wd[7:0];
                        if (intrq && !(uds ? wd[9] : wd[1]) && !(intrq && !devctl[1])) n_g_intreq = n_g_intreq | 8'h80;
                    end
                end
            end else case (r)
                3'd0: if (uds && lds && st == ST_PKT) begin
                    pkt[pos[2:0]] <= wd;
                    n_pos = pos + 11'd1;
                    if (pos + 11'd1 >= 11'd6) busy(A_EXEC, rd_pkt ? T_SEC : T_PKT);
                end
                3'd1: feat <= uds ? wd[15:8] : wd[7:0];
                3'd2: n_cnt = uds ? wd[15:8] : wd[7:0];
                3'd3: n_sec = uds ? wd[15:8] : wd[7:0];
                3'd4: n_cyl_lo = uds ? wd[15:8] : wd[7:0];
                3'd5: n_cyl_hi = uds ? wd[15:8] : wd[7:0];
                3'd6: devhead <= uds ? wd[15:8] : wd[7:0];
                default: if (!slave && !(st == ST_BUSY && (uds ? wd[15:8] : wd[7:0]) != 8'h08)) begin   // a command
                    irq(1'b0);
                    case (uds ? wd[15:8] : wd[7:0])
                    8'ha0: begin limit <= {cyl_hi, cyl_lo}; busy(A_PKTDRQ, T_CMD); end
                    8'ha1: busy(A_IDENT, T_PKT);
                    8'hec: busy(A_ABORT, T_CMD);
                    8'h08: busy(A_RESET, T_CMD);
                    8'h90: busy(A_DIAG, T_CMD);
                    8'hef, 8'he0, 8'he1, 8'he2, 8'he3, 8'he5, 8'he6, 8'h00: busy(A_DONE, T_CMD);
                    default: begin n_st = ST_IDLE; n_status = 8'h41; n_err = 8'h04; irq(1'b1); end
                    endcase
                end
            endcase
        end
    end
    st <= n_st; act <= n_act; timer <= n_timer; err <= n_err; cnt <= n_cnt; sec <= n_sec; cyl_lo <= n_cyl_lo; cyl_hi <= n_cyl_hi;
    status <= n_status; g_intreq <= n_g_intreq; intrq <= n_intrq; ident <= n_ident; more <= n_more; reading <= n_reading;
    need <= n_need; done <= n_done; words <= n_words; pos <= n_pos;
end

endmodule

`default_nettype wire
