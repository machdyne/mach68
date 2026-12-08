/*
 * mach65 shell -- the machine's clock, counted off the display's.
 *
 * NUM ticks in every DEN clocks, as evenly as whole clocks allow. The
 * display's pixel clock is the only clock there is; a machine runs on
 * these ticks, so a machine line is exactly DEN pixel clocks whatever
 * the PLL does, and the frame rate is the PLL's ratio and nothing
 * else (docs/timing.md).
 *
 * The NES: 341 dots in the 1600 pixel clocks of two display lines.
 */
`default_nettype none
module sh_dotclk #(
    parameter NUM = 341,
    parameter DEN = 1600
) (
    input  wire clk,
    input  wire rst,
    output wire tick
);
    reg  [11:0] acc;
    wire [12:0] sum = {1'b0, acc} + NUM[12:0];
    assign tick = !rst && (sum >= DEN[12:0]);
    always @(posedge clk) begin
        if (rst) acc <= 12'd0;
        else acc <= tick ? (sum - DEN[12:0]) : sum[11:0];
    end
endmodule
`default_nettype wire
