#!/bin/sh
# Exports the final Pebble case and renders the images used in README.md.
cd "$(dirname "$0")"
S=cutpad_pebble.scad
for p in top bottom knob; do openscad --backend manifold -D "part=\"$p\"" -o stl/cutpad_$p.stl $S; done
r() { name=$1; shift; openscad --backend manifold --imgsize=1200,900 --colorscheme=Tomorrow "$@" -o renders/$name.png $S; }
r preview  -D 'part="preview"'  --camera=0,40,20,55,0,20,290
r exploded -D 'part="exploded"' --camera=0,40,45,60,0,25,360
r cutaway  -D 'part="cutaway"' -D cut_x=19 --camera=0,45,25,90,0,90,260 --projection=o
r top      -D 'part="preview"'  --camera=0,45,0,0,0,0,300 --projection=o
r side     -D 'part="preview"'  --camera=0,45,25,90,0,90,260 --projection=o
r parts    -D 'part="parts"'    --viewall --autocenter --camera=0,0,0,40,0,0,400
