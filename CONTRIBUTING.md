# Contributing to CUTPAD

Thanks for your interest! Bug reports, profiles for new apps, hardware builds, docs fixes and code are all welcome. By taking part you agree to follow the [Code of Conduct](CODE_OF_CONDUCT.md).

## Ways to help

- **Report a bug** or **suggest a feature** with the [issue templates](https://github.com/twilighty-abhi/Macropad-v1/issues/new/choose).
- **Share your build:** photos, a case design or a PCB for `docs/`.
- **Add presets or profiles** for apps you use: library actions live in `app/Sources/CutPad/PresetLibrary.swift`, the factory profiles in `spec/make_defaults.py`.
- **Keep the meeting bridge working:** Meet and Zoom change their markup now and then; the button labels it looks for are at the top of `extension/content/detect.js`.

For anything bigger than a small fix, please open an issue first so we can agree on the approach.

## Project layout

| Path | Language | Notes |
|---|---|---|
| `spec/SPEC.md` | – | The contract between firmware, app, extension and CLI. **Change it first** when a change crosses a boundary (protocol lines, profile schema, bridge messages, control API). |
| `firmware/` | CircuitPython 10 | Runs on a RAM-limited RP2040: avoid allocations in the main loop, never block on serial, never crash on bad input. |
| `app/` | Swift 5.10, SwiftUI, macOS 14+ | No third-party dependencies. `CutPadSystem` holds Mac system services, `CutPad` the app. |
| `cli/` | Swift 5.10 | `cutpad` CLI and MCP server; Foundation only, no dependency on the app package. |
| `extension/` | JavaScript, Manifest V3 | Talks only to `127.0.0.1`. Reads only meeting-control buttons and the page title. |

## Setting up

```sh
git clone https://github.com/twilighty-abhi/Macropad-v1.git
cd Macropad-v1
```

You need macOS 14+ with Xcode or the Command Line Tools, Python 3 and, for the extension tests, Node.js 22 or later. A pad is only needed for firmware work and end-to-end testing.

## Building and testing

```sh
# App: build and run the headless self-test, then build the release app
cd app && ./build_app.sh --test

# App: install your build and relaunch it
cd app && ./build_app.sh --install

# CLI
cd cli && swift build && .build/debug/cutpad --help

# Extension (Node + jsdom)
cd extension && npm install && npm test

# Default profiles: regenerate spec/profiles.default.json and firmware/profiles.json
python3 spec/make_defaults.py
```

Testing the CLI or MCP server without touching your real profiles: point `CUTPAD_CONTROL_SOCKET` at a scratch socket (the CLI then never launches the app), or set `CUTPAD_NO_LAUNCH=1`.

Firmware: copy `firmware/code.py` to the pad and watch the serial console. `DEBUG = True` in `code.py` prints HID reports instead of sending them and enables the `SIM` test commands; set it back to `False` before committing.

## Pull requests

1. Fork the repo and create a branch from `main`.
2. Keep each pull request focused on one change.
3. Update `spec/SPEC.md`, `AGENTS.md` and the docs when behaviour, the protocol or the CLI changes.
4. If you change the factory profiles, edit `spec/make_defaults.py` and regenerate; don't hand-edit `profiles.default.json` or `firmware/profiles.json`.
5. Run the tests above. CI runs them on every pull request.
6. Fill in the pull request template, including how you tested and, for UI changes, a screenshot.

### Style

- Match the surrounding code. Swift: four-space indentation, no force unwraps on user input. Python: keep firmware allocations out of the hot loop.
- Labels on the pad are uppercase ASCII and short (keys ≤6, toasts ≤10, knob ≤7, profile names ≤10).
- Write commit messages in the imperative ("Add Blender profile"), ideally in [Conventional Commits](https://www.conventionalcommits.org) style.
- Don't commit personal data: real profile exports, paths from your machine, meeting links, signing identities or build output (`app/build/`, `.build*`).

## License

CUTPAD is licensed under the [GPL-3.0](LICENSE). By contributing, you agree that your contributions are licensed under the same license.
