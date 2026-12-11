# CutPad.app

CutPad.app is a native SwiftUI menu-bar app for macOS 14 or later. It edits the pad's profiles, syncs them, switches profiles by app, mirrors live state onto the OLED, runs Mac-side actions, handles meetings and exposes a local control API for the `cutpad` CLI and MCP server.

## Build and install

Requirements: macOS 14+, Xcode or the Command Line Tools (Swift 5.10+), Python 3 (used by the build to check the default profiles).

```sh
cd app
./build_app.sh             # build app/build/CutPad.app (release, stripped, signed; symbols in build/CutPad.dSYM)
./build_app.sh --test      # run the headless self-test first
./build_app.sh --dmg       # also make build/CutPad-<version>.dmg (drag CutPad onto Applications)
./build_app.sh --install   # quit CutPad, install it, link the cutpad CLI, relaunch
packaging/uninstall.sh     # remove the app, profiles, login item and permissions (asks first; --yes skips)
```

Flags can be combined, for example `./build_app.sh --test --install`.

- `--install` copies the app to `/Applications` if you can write there (admin users can, without sudo), otherwise to `~/Applications`, and removes an older `~/Applications/CutPad.app`.
- It also links the bundled CLI (`CutPad.app/Contents/Helpers/cutpad`) to `/usr/local/bin/cutpad`, or `~/.local/bin/cutpad` if `/usr/local/bin` isn't writable. The script tells you if that folder isn't on your `PATH`.
- The app bundles a copy of `extension/`, so **Setup › Show Extension Folder** can reveal it for "Load unpacked".
- The version lives in `app/packaging/VERSION`. The icon is drawn by `packaging/make_icon.swift`; run `packaging/make_icon.sh` to regenerate `Resources/AppIcon.icns`.
- Build options: `CUTPAD_SWIFT_OPT=Osize` optimizes for size; `CUTPAD_SCRATCH` sets the SwiftPM scratch folder.

### Signing

The build signs with the first **Developer ID Application** or **Apple Development** certificate in your keychain, using the hardened runtime and the identifier `com.cutpad.app`. A stable signature lets macOS keep CutPad's permissions across rebuilds.

- No certificate? The build falls back to ad-hoc signing. It works, but macOS forgets CutPad's permissions after every rebuild. A free Apple Development certificate from Xcode (Settings › Accounts) is enough to fix that.
- Set `CUTPAD_SIGN_IDENTITY` to choose a specific identity, or `-` to force ad-hoc.
- The app isn't notarized. A copy downloaded from the internet needs right-click › **Open** the first time; builds you make yourself open normally.

### Launch at login

Turned on automatically the first time CutPad runs from an Applications folder. Turn it off in **Settings › General**.

## Permissions

The pad's keys reach apps as a normal USB keyboard, so CutPad doesn't need Accessibility access. macOS asks for these only when a feature first needs them:

| Permission | When | Why |
|---|---|---|
| Automation › your browser (Chrome, Safari, Dia, ...) | first meeting check | read open tab URLs to spot a Meet or Zoom call and pick the profile |
| Automation › other apps | first time a custom AppleScript action targets them | run your action |
| Screen Recording | first meeting screenshot (SHOT) | capture just the meeting window |

If you denied one, turn it on in **System Settings › Privacy & Security**, then quit and reopen CutPad. To start over: `tccutil reset All com.cutpad.app`.

## First run

<p align="center"><img src="images/setup-window.png" alt="Setup checklist" width="420"></p>

The **Setup** window (menu bar › Setup…) checks that the pad is connected, its profiles are in sync, the browser extension is connected, the browser and Screen Recording permissions are granted and launch at login is on. Each item that needs attention has a button that fixes it.

On first launch CutPad seeds your profiles from the factory set. If the pad already holds different profiles and yours were never edited, CutPad imports the pad's copy; otherwise it asks whether to **Import from Pad** or **Send to Pad**.

Your profiles live in `~/Library/Application Support/CutPad/profiles.json`. The pad's copy is `profiles.json` on its flash; CutPad sends it over USB serial (the pad hides its CIRCUITPY drive).

## The menu bar

<p align="center"><img src="images/menu-bar.png" alt="Menu bar menu" width="250"></p>

Shows whether the pad is connected, which profile it shows and the sync state, plus **Switch Profile**, **Edit Current Profile…**, **Open CutPad…**, **Setup…** and **Settings…**.

## The editor

<p align="center"><img src="images/editor-key.png" alt="Editor window" width="760"></p>

- **Sidebar:** your profiles in pad order, with the apps each is bound to. Drag to reorder; **+** adds a profile. The **Send to pad** switch next to each profile turns it on or off: a profile that's off stays on the Mac (you can still edit it) but isn't sent to the pad on Apply to Pad. Some factory profiles start off; turn on the ones you use.
- **On the Pad** (profile settings): the same **Send to pad** switch, and **Knob picker**: when the profile is listed when you hold the knob and turn. **Automatic** lists manual profiles always and app profiles only while their app is in front; **Always**, **Only in its apps** and **Never** override that. The profile on screen is always listed. See [profiles.md](profiles.md#the-knob-picker).
- **Pad:** a live picture of the pad and its OLED. Click a key or the knob to edit it. With "Press a key on the pad to select it in the editor" on (Settings › General), pressing a real key does the same.
- **Inspector:** label (the editor shows how it fits on the OLED), what happens when pressed, and under **Advanced** the toast, double-tap confirm, hold + turn scrub and live label.
- **Double-click:** a key can do a second thing when you tap it twice quickly (for example UNDO, and REDO on a double click), with its own toast. The knob can have a double press too. Only keys with a double-click action wait: a single tap on them fires once the double-click window has passed. Confirm and double-click can't be used on the same key. **Test** runs the action on your Mac.
- **Knob:** pick a knob preset (jog, volume, scroll, tabs, zoom, ...) or set turn left, turn right, fast turns and press one by one.
- **Library** (right panel): about 280 key actions, knob presets and profile templates, grouped by category and searchable. **Drag** an action onto a key or the knob, or double-click to put it on the selected slot. Actions for apps you don't have are marked.

<p align="center"><img src="images/action-library.png" alt="Action library" width="200">&nbsp;&nbsp;<img src="images/editor-new-profile.png" alt="New profile templates" width="560"></p>

- **New profile:** choose the app it's for (or "any app, by hand"), then a starting layout: Blank, Copy of the current profile, Generic App, Media Control, Video Editing, Meeting, Browser, Coding, AI Agent or Photo Culling.
- **Undo** works for editor changes and for changes made through the CLI or MCP.
- **Apply to Pad:** edits are saved on the Mac right away, but go to the pad only when you click **Apply to Pad** in the toolbar (⌘S), or **Apply Changes to Pad** in the menu bar. CutPad then sends your profiles to the pad over USB and the pad reloads them (a few seconds). Settings › General › "Send changes to the pad automatically" brings back automatic sending (off by default).

### Actions

| Kind | Runs on | Examples |
|---|---|---|
| Press keys | pad (USB keyboard) | ⌘B, ⇧⌘[, F12 |
| Media key | pad | play/pause, volume, brightness |
| Type text | pad (US layout, ASCII) | "continue" |
| Shuttle | pad | J/K/L, one notch at a time |
| Switch profile | pad | next, previous, a named profile |
| Several steps | pad and Mac | type text, then Enter |
| Open app or URL | Mac | open Figma, open a web page |
| Shell command, AppleScript, Shortcut | Mac | `pmset displaysleepnow`, a Shortcuts.app shortcut |
| Mic and meeting controls | Mac | toggle mic, camera, raise hand, leave, meeting screenshot |

Pad-side actions work without the app. Mac-side actions need CutPad running; otherwise the pad shows `NO APP`.

## Settings

| Tab | What's there |
|---|---|
| General | Launch at login, automatic sending (off; use Apply to Pad), press-a-key-to-select, open the Setup checklist |
| Meetings | Switch to a meeting profile during calls, which profile for which call website, browser extension status |
| Pad | LED brightness, fast-spin threshold, knob tap time, double-click speed (150–800 ms, default 300), **Knob profile picker** (Smart: the profiles for the app in front plus manual ones; All profiles: every profile on the pad), profile for apps without their own (must be on the pad), and the screen (below) |
| Device | Connection, firmware version, Reload Pad, Sync Now, import and export `.cutpad` files, the serial log, Restore Default Profiles |

<p align="center"><img src="images/settings-pad.png" alt="Pad settings" width="560"></p>

### Screen

OLEDs burn in where the same pixels stay lit for hours, so the pad rests its screen when you leave it alone. The **Screen & Screensaver** page (main window sidebar › Settings; also the menu bar's **Screensaver** menu) sets:

- **Boot animation:** the CutPad animation at power-up or reload (about 1.5 s). **Play** shows it on the pad now.
- **Dim after** (default 30 s): the OLED drops to low contrast. Input wakes it and works as normal.
- **Sleep after** (default 2 min): the screensaver starts: **Snake** (plays itself), **Bounce** (the CutPad logo drifting), **Stars** (a starfield), **Game of Life**, **Matrix rain**, **Pong** (plays itself), **Lines** (bouncing line trails), **Fireworks**, **Cycle** (a different saver each time, changing every 5 min) or **Off** (blank). **Preview** shows it on the pad for 10 seconds.
- **Turn off after** (default 30 min): the screensaver stops and the panel turns fully off.
- **Light off while asleep:** the LED goes dark too.

"Never" turns a timer off. Times count from the last thing you did on the pad: a key, the knob, or something the Mac shows (a toast, a profile switch). While the screen sleeps, the first key press or knob turn only wakes it and fires nothing.

CutPad also follows the Mac: when the display sleeps or the screen locks, the app sends `SLEEP` and the pad shows **When the Mac sleeps** (default: About, which says "Made by Abhiram" and cycles through live facts about the pad: chip, CPU temperature, uptime, free RAM, key presses since boot); when the display wakes or you unlock, it sends `WAKE`. From the shell: `cutpad settings set screenSleepSec=300 screenSaver=stars`.

## Live state on the pad

- The volume knob shows the real output volume as a bar (`VOL 40%`, `MUTED`).
- Keys with a live label show the mic (`MIC ON` / `MUTED`), camera (`CAM ON` / `CAM OFF`), speaker mute or the time, and are drawn inverted when muted or off.
- Updates come from CoreAudio and CoreMediaIO listeners, never polling faster than 4 Hz.

## Meeting mode

Google Meet and Zoom web run in a browser, so the frontmost app doesn't say you're in a call. CutPad finds calls in three ways, best first:

1. **CutPad Meeting Bridge extension** (recommended). Load `extension/` unpacked in any Chromium browser (Chrome, Dia, Arc, Brave, Edge). It reports the call's real mic, camera and hand state and presses Meet's or Zoom's own buttons, even in a background tab. It talks only to `127.0.0.1:47613`. If your browser keeps extensions per profile, load it in every profile you take calls in. After updating it, click reload on its card; open calls don't need a reload. Details: [extension/README.md](../extension/README.md).
2. **Without the extension, in Chrome-family browsers** (not Dia): CutPad finds the call tab by its URL, brings it forward, types the site's shortcut (for example ⌘D in Meet) and switches back. MIC shows `MIC ?` because the site's mute state can't be read.
3. **Mic and camera use**: if no call tab is found, CutPad pins the default meeting profile while a camera is in use. Mic use alone doesn't count, because some apps keep the mic open all the time (for example voice-note apps).

While a call is on, the pad pins MEET or ZOOM whatever app you're in, and unpins when the call ends. MIC and CAM show the live state, HAND raises or lowers your hand (Zoom), SHOT screenshots the meeting window and LEAVE (double tap) leaves. Without the extension, MIC mutes the system microphone and keys that need it show `NEED EXT`.

Choose which profile goes with which website, or turn meeting mode off, in **Settings › Meetings**.

## Control API, CLI and MCP

The running app listens on a Unix socket at `~/Library/Application Support/CutPad/control.sock` (owner-only, mode 0600; nothing listens on the network). The `cutpad` CLI and `cutpad mcp` use it, and every change goes through the same store as the editor, so it validates, autosaves, syncs and can be undone.

```sh
cutpad status
cutpad profile show code
cutpad key set code 5 --shortcut cmd+z --label UNDO
claude mcp add cutpad -- cutpad mcp
```

Full reference: [AGENTS.md](../AGENTS.md). Protocol: [spec/SPEC.md §9](../spec/SPEC.md#9-control-api-for-ai-agents-scripts-and-the-cutpad-cli).

## Troubleshooting

- **Log:** quit CutPad, then run `CUTPAD_DEBUG=1 /Applications/CutPad.app/Contents/MacOS/CutPad` to print the serial log. **Settings › Device** shows the same log.
- **Pad not found:** check that `boot.py` is on CIRCUITPY and that you replugged the pad. `CUTPAD_PORT=/dev/cu.usbmodemXXXX` forces a serial port.
- **Firmware updates:** Settings › Device › **Show CIRCUITPY Drive** (or `cutpad drive`) restarts the pad with its drive visible until you unplug it.
- **Permissions reset after rebuilding:** see [Signing](#signing).
- **Start fresh:** `app/packaging/uninstall.sh` removes the app, your profiles (export them first), its preferences, login item and permissions.
