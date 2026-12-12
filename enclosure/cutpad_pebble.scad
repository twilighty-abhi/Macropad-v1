// CUTPAD "Pebble" case: the final design.
// Soft rounded faceplate with floating keys, tilted 18 degrees, jog-wheel knob.
// Everything comes from cutpad_case.scad; this file only sets the design choices.
// Export: openscad --backend manifold -D 'part="top"' -o stl/cutpad_top.stl cutpad_pebble.scad
include <cutpad_case.scad>

top_style  = "floating";
corner_r   = 26;     // big, pebble-like corners
edge_r     = 6;      // rounded-over top edge
mag_inset  = 13;     // magnets moved in to stay inside the rounder corners
oled_x     = 19;     // screen moved 2 mm in so its pocket clears the back-right magnet
tilt       = 18;     // steep, faces the user
front_h    = 11;     // lower front edge
knob_style = "jog";
// Knob fit, after the first print (2026-12-12): the bore was too tight and the knob stood
// ~4 mm off the faceplate with the nut and thread showing.
shaft_d    = 6.3;    // was 6.1: looser D bore
shaft_flat = 4.8;    // was 4.6
knob_skirt = 3.4;    // knob 3.4 mm longer at the bottom: leaves ~0.6 mm above the faceplate
knob_gap   = 0.6;
top_color   = "#f2f2f0";
shell_color = "#f2f2f0";
