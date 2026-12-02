// Translations. French is the source: every text is written in French in the page and the app, and each language
// file (i18n-en.json…) maps the French text to its translation. A missing entry shows the French text.
"use strict";

const LANGS = ["fr", "en", "es", "de", "it"];
let LANG = "fr", DICT = {};

const t = (s) => (s == null ? s : DICT[s] ?? s);
/// Texts with values: "Analyse %@ %" → each %@ replaced in turn.
const tf = (s, ...v) => v.reduce((r, x) => r.replace("%@", x), t(s));

/// `code`: "" = the system's language (English when it is none of the five).
async function setLang(code) {
  const sys = (navigator.language || "en").slice(0, 2);
  const l = code || sys;
  LANG = LANGS.includes(l) ? l : "en";
  DICT = LANG === "fr" ? {} : await fetch(`i18n-${LANG}.json`).then((r) => r.json()).catch(() => ({}));
  document.documentElement.lang = LANG;
  for (const el of document.querySelectorAll("[data-t]")) { el.dataset.src ??= el.textContent.trim(); el.textContent = t(el.dataset.src); }
  for (const el of document.querySelectorAll("[data-t-title]")) { el.dataset.srcTitle ??= el.title; el.title = t(el.dataset.srcTitle); }
  for (const el of document.querySelectorAll("[data-t-ph]")) { el.dataset.srcPh ??= el.placeholder; el.placeholder = t(el.dataset.srcPh); }
  for (const el of document.querySelectorAll("[data-t-aria]")) { el.dataset.srcAria ??= el.getAttribute("aria-label"); el.setAttribute("aria-label", t(el.dataset.srcAria)); }
  for (const el of document.querySelectorAll("[data-sig]")) delete el.dataset.sig;   // lists are rebuilt in the new language
}
