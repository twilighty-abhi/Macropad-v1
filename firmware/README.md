# CUTPAD firmware v2

CircuitPython 10.2.1 firmware for the Seeed XIAO RP2040 pad. The binding contract
(profiles.json schema, serial protocol, device UI) is in `../spec/SPEC.md`.

## Files

| File | Goes to | What |
|---|---|---|
| `code.py` | `CIRCUITPY/code.py` | The firmware (`FW_VERSION = "2.7.0"`) |
| `screensaver.mpy` | `CIRCUITPY/lib/` | Screensavers and boot animation, precompiled from `screensaver.py` |
| `profile_loader.mpy` | `CIRCUITPY/lib/` | profiles.json streaming loader, precompiled from `profile_loader.py`; freed after boot |
| `padfs.mpy` | `CIRCUITPY/lib/` | profiles.json over the data port (`PUT`/`GET`) and `DRIVE`, precompiled from `padfs.py` |
| `build_mpy.sh` | – | Rebuilds the `.mpy` files: `./build_mpy.sh /path/to/mpy-cross` (CircuitPython 10.x mpy-cross) |
| `boot.py` | `CIRCUITPY/boot.py` | Enables the second USB serial port (`data`) used by the Mac app and hides the CIRCUITPY drive (the firmware may then write files); holding the knob at power-up or a `/drive_once` marker (`DRIVE`) shows the drive for that boot. Changing it needs a hard reset. |
| `profiles.json` | `CIRCUITPY/profiles.json` | `spec/profiles.default.json` minified (`separators=(',',':')`) |

Libraries used from `CIRCUITPY/lib`: `adafruit_displayio_ssd1306`, `adafruit_display_text`,
`adafruit_hid` (`keyboard_layout_us` is loaded only when a `text` action first runs).

Deploy: show the drive (`cutpad drive`, or hold the knob while plugging in), copy `code.py`, `boot.py` and
`profiles.json` to it and the three `.mpy` files to `lib/`, run `sync`, then replug to hide the drive. The modules
are precompiled because the pad runs out of RAM compiling one big `code.py`; keep new code in a module. While the
drive is shown, writing `code.py` or `profiles.json` triggers auto-reload. To regenerate `profiles.json`:

```sh
python3 -c "import json;d=json.load(open('spec/profiles.default.json'));open('firmware/profiles.json','w').write(json.dumps(d,separators=(',',':')))"
```

## How profiles load

1. At boot, `/profiles.json` is streamed (`scan_json`): the file is read in 512-byte
   chunks and each element of `"profiles"` is `json.loads`-ed on its own, so only one
   profile's dict is ever in RAM. `settings` is applied the same way.
2. Each profile is compiled into tuples. Key names become `Keycode` ints (stored as
   `bytes`), media names become consumer codes, and host actions become their compact
   JSON string, ready for `RUN`. Identical actions, labels, keys and knobs are shared.
   The dicts are then dropped. Key tuple: `(label, toast, tap, hold, confirm, double,
   doubleToast)` (`double` is dropped on confirm keys; an empty `doubleToast` becomes
   `<LABEL> X2`); knob tuple: `(label, left, right, fastLeft, fastRight, press, doublePress)`.
   Profile tuple: `(id, name, apps, color, onEnter, knob, keys, picker)`; `picker` is
   `PK_ALWAYS` 0 / `PK_APP` 1 / `PK_NEVER` 2, with `"auto"` (or a missing/unknown value)
   resolved at load time to always (no apps) or app. Profiles with `"enabled": false` are
   skipped before compiling (no ERR; all disabled = built-in profile with
   `ERR ... no enabled profiles`).
3. Invalid entries never crash the pad. A bad action becomes "none", a bad key becomes
   empty, and a profile with no id (or a duplicate id) is skipped. Missing keys are padded to 6.
   Each problem is reported as `ERR profiles.json: <where>: <reason>`. Errors are printed
   on the console, sent after the boot `CUTPAD` line, and re-sent after every `HELLO`.
   The pad shows a `PROFILE ERR` toast for 3 s.

## Fallback

If the file is missing, is not valid JSON, or has no valid profiles, the pad uses a
built-in `desktop` profile: VOLUME knob with play/pause on tap, and keys PREV PLAY NEXT /
MUTE VOL- VOL+. It sends `ERR`, shows `PROFILE ERR` and "built-in profile" on screen, and
`HELLO` reports 1 profile. If RAM runs out part-way through, the profiles that fit are
kept and the ERR says `too large for RAM, loaded first N profiles`.

## Knob profile picker (2.6.0)

Knob hold + turn builds `pick` (profile indexes) at the first detent with `picker_list()`:
every profile if `pickerMode` is `"all"`, no `APP` has been seen, or the host heartbeat is
older than `HOST_TIMEOUT`; otherwise, in pad order, the current profile, `PK_ALWAYS`
profiles, and `PK_APP` profiles whose `apps` match `host_app`. Turning moves `pick_at`
(wrapping); `preview_i = pick[pick_at]`. The middle shows `< NAME >` and
`<pos>/<count> release to pick`, or `only profile here` when the list is just the current
profile (release then does nothing). Releasing clears `pick`. Costs about 0.5 KB of RAM.

## Live value (`VALUE`, spec §7)

`VALUE <n> <text>` (n = `0`–`100` or `-`) makes the idle middle area show `<text>` big
(first 10 chars) and, for a number, a 100×5 px bar (outline + n% fill) where the small
hint line is. Bare `VALUE` clears it; a profile change clears it too. A bad number or a
missing text gets `ERR bad VALUE ...`. Toasts, the scrub hint, shuttle arrows, `LAYER?`
and the profile chooser still win, and the VALUE comes back when they end. While a VALUE
is shown, a plain knob turn never toasts (key taps still do), so the user sees the level
the host sends back. The bar is three `vectorio` rectangles made once at boot; only the
fill width and `hidden` flags change. It costs about 1.5 KB of RAM.

## Memory notes (measured on the device)

- Factory set (15 profiles, 18.8 KB JSON): loads in about 0.95 s and compiles to about 16 KB.
  `gc.mem_free()` is about 98 KB after the display is up, and about 94 KB at runtime.
- 45 profiles (56 KB JSON): loads in 2.9 s, 39 KB compiled, about 72 KB free.
- 120 profiles (150 KB JSON): loads the first 73, sends an ERR, and keeps about 50 KB free.
- While loading, 40 KB is held back in 8 KB chunks, so a huge file runs out of memory
  in the loader (handled) and not later in the display or HID code.
- The CircuitPython 10 heap grows on demand, so `gc.mem_free()` understates what can be
  allocated. Send `MEM` on the data port to print free, allocated and probed-allocatable
  bytes on the console.

## Protocol notes and debugging

- Host lines are read without blocking. Writes happen only when `usb_cdc.data.connected`
  and use `write_timeout = 0`. HID sends are wrapped in `try/except OSError`.
- Any line from the host counts as a heartbeat. Host actions send `RUN <json>` only if a
  line arrived in the last 6 s. Otherwise the pad shows `NO APP`.
- `DEBUG = True` in `code.py` enables the test-only `SIM <0-5|knob> DOWN|UP` and
  `SIM TURN <n>` commands, which simulate key presses, and prints `MID '<text>' bar <w>` on
  the console whenever the middle text or bar width changes. It also switches to a dry run:
  HID reports are printed on the console and not sent. Leave it `False` on the device.
- The console (REPL) is the lower-numbered `/dev/cu.usbmodem*` and data is the higher one.
  Tracebacks and load errors appear on the console.
