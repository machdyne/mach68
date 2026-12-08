/*
 * mach65 shell -- a game controller's eight buttons from what a USB
 * HID host (shell/ext/usb_hid_host) reports of one device: a pad, or
 * a keyboard.
 *
 *   pad bit    0 A   1 B   2 Select   3 Start   4 Up   5 Down   6 Left   7 Right
 *   keyboard     X     Z   Tab, Shift   Enter   the arrow keys
 *   pad          a     b   select       start   its directions
 *
 * `reset_key` is F12 on a keyboard: the machine's reset button.
 * `menu_key` is Esc: back to the menu, where there is one.
 * Left and right together, or up and down, are passed as they come:
 * a keyboard can do what a real pad cannot.
 *
 * Sources: the USB HID usage tables (the keyboard page's key numbers).
 */
`default_nettype none
module sh_pad (
    input  wire [1:0] typ,          // 0 nothing, 1 keyboard, 2 mouse, 3 pad
    input  wire [7:0] key_modifiers,
    input  wire [7:0] key1, key2, key3, key4,
    input  wire       game_l, game_r, game_u, game_d,
    input  wire       game_a, game_b, game_sel, game_sta,
    output wire [7:0] pad,
    output wire       reset_key,
    output wire       menu_key
);
    // (a function of the four keys, with them as arguments: one that
    // read them from the module would not be re-evaluated by every
    // simulator when they change)
    function held(input [31:0] keys, input [7:0] k);
        held = (keys[7:0] == k) || (keys[15:8] == k) || (keys[23:16] == k) || (keys[31:24] == k);
    endfunction
    wire [31:0] ks = {key4, key3, key2, key1};
    wire kb = (typ == 2'd1), gp = (typ == 2'd3);
    wire shift = key_modifiers[1] | key_modifiers[5];
    assign pad[0] = (kb && held(ks, 8'h1b)) || (gp && game_a);
    assign pad[1] = (kb && held(ks, 8'h1d)) || (gp && game_b);
    assign pad[2] = (kb && (held(ks, 8'h2b) || shift)) || (gp && game_sel);
    assign pad[3] = (kb && held(ks, 8'h28)) || (gp && game_sta);
    assign pad[4] = (kb && held(ks, 8'h52)) || (gp && game_u);
    assign pad[5] = (kb && held(ks, 8'h51)) || (gp && game_d);
    assign pad[6] = (kb && held(ks, 8'h50)) || (gp && game_l);
    assign pad[7] = (kb && held(ks, 8'h4f)) || (gp && game_r);
    assign reset_key = kb && held(ks, 8'h45);
    assign menu_key = kb && held(ks, 8'h29);
endmodule
`default_nettype wire
