/*
 * mach65 shell -- main memory on SDRAM with a fixed answer time: a
 * machine's ROMs live here, and the machine reads them as if they
 * were its own, to the cycle.
 *
 * Two read ports, a byte each, `a` before `b`; a write port for the
 * loader (the machine is held while it writes); refresh in between.
 * All of it on one clock, the pixel clock (25.2 MHz: 39.7 ns), with
 * the SDRAM's own clock the same one inverted, so that every signal
 * has half a period each way.
 *
 * Time is cut into slots of three clocks, one access each:
 *
 *     clock   0     1          2      3 (the next slot's 0) 4      5
 *     pins    ACT   READ+A10   -      (ACT)                 -      -
 *     data                              taken at 4 or at 4 1/2, on `q` after 5
 *
 * A read asked for in any clock is on its port's `q` at the latest
 * eight clocks later if nothing is before it (two to wait for a slot,
 * five for the access), three more for each access before it. The
 * NES needs a pattern byte within nine (two dots) and a program byte
 * within fourteen (a processor cycle): the picture unit is `a`. The
 * system test runs the machine from this memory against the model,
 * dot for dot: a byte that came late would show.
 *
 * The part's numbers this relies on, at 39.7 ns a clock, CAS latency
 * 2, bursts of one, every access closing its row itself (A10):
 * tRCD <= 1 clock, tRAS <= 2, tRP <= 1, tRC <= 3, tRFC <= 3, tWR <= 2
 * (a write's slot is five clocks). W9825G6KH-6 and MT48LC16M16A2-6A/-75
 * have 18/42/18/60/60 ns and 15..20/37..44/15..20/60..66/60..66 ns.
 * (Figures as remembered from the data sheets, not read off them when
 * this was written: check them against the part that is fitted.)
 *
 * Addresses are bytes: 32 MB. The low byte of a word is the even
 * address.
 *
 * NOT RUN ON A BOARD.
 * Sources: the SDRAM parts' data sheets (commands, the mode register,
 * the timing figures above); Zeitlos's sdram_kianv.v for how its
 * boards clock the part (the inverted clock) -- the controller itself
 * is new, because that one answers when it is ready, not at a fixed
 * time.
 */
`default_nettype none
module sh_sdram #(
    // When the part's answer is taken: 1, at the falling edge of our
    // clock, which is the part's own next rising edge (as Zeitlos's
    // controller takes it on these boards: the answer then has a whole
    // period to arrive, and is held by the part's clock-to-output
    // delay); 0, at our rising edge half a period before that (half a
    // period to arrive, a whole one held). Either way the byte is on
    // its port at the same clock.
    parameter CAPTURE_NEG = 1
) (
    input  wire        clk,
    input  wire        rst,
    output reg         ready,       // the part is initialised
    // read port a (first call)
    input  wire        a_req,       // one clock, with the address
    input  wire [24:0] a_addr,
    output reg  [7:0]  a_q,
    // read port b
    input  wire        b_req,
    input  wire [24:0] b_addr,
    output reg  [7:0]  b_q,
    // write port: `w_req` held with address and data until `w_done`
    input  wire        w_req,
    input  wire [24:0] w_addr,
    input  wire [7:0]  w_data,
    output reg         w_done,
    // the part
    output wire        sd_cke,
    output reg         sd_cs_n,
    output reg         sd_ras_n,
    output reg         sd_cas_n,
    output reg         sd_we_n,
    output reg  [1:0]  sd_ba,
    output reg  [12:0] sd_a,
    output reg  [1:0]  sd_dm,
    output reg  [15:0] sd_dq_o,
    output reg         sd_dq_oe,
    input  wire [15:0] sd_dq_i
);
    assign sd_cke = 1'b1;
    // before the first clock, and before reset: nothing selected
    initial begin sd_cs_n = 1'b1; sd_ras_n = 1'b1; sd_cas_n = 1'b1; sd_we_n = 1'b1; sd_dq_oe = 1'b0; ready = 1'b0; end

    localparam [2:0] C_NOP = 3'b111, C_ACT = 3'b011, C_READ = 3'b101, C_WRITE = 3'b100,
                     C_PRE = 3'b010, C_REF = 3'b001, C_MRS = 3'b000;
    // bursts of one, sequential, CAS latency 2, writes single
    localparam [12:0] MODE = 13'b000_1_00_010_0_000;

    // ---- start-up: 200 us of nothing, close all, eight refreshes, the mode ----
    reg [13:0] icnt;
    reg [3:0]  iref;
    reg [1:0]  istate;      // 0 wait, 1 refreshes, 2 mode, 3 done

    // ---- the slots ----
    reg [2:0]  ph;          // clock within the slot
    reg [1:0]  op;          // this slot: 0 nothing, 1 read, 2 write, 3 refresh
    reg        op_a;        // the read is port a's
    reg [24:0] ad;
    reg [7:0]  wd;
    reg        a_pend, b_pend;
    reg [24:0] a_ad, b_ad;
    reg [7:0]  refcnt;
    reg        ref_due;
    // a read's way to its port: bit n set, n clocks after the slot's start
    reg [4:0]  tag_a, tag_b;
    reg [4:0]  odd_a, odd_b;    // ... and which byte of the word it wants
    reg [15:0] dq_r, dq_n;
    always @(negedge clk) dq_n <= sd_dq_i;
    wire [15:0] dq_s = (CAPTURE_NEG != 0) ? dq_n : dq_r;

    wire a_now = a_pend | a_req;
    wire b_now = b_pend | b_req;
    wire [24:0] a_use = a_req ? a_addr : a_ad;
    wire [24:0] b_use = b_req ? b_addr : b_ad;
    wire last = (op == 2'd2) ? (ph == 3'd4) : (ph == 3'd2);

    always @(posedge clk) begin
        w_done <= 1'b0;
        {sd_ras_n, sd_cas_n, sd_we_n} <= C_NOP;
        sd_cs_n <= 1'b0;
        sd_dq_oe <= 1'b0;
        sd_dm <= 2'b00;
        dq_r <= sd_dq_i;
        tag_a <= {tag_a[3:0], 1'b0}; odd_a <= {odd_a[3:0], 1'b0};
        tag_b <= {tag_b[3:0], 1'b0}; odd_b <= {odd_b[3:0], 1'b0};
        if (tag_a[4]) a_q <= odd_a[4] ? dq_s[15:8] : dq_s[7:0];
        if (tag_b[4]) b_q <= odd_b[4] ? dq_s[15:8] : dq_s[7:0];
        if (a_req) begin a_pend <= 1'b1; a_ad <= a_addr; end
        if (b_req) begin b_pend <= 1'b1; b_ad <= b_addr; end
        if (refcnt == 8'd180) begin refcnt <= 8'd0; ref_due <= 1'b1; end
        else refcnt <= refcnt + 8'd1;

        if (rst) begin
            ready <= 1'b0; icnt <= 14'd0; iref <= 4'd0; istate <= 2'd0;
            ph <= 3'd2; op <= 2'd0; op_a <= 1'b0; a_pend <= 1'b0; b_pend <= 1'b0;
            refcnt <= 8'd0; ref_due <= 1'b0; tag_a <= 5'd0; tag_b <= 5'd0;
            sd_cs_n <= 1'b1; sd_ba <= 2'd0; sd_a <= 13'd0; sd_dq_o <= 16'd0;
            a_q <= 8'd0; b_q <= 8'd0; odd_a <= 5'd0; odd_b <= 5'd0;
        end else if (!ready) begin
            icnt <= icnt + 14'd1;
            case (istate)
            2'd0: if (icnt == 14'd8191) begin       // 325 us
                {sd_ras_n, sd_cas_n, sd_we_n} <= C_PRE; sd_a[10] <= 1'b1;
                istate <= 2'd1; icnt <= 14'd0;
            end
            2'd1: if (icnt[2:0] == 3'd7) begin      // a refresh every eight clocks
                {sd_ras_n, sd_cas_n, sd_we_n} <= C_REF;
                iref <= iref + 4'd1;
                if (iref == 4'd7) begin istate <= 2'd2; icnt <= 14'd0; end
            end
            2'd2: if (icnt == 14'd7) begin
                {sd_ras_n, sd_cas_n, sd_we_n} <= C_MRS; sd_ba <= 2'd0; sd_a <= MODE;
                istate <= 2'd3; icnt <= 14'd0;
            end
            default: if (icnt == 14'd7) begin ready <= 1'b1; ph <= 3'd2; op <= 2'd0; end
            endcase
        end else begin
            ph <= ph + 3'd1;
            if (ph == 3'd0 && op == 2'd1) begin
                {sd_ras_n, sd_cas_n, sd_we_n} <= C_READ;
                sd_a <= {2'b00, 1'b1, 1'b0, ad[9:1]};
            end
            if (ph == 3'd0 && op == 2'd2) begin
                {sd_ras_n, sd_cas_n, sd_we_n} <= C_WRITE;
                sd_a <= {2'b00, 1'b1, 1'b0, ad[9:1]};
                sd_dq_o <= {wd, wd}; sd_dq_oe <= 1'b1;
                sd_dm <= ad[0] ? 2'b01 : 2'b10;
            end
            if (op == 2'd2 && ph == 3'd3) w_done <= 1'b1;
            if (last) begin
                // the next slot: a, b, the loader, a refresh
                ph <= 3'd0;
                if (a_now) begin
                    op <= 2'd1; op_a <= 1'b1; ad <= a_use; a_pend <= 1'b0;
                    {sd_ras_n, sd_cas_n, sd_we_n} <= C_ACT;
                    sd_ba <= a_use[24:23]; sd_a <= a_use[22:10];
                    tag_a <= {tag_a[3:0], 1'b1}; odd_a <= {odd_a[3:0], a_use[0]};
                end else if (b_now) begin
                    op <= 2'd1; op_a <= 1'b0; ad <= b_use; b_pend <= 1'b0;
                    {sd_ras_n, sd_cas_n, sd_we_n} <= C_ACT;
                    sd_ba <= b_use[24:23]; sd_a <= b_use[22:10];
                    tag_b <= {tag_b[3:0], 1'b1}; odd_b <= {odd_b[3:0], b_use[0]};
                end else if (w_req && !w_done && !(op == 2'd2)) begin
                    op <= 2'd2; ad <= w_addr; wd <= w_data;
                    {sd_ras_n, sd_cas_n, sd_we_n} <= C_ACT;
                    sd_ba <= w_addr[24:23]; sd_a <= w_addr[22:10];
                end else if (ref_due) begin
                    op <= 2'd3; ref_due <= 1'b0;
                    {sd_ras_n, sd_cas_n, sd_we_n} <= C_REF;
                end else op <= 2'd0;
            end
        end
    end
    wire _unused = &{1'b0, op_a};
endmodule
`default_nettype wire
