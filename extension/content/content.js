// CutPad Meeting Bridge: content-script glue. Reports call-state changes (plus a
// heartbeat every 5 s while in a call) to the background worker and runs bridge commands.
//
// Built to stay cheap inside a Meet call, where the page mutates all the time:
// - Pages where no call can run (Meet home/landing, zoom.us marketing pages, frames
//   that are not the Zoom web client) get no observer and no timer. Top frames only
//   listen for an in-page navigation to a call page.
// - On call pages one MutationObserver watches the page, but its callback only looks
//   for records that can change the answer (a candidate button's label, state or
//   visibility, buttons added or removed, the page title). Video tiles, captions and
//   clocks are dropped after a quick test. A full detect() runs at most every 250 ms
//   and only after such a change.
// - One timer: the 5 s heartbeat while in a call (it also re-runs detect() to catch
//   changes no observer sees, such as CSS-only hiding), or a 5 s check in the lobby.
(function () {
  "use strict";
  const prev = window.__cutpadBridge;
  if (prev) {
    // A copy is already running in this page. Keep it, unless its extension context is
    // gone (the extension was reloaded); then stop it and take over. `true` is the marker
    // of a pre-1.2 copy, which can only still be here from before a reload.
    if (typeof prev.alive === "function" && prev.alive()) return;
    if (typeof prev.stop === "function") prev.stop();
  }

  const D = globalThis.CutPadDetect;
  const A = globalThis.CutPadActions;
  const site = D.siteFor(location.href);
  if (!site) return;
  const isTop = window.top === window;
  // Frames other than the top one only matter when they are the meeting client.
  if (!isTop && !D.callPage(location.href)) return;

  const HEARTBEAT_MS = 5000;
  const LOBBY_POLL_MS = 5000;
  const THROTTLE_MS = 250; // at most 4 full detect() runs per second from mutations
  const SETTLE_MS = 50; // let a burst of related mutations land before looking
  const CAND = D.CANDIDATES;
  const OBSERVE = {
    subtree: true,
    childList: true,
    characterData: true,
    attributes: true,
    attributeFilter: [
      "aria-label", "data-tooltip", "title", "data-tooltip-label", "data-is-muted",
      "aria-pressed", "hidden", "aria-hidden", "role",
    ],
  };

  let last = null; // last sent state (JSON string)
  let lastSentAt = 0;
  let reported = false; // have we told the background we're in a call?
  let dead = false;
  let active = false; // observing a call page
  let pending = null; // throttled check
  let lastCheckAt = 0;
  let tick = null; // heartbeat / lobby timer
  let observer = null;
  let wired = false;
  let lastUrl = location.href;

  const self = {
    alive() {
      try {
        return !dead && !!(chrome.runtime && chrome.runtime.id);
      } catch (e) {
        return false;
      }
    },
    stop: die,
  };
  window.__cutpadBridge = self;

  function send(msg) {
    if (dead) return;
    try {
      chrome.runtime.sendMessage(msg).catch(() => {});
    } catch (e) {
      // "Extension context invalidated": the extension was reloaded; stop quietly and let
      // the newly injected copy take over this page.
      die();
    }
  }

  function check() {
    clearTimeout(pending);
    pending = null;
    if (dead || !active) return;
    lastCheckAt = Date.now();
    const s = D.detect(document, { site: site, url: location.href });
    if (!s.inCall) {
      if (reported) {
        send({ kind: "gone" });
        reported = false;
        last = null;
      }
      return;
    }
    const state = {
      site: s.site,
      inCall: true,
      mic: s.mic,
      cam: s.cam,
      hand: s.hand,
      title: s.title,
      visible: document.visibilityState === "visible",
    };
    const json = JSON.stringify(state);
    const now = Date.now();
    // 500 ms of slack: hidden tabs round timers up to whole seconds.
    if (json !== last || now - lastSentAt >= HEARTBEAT_MS - 500) {
      send({ kind: "state", state: state });
      last = json;
      lastSentAt = now;
      reported = true;
    }
  }

  function schedule() {
    if (pending || !active || dead) return;
    pending = setTimeout(check, Math.max(SETTLE_MS, lastCheckAt + THROTTLE_MS - Date.now()));
  }

  function onTick() {
    tick = null;
    if (!self.alive()) return die(); // orphaned by an extension reload
    check();
    armTick();
  }

  function armTick() {
    clearTimeout(tick);
    tick = null;
    if (dead || !active) return;
    const delay = reported ? Math.max(THROTTLE_MS, lastSentAt + HEARTBEAT_MS - 500 - Date.now()) : LOBBY_POLL_MS;
    tick = setTimeout(onTick, delay);
  }

  // --- which mutations can change detect()'s answer -------------------------------
  // detect() reads candidate elements (CAND): their label attributes and text, their
  // data-is-muted / aria-pressed, hidden / aria-hidden up the tree, and document.title.
  function holdsCandidate(n) {
    if (n.nodeType !== 1) return false;
    return n.matches(CAND) || (n.firstElementChild !== null && n.querySelector(CAND) !== null);
  }

  function relevant(records) {
    let seen = null; // childList targets already found not to be inside a candidate
    for (let i = 0; i < records.length; i++) {
      const r = records[i];
      const t = r.target;
      if (r.type === "attributes") {
        const a = r.attributeName;
        if (a === "role" || a === "data-is-muted") return true; // may enter or leave CAND
        if (t.matches(CAND)) return true;
        if ((a === "hidden" || a === "aria-hidden") && t.firstElementChild !== null && t.querySelector(CAND) !== null) return true;
      } else if (r.type === "childList") {
        if (seen !== t) {
          if (t.nodeName === "TITLE" || (t.nodeType === 1 && t.closest(CAND))) return true; // title / label text
          seen = t; // busy containers (captions, tiles) usually repeat across a batch
        }
        const added = r.addedNodes;
        const removed = r.removedNodes;
        if (t === document.head) {
          // Scripts and styles come and go here; only a new or removed <title> matters.
          for (let j = 0; j < added.length; j++) if (added[j].nodeName === "TITLE") return true;
          for (let j = 0; j < removed.length; j++) if (removed[j].nodeName === "TITLE") return true;
          continue;
        }
        for (let j = 0; j < added.length; j++) if (holdsCandidate(added[j])) return true;
        for (let j = 0; j < removed.length; j++) if (holdsCandidate(removed[j])) return true;
      } else {
        const p = t.parentNode; // characterData
        if (p && p.nodeType === 1 && (p.nodeName === "TITLE" || p.closest(CAND))) return true;
      }
    }
    return false;
  }

  function onMutations(records) {
    if (pending || dead) return; // a check is already coming
    if (relevant(records)) schedule();
  }

  // --- activation -----------------------------------------------------------------
  function activate() {
    if (active || dead) return;
    active = true;
    wire();
    if (!observer) observer = new MutationObserver(onMutations);
    observer.observe(document.documentElement || document, OBSERVE);
    check();
    armTick();
  }

  function deactivate() {
    if (!active) return;
    active = false;
    if (observer) observer.disconnect();
    clearTimeout(pending);
    pending = null;
    clearTimeout(tick);
    tick = null;
    if (reported) send({ kind: "gone" });
    reported = false;
    last = null;
  }

  function die() {
    if (dead) return;
    deactivate();
    dead = true;
    unwatchNavigation();
    if (window.__cutpadBridge === self) window.__cutpadBridge = false;
  }

  function onHide() {
    if (reported) send({ kind: "gone" });
    reported = false;
    last = null;
  }

  function onMessage(msg, _sender, sendResponse) {
    if (!msg || msg.kind !== "command" || dead) return false;
    A.runAction(document, msg.action, { site: site, url: location.href })
      .then((r) => sendResponse(r))
      .catch((e) => sendResponse({ ok: false, error: String((e && e.message) || e) }))
      .finally(() => setTimeout(check, 300)); // report the new state promptly
    return true; // async response
  }

  // Page listeners and the command channel, added the first time a call page is seen.
  function wire() {
    if (wired) return;
    wired = true;
    window.addEventListener("pagehide", onHide);
    window.addEventListener("pageshow", schedule);
    document.addEventListener("visibilitychange", schedule);
    chrome.runtime.onMessage.addListener(onMessage);
  }

  // --- in-page navigation (single-page apps) ----------------------------------------
  const nav = window.navigation;
  let navPoll = null;
  function onNavigate() {
    if (dead || location.href === lastUrl) return;
    lastUrl = location.href;
    if (!D.callPage(lastUrl)) deactivate();
    else if (active) schedule();
    else activate();
  }
  function watchNavigation() {
    if (nav && typeof nav.addEventListener === "function") {
      nav.addEventListener("currententrychange", onNavigate);
    } else {
      // No Navigation API (Chromium < 102): back/forward plus a cheap URL compare.
      window.addEventListener("popstate", onNavigate);
      navPoll = setInterval(onNavigate, 5000);
    }
  }
  function unwatchNavigation() {
    if (nav && typeof nav.removeEventListener === "function") nav.removeEventListener("currententrychange", onNavigate);
    window.removeEventListener("popstate", onNavigate);
    clearInterval(navPoll);
  }

  watchNavigation();
  if (D.callPage(location.href)) activate();
})();
