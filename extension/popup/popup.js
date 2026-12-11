"use strict";
const $ = (id) => document.getElementById(id);

function tag(text, bad) {
  const s = document.createElement("span");
  s.className = "tag" + (bad ? " bad" : "");
  s.textContent = text;
  return s;
}

async function refresh() {
  let r;
  try {
    r = await chrome.runtime.sendMessage({ kind: "popup" });
  } catch (e) {
    $("conn").textContent = "Background worker not responding";
    return;
  }
  $("dot").className = "dot " + (r.connected ? "on" : "off");
  $("conn").textContent = r.connected ? "Connected to CutPad app" : "Not connected to CutPad app";
  $("detail").textContent = r.connected
    ? r.browser + " · " + r.url
    : (r.lastError || "Waiting for the app") + " · retrying";
  const ul = $("calls");
  ul.textContent = "";
  if (!r.calls.length) {
    const li = document.createElement("li");
    li.className = "muted";
    li.textContent = "None detected (open a Meet or Zoom web call)";
    ul.appendChild(li);
    return;
  }
  for (const c of r.calls) {
    const li = document.createElement("li");
    const t = document.createElement("div");
    t.className = "title";
    t.textContent = (c.site === "meet" ? "Meet: " : "Zoom: ") + (c.title || c.tab);
    li.appendChild(t);
    li.appendChild(tag("mic " + c.mic, c.mic === "off"));
    li.appendChild(tag("cam " + c.cam, c.cam === "off"));
    li.appendChild(tag("hand " + c.hand, false));
    li.appendChild(tag(c.tab, false));
    ul.appendChild(li);
  }
}

$("reconnect").addEventListener("click", async () => {
  await chrome.runtime.sendMessage({ kind: "reconnect" });
  setTimeout(refresh, 400);
});
refresh();
setInterval(refresh, 1000);
