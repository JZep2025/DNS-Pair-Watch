# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos. MIT licence.
"""The self check runs on any machine, never changes anything, and reports in a form a script can read."""
import json
import os
import subprocess
import sys
import tempfile
import unittest

SRC = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "src", "bin")


class Doctor(unittest.TestCase):
    def test_runs_and_reports(self):
        d = tempfile.mkdtemp()
        os.makedirs(os.path.join(d, "conf"))
        os.makedirs(os.path.join(d, "www"))
        json.dump({"pis": [{"name": "a", "ip": "203.0.113.1"}, {"name": "b", "ip": "203.0.113.2"}]}, open(os.path.join(d, "conf", "config.json"), "w"))
        # a first reading only, shorter than the part of the file the check reads
        import time
        open(os.path.join(d, "www", "data.csv"), "w").write(f"{int(time.time()) - 30},,1,17\n")
        before = sorted(os.listdir(d))
        r = subprocess.run([sys.executable, os.path.join(SRC, "doctor.py"), "--json"], capture_output=True, text=True, timeout=120,
                           env=dict(os.environ, DPW_BASE=d, DPW_LIB=SRC))
        out = json.loads(r.stdout)
        whats = [x["what"] for x in out["results"]]
        self.assertIn("Settings are valid", whats)
        self.assertIn("The audit trail is intact", whats)
        self.assertEqual([x["level"] for x in out["results"] if x["what"] == "Readings every 2 minutes"], ["ok"])
        self.assertTrue(all(x["level"] in ("ok", "warn", "FAIL") for x in out["results"]))
        self.assertEqual(r.returncode, 1, "nothing runs here, so something is broken")
        self.assertTrue(all(x["fix"] for x in out["results"] if x["level"] == "FAIL"), "every failure says what to do")
        self.assertEqual(sorted(os.listdir(d)), before + (["audit"] if "audit" in os.listdir(d) and "audit" not in before else []))


if __name__ == "__main__":
    unittest.main()
