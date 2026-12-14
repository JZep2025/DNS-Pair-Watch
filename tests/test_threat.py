# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos. MIT licence.
# Suspicious traffic: machine generated names and DNS tunnelling, without flagging ordinary homes.
import importlib.util
import os
import random
import shutil
import sqlite3
import string
import tempfile
import time
import unittest

SRC = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "src")


class Threat(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        os.makedirs(os.path.join(self.dir, "conf"))
        os.environ["DPW_BASE"] = self.dir
        spec = importlib.util.spec_from_file_location("dpw_threat", os.path.join(SRC, "bin", "dpw_threat.py"))
        self.t = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.t)
        self.db = os.path.join(self.dir, "ftl.db")
        con = sqlite3.connect(self.db)
        con.executescript("create table query_storage(id integer); create table queries(id integer primary key, timestamp int, type int, status int, "
                          "domain text, client text, reply_type int); create table network_addresses(ip text, name text);"
                          "insert into network_addresses values ('192.168.2.40', 'laptop-malware'), ('192.168.2.50', 'nas'), ('192.168.2.10', 'phone');")
        rnd, now, rows = random.Random(7), int(time.time()), []
        normal = ["www.google.com", "mail.google.com", "outlook.office365.com", "www.bbc.co.uk", "api.spotify.com", "www.kathimerini.gr",
                  "github.com", "raw.githubusercontent.com", "time.apple.com", "connectivitycheck.gstatic.com", "www.amazon.de"]
        for i in range(3000):
            rows.append((now - rnd.randint(60, 80000), 1, 2, rnd.choice(normal), "192.168.2.10", 4))
        # CDN and antivirus names that look random on purpose
        for i in range(400):
            rows.append((now - 500, 1, 2, "rr%d---sn-%s.googlevideo.com" % (i % 9, "".join(rnd.choices(string.ascii_lowercase, k=8))), "192.168.2.10", 4))
            rows.append((now - 500, 7, 2, "".join(rnd.choices("0123456789abcdef", k=40)) + ".a.sophosxl.net", "192.168.2.50", 4))
        # a domain generation algorithm: random names, mostly NXDOMAIN
        for i in range(80):
            d = "".join(rnd.choices(string.ascii_lowercase + "0123456789", k=rnd.randint(13, 19))) + rnd.choice([".com", ".net", ".info"])
            rows.append((now - 1000 - i, 1, 2, d, "192.168.2.40", 2 if i % 5 else 4))
        # tunnelling: long hex chunks under one domain, asking for TXT
        for i in range(600):
            rows.append((now - 2000 - i, 7, 2, "".join(rnd.choices("0123456789abcdef", k=48)) + ".x.exfil-relay.net", "192.168.2.40", 4))
        con.executemany("insert into queries(timestamp, type, status, domain, client, reply_type) values (?,?,?,?,?,?)", rows)
        con.commit()
        con.close()
        self.now = now

    def tearDown(self):
        shutil.rmtree(self.dir)

    def test_finds_only_the_bad_device(self):
        r = self.t.analyse(self.db, self.now - 86400, self.now + 1)
        kinds = {(x["kind"], x["ip"]) for x in r["items"]}
        self.assertEqual(kinds, {("generated", "192.168.2.40"), ("tunnel", "192.168.2.40")}, r["items"])
        tun = next(x for x in r["items"] if x["kind"] == "tunnel")
        self.assertEqual(tun["domain"], "exfil-relay.net")
        self.assertEqual(tun["name"], "laptop-malware")
        self.assertIn("TXT", tun["why"])
        gen = next(x for x in r["items"] if x["kind"] == "generated")
        self.assertGreaterEqual(gen["count"], 40)
        self.assertGreaterEqual(gen["nxdomain"], 40)

    def test_ignore_list(self):
        self.t.save_ignore(["exfil-relay.net", "bad name!"])
        self.assertEqual(self.t.load_ignore(), ["exfil-relay.net"])
        r = self.t.analyse(self.db, self.now - 86400, self.now + 1)
        self.assertNotIn("tunnel", {x["kind"] for x in r["items"]})

    def test_alert_event(self):
        import sys
        sys.path.insert(0, os.path.join(SRC, "bin"))
        spec = importlib.util.spec_from_file_location("dpw_watch", os.path.join(SRC, "bin", "dpw_watch.py"))
        w = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(w)
        items = self.t.analyse(self.db, self.now - 86400, self.now + 1)["items"]
        _, ev = w.evaluate("pi-hole", [], {"threats": items}, {"alert": 80, "hot": 70}, [])
        th = [e for e in ev if e[0] == "threat"]
        self.assertEqual(len(th), 2)
        self.assertTrue(any("exfil-relay.net" in e[1] and "laptop-malware" in e[1] for e in th))
        self.assertTrue(w.DEFAULT_ALERTS["events"]["threat"])

    def test_beacon_nrd_and_canary(self):
        con = sqlite3.connect(self.db)
        now = self.now
        rows = [(now - 40000 + i * 300 + (i % 3), 1, 2, "cdn-upd4te.xyz", "192.168.2.60", 4) for i in range(120)]     # every 5 minutes
        rows += [(now - 40000 + i * 300, 1, 2, "time.apple.com", "192.168.2.61", 4) for i in range(120)]              # a clock does it too
        rows += [(now - 500, 1, 2, "login.fresh-bank-login.com", "192.168.2.10", 4), (now - 400, 1, 2, "nas-backup.home", "192.168.2.40", 3),
                 (now - 300, 1, 2, "x.nas-backup.home", "192.168.2.40", 3), (now - 200, 1, 2, "login.fresh-bank-login.com", "127.0.0.1", 4)]
        con.executemany("insert into queries(timestamp, type, status, domain, client, reply_type) values (?,?,?,?,?,?)", rows)
        con.commit()
        con.close()
        os.makedirs(os.path.join(self.dir, "nrd"))
        keys = sorted({self.t.nrd_key(d) for d in ["fresh-bank-login.com"] + [f"x{i}.net" for i in range(50)]})
        with open(os.path.join(self.dir, "nrd", "keys"), "w") as f:
            f.write("".join(k + "\n" for k in keys))
        nrd = self.t.open_nrd()
        r = self.t.analyse(self.db, self.now - 86400, self.now + 1, nrd=nrd)
        nrd.close()
        by = {(x["kind"], x["ip"]) for x in r["items"]}
        self.assertIn(("beacon", "192.168.2.60"), by)
        self.assertNotIn(("beacon", "192.168.2.61"), by)
        self.assertIn(("nrd", "192.168.2.10"), by)
        self.assertNotIn(("nrd", "127.0.0.1"), by)                 # the Pi's own checks never count
        b = next(x for x in r["items"] if x["kind"] == "beacon")
        self.assertAlmostEqual(b["every"], 300, delta=2)
        self.assertEqual(b["mitre"], ["T1071.004"])
        self.assertEqual(next(x for x in r["items"] if x["kind"] == "generated")["mitre"], ["T1568.002"])
        hits = self.t.canary_hits(self.db, ["nas-backup.home"], self.now - 3600, self.now + 1)
        self.assertEqual([h[2] for h in hits], ["nas-backup.home", "x.nas-backup.home"])
        self.assertEqual(self.t.canary_hits(self.db, ["backup.home"], self.now - 3600, self.now + 1), [])
        # NRD alerts go to their own switch, beacons never alert
        sys_path = os.path.join(SRC, "bin")
        import sys
        sys.path.insert(0, sys_path)
        spec = importlib.util.spec_from_file_location("dpw_watch", os.path.join(sys_path, "dpw_watch.py"))
        w = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(w)
        _, ev = w.evaluate("pi-hole", [], {"threats": r["items"]}, {"alert": 80, "hot": 70}, [])
        kinds = sorted({e[0] for e in ev})
        self.assertEqual(kinds, ["nrd", "threat"])
        self.assertFalse(w.DEFAULT_ALERTS["events"]["nrd"])
        self.assertTrue(all("MITRE ATT&CK" in e[1] for e in ev))

    def test_words_are_not_random(self):
        for w in ("kathimerini", "resilienceguard", "connectivitycheck", "microsoftonline", "stackoverflow", "buymeacoffee"):
            self.assertLess(self.t.randomness(w), 0.6, w)
        for w in ("xkqzjv7rt2pwmnb", "q9x8zt4vwkr2lmn"):
            self.assertGreaterEqual(self.t.randomness(w), 0.6, w)
        self.assertEqual(self.t.registrable("a.b.example.co.uk"), "example.co.uk")
        self.assertEqual(self.t.registrable("www.kathimerini.gr"), "kathimerini.gr")


if __name__ == "__main__":
    unittest.main()
