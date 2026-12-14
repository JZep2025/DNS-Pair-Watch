#!/usr/bin/env python3
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos. MIT licence.
# Builds the help pages from help/<language>.md: help.html in English and help.de.html, help.fr.html,
# help.it.html and help.es.html. The source is plain text with a few marks:
#   # Title                       the page title
#   @ Part                        a part of the manual, shown in the contents
#   ## Heading {#id}              a section, with the same id in every language so links work across them
#   ### Heading                   a subsection
#   - item                        a list
#   | a | b |  and  |---|---|     a table, the first row is the header, " § " splits a cell into a list
#   ```  ...  ```                 a block of commands
#   > text                        a note in a box
#   **bold**, `code`, [text](link)
import html
import os
import re

HERE = os.path.dirname(os.path.abspath(__file__))
WWW = os.path.join(HERE, "..", "src", "www")
LANGS = [("en", "English", "help.html"), ("de", "Deutsch", "help.de.html"), ("fr", "Français", "help.fr.html"),
         ("it", "Italiano", "help.it.html"), ("es", "Español", "help.es.html"), ("el", "Ελληνικά", "help.el.html")]
UI = {
    "en": ("Help and user guide", "Contents", "Search the help", "No section matches", "Back to the dashboard", "Print", "for Pi-hole"),
    "de": ("Hilfe und Anleitung", "Inhalt", "Hilfe durchsuchen", "Kein Abschnitt passt", "Zurück zum Dashboard", "Drucken", "für Pi-hole"),
    "fr": ("Aide et guide d'utilisation", "Sommaire", "Rechercher dans l'aide", "Aucune section ne correspond", "Retour au tableau de bord", "Imprimer", "pour Pi-hole"),
    "it": ("Guida e manuale d'uso", "Indice", "Cerca nella guida", "Nessuna sezione corrisponde", "Torna al pannello", "Stampa", "per Pi-hole"),
    "es": ("Ayuda y guía de uso", "Contenido", "Buscar en la ayuda", "Ninguna sección coincide", "Volver al panel", "Imprimir", "para Pi-hole"),
    "el": ("Βοήθεια και οδηγός χρήσης", "Περιεχόμενα", "Αναζήτηση στη βοήθεια", "Καμία ενότητα δεν ταιριάζει", "Πίσω στον πίνακα", "Εκτύπωση", "για Pi-hole"),
}


def inline(t):
    t = html.escape(t, quote=False)
    t = re.sub(r"`([^`]+)`", lambda m: "<code>" + m.group(1) + "</code>", t)
    t = re.sub(r"\*\*([^*]+)\*\*", r"<b>\1</b>", t)
    t = re.sub(r"\[([^\]]+)\]\(([^)\s]+)\)", lambda m: f'<a href="{m.group(2)}"' + (' target="_blank" rel="noopener"' if m.group(2).startswith("http") else "") + f">{m.group(1)}</a>", t)
    return t


def cell(t, tag):
    parts = [p.strip() for p in t.split(" § ")]
    if len(parts) > 1:
        return f"<{tag}><ul>" + "".join(f"<li>{inline(p)}</li>" for p in parts) + f"</ul></{tag}>"
    return f"<{tag}>{inline(t.strip())}</{tag}>"


def convert(src):
    lines = src.splitlines()
    title, out, toc = "", [], []
    i, sec_open, part = 0, False, None
    while i < len(lines):
        ln = lines[i]
        if ln.startswith("# "):
            title = ln[2:].strip()
        elif ln.startswith("@ "):
            part = ln[2:].strip()
            toc.append(("part", part, None))
        elif ln.startswith("## "):
            m = re.match(r"## (.+?)\s*\{#([a-z0-9-]+)\}\s*$", ln)
            assert m, ln
            if sec_open:
                out.append("</section>")
            n = sum(1 for t in toc if t[0] == "sec") + 1
            out.append(f'<section class="sec" id="{m.group(2)}"><h2><span class="n">{n}</span> {inline(m.group(1))}</h2>')
            toc.append(("sec", f"{n}. {m.group(1)}", m.group(2)))
            sec_open = True
        elif ln.startswith("### "):
            out.append(f"<h3>{inline(ln[4:])}</h3>")
        elif ln.startswith("```"):
            body = []
            i += 1
            while not lines[i].startswith("```"):
                body.append(lines[i])
                i += 1
            out.append("<pre tabindex=\"0\">" + html.escape("\n".join(body)) + "</pre>")
        elif ln.startswith("- "):
            items = []
            while i < len(lines) and lines[i].startswith("- "):
                items.append(lines[i][2:])
                i += 1
            out.append("<ul>" + "".join(f"<li>{inline(x)}</li>" for x in items) + "</ul>")
            continue
        elif re.match(r"^\d+\. ", ln):
            items = []
            while i < len(lines) and re.match(r"^\d+\. ", lines[i]):
                items.append(re.sub(r"^\d+\. ", "", lines[i]))
                i += 1
            out.append("<ol>" + "".join(f"<li>{inline(x)}</li>" for x in items) + "</ol>")
            continue
        elif ln.startswith("|"):
            rows = []
            while i < len(lines) and lines[i].startswith("|"):
                rows.append(lines[i])
                i += 1
            cells = [r.strip().strip("|").split(" | ") for r in rows if not re.match(r"^\|[-| ]+\|$", r.strip())]
            out.append("<table><tr>" + "".join(cell(c, "th") for c in cells[0]) + "</tr>" +
                       "".join("<tr>" + "".join(cell(c, "td") for c in r) + "</tr>" for r in cells[1:]) + "</table>")
            continue
        elif ln.startswith("> "):
            body = []
            while i < len(lines) and lines[i].startswith("> "):
                body.append(lines[i][2:])
                i += 1
            out.append('<div class="box">' + "".join(f"<p>{inline(x)}</p>" for x in body) + "</div>")
            continue
        elif ln.strip():
            para = [ln]
            while i + 1 < len(lines) and lines[i + 1].strip() and not re.match(r"^(#|@ |- |\||```|> |\d+\. )", lines[i + 1]):
                i += 1
                para.append(lines[i])
            out.append("<p>" + inline(" ".join(para)) + "</p>")
        i += 1
    if sec_open:
        out.append("</section>")
    return title, toc, "\n".join(out)


TEMPLATE = """<!DOCTYPE html>
<!-- DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
     Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
     Made by help/build_help.py from help/{lang}.md, edit that file and run build.py. -->
<html lang="{lang}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{title}</title>
<link rel="icon" href="favicon.ico?v=15" sizes="any">
<link rel="icon" type="image/svg+xml" href="favicon.svg?v=15">
<link rel="apple-touch-icon" href="apple-touch-icon.png?v=15">
<style>
  :root {{ --bg: #f6f7f9; --card: #ffffff; --text: #1d2330; --muted: #5f6778; --line: #e3e6ec; --link: #2259c7; --code: #eef0f4; --mark: #fff2a8; color-scheme: light; }}
  :root[data-theme="dark"] {{ --bg: #12151b; --card: #1b2029; --text: #e6e9ef; --muted: #98a1b3; --line: #2c3340; --link: #6d9cf2; --code: #252b36; --mark: #5a4b00; color-scheme: dark; }}
  @media (prefers-color-scheme: dark) {{
    :root:not([data-theme="light"]) {{ --bg: #12151b; --card: #1b2029; --text: #e6e9ef; --muted: #98a1b3; --line: #2c3340; --link: #6d9cf2; --code: #252b36; --mark: #5a4b00; color-scheme: dark; }}
  }}
  * {{ box-sizing: border-box; }}
  html {{ scroll-padding-top: 16px; }}
  body {{ margin: 0; background: var(--bg); color: var(--text); font: 15px/1.6 -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, Helvetica, Arial, sans-serif; }}
  .layout {{ display: grid; grid-template-columns: 280px minmax(0, 1fr); max-width: 1240px; margin: 0 auto; }}
  aside {{ position: sticky; top: 0; height: 100vh; overflow-y: auto; padding: 24px 18px; border-right: 1px solid var(--line); background: var(--card); }}
  main {{ padding: 28px 32px 60px; min-width: 0; }}
  h1 {{ font-size: 20px; margin: 0; font-weight: 600; }}
  h1 .for {{ display: block; font-weight: 400; color: var(--muted); font-size: 14px; }}
  .sub {{ color: var(--muted); font-size: 13px; margin: 4px 0 14px; }}
  .tools {{ display: flex; gap: 6px; flex-wrap: wrap; margin: 0 0 14px; }}
  .tools a, .tools button, .tools select {{ border: 1px solid var(--line); background: var(--card); color: var(--text); border-radius: 6px; padding: 4px 9px; font: inherit; font-size: 13px; text-decoration: none; cursor: pointer; }}
  #q {{ width: 100%; border: 1px solid var(--line); background: var(--bg); color: var(--text); border-radius: 6px; padding: 7px 9px; font: inherit; font-size: 14px; margin-bottom: 12px; }}
  nav ol {{ list-style: none; margin: 0; padding: 0; font-size: 13.5px; }}
  nav li a {{ display: block; padding: 3px 6px; border-radius: 5px; color: var(--text); text-decoration: none; }}
  nav li a:hover, nav li a.on {{ background: var(--bg); color: var(--link); }}
  nav li.part {{ color: var(--muted); font-size: 11px; text-transform: uppercase; letter-spacing: .06em; margin: 14px 0 4px 6px; }}
  nav li.hidden {{ display: none; }}
  .sec {{ background: var(--card); border: 1px solid var(--line); border-radius: 10px; padding: 6px 26px 14px; margin: 0 0 16px; }}
  .sec.hidden {{ display: none; }}
  h2 {{ font-size: 19px; margin: 16px 0 8px; }}
  h2 .n {{ color: var(--muted); font-weight: 500; margin-right: 4px; }}
  h3 {{ font-size: 15px; margin: 20px 0 4px; }}
  p, li {{ max-width: 76ch; }}
  a {{ color: var(--link); }}
  code, pre {{ font: 13px/1.5 ui-monospace, SFMono-Regular, Menlo, Consolas, monospace; background: var(--code); border-radius: 5px; }}
  code {{ padding: 1px 5px; overflow-wrap: anywhere; }}
  pre {{ padding: 10px 12px; overflow-x: auto; white-space: pre; }}
  table {{ border-collapse: collapse; width: 100%; font-size: 14px; margin: 8px 0 12px; }}
  th, td {{ text-align: left; vertical-align: top; padding: 7px 8px; border-bottom: 1px solid var(--line); }}
  th {{ color: var(--muted); font-weight: 500; }}
  td ul, th ul {{ margin: 0; padding-left: 18px; }}
  .box {{ border-left: 3px solid var(--link); background: var(--bg); border-radius: 0 8px 8px 0; padding: 4px 14px; margin: 12px 0; }}
  mark {{ background: var(--mark); color: inherit; border-radius: 2px; }}
  .empty {{ color: var(--muted); display: none; }}
  .foot {{ color: var(--muted); font-size: 13px; margin-top: 30px; }}
  .menu {{ display: none; }}
  @media (max-width: 900px) {{
    .layout {{ grid-template-columns: minmax(0, 1fr); }}
    aside {{ position: static; height: auto; border-right: 0; border-bottom: 1px solid var(--line); padding: 16px; }}
    nav {{ display: none; }}
    aside.open nav {{ display: block; }}
    .menu {{ display: inline-block; }}
    main {{ padding: 16px 12px 40px; }}
    .sec {{ padding: 4px 14px 10px; }}
    table {{ display: block; overflow-x: auto; }}
  }}
  @media print {{
    aside, .tools, #q {{ display: none !important; }}
    .layout {{ display: block; }}
    body {{ background: #fff; color: #000; font-size: 11pt; }}
    .sec {{ border: 0; padding: 0; break-inside: auto; }}
    .sec.hidden {{ display: block; }}
    h2 {{ break-after: avoid; }}
    a {{ color: #000; }}
    pre, table {{ break-inside: avoid; }}
  }}
</style>
</head>
<body>
<div class="layout">
<aside id="side">
  <h1>DNS Pair Watch<span class="for">{forph}</span></h1>
  <div class="sub" id="ver">{subtitle}</div>
  <div class="tools">
    <a href="index.html">{back}</a>
    <select id="lang" aria-label="Language">{options}</select>
    <button type="button" id="print">{print}</button>
    <button type="button" class="menu" id="menu">{contents}</button>
  </div>
  <input type="search" id="q" placeholder="{search}" aria-label="{search}" autocomplete="off">
  <nav aria-label="{contents}"><ol id="toc">{toc}</ol></nav>
</aside>
<main id="main" data-empty="{empty}">
{body}
<div class="empty" id="empty">{empty}</div>
<div class="foot">DNS Pair Watch for Pi-hole · © 2026 John Zeppos · MIT licence</div>
</main>
</div>
<script src="help.js"></script>
</body>
</html>
"""


def build():
    made = []
    for lang, name, fname in LANGS:
        path = os.path.join(HERE, f"{lang}.md")
        if not os.path.exists(path):
            continue
        title, toc, body = convert(open(path, encoding="utf-8").read())
        sub, contents, search, empty, back, prn, forph = UI[lang]
        opts = "".join(f'<option value="{f}"{" selected" if l == lang else ""}>{n}</option>' for l, n, f in LANGS
                       if os.path.exists(os.path.join(HERE, f"{l}.md")))
        toc_html = "".join(f'<li class="part">{html.escape(t)}</li>' if k == "part" else f'<li><a href="#{a}">{inline(t)}</a></li>' for k, t, a in toc)
        page = TEMPLATE.format(lang=lang, title=html.escape(title), subtitle=sub, back=back, options=opts, print=prn, contents=contents,
                               search=search, toc=toc_html, empty=empty, body=body, forph=forph)
        with open(os.path.join(WWW, fname), "w", encoding="utf-8") as f:
            f.write(page)
        made.append((lang, len(re.findall(r"\w+", re.sub(r"<[^>]+>", " ", body)))))
    return made


if __name__ == "__main__":
    for lang, words in build():
        print(f"help {lang}: {words} words")
