# CUTPAD enclosure

A tilted two-part 3D-printed case for CUTPAD: 6 MX switches, one EC11 encoder with a large
30 mm knob, a 0.96" 128×64 OLED mounted flush with the top, and a Seeed XIAO RP2040.

![Assembled](renders/preview.png)

| | |
|---|---|
| ![Exploded](renders/exploded.png) | ![Section](renders/cutaway.png) |
| ![Top](renders/top.png) | ![Side](renders/side.png) |

- **Footprint** 100 × 98 mm. Height is 14 mm at the front and 35 mm at the back (shell), plus a 7 mm faceplate.
- **Tilt** is 12° toward you. It's a parameter, so you can change it.
- **Layout:** the knob is top-left, the screen top-right, and the six keys sit in a 3×2 grid below them. The keys are B1 B2 B3 on the top row and B4 B5 B6 on the bottom row, matching the firmware.
- **Screen:** the module goes in from below. Its glass comes up through a glass-sized opening and ends flush with the top, and the faceplate around it covers the PCB.
- **Lid:** four magnets hold the faceplate on, so there are no screws, and two tabs keep it aligned.
- **USB:** the XIAO slides into rails against the back wall, with its USB-C port at a 13 × 8 mm opening.

## Files

| File | What |
|---|---|
| `cutpad_case.scad` | Parametric OpenSCAD source. Every dimension is a named parameter at the top; open it in OpenSCAD and use the Customizer. |
| `stl/cutpad_top.stl` | Faceplate, already placed face-down for printing |
| `stl/cutpad_bottom.stl` | Shell, upright |
| `stl/cutpad_knob.stl` | 30 mm knob for a 6 mm D-shaft, placed top-down |
| `renders/` | The images above |

To re-export after changing parameters (OpenSCAD 2025 or newer, manifold backend):

```sh
for p in top bottom knob; do
  openscad --backend manifold -D "part=\"$p\"" -o stl/cutpad_$p.stl cutpad_case.scad
done
```

`part` can also be `preview`, `exploded`, `cutaway` (with `cut_x`) or `parts`.

## Faceplate styles

`top_style` in `cutpad_case.scad` picks one of three faceplates. They all fit the same shell, knob and OLED test piece.

| Style | Look | STL |
|---|---|---|
| `well` (default) | Keys and knob sit in recessed wells; screen flush with the top | `stl/cutpad_top.stl` |
| `floating` | Flat top; keycaps float above it and the knob sits on the surface. Cleanest look, easy to wipe | `stl/styles/cutpad_top_floating.stl` |
| `deck` | A 5 mm raised rim around a recessed deck that holds keys, knob and screen | `stl/styles/cutpad_top_deck.stl` |

Renders are in `renders/styles/`.

## Parts

- 6 × MX-style switches and 1u keycaps
- 1 × EC11 rotary encoder with a 6 mm D-shaft and M7 bushing, plus its nut and washer. A 20 mm shaft is ideal.
- 1 × 0.96" SSD1306 I2C OLED module (PCB about 27.3 × 27.8 mm, glass 26.7 × 19.3 × 1.4 mm)
- 1 × Seeed XIAO RP2040
- 8 × 6 × 3 mm neodymium magnets (4 in the shell, 4 in the faceplate; check the polarity)
- 4 × 10 mm rubber bumpers (optional)

## Printing

| Part | Orientation | Notes |
|---|---|---|
| Faceplate | Face down (as exported) | The visible face comes out smooth from the bed. The screen cover is the first layers, so nothing needs supports. |
| Shell | Upright (as exported) | No supports. The USB opening bridges 13 mm. |
| Knob | Top down (as exported) | No supports. A 0.4 mm nozzle gives clean grip flutes. |

PLA, PETG or ASA all work. Use 0.2 mm layers, 3 walls and 15–20 % infill. The reference case
was printed in ASA.

## Assembly

1. **Magnets:** glue them into the shell's posts and the faceplate's pockets. Before the glue sets, check that the two sets attract.
2. **OLED:** from below, press the module into its pocket until the glass is flush with the top. Fix it with a dab of hot glue or Kapton tape on the back. The pin header must be on the back of the module, or wires soldered straight to the pads.
3. **Switches:** clip them into the plate from the top.
4. **Encoder:** push it up through the 7.1 mm hole from below and tighten the nut in the knob well. Press the knob on.
5. **Wiring:** solder to the XIAO following [../docs/hardware.md](../docs/hardware.md).
6. **XIAO:** slide it into the rails, USB-C first, against the back wall.
7. **Close:** lower the faceplate. The tabs drop inside the front and back walls and the magnets hold it.

## Check before printing

Print `stl/cutpad_oled_test.stl` first (35.6 × 36.1 × 3.4 mm, about 17 layers at 0.2 mm, face-down,
no supports). It is the screen corner of the faceplate with the same glass opening and PCB pocket.
Push the OLED in from the back: the glass should sit in the opening and the PCB should sit snug in
the pocket. If it's off, change `oled_glass_*`, `oled_pcb_*` or `oled_glass_dy`
and export the test again with `openscad -D 'part="oled_test"' -o stl/cutpad_oled_test.stl cutpad_case.scad`.

Most parameters reuse dimensions that already fit these parts. The ones that vary between
suppliers:

- **OLED module:** `oled_pcb_w/d`, `oled_glass_w/d/t` and `oled_glass_dy`. On some modules the glass is not centred on the PCB, so measure yours. If the glass sits off-centre, set `oled_glass_dy` (positive means toward the back).
- **Encoder shaft:** `shaft_d` and `shaft_flat` for the knob bore. Print the knob first; it's quick.
- **Tilt and heights:** `tilt` and `front_h`. Keep at least 11 mm between the front key row and the floor for the switch pins and wiring. The defaults leave about 7 mm extra.

## Credits

Switch cutouts (14.1 mm at 19.2 mm pitch in a 1.5 mm plate), the encoder bushing hole, the
magnet pockets and the wall and floor thicknesses were measured from the STL files of the
[3x3 Control Pad](https://github.com/amirmun99/3x3-Control-Pad) case, which this build was
first housed in. The layout, tilted shell, flush screen mount, XIAO cradle and knob are new.
