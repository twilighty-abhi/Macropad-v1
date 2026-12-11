// CutPad Meeting Bridge: perform a bridge action by clicking the site's own button.
// runAction(doc, action[, {site, url, wait}]) -> Promise<{ok, error}>.
// Uses CutPadDetect (detect.js) and only synthetic DOM events, so it works in a
// background tab and can be unit-tested with jsdom.
(function (root) {
  "use strict";

  const D = root.CutPadDetect || (typeof require === "function" ? require("./detect.js") : null);

  const ACTIONS = ["mic_toggle", "mic_mute", "mic_unmute", "cam_toggle", "hand_toggle", "leave"];

  function defaultWait(ms) {
    return new Promise((r) => setTimeout(r, ms));
  }

  // Press a button the way a user would. Frameworks listen on different events;
  // pointer/mouse down+up are harmless no-ops for Meet and Zoom, then one click.
  function press(el) {
    const win = (el.ownerDocument && el.ownerDocument.defaultView) || root;
    const opts = { bubbles: true, cancelable: true, composed: true, view: win, button: 0 };
    const Pointer = win.PointerEvent || win.MouseEvent;
    try {
      el.dispatchEvent(new Pointer("pointerdown", opts));
      el.dispatchEvent(new win.MouseEvent("mousedown", opts));
      el.dispatchEvent(new Pointer("pointerup", opts));
      el.dispatchEvent(new win.MouseEvent("mouseup", opts));
    } catch (e) {
      /* old environments: fall through to click() */
    }
    el.click();
  }

  // Poll for an element matching `matchers` for up to `ms`.
  async function waitFor(doc, matchers, ms, wait, exclude) {
    const step = 100;
    for (let t = 0; t <= ms; t += step) {
      const el = D.find(doc, matchers, D.candidates(doc).filter((c) => c !== exclude));
      if (el) return el;
      await wait(step);
    }
    return null;
  }

  function micButton(doc, t, state) {
    // Prefer the button whose label names the current state's verb.
    const order = state === "off" ? [t.micOff, t.micOn] : [t.micOn, t.micOff];
    for (const m of order) {
      const el = D.find(doc, m);
      if (el) return el;
    }
    if (t.micAny.length) {
      return Array.from(doc.querySelectorAll("[data-is-muted]")).find((el) =>
        D.labelsOf(el).some((l) => t.micAny.some((m) => m.test(l)))
      ) || null;
    }
    return null;
  }

  function camButton(doc, t, state) {
    const order = state === "off" ? [t.camOff, t.camOn] : [t.camOn, t.camOff];
    for (const m of order) {
      const el = D.find(doc, m);
      if (el) return el;
    }
    if (t.camAny.length) {
      return Array.from(doc.querySelectorAll("[data-is-muted]")).find((el) =>
        D.labelsOf(el).some((l) => t.camAny.some((m) => m.test(l)))
      ) || null;
    }
    return null;
  }

  const ok = () => ({ ok: true, error: null });
  const err = (e) => ({ ok: false, error: e });

  async function runAction(doc, action, opts) {
    opts = opts || {};
    const wait = opts.wait || defaultWait;
    if (!ACTIONS.includes(action)) return err("unknown action: " + action);
    const st = D.detect(doc, opts);
    const t = D.TABLE[st.site];
    if (!t) return err("not a meeting page");
    if (!st.inCall) return err("not in a call");

    switch (action) {
      case "mic_toggle":
      case "mic_mute":
      case "mic_unmute": {
        if (action === "mic_mute" && st.mic === "off") return ok();
        if (action === "mic_unmute" && st.mic === "on") return ok();
        if (action !== "mic_toggle" && st.mic === "unknown") return err("mic state unknown");
        const el = micButton(doc, t, st.mic);
        if (!el) return err("mic button not found");
        press(el);
        return ok();
      }
      case "cam_toggle": {
        const el = camButton(doc, t, st.cam);
        if (!el) return err("camera button not found");
        press(el);
        return ok();
      }
      case "hand_toggle": {
        let el = D.find(doc, st.hand === "up" ? t.handUp : t.handDown) || D.find(doc, t.handUp.concat(t.handDown));
        if (!el) {
          // Zoom (and newer Meet) keep Raise Hand inside a Reactions popover.
          const menu = D.find(doc, [/^reactions?\b/, /^(send a )?reaction\b/]);
          if (menu) {
            press(menu);
            el = await waitFor(doc, t.handUp.concat(t.handDown), 1000, wait);
          }
        }
        if (!el) return err("raise-hand button not found");
        press(el);
        return ok();
      }
      case "leave": {
        const el = D.find(doc, t.leave);
        if (!el) return err("leave button not found");
        press(el);
        // Confirmation dialogs: Zoom "Leave Meeting" (never "End Meeting for All"),
        // Meet (as host) "Just leave the call".
        const confirm = st.site === "zoom"
          ? [/^leave( the)? meeting$/]
          : [/^just leave the call$/, /^leave call$/, /^leave meeting$/];
        // Reply right away (the page may unload once we have left); handle the
        // dialog in the background. Tests pass awaitConfirm to wait for it.
        const confirming = waitFor(doc, confirm, 1500, wait, el).then((c) => {
          if (c && doc.contains(c)) press(c);
          return !!c;
        });
        if (opts.awaitConfirm) await confirming;
        return ok();
      }
    }
    return err("unhandled action");
  }

  const api = { runAction, press, ACTIONS };
  root.CutPadActions = api;
  if (typeof module !== "undefined" && module.exports) module.exports = api;
})(typeof globalThis !== "undefined" ? globalThis : this);
