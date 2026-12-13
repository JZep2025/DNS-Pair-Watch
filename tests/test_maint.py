# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos. MIT licence.
# The maintenance window: who goes first, the wait, the health check of the first Pi, and skipping.
import datetime
import importlib.util
import json
import os
import shutil
import tempfile
import unittest

SRC = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "src")


class Maint(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        for d in ("conf", "www", "spool"):
            os.makedirs(os.path.join(self.dir, d))
        os.environ["DPW_BASE"] = self.dir
        spec = importlib.util.spec_from_file_location("dpw_maint", os.path.join(SRC, "bin", "dpw_maint.py"))
        self.m = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.m)
        self.ran = []
        self.m.run_task = lambda a, peer: (self.ran.append(a), ("done", "ok"))[1]
        self.m.audit = lambda *a, **k: None
        self.m.cfg = lambda: {"pis": [{"ip": "10.0.0.1"}, {"ip": "10.0.0.2"}], "shared_ip": "10.0.0.9", "port": 8099, "https": False}
        self.m.me_and_peer = lambda c: (0, c["pis"][1])
        self.m.dns_alive = lambda ip: True
        self.m.save(self.m.clean({"on": True, "day": "sun", "time": "03:00", "offset_min": 45, "tasks": ["apt-upgrade", "pihole-up"]}))
        self.sun = datetime.datetime(2026, 12, 13, 3, 0).timestamp()   # a Sunday

    def tearDown(self):
        shutil.rmtree(self.dir)

    def state(self):
        return json.load(open(os.path.join(self.dir, "www", "maint.json")))

    def test_window(self):
        c = self.m.load()
        self.assertEqual(self.m.window_start(c, self.sun + 600), int(self.sun))
        self.assertIsNone(self.m.window_start(c, self.sun - 60))
        self.assertIsNone(self.m.window_start(c, self.sun + 86400 + 600), "Monday is not in a Sunday window")
        with self.assertRaises(ValueError):
            self.m.clean({"day": "someday"})

    def test_backup_pi_goes_first(self):
        self.m.holds_vip = lambda v: False
        self.m.tick(self.sun + 120)
        self.assertEqual(self.ran, ["backup", "apt-upgrade", "pihole-up"])
        self.assertEqual(self.state()["state"], "done")
        self.m.tick(self.sun + 420)
        self.assertEqual(len(self.ran), 3, "one run per window")

    def test_serving_pi_waits_then_checks_the_other(self):
        self.m.holds_vip = lambda v: True
        self.m.peer_state = lambda c, p: {"window": int(self.sun), "state": "running"}
        self.m.tick(self.sun + 120)
        self.assertEqual(self.ran, [], "waits for its turn")
        self.m.tick(self.sun + 46 * 60)
        self.assertEqual(self.ran, [], "the other Pi is still busy")
        self.m.peer_state = lambda c, p: {"window": int(self.sun), "state": "done"}
        self.m.tick(self.sun + 50 * 60)
        self.assertEqual(self.ran, ["backup", "apt-upgrade", "pihole-up"])

    def test_serving_pi_skips_when_the_other_failed(self):
        self.m.holds_vip = lambda v: True
        self.m.peer_state = lambda c, p: {"window": int(self.sun), "state": "failed"}
        self.m.tick(self.sun + 46 * 60)
        self.assertEqual(self.ran, [])
        self.assertEqual(self.state()["state"], "skipped")

    def test_failed_step_stops_the_run(self):
        self.m.holds_vip = lambda v: False
        self.m.run_task = lambda a, peer: (self.ran.append(a), ("failed", "no space") if a == "apt-upgrade" else ("done", ""))[1]
        self.m.tick(self.sun + 120)
        self.assertEqual(self.ran, ["backup", "apt-upgrade"])
        self.assertEqual(self.state()["state"], "failed")


if __name__ == "__main__":
    unittest.main()
