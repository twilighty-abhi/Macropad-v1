// CutPad Meeting Bridge: pure detection of in-call state for Google Meet and the
// Zoom web client. No chrome.* APIs and no side effects, so it can be unit-tested
// with jsdom: detect(document[, {site, url}]) -> {site, inCall, mic, cam, hand, title}.
//
// Heuristics use accessible labels (aria-label, data-tooltip, title, visible text)
// and data-is-muted / aria-pressed, never hashed class names. English UI only.
(function (root) {
  "use strict";

  const CANDIDATES =
    'button, [role="button"], [role="menuitem"], [role="switch"], [role="checkbox"], [data-is-muted]';

  const WS_RE = /[ \s]+/g;
  const SEP_RE = /^\s*[(:,]/;

  function norm(s) {
    return String(s || "")
      .replace(WS_RE, " ")
      .trim()
      .toLowerCase();
  }

  const LABEL_ATTRS = ["aria-label", "data-tooltip", "title", "data-tooltip-label"];

  // All the label variants an element exposes, normalised.
  function labelsOf(el) {
    const out = [];
    if (el.getAttribute) {
      for (let i = 0; i < LABEL_ATTRS.length; i++) {
        const v = el.getAttribute(LABEL_ATTRS[i]);
        if (v) out.push(norm(v));
      }
    }
    const text = norm(el.textContent);
    if (text && text.length <= 60) out.push(text);
    return out;
  }

  // Hidden by itself: hidden attribute, aria-hidden, or an inline display/visibility
  // style. Reading el.style allocates, so only do it when a style attribute exists.
  function selfHidden(n) {
    if (n.hidden || n.getAttribute("aria-hidden") === "true") return true;
    if (!n.hasAttribute("style")) return false;
    const st = n.style;
    return !!(st && (st.display === "none" || st.visibility === "hidden"));
  }

  // memo (optional Map) caches the answer per ancestor, so a whole-page scan walks
  // each ancestor once instead of once per button below it.
  function isHidden(el, memo) {
    if (!memo) {
      for (let n = el; n && n.nodeType === 1; n = n.parentElement) if (selfHidden(n)) return true;
      return false;
    }
    const path = [];
    let res = false;
    for (let n = el; n && n.nodeType === 1; n = n.parentElement) {
      const known = memo.get(n);
      if (known !== undefined) {
        res = known;
        break;
      }
      path.push(n);
      if (selfHidden(n)) {
        res = true;
        break;
      }
    }
    // Everything on the walked path shares the answer: below a hidden node is hidden,
    // and if nothing was hidden the whole chain up to the known/visible root is visible.
    for (let i = 0; i < path.length; i++) memo.set(path[i], res);
    return res;
  }

  function looksRendered(el) {
    try {
      return el.getClientRects().length > 0;
    } catch (e) {
      return false;
    }
  }

  // Non-hidden candidates in document order.
  function visibleCandidates(doc) {
    const all = doc.querySelectorAll(CANDIDATES);
    const memo = new Map();
    const out = [];
    for (let i = 0; i < all.length; i++) if (!isHidden(all[i], memo)) out.push(all[i]);
    return out;
  }

  // Candidate clickable elements, rendered ones first (jsdom has no layout, so
  // rendering is only a preference, never a filter).
  function candidates(doc) {
    const list = visibleCandidates(doc);
    const shown = [];
    const rest = [];
    for (const el of list) (looksRendered(el) ? shown : rest).push(el);
    return shown.concat(rest);
  }

  // A matcher is a string (label starts with it, ignoring a trailing shortcut hint
  // like "(⌘ + d)") or a RegExp tested against the normalised label.
  function matches(label, m) {
    if (m instanceof RegExp) return m.test(label);
    if (label === m) return true;
    return label.startsWith(m) && SEP_RE.test(label.slice(m.length));
  }

  function anyMatch(labels, matchers) {
    for (let i = 0; i < labels.length; i++) {
      for (let j = 0; j < matchers.length; j++) if (matches(labels[i], matchers[j])) return true;
    }
    return false;
  }

  // One page scan shared by every question detect() asks: the visible candidates in
  // document order, their labels (computed once, lazily) and whether they are
  // rendered (asked only of elements that match something, so layout is read for a
  // handful of buttons instead of every button on the page).
  function Scan(doc) {
    this.els = visibleCandidates(doc);
    this.labels = new Array(this.els.length);
    this.rendered = new Array(this.els.length);
  }
  Scan.prototype.labelsAt = function (i) {
    return this.labels[i] || (this.labels[i] = labelsOf(this.els[i]));
  };
  Scan.prototype.renderedAt = function (i) {
    const r = this.rendered[i];
    return r === undefined ? (this.rendered[i] = looksRendered(this.els[i])) : r;
  };
  // Same answer as walking candidates() (rendered first, then the rest, each in
  // document order) and returning the first element for which pred(i) holds.
  Scan.prototype.first = function (pred) {
    let fallback = null;
    for (let i = 0; i < this.els.length; i++) {
      if (!pred(i)) continue;
      if (this.renderedAt(i)) return this.els[i];
      if (fallback === null) fallback = this.els[i];
    }
    return fallback;
  };
  Scan.prototype.find = function (matchers) {
    if (!matchers.length) return null;
    return this.first((i) => anyMatch(this.labelsAt(i), matchers));
  };

  // First element (in candidate order) having a label that matches any matcher.
  // cands: optional element list, already in the wanted order.
  function find(doc, matchers, cands) {
    if (!cands) return new Scan(doc).find(matchers);
    for (const el of cands) {
      if (anyMatch(labelsOf(el), matchers)) return el;
    }
    return null;
  }

  function siteFor(url) {
    let host = "";
    try {
      host = new URL(url).hostname.toLowerCase();
    } catch (e) {
      return null;
    }
    if (host === "meet.google.com") return "meet";
    if (host === "zoom.us" || host.endsWith(".zoom.us") || host === "zoom.com" || host.endsWith(".zoom.com")) return "zoom";
    return null;
  }

  // Pages on which a call can be running. Everything else on these hosts (Meet home
  // and landing pages, zoom.us marketing/sign-in/support pages) is left alone: the
  // content script only waits for an in-page navigation there.
  const MEET_NON_CALL = /^\/(?:(?:landing|home)(?:\/.*)?)?$/i;
  const ZOOM_WEB_CLIENT = /(?:^|\/)wc(?:\/|$)/i;
  function callPage(url) {
    const site = siteFor(url);
    if (!site) return false;
    let path = "/";
    try {
      path = new URL(url).pathname;
    } catch (e) {
      return false;
    }
    if (site === "meet") return !MEET_NON_CALL.test(path);
    return ZOOM_WEB_CLIENT.test(path);
  }

  // ---- Google Meet ---------------------------------------------------------
  const MEET = {
    leave: ["leave call", "leave meeting", "hang up", "end call"],
    micOn: ["turn off microphone", "mute microphone", "mute mic"], // verb = opposite of state
    micOff: ["turn on microphone", "unmute microphone", "unmute mic"],
    micAny: [/microphone/],
    camOn: ["turn off camera", "stop camera", "camera is on"],
    camOff: ["turn on camera", "start camera", "camera is off"],
    camAny: [/camera/],
    handUp: ["lower hand", "lower your hand"],
    handDown: ["raise hand", "raise your hand"],
  };

  // ---- Zoom web client -----------------------------------------------------
  // Zoom labels are short words ("Mute", "End"), so match them exactly to avoid
  // "Mute All", "End-to-end encrypted" and friends.
  const ZOOM = {
    leave: [/^(leave|end)( the)?( meeting| call)?$/],
    micOn: [/^mute( my)?( microphone| mic| audio)?$/],
    micOff: [/^unmute( my)?( microphone| mic| audio)?$/],
    micAny: [],
    camOn: [/^stop( my)? (video|camera)$/, /^turn off camera$/],
    camOff: [/^start( my)? (video|camera)$/, /^turn on camera$/],
    camAny: [],
    handUp: [/^lower( my)? hand$/],
    handDown: [/^raise( my)? hand$/],
  };

  const TABLE = { meet: MEET, zoom: ZOOM };

  // Mic/cam state from data-is-muted on a button labelled about that device.
  function mutedAttrState(scan, any) {
    if (!any.length) return null;
    const el = scan.first((i) => {
      const v = scan.els[i].getAttribute("data-is-muted");
      return (v === "true" || v === "false") && anyMatch(scan.labelsAt(i), any);
    });
    return el ? (el.getAttribute("data-is-muted") === "true" ? "off" : "on") : null;
  }

  function deviceState(scan, onM, offM, anyM) {
    const attr = mutedAttrState(scan, anyM);
    if (attr) return attr;
    // Check "off" matchers first: "unmute ..." must win over the "mute" prefix.
    if (scan.find(offM)) return "off";
    if (scan.find(onM)) return "on";
    return "unknown";
  }

  function handState(scan, t) {
    if (scan.find(t.handUp)) return "up";
    const el = scan.find(t.handDown);
    if (el) return el.getAttribute("aria-pressed") === "true" ? "up" : "down";
    return "unknown";
  }

  function titleFor(doc, site, url) {
    let t = norm(doc.title) ? String(doc.title).replace(/\s+/g, " ").trim() : "";
    let path = "";
    try {
      path = new URL(url).pathname;
    } catch (e) {}
    if (site === "meet") {
      t = t.replace(/^(google )?meet\s*[-–—:]\s*/i, "").replace(/\s*[-–—]\s*google meet$/i, "");
      const code = (path.match(/[a-z]{3}-[a-z]{4}-[a-z]{3}/) || [])[0];
      if (!t || /^(google )?meet$/i.test(t)) t = code || "Google Meet";
    } else if (site === "zoom") {
      t = t.replace(/\s*[-–—|]\s*zoom$/i, "");
      const id = (path.match(/\/(?:wc|j|s)\/(?:join\/)?(\d{6,})/) || [])[1];
      if (!t || /^zoom( meeting)?$/i.test(t)) t = id ? "Zoom " + id : "Zoom Meeting";
    }
    return t.slice(0, 80);
  }

  function detect(doc, opts) {
    opts = opts || {};
    const url = opts.url || (doc.location && doc.location.href) || "";
    const site = opts.site || siteFor(url);
    const none = { site: site, inCall: false, mic: "unknown", cam: "unknown", hand: "unknown", title: "" };
    const t = TABLE[site];
    if (!t || !doc || !doc.querySelectorAll) return none;
    const scan = new Scan(doc);
    if (!scan.find(t.leave)) return none;
    // Zoom pre-join pages have Mute/Start Video previews but no Leave/End; the
    // Leave button alone is the in-call signal for both sites.
    return {
      site: site,
      inCall: true,
      mic: deviceState(scan, t.micOn, t.micOff, t.micAny),
      cam: deviceState(scan, t.camOn, t.camOff, t.camAny),
      hand: handState(scan, t),
      title: titleFor(doc, site, url),
    };
  }

  const api = { detect, siteFor, callPage, find, candidates, labelsOf, norm, TABLE, CANDIDATES };
  root.CutPadDetect = api;
  if (typeof module !== "undefined" && module.exports) module.exports = api;
})(typeof globalThis !== "undefined" ? globalThis : this);
