# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos. MIT licence.
"""The optional keepalived setup: who is main, the configuration, and leaving a foreign setup alone."""
import importlib.util
import json
import os
import shutil
import sys
import tempfile
import unittest

SRC = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "src", "bin")
SITE = {"pis": [{"name": "pi-hole", "ip": "192.168.2.250"}, {"name": "pi-backup", "ip": "192.168.2.251"},
                {"name": "lab", "ip": "10.9.0.2", "site": "Lab"}],
        "sites": [{"name": "Home", "shared_ip": "192.168.2.252"}, {"name": "Lab", "shared_ip": ""}]}


class Failover(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        os.makedirs(os.path.join(self.dir, "conf"))
        os.environ.update(DPW_BASE=self.dir, DPW_KA_DIR=os.path.join(self.dir, "ka"), DPW_LIB=SRC)
        sys.path.insert(0, SRC)
        for m in ("dpw_cfg", "dpw_failover"):
            sys.modules.pop(m, None)
        spec = importlib.util.spec_from_file_location("dpw_failover", os.path.join(SRC, "dpw_failover.py"))
        self.f = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.f)
        self.f.iface_of = lambda a: ("eth0", 24)
        self.me = 0
        self.f.cfgm.whoami = lambda c, mine=None: self.me

    def tearDown(self):
        shutil.rmtree(self.dir)

    def test_main_and_backup(self):
        c = self.f.cfgm.clean(SITE)
        p = self.f.plan(c)
        self.assertTrue(p["main"])
        self.assertEqual((p["priority"], p["peers"], p["vip"]), (150, ["192.168.2.251"], "192.168.2.252"))
        self.me = 1
        q = self.f.plan(c)
        self.assertFalse(q["main"])
        self.assertEqual(q["priority"], 140)
        self.assertEqual(p["vrid"], q["vrid"], "the same router id on every Pi of the site")
        self.assertEqual(p["pass"], q["pass"])
        text = self.f.render(p)
        for want in ("state BACKUP", "priority 150", "preempt_delay 60", "unicast_peer", "192.168.2.252/24 dev eth0",
                     "track_script", "keepalived-check.sh", self.f.MARK):
            self.assertIn(want, text)
        self.assertEqual(text.count("{"), text.count("}"))

    def test_refusals(self):
        self.me = 2
        with self.assertRaises(ValueError):
            self.f.plan(self.f.cfgm.clean(SITE))   # Lab has no shared address and no second Pi
        mixed = json.loads(json.dumps(SITE))
        mixed["sites"][0]["shared_ip"] = "fd00::53"
        self.me = 0
        with self.assertRaises(ValueError):
            self.f.plan(self.f.cfgm.clean(mixed))

    def test_foreign_setup_stays(self):
        os.makedirs(self.f.KA_DIR)
        open(self.f.KA_CONF, "w").write("vrrp_instance MINE { }\n")
        self.assertFalse(self.f.ours())
        self.assertIn("nothing changed", self.f.remove())
        self.assertEqual(open(self.f.KA_CONF).read(), "vrrp_instance MINE { }\n")
        json.dump(SITE, open(os.path.join(self.dir, "conf", "config.json"), "w"))
        self.f.shutil.which = lambda n: "/usr/sbin/keepalived"
        with self.assertRaises(ValueError) as e:
            self.f.setup()
        self.assertIn("was not written by DNS Pair Watch", str(e.exception))


if __name__ == "__main__":
    unittest.main()
