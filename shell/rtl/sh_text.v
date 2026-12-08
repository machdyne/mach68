/*
 * mach65 shell -- the menu's text: 40 x 30 cells of 16 x 16 display
 * pixels (an 8 x 8 font, every dot doubled), over the whole 640 x 480
 * picture.
 *
 * A cell: bits 7:0 the character (the font has 20h to DFh), bit 8
 * highlighted. The I/O processor writes cells; nothing reads them
 * back. (mach68: the cells are written at `wclk`, the I/O processor's
 * clock, and read at `clk`, the display's: a RAM with a clock on each side.)
 *
 * The display says which pixel it will show two clocks from now (`x`,
 * `y`); `on` is that pixel, lit or not, and `hl` its cell's
 * highlight, both two clocks after their position.
 *
 * Sources: none but our own font (roms/common/font8x8.mem).
 */
`default_nettype none
module sh_text #(
    parameter FONT = "build/font8x8.hex"
) (
    input  wire        clk,
    input  wire        wclk,
    input  wire        wr,
    input  wire [10:0] wr_addr,     // row * 40 + column
    input  wire [8:0]  wr_data,
    input  wire [9:0]  x,
    input  wire [8:0]  y,
    output reg         on,
    output reg         hl
);
    reg [8:0] cells [0:2047];
    reg [7:0] font [0:2047];
    initial $readmemh(FONT, font);
    integer i;
    initial for (i = 0; i < 2048; i = i + 1) cells[i] = 9'h020;

    wire [5:0]  col = x[9:4];
    wire [4:0]  row = y[8:4];
    wire [10:0] ra = {row, 5'b0} + {2'b0, row, 3'b0} + {5'b0, col};      // row * 40 + col
    reg  [8:0]  cel;
    reg  [2:0]  fy, fx, fx1;
    reg  [7:0]  bits;
    reg         hl1;
    always @(posedge wclk) if (wr) cells[wr_addr] <= wr_data;
    always @(posedge clk) begin
        // one clock: the cel
        cel <= cells[ra];
        fy <= y[3:1]; fx <= x[3:1];
        // two: its glyph's row
        bits <= font[{cel[7:0], fy}];
        fx1 <= fx; hl1 <= cel[8];
    end
    always @* begin
        on = bits[3'd7 - fx1];
        hl = hl1;
    end
endmodule
`default_nettype wire
