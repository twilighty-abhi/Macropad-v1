# Security policy

## Supported versions

CUTPAD is a hobby project. Security fixes go into the latest code on `main` and the latest release; older versions aren't patched.

## Reporting a vulnerability

**Please don't open a public issue for security problems.** Report them privately through GitHub's [private vulnerability reporting](https://github.com/twilighty-abhi/Macropad-v1/security/advisories/new) (the repository's **Security** tab › **Report a vulnerability**).

Include what's affected (app, CLI, extension or firmware), the version or commit, steps to reproduce and the impact you expect. You should get a first reply within a week. Once a fix is out, we'll credit you in the advisory unless you'd rather stay anonymous.

## Security model

CUTPAD runs entirely on your Mac and the pad; it has no servers and sends nothing over the internet.

| Surface | Protection |
|---|---|
| Control API (`cutpad` CLI, MCP) | A Unix socket in `~/Library/Application Support/CutPad/`, mode 0600: only your user account can connect. Nothing listens on the network. |
| Meeting bridge | A WebSocket on `127.0.0.1:47613` only. CutPad.app accepts connections only from `chrome-extension://` origins, so web pages can't connect. The extension runs only on `meet.google.com` and `zoom.us` pages and reads only the meeting-control buttons and the page title. |
| The pad | Trusted. The app runs the host actions the pad sends (`RUN`), and the pad's profiles are a plain file on its USB drive. |

Things to keep in mind:

- **Profiles can run code.** Shell and AppleScript actions run with your user's permissions every time the key is pressed. Only import `.cutpad` files and profiles from people you trust, and check them in the editor first.
- **Anyone who can write to the pad's CIRCUITPY drive can change what its keys do**, including Mac-side actions. Treat the pad like any other keyboard plugged into your Mac.
- **Other browser extensions** installed in the same browser could also connect to `127.0.0.1:47613`; the worst they can do is read the meeting state and press meeting buttons.
- **AI agents** using the CLI or MCP server can edit profiles. The agent guide tells them to add shell and AppleScript actions only when you ask, but review what they change; `cutpad undo` reverts the last change.

Reports about any of these surfaces are welcome.
