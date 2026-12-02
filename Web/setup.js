// The page's other tabs: room (placing the LEDs), devices, library, analysis, settings. They read /api/config about
// once a second while open; the live state (colours) comes from app.js's poll.
"use strict";

let config = null, selRoom = null, selDevice = null, drag = null, view = { yaw: -0.7, pitch: 0.55 }, historyData = [];
const editingField = () => ["INPUT", "SELECT", "TEXTAREA"].includes(document.activeElement?.tagName) ? document.activeElement : null;

async function refreshConfig() {
  try { config = await (await fetch("/api/config")).json(); renderConfig(); } catch { /* app gone: the live poll says so */ }
}
setInterval(() => { if (tab !== "live" && !document.hidden) refreshConfig(); }, 1000);
setInterval(async () => {
  if (tab !== "analysis" || document.hidden) return;
  try { historyData = await (await fetch("/api/history")).json(); drawChart(); } catch {}
}, 1000);

function tabShown(name) {
  if (name !== "live") refreshConfig();
  if (name !== "devices" && selDevice) cmd({ a: "identify", id: null });
  else if (name === "devices" && selDevice) cmd({ a: "identify", id: selDevice });
  requestAnimationFrame(() => { if (name === "room") drawRoom(); if (name === "analysis") drawChart(); });
}

function renderConfig() {
  if (!config) return;
  if (tab === "room") renderRoom();
  if (tab === "devices") renderDevices();
  if (tab === "settings" || tab === "analysis") renderSettings();
  if (tab === "library" && typeof renderLibrary === "function") renderLibrary();
}

const zoneById = (id) => config?.zones.find((z) => z.id === id);
const patchZone = (id, patch) => cmd({ a: "zone", id, patch });
const fmt = (v, d = 1) => Number(v).toFixed(d);

// ---------- Room ----------

const room = () => config?.room?.length === 3 ? config.room : [5, 4, 2.5];

function renderRoom() {
  const [w, d, h] = room();
  for (const [id, v] of [["roomW", w], ["roomD", d], ["roomH", h]]) if (editingField() !== $(id)) $(id).value = v;
  const z = zoneById(selRoom);
  $("placeEdit").hidden = !z;
  if (z && !drag) {
    $("placeName").textContent = z.name;
    if (editingField() !== $("zStart")) $("zStart").value = z.start[2];
    if (editingField() !== $("zEnd")) $("zEnd").value = z.end[2];
    $("zStartV").textContent = `${fmt(z.start[2] * h)} m`;
    $("zEndV").textContent = `${fmt(z.end[2] * h)} m`;
  }
  drawRoom();
}
onState.push(() => { if (tab === "room") drawRoom(); });

/// Plan view: the room to scale, from above.
function planFrame() {
  const cv = $("plan"), dpr = window.devicePixelRatio || 1, [w, d] = room();
  const pad = 28 * dpr, W = cv.width - 2 * pad, H = cv.height - 2 * pad;
  const k = Math.min(W / w, H / d), rw = w * k, rd = d * k;
  return { ox: (cv.width - rw) / 2, oy: (cv.height - rd) / 2, rw, rd, dpr };
}
const toPlan = (f, p) => [f.ox + p[0] * f.rw, f.oy + p[1] * f.rd];

function drawRoom() {
  if (!config || tab !== "room") return;
  const g = canvas2d($("plan")), f = planFrame();
  g.strokeStyle = "#3a3a42"; g.lineWidth = 2 * f.dpr; g.strokeRect(f.ox, f.oy, f.rw, f.rd);
  g.fillStyle = "#5a5a64"; g.font = `${11 * f.dpr}px -apple-system, sans-serif`;
  g.fillText(t("Avant"), f.ox + f.rw / 2 - 14 * f.dpr, f.oy - 9 * f.dpr);
  // strips as lines, the selected one with its handles
  for (const z of config.zones) {
    const a = toPlan(f, z.start), b = toPlan(f, z.end), sel = z.id === selRoom;
    g.strokeStyle = sel ? "#ececf0" : z.enabled ? "#4a4a55" : "#2a2a30";
    g.lineWidth = (sel ? 3 : 2) * f.dpr;
    if (Math.hypot(a[0] - b[0], a[1] - b[1]) < 3) { g.beginPath(); g.arc(a[0], a[1], 7 * f.dpr, 0, 7); g.stroke(); }
    else { g.beginPath(); g.moveTo(...a); g.lineTo(...b); g.stroke(); }
    if (sel) {
      g.fillStyle = "#ececf0";
      g.beginPath(); g.arc(a[0], a[1], 6 * f.dpr, 0, 7); g.fill();
      g.fillRect(b[0] - 5 * f.dpr, b[1] - 5 * f.dpr, 10 * f.dpr, 10 * f.dpr);
    }
  }
  // the LEDs, lit like the real ones (not while a strip is being dragged: they move once it is dropped)
  if (layout && !drag) {
    const pts = layout.points, hex = state?.colors || "000000".repeat(pts.length), r = 2.5 * f.dpr;
    for (let i = 0; i < pts.length && i * 6 < hex.length; i++) {
      const c = hex.substr(i * 6, 6);
      g.fillStyle = c === "000000" ? "#6a6a78" : "#" + c;    // off LEDs dim: still where they are
      const [x, y] = toPlan(f, pts[i]);
      g.beginPath(); g.arc(x, y, r, 0, 7); g.fill();
    }
  }
  draw3D();
}

/// 3D view: the room box and every LED, turned with the mouse.
function draw3D() {
  const cv = $("view3d"), g = canvas2d(cv), dpr = window.devicePixelRatio || 1;
  const [w, d, h] = room(), m = Math.max(w, d, h);
  const cy = Math.cos(view.yaw), sy = Math.sin(view.yaw), cp = Math.cos(view.pitch), sp = Math.sin(view.pitch);
  const k = Math.min(cv.width, cv.height) * 0.62 / (m * 1.1);
  const proj = (p) => {
    const X = (p[0] - 0.5) * w, Y = (p[1] - 0.5) * d, Z = (p[2] - 0.5) * h;
    const x1 = X * cy - Y * sy, y1 = X * sy + Y * cy;
    return [cv.width / 2 + x1 * k, cv.height / 2 - (Z * cp - y1 * sp) * k];
  };
  g.strokeStyle = "#2e2e36"; g.lineWidth = 1.5 * dpr;
  const c = [0, 1];
  for (const a of c) for (const b of c) {
    for (const [p, q] of [[[0, a, b], [1, a, b]], [[a, 0, b], [a, 1, b]], [[a, b, 0], [a, b, 1]]]) {
      g.beginPath(); g.moveTo(...proj(p)); g.lineTo(...proj(q)); g.stroke();
    }
  }
  if (!layout) return;
  const pts = layout.points, hex = state?.colors || "000000".repeat(pts.length);
  for (let i = 0; i < pts.length && i * 6 < hex.length; i++) {
    const col = hex.substr(i * 6, 6);
    g.fillStyle = col === "000000" ? "#6a6a78" : "#" + col;
    const [x, y] = proj(pts[i]);
    g.fillRect(x - 1.5 * dpr, y - 1.5 * dpr, 3 * dpr, 3 * dpr);
  }
}

function segDist(p, a, b) {
  const dx = b[0] - a[0], dy = b[1] - a[1], L = dx * dx + dy * dy;
  const u = L ? Math.max(0, Math.min(1, ((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / L)) : 0;
  return Math.hypot(p[0] - a[0] - u * dx, p[1] - a[1] - u * dy);
}
const snap = (v) => v < 0.03 ? 0.02 : v > 0.97 ? 0.98 : Math.round(v * 100) / 100;   // walls attract

$("plan").addEventListener("pointerdown", (e) => {
  if (!config) return;
  const f = planFrame(), r = $("plan").getBoundingClientRect();
  const p = [(e.clientX - r.left) * f.dpr, (e.clientY - r.top) * f.dpr], near = 10 * f.dpr;
  const sel = zoneById(selRoom);
  let mode = null, z = null;
  if (sel) {
    if (Math.hypot(...[0, 1].map((i) => p[i] - toPlan(f, sel.start)[i])) < near) { mode = "start"; z = sel; }
    else if (Math.hypot(...[0, 1].map((i) => p[i] - toPlan(f, sel.end)[i])) < near) { mode = "end"; z = sel; }
  }
  if (!z) {
    z = config.zones.find((q) => segDist(p, toPlan(f, q.start), toPlan(f, q.end)) < near);
    mode = z ? "move" : null;
  }
  selRoom = z?.id ?? null;
  if (z) { drag = { mode, z, from: p, start: [...z.start], end: [...z.end] }; $("plan").setPointerCapture(e.pointerId); }
  renderRoom();
});
$("plan").addEventListener("pointermove", (e) => {
  if (!drag) return;
  const f = planFrame(), r = $("plan").getBoundingClientRect();
  const p = [(e.clientX - r.left) * f.dpr, (e.clientY - r.top) * f.dpr];
  const dx = (p[0] - drag.from[0]) / f.rw, dy = (p[1] - drag.from[1]) / f.rd;
  const move = (q) => [snap(Math.min(1, Math.max(0, q[0] + dx))), snap(Math.min(1, Math.max(0, q[1] + dy))), q[2]];
  if (drag.mode !== "end") drag.z.start = move(drag.start);
  if (drag.mode !== "start") drag.z.end = move(drag.end);
  drawRoom();
});
$("plan").addEventListener("pointerup", () => {
  if (!drag) return;
  const { z } = drag;
  drag = null;
  patchZone(z.id, { start: z.start, end: z.end });
});

{ // 3D view: drag to turn
  let from = null;
  $("view3d").addEventListener("pointerdown", (e) => { from = [e.clientX, e.clientY, view.yaw, view.pitch]; $("view3d").setPointerCapture(e.pointerId); });
  $("view3d").addEventListener("pointermove", (e) => {
    if (!from) return;
    view.yaw = from[2] + (e.clientX - from[0]) / 150;
    view.pitch = Math.max(0.05, Math.min(1.5, from[3] + (e.clientY - from[1]) / 150));
    draw3D();
  });
  $("view3d").addEventListener("pointerup", () => { from = null; });
}

$("applyPreset").addEventListener("click", () => cmd({ a: "preset", name: $("preset").value }));
for (const id of ["roomW", "roomD", "roomH"]) {
  $(id).addEventListener("change", () => cmd({ a: "room", size: ["roomW", "roomD", "roomH"].map((k) => Number($(k).value)) }));
}
$("zStart").addEventListener("change", () => { const z = zoneById(selRoom); if (z) patchZone(z.id, { start: [z.start[0], z.start[1], Number($("zStart").value)] }); });
$("zEnd").addEventListener("change", () => { const z = zoneById(selRoom); if (z) patchZone(z.id, { end: [z.end[0], z.end[1], Number($("zEnd").value)] }); });
$("flip").addEventListener("click", () => { const z = zoneById(selRoom); if (z) patchZone(z.id, { start: z.end, end: z.start }); });
$("vertical").addEventListener("click", () => {
  const z = zoneById(selRoom); if (z) patchZone(z.id, { start: [z.start[0], z.start[1], 0.03], end: [z.start[0], z.start[1], 0.97] });
});
$("horizontal").addEventListener("click", () => {
  const z = zoneById(selRoom);
  if (!z) return;
  const same = Math.abs(z.start[0] - z.end[0]) + Math.abs(z.start[1] - z.end[1]) < 0.01;
  patchZone(z.id, { end: [same ? Math.min(0.98, z.start[0] + 0.4) : z.end[0], z.end[1], z.start[2]] });
});

// ---------- Devices ----------

function row(title, detail, actions = [], onClick) {
  const r = document.createElement("div");
  r.className = "item";
  const txt = document.createElement("div");
  const b = document.createElement("b"); b.textContent = title;
  const s = document.createElement("small"); s.textContent = detail;
  txt.append(b, s);
  r.append(txt, ...actions);
  if (onClick) { r.classList.add("click"); r.addEventListener("click", onClick); }
  return r;
}

function selectDevice(id) {
  selDevice = id;
  cmd({ a: "identify", id });
  renderDevices();
}

function renderDevices() {
  const found = config.found.length ? config.found.map((f) => [f.name, `${f.host} · ${f.leds} LEDs${f.rgbw ? " · RGBW" : ""}`, f.added, f.host])
    : [[t(config.searching ? "Recherche des WLED…" : "Aucun WLED trouvé"), "", true, ""]];
  if (changed($("found"), [found, LANG])) $("found").replaceChildren(...found.map(([name, detail, added, host]) =>
    row(name, detail, added ? [] : [button(t("Ajouter"), () => cmd({ a: "addFound", host }))])));
  if (changed($("zones"), [config.zones.map((z) => [z.id, z.name, z.enabled, z.kind, z.offset, z.leds, z.role, z.status]), selDevice, LANG])) {
    $("zones").replaceChildren(...config.zones.map((z) => {
      const where = z.kind === config.kinds[0] ? `LEDs ${z.offset}–${z.offset + z.leds - 1}` : t(z.kind);
      const r = row(z.name, [where, t(z.role), z.status].filter(Boolean).join(" · "), [], () => selectDevice(z.id));
      r.classList.toggle("on", z.id === selDevice); r.classList.toggle("off", !z.enabled);
      return r;
    }));
  }
  if (changed($("newKind"), [config.kinds, LANG])) $("newKind").replaceChildren(...config.kinds.map((k) => new Option(t(k), k)));
  if (changed($("setups"), [config.setups, LANG])) $("setups").replaceChildren(...config.setups.map((n) =>
    row(n, "", [button(t("Charger"), () => cmd({ a: "setup", op: "load", name: n })), button("✕", () => cmd({ a: "setup", op: "delete", name: n }))])));

  const z = zoneById(selDevice);
  $("zoneEdit").hidden = !z; $("zoneHint").hidden = !!z;
  if (!z) return;
  const wled = z.kind === config.kinds[0];
  $("zWled").hidden = !wled; $("zDmx").hidden = wled;
  const put = (id, v, prop = "value") => { if (editingField() !== $(id)) $(id)[prop] = v; };
  put("zName", z.name); put("zEnabled", z.enabled, "checked"); put("zHost", z.host); put("zRgbw", z.rgbw, "checked");
  put("zMatrix", z.matrix); put("zStrips", z.chain.length); put("zLeds", z.leds);
  put("zFixtures", z.leds); put("zUniverse", z.universe); put("zChannel", z.channel); put("zLayout", z.layout);
  if (changed($("zRole"), [config.roles, LANG])) $("zRole").replaceChildren(...config.roles.map((r) => new Option(t(r), r)));
  if (changed($("zKind"), [config.kinds, LANG])) $("zKind").replaceChildren(...config.kinds.map((k) => new Option(t(k), k)));
  put("zRole", z.role); put("zKind", z.kind);
  list($("zChain"), "c", [z.chain, selDevice, config.zones.map((q) => [q.id, q.name, q.offset, q.leds])], (id) => {
    const s = zoneById(id);
    const r = row(s.name, `LED ${s.offset} → ${s.offset + s.leds - 1}`, [], () => selectDevice(id));
    r.classList.toggle("on", id === selDevice);
    return r;
  });
}

const zoneField = (id, key, read = (el) => el.value) => $(id).addEventListener("change", (e) => {
  if (selDevice) patchZone(selDevice, { [key]: read(e.target) });
});
zoneField("zName", "name"); zoneField("zHost", "host"); zoneField("zRole", "role"); zoneField("zKind", "kind"); zoneField("zLayout", "layout");
zoneField("zEnabled", "enabled", (el) => el.checked); zoneField("zRgbw", "rgbw", (el) => el.checked);
for (const [id, key] of [["zMatrix", "matrix"], ["zFixtures", "leds"], ["zUniverse", "universe"], ["zChannel", "channel"]]) zoneField(id, key, (el) => Number(el.value));
$("zStrips").addEventListener("change", (e) => { if (selDevice) cmd({ a: "strips", id: selDevice, n: Number(e.target.value) }); });
$("zLeds").addEventListener("change", (e) => { if (selDevice) cmd({ a: "leds", id: selDevice, n: Number(e.target.value) }); });
$("zDelete").addEventListener("click", () => {
  if (selDevice && confirm(t("Supprimer cette zone ?"))) { cmd({ a: "removeZone", id: selDevice }); selDevice = null; }
});
$("addZone").addEventListener("click", () => cmd({ a: "addZone", kind: $("newKind").value }));
$("check").addEventListener("click", () => cmd({ a: "check" }));
$("saveSetup").addEventListener("click", () => { const n = $("setupName").value.trim(); if (n) { cmd({ a: "setup", op: "save", name: n }); $("setupName").value = ""; } });

// ---------- Analysis ----------

const sectionColor = { "DROP": "#ff5a5a", "Montée": "#ff9f0a", "Refrain": "#c879ff", "Couplet": "#4cd0c0", "Intro": "#7aa2ff", "Break": "#7aa2ff", "Silence": "#555" };

function drawChart() {
  const cv = $("chart"), g = canvas2d(cv), dpr = window.devicePixelRatio || 1;
  const pts = historyData;
  if (pts.length < 2) return;
  const t0 = pts[0][0], span = Math.max(1, -t0), pad = 8 * dpr, W = cv.width - 2 * pad, band = 14 * dpr, H = cv.height - 2 * pad - band - 6 * dpr;
  const X = (s) => pad + (1 - -s / span) * W;
  for (let i = 0; i < pts.length - 1; i++) {     // moment band
    g.fillStyle = sectionColor[pts[i][3]] || "#555";
    g.fillRect(X(pts[i][0]), cv.height - pad - band, Math.max(1, X(pts[i + 1][0]) - X(pts[i][0])), band);
  }
  const line = (k, scale, color) => {
    g.strokeStyle = color; g.lineWidth = 1.5 * dpr; g.beginPath();
    pts.forEach((p, i) => { const y = pad + H - Math.min(1, p[k] / scale) * H; i ? g.lineTo(X(p[0]), y) : g.moveTo(X(p[0]), y); });
    g.stroke();
  };
  line(1, 1, "#ececf0");     // energy
  line(2, 200, "#4cd07d");   // BPM / 200
  if (changed($("legend"), [LANG])) {
    $("legend").replaceChildren(...[["#ececf0", t("Énergie")], ["#4cd07d", t("BPM (÷200)")], ...Object.entries(sectionColor).map(([k, v]) => [v, t(k)])]
      .map(([c, n]) => { const s = document.createElement("span"); s.innerHTML = `<i style="background:${c}"></i>`; s.append(n); return s; }));
  }
}

$("resetDropBias").addEventListener("click", () => cmd({ a: "resetDropBias" }));
$("openLog").addEventListener("click", () => cmd({ a: "openLog" }));
$("openSessions").addEventListener("click", () => cmd({ a: "openSessions" }));

// ---------- Library ----------

function renderLibrary() {
  const L = config.library;
  $("libFolder").textContent = L.folder ? tf("Dossier : %@", L.folder) : t("Aucun dossier choisi.");
  $("libScan").hidden = $("libForget").hidden = !L.folder;
  $("libFilter").hidden = !L.tracks.length;
  $("libProgress").textContent = L.scan ? tf("Analyse %@ / %@ : %@", L.scan.done + 1, L.scan.total, L.scan.name)
    : L.folder ? tf("%@ morceaux prêts.", L.tracks.length) : "";
  const q = $("libFilter").value.trim().toLowerCase();
  const rows = (q ? L.tracks.filter((r) => r[0].toLowerCase().includes(q)) : L.tracks).slice(0, 300);   // a long list stays fast
  if (changed($("libTracks"), [rows, LANG, "rows"])) {
    $("libTracks").replaceChildren(...rows.map(([name, bpm, drops]) => {
      const el = document.createElement("div"); el.className = "item";
      const b = document.createElement("b"); b.textContent = name;
      const s = document.createElement("small");
      s.textContent = [bpm ? `${bpm} BPM` : "", drops ? tf("%@ drop(s)", drops) : t("pas de drop")].filter(Boolean).join(" · ");
      el.append(b, s); return el;
    }));
  }
}
onState.push((s) => {
  if (tab !== "library") return;
  $("libHeard").textContent = s.heard ? tf("En cours : %@ (drops connus à l'avance)", s.heard) : s.running ? t("Aucun morceau de la bibliothèque reconnu pour l'instant.") : "";
});
$("libChoose").onclick = () => cmd({ a: "libraryChoose" });
$("libScan").onclick = () => cmd({ a: "libraryScan" });
$("libForget").onclick = () => cmd({ a: "libraryForget" });
$("libFilter").oninput = () => renderLibrary();

// ---------- Settings ----------

function renderSettings() {
  const s = config.settings;
  for (const el of document.querySelectorAll("[data-setting]")) {
    if (el === editingField()) continue;
    const v = s[el.dataset.setting];
    if (el.type === "checkbox") el.checked = !!v; else el.value = v;
  }
  for (const o of document.querySelectorAll("[data-out]")) {
    const v = s[o.dataset.out];
    o.textContent = o.dataset.out === "latencyMs" ? `${Math.round(v)} ms` : fmt(v);
  }
  if (changed($("profile"), [config.profiles, LANG])) {
    $("profile").replaceChildren(...config.profiles.map((p) => new Option(t(p), p)));
    $("profile").value = s.profile;
  }
  $("festivalWarn").hidden = s.profile !== "Festival";
  $("calibrate").disabled = s.calibrating;
  $("calibrate").textContent = t(s.calibrating ? "Calibration… (écoute les clics)" : "Calibrer automatiquement (micro)");
  $("phoneURL").textContent = s.webRemote ? tf("Sur le même Wi-Fi, ouvre %@ dans le navigateur. Tout appareil du réseau peut alors piloter le show.", config.phoneURL)
    : t("Coupé : la page n'est accessible que depuis ce Mac.");
  const b = s.dropBias;
  $("dropBiasText").textContent = tf("Sensibilité aux drops : %@ (×%@)", t(b < 1 ? "plus sensible" : b > 1 ? "plus stricte" : "standard"), fmt(b, 2));
  if (editingField() !== $("lang")) $("lang").value = s.language ?? "";
  if (changed($("palette"), [s.customPalette])) {
    const hex = s.customPalette.split(",");
    $("palette").replaceChildren(...hex.map((h, i) => {
      const c = document.createElement("input"); c.type = "color"; c.value = "#" + h.toLowerCase();
      c.addEventListener("change", () => { hex[i] = c.value.slice(1).toUpperCase(); set("customPalette", hex.join(",")); });
      return c;
    }));
  }
  if (changed($("learn"), [config.actions, config.faders, LANG])) {
    const tr = (label, key, map, learning, send) => {
      const r = document.createElement("tr");
      for (const v of [label, key, map || "—"]) { const td = document.createElement("td"); td.textContent = v; r.append(td); }
      const td = document.createElement("td");
      const b = button(t(learning ? "Appuie sur un pad…" : "Apprendre"), send); b.classList.toggle("on", learning);
      td.append(b); r.append(td);
      return r;
    };
    $("learn").replaceChildren(
      ...config.actions.map((a) => tr(t(a.label), `⌃⌥${a.key}`, a.midi, a.learning, () => cmd({ a: "learn", action: a.id }))),
      ...config.faders.map((f) => tr(`${t("Fader")} ${t(f.id)}`, "", f.cc, f.learning, () => cmd({ a: "learn", fader: f.id }))));
  }
}

for (const el of document.querySelectorAll("[data-setting]")) {
  el.addEventListener(el.type === "range" ? "input" : "change", () => {
    const v = el.type === "checkbox" ? el.checked : el.type === "range" || el.type === "number" ? Number(el.value) : el.value;
    set(el.dataset.setting, v);
  });
}
$("calibrate").addEventListener("click", () => cmd({ a: "calibrate" }));
$("onboarding").addEventListener("click", () => cmd({ a: "onboarding" }));
$("lang").addEventListener("change", async () => { set("language", $("lang").value); await setLang($("lang").value); if (state) render(state); renderConfig(); });

// ---------- Start ----------

(async () => {
  try { config = await (await fetch("/api/config")).json(); } catch {}
  await setLang(config?.settings?.language ?? "");
  showTab();
  poll();
})();
