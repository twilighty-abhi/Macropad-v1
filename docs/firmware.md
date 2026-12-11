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
| `firmware/boot.py` | `CIRCUITPY/boot.py` | Enables a second USB serial port (`data`) for CutPad.app (the REPL console stays on the first port), and hides the CIRCUITPY drive (see below). |
| `firmware/code.py` | `CIRCUITPY/code.py` | The firmware. |
| `firmware/screensaver.mpy` | `CIRCUITPY/lib/screensaver.mpy` | Screensavers and the boot animation, precompiled. Without it the pad still works, but the panel just turns off at `screenSleepSec` and there's no boot animation. |
| `firmware/profile_loader.mpy` | `CIRCUITPY/lib/profile_loader.mpy` | Reads and compiles `profiles.json` at boot, precompiled. Without it the pad uses its built-in `desktop` profile and reports `ERR`. |
| `firmware/padfs.mpy` | `CIRCUITPY/lib/padfs.mpy` | Receives `profiles.json` from the app over the serial port, precompiled. Required. |
| `firmware/profiles.json` | `CIRCUITPY/profiles.json` | The factory profiles (a minified copy of `spec/profiles.default.json`). |

```sh
cp firmware/boot.py firmware/code.py firmware/profiles.json /Volumes/CIRCUITPY/
cp -X firmware/screensaver.mpy firmware/profile_loader.mpy firmware/padfs.mpy /Volumes/CIRCUITPY/lib/
sync
```

The pad compiles `code.py` from source at every boot, and a larger `code.py` runs out of RAM while compiling. That's why the screensavers, the boot animation, the profile loader and the file transfer ship as `.mpy` bytecode in `lib/`. The loader is dropped from RAM again once the profiles are loaded.

### Rebuilding the .mpy files

After editing `firmware/screensaver.py`, `firmware/profile_loader.py` or `firmware/padfs.py`, rebuild them with Adafruit's `mpy-cross` for CircuitPython 10.x. Download the build for your OS from [Adafruit's mpy-cross listing](https://adafruit-circuit-python.s3.amazonaws.com/index.html?prefix=bin/mpy-cross/) (macOS: `macos/mpy-cross-macos-10.x.y-arm64`) and make it executable. Don't add it to the repo.

```sh
firmware/build_mpy.sh /path/to/mpy-cross     # or: MPY_CROSS=/path/to/mpy-cross firmware/build_mpy.sh
```

The script writes `firmware/screensaver.mpy`, `firmware/profile_loader.mpy` and `firmware/padfs.mpy`. Copy them to `CIRCUITPY/lib/` as shown above. An `.mpy` built by a different major version of CircuitPython fails to import, and the pad then runs without it.

Then **unplug and replug the pad** (or press RESET). `boot.py` only runs on a hard reset; without it the app can't find the pad.

### The hidden CIRCUITPY drive

After that replug the CIRCUITPY drive no longer appears on the Mac: `boot.py` hides it, so macOS doesn't
mount a disk or warn "Disk Not Ejected Properly" when you unplug the pad. The firmware can then write its
own files, and CutPad.app sends `profiles.json` over the serial port instead of copying it to a drive.

To update the firmware later, show the drive for one boot:

- `cutpad drive`, or CutPad › Settings › Device › **Show CIRCUITPY Drive** (the pad restarts with the drive), or
- hold the **knob** down while plugging the pad in, or
- CircuitPython safe mode: press RESET again while the LED blinks yellow at start-up (this also skips `code.py`).

Copy the new files, run `sync`, then unplug and replug the pad to hide the drive again. While the drive is
shown, changes to `code.py` or `profiles.json` reload automatically, and the app writes profiles to the drive.

To keep the drive visible permanently, put back the old two-line `boot.py` (`import usb_cdc` /
`usb_cdc.enable(console=True, data=True)`); the app then always syncs through the drive.

You only have to copy `profiles.json` once: after that, CutPad.app writes it for you whenever you change a profile.

## How the pad uses profiles.json

- At boot the firmware streams `profiles.json` one profile at a time, so large sets fit in RAM (the factory set of 16 profiles loads in about a second).
- Invalid entries never crash the pad. A bad action becomes "none", a bad profile is skipped, and the pad shows `PROFILE ERR` for a few seconds and reports each problem as an `ERR` line.
- If the file is missing or unreadable, the pad falls back to a built-in DESKTOP profile (volume knob, media keys), so it always does something useful.

The schema is in [profiles.md](profiles.md) and [spec/SPEC.md §2](../spec/SPEC.md#2-profilesjson-schema).

## Choosing a profile with the knob

Hold the knob and turn it to step through profiles, then let go to switch. Since firmware 2.6.0 the list is smart (`settings.pickerMode: "smart"`, the default): it shows the profiles for the app in front (those whose `apps` match it), the manual profiles that have no apps, and the profile you are on, in pad order. With DaVinci Resolve in front you get its EDIT, COLOR and FAIRLIGHT profiles plus DESKTOP and the other manual ones, not every app's profiles. Each profile's `picker` field changes this: `always` lists it everywhere, `app` only while its app is in front, `never` hides it from the picker (profile actions, meeting pinning and app auto-select still reach it), and `auto` (the default) means `always` for a profile with no apps and `app` otherwise. While you turn, the screen shows `< NAME >` and its place in the list, e.g. `2/5 release to pick`. If nothing but the current profile qualifies, it says `only profile here` and letting go does nothing.

The picker lists every profile when `pickerMode` is `"all"` (the behaviour before 2.6.0), or when the pad doesn't know which app is in front, i.e. CutPad.app isn't running or its heartbeat stopped more than 6 s ago.

Profiles with `"enabled": false` stay in CutPad.app but are not sent to the pad; the firmware also skips any that arrive. A file whose profiles are all disabled falls back to the built-in DESKTOP profile.

## Double tap

A key can have a second action, `double`, that fires when you tap it twice quickly; the knob button can have `doublePress`. The second press has to come within `settings.doubleTapMs` (default 300 ms, 150–800) of the first release. It fires at once, shows `doubleToast` (or `<LABEL> X2`), and its release is ignored. The trade-off: a single tap of such a key fires only when that window has passed, so it is about 300 ms late. Using another key or the knob in the meantime fires the waiting tap straight away. Keys without a double action still fire the moment you press them, hold + turn scrubs and the knob's profile picker work as before, and `confirm` keys keep their own double tap (they can't also have `double`). Details: [spec/SPEC.md §4](../spec/SPEC.md#4-device-ui).

## Screen sleep and boot animation

At power-up the pad plays a short CUTPAD animation (turn it off with `settings.bootAnimation: false`). To save the OLED from burn-in it then follows four `settings` timers, counted from the last key press, knob use or visible message from the Mac (the 2 s app heartbeat doesn't count):

| Setting | Default | What happens |
|---|---|---|
| `screenDimSec` | 30 | The screen dims. The next input brightens it and works as usual. |
| `screenSleepSec` | 120 | The screensaver starts: `screenSaver` is `snake` (plays itself), `bounce`, `stars`, `life` (Game of Life), `matrix` (digital rain), `pong` (plays itself), `lines` (bouncing lines), `fireworks`, `about` (made by Abhiram, plus live facts: chip, temperature, uptime, free RAM, key presses), `cycle` (a different one at every sleep, changing every 5 minutes) or `off`. The LED turns off too unless `ledSleep` is false. |
| `screenOffSec` | 1800 | The screensaver stops and the panel turns fully off. |
| `macSleepScreen` | `about` | What the pad shows while the Mac's display sleeps or the Mac is locked (any `screenSaver` name). |

`0` turns a timer off. While the screen sleeps, the first key press or knob turn only wakes it: nothing is sent to the Mac. The Mac app also puts the pad to sleep when the Mac's display sleeps or locks, and wakes it again afterwards. Details: [spec/SPEC.md §4](../spec/SPEC.md#4-device-ui).

## Serial protocol (summary)

The pad shows up as a USB keyboard and media controller (HID) plus two serial ports: the CircuitPython console (lower-numbered `/dev/cu.usbmodem*`) and the **data** port (higher-numbered) that CutPad.app uses. Lines are UTF-8 text ending in `\n`.

| Direction | Line | Meaning |
|---|---|---|
| Mac → pad | `HELLO` | Pad answers `CUTPAD 2 <fw> <profiles>` and `PROFILE <id> <name>` |
| Mac → pad | `APP <bundleId>` | The frontmost app; the pad picks the matching profile (also a 2 s heartbeat) |
| Mac → pad | `PROFILE <id>` · `PIN <id>` · `UNPIN` | Switch profile; pin one during a meeting |
| Mac → pad | `LABEL <slot> <text>` · `STATE <slot> 0\|1` | Live label and inverted state (mic, camera, clock) |
| Mac → pad | `VALUE <n> <text>` · `TOAST <text>` · `KEYS <names>` · `RELOAD` | Live value with a bar, big message, type a chord, reload |
| Mac → pad | `SLEEP` · `WAKE` · `SAVER <name> [sec]` · `BOOTANIM` | Screen sleep/wake (Mac display sleeps, locks, wakes), preview a screensaver, replay the boot animation |
| Mac → pad | `PUT` · `PUTD` · `PUTEND` · `GET` · `DRIVE` | Send `profiles.json` (checked with CRC-32, then the pad reloads), read it back, show the drive for one boot |
| Pad → Mac | `SLEEP 1` · `SLEEP 0` | The pad's screen went to sleep / woke up |
| Pad → Mac | `RUN <json>` | Run a Mac-side (host) action |
| Pad → Mac | `EV KEY <0-5> DOWN\|UP` · `EV KNOB ...` | Raw events for the editor's live view |
| Pad → Mac | `ERR <text>` | A problem, for example in `profiles.json` |

The pad never blocks on the serial port, and it treats any line from the Mac as a heartbeat: if nothing arrived in the last 6 seconds, Mac-side actions show `NO APP`. Full protocol: [spec/SPEC.md §3 and §7](../spec/SPEC.md#3-serial-protocol).

## Troubleshooting

- **See what the firmware prints:** open the console port, for example `screen /dev/cu.usbmodem1101 115200` (use the lower-numbered port; quit with `Ctrl-A` then `K`). Tracebacks and load errors appear there.
- **Blank OLED:** check the I2C wiring and address (0x3C) in [hardware.md](hardware.md).
- **App can't find the pad:** check that `boot.py` is on the drive, then replug. `ls /dev/cu.usbmodem*` should list two ports.
- **macOS asks "Allow accessory to connect?"** after the drive is hidden or shown: the pad's USB setup changed. Click Allow.
- **The pad loads fewer profiles than you have** (`ERR profiles.json: too large for RAM`): turn off profiles you don't use (they stay on the Mac), or make `code.py` smaller; every line in it costs RAM at boot.
- **Dry run:** setting `DEBUG = True` in `code.py` prints HID reports instead of sending them and enables test-only `SIM` commands. Leave it `False` on a working pad.

## The original v1 firmware

`backup/` holds the first, single-file "OLED Macro Station" firmware, kept for reference. It doesn't use profiles or the app.
