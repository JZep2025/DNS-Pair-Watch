# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos. MIT licence.
# The monthly availability report: pair availability, outages, failovers, and a PDF that opens.
import os
import sys
import time
import unittest

SRC = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "src")
sys.path.insert(0, os.path.join(SRC, "bin"))
import dpw_report  # noqa: E402


class Report(unittest.TestCase):
    def test_pair_counts_up_when_either_answers(self):
        start, end = dpw_report.month_range("2026-11")
        a, b = [], []
        for k in range(0, 3000):
            t = start + 60 + 120 * k
            a.append((t, not (100 <= k < 110), 1))      # the master fails for 20 minutes
            b.append((t, not (105 <= k < 120), 0))      # the backup fails for 30 minutes, overlapping 5 slots
        rep = dpw_report.build("2026-11", ["one", "two"], [a, b], [[], []], [[], []], [{"ok": True}, {"ok": True}], "", "test")
        self.assertEqual(len(rep["outages"]), 1)
        self.assertEqual(rep["downtime_min"], 10)
        self.assertEqual(rep["per_pi"][0]["ok"], 2990)
        self.assertAlmostEqual(rep["availability"], 100 * 2995 / 3000, places=3)
        self.assertEqual(len(rep["sha256"]), 64)

    def test_failover_and_pdf(self):
        start, _ = dpw_report.month_range("2026-11")
        a = [(start + 60 + 120 * k, True, 0 if 10 <= k < 20 else 1) for k in range(40)]
        b = [(start + 60 + 120 * k, True, 1 if 10 <= k < 20 else 0) for k in range(40)]
        rep = dpw_report.build("2026-11", ["one", "two"], [a, b], [[{"when": start + 999, "ok": True, "handover_ms": 2000}], []],
                               [[{"ts": start + 50, "event": "task.result", "result": "done", "target": "reboot", "user": "john"}], []],
                               [{"ok": True, "entries": 3, "head": "ab"}, {"ok": False, "entries": 2, "broken_at": 2}], "192.168.2.252", "john")
        self.assertEqual([f["to"] for f in rep["failovers"]], ["two", "one"])
        pdf = dpw_report.pdf(rep)
        self.assertTrue(pdf.startswith(b"%PDF-1.4") and pdf.rstrip().endswith(b"%%EOF"))
        try:
            import pypdfium2
        except ImportError:
            return
        doc = pypdfium2.PdfDocument(pdf)
        text = "".join(doc[i].get_textpage().get_text_range() for i in range(len(doc)))
        self.assertIn("DNS availability report, November 2026", text)
        self.assertIn("BROKEN", text)


if __name__ == "__main__":
    unittest.main()
