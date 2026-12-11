// content.js in jsdom with a stub chrome.runtime: what reaches the background, and how
// often detect() runs, for relevant and irrelevant DOM changes.
"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("fs"), path = require("path");
const { JSDOM } = require("jsdom");
const F = require("./fixtures.js");
const EXT = path.join(__dirname, "..", "content");
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

function boot(html, url) {
  const dom = new JSDOM(html, { url, runScripts: "dangerously" });
  const w = dom.window;
  const sent = [];
  w.chrome = { runtime: { id: "test", sendMessage: (m) => { sent.push(m); return Promise.resolve(); }, onMessage: { addListener() {} } } };
  for (const f of ["detect.js", "actions.js"]) w.eval(fs.readFileSync(path.join(EXT, f), "utf8"));
  const D = w.CutPadDetect, real = D.detect;
  let calls = 0;
  D.detect = function () { calls++; return real.apply(this, arguments); };
  w.eval(fs.readFileSync(path.join(EXT, "content.js"), "utf8"));
  return { w, doc: w.document, sent, calls: () => calls, states: () => sent.filter((m) => m.kind === "state").map((m) => m.state), stop: () => { w.__cutpadBridge.stop(); w.close(); } };
}

test("content: relevant changes are reported, page churn costs no detect()", async () => {
  const p = boot(F.meet({}), "https://meet.google.com/abc-defg-hij");
  assert.equal(p.states().length, 1);
  assert.equal(p.states()[0].mic, "on");
  await sleep(300); // jsdom fires pageshow after load, which (rightly) re-checks once
  const c0 = p.calls();
  // churn that cannot change the answer: captions, tiles without buttons, style/class
  const box = p.doc.createElement("div"); p.doc.body.appendChild(box);
  for (let i = 0; i < 20; i++) {
    for (let k = 0; k < 10; k++) { const s = p.doc.createElement("span"); s.textContent = "word" + k; box.appendChild(s); }
    while (box.childNodes.length > 30) box.removeChild(box.firstChild);
    box.setAttribute("aria-label", "speaking " + i); box.className = "c" + i; box.style.opacity = String(i / 20);
    await sleep(15);
  }
  await sleep(400);
  assert.equal(p.calls() - c0, 0, "no detect() for irrelevant mutations");
  // mic flipped by the site (attribute change)
  p.w.eval("siteMicToggle()");
  await sleep(350);
  assert.equal(p.states().at(-1).mic, "off");
  // title change
  p.doc.title = "Weekly sync - Google Meet";
  await sleep(350);
  assert.equal(p.states().at(-1).title, "Weekly sync");
  // leave button removed (childList) -> gone
  p.doc.querySelector("#toolbar").remove();
  await sleep(350);
  assert.equal(p.sent.at(-1).kind, "gone");
  assert.ok(p.calls() - c0 <= 4, "one detect per relevant change, got " + (p.calls() - c0));
  p.stop();
});

test("content: text-only label change inside a button (characterData) is seen", async () => {
  const html = `<title>Zoom</title><button id="m"><span>Mute</span></button><button>Stop Video</button><button>Leave</button>`;
  const p = boot(html, "https://app.zoom.us/wc/987654321/join");
  assert.equal(p.states()[0].mic, "on");
  p.doc.querySelector("#m span").firstChild.data = "Unmute";
  await sleep(350);
  assert.equal(p.states().at(-1).mic, "off");
  // a hand button mounted later (popover)
  const b = p.doc.createElement("div"); b.innerHTML = "<button>Lower Hand</button>"; p.doc.body.appendChild(b);
  await sleep(350);
  assert.equal(p.states().at(-1).hand, "up");
  // hidden attribute on an ancestor
  b.hidden = true;
  await sleep(350);
  assert.equal(p.states().at(-1).hand, "unknown");
  p.stop();
});

test("content: non-call pages and frames get no observer, no timer, no messages", async () => {
  for (const url of ["https://meet.google.com/landing", "https://zoom.us/pricing"]) {
    const p = boot(`<title>x</title><button>Leave</button><button>Mute</button>`, url);
    p.doc.body.appendChild(p.doc.createElement("button")).textContent = "End";
    await sleep(350);
    assert.equal(p.calls(), 0, url);
    assert.equal(p.sent.length, 0, url);
    p.stop();
  }
});

test("content: a second injection keeps a live copy and replaces a dead one", async () => {
  const p = boot(F.meet({}), "https://meet.google.com/abc-defg-hij");
  const first = p.w.__cutpadBridge;
  p.w.eval(fs.readFileSync(path.join(EXT, "content.js"), "utf8"));
  assert.equal(p.w.__cutpadBridge, first, "live copy kept");
  p.w.chrome.runtime.id = undefined; // extension reloaded: old context gone
  p.w.eval(fs.readFileSync(path.join(EXT, "content.js"), "utf8"));
  assert.notEqual(p.w.__cutpadBridge, first, "dead copy replaced");
  assert.equal(first.alive(), false);
  p.w.__cutpadBridge = true; // marker of a pre-1.2 copy
  p.w.chrome.runtime.id = "test";
  p.w.eval(fs.readFileSync(path.join(EXT, "content.js"), "utf8"));
  assert.equal(typeof p.w.__cutpadBridge, "object", "old-version marker replaced");
  p.stop();
});
