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
        self.m.cfg = lambda: self.m.cfgm.clean({"pis": [{"name": "main", "ip": "10.0.0.1"}, {"name": "backup", "ip": "10.0.0.2"}],
                                                 "shared_ip": "10.0.0.9", "port": 8099, "https": False})
        self.me = 0
        self.m.cfgm.whoami = lambda c, mine=None: self.me
        self.m.peer_state = lambda c, j: {"serving": True}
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
        self.m.peer_state = lambda c, j: {"window": int(self.sun), "state": "running", "serving": False}
        self.m.tick(self.sun + 120)
        self.assertEqual(self.ran, [], "waits for its turn")
        self.m.tick(self.sun + 46 * 60)
        self.assertEqual(self.ran, [], "the other Pi is still busy")
        self.m.peer_state = lambda c, j: {"window": int(self.sun), "state": "done", "serving": False}
        self.m.tick(self.sun + 50 * 60)
        self.assertEqual(self.ran, ["backup", "apt-upgrade", "pihole-up"])

    def test_serving_pi_skips_when_the_other_failed(self):
        self.m.holds_vip = lambda v: True
        self.m.peer_state = lambda c, j: {"window": int(self.sun), "state": "failed", "serving": False}
        self.m.tick(self.sun + 46 * 60)
        self.assertEqual(self.ran, [])
        self.assertEqual(self.state()["state"], "skipped")

    def test_failed_step_stops_the_run(self):
        self.m.holds_vip = lambda v: False
        self.m.run_task = lambda a, peer: (self.ran.append(a), ("failed", "no space") if a == "apt-upgrade" else ("done", ""))[1]
        self.m.tick(self.sun + 120)
        self.assertEqual(self.ran, ["backup", "apt-upgrade"])
        self.assertEqual(self.state()["state"], "failed")


    def test_three_pis_at_one_site_go_one_by_one(self):
        three = {"pis": [{"name": "main", "ip": "10.0.0.1"}, {"name": "second", "ip": "10.0.0.2"}, {"name": "third", "ip": "10.0.0.3"},
                         {"name": "office", "ip": "10.8.0.1", "site": "Office"}],
                 "sites": [{"name": "Home", "shared_ip": "10.0.0.9"}, {"name": "Office", "shared_ip": ""}]}
        self.m.cfg = lambda: self.m.cfgm.clean(three)
        self.m.holds_vip = lambda v: False
        serving = {0: True, 1: False, 2: False, 3: False}
        self.assertEqual(self.m.order(self.m.cfg(), 1, serving.get), [2, 1, 0], "the last in the list first, the serving Pi last")
        self.assertEqual(self.m.order(self.m.cfg(), 3, serving.get), [3], "another site has its own order")
        done = {}
        self.m.peer_state = lambda c, j: dict({"serving": serving[j]}, **done.get(j, {}))
        self.me = 1
        self.m.tick(self.sun + 120)
        self.assertEqual(self.ran, [], "the second waits for the third")
        self.m.tick(self.sun + 46 * 60)
        self.assertEqual(self.ran, [], "the third has not finished")
        done[2] = {"window": int(self.sun), "state": "done"}
        self.m.tick(self.sun + 47 * 60)
        self.assertEqual(self.ran, ["backup", "apt-upgrade", "pihole-up"])
        self.ran.clear()
        self.me = 3
        os.remove(os.path.join(self.dir, "www", "maint.json"))
        self.m.tick(self.sun + 120)
        self.assertEqual(self.ran, ["backup", "apt-upgrade", "pihole-up"], "alone at its site, it goes at once")


if __name__ == "__main__":
    unittest.main()
