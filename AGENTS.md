# CutPad for AI agents

CutPad is a 6-key + knob macropad with a 128×64 OLED, driven by **CutPad.app** (macOS menu-bar app).
Agents and scripts configure it with the **`cutpad` CLI** or its **MCP server** (`cutpad mcp`). Both talk to
the running app over a local socket (spec/SPEC.md §9), so every edit goes through the app exactly like a UI edit:
the editor updates live and changes autosave on the Mac. They reach the pad when the user clicks **Apply to Pad**,
or when you run `cutpad sync` (auto-sync is off by default; each pad write reloads the pad for a second).

## Setup

- Build and install the app: `cd app && ./build_app.sh --install`. This bundles `cutpad` in
  `CutPad.app/Contents/Helpers/cutpad` and links it to `/usr/local/bin/cutpad` (or `~/.local/bin/cutpad`).
- Claude Code: `claude mcp add cutpad -- cutpad mcp`. Other MCP clients: run `cutpad mcp` over stdio.
- Developing the CLI on its own: `cd cli && swift build` → `cli/.build/debug/cutpad`.
- `cutpad` starts CutPad.app (`open -g -b com.cutpad.app`) if it isn't running.

## Concepts

| Thing | Rules |
|---|---|
| **Profile** | One per app (or task). `id` `[a-z0-9-]` ≤24, `name` ≤10 chars (OLED header). `apps` = bundle-ID prefixes that auto-select it when frontmost; `[]` = manual only. `settings.fallbackProfile` (normally `desktop`) is used when nothing matches; it must be enabled. `enabled` (default true): `false` keeps the profile on the Mac but it isn't sent to the pad (some factory profiles ship off). `picker` `auto`\|`always`\|`app`\|`never`: when hold-knob + turn lists it; `auto` = always for manual profiles, only while one of its apps is frontmost for app profiles; the profile on screen is always listed. `settings.pickerMode` `smart` (default) or `all` (list every enabled profile). |
| **Slots** | Keys `1`–`6` in a 3×2 grid, row-major: `1 2 3` / `4 5 6`. Plus the `knob`. |
| **Key** | `label` ≤6, `toast` ≤10 (shown big when fired; empty = label), uppercase ASCII. `tap` action. |
| **Hold + turn** | A key's `hold` `{name, left, right}` is a scrub: hold the key, turn the knob. With a hold, tap fires on release. |
| **Confirm** | `confirm: true` needs a double tap within 1 s (use for LEAVE, QUIT). |
| **Double click** | A key's `double` action fires on two taps within `settings.doubleTapMs` (default 300 ms, 150–800) instead of `tap`; `doubleToast` ≤10 (empty = `<LABEL> X2`). A single tap on such a key fires after that window. Not with `confirm`. The knob's `doublePress` works the same for its press. |
| **Bind** | `bind` makes a label live: `mic`, `cam`, `speaker` (mute state) or `clock`. |
| **Knob** | `label` ≤7; `turn.left/right` per detent; `fastLeft/fastRight` when spun fast (null = same); `press` = tap; `doublePress` = double press (null = none). Hold the knob + turn picks a profile (built in; which ones it lists: Profile `picker`). |
| **Actions** | key chord, media key, typed text, J/K/L shuttle, profile switch, multi-step, or a host action run by the Mac app: open app/URL, shell, AppleScript, Shortcuts, mic/meeting controls. |
| **Screen** | Global settings guard the OLED against burn-in: `screenDimSec` (idle s before dimming, default 30), `screenSleepSec` (before the screensaver, 120), `screenOffSec` (before the panel turns off, 1800); 0 = never, keep dim ≤ sleep ≤ off. `screenSaver` `snake`\|`bounce`\|`stars`\|`life`\|`matrix`\|`pong`\|`lines`\|`fireworks`\|`about`\|`cycle`\|`off` (`about` = made by Abhiram + live device facts); `macSleepScreen` (same names, default `about`) shows while the Mac sleeps or is locked; `bootAnimation`, `ledSleep` (LED off while asleep) are true/false. A press while asleep only wakes the screen. The pad also sleeps when the Mac's display sleeps or locks. |
| **Sync** | Not automatic by default: edits wait on the Mac until **Apply to Pad** (⌘S in the app) or `cutpad sync`. Finish a batch of edits with one `cutpad sync`; `cutpad validate` shows problems that block it. |

Full JSON schema: spec/SPEC.md §2, or the MCP resource `cutpad://guide`.

## Workflow

1. `cutpad status`: is the app up, is the pad connected, which profile it shows.
2. `cutpad profiles`: ids and app bindings.
3. `cutpad profile show <id>`: the grid, so you don't overwrite a key the user relies on.
4. `cutpad key set …` / `cutpad knob set …`: one slot at a time (prefer this to replacing profiles).
5. `cutpad validate`: must report no errors, then `cutpad sync` once to apply the batch to the pad.
6. Tell the user what changed; `cutpad undo` reverts the last change.

Look up rather than guess: `cutpad presets <words>` for library actions, `cutpad apps <name>` for bundle IDs.

## Recipes

```sh
# Make key 3 of the desktop profile open Figma
cutpad key set desktop 3 --open-app Figma

# Add a meeting profile from the template, used manually or pinned during calls
cutpad profile create MEETING --template template.meeting
cutpad settings set meetingDefault=meeting

# Keep FIGMA on the Mac but off the pad; always list LAUNCH in the knob picker; then apply
cutpad profile set figma --disable
cutpad profile set launch --picker always
cutpad sync

# Knob picker lists every enabled profile again (default: smart)
cutpad settings set pickerMode=all

# Screen: screensaver after 5 idle minutes, starfield; no boot animation
cutpad settings set screenSleepSec=300 screenSaver=stars bootAnimation=false

# Profile for an app, auto-selected when it's frontmost
cutpad profile create FIGMA --app Figma --template template.generic-app
cutpad key set figma 1 --shortcut "f" --label FRAME --toast FRAME

# Make the knob control volume (press = play/pause)
cutpad knob set desktop --preset knob.volume
cutpad knob set desktop --label VOLUME --left media:volume_down --right media:volume_up --press media:play_pause

# A key with a scrub: tap = undo, hold + turn = walk undo history
cutpad key set code 5 --shortcut cmd+z --label UNDO --hold-name HISTORY --hold-left cmd+z --hold-right cmd+shift+z

# Double click: tap = undo, double-click = redo; knob double press = next track; faster double click
cutpad key set code 5 --shortcut cmd+z --label UNDO --double cmd+shift+z --double-toast REDO
cutpad knob set desktop --double-press media:next
cutpad settings set doubleTapMs=250

# Type text, open a URL, run a command, double-tap to quit
cutpad key set agent 5 --text "continue" --label CONT
cutpad key set desktop 6 --open-url https://calendar.google.com --label CAL
cutpad key set desktop 4 --shell "pmset displaysleepnow" --label SLEEP
cutpad key set desktop 2 --shortcut cmd+q --label QUIT --confirm

# Back up, edit a whole profile as JSON, restore
cutpad export > backup.cutpad
cutpad profile show code --json > code.json && $EDITOR code.json && cutpad profile put code.json
cutpad import backup.cutpad --replace
```

## CLI reference

Every command takes `--help` (with examples) and `--json` (machine output; errors as `{"error":{code,message,details}}`).
Exit codes: `0` ok, `1` error (not found, validation, app unreachable), `2` usage.

| Command | Does |
|---|---|
| `status` | app, pad, sync, meeting state |
| `profiles [list]` | profiles in order (`#` = 0-based index), ENABLED on/off, knob PICKER mode, SYNCED |
| `profile show <id>` (or `profile <id>`) | enabled, picker, 3×2 grid + every action |
| `profile create <name> [--app A]… [--template T \| --copy ID] [--id ID] [--disabled] [--picker MODE]` | new profile |
| `profile set <id> [--app A]… [--add-app A] [--remove-app A] [--no-apps] [--color #RRGGBB] [--on-enter SPEC] [--enable\|--disable] [--picker auto\|always\|app\|never]` | edit apps/colour, on the pad or not, knob-picker mode |
| `profile put <file\|->` | create/replace a whole profile from JSON |
| `profile rename <id> [--name N] [--id NEW]` · `profile move <id> <index>` · `profile delete <id>` | |
| `key set <profile> <1-6> <action> [--label L] [--toast T] [--hold-name N --hold-left S --hold-right S \| --no-hold] [--confirm\|--no-confirm] [--double SPEC [--double-toast T] \| --no-double] [--bind mic\|cam\|speaker\|clock\|none]` | set a key |
| action flags: `--preset ID` `--shortcut "cmd+shift+4"` `--media play_pause` `--text "hi"` `--open-app <bundleID\|name>` `--open-url URL` `--shell CMD` `--run-shortcut NAME` `--applescript SRC` `--go <profile\|next\|prev>` `--tap SPEC` `--json '<Key JSON>'` | one per call |
| `knob set <profile> [--preset knob.ID \| --json '<Knob JSON>'] [--label L] [--left S] [--right S] [--fast-left S] [--fast-right S] [--no-fast] [--press S] [--double-press S \| --no-double-press]` | set the knob (also `key set <p> knob …`) |
| `key show\|clear <profile> <1-6\|knob>` · `key swap <profile> <a> <b>` | |
| `presets [--kind key\|knob\|template] [--category C] [words…]` · `apps [query]` | look things up |
| `validate [file]` · `sync [--no-wait]` · `show <profile>` (switch the pad now) | |
| `drive` | restart the pad with its CIRCUITPY drive visible (firmware updates; hidden again after a replug) |
| `settings [get]` · `settings set key=value…` | brightness, fastSpinMs, knobTapMs, doubleTapMs, fallbackProfile, autoMeeting, meetingUrls, meetingDefault, pickerMode, bootAnimation, screenDimSec, screenSleepSec, screenSaver, screenOffSec, ledSleep (`settings --help` lists types and ranges) |
| `export [ids…] [-o file]` · `import <file\|-> [--replace]` · `undo` | |
| `raw <method> ['<params json>']` | any §9 method |
| `mcp` | MCP server on stdio |

**Shortcuts** join keys with `+`: `cmd opt shift ctrl`, `a`–`z`, `0`–`9`, `f1`–`f12`, `enter esc tab space backspace
delete` (forward delete), `left right up down home end pageup pagedown`, ``- = [ ] \ ; ' ` , . /``. Spec names
(`LEFT_BRACKET`, `FOUR`) work too. Unknown names are rejected with the valid list.

**Action specs** (`--tap`, `--left/--right/--press`, `--hold-*`, `--double`, `--double-press`, MCP action strings): `cmd+z` or `keys:cmd+z`,
`media:volume_up`, `text:hello`, `open:<bundleID|App>`, `url:https://…`, `shell:<cmd>`, `shortcut:<name>`,
`applescript:<src>`, `host:mic_toggle`, `profile:next|prev|<id>`, `shuttle:1|-1|0`, `none`, or raw Action JSON.

## MCP tools

`cutpad_status`, `cutpad_list_profiles`, `cutpad_get_profile`, `cutpad_create_profile`, `cutpad_update_profile`,
`cutpad_delete_profile`, `cutpad_rename_profile`, `cutpad_move_profile`, `cutpad_set_key`, `cutpad_set_knob`,
`cutpad_clear_key`, `cutpad_swap_keys`, `cutpad_search_presets`, `cutpad_list_apps`, `cutpad_validate`,
`cutpad_sync`, `cutpad_show_profile`, `cutpad_undo`, `cutpad_get_settings`, `cutpad_set_settings`,
`cutpad_export`, `cutpad_import`. Results are short text plus `structuredContent`; app errors (not found,
validation details, pad not connected) come back as tool results with `isError: true`.
`cutpad_update_profile` takes `{id, enabled, picker}` to turn a profile on/off or set its picker, or a whole `profile`.

## Safety

- Only change what the user asked for. Look at the profile first; don't overwrite keys silently.
- `--shell` and `--applescript` actions run code on every key press. Add them only on explicit request, and show the command.
- Prefer `key set`/`knob set` over `profile put`/`import --replace`; `cutpad undo` reverts the last change.
- `cutpad export > backup.cutpad` before bulk edits.
- The socket is owner-only (mode 0600) and local; nothing listens on the network.
- Testing: point `CUTPAD_CONTROL_SOCKET` at a scratch socket (the CLI then never launches the app);
  `CUTPAD_NO_LAUNCH=1` stops auto-launch.
