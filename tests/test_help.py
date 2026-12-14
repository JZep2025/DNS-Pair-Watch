# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos. MIT licence.
"""The help in five languages stays in step: the same sections, the same commands, working links, house style."""
import os
import re
import subprocess
import sys
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
HELP = os.path.join(ROOT, "help")
LANGS = ["en", "de", "fr", "it", "es", "el"]


def src(lang):
    return open(os.path.join(HELP, f"{lang}.md"), encoding="utf-8").read()


def ids(t):
    return re.findall(r"^## .+\{#([a-z0-9-]+)\}\s*$", t, re.M)


def code(t):
    return re.findall(r"^```\n(.*?)^```", t, re.M | re.S) + sorted(re.findall(r"`([^`\n]+)`", re.sub(r"^```\n.*?^```", "", t, flags=re.M | re.S)))


class Help(unittest.TestCase):

    def test_terminology_stays_english(self):
        """The same rule as the dashboard: technical terms stay in English in every help page."""
        banned = {
            "de": r"Übersicht|Abfrage|Sicherungen|Sicherungsziel|Sicherungskop|Konfigurationssicherung|Sicherung\b|Blockliste|Erlaubnisliste|Lebenszeichen|Prüfprotokoll|Quarantäne",
            "fr": r"(?i)tableau de bord|requête|basculement|sauvegardes?\b|listes? de blocage|listes? d'autorisation|battement de cœur|journa(l|ux) d'audit|\bjetons?\b|quarantaine",
            "it": r"(?i)panoramica|pannello|liste? di blocco|lista di consenso|\bbattito\b|registr[oi] di audit|quarantena",
            "es": r"(?i)\bpanel\b|\bconsultas?\b|conmutación|copias? de seguridad|listas? de bloqueo|lista de permitidos|\blatido\b|registros? de auditoría|cuarentena",
            "el": r"Πίνακας ελέγχου|πίνακα ελέγχου|[Εε]ρωτημ|[Εε]ρωτήματ|[Εε]ναλλαγ|[Αα]ντίγραφα ασφαλείας|λίστ\w* αποκλεισμού|λίστα άδειας|[Σσ]ήμα ζωής|[Αα]ρχεί\w* ελέγχου|καραντίν",
        }
        for lang, pat in banned.items():
            m = re.search(pat, src(lang))
            self.assertIsNone(m, f"{lang}: {m and src(lang)[max(0, m.start() - 60):m.end() + 40]}")

    def test_same_sections_in_every_language(self):
        en = ids(src("en"))
        self.assertGreater(len(en), 20)
        self.assertEqual(len(en), len(set(en)))
        for lang in LANGS[1:]:
            self.assertEqual(ids(src(lang)), en, lang)
            self.assertEqual(src(lang).count("\n@ "), src("en").count("\n@ "), lang)

    def test_same_commands_in_every_language(self):
        en = code(src("en"))
        for lang in LANGS[1:]:
            self.assertEqual(code(src(lang)), en, lang)

    def test_links_land_on_a_section(self):
        for lang in LANGS:
            t = src(lang)
            for target in re.findall(r"\]\(#([a-z0-9-]+)\)", t):
                self.assertIn(target, ids(t), f"{lang}: #{target}")

    def test_house_style(self):
        for lang in LANGS:
            prose = re.sub(r"^```\n.*?^```", "", src(lang), flags=re.M | re.S)
            prose = re.sub(r"`[^`\n]+`", "", prose)
            self.assertNotIn("—", prose, lang)
            self.assertIsNone(re.search(r"\w – \w|\w - \w", prose), lang)
            self.assertNotIn(";", prose.replace("&lt;", "").replace("&gt;", ""), lang)

    def test_pages_are_current(self):
        out = subprocess.run([sys.executable, os.path.join(HELP, "build_help.py")], capture_output=True, text=True, check=True).stdout
        self.assertEqual(out.count("help "), 6, out)
        for lang, name in zip(LANGS, ["help.html", "help.de.html", "help.fr.html", "help.it.html", "help.es.html", "help.el.html"]):
            page = open(os.path.join(ROOT, "src", "www", name), encoding="utf-8").read()
            self.assertIn(f'<html lang="{lang}">', page)
            self.assertNotIn("<script>", page, "no inline script, the page loads help.js")
            self.assertEqual(page.count('<section class="sec"'), len(ids(src("en"))))


if __name__ == "__main__":
    unittest.main()
