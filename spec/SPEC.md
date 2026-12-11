# CUTPAD v2 — shared spec (firmware ⇄ Mac app)

Hardware: Seeed XIAO RP2040, CircuitPython 10.2.1. 6 keys (B1..B6 = D10 D9 D8 D3 D6 D7,
active-low), EC11 encoder (A/B = D0/D1, push = D2), SSD1306 128×64 at I2C 0x3C
(SDA D4, SCL D5), 1 NeoPixel. Keys shown on screen as a 3×2 grid: `B1 B2 B3` / `B4 B5 B6`.

The design is Stream-Deck-like: **profiles** (one per app, several "pages" per app
allowed), owned and edited in the Mac app, stored on the device so it also works with
no app running.

## 1. Files

| Where | What |
|---|---|
| Mac: `~/Library/Application Support/CutPad/profiles.json` | Source of truth, edited by the app |
| Device: `/profiles.json` on the pad's flash | Copy the app sends ("Apply to Pad"). Written compact (no whitespace), enabled profiles only. The pad then reloads its code to pick it up. |
| `spec/profiles.default.json` | Factory default set. The app seeds from it on first run; the firmware falls back to a tiny built-in profile if `/profiles.json` is missing or invalid. |

Normally `boot.py` hides the CIRCUITPY drive (no disk on the Mac) and makes the filesystem
writable by the firmware; the app then sends the file over the data serial port (`PUT`, §3) and
reads it back with `GET`. The pad says so with `FS` in its hello. For firmware updates the drive
is shown for one boot (hold the knob while plugging in, or `DRIVE`, §3); with the drive shown the
firmware can't write files, there is no `FS`, and the app writes the drive instead: it finds it as
a mounted volume containing `boot_out.txt` whose text contains `CircuitPython` (normally
`/Volumes/CIRCUITPY`), writes `profiles.json.tmp`, then renames it (CircuitPython auto-reloads).

## 2. profiles.json schema

```jsonc
{
  "version": 1,
  "settings": {
    "brightness": 0.15,          // NeoPixel 0..1
    "fastSpinMs": 35,            // detent interval below which knob uses turn.fastLeft/fastRight
    "knobTapMs": 450,            // knob press shorter than this (no turn) = knob.press
    "doubleTapMs": 300,          // double tap window (150-800), from the first release to the
                                 //   second press; only keys with `double` / a knob with `doublePress`
    "fallbackProfile": "desktop",// profile for apps that match nothing
    "autoMeeting": true,         // app: pin a meeting profile while mic/camera is in use
    "meetingUrls": {"meet.google.com": "meet", "zoom.us": "zoom-web", "app.zoom.us": "zoom-web"},
                                 // URL host (suffix match) of a browser tab -> profile to pin
    "meetingDefault": "meet",    // pinned when mic/camera is in use but no URL matched
    "bootAnimation": true,       // CUTPAD wordmark animation (~1.2 s) at power-up/reload
    "screenDimSec": 30,          // idle seconds before the OLED dims; 0 = never (0-3600)
    "screenSleepSec": 120,       // idle seconds before the screensaver starts; 0 = never (0-7200)
    "screenSaver": "snake",      // while asleep: "snake" (self-playing) | "bounce" (CUTPAD logo)
                                 //   | "stars" (starfield) | "life" (Game of Life) | "matrix" (digital rain)
                                 //   | "pong" (self-playing) | "lines" (bouncing line trails)
                                 //   | "fireworks" | "about" (made by Abhiram + live device facts)
                                 //   | "cycle" (next saver at every sleep and every 5 min) | "off" (panel off)
    "macSleepScreen": "about",   // shown while the Mac's display sleeps or it is locked (host SLEEP); same names
    "screenOffSec": 1800,        // idle seconds before the panel turns fully off; 0 = never (0-86400)
    "ledSleep": true,            // NeoPixel off while asleep
    "pickerMode": "smart"        // knob hold+turn list: "smart" (per Profile.picker, see §4)
                                 //   | "all" (every profile on the pad, as before 2.6.0)
  },
  "profiles": [ Profile, ... ]
}
```

**Profile**
```jsonc
{
  "id": "resolve-edit",          // unique, [a-z0-9-], ≤24 chars
  "name": "EDIT",                // header text, ≤10 chars
  "apps": ["com.blackmagic-design.DaVinciResolve"], // bundle-ID prefixes; [] = manual only
  "enabled": false,              // optional, default true (omitted when true): false = kept on
                                 //   the Mac only; the app leaves it out of the pad's copy and
                                 //   the firmware also skips it if one arrives
  "picker": "auto",              // optional, default "auto" (omitted when auto): when it is in the
                                 //   knob hold+turn picker: "always" | "app" (only while one of
                                 //   its `apps` is frontmost) | "never" | "auto" ("always" if
                                 //   `apps` is [], else "app"). "never" profiles are still reached
                                 //   by profile actions, meeting pinning and app auto-select
  "color": "#0028FF",            // NeoPixel idle colour
  "onEnter": Action|null,        // run only when the user picks this profile by hand AND the
                                 // frontmost app matches `apps` (e.g. jump Resolve's page)
  "knob": {
    "label": "JOG",              // ≤7 chars, shown top-right
    "turn": { "left": Action, "right": Action,
              "fastLeft": Action|null, "fastRight": Action|null },
    "press": Action,             // knob tap
    "doublePress": Action|null   // knob double tap (optional, default null); if set, a single
                                 //   press fires after doubleTapMs (see Key.double)
  },
  "keys": [ Key, Key, Key, Key, Key, Key ]   // exactly 6, B1..B6
}
```

**Key**
```jsonc
{
  "label": "<TRIM",              // ≤6 chars, grid label
  "toast": "RIPPLE HEAD",        // ≤10 chars, shown big when fired ("" = use label)
  "tap": Action,
  "hold": null | { "name": "EDITS", "left": Action, "right": Action },
      // hold key + turn knob = scrub. If a key has `hold`, its tap fires on RELEASE and
      // only if the knob was not turned; otherwise tap fires on PRESS.
  "confirm": false,              // true = must be tapped twice within 1 s (e.g. LEAVE)
  "double": null,                // Action|null (optional): fires on a second tap within
      // settings.doubleTapMs of the first release. The single `tap` then fires when that window
      // ends (or as soon as another key or the knob is used) instead of at once — the delay is
      // only for keys that have a `double`. Not allowed together with `confirm: true` (the app
      // rejects it; the device ignores `double` on confirm keys).
  "doubleToast": "",             // ≤10 chars, shown when `double` fires ("" = "<LABEL> X2")
  "bind": null                   // dynamic label source the app keeps updated: "mic" | "cam" | "clock" | null
}
```

**Action** — one of:
```jsonc
{"type":"none"}
{"type":"keys","keys":["CMD","SHIFT","LEFT_BRACKET"]}     // device HID chord
{"type":"media","code":"PLAY_PAUSE"}                       // device consumer-control
{"type":"text","text":"hello"}                             // device types it (US layout, ASCII)
{"type":"shuttle","step":1}                                // J/K/L shuttle: +1/-1 notch, 0 = stop (K)
{"type":"profile","to":"next"}                             // "next"|"prev"|<profile id>
{"type":"multi","steps":[Action,...],"delayMs":40}         // run in order
{"type":"host","action":"open_app","arg":"com.apple.Music"} // forwarded to the Mac app
```

Key names for `keys` (device maps these to adafruit_hid `Keycode`):
modifiers `CMD` `OPT` `SHIFT` `CTRL` (also accepted: `GUI` `ALT` `COMMAND` `OPTION` `CONTROL`);
`A`–`Z`, `ZERO`–`NINE`, `F1`–`F12`, `ENTER` `ESCAPE` `BACKSPACE` (⌫) `DELETE` (⌦ forward
delete) `TAB` `SPACE` `MINUS` `EQUALS` `LEFT_BRACKET` `RIGHT_BRACKET` `BACKSLASH`
`SEMICOLON` `QUOTE` `GRAVE_ACCENT` `COMMA` `PERIOD` `FORWARD_SLASH` `LEFT_ARROW`
`RIGHT_ARROW` `UP_ARROW` `DOWN_ARROW` `HOME` `END` `PAGE_UP` `PAGE_DOWN`.

Media codes: `PLAY_PAUSE` `SCAN_NEXT_TRACK` `SCAN_PREVIOUS_TRACK` `STOP` `MUTE`
`VOLUME_INCREMENT` `VOLUME_DECREMENT` `BRIGHTNESS_INCREMENT` `BRIGHTNESS_DECREMENT`.

Host actions (`type: host`), executed by the Mac app:
`open_app` (arg: bundle ID or app path) · `open_url` (arg: URL) · `shell` (arg: command,
run with `/bin/zsh -lc`) · `applescript` (arg: source) · `shortcut` (arg: Shortcuts.app
shortcut name) · `mic_toggle` · `mic_mute` · `mic_unmute` (system default input device, or the browser call
via §6) · `meeting_cam` · `meeting_hand` · `meeting_leave` (browser call via §6).
If no app is connected, the device shows toast `NO APP` for host actions.

## 3. Serial protocol

Transport: the CircuitPython **data** CDC port (USB interface name
`CircuitPython CDC2 data`; `boot.py` enables it). UTF-8 lines ending `\n`. Unknown lines
are ignored. Fields separated by one space; the last field may contain spaces.

Host → device
| Line | Meaning |
|---|---|
| `HELLO` | Device replies `CUTPAD 2 <fwVersion> <profileCount> [FS]` then `PROFILE ...`. `FS`: the drive is hidden and the firmware can write files, so profiles go over this port (`PUT`/`GET`). |
| `APP <bundleId>` | Frontmost app (sent on change and as a 2 s heartbeat). Device selects a profile: if pinned, ignore; else the last profile used for this app if it still matches, else the first profile whose `apps` prefix-matches, else `settings.fallbackProfile`. |
| `PROFILE <id>` | Switch to profile (like a manual pick but never runs `onEnter`) |
| `PIN <id>` / `UNPIN` | Pin a profile regardless of `APP` (meeting mode; see §5). `UNPIN` re-evaluates the last `APP`. Manual knob picks still work while pinned. |
| `LABEL <slot> <text>` | Override label of slot `0`–`5` or `knob` in the current profile. Empty text clears. Overrides reset on profile change. |
| `STATE <slot> <0\|1>` | 1 = draw that key label inverted (e.g. mic muted). Reset on profile change. |
| `TOAST <text>` | Show text big for 0.7 s |
| `RELOAD` | `supervisor.reload()` |
| `SLEEP` | Sleep now: start `settings.macSleepScreen` (default `about`; app sends it when the Mac's display sleeps or the screen locks). If the idle `screenSaver` is running it switches to `macSleepScreen`; ignored if that is already showing. |
| `WAKE` | Wake now (Mac display wakes / unlocks); resets the idle timer. |
| `SAVER <name> [sec]` | Preview screensaver `snake`\|`bounce`\|`stars`\|`life`\|`matrix`\|`pong`\|`lines`\|`fireworks`\|`about`\|`cycle`\|`off` for `sec` seconds (1–600, default 10; `cycle` shows the next saver every 4 s) at full contrast, LED unchanged, then back to the UI. Any input ends it (swallowed). Not reported as `SLEEP`. Bad name/seconds → `ERR bad SAVER <arg>`. |
| `BOOTANIM` | Replay the boot animation (~1.2 s; the pad is busy meanwhile, input is queued). |
| `PUT <size> <crc32>` · `PUTD <base64>`… · `PUTEND` | New `/profiles.json` (only with `FS`): `size` bytes, CRC-32 (IEEE, as zlib) in 8 hex digits, then the bytes as base64 lines of ≤384 bytes each, then `PUTEND`. The pad writes `/profiles.json.tmp`, checks size and CRC, renames it over `/profiles.json`, replies `PUT OK <size>` and reloads (it says hello again). Any failure: `ERR PUT <reason>` and the old file stays; lines after an error, and a transfer idle for 5 s, are dropped. The host may stream all lines without waiting. |
| `GET` | The pad sends its `/profiles.json`: `FILE <size> <crc32>`, `FILED <base64>` lines (≤384 bytes each), `FILE END`; or `FILE NONE`. |
| `DRIVE` | Show the CIRCUITPY drive for one boot (firmware updates): the pad writes `/drive_once`, replies `DRIVE OK` and resets; `boot.py` removes the marker and leaves the drive visible until the next reset or replug. Without `FS`: `ERR DRIVE drive already shown`. |

Device → host
| Line | Meaning |
|---|---|
| `CUTPAD 2 <fw> <n>` | Hello reply; also sent once on boot if the port is open |
| `PROFILE <id> <name>` | Sent whenever the active profile changes (and after HELLO). Host re-sends its LABEL/STATE binds after this. |
| `RUN <json>` | Execute this host Action (compact JSON of the action object) |
| `EV KEY <0-5> DOWN\|UP` | Raw key events (for the app's live view / "press a key to select it") |
| `EV KNOB <+n\|-n>` · `EV KNOB DOWN\|UP` | Raw knob events |
| `ERR <text>` | e.g. `ERR profiles.json: <reason>` |
| `SLEEP 1` / `SLEEP 0` | The screen went to sleep (saver or panel off) / woke up. `SLEEP 1` is repeated after `HELLO` while asleep. |
| `PUT OK <size>` · `FILE …` · `DRIVE OK` | Replies to `PUT`, `GET`, `DRIVE` (above) |

Device writes only when `usb_cdc.data.connected`, with `write_timeout = 0` (never block), except
while answering `GET`, when it waits up to 1 s per line for the host to read.
Host considers the device gone if a write fails; reconnects every 2 s.

## 4. Device UI

Header bar (inverted): profile name left; right: `*` if a host heartbeat arrived in the
last 6 s, then knob label (or `PIN` marker when pinned). Middle: big text — toast,
scrub name while a hold-key is held (`turn knob`), shuttle arrows, `LAYER?` while the knob
is held, `< NAME >` while choosing, else knob label. Bottom: 3×2 key labels, inverted when
STATE=1. NeoPixel: profile colour; white flash on actions; green/orange while shuttling.

Knob: turn = `knob.turn` (fast spin → fastLeft/Right if set); tap = `knob.press`;
hold + turn = choose a profile (release to confirm; runs `onEnter`). The list is built when the
turn starts, in pad order: with `pickerMode` `"smart"` it holds the profiles whose `picker` is
`always`, the `app` ones matching the frontmost app, and always the current profile; with
`pickerMode` `"all"`, or when no host app is known (no `APP` line within the 6 s heartbeat
timeout), every profile. Turning steps through it and wraps. While choosing the middle shows
`< NAME >` with `2/5 release to pick` below (position/count). If only the current profile
qualifies it shows `< NAME >` / `only profile here` and the release does nothing.

Double tap: a key with `double` (and no `confirm`) does not fire on press. Releasing it after
less than `knobTapMs` (and without a hold scrub) starts a `doubleTapMs` wait during which
nothing new is shown; a second press of the same key within the wait fires `double` at once
(toast `doubleToast`, or `<LABEL> X2`) and its release is ignored; when the wait ends the
single `tap` fires with its normal toast. A longer press, or one used for a hold scrub, fires
neither. Pressing another key or the knob, or turning the knob, during the wait fires the
pending tap first. The knob button with `doublePress` works the same way for short presses
without a turn (`knob.press` after the wait, `doublePress` on the second press); a turn while
waiting fires the pending press first; hold + turn (profile picker) is unchanged; while
shuttling, a knob press still just stops the shuttle. Keys without `double` behave as before
(tap on press, or on release for hold keys). `EV` lines are unchanged.
Last manual profile per app is remembered; current profile index persists in `nvm`.

Boot: unless `settings.bootAnimation` is false, "CUTPAD" is wiped in left to right with an
underline, then `v<fw>` shows (~1.2 s) before the UI. After the animation there is no
`>PROFILE` toast (the header shows the profile); `PROFILE ERR` still shows if loading failed.

Idle, dim and sleep: idle time is reset by key presses, knob turns/presses and visible host
activity (`TOAST`, `PROFILE`, a `PIN`/`UNPIN`/`APP` that changes the profile, a `VALUE` that
changes). `APP` heartbeats, `LABEL` and `STATE` do not reset it. Timers run independently from
the last activity: after `screenDimSec` the OLED contrast drops (input then wakes it **and**
acts); after `screenSleepSec` the normal UI is replaced by `screenSaver` at low contrast and
the device sends `SLEEP 1`; after `screenOffSec` the saver stops and the panel is switched off
(`display.sleep()`). While asleep (saver or off) the NeoPixel is off if `ledSleep`. Any key
press, knob press or knob turn while asleep only wakes the screen: the press and its release
are swallowed (no action, no `EV`); knob steps in the first 0.15 s after a wake are dropped, and
turning acts normally after that (continued turning is not held back). `TOAST`, `PROFILE`, `WAKE` and a `PIN`/`UNPIN` that changes the profile wake
it too; then the device sends `SLEEP 0`. Savers: **snake** plays itself on a 32×16 grid
(~11 fps, chases food while keeping room to escape, restarts at length 96 or when stuck);
**bounce** drifts a small CUTPAD label diagonally off the edges; **stars** is a 32-star
parallax field; **life** is Conway's Game of Life on a wrapping 32×16 grid (~8 fps, random
soup, reseeded when it dies, settles to period 1/2 or after 500 generations); **matrix** is
falling glyph rain in 32 columns; **pong** is two imperfect AI paddles (a miss shows the score
for ~1 s, then a new serve); **lines** is two bouncing lines with a 7-step trail (Qix/Mystify);
**fireworks** launches rockets that burst into falling, flickering sparks; **about** shows
"MADE BY ABHIRAM" over a rule and four lines of facts about the pad, a new page every 3.5 s
(firmware and CircuitPython versions, RP2040 cores and clock, CPU temperature, uptime, free RAM,
key presses and knob clicks since boot, profile count, the hardware), shifting a few pixels each
page. **cycle** is not a
saver: each sleep starts the next of snake, bounce, stars, life, matrix, pong, lines,
fireworks (in that order), and while asleep it moves on every 5 minutes. All keep moving, so
no pixel stays lit for long (burn-in).

## 5. Meeting mode (Mac app)

Meetings are Google Meet and Zoom **in a browser**, so the frontmost app does not
identify them. The app:
1. Watches the default input device (CoreAudio `kAudioDevicePropertyDeviceIsRunningSomewhere`)
   and cameras (CoreMediaIO `kCMIODevicePropertyDeviceIsRunningSomewhere`). "In use" must
   hold for 3 s to start a meeting and be off for 8 s to end it (ignores Siri/dictation blips).
2. On start, reads open tab URLs from running browsers via AppleScript (Chrome-family:
   `URL of tabs of windows`; Safari: `URL of tabs of windows`; Dia/Arc if scriptable) and
   picks the first `settings.meetingUrls` host match, else `settings.meetingDefault`.
   If no tab matched: pin `settings.meetingDefault` only when a CAMERA is in use (some apps, e.g. voice-note
   apps, hold the mic open permanently, so mic use alone is not a meeting).
   Then sends `PIN <id>`. On end, `UNPIN`. Re-checks URLs every 10 s during a meeting.
3. Mic mute is system-level (`mic_toggle`): mute the default input device
   (`kAudioDevicePropertyMute`, input scope; if unsupported, set input volume scalar to 0
   and restore). This works the same for Meet and Zoom web. The app pushes
   `LABEL <slot> MUTED|MIC ON` and `STATE <slot> 1|0` for every key with `"bind":"mic"`
   whenever the mute state or the profile changes.
4. `"bind":"clock"` keys get `LABEL <slot> HH:MM` each minute.

## 6. Meeting bridge (browser extension ⇄ Mac app)

Muting inside Meet/Zoom (their button, ⌘D, etc.) does not change the system mic, and Dia
refuses AppleScript JavaScript. So a Chromium MV3 extension (`extension/`, loaded unpacked in
Dia and/or Chrome) reports the real in-call state and can press the site's buttons, even in
a background tab.

Transport: WebSocket `ws://127.0.0.1:47613/bridge`, server = CutPad.app, client = the
extension's background service worker (reconnects with backoff 1 s → 10 s, then every 30 s via chrome.alarms; sends
`{"type":"ping"}` every 20 s to keep the worker alive). The app accepts only connections whose
`Origin` starts with `chrome-extension://` (web pages cannot forge it). Several browsers may
connect at once. JSON text frames:

Extension → app
```jsonc
{"type":"hello","version":1,"browser":"Dia"}            // browser: from navigator.userAgentData brands or UA
{"type":"state","tab":"<browser>:<tabId>","site":"meet"|"zoom","inCall":true,
 "mic":"on"|"off"|"unknown","cam":"on"|"off"|"unknown","hand":"up"|"down"|"unknown",
 "title":"<meeting title or code>","visible":true}       // sent on every change + every 5 s while inCall
{"type":"gone","tab":"<browser>:<tabId>"}                // tab closed / navigated away / call ended page
{"type":"result","id":"<cmd id>","ok":true,"error":null}
{"type":"ping"}
```
App → extension
```jsonc
{"type":"command","id":"<uuid>","tab":"<browser>:<tabId>",
 "action":"mic_toggle"|"mic_mute"|"mic_unmute"|"cam_toggle"|"hand_toggle"|"leave"}
{"type":"pong"}
```
Clicking is done by the content script on the site's own buttons (no keystrokes), so it
works when the tab is not focused. `leave` clicks the site's leave button.

App behaviour:
- Active call = most recently updated `state` with `inCall:true` (states older than 15 s are
  dropped). While one exists: meeting mode is ON immediately (no mic heuristic), pinned profile =
  `settings.meetingUrls` lookup by site (`meet` → host `meet.google.com`, `zoom` → `zoom.us`).
  The mic/camera heuristic of §5 is used only when no extension is connected.
- `bind:"mic"` shows the call's `mic` (MUTED when off) if known, else system mute state.
  Shown muted if EITHER the site mic is off OR the system mic is muted.
- `bind:"cam"` shows `CAM ON` / `CAM OFF` (inverted when off); `CAM ?` when unknown/no call.
- Host actions: `mic_toggle` → bridge `mic_toggle` on the active call if any, else system mute.
  New: `meeting_cam` (bridge `cam_toggle`), `meeting_hand` (`hand_toggle`), `meeting_leave`
  (`leave`). With no active call they return an error (device toast).

## 7. Live state mirroring (everything on the pad reflects the real Mac state)

Host → device, new line:
| Line | Meaning |
|---|---|
| `VALUE <n> <text>` | Idle middle area of the current profile shows `<text>` big (≤10 chars) and, when `<n>` is 0–100, a horizontal bar (filled n%) below it, replacing the small "tap knob" hint. `<n>` = `-` means text only. Reset on profile change. Toasts, scrub hints, shuttle and the profile chooser still take priority; the VALUE comes back when they end. |
| `VALUE` | Clear it (back to the knob label). |

Device behaviour: after a knob turn in a profile that has a VALUE, keep showing the VALUE (no
toast for knob turns), so turning the volume knob shows the real level the host sends back.

App pushes (all live, from CoreAudio/CoreMediaIO listeners, never polling faster than 4 Hz):
- Knob turn actions are media `VOLUME_DECREMENT`/`VOLUME_INCREMENT` → `VALUE <vol> VOL <vol>%`
  or `VALUE <vol> MUTED` from the default OUTPUT device (volume scalar + mute; follow default
  device changes; if the device has no volume control, `VALUE - NO VOL`).
- `bind:"speaker"` → `MUTED` (inverted) / `MUTE` from the default output mute.
- `bind:"cam"` → from the bridge call if any (§6), else `CAM ON` when any camera is running
  (system camera in use), else `CAM OFF`.
- `bind:"mic"` (§6), `bind:"clock"` (§5) unchanged.

Profiles also sync device → app: on connect the app reads the pad's `profiles.json` (`GET`, or the drive). If it
differs from the local copy and the local copy was never edited (equal to the bundled default),
it imports the device copy automatically; otherwise the Device pane shows "Device has different
profiles" with **Import from device** and **Send to device** buttons.

## 8. Meeting fallback without the extension

Host → device: `KEYS <name> [<name>...]` types that chord on the pad (names as in §2; ≤6),
`ERR bad KEYS …` otherwise. When no extension call exists, the app handles `mic_toggle`,
`meeting_cam`, `meeting_hand`, `meeting_leave` by finding the Meet call tab
(`meet.google.com/abc-defg-hij`) or Zoom web client tab (`…zoom.us/…/wc/…`) via AppleScript
(Dia: every profile's tabs; Chrome-family: windows), focusing it, waiting until the browser is
frontmost, sending `KEYS` with the site shortcut (Meet ⌘D / ⌘E / ⌃⌘H / ⌘W; Zoom ⌥A / ⌥V / ⌥Y /
⌘W), then re-activating the previous app. NOT for Dia: Dia binds ⌘E (and possibly other Meet
shortcuts) to its own commands (verified: ⌘E opened Dia's chat), so in Dia the app returns
"needs extension": MIC falls back to the system mic, the others toast `NEED EXT`. `mic_toggle` uses the system mic only when no
meeting tab exists. Without the extension the site's mute state can't be read: MIC shows
`MIC ?` during a detected call; CAM uses the Mac's camera-in-use state.

## 9. Control API (for AI agents, scripts and the `cutpad` CLI)

The running CutPad.app listens on a Unix domain socket
`~/Library/Application Support/CutPad/control.sock` (mode 0600, the user's own account only;
removed on quit; recreated if stale). Framing: one JSON object per line (UTF-8, `\n`).
Request `{"id":<int|string>,"method":"<name>","params":{…}}` → response
`{"id":…,"result":…}` or `{"id":…,"error":{"code":<int>,"message":"…","details":…}}`.
Error codes: -32601 unknown method, -32602 bad params, 1 not found, 2 validation failed
(details = list of problems), 3 pad not connected, 4 busy/timeout.

All edits go through the app's ProfileStore exactly like UI edits: the editor window updates
live and changes autosave on the Mac; they go to the pad on Apply to Pad / `sync` (auto-sync is an opt-in app setting) (§1). Profile/key JSON uses the
§2 schema. Slots are `1`–`6` (B1..B6, row-major: 1 2 3 / 4 5 6) or `"knob"`.

| Method | Params | Result |
|---|---|---|
| `status` | – | `{app:{version}, pad:{connected, firmware, port, profile:{id,name}|null, pinned}, sync:{state, detail}, bridge:{clients:[browser], call:{site,mic,cam}|null}, meeting:{active, profile}}` |
| `profiles.list` | – | `[{id, name, apps:[bundleID], color, onPad:bool}]` in order |
| `profiles.get` | `{id}` | Profile JSON (§2) |
| `profiles.put` | `{profile}` | create or replace by `profile.id`; validated; `{id, warnings:[…]}` |
| `profiles.create` | `{name, apps?:[bundleID], template?:<template id>, copyFrom?:<profile id>, id?}` | `{id}` (id derived from name if absent, made unique) |
| `profiles.delete` | `{id}` | `{deleted:true}` |
| `profiles.move` | `{id, index}` (0-based) | `{order:[id]}` |
| `profiles.rename` | `{id, name?, newId?}` | `{id}` (references to the old id are updated) |
| `slots.get` | `{profile, slot}` | Key or Knob JSON |
| `slots.set` | `{profile, slot, preset?:<preset id>, key?:Key, knob?:Knob, label?, toast?}` | the new slot JSON. `preset` applies a library preset (key or knob preset matching the slot); `key`/`knob` replace it; `label`/`toast` override after that; when the action changes and no label is given, the label/toast are suggested (LabelSuggest). |
| `slots.clear` | `{profile, slot}` | `{cleared:true}` |
| `slots.swap` | `{profile, a, b}` (key slots only) | `{swapped:true}` |
| `presets.list` | `{kind?:"key"|"knob"|"template", category?, query?, limit?}` | `[{id, kind, title, category, subtitle, label}]` |
| `apps.list` | `{query?, limit?}` | installed apps `[{bundleID, name, path}]` |
| `validate` | `{doc?}` (default: current) | `{errors:[…], warnings:[…]}` |
| `sync` | `{wait?:true}` | pushes now; `{state, detail}` |
| `pad.show` | `{profile}` | switch the pad to that profile now (`PROFILE` line) |
| `settings.get` / `settings.set` | – / `{settings: partial}` | Settings JSON (§2 `settings`) |
| `export` | `{ids?}` | ProfilesDoc JSON with those profiles (all if omitted) |
| `import` | `{doc, replace?:false}` | `{ids:[…]}` (clashing ids renamed unless replace) |
| `undo` | – | undoes the last API or UI change if possible; `{undone:bool}` |

CLI: `cutpad <command>` (bundled in `CutPad.app/Contents/Helpers/cutpad`, linked onto PATH by
the installer) mirrors these methods with friendly flags and `--json` output, launches the
app if it is not running, and `cutpad mcp` runs a stdio MCP server exposing the same
operations as tools for AI agents. `AGENTS.md` at the repo root documents both.
