// CutPad Meeting Bridge: background service worker.
// One WebSocket to CutPad.app (ws://127.0.0.1:47613/bridge, spec §6). Relays
// content-script call states to the app and app commands to the right tab.
"use strict";

const BRIDGE_URL = "ws://127.0.0.1:47613/bridge";
const PROTOCOL_VERSION = 1;
const PING_MS = 20000;
const BACKOFF_MIN_MS = 1000;
const BACKOFF_MAX_MS = 10000;
// After the 1 s -> 10 s timer backoff (about 25 s) the worker stops retrying on its own
// and lets the 30 s keep-alive alarm try again, so a machine without CutPad running
// does not keep waking up for nothing.
const KEEPALIVE_ALARM = "cutpad-keepalive";
const COMMAND_TIMEOUT_MS = 5000;
const HEARTBEAT_MS = 5000;
// Content scripts report every 5 s, but Chrome may throttle timers in long-hidden
// tabs to about once a minute. The app drops states older than 15 s, so the worker
// re-sends the cached state every 5 s for tabs that reported within FRESH_MS.
// Closed tabs and navigations still go away at once (tabs.onRemoved, pagehide).
const FRESH_MS = 75000;

// --- browser name -----------------------------------------------------------
function detectBrowser(nav) {
  nav = nav || (typeof navigator !== "undefined" ? navigator : {});
  const brands = (nav.userAgentData && nav.userAgentData.brands) || [];
  const hay = brands.map((b) => b.brand).join(" ") + " " + (nav.userAgent || "");
  return /\bDia\b/i.test(hay) ? "Dia" : "Chrome";
}
const BROWSER = detectBrowser();

// --- per-tab call state -----------------------------------------------------
// tabId -> {frameId, msg (spec "state" message), at (ms, last report), sentAt (ms)}
const calls = new Map();

const tabKey = (tabId) => BROWSER + ":" + tabId;

function parseTabKey(key) {
  const m = /^(.*):(\d+)$/.exec(String(key || ""));
  if (!m || m[1] !== BROWSER) return null;
  return Number(m[2]);
}

// --- WebSocket --------------------------------------------------------------
let ws = null;
let backoff = BACKOFF_MIN_MS;
let reconnectTimer = null;
let pingTimer = null;
let heartbeatTimer = null;
let lastError = null;
let connectedSince = null;

function sendRaw(obj) {
  if (ws && ws.readyState === WebSocket.OPEN) {
    ws.send(JSON.stringify(obj));
    return true;
  }
  return false;
}

function connect() {
  if (ws && (ws.readyState === WebSocket.OPEN || ws.readyState === WebSocket.CONNECTING)) return;
  clearTimeout(reconnectTimer);
  reconnectTimer = null;
  let sock;
  try {
    sock = new WebSocket(BRIDGE_URL);
  } catch (e) {
    lastError = String(e && e.message ? e.message : e);
    scheduleReconnect();
    return;
  }
  ws = sock;
  sock.onopen = () => {
    backoff = BACKOFF_MIN_MS;
    lastError = null;
    connectedSince = Date.now();
    sendRaw({ type: "hello", version: PROTOCOL_VERSION, browser: BROWSER });
    resendAll();
    clearInterval(pingTimer);
    pingTimer = setInterval(() => sendRaw({ type: "ping" }), PING_MS);
    updateHeartbeat();
  };
  sock.onmessage = (ev) => {
    let msg;
    try {
      msg = JSON.parse(ev.data);
    } catch (e) {
      return;
    }
    if (msg && msg.type === "command") handleCommand(msg);
  };
  sock.onerror = () => {
    lastError = "cannot reach CutPad app on 127.0.0.1:47613";
  };
  sock.onclose = () => {
    if (ws === sock) ws = null;
    connectedSince = null;
    clearInterval(pingTimer);
    pingTimer = null;
    updateHeartbeat();
    scheduleReconnect();
  };
}

function scheduleReconnect() {
  if (reconnectTimer) return;
  if (backoff > BACKOFF_MAX_MS) return; // timer backoff used up: the alarm retries
  const delay = backoff;
  backoff = backoff >= BACKOFF_MAX_MS ? BACKOFF_MAX_MS + 1 : Math.min(backoff * 2, BACKOFF_MAX_MS);
  reconnectTimer = setTimeout(() => {
    reconnectTimer = null;
    connect();
  }, delay);
}

// Drop calls whose tab stopped reporting (closed without a goodbye, frozen...).
function prune() {
  const now = Date.now();
  for (const [tabId, c] of calls) if (now - c.at > FRESH_MS) forget(tabId);
}

function resendAll(onlyIfOlderThan) {
  prune();
  const now = Date.now();
  for (const c of calls.values()) {
    if (onlyIfOlderThan && now - (c.sentAt || 0) < onlyIfOlderThan) continue;
    if (sendRaw(c.msg)) c.sentAt = now;
  }
}

// The heartbeat timer only runs while connected with at least one call to report.
function updateHeartbeat() {
  const want = calls.size > 0 && !!ws && ws.readyState === WebSocket.OPEN;
  if (want && !heartbeatTimer) {
    heartbeatTimer = setInterval(() => {
      resendAll(HEARTBEAT_MS - 500);
      updateHeartbeat();
    }, HEARTBEAT_MS);
  } else if (!want && heartbeatTimer) {
    clearInterval(heartbeatTimer);
    heartbeatTimer = null;
  }
}

// --- commands from the app ----------------------------------------------------
function withTimeout(p, ms) {
  let timer;
  return Promise.race([
    p,
    new Promise((_, rej) => {
      timer = setTimeout(() => rej(new Error("timed out waiting for the tab")), ms);
    }),
  ]).finally(() => clearTimeout(timer));
}

async function handleCommand(cmd) {
  const reply = (ok, error) => sendRaw({ type: "result", id: cmd.id, ok: ok, error: ok ? null : error });
  const tabId = parseTabKey(cmd.tab);
  if (tabId === null) return reply(false, "tab not in this browser: " + cmd.tab);
  const c = calls.get(tabId);
  if (!c) return reply(false, "no call in tab " + cmd.tab);
  try {
    const r = await withTimeout(
      chrome.tabs.sendMessage(tabId, { kind: "command", id: cmd.id, action: cmd.action }, { frameId: c.frameId }),
      COMMAND_TIMEOUT_MS
    );
    if (!r) return reply(false, "no response from tab");
    reply(!!r.ok, r.error || null);
  } catch (e) {
    reply(false, String((e && e.message) || e));
  }
}

// --- messages from content scripts and the popup ------------------------------
function forget(tabId, frameId) {
  const c = calls.get(tabId);
  if (!c || (frameId !== undefined && c.frameId !== frameId)) return;
  calls.delete(tabId);
  sendRaw({ type: "gone", tab: tabKey(tabId) });
  updateHeartbeat();
}

chrome.runtime.onMessage.addListener((msg, sender, sendResponse) => {
  if (!msg) return false;
  if (msg.kind === "popup") {
    connect();
    prune();
    sendResponse({
      browser: BROWSER,
      connected: !!(ws && ws.readyState === WebSocket.OPEN),
      connectedSince: connectedSince,
      lastError: lastError,
      url: BRIDGE_URL,
      calls: Array.from(calls.entries()).map(([tabId, c]) => Object.assign({ tabId: tabId, ageMs: Date.now() - c.at }, c.msg)),
    });
    return false;
  }
  if (msg.kind === "reconnect") {
    backoff = BACKOFF_MIN_MS;
    if (ws) ws.close();
    clearTimeout(reconnectTimer);
    reconnectTimer = null;
    setTimeout(connect, 50);
    sendResponse({ ok: true });
    return false;
  }
  const tab = sender && sender.tab;
  if (!tab || tab.id === undefined) return false;
  if (msg.kind === "state" && msg.state) {
    const s = msg.state;
    const out = {
      type: "state",
      tab: tabKey(tab.id),
      site: s.site,
      inCall: !!s.inCall,
      mic: s.mic,
      cam: s.cam,
      hand: s.hand,
      title: s.title || "",
      visible: !!s.visible,
    };
    const entry = { frameId: sender.frameId || 0, msg: out, at: Date.now(), sentAt: 0 };
    calls.set(tab.id, entry);
    connect();
    if (sendRaw(out)) entry.sentAt = entry.at;
    updateHeartbeat();
  } else if (msg.kind === "gone") {
    forget(tab.id, sender.frameId || 0);
  }
  return false;
});

chrome.tabs.onRemoved.addListener((tabId) => forget(tabId));
// Wake periodically so a dead worker reconnects even when no call is running.
chrome.alarms.create(KEEPALIVE_ALARM, { periodInMinutes: 0.5 });
chrome.alarms.onAlarm.addListener((a) => {
  if (a && a.name !== KEEPALIVE_ALARM) return;
  connect();
});
chrome.runtime.onStartup.addListener(connect);
chrome.runtime.onInstalled.addListener(connect);

// Content scripts only load into pages opened AFTER the extension is installed or reloaded.
// A call that is already running must not need a page reload (that would drop the call),
// so inject into every open Meet/Zoom tab now, and again a few seconds later in case an
// old copy from before an extension reload was still holding the page.
const CONTENT_FILES = ["content/detect.js", "content/actions.js", "content/content.js"];
async function injectIntoOpenTabs() {
  let tabs = [];
  try {
    tabs = await chrome.tabs.query({ url: ["https://meet.google.com/*", "https://*.zoom.us/*", "https://zoom.us/*"] });
  } catch (e) { return; }
  for (const t of tabs) {
    const isMeet = (t.url || "").startsWith("https://meet.google.com/");
    try {
      await chrome.scripting.executeScript({ target: { tabId: t.id, allFrames: !isMeet }, files: CONTENT_FILES });
    } catch (e) { /* tab not scriptable (discarded, error page…) */ }
  }
}
function injectSoon() { injectIntoOpenTabs(); setTimeout(injectIntoOpenTabs, 3000); }
chrome.runtime.onInstalled.addListener(injectSoon);
chrome.runtime.onStartup.addListener(injectSoon);
connect();

if (typeof module !== "undefined" && module.exports) {
  module.exports = { detectBrowser, parseTabKey, calls };
}
