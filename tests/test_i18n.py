# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos. MIT licence.
"""Checks the German, French and Italian texts and the engine that shows them."""
import json
import os
import re
import shutil
import subprocess
import sys
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "i18n"))
from strings import S  # noqa: E402
from es import ES  # noqa: E402
from el import EL  # noqa: E402

PH = re.compile(r"\{\d\}")


class Texts(unittest.TestCase):
    def test_every_row_complete(self):
        seen = {}
        for row in S:
            self.assertEqual(len(row), 4, row[0])
            for t in row:
                self.assertTrue(t.strip(), row[0])
            # the same English text must not be given two different translations
            if row[0] in seen:
                self.assertEqual(seen[row[0]], row, row[0])
            seen[row[0]] = row

    def test_spanish_complete(self):
        english = {r[0] for r in S}
        self.assertEqual(sorted(english - set(ES)), [])
        self.assertEqual(sorted(set(ES) - english), [])
        for en, es in ES.items():
            self.assertEqual(sorted(PH.findall(es)), sorted(PH.findall(en)), es)
            self.assertNotIn("\u2014", es)
            self.assertNotIn(";", es)

    def test_greek_complete(self):
        english = {r[0] for r in S}
        self.assertEqual(sorted(english - set(EL)), [])
        self.assertEqual(sorted(set(EL) - english), [])
        for en, el in EL.items():
            self.assertEqual(sorted(PH.findall(el)), sorted(PH.findall(en)), el)
            self.assertNotIn("\u2014", el)
            self.assertNotIn(";", el, "Greek writes its question mark as U+037E")
            if en.rstrip().endswith("?") and len(en) > 3:
                self.assertTrue(el.rstrip().endswith("\u037e"), el)

    def test_terminology_stays_english(self):
        """Technical terms are never translated: Dashboard, Failover, Backup, Query, Blocklist, Allowlist, Token, Heartbeat,
        Audit trail, Quarantine and the rest stay in English in every language (CONTRIBUTING.md has the list)."""
        banned = {
            "de": r"Übersicht|Abfrage|Sicherungen|Sicherungsziel|Konfigurationssicherung|Blockliste|Erlaubnisliste|Lebenszeichen|Prüfprotokoll|Quarantäne",
            "fr": r"(?i)tableau de bord|requête|basculement|sauvegardes?\b(?! maintenant)|liste de blocage|listes de blocage|liste d'autorisation|battement de cœur|journal d'audit|\bjeton|quarantaine",
            "it": r"(?i)panoramica|pannello|liste? di blocco|lista di consenso|\bbattito\b|registro di audit|quarantena",
            "es": r"(?i)\bpanel\b|\bconsultas\b|conmutación|copias de seguridad|listas? de bloqueo|lista de permitidos|\blatido\b|registro de auditoría|cuarentena",
            "el": r"Πίνακας ελέγχου|πίνακα ελέγχου|[Εε]ρωτημ|[Εε]ρωτήματ|[Εε]ναλλαγ|[Αα]ντίγραφα ασφαλείας|λίστ\w* αποκλεισμού|λίστα άδειας|[Σσ]ήμα ζωής|[Αα]ρχεί\w* ελέγχου|καραντίν",
        }
        got = {"de": {r[0]: r[1] for r in S}, "fr": {r[0]: r[2] for r in S}, "it": {r[0]: r[3] for r in S}, "es": ES, "el": EL}
        for lang, pat in banned.items():
            for en, t in got[lang].items():
                self.assertIsNone(re.search(pat, t), f"{lang}: {t}")

    def test_placeholders_kept(self):
        for row in S:
            want = sorted(PH.findall(row[0]))
            for t in row[1:]:
                self.assertEqual(sorted(PH.findall(t)), want, t)

    def test_no_dashes_between_words(self):
        for row in S:
            for t in row:
                self.assertNotIn("—", t)
                self.assertIsNone(re.search(r"\w – \w", t), t)

    def test_file_current(self):
        js = open(os.path.join(ROOT, "src", "www", "i18n.js"), encoding="utf-8").read()
        data = json.loads(js.split("const I18N_DATA = ", 1)[1].split(";\n", 1)[0])
        for row in S:
            self.assertEqual(data["de"][row[0]], row[1])
            self.assertEqual(data["fr"][row[0]], row[2])
            self.assertEqual(data["it"][row[0]], row[3])
            self.assertEqual(data["es"][row[0]], ES[row[0]])
            self.assertEqual(data["el"][row[0]], EL[row[0]])

    @unittest.skipUnless(shutil.which("node"), "node is not installed")
    def test_engine(self):
        js = os.path.join(ROOT, "src", "www", "i18n.js")
        prog = """
global.window = {confirm: m => m, alert: m => m, prompt: m => m};
global.localStorage = {getItem: () => "fr", setItem: () => {}};
global.navigator = {language: "en"}; global.NodeFilter = {SHOW_TEXT: 4};
global.document = {documentElement: {}, body: {}, createTreeWalker: () => ({nextNode: () => null}), querySelectorAll: () => []};
document.body.querySelectorAll = () => [];
require("fs"); eval(require("fs").readFileSync(process.argv[1], "utf8"));
const out = {};
for (const l of ["de", "fr", "it", "es", "el", "en"]) {
  window.DPW_I18N.set(l);
  out[l] = ["Sign in", "Restart pi-hole now?", "blocklists, groups match", "Queries, last 24 hours",
            "Upgrade Pi-hole on pi-hole now?\\n\\nIts DNS stops for a minute or two while pi-backup answers. It only starts if pi-backup is answering DNS. Upgrade the next Pi only after this one shows done.",
            "a sentence nobody wrote down"].map(t => window.confirm(t));
  out[l + "_loc"] = window.DPW_LOC();
}
console.log(JSON.stringify(out));
"""
        r = subprocess.run(["node", "-e", prog, js], capture_output=True, text=True, check=True)
        o = json.loads(r.stdout)
        self.assertEqual(o["de"][0], "Anmelden")
        self.assertEqual(o["fr"][1], "Redémarrer pi-hole maintenant ?")
        self.assertEqual(o["it"][2], "blocklist, gruppi coincidono")
        self.assertEqual(o["de"][3], "Queries, letzte 24 Stunden")
        self.assertTrue(o["de"][4].startswith("Pi-hole auf pi-hole jetzt aktualisieren?\n\nSein DNS stoppt"))
        self.assertEqual(o["fr"][5], "a sentence nobody wrote down")
        self.assertEqual(o["es"][1], "¿Reiniciar pi-hole ahora?")
        self.assertEqual(o["es"][2], "blocklists, grupos coinciden")
        self.assertEqual(o["en"][0], "Sign in")
        self.assertEqual((o["de_loc"], o["fr_loc"], o["it_loc"], o["en_loc"]), ("de-DE", "fr-FR", "it-IT", "en-GB"))
        self.assertEqual(o["es_loc"], "es-ES")
        self.assertEqual(o["el"][0], "Σύνδεση")
        self.assertEqual(o["el"][1], "Επανεκκίνηση του pi-hole τώρα\u037e")
        self.assertEqual(o["el_loc"], "el-GR")


if __name__ == "__main__":
    unittest.main()
