---
name: Bug report
about: Something on the pad, in CutPad.app, the cutpad CLI/MCP or the browser extension doesn't work
title: "[Bug] "
labels: bug
assignees: ''
---

<!-- Please remove personal data before posting: paths with your user name, meeting links, email addresses, private profile contents. For security problems, use private vulnerability reporting instead (see SECURITY.md). -->

**What happened**
A clear description of the bug.

**What you expected**

**Steps to reproduce**
1.
2.
3.

**Which part**
- [ ] Pad / firmware
- [ ] CutPad.app (editor, sync, settings, setup)
- [ ] Meeting mode / Meeting Bridge extension
- [ ] `cutpad` CLI or MCP server
- [ ] Docs / build scripts

**Versions**
- macOS:
- CutPad.app (`cutpad status`, or Get Info on the app):
- Firmware (Settings › Device, or the `CUTPAD 2 <fw>` line):
- CircuitPython (from `boot_out.txt` on CIRCUITPY):
- Browser and extension version (for meeting issues):
- How you installed the app (`build_app.sh --install`, DMG, ...):

**Logs**
<!-- Settings › Device shows the serial log. For more, quit CutPad and run:
     CUTPAD_DEBUG=1 /Applications/CutPad.app/Contents/MacOS/CutPad
     For firmware errors, paste the serial console output. -->

```
paste logs here
```

**Screenshots or photos**
<!-- Of the app, or of the OLED if the pad shows something unexpected. -->
