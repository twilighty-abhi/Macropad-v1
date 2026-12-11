#!/bin/sh
# Realistic product render of the Pebble case (docs/images/cutpad-render.png).
# Exports the parts with OpenSCAD, then renders render.html in headless Chrome (WebGL on the GPU via Metal; SwiftShader drops the shadows).
set -eu
cd "$(dirname "$0")"
mkdir -p mesh
for c in shell top switches caps knob; do openscad --backend manifold -D "comp=\"$c\"" -o "mesh/$c.stl" parts.scad >/dev/null 2>&1; done
CHROME="${CHROME:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}"
shot() {  # name view width height
    "$CHROME" --headless=new --hide-scrollbars --allow-file-access-from-files --use-angle=metal --enable-gpu --ignore-gpu-blocklist \
        --window-size="$3,$4" --force-device-scale-factor=2 --virtual-time-budget=60000 \
        --screenshot="../../docs/images/$1.png" "file://$PWD/render.html?view=$2&w=$3&h=$4" >/dev/null 2>&1
    echo "docs/images/$1.png"
}
shot cutpad-render hero 1200 750     # 2400 x 1500 px
