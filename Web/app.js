// Control page of wLED Music Show. The app does all the work: this page shows its state (polled ~15 times a second)
// and sends commands. No logic of its own, so a phone on the Wi-Fi shows exactly what the Mac shows.
"use strict";

const $ = (id) => document.getElementById(id);
const momentColor = {
  "Silence": "#8b8b94", "Intro": "#7aa2ff", "Couplet": "#4cd0c0", "Refrain": "#c879ff",
  "Montée": "#ff9f0a", "DROP": "#ff5a5a", "Break": "#7aa2ff",
};
let layout = null, state = null, editing = null;

async function cmd(body) {
  try {
    const r = await fetch("/api/cmd", { method: "POST", headers: { "X-Show": "1" }, body: JSON.stringify(body) });
    if (r.ok) render(await r.json());
  } catch { /* the next poll shows the truth */ }
}
const set = (name, value) => cmd({ a: "set", name, value });
const act = (name) => cmd({ a: "action", name });
const hold = (name, on) => cmd({ a: "hold", name, on });

async function poll() {
  try {
    if (!layout) layout = await (await fetch("/api/layout")).json();
    render(await (await fetch("/api/state")).json());
  } catch { $("status").textContent = "App injoignable"; }
  setTimeout(poll, document.hidden ? 1000 : 66);   // hidden tab or phone in the pocket: 1 poll a second
}

// Lists are rebuilt only when what they show changed: rebuilding at every poll would eat clicks.
function changed(el, v) {
  const sig = JSON.stringify(v);
  if (el.dataset.sig === sig) return false;
  el.dataset.sig = sig;
  return true;
}
function list(el, key, items, make) { if (changed(el, items)) el.replaceChildren(...items.map(make)); }
function button(text, onClick, small) {
  const b = document.createElement("button");
  b.textContent = text;
  if (small) { const s = document.createElement("small"); s.textContent = small; b.append(s); }
  b.addEventListener("click", onClick);
  return b;
}

function render(s) {
  state = s;
  document.documentElement.style.setProperty("--accent", s.running ? (momentColor[s.moment] || "#8b8b94") : "#8b8b94");
  $("moment").textContent = s.running ? s.moment : "Show arrêté";
  $("detail").textContent = s.running ? s.detail : (s.status || "Lance le show pour voir le plafond s'allumer.");
  $("bpm").textContent = s.bpm > 0 ? s.bpm : "—";
  $("tempoSrc").textContent = s.tempo;
  $("tempoSrc").className = s.tempo === "Link" ? "link" : "";
  [...$("beats").children].forEach((d, i) => d.classList.toggle("on", s.running && i === s.beat));
  $("run").textContent = s.running ? "Arrêter" : "Lancer";
  $("run").classList.toggle("stop", s.running);

  for (const k of ["brightness", "darkness", "strobe"]) if (editing !== k) $(k).value = s[k];
  $("quantize").checked = s.quantize;
  document.querySelector("[data-hold=strobe]").classList.toggle("on", s.strobeHold);
  document.querySelector("[data-hold=blackout]").classList.toggle("on", s.blackout);
  $("manualTag").textContent = s.manual ? "manuel" : "";
  $("auto").disabled = !s.manual;

  if (layout) {
    list($("moments"), "m", [null, ...layout.moments].map((m) => [m, s.manualMoment === m, !s.manualMoment && s.music === m]), ([m, on, live]) => {
      const b = button(m ?? "Auto", () => set("moment", on && m ? null : m));
      b.classList.toggle("on", on); b.classList.toggle("live", live);
      return b;
    });
    if (changed($("looks"), [s.manualLook, s.playingLook, s.lookName, s.keepLook])) renderLooks(s);
  }
  if (changed($("scenes"), [s.scenes, s.manualScene, s.playingScene])) renderScenes(s);
  [...$("speed").children].forEach((b) => b.classList.toggle("on", Number(b.dataset.speed) === s.speed));
  list($("memories"), "mem", s.memories, (m, i) => {
    const b = button(m ? m.name : String(i + 1), () => cmd({ a: "memory", i }), m ? m.moment : "vide");
    b.title = m ? "Rappeler" : "Enregistrer ce qui est choisi";
    b.addEventListener("contextmenu", (e) => { e.preventDefault(); if (m) cmd({ a: "memory", i, clear: true }); });
    return b;
  });
  if (changed($("source"), [s.sources, s.source])) renderSources(s);
  $("pickFile").hidden = $("demo").hidden = s.source !== "file";
  $("pickFile").textContent = s.track ? `${s.track} · changer…` : "Choisir un fichier…";
  $("status").textContent = s.loading != null ? `Analyse ${Math.round(s.loading * 100)} %` : "";
  draw(s.colors);
}

function renderScenes(s) {
  const el = $("scenes");
  el.replaceChildren(button(s.playingScene != null && s.manualScene == null ? `Auto · ${s.scenes[s.playingScene]}` : "Auto", () => set("scene", null)),
    ...s.scenes.map((n, i) => {
      const b = button(n, () => set("scene", s.manualScene === i ? null : i), i < 10 ? String((i + 1) % 10) : "");
      b.classList.toggle("on", s.manualScene === i);
      b.classList.toggle("live", s.manualScene == null && s.playingScene === i);
      return b;
    }));
  el.firstChild.classList.toggle("on", s.manualScene == null);
}

function renderLooks(s) {
  const auto = button(s.lookName ? `Auto · ${s.lookName}` : "Auto", () => set("look", null));
  auto.className = "auto" + (s.manualLook == null ? " on" : "");
  const other = button("Autres", () => act("palette")); other.className = "auto"; other.title = "C";
  const keep = button("Garder", () => act("keepLook")); keep.className = "auto" + (s.keepLook ? " on" : "");
  keep.title = "Garder ces couleurs au morceau suivant";
  const rainbow = button("", () => set("look", s.manualLook === -1 ? null : -1));
  rainbow.className = "rainbow" + (s.manualLook === -1 ? " on" : ""); rainbow.title = "Arc-en-ciel";
  const white = button("", () => set("look", s.manualLook === -2 ? null : -2));
  white.className = "white" + (s.manualLook === -2 ? " on" : ""); white.title = "Blanc";
  $("looks").replaceChildren(auto, other, keep, rainbow, white, ...layout.looks.map((trio, i) => {
    const b = document.createElement("button");
    for (const c of trio) { const sp = document.createElement("span"); sp.style.background = "#" + c; b.append(sp); }
    b.title = `Trio ${i + 1}`;
    b.classList.toggle("on", s.manualLook === i);
    b.classList.toggle("live", s.manualLook == null && s.playingLook === i);
    b.addEventListener("click", () => set("look", s.manualLook === i ? null : i));
    return b;
  }));
}

function renderSources(s) {
  $("source").replaceChildren(...s.sources.map((o) => new Option(o.name, o.id, false, o.id === s.source)));
}

// The ceiling seen from above: every LED at its place, lit with its colour.
function draw(hex) {
  const cv = $("ceiling"), r = cv.getBoundingClientRect(), dpr = window.devicePixelRatio || 1;
  if (cv.width !== Math.round(r.width * dpr) || cv.height !== Math.round(r.height * dpr)) {
    cv.width = Math.round(r.width * dpr); cv.height = Math.round(r.height * dpr);
  }
  const g = cv.getContext("2d");
  g.clearRect(0, 0, cv.width, cv.height);
  if (!layout || !hex) return;
  const pts = layout.points, pad = 24 * dpr, w = cv.width - 2 * pad, h = cv.height - 2 * pad, rad = 3 * dpr;
  for (let i = 0; i < pts.length && i * 6 < hex.length; i++) {
    const c = hex.substr(i * 6, 6);
    if (c === "000000") continue;
    g.fillStyle = "#" + c;
    g.beginPath(); g.arc(pad + pts[i][0] * w, pad + pts[i][1] * h, rad, 0, 7); g.fill();
  }
}

// Controls
$("run").addEventListener("click", () => cmd({ a: "run" }));
$("auto").addEventListener("click", () => act("auto"));
$("quantize").addEventListener("change", (e) => set("quantize", e.target.checked));
$("source").addEventListener("change", (e) => set("source", e.target.value));
$("pickFile").addEventListener("click", () => cmd({ a: "file" }));
$("demo").addEventListener("click", () => cmd({ a: "demo" }));
for (const k of ["brightness", "darkness", "strobe"]) {
  const el = $(k);
  el.addEventListener("input", () => { editing = k; set(k, Number(el.value)); });
  el.addEventListener("change", () => { editing = null; });
}
$("speed").addEventListener("click", (e) => { const v = e.target.closest("button")?.dataset.speed; if (v) set("speed", Number(v)); });
// Press buttons act on press (timing matters). Hold buttons: on while pressed; a quick tap latches, the next releases.
for (const b of document.querySelectorAll("[data-press]")) b.addEventListener("pointerdown", () => act(b.dataset.press));
for (const b of document.querySelectorAll("[data-hold]")) {
  let downAt = 0, wasOn = false;
  b.addEventListener("pointerdown", (e) => {
    b.setPointerCapture(e.pointerId);
    downAt = performance.now(); wasOn = b.classList.contains("on");
    hold(b.dataset.hold, !wasOn);
  });
  b.addEventListener("pointerup", () => { if (!wasOn && performance.now() - downAt > 300) hold(b.dataset.hold, false); });
}

// Keyboard
const held = new Set();
addEventListener("keydown", (e) => {
  if (e.metaKey || e.ctrlKey || e.altKey || e.target.tagName === "SELECT") return;
  const k = e.key.toLowerCase();
  if (e.repeat) { if ("bs".includes(k)) e.preventDefault(); return; }
  const s = state;
  if (k === " ") act("tap");
  else if (k === "enter") act("drop");
  else if (k === "e") act("flash");
  else if (k === "f") act("freeze");
  else if (k === "c") act("palette");
  else if (k === "a") act("auto");
  else if (k === "b" || k === "s") { held.add(k); hold(k === "b" ? "blackout" : "strobe", true); }
  else if (s && /^[0-9]$/.test(k)) { const i = k === "0" ? 9 : Number(k) - 1; if (i < s.scenes.length) set("scene", s.manualScene === i ? null : i); }
  else if (s && (k === "arrowright" || k === "arrowleft")) {
    const n = s.scenes.length, cur = s.manualScene ?? s.playingScene ?? (k === "arrowright" ? -1 : 0);
    set("scene", ((cur + (k === "arrowright" ? 1 : -1)) % n + n) % n);
  } else if (s && (k === "arrowup" || k === "arrowdown")) set("speed", k === "arrowup" ? Math.min(2, s.speed * 2) : Math.max(0.5, s.speed / 2));
  else return;
  e.preventDefault();
});
addEventListener("keyup", (e) => {
  const k = e.key.toLowerCase();
  if (held.delete(k)) hold(k === "b" ? "blackout" : "strobe", false);
});

poll();
