// Control page of Dropsight. The app does all the work: this page shows its state (polled ~15 times a second)
// and sends commands. No logic of its own, so a phone on the Wi-Fi shows exactly what the Mac shows.
// This file: tabs, the live tab and what every tab shares. setup.js: room, devices, library, analysis, settings.
"use strict";

const $ = (id) => document.getElementById(id);
const momentColor = {
  "Silence": "#8b8b94", "Intro": "#7aa2ff", "Couplet": "#4cd0c0", "Refrain": "#c879ff",
  "Montée": "#ff9f0a", "DROP": "#ff5a5a", "Break": "#7aa2ff",
};
let layout = null, layoutID = null, state = null, editing = null, tab = "live";
const onState = [];          // other tabs' renderers, called with every new state
// A phone needs the key of the link shown in Réglages (kept for the next visits); the Mac's own window doesn't.
const KEY = new URLSearchParams(location.search).get("k") || localStorage.getItem("k") || "";
if (KEY) localStorage.setItem("k", KEY);
const api = (path, opts) => fetch(KEY ? `${path}?k=${encodeURIComponent(KEY)}` : path, opts);

async function cmd(body) {
  try {
    const r = await api("/api/cmd", { method: "POST", headers: { "X-Show": "1" }, body: JSON.stringify(body) });
    if (r.ok) render(await r.json());
    if (tab !== "live") refreshConfig();          // the other tabs show the settings: read them back at once
  } catch { /* the next poll shows the truth */ }
}
const set = (name, value) => cmd({ a: "set", name, value });
const act = (name) => cmd({ a: "action", name });
const hold = (name, on) => cmd({ a: "hold", name, on });

async function poll() {
  try {
    const s = await (await api("/api/state")).json();
    if (!layout || s.layoutID !== layoutID) { layout = await (await api("/api/layout")).json(); layoutID = s.layoutID; }
    render(s);
  } catch { setText("status", t("App injoignable")); }
  setTimeout(poll, document.hidden ? 1000 : 66);   // hidden tab or phone in the pocket: 1 poll a second
}

// Tabs: #live, #room… (the app's menus open them too)
function showTab() {
  tab = (location.hash || "#live").slice(1);
  if (!$(tab)?.classList.contains("page")) tab = "live";
  for (const p of document.querySelectorAll(".page")) p.hidden = p.id !== tab;
  for (const a of document.querySelectorAll("#tabs a")) a.classList.toggle("on", a.getAttribute("href") === "#" + tab);
  tabShown(tab);
}
addEventListener("hashchange", showTab);

// Lists are rebuilt only when what they show changed: rebuilding at every poll would eat clicks.
/// Rewrites a text only when it changes: a text node replaced 15 times a second swallows clicks on buttons.
function setText(id, v) { const el = $(id); if (el.textContent !== String(v)) el.textContent = v; }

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
  setText("bpm", s.bpm > 0 ? s.bpm : "—");
  setText("tempoSrc", s.tempo === "Auto" ? "" : s.tempo);
  $("tempoSrc").className = s.tempo === "Link" ? "link" : "";
  [...$("beats").children].forEach((d, i) => d.classList.toggle("on", s.running && i === s.beat));
  setText("run", t(s.running ? "Arrêter" : "Lancer"));
  $("run").classList.toggle("stop", s.running);
  for (const f of onState) f(s);
  if (tab === "live") renderLive(s);
}

function renderLive(s) {
  setText("moment", s.running ? t(s.moment) : t("Show arrêté"));
  setText("detail", s.running ? s.detail : (s.status || t("Lance le show pour voir le plafond s'allumer.")));
  const c = s.cues || {};
  setText("dropEta", c.drop || "");
  setText("cueTrack", c.track || "");
  setText("cueTransition", c.transition || "");
  setText("cueFake", c.fake || "");
  for (const k of ["brightness", "darkness", "strobe"]) if (editing !== k) $(k).value = s[k];
  $("quantize").checked = s.quantize;
  document.querySelector("[data-hold=strobe]").classList.toggle("on", s.strobeHold);
  document.querySelector("[data-hold=blackout]").classList.toggle("on", s.blackout);
  setText("manualTag", s.manual ? t("manuel") : "");
  $("auto").disabled = !s.manual;

  if (layout) {
    list($("moments"), "m", [null, ...layout.moments].map((m) => [m, s.manualMoment === m, s.music === m, LANG]), ([m, on, live]) => {
      const b = button(m ? t(m) : t("Auto"), () => set("moment", on && m ? null : m));
      b.classList.toggle("on", on); b.classList.toggle("live", live);
      return b;
    });
    // Harmony: outlined = what the show plays on its own (kept visible while one is forced by hand)
    list($("harmonies"), "h", [null, ...layout.harmonies].map((h) => [h, s.manualHarmony === h, s.playingHarmony === h && h !== null, LANG]), ([h, on, live]) => {
      const b = button(h ? t(h) : t("Auto"), () => set("harmony", on && h ? null : h));
      b.classList.toggle("on", on); b.classList.toggle("live", live);
      return b;
    });
    if (changed($("looks"), [s.manualLook, s.playingLook, s.lookName, s.keepLook, LANG])) renderLooks(s);
  }
  if (changed($("scenes"), [s.scenes, s.manualScene, s.playingScene, LANG])) renderScenes(s);
  [...$("speed").children].forEach((b) => b.classList.toggle("on", Number(b.dataset.speed) === s.speed));
  list($("memories"), "mem", s.memories.map((m) => [m, LANG]), ([m], i) => {
    const b = button(m ? t(m.name) : String(i + 1), () => cmd({ a: "memory", i }), m ? t(m.moment) : t("vide"));
    b.title = t(m ? "Rappeler" : "Enregistrer ce qui est choisi");
    b.addEventListener("contextmenu", (e) => { e.preventDefault(); if (m) cmd({ a: "memory", i, clear: true }); });
    return b;
  });
  if (changed($("source"), [s.sources, s.source, LANG])) renderSources(s);
  $("pickFile").hidden = $("demo").hidden = s.source !== "file";
  setText("pickFile", s.track ? `${s.track} · ${t("changer…")}` : t("Choisir un fichier…"));
  setText("status", s.loading != null ? tf("Analyse %@ %", Math.round(s.loading * 100)) : "");
  draw($("ceiling"), s.colors);
}

function renderScenes(s) {
  const el = $("scenes");
  el.replaceChildren(button(s.playingScene != null && s.manualScene == null ? `${t("Auto")} · ${t(s.scenes[s.playingScene])}` : t("Auto"), () => set("scene", null)),
    ...s.scenes.map((n, i) => {
      const b = button(t(n), () => set("scene", s.manualScene === i ? null : i), i < 10 ? String((i + 1) % 10) : "");
      b.classList.toggle("on", s.manualScene === i);
      b.classList.toggle("live", s.manualScene == null && s.playingScene === i);
      return b;
    }));
  el.firstChild.classList.toggle("on", s.manualScene == null);
}

function renderLooks(s) {
  const auto = button(s.lookName ? `${t("Auto")} · ${t(s.lookName)}` : t("Auto"), () => set("look", null));
  auto.className = "auto" + (s.manualLook == null ? " on" : "");
  const other = button(t("Autres"), () => act("palette")); other.className = "auto"; other.title = "C";
  const keep = button(t("Garder"), () => act("keepLook")); keep.className = "auto" + (s.keepLook ? " on" : "");
  keep.title = t("Garder ces couleurs au morceau suivant");
  const rainbow = button("", () => set("look", s.manualLook === -1 ? null : -1));
  rainbow.className = "rainbow" + (s.manualLook === -1 ? " on" : ""); rainbow.title = t("Arc-en-ciel");
  const white = button("", () => set("look", s.manualLook === -2 ? null : -2));
  white.className = "white" + (s.manualLook === -2 ? " on" : ""); white.title = t("Blanc");
  $("looks").replaceChildren(auto, other, keep, rainbow, white, ...layout.looks.map((trio, i) => {
    const b = document.createElement("button");
    for (const c of trio) { const sp = document.createElement("span"); sp.style.background = "#" + c; b.append(sp); }
    b.title = `${t("Trio")} ${i + 1}`;
    b.classList.toggle("on", s.manualLook === i);
    b.classList.toggle("live", s.manualLook == null && s.playingLook === i);
    b.addEventListener("click", () => set("look", s.manualLook === i ? null : i));
    return b;
  }));
}

function renderSources(s) {
  $("source").replaceChildren(...s.sources.map((o) => new Option(t(o.name), o.id, false, o.id === s.source)));
}

/// Sizes a canvas to its box at the screen's resolution; returns its 2D context, cleared.
function canvas2d(cv) {
  const r = cv.getBoundingClientRect(), dpr = window.devicePixelRatio || 1;
  if (cv.width !== Math.round(r.width * dpr) || cv.height !== Math.round(r.height * dpr)) {
    cv.width = Math.round(r.width * dpr); cv.height = Math.round(r.height * dpr);
  }
  const g = cv.getContext("2d");
  g.clearRect(0, 0, cv.width, cv.height);
  return g;
}

// The room seen from above: every LED at its place, lit with its colour.
function draw(cv, hex) {
  const g = canvas2d(cv), dpr = window.devicePixelRatio || 1;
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
$("resetAll").addEventListener("click", () => act("reset"));
// In the Mac app's window the top bar is the title bar: the app moves the window from its empty spots, so it needs
// to know where the links and buttons are.
const macWindow = window.webkit?.messageHandlers?.window;
if (macWindow) {
  const report = () => macWindow.postMessage([$("top").offsetHeight, ...[...$("top").querySelectorAll("a, button, input, select, label")]
    .flatMap(e => { const r = e.getBoundingClientRect(); return [r.x, r.y, r.width, r.height]; })]);
  const watch = new ResizeObserver(report);
  [$("top"), ...$("top").querySelectorAll("a, button")].forEach(e => watch.observe(e));
}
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

// Keyboard (live tab only: the other tabs have text fields)
const held = new Set();
addEventListener("keydown", (e) => {
  if (tab !== "live" || e.metaKey || e.ctrlKey || e.altKey || ["SELECT", "INPUT", "TEXTAREA"].includes(e.target.tagName)) return;
  const k = e.key.toLowerCase();
  if (e.repeat) { if ("bs".includes(k)) e.preventDefault(); return; }
  const s = state;
  if (k === " ") act("tap");
  else if (k === "enter") act("drop");
  else if (k === "m") act("mega");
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
