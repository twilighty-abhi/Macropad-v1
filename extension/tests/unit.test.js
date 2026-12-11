"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const path = require("path");
const { JSDOM } = require("jsdom");
const EXT = path.join(__dirname, "..");
const D = require(path.join(EXT, "content/detect.js"));
const A = require(path.join(EXT, "content/actions.js"));
const F = require("./fixtures.js");

const MEET_URL = "https://meet.google.com/abc-defg-hij?authuser=0";
const ZOOM_URL = "https://app.zoom.us/wc/81234567890/join?fromPWA=1";
const page = (html, url) => new JSDOM(html, { url, runScripts: "dangerously" }).window.document;
const st = (doc) => { const s = D.detect(doc); return [s.site, s.inCall, s.mic, s.cam, s.hand, s.title].join(" "); };
const fastWait = () => new Promise((r) => setImmediate(r));

test("siteFor", () => {
  assert.equal(D.siteFor(MEET_URL), "meet");
  assert.equal(D.siteFor(ZOOM_URL), "zoom");
  assert.equal(D.siteFor("https://us02web.zoom.us/wc/123/join"), "zoom");
  assert.equal(D.siteFor("https://notzoom.us.evil.com/"), null);
  assert.equal(D.siteFor("https://example.com/"), null);
});

test("Meet detection: lobby and in-call states", () => {
  assert.equal(st(page(F.meet({ inCall: false }), MEET_URL)), "meet false unknown unknown unknown ");
  assert.equal(st(page(F.meet({}), MEET_URL)), "meet true on on down abc-defg-hij");
  assert.equal(st(page(F.meet({ mic: false }), MEET_URL)), "meet true off on down abc-defg-hij");
  assert.equal(st(page(F.meet({ cam: false }), MEET_URL)), "meet true on off down abc-defg-hij");
  assert.equal(st(page(F.meet({ mic: false, cam: false, hand: true }), MEET_URL)), "meet true off off up abc-defg-hij");
  assert.equal(st(page(F.meet({ title: "Weekly sync - Google Meet" }), MEET_URL)), "meet true on on down Weekly sync");
  assert.equal(st(page(F.meet({ title: "Meet" }), MEET_URL)), "meet true on on down abc-defg-hij");
});

test("Meet detection: data-is-muted wins over a stale label", () => {
  const doc = page(F.meet({}), MEET_URL);
  doc.querySelector("#mic").setAttribute("data-is-muted", "true"); // label still says "Turn off"
  assert.equal(D.detect(doc).mic, "off");
});

test("Meet detection: label-only (no data-is-muted), tooltip-only, text-only variants", () => {
  const doc = page(F.meet({}), MEET_URL);
  const mic = doc.querySelector("#mic");
  mic.removeAttribute("data-is-muted");
  mic.removeAttribute("aria-label");
  mic.setAttribute("data-tooltip", "Turn on microphone (ctrl + d)");
  assert.equal(D.detect(doc).mic, "off");
  const leave = doc.querySelector("#leave");
  leave.removeAttribute("aria-label"); leave.removeAttribute("data-tooltip");
  leave.textContent = "Leave call";
  assert.equal(D.detect(doc).inCall, true);
  leave.setAttribute("aria-hidden", "true"); // hidden copies don't count
  assert.equal(D.detect(doc).inCall, false);
});

test("Zoom detection: pre-join, in-call variants, title", () => {
  assert.equal(st(page(F.zoom({ inCall: false }), ZOOM_URL)), "zoom false unknown unknown unknown ");
  assert.equal(st(page(F.zoom({}), ZOOM_URL)), "zoom true on off unknown Zoom 81234567890"); // hand is in the closed Reactions popover
  assert.equal(st(page(F.zoom({ mic: false, cam: true }), ZOOM_URL)), "zoom true off on unknown Zoom 81234567890");
  assert.equal(st(page(F.zoom({ hand: true, title: "Design review - Zoom" }), ZOOM_URL)), "zoom true on off up Design review");
  const doc = page(F.zoom({}), ZOOM_URL);
  doc.querySelector("#zreactions").hidden = false; // popover open: Raise Hand visible
  assert.equal(D.detect(doc).hand, "down");
});

test("Zoom detection: label variants without 'my'", () => {
  const html = `<title>Zoom</title><button aria-label="Unmute">Unmute</button><button>Stop Video</button><button aria-label="End">End</button>`;
  assert.equal(st(page(html, "https://us02web.zoom.us/wc/987654321/start")), "zoom true off on unknown Zoom 987654321");
});

test("actions: Meet mic/cam/hand toggles and idempotent mute/unmute", async () => {
  const doc = page(F.meet({}), MEET_URL);
  const w = doc.defaultView;
  assert.deepEqual(await A.runAction(doc, "mic_toggle"), { ok: true, error: null });
  assert.equal(D.detect(doc).mic, "off");
  assert.deepEqual(await A.runAction(doc, "mic_mute"), { ok: true, error: null }); // already muted: no click
  assert.equal(w.siteClicks.length, 1);
  assert.equal(D.detect(doc).mic, "off");
  await A.runAction(doc, "mic_unmute");
  assert.equal(D.detect(doc).mic, "on");
  await A.runAction(doc, "mic_unmute");
  assert.equal(w.siteClicks.length, 2);
  await A.runAction(doc, "cam_toggle");
  assert.equal(D.detect(doc).cam, "off");
  await A.runAction(doc, "hand_toggle");
  assert.equal(D.detect(doc).hand, "up");
  await A.runAction(doc, "hand_toggle");
  assert.equal(D.detect(doc).hand, "down");
  // The site's own shortcut changes state; we just read it.
  w.siteMicToggle();
  assert.equal(D.detect(doc).mic, "off");
  assert.deepEqual(await A.runAction(doc, "leave", { awaitConfirm: true, wait: fastWait }), { ok: true, error: null });
  assert.equal(D.detect(doc).inCall, false);
  assert.deepEqual(await A.runAction(doc, "mic_toggle"), { ok: false, error: "not in a call" });
});

test("actions: errors", async () => {
  assert.deepEqual(await A.runAction(page(F.meet({ inCall: false }), MEET_URL), "mic_toggle"), { ok: false, error: "not in a call" });
  assert.deepEqual(await A.runAction(page(F.meet({}), MEET_URL), "explode"), { ok: false, error: "unknown action: explode" });
  assert.deepEqual(await A.runAction(page("<p>hi</p>", "https://example.com/"), "leave"), { ok: false, error: "not a meeting page" });
});

test("actions: Zoom mic/cam, hand via Reactions popover, leave with confirm dialog", async () => {
  const doc = page(F.zoom({}), ZOOM_URL);
  const w = doc.defaultView;
  await A.runAction(doc, "mic_toggle");
  assert.equal(D.detect(doc).mic, "off");
  await A.runAction(doc, "mic_mute");
  assert.equal(D.detect(doc).mic, "off");
  await A.runAction(doc, "mic_unmute");
  assert.equal(D.detect(doc).mic, "on");
  await A.runAction(doc, "cam_toggle");
  assert.equal(D.detect(doc).cam, "on");
  // hide the popover so the action must open Reactions first
  doc.querySelector("#zreactions").hidden = true;
  doc.querySelector("#zhand").closest("#zreactions").hidden = true;
  assert.deepEqual(await A.runAction(doc, "hand_toggle", { wait: fastWait }), { ok: true, error: null });
  assert.equal(doc.querySelector("#zhand").textContent, "Lower Hand");
  const clicksBeforeLeave = w.siteClicks.length;
  assert.deepEqual(await A.runAction(doc, "leave", { awaitConfirm: true, wait: fastWait }), { ok: true, error: null });
  assert.equal(JSON.stringify(w.siteClicks.slice(clicksBeforeLeave)), JSON.stringify(["zleave", "zleaveconfirm"]));
  assert.equal(D.detect(doc).inCall, false);
});

// --- performance rewrite: same answers as the original detect.js -------------------
test("callPage: only call pages get observers", () => {
  assert.equal(D.callPage(MEET_URL), true);
  assert.equal(D.callPage("https://meet.google.com/new"), true);
  assert.equal(D.callPage("https://meet.google.com/"), false);
  assert.equal(D.callPage("https://meet.google.com/landing?authuser=1"), false);
  assert.equal(D.callPage("https://meet.google.com/home"), false);
  assert.equal(D.callPage(ZOOM_URL), true);
  assert.equal(D.callPage("https://us02web.zoom.us/wc/join/987654321"), true);
  assert.equal(D.callPage("https://zoom.us/pricing"), false);
  assert.equal(D.callPage("https://us02web.zoom.us/j/987654321"), false);
  assert.equal(D.callPage("https://example.com/wc/1"), false);
});
