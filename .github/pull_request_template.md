## What this changes

<!-- A short description, and the issue it fixes: "Fixes #123". -->

## Which part

- [ ] Firmware (`firmware/`)
- [ ] CutPad.app (`app/`)
- [ ] CLI / MCP (`cli/`)
- [ ] Browser extension (`extension/`)
- [ ] Spec, default profiles or docs

## How I tested it

<!-- Commands you ran and what you checked by hand. Mention whether you tested on a real pad. -->

- [ ] `cd app && ./build_app.sh --test`
- [ ] `cd cli && swift build`
- [ ] `cd extension && npm test`
- [ ] On a real pad

## Checklist

- [ ] `spec/SPEC.md` is updated if the protocol, profile schema, bridge messages or control API changed
- [ ] `AGENTS.md` and `docs/` are updated if behaviour, the CLI or the MCP tools changed
- [ ] Default profiles were changed in `spec/make_defaults.py` and regenerated with `python3 spec/make_defaults.py`
- [ ] Screenshots are attached for UI changes
- [ ] No personal data (home paths, meeting links, emails, signing identities) or build output is committed
- [ ] I agree that my contribution is licensed under the GPL-3.0

## Screenshots

<!-- For UI or OLED changes. -->
