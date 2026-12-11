#!/bin/sh
# Renders the design variants in renders/variants/. Each line is a set of overrides for cutpad_case.scad.
cd "$(dirname "$0")" && mkdir -p renders/variants renders/knobs
render() {
  name=$1; shift
  openscad --backend manifold -D 'part="preview"' "$@" --camera=0,40,20,55,0,20,280 --imgsize=1000,800 \
    --colorscheme=Tomorrow -o "renders/variants/$name.png" cutpad_case.scad
}
# 4. Landscape: knob + screen stacked on the left, keys on the right; wide and shallow
render landscape -D 'top_style="floating"' -D plate_w=130 -D plate_d=80 -D sw_center_x=22 -D sw_center_y=0 \
  -D enc_x=-38 -D enc_y=-14 -D oled_x=-38 -D oled_y=21 -D tilt=10 -D 'top_color="#e9e4da"' -D 'shell_color="#3d4a3f"'
# 5. Soft: big corner radius and a rounded-over edge, floating keys
render soft -D 'top_style="floating"' -D corner_r=18 -D edge_r=4 -D mag_inset=11 -D 'top_color="#f2f2f0"' -D 'shell_color="#f2f2f0"'
# 6. Steep compact: 20 degree tilt, lower front, tight 19.05 pitch, deck style
render steep -D 'top_style="deck"' -D tilt=20 -D front_h=10 -D plate_d=92 -D sw_pitch=19.05 -D sw_center_y=-16 \
  -D enc_y=24 -D oled_y=24 -D 'top_color="#2b2d31"' -D 'shell_color="#d9822b"'
# 7. Divided: well style with a groove separating the control row from the keys, two-tone
render divided -D 'top_style="well"' -D divider=true -D edge_r=2.5 -D 'top_color="#1f3b5c"' -D 'shell_color="#c9ccd3"'

# Knob styles: lineup, and each one on the Soft design
openscad --backend manifold -D 'part="knobs"' --camera=0,0,0,40,0,0,300 --viewall --autocenter --imgsize=1400,1000 \
  --colorscheme=Tomorrow -o renders/knobs/lineup.png cutpad_case.scad
for k in fluted knurled jog skirted faceted ringed; do
  render ../knobs/soft_$k -D 'top_style="floating"' -D corner_r=18 -D edge_r=4 -D mag_inset=11 \
    -D 'top_color="#f2f2f0"' -D 'shell_color="#f2f2f0"' -D "knob_style=\"$k\""
done

# Jog wheel variations
openscad --backend manifold -D 'part="knobs"' -D 'lineup=["jog","jog_low","jog_big","jog_band","jog_rim","jog_cone"]' \
  --camera=0,0,0,40,0,0,300 --viewall --autocenter --imgsize=1400,1000 --colorscheme=Tomorrow -o renders/knobs/jog_lineup.png cutpad_case.scad
for k in jog_low jog_big jog_band jog_rim jog_cone; do
  render ../knobs/soft_$k -D 'top_style="floating"' -D corner_r=18 -D edge_r=4 -D mag_inset=11 \
    -D 'top_color="#f2f2f0"' -D 'shell_color="#f2f2f0"' -D "knob_style=\"$k\""
done

# Soft variations (all with the jog knob)
softv() { name=$1; shift; render ../soft/$name -D 'top_style="floating"' -D 'knob_style="jog"' "$@"; }
mkdir -p renders/soft
softv pebble  -D corner_r=26 -D edge_r=6 -D mag_inset=13 -D oled_x=19 -D 'top_color="#f2f2f0"' -D 'shell_color="#f2f2f0"'
softv low     -D corner_r=18 -D edge_r=4 -D mag_inset=11 -D tilt=7 -D front_h=11 -D 'top_color="#e8ecef"' -D 'shell_color="#e8ecef"'
softv steep   -D corner_r=18 -D edge_r=4 -D mag_inset=11 -D tilt=18 -D front_h=11 -D 'top_color="#f2f2f0"' -D 'shell_color="#f2f2f0"'
softv twotone -D corner_r=18 -D edge_r=4 -D mag_inset=11 -D 'top_color="#f2f2f0"' -D 'shell_color="#2b2d31"'
softv dark    -D corner_r=18 -D edge_r=4 -D mag_inset=11 -D 'top_color="#2b2d31"' -D 'shell_color="#2b2d31"'
softv wide    -D corner_r=20 -D edge_r=4 -D mag_inset=12 -D plate_w=130 -D plate_d=80 -D sw_center_x=22 -D sw_center_y=0 \
  -D enc_x=-34 -D enc_y=-14 -D oled_x=-34 -D oled_y=19 -D tilt=10 -D 'top_color="#f2f2f0"' -D 'shell_color="#f2f2f0"'
