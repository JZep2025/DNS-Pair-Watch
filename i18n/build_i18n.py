#!/usr/bin/env python3
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos. MIT licence.
# Writes src/www/i18n.js: the translations from strings.py and the small engine that applies them.
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from strings import S, UNITS  # noqa: E402
from es import ES  # noqa: E402
from el import EL  # noqa: E402

data = {lang: {} for lang in ("de", "fr", "it", "es", "el")}
for row in S:
    en, de, fr, it = row
    for lang, t in zip(("de", "fr", "it"), (de, fr, it)):
        data[lang][en] = t
    data["es"][en] = ES[en]
    data["el"][en] = EL[en]

ENGINE = r"""
// The page is written in English. This engine shows it in German, French or Italian: every text the page puts on
// screen is matched against the list above, exactly or as a template where {0}, {1} stand for names, times and
// numbers. Anything not in the list stays in English. Dates and numbers follow the chosen language.
(function () {
  const LOCALES = { en: "en-GB", de: "de-DE", fr: "fr-FR", it: "it-IT", es: "es-ES", el: "el-GR" };
  let lang = "en", exact = new Map(), temps = [];
  const esc = s => s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  function compile() {
    exact = new Map(); temps = [];
    if (lang === "en") return;
    for (const [en, t] of Object.entries(I18N_DATA[lang])) {
      if (!/\{\d\}/.test(en)) { exact.set(en, t); continue; }
      const order = [];
      const re = "^" + en.split(/(\{\d\})/).map(p => { const m = /^\{(\d)\}$/.exec(p); if (m) { order.push(+m[1]); return "([\\s\\S]+?)"; } return esc(p); }).join("") + "$";
      temps.push({ re: new RegExp(re), order, out: t, w: en.replace(/\{\d\}/g, "").length });
    }
    temps.sort((a, b) => b.w - a.w);
  }
  // a list such as "blocklists, groups, DNS servers" made of known words
  function list(x) {
    const parts = x.split(", ");
    return parts.length > 1 && parts.every(p => exact.has(p)) ? parts.map(p => exact.get(p)).join(", ") : null;
  }
  function core(s, depth = 0) {
    if (exact.has(s)) return exact.get(s);
    for (const t of temps) {
      const m = t.re.exec(s);
      if (!m) continue;
      // a template with almost no words of its own, such as "{0} to {1}", only fits short values, never a whole sentence
      if (t.w <= 6 && m.slice(1).some(x => x.length > 28 && !list(x))) continue;
      const v = {};
      t.order.forEach((k, i) => { const x = m[i + 1]; v[k] = exact.has(x) ? exact.get(x) : list(x) || (depth < 2 ? (core(x, depth + 1) ?? x) : x); });
      return t.out.replace(/\{(\d)\}/g, (_, k) => v[k] ?? "");
    }
    return null;
  }
  function tr(s) {
    if (lang === "en" || !s || !/[A-Za-z]/.test(s)) return s;
    const t = s.trim();
    let r = core(t);
    if (r != null) return s.replace(t, r);
    const m = /^([\s,.·:(]*)([\s\S]*?)([\s,.:;·)!?…]*)$/.exec(s);
    if (!m || !m[2]) return s;
    r = core(m[2]);
    return r == null ? s : m[1] + r + m[3];
  }
  function trMsg(msg) {
    msg = String(msg);
    if (lang === "en") return msg;
    if (exact.has(msg)) return exact.get(msg);
    if (!msg.includes("\n\n")) return tr(msg);
    const whole = core(msg);
    return whole != null && whole !== msg ? whole : msg.split("\n\n").map(tr).join("\n\n");
  }
  const memo = new WeakMap(), amemo = new WeakMap(), ATTRS = ["placeholder", "title", "aria-label", "alt"];
  const SKIP = "script,style,code,pre,textarea,.notr";
  function walk(root) {
    const w = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
    let n;
    while ((n = w.nextNode())) {
      const p = n.parentElement;
      if (!p || p.closest(SKIP)) continue;
      let st = memo.get(n);
      const en = !st || n.nodeValue !== st.shown ? n.nodeValue : st.en;
      const shown = tr(en);
      if (shown !== n.nodeValue) n.nodeValue = shown;
      memo.set(n, { en, shown });
    }
    root.querySelectorAll("[placeholder],[title],[aria-label],[alt]").forEach(el => {
      if (el.closest(SKIP)) return;
      const m = amemo.get(el) || {};
      ATTRS.forEach(a => {
        const cur = el.getAttribute(a);
        if (cur == null) return;
        const en = !m[a] || cur !== m[a].shown ? cur : m[a].en;
        const shown = tr(en);
        if (shown !== cur) el.setAttribute(a, shown);
        m[a] = { en, shown };
      });
      amemo.set(el, m);
    });
  }
  let queued = false;
  function schedule() { if (queued) return; queued = true; requestAnimationFrame(() => { queued = false; walk(document.body); }); }
  const oc = window.confirm.bind(window), oa = window.alert.bind(window), op = window.prompt.bind(window);
  window.confirm = m => oc(trMsg(m));
  window.alert = m => oa(trMsg(m));
  window.prompt = (m, d) => op(trMsg(m), d);
  const UNITS = """ + json.dumps(UNITS) + r""";
  window.DPW_I18N = {
    set(l) {
      lang = I18N_DATA[l] ? l : "en";
      try { localStorage.setItem("dpw-lang", lang); } catch (e) {}
      document.documentElement.lang = lang;
      compile();
      walk(document.body);
    },
    get: () => lang,
    tr,
    unit: u => (UNITS[lang] || {})[u] || u,
    start() {
      this.set(lang);
      new MutationObserver(schedule).observe(document.body, { subtree: true, childList: true, characterData: true, attributes: true, attributeFilter: ATTRS });
    }
  };
  window.DPW_LOC = () => LOCALES[lang] || "en-GB";
  {
    let l = null;
    try { l = localStorage.getItem("dpw-lang"); } catch (e) {}
    if (!l) l = (navigator.language || "en").slice(0, 2);
    lang = I18N_DATA[l] ? l : "en";
    compile();
  }
})();
"""
out = ("// DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos. MIT licence.\n"
       "// Made by i18n/build_i18n.py from i18n/strings.py, edit those and run build.py.\n"
       "const I18N_DATA = " + json.dumps(data, ensure_ascii=False, indent=0, sort_keys=True) + ";\n" + ENGINE)
with open(os.path.join(HERE, "..", "src", "www", "i18n.js"), "w", encoding="utf-8") as f:
    f.write(out)
print(f"i18n.js: {len(data['de'])} texts in German, French, Italian and Spanish")
