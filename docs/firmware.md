# Firmware

The pad runs CircuitPython 10 (tested with 10.2.1) and the CUTPAD firmware v2 in `firmware/`. Deeper notes on how profiles load, memory use and debugging are in [firmware/README.md](../firmware/README.md); the binding contract is [spec/SPEC.md](../spec/SPEC.md).

## 1. Install CircuitPython

1. Download the latest **CircuitPython 10.x** UF2 for the **Seeed XIAO RP2040** from [circuitpython.org/board/seeeduino_xiao_rp2040](https://circuitpython.org/board/seeeduino_xiao_rp2040/).
2. Hold the **BOOT** button (marked `B`) while plugging the XIAO into your Mac. A drive called `RPI-RP2` appears.
3. Drag the `.uf2` file onto `RPI-RP2`. The board restarts and a drive called `CIRCUITPY` appears.

## 2. Install the libraries

Get the **Adafruit CircuitPython Bundle for 10.x** from [circuitpython.org/libraries](https://circuitpython.org/libraries) and copy these into `CIRCUITPY/lib/`:

| Library | Type | Used for |
|---|---|---|
| `adafruit_hid/` | folder | keyboard, media keys, typed text (`keyboard_layout_us` loads on first use) |
| `adafruit_displayio_ssd1306.mpy` | file | the OLED driver |
| `adafruit_display_text/` | folder | text labels on the OLED |
| `neopixel.mpy` | file | the onboard RGB LED |

Everything else the firmware imports (`displayio`, `i2cdisplaybus`, `keypad`, `rotaryio`, `usb_cdc`, `usb_hid`, `vectorio`, `terminalio` and so on) is built into CircuitPython.

With [circup](https://github.com/adafruit/circup) you can do this in one step:

```sh
pip3 install circup
circup install adafruit_hid adafruit_displayio_ssd1306 adafruit_display_text neopixel
```

## 3. Copy the firmware

| File | Copy to | What it does |
|---|---|---|
| `firmware/boot.py` | `CIRCUITPY/boot.py` | Enables a second USB serial port (`data`) for CutPad.app. The REPL console stays on the first port. |
| `firmware/code.py` | `CIRCUITPY/code.py` | The firmware. |
| `firmware/profiles.json` | `CIRCUITPY/profiles.json` | The factory profiles (a minified copy of `spec/profiles.default.json`). |

```sh
cp firmware/boot.py firmware/code.py firmware/profiles.json /Volumes/CIRCUITPY/
sync
```

Then **unplug and replug the pad** (or press RESET). `boot.py` only runs on a hard reset; without it the app can't find the pad. Later changes to `code.py` or `profiles.json` reload automatically.

You only have to copy `profiles.json` once: after that, CutPad.app writes it for you whenever you change a profile.

## How the pad uses profiles.json

- At boot the firmware streams `profiles.json` one profile at a time, so large sets fit in RAM (the factory set of 15 profiles loads in about a second).
- Invalid entries never crash the pad. A bad action becomes "none", a bad profile is skipped, and the pad shows `PROFILE ERR` for a few seconds and reports each problem as an `ERR` line.
- If the file is missing or unreadable, the pad falls back to a built-in DESKTOP profile (volume knob, media keys), so it always does something useful.

The schema is in [profiles.md](profiles.md) and [spec/SPEC.md §2](../spec/SPEC.md#2-profilesjson-schema).

## Serial protocol (summary)

The pad shows up as a USB keyboard and media controller (HID) plus two serial ports: the CircuitPython console (lower-numbered `/dev/cu.usbmodem*`) and the **data** port (higher-numbered) that CutPad.app uses. Lines are UTF-8 text ending in `\n`.

| Direction | Line | Meaning |
|---|---|---|
| Mac → pad | `HELLO` | Pad answers `CUTPAD 2 <fw> <profiles>` and `PROFILE <id> <name>` |
| Mac → pad | `APP <bundleId>` | The frontmost app; the pad picks the matching profile (also a 2 s heartbeat) |
| Mac → pad | `PROFILE <id>` · `PIN <id>` · `UNPIN` | Switch profile; pin one during a meeting |
| Mac → pad | `LABEL <slot> <text>` · `STATE <slot> 0\|1` | Live label and inverted state (mic, camera, clock) |
| Mac → pad | `VALUE <n> <text>` · `TOAST <text>` · `KEYS <names>` · `RELOAD` | Live value with a bar, big message, type a chord, reload |
| Pad → Mac | `RUN <json>` | Run a Mac-side (host) action |
| Pad → Mac | `EV KEY <0-5> DOWN\|UP` · `EV KNOB ...` | Raw events for the editor's live view |
| Pad → Mac | `ERR <text>` | A problem, for example in `profiles.json` |

The pad never blocks on the serial port, and it treats any line from the Mac as a heartbeat: if nothing arrived in the last 6 seconds, Mac-side actions show `NO APP`. Full protocol: [spec/SPEC.md §3 and §7](../spec/SPEC.md#3-serial-protocol).

## Troubleshooting

- **See what the firmware prints:** open the console port, for example `screen /dev/cu.usbmodem1101 115200` (use the lower-numbered port; quit with `Ctrl-A` then `K`). Tracebacks and load errors appear there.
- **Blank OLED:** check the I2C wiring and address (0x3C) in [hardware.md](hardware.md).
- **App can't find the pad:** check that `boot.py` is on the drive, then replug. `ls /dev/cu.usbmodem*` should list two ports.
- **Dry run:** setting `DEBUG = True` in `code.py` prints HID reports instead of sending them and enables test-only `SIM` commands. Leave it `False` on a working pad.

## The original v1 firmware

`backup/` holds the first, single-file "OLED Macro Station" firmware, kept for reference. It doesn't use profiles or the app.
