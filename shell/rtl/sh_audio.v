/*
 * mach65 shell -- sound out, from a machine's samples (unsigned, at
 * whatever rate the machine makes them; the NES makes one a processor
 * cycle, 1.79 million a second) to the boards' outputs. All on the
 * pixel clock.
 *
 *   sd            a one-bit sigma-delta signal for a resistor and a
 *                 capacitor (Lakritz, Konfekt): the machine's sample,
 *                 held, modulated at the pixel clock. Nothing is
 *                 resampled: the filter on the board does it.
 *   bck, ws, din  for a PT8211 DAC (Mozart): 48,000 frames a second
 *                 of 16 bits a channel, both channels the same. The
 *                 machine's samples go through two one-pole low-pass
 *                 filters (together 3 dB down near 11 kHz at the NES's
 *                 rate; shifts and adds, no multiplier), and each
 *                 frame takes the filter's value, less its slow
 *                 average (the DAC wants a signed sample around zero).
 *
 * A frame is 64 half-periods of BCK, counted off the pixel clock by
 * an accumulator: 64 * 48,000 of them in every CLK_HZ clocks. With
 * exactly 16 bits a half, the DAC's "least significant bit justified"
 * comes to: the word starts straight after WS changes, most
 * significant bit first; DIN changes when BCK falls.
 *
 * NOT RUN ON A BOARD. The DAC's framing is Mach86's m86_pt8211.v
 * (commit b06aa90), which follows Zeitlos's audio_out.v; here it runs
 * on the pixel clock instead of 48 MHz.
 * Sources: PT8211 (the data sheet's timing diagram).
 */
`default_nettype none
module sh_audio #(
    parameter CLK_HZ = 25193651
) (
    input  wire        clk,
    input  wire        rst,
    input  wire [15:0] snd,
    input  wire        snd_stb,
    output reg         sd,
    output wire        bck,
    output wire        ws,
    output wire        din,
    // for the tests
    output reg  signed [15:0] frame_sample,
    output reg         frame_stb
);
    // ---- sigma-delta, first order ----
    reg [15:0] held;
    reg [16:0] sdacc;
    always @(posedge clk) begin
        if (rst) begin held <= 16'd0; sdacc <= 17'd0; sd <= 1'b0; end
        else begin
            if (snd_stb) held <= snd;
            sdacc <= {1'b0, sdacc[15:0]} + {1'b0, held};
            sd <= sdacc[16];
        end
    end

    // ---- 48,000 frames a second ----
    localparam [25:0] STEP = 64 * 48000;
    reg  [25:0] acc;
    wire [26:0] sum = {1'b0, acc} + {1'b0, STEP};
    wire        slot = (sum >= CLK_HZ);
    reg  [5:0]  phase;              // 64 half-periods a frame
    reg  [15:0] sr;
    assign bck = phase[0];
    assign ws  = phase[5];
    assign din = sr[15];

    // two one-pole low-pass filters at the machine's rate, four bits of fraction
    reg [19:0] lp1, lp2;
    wire signed [20:0] d1 = $signed({1'b0, snd, 4'd0}) - $signed({1'b0, lp1});
    wire signed [20:0] d2 = $signed({1'b0, lp1}) - $signed({1'b0, lp2});
    reg [15:0] mean;
    reg        mean_stb;
    // less the slow average: about 8 Hz
    reg signed [27:0] dc;           // the average, 12 bits of fraction
    wire signed [16:0] ac = $signed({1'b0, mean}) - $signed({1'b0, dc[27:12]});
    reg  signed [15:0] hold;

    always @(posedge clk) begin
        frame_stb <= 1'b0; mean_stb <= 1'b0;
        if (rst) begin
            acc <= 26'd0; phase <= 6'd0; sr <= 16'd0; hold <= 16'sd0;
            lp1 <= 20'd0; lp2 <= 20'd0; mean <= 16'd0; dc <= 28'sd0;
            frame_sample <= 16'sd0;
        end else begin
            if (snd_stb) begin
                lp1 <= lp1 + {{3{d1[20]}}, d1[20:4]};
                lp2 <= lp2 + {{3{d2[20]}}, d2[20:4]};
            end
            acc <= slot ? sum[25:0] - CLK_HZ : sum[25:0];
            if (slot) begin
                phase <= phase + 6'd1;
                if (phase == 6'd61) begin mean <= lp2[19:4]; mean_stb <= 1'b1; end
                if (phase[0]) begin             // BCK falls now, and DIN may move
                    if (phase[4:0] == 5'd31) sr <= hold;
                    else sr <= {sr[14:0], 1'b0};
                end
            end
            if (mean_stb) begin
                dc <= dc + {{11{ac[16]}}, ac};
                hold <= (ac > 17'sd32767) ? 16'sd32767 : (ac < -17'sd32768) ? -16'sd32768 : ac[15:0];
                frame_sample <= (ac > 17'sd32767) ? 16'sd32767 : (ac < -17'sd32768) ? -16'sd32768 : ac[15:0];
                frame_stb <= 1'b1;
            end
        end
    end
endmodule
`default_nettype wire
