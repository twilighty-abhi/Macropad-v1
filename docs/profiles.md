# Profiles

A **profile** is one layout for the pad: six keys, the knob, a name for the OLED header and a colour for the LED. Profiles are usually bound to an app and selected automatically when that app is in front. You can have several profiles for the same app (EDIT, FINE and COLOR all belong to DaVinci Resolve) and flip between them by holding the knob and turning it.

The easiest way to edit profiles is the CutPad.app editor ([app.md](app.md)) or the `cutpad` CLI ([AGENTS.md](../AGENTS.md)). This page describes what a profile can do, the file format and the factory set.

## How the pad picks a profile

1. **Pinned profile:** during a meeting, the app pins MEET or ZOOM, whatever app you're in.
2. **Frontmost app:** the profile you last used for this app, if it still matches; otherwise the first profile whose `apps` list matches the app's bundle ID (prefix match).
3. **Fallback:** `settings.fallbackProfile` (DESKTOP by default).

Picking a profile by hand (hold the knob, turn, release) always works, even while one is pinned. A profile picked by hand can also run an `onEnter` action, for example to jump Resolve to the matching page.

Only **enabled** profiles are on the pad. A profile with `"enabled": false` stays in your profiles on the Mac (edit it, keep it for later) but Apply to Pad leaves it out, so the pad never selects it. Turn profiles on and off with the switch in the app's sidebar or `cutpad profile set <id> --enable|--disable`. The fallback profile must stay enabled, and at least one profile must be.

## The knob picker

Hold the knob and turn to pick a profile. With `settings.pickerMode` `"smart"` (the default) the picker lists only the profiles that fit what you're doing, in pad order:

| `picker` | Listed in the knob picker |
|---|---|
| `"auto"` (default) | Like `always` for a manual profile (`apps` is `[]`, e.g. DESKTOP, LAUNCH), like `app` for an app profile |
| `"always"` | Always |
| `"app"` | Only while one of its `apps` is the frontmost app (so EDIT, FINE and COLOR show up in Resolve, not in Figma) |
| `"never"` | Never. It is still reached by `profile` actions, meeting pinning and app auto-select |

The profile on screen is always in the list, so the picker starts on it. If it is the only one, the pad says so and releasing does nothing. If CutPad.app isn't running, the pad doesn't know the frontmost app and lists every profile. Set `pickerMode` to `"all"` to always list every enabled profile (the old behaviour).

## What a slot can do

| Feature | Limit | Notes |
|---|---|---|
| Label | ≤6 characters, uppercase ASCII | Shown in the 3×2 grid on the OLED |
| Toast | ≤10 characters | Shown big when the key fires; empty = the label |
| Tap | one action | |
| Hold + turn | name + left action + right action | Hold the key and turn the knob to scrub. With a hold set, the tap fires on release, and only if the knob wasn't turned |
| Confirm | on/off | Needs a double tap within 1 s |
| Double click | one action + toast (≤10) | Two taps within `settings.doubleTapMs` (default 300 ms) fire it instead of the tap. A single tap on such a key fires once that window has passed. Not together with confirm |
| Live label | `mic`, `cam`, `speaker` or `clock` | The app keeps the label up to date and inverts it when muted or off |
| Knob label | ≤7 characters | Top right of the header |
| Knob | turn left/right, fast left/right, press, double press | Fast actions fire when the knob spins faster than `settings.fastSpinMs`. A double press works like a key's double click |
| Profile name | ≤10 characters | OLED header |

## Actions

```jsonc
{"type":"none"}
{"type":"keys","keys":["CMD","SHIFT","LEFT_BRACKET"]}        // key chord, sent by the pad
{"type":"media","code":"PLAY_PAUSE"}                          // media key, sent by the pad
{"type":"text","text":"hello"}                                // typed by the pad (US layout, ASCII)
{"type":"shuttle","step":1}                                   // J/K/L shuttle: +1 / -1 notch, 0 = stop
{"type":"profile","to":"next"}                                // "next", "prev" or a profile id
{"type":"multi","steps":[ ... ],"delayMs":40}                 // several actions in order
{"type":"host","action":"open_app","arg":"com.apple.Music"}   // run by CutPad.app on the Mac
```

Host actions: `open_app`, `open_url`, `shell`, `applescript`, `shortcut` (a Shortcuts.app shortcut), `mic_toggle`, `mic_mute`, `mic_unmute`, `meeting_cam`, `meeting_hand`, `meeting_leave`, `meeting_screenshot`. They need CutPad.app running; otherwise the pad shows `NO APP`.

Key names, media codes and the full schema are in [spec/SPEC.md §2](../spec/SPEC.md#2-profilesjson-schema).

## The file

```jsonc
{
  "version": 1,
  "settings": {
    "brightness": 0.15,           // LED, 0..1
    "fastSpinMs": 35,             // knob detents closer than this count as a fast spin
    "knobTapMs": 450,             // a shorter knob press (without turning) is a tap
    "doubleTapMs": 300,           // double-click window, first release to second press (150..800 ms)
    "fallbackProfile": "desktop",
    "autoMeeting": true,          // pin a meeting profile during calls
    "meetingUrls": {"meet.google.com": "meet", "zoom.us": "zoom-web", "app.zoom.us": "zoom-web"},
    "meetingDefault": "meet",
    "pickerMode": "smart",        // knob picker: "smart" (per profile "picker") or "all"
    "bootAnimation": true,        // play the boot animation at power-up
    "screenDimSec": 30,           // idle seconds before the OLED dims (0 = never, ≤3600)
    "screenSleepSec": 120,        // idle seconds before the screensaver starts (0 = never, ≤7200)
    "screenSaver": "snake",       // "snake", "bounce", "stars", "life", "matrix", "pong",
                                  // "lines", "fireworks", "about", "cycle" (rotates) or "off" (blank screen)
    "macSleepScreen": "about",    // while the Mac sleeps or is locked: made by Abhiram + device facts
    "screenOffSec": 1800,         // idle seconds before the panel turns fully off (0 = never, ≤86400)
    "ledSleep": true              // LED off while the screen sleeps
  },
  "profiles": [
    {
      "id": "resolve-edit",       // unique, [a-z0-9-], ≤24 characters
      "name": "EDIT",
      "apps": ["com.blackmagic-design.DaVinciResolve"],   // [] = by hand only
      "color": "#0028FF",
      "enabled": false,           // optional, default true: false = kept on the Mac, not sent to the pad
      "picker": "app",            // optional, default "auto": "auto" | "always" | "app" | "never"
      "onEnter": {"type": "keys", "keys": ["SHIFT", "FOUR"]},
      "knob": {"label": "JOG", "turn": {"left": ..., "right": ..., "fastLeft": ..., "fastRight": ...}, "press": ...,
               "doublePress": null},          // optional double-press action
      "keys": [ /* exactly 6, B1..B6, e.g.: */
        {"label": "UNDO", "toast": "", "tap": {"type": "keys", "keys": ["CMD", "Z"]},
         "hold": null, "confirm": false, "bind": null,
         "double": {"type": "keys", "keys": ["CMD", "SHIFT", "Z"]},   // optional double-click action (null = none)
         "doubleToast": "REDO"}                                        // ≤10; "" = "<LABEL> X2"
      ]
    }
  ]
}
```

| Copy | Where |
|---|---|
| Yours (source of truth) | `~/Library/Application Support/CutPad/profiles.json`, edited by the app |
| The pad's | `profiles.json` on the pad's flash, sent by the app over USB serial (compact, no whitespace, enabled profiles only) |
| Factory set | `spec/profiles.default.json`, generated by `spec/make_defaults.py` |

Share profiles as `.cutpad` files (Settings › Device › Export, or `cutpad export`). Importing adds them next to yours; a clashing profile gets renamed.

## Factory profiles

Some factory profiles ship turned off (`"enabled": false`): they're in the app's sidebar, ready to switch on, but not on the pad until you do. `enabled` and `picker` are left out of the file when they have their default values.

Shortcut symbols: ⌘ Command, ⇧ Shift, ⌥ Option, ⌃ Control, ⌫ Delete, ⌦ Forward Delete, ⇥ Tab.

### EDIT (`resolve-edit`)

Selected for: DaVinci Resolve. Picking it by hand sends ⇧4.

| Slot | Label | Tap | Hold + turn |
|---|---|---|---|
| Knob | JOG | press: Space | turn: ← / → (fast: ⇧← / ⇧→) |
| B1 | &lt;TRIM | ⌘⇧[ | EDITS: ↑ / ↓ |
| B2 | CUT | ⌘B | NUDGE: , / . |
| B3 | TRIM> | ⌘⇧] | MARKERS: ⇧↑ / ⇧↓ |
| B4 | MARK | M | ZOOM: ⌘- / ⌘= |
| B5 | UNDO | ⌘Z | HISTORY: ⌘Z / ⌘⇧Z |
| B6 | R.DEL | ⌦ | SHUTTLE: shuttle back / forward (J/L) |

### FINE (`resolve-fine`)

Selected for: DaVinci Resolve. Picking it by hand sends ⇧4.

| Slot | Label | Tap | Hold + turn |
|---|---|---|---|
| Knob | JOG | press: Space | turn: ← / → (fast: ⇧← / ⇧→) |
| B1 | IN | I | EDITS: ↑ / ↓ |
| B2 | OUT | O | MARKERS: ⇧↑ / ⇧↓ |
| B3 | CLR IO | ⌥X |  |
| B4 | SELECT | ⇧V | NUDGE: , / . |
| B5 | LIFT | ⌫ | ZOOM: ⌘- / ⌘= |
| B6 | R.DEL | ⌦ | SHUTTLE: shuttle back / forward (J/L) |

### COLOR (`resolve-color`)

Selected for: DaVinci Resolve. Picking it by hand sends ⇧6.

| Slot | Label | Tap | Hold + turn |
|---|---|---|---|
| Knob | CLIPS | press: Space | turn: ↑ / ↓ |
| B1 | +NODE | ⌥S | FRAMES: ← / → |
| B2 | NODE | ⌘D |  |
| B3 | BYPASS | ⇧D |  |
| B4 | STILL | ⌥⌘G |  |
| B5 | WIPE | ⌘W |  |
| B6 | =PREV | = | HISTORY: ⌘Z / ⌘⇧Z |

### IMOVIE (`imovie`)

Selected for: iMovie.

| Slot | Label | Tap | Hold + turn |
|---|---|---|---|
| Knob | JOG | press: Space | turn: ← / → |
| B1 | SPLIT | ⌘B | CLIPS: ↑ / ↓ |
| B2 | TRIM> | ⌥/ | ZOOM: ⌘- / ⌘= |
| B3 | DETACH | ⌥⌘B |  |
| B4 | UNDO | ⌘Z | HISTORY: ⌘Z / ⌘⇧Z |
| B5 | REDO | ⌘⇧Z |  |
| B6 | DEL | ⌫ |  |

### DT CULL (`dt-cull`)

Selected for: darktable. Picking it by hand sends L.

| Slot | Label | Tap | Hold + turn |
|---|---|---|---|
| Knob | PHOTOS | press: F | turn: ← / → |
| B1 | REJECT | R |  |
| B2 | \*1 | 1 |  |
| B3 | \*3 | 3 |  |
| B4 | \*5 | 5 | LABEL: F1 / F3 |
| B5 | COPY | ⌘C |  |
| B6 | PASTE | ⌘V |  |

### DT EDIT (`dt-edit`)

Selected for: darktable. Picking it by hand sends D.

| Slot | Label | Tap | Hold + turn |
|---|---|---|---|
| Knob | IMAGES | press: L | turn: ⌫ / Space |
| B1 | UNDO | ⌘Z | HISTORY: ⌘Z / ⌘Y |
| B2 | REDO | ⌘Y |  |
| B3 | EXPOSE | E |  |
| B4 | COPY | ⌘C |  |
| B5 | PASTE | ⌘V |  |
| B6 | S.PSTE | ⌘⇧V |  |

### FIGMA (`figma`)

Selected for: Figma.

| Slot | Label | Tap | Hold + turn |
|---|---|---|---|
| Knob | ZOOM | press: ⇧1 | turn: ⌘- / ⌘= |
| B1 | FRAME | F |  |
| B2 | TEXT | T |  |
| B3 | GROUP | ⌘G |  |
| B4 | COMPNT | ⌥⌘K |  |
| B5 | UNDO | ⌘Z | HISTORY: ⌘Z / ⌘⇧Z |
| B6 | FIT | ⇧2 |  |

### CODE (`code`)

Selected for: VS Code, Zed.

| Slot | Label | Tap | Hold + turn |
|---|---|---|---|
| Knob | VOLUME | press: ⌘S | turn: volume down / up |
| B1 | PALETE | ⌘⇧P |  |
| B2 | FILES | ⌘P |  |
| B3 | TERM | ⌃\` |  |
| B4 | CMNT | ⌘/ |  |
| B5 | SEARCH | ⌘⇧F |  |
| B6 | DEF | F12 | NAV: ⌃- / ⌃⇧- |

### XCODE (`xcode`)

Selected for: Xcode.

| Slot | Label | Tap | Hold + turn |
|---|---|---|---|
| Knob | VOLUME | press: ⌘S | turn: volume down / up |
| B1 | BUILD | ⌘B |  |
| B2 | RUN | ⌘R |  |
| B3 | STOP | ⌘. |  |
| B4 | TEST | ⌘U |  |
| B5 | OPEN | ⌘⇧O |  |
| B6 | CMNT | ⌘/ |  |

### AGENT (`agent`)

Selected for: T3 Code, Claude, Terminal.

| Slot | Label | Tap | Hold + turn |
|---|---|---|---|
| Knob | PICK | press: Enter | turn: ↑ / ↓ (fast: PgUp / PgDn) |
| B1 | YES | 1 |  |
| B2 | ALWAYS | 2 |  |
| B3 | STOP | Esc |  |
| B4 | MODE | ⇧⇥ |  |
| B5 | CONT | type "continue" + Enter |  |
| B6 | SHOT | ⌃⇧⌘4 |  |

### LAUNCH (`launch`)

Selected for: by hand (DESKTOP › APPS, or hold the knob and turn). Replace the launchers with the apps you use.

| Slot | Label | Tap | Hold + turn |
|---|---|---|---|
| Knob | VOLUME | press: play/pause | turn: vol − / vol + |
| B1 | RESOLV | open DaVinci Resolve |  |
| B2 | DARKTB | open darktable |  |
| B3 | FIGMA | open Figma |  |
| B4 | ZED | open Zed |  |
| B5 | T3 | open an app |  |
| B6 | NOTES | open a notes app |  |

### MEET (`meet`)

Selected for: pinned during Google Meet calls (and the default meeting profile).

| Slot | Label | Tap | Hold + turn |
|---|---|---|---|
| Knob | VOLUME | press: toggle mic | turn: vol − / vol + |
| B1 | MIC | toggle mic (live: mic) |  |
| B2 | CAM | toggle camera (live: cam) |  |
| B3 | VOICE | open an app (meant for a voice-notes app; set your own) |  |
| B4 | CHAT | ⌃⌘C |  |
| B5 | SHOT | screenshot meeting window |  |
| B6 | LEAVE | leave call (double tap) |  |

### ZOOM (`zoom-web`)

Selected for: the Zoom app; pinned during Zoom web calls.

| Slot | Label | Tap | Hold + turn |
|---|---|---|---|
| Knob | VOLUME | press: toggle mic | turn: vol − / vol + |
| B1 | MIC | toggle mic (live: mic) |  |
| B2 | VIDEO | toggle camera (live: cam) |  |
| B3 | HAND | raise/lower hand |  |
| B4 | CHAT | ⌥H |  |
| B5 | SHOT | screenshot meeting window |  |
| B6 | LEAVE | leave call (double tap) |  |

### BROWSER (`browser`)

Selected for: Dia, Arc, Chrome, Safari, Firefox, Brave, Edge.

| Slot | Label | Tap | Hold + turn |
|---|---|---|---|
| Knob | VOLUME | press: mute | turn: volume down / up |
| B1 | PLAY | play/pause (works for any app or tab playing media) | TABS: ⌃⇧⇥ / ⌃⇥ |
| B2 | CLOSE | ⌘W |  |
| B3 | REOPEN | ⌘⇧T |  |
| B4 | BACK | ⌘[ |  |
| B5 | FWD | ⌘] |  |
| B6 | SHOT | ⌘⇧4 | ZOOM: ⌘- / ⌘= |

### MEDIA (`media`)

Selected for: Music, Spotify, VLC, QuickTime Player, TV, Podcasts.

| Slot | Label | Tap | Hold + turn |
|---|---|---|---|
| Knob | VOLUME | press: play/pause | turn: vol − / vol + (live volume bar) |
| B1 | PREV | previous track |  |
| B2 | PLAY | play/pause |  |
| B3 | NEXT | next track |  |
| B4 | MUTE | mute (live: speaker) |  |
| B5 | STOP | stop | BRIGHT: brightness − / + |
| B6 | YT MUS | open music.youtube.com |  |

### DESKTOP (`desktop`)

Selected for: every app without its own profile (`settings.fallbackProfile`).

| Slot | Label | Tap | Hold + turn |
|---|---|---|---|
| Knob | VOLUME | press: play/pause | turn: vol − / vol + |
| B1 | PREV | previous track |  |
| B2 | NEXT | next track |  |
| B3 | MUTE | mute (live: speaker) |  |
| B4 | SHOT | ⌘⇧4 |  |
| B5 | APPS | go to LAUNCH |  |
| B6 | SPACES | ⌃↑ | SPACES: ⌃← / ⌃→ |


## Optional profiles (off by default)

These ship with `"enabled": false`: they sit in the app's sidebar (before DESKTOP) but aren't on the pad until you switch them on (sidebar switch, or `cutpad profile set <id> --enable`). Shortcuts are each app's default macOS shortcuts; edit them if you've remapped yours.

### FCP (`final-cut`)

Selected for: Final Cut Pro.

| Slot | Label | Tap | Hold + turn |
|---|---|---|---|
| Knob | JOG | press: Space | turn: ← / → (fast: ⇧← / ⇧→) |
| B1 | &lt;TRIM | ⌥[ (trim start) | EDITS: ↑ / ↓ |
| B2 | CUT | ⌘B (blade) | NUDGE: , / . |
| B3 | TRIM> | ⌥] (trim end) | ZOOM: ⌘- / ⌘= |
| B4 | MARK | M |  |
| B5 | UNDO | ⌘Z | HISTORY: ⌘Z / ⌘⇧Z |
| B6 | DEL | ⌫ (ripple delete) | SHUTTLE: shuttle back / forward (J/L) |

### PREMIERE (`premiere`)

Selected for: Adobe Premiere Pro (any version).

| Slot | Label | Tap | Hold + turn |
|---|---|---|---|
| Knob | JOG | press: Space | turn: ← / → (fast: ⇧← / ⇧→) |
| B1 | &lt;TRIM | Q (ripple trim previous edit to playhead) | EDITS: ↑ / ↓ |
| B2 | CUT | ⌘K (add edit) | SHUTTLE: shuttle back / forward (J/L) |
| B3 | TRIM> | W (ripple trim next edit to playhead) | ZOOM: - / = |
| B4 | IN | I |  |
| B5 | OUT | O |  |
| B6 | UNDO | ⌘Z | HISTORY: ⌘Z / ⌘⇧Z |

### LIGHTROOM (`lightroom`)

Selected for: Adobe Lightroom Classic.

| Slot | Label | Tap | Hold + turn |
|---|---|---|---|
| Knob | PHOTOS | press: E (loupe) | turn: ← / → |
| B1 | PICK | P |  |
| B2 | REJECT | X |  |
| B3 | UNFLAG | U | RATING: [ / ] (rating down / up) |
| B4 | COPY | ⌘⇧C (copy settings) |  |
| B5 | PASTE | ⌘⇧V (paste settings) |  |
| B6 | B/A | \\ (before / after) |  |

### PHOTOSHOP (`photoshop`)

Selected for: Adobe Photoshop.

| Slot | Label | Tap | Hold + turn |
|---|---|---|---|
| Knob | ZOOM | press: ⌘0 (fit on screen) | turn: ⌘- / ⌘= |
| B1 | BRUSH | B | SIZE: [ / ] |
| B2 | ERASE | E | SIZE: [ / ] |
| B3 | MOVE | V |  |
| B4 | SWAP | X (swap colours) |  |
| B5 | DUPE | ⌘J (duplicate layer) |  |
| B6 | UNDO | ⌘Z | HISTORY: ⌘Z / ⌘⇧Z |

### LOGIC (`logic`)

Selected for: Logic Pro, GarageBand.

| Slot | Label | Tap | Hold + turn |
|---|---|---|---|
| Knob | BARS | press: Space | turn: , / . (back / forward one bar) |
| B1 | REC | R |  |
| B2 | SPLIT | ⌘T (split at playhead) |  |
| B3 | CYCLE | C |  |
| B4 | CLICK | K (metronome) |  |
| B5 | START | Return (go to beginning) | ZOOM: ⌘← / ⌘→ |
| B6 | UNDO | ⌘Z | HISTORY: ⌘Z / ⌘⇧Z |

### ABLETON (`ableton`)

Selected for: Ableton Live.

| Slot | Label | Tap | Hold + turn |
|---|---|---|---|
| Knob | VOLUME | press: Space | turn: vol − / vol + |
| B1 | VIEW | ⇥ (session / arrangement) |  |
| B2 | REC | F9 |  |
| B3 | SPLIT | ⌘E |  |
| B4 | DUPE | ⌘D |  |
| B5 | LOOP | ⌘L (loop selection) | ZOOM: - / = |
| B6 | UNDO | ⌘Z | HISTORY: ⌘Z / ⌘⇧Z |

### KEYNOTE (`keynote`)

Selected for: Keynote.

| Slot | Label | Tap | Hold + turn |
|---|---|---|---|
| Knob | SLIDES | press: B (black screen) | turn: ← / → (previous / next) |
| B1 | PLAY | ⌥⌘P |  |
| B2 | PREV | ← |  |
| B3 | NEXT | → |  |
| B4 | FIRST | Home |  |
| B5 | BLACK | B |  |
| B6 | EXIT | Esc |  |

### SLACK (`slack`)

Selected for: Slack.

| Slot | Label | Tap | Hold + turn |
|---|---|---|---|
| Knob | VOLUME | press: toggle mic | turn: vol − / vol + |
| B1 | JUMP | ⌘K | CHANNEL: ⌥↑ / ⌥↓ |
| B2 | UNREAD | ⌘⇧A (all unreads) | UNREAD: ⌥⇧↑ / ⌥⇧↓ |
| B3 | THREAD | ⌘⇧T |  |
| B4 | DMS | ⌘⇧K |  |
| B5 | HUDDLE | ⌘⇧H |  |
| B6 | READ | Esc (mark read) |  |

### DISCORD (`discord`)

Selected for: Discord.

| Slot | Label | Tap | Hold + turn |
|---|---|---|---|
| Knob | VOLUME | press: ⌘⇧M (mute) | turn: vol − / vol + |
| B1 | MUTE | ⌘⇧M |  |
| B2 | DEAFEN | ⌘⇧D |  |
| B3 | JUMP | ⌘K (quick switcher) | CHANNEL: ⌥↑ / ⌥↓ |
| B4 | READ | Esc (mark read) | UNREAD: ⌥⇧↑ / ⌥⇧↓ |
| B5 | SERVER | ⌘⌥↓ (next server) | SERVERS: ⌘⌥↑ / ⌘⌥↓ |
| B6 | ANSWER | ⌘Return (answer call) |  |

### TEAMS (`teams`)

Selected for: Microsoft Teams.

| Slot | Label | Tap | Hold + turn |
|---|---|---|---|
| Knob | VOLUME | press: toggle mic | turn: vol − / vol + |
| B1 | MIC | toggle mic (live: mic) |  |
| B2 | VIDEO | ⌘⇧O |  |
| B3 | HAND | ⌘⇧K |  |
| B4 | SHARE | ⌘⇧E |  |
| B5 | SHOT | screenshot meeting window |  |
| B6 | LEAVE | ⌘⇧H (double tap) |  |

### NOTION (`notion`)

Selected for: Notion.

| Slot | Label | Tap | Hold + turn |
|---|---|---|---|
| Knob | VOLUME | press: play/pause | turn: vol − / vol + |
| B1 | SEARCH | ⌘P |  |
| B2 | NEW | ⌘N |  |
| B3 | BACK | ⌘[ | NAV: ⌘[ / ⌘] |
| B4 | SIDEBR | ⌘\\ |  |
| B5 | TODO | ⌘⌥4 (turn into to-do) |  |
| B6 | UNDO | ⌘Z | HISTORY: ⌘Z / ⌘⇧Z |

### OBSIDIAN (`obsidian`)

Selected for: Obsidian.

| Slot | Label | Tap | Hold + turn |
|---|---|---|---|
| Knob | VOLUME | press: play/pause | turn: vol − / vol + |
| B1 | SWITCH | ⌘O (quick switcher) | NAV: ⌘⌥← / ⌘⌥→ |
| B2 | PALETE | ⌘P |  |
| B3 | NEW | ⌘N |  |
| B4 | MODE | ⌘E (edit / reading view) |  |
| B5 | SEARCH | ⌘⇧F |  |
| B6 | TODO | ⌘L (toggle checkbox) |  |

### FINDER (`finder`)

Selected for: Finder. Off by default because Finder is in front whenever you click the desktop, so it would take over from DESKTOP.

| Slot | Label | Tap | Hold + turn |
|---|---|---|---|
| Knob | VOLUME | press: play/pause | turn: vol − / vol + |
| B1 | LOOK | Space (Quick Look) |  |
| B2 | UP | ⌘↑ (enclosing folder) | NAV: ⌘[ / ⌘] |
| B3 | FOLDER | ⌘⇧N |  |
| B4 | GOTO | ⌘⇧G |  |
| B5 | HIDDEN | ⌘⇧. (show hidden files) |  |
| B6 | TRASH | ⌘⌫ |  |

### TERMINAL (`terminal`)

Selected for: iTerm2, Warp, Ghostty. (Apple's Terminal is in AGENT.)

| Slot | Label | Tap | Hold + turn |
|---|---|---|---|
| Knob | VOLUME | press: play/pause | turn: vol − / vol + |
| B1 | STOP | ⌃C |  |
| B2 | CLEAR | ⌘K |  |
| B3 | RERUN | ↑ then Return |  |
| B4 | TAB | ⌘T | TABS: ⌘⇧[ / ⌘⇧] |
| B5 | SPLIT | ⌘D |  |
| B6 | CLOSE | ⌘W |  |

### CURSOR (`cursor`)

Selected for: Cursor.

| Slot | Label | Tap | Hold + turn |
|---|---|---|---|
| Knob | VOLUME | press: ⌘S | turn: vol − / vol + |
| B1 | CHAT | ⌘L |  |
| B2 | EDIT | ⌘K (inline edit) |  |
| B3 | AGENT | ⌘I |  |
| B4 | ACCEPT | ⌘Return |  |
| B5 | PALETE | ⌘⇧P |  |
| B6 | FILES | ⌘P |  |

### JETBRAINS (`jetbrains`)

Selected for: IntelliJ IDEA, PyCharm, WebStorm and the other JetBrains IDEs, Android Studio (macOS keymap).

| Slot | Label | Tap | Hold + turn |
|---|---|---|---|
| Knob | VOLUME | press: ⌘S | turn: vol − / vol + |
| B1 | ACTION | ⌘⇧A (find action) |  |
| B2 | FILES | ⌘⇧O |  |
| B3 | DEF | ⌘B (go to declaration) | NAV: ⌘[ / ⌘] |
| B4 | RUN | ⌃R |  |
| B5 | DEBUG | ⌃D |  |
| B6 | STOP | ⌘F2 |  |
