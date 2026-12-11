// background.js timers: reconnect backoff, alarm hand-off, heartbeat only while needed.
"use strict";
const test = require("node:test"), assert = require("node:assert/strict"), vm = require("vm"), fs = require("fs");
const src = fs.readFileSync(require("path").join(__dirname, "..", "background.js"), "utf8");

function load() {
  const timers = new Map(); let tid = 0;
  const listeners = {};
  const ev = (name) => ({ addListener(f) { (listeners[name] = listeners[name] || []).push(f); } });
  const sockets = [];
  class WS { constructor(u) { this.url = u; this.readyState = 0; this.sent = []; sockets.push(this); }
    send(d) { this.sent.push(JSON.parse(d)); } close() { this.readyState = 3; this.onclose && this.onclose(); }
    static get OPEN() { return 1; } static get CONNECTING() { return 0; } }
  const ctx = { module: { exports: {} }, navigator: {}, console,
    setTimeout: (f, ms) => { timers.set(++tid, { f, ms, kind: "t" }); return tid; }, clearTimeout: (id) => timers.delete(id),
    setInterval: (f, ms) => { timers.set(++tid, { f, ms, kind: "i" }); return tid; }, clearInterval: (id) => timers.delete(id),
    WebSocket: WS,
    chrome: { runtime: { onMessage: ev("msg"), onStartup: ev("startup"), onInstalled: ev("installed") }, tabs: { onRemoved: ev("removed"), query: async () => [] },
      alarms: { create() {}, onAlarm: ev("alarm") }, scripting: { executeScript: async () => {} } } };
  vm.runInNewContext(src, ctx);
  const fire = (id) => { const t = timers.get(id); if (t.kind === "t") timers.delete(id); t.f(); };
  return { ctx, timers, sockets, listeners, fire };
}

test("reconnect backoff 1,2,4,8,10 s, then only the 30 s alarm retries", () => {
  const b = load();
  const delays = [];
  for (let i = 0; i < 8; i++) {
    const s = b.sockets.at(-1);
    s.readyState = 3; s.onerror && s.onerror(); s.onclose();
    const t = [...b.timers].find(([, t]) => t.kind === "t");
    if (!t) break;
    delays.push(t[1].ms);
    b.fire(t[0]);
  }
  assert.deepEqual(delays, [1000, 2000, 4000, 8000, 10000]);
  assert.equal([...b.timers.values()].filter((t) => t.kind === "i").length, 0, "no intervals while disconnected");
  const n = b.sockets.length;
  b.listeners.alarm[0]({ name: "cutpad-keepalive" });
  assert.equal(b.sockets.length, n + 1, "alarm reconnects");
});

test("heartbeat interval only while connected with a call; tab close forgets it", () => {
  const b = load();
  const s = b.sockets.at(-1);
  s.readyState = 1; s.onopen();
  const intervals = () => [...b.timers.values()].filter((t) => t.kind === "i").map((t) => t.ms).sort();
  assert.deepEqual(intervals(), [20000], "only the ping while no call");
  const reply = () => {};
  b.listeners.msg[0]({ kind: "state", state: { site: "meet", inCall: true, mic: "on", cam: "on", hand: "down", title: "x", visible: true } }, { tab: { id: 7 }, frameId: 0 }, reply);
  assert.deepEqual(intervals(), [20000, 5000].sort());
  assert.equal(s.sent.at(-1).type, "state");
  b.listeners.removed[0](7);
  assert.equal(s.sent.at(-1).type, "gone");
  assert.equal(b.ctx.module.exports.calls.size, 0);
  assert.deepEqual(intervals(), [20000]);
  s.close(); // reconnect after a drop: no duplicate pings
  const s2 = b.sockets.at(-1) === s ? null : b.sockets.at(-1);
  const t = [...b.timers].find(([, t]) => t.kind === "t"); b.fire(t[0]);
  const s3 = b.sockets.at(-1); s3.readyState = 1; s3.onopen();
  assert.deepEqual(intervals(), [20000]);
  void s2;
});
