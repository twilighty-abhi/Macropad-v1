// Exports the assembled Pebble case as separate meshes for the realistic render
// (render.html). comp = shell | top | switches | caps | knob | info. Run via ./render.sh.
include <../cutpad_pebble.scad>
part = "none";
comp = "info";

module cap() {   // sculpted-ish keycap: rounded, tapered, slightly dished top
    hull() {
        linear_extrude(0.01) offset(2) offset(-2) square(18, center = true);
        translate([0, 0, 7.2]) linear_extrude(0.01) offset(3) offset(-3) square(13.5, center = true);
    }
}

if (comp == "shell") bottom_part();
else if (comp == "top") on_plate() top_part();
else if (comp == "caps") on_plate()
    for (c = [0 : sw_cols - 1], r = [0 : sw_rows - 1])
        translate([each sw_pos(c, r), sw_plate_z + skin + 5.6]) cap();
else if (comp == "switches") on_plate()   // switch housings under the caps (fill the plate holes)
    for (c = [0 : sw_cols - 1], r = [0 : sw_rows - 1])
        translate([each sw_pos(c, r), sw_plate_z - 5]) {
            linear_extrude(5 + skin + 0.4) square(13.9, center = true);
            translate([0, 0, 5 + skin]) linear_extrude(5.6 - 0.4) square(5.5, center = true);   // stem area
        }
else if (comp == "knob") on_plate() translate([enc_x, enc_y, top_style == "floating" ? top_t + 1 : skin + 2.5]) knob();
else echo(str("INFO {\"oled_x\":", oled_x, ",\"oled_y\":", oled_y + oled_glass_dy, ",\"surf_z\":", surf_z,
              ",\"plate_d\":", plate_d, ",\"front_h\":", front_h, ",\"tilt\":", tilt, "}"));
