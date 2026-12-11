---
name: cutpad
description: Configure the CutPad macropad (6 keys + knob + OLED) through CutPad.app with the `cutpad` CLI. Use when the user asks to set up, remap or inspect the macropad, CutPad, a pad key, the knob, a pad profile, or to make a key open an app, run a shortcut, type text or control media.
---

# Configure CutPad with `cutpad`

The `cutpad` CLI edits profiles in the running CutPad.app (it launches the app if needed). Changes save on the Mac;
finish a batch of edits with one `cutpad sync` to apply them to the pad (it is not automatic by default). Read `AGENTS.md` at the repo root for concepts, recipes and the full reference.
If `cutpad` isn't on PATH, use `cli/.build/debug/cutpad` (build with `cd cli && swift build`) or
`/Applications/CutPad.app/Contents/Helpers/cutpad`. If the `cutpad_*` MCP tools are available, they do the same.

## Steps

1. `cutpad status`, then `cutpad profiles`, to see the app, the pad and the profile ids.
2. `cutpad profile show <id>` before changing anything. Keys are slots 1-6 (`1 2 3` / `4 5 6`) plus `knob`.
3. Make the change, one slot per command:
   - `cutpad key set <profile> <1-6> --shortcut "cmd+shift+4" | --open-app <App> | --open-url <url> | --media play_pause | --text "…" | --preset <id> [--label L] [--toast T]`
   - `cutpad knob set <profile> --preset knob.volume` or `--left SPEC --right SPEC --press SPEC --label L`
   - Double click: `cutpad key set <profile> <1-6> --double SPEC [--double-toast T]` (`--no-double` removes it; not with `--confirm`), knob `--double-press SPEC`; window `cutpad settings set doubleTapMs=300`
   - New profile: `cutpad profile create <NAME> [--app <App>] [--template template.generic-app]`
   - On/off and knob picker: `cutpad profile set <id> --enable|--disable` (off = kept on the Mac, not on the pad), `--picker auto|always|app|never`; `cutpad settings set pickerMode=smart|all`
   - Global settings, e.g. the screen: `cutpad settings set screenSleepSec=300 screenSaver=stars` (`cutpad settings --help` lists every key: screenDimSec, screenSleepSec, screenOffSec, screenSaver snake|bounce|stars|life|matrix|pong|lines|fireworks|cycle|off, bootAnimation, ledSleep, …)
4. `cutpad validate` must show no errors. Then tell the user what changed and that `cutpad undo` reverts it.

Find things instead of guessing: `cutpad presets <words>` (library actions, knob presets, templates) and
`cutpad apps <name>` (bundle IDs). Every command has `--help` with examples; add `--json` to parse output.

## Rules

- Labels ≤6 chars, toasts ≤10, knob label ≤7, profile names ≤10; uppercase ASCII.
- Don't overwrite keys the user didn't mention; pick an empty slot or ask.
- Add `--shell` or `--applescript` actions only when the user asked for them, and show the command.
- Never touch `~/Library/Application Support/CutPad/` files directly; always go through `cutpad`.
