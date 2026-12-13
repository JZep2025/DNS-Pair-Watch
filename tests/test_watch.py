# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos. MIT licence.
# The alert engine and the noisy device finder, without sending anything for real.
import importlib.util
import json
import os
import shutil
import sqlite3
import tempfile
import time
import unittest

SRC = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "src")


class Watch(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        os.makedirs(os.path.join(self.dir, "conf"))
        os.environ["DPW_BASE"] = self.dir
        spec = importlib.util.spec_from_file_location("dpw_watch", os.path.join(SRC, "bin", "dpw_watch.py"))
        self.w = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.w)
        self.sent = []
        self.w.SENDERS = {"ntfy": lambda c, t, x, u: self.sent.append((t, x)), "telegram": None, "email": None, "whatsapp": None}
        a = json.loads(json.dumps(self.w.DEFAULT_ALERTS))
        a["enabled"] = True
        a["channels"]["ntfy"].update(on=True, topic="t")
        self.w.save_alerts(a)
        self.cfg = {"hot": 70, "alert": 80, "shared_ip": "192.168.2.252"}
        self.audit = lambda *x, **k: None

    def tearDown(self):
        shutil.rmtree(self.dir)

    def row(self, ts, ok=1, temp=50.0, vip=0):
        return [ts, temp, ok, 5, None, 0, 0, 100, None, None, None, None, vip]

    def run_at(self, t, rows, peer_down=0, info=None):
        return self.w.run_once("pi-hole", rows, info or {}, self.cfg, {"ip": "192.168.2.251", "name": "pi-backup", "down": peer_down}, self.audit, t)

    def test_problem_then_back_to_normal(self):
        t = time.time()
        self.run_at(t, [self.row(t - 120), self.row(t)])
        self.assertEqual(self.sent, [])
        self.run_at(t + 60, [self.row(t - 60, ok=0), self.row(t + 60, ok=0)])
        self.assertIn("DNS is not answering", self.sent[-1][1])
        self.run_at(t + 120, [self.row(t + 60, ok=0), self.row(t + 120, ok=0)])
        self.assertEqual(len(self.sent), 1, "no repeat while the problem lasts")
        self.run_at(t + 400, [self.row(t + 300), self.row(t + 400)])
        self.assertEqual(self.sent[-1][0], "DNS Pair Watch: back to normal")
        self.assertIn("answers DNS again", self.sent[-1][1])

    def test_peer_and_vip_and_quiet_period(self):
        t = time.time()
        self.run_at(t, [self.row(t - 120), self.row(t)], peer_down=3)
        self.assertIn("pi-backup", self.sent[-1][1])
        self.run_at(t + 60, [self.row(t), self.row(t + 60, vip=1)], peer_down=4)
        self.assertIn("took over the shared address", self.sent[-1][1])
        n = len(self.sent)
        info = {"nebula": {"last_ok": t - 7200, "last_fail": t - 60, "last_error": "x"}}
        self.run_at(t + 120, [self.row(t + 60, vip=1), self.row(t + 120, vip=1)], peer_down=5, info=info)
        self.assertEqual(len(self.sent), n + 1)
        info2 = {"nebula": {"last_ok": t - 7200, "last_fail": t + 100, "last_error": "y"}}
        self.run_at(t + 180, [self.row(t + 120, vip=1), self.row(t + 180, vip=1)], peer_down=6, info=info2)
        self.assertEqual(len(self.sent), n + 1, "a second sync failure within the quiet period waits")

    def test_stale_blocklists_and_one_reporter(self):
        t = time.time()
        rows = [self.row(t - 120), self.row(t)]
        self.run_at(t, rows, info={"gravity_built": t - 3 * 86400})
        self.assertEqual(self.sent, [], "three days old is normal")
        self.run_at(t + 60, rows, info={"gravity_built": t - 10 * 86400})
        self.assertIn("blocklists were last updated 10 days ago", self.sent[-1][1])
        n = len(self.sent)
        self.run_at(t + 7200, rows, info={"gravity_built": t - 10 * 86400})
        self.assertEqual(len(self.sent), n, "said once for the same stale lists")
        # several Pis: a Pi that is not the reporter keeps track without sending
        peers = [{"ip": "10.0.0.2", "name": "b", "down": 5, "quiet": True}, {"ip": "10.0.0.3", "name": "c", "down": 5, "quiet": False}]
        self.w.run_once("pi-hole", rows, {}, self.cfg, peers, self.audit, t + 9000)
        texts = [x[1] for x in self.sent[n:]]
        self.assertTrue(any("c (10.0.0.3)" in x for x in texts))
        self.assertFalse(any("b (10.0.0.2)" in x for x in texts))

    def test_weekly_summary(self):
        a = self.w.load_alerts()
        a["summary"] = True
        self.w.save_alerts(a)
        monday = time.mktime((2026, 12, 14, 8, 30, 0, 0, 0, -1))
        self.assertIsNone(self.w.maybe_summary(lambda: "x", self.audit, monday - 86400), "not on Sunday")
        self.assertIsNotNone(self.w.maybe_summary(lambda: "pi-hole, the last 7 days.", self.audit, monday))
        self.assertEqual(self.sent[-1], ("DNS Pair Watch weekly summary", "pi-hole, the last 7 days."))
        self.assertIsNone(self.w.maybe_summary(lambda: "again", self.audit, monday + 600), "once a week")
        a["summary"] = False
        self.w.save_alerts(a)
        self.assertIsNone(self.w.maybe_summary(lambda: "x", self.audit, monday + 7 * 86400), "off")
        self.assertFalse(self.w.clean_alerts(dict(a, summary=0))["summary"])

    def test_secrets_masked_and_kept(self):
        a = self.w.load_alerts()
        a["channels"]["telegram"].update(on=True, token="123:abc", chat="42")
        self.w.save_alerts(self.w.clean_alerts(a))
        m = self.w.masked(self.w.load_alerts())
        self.assertEqual(m["channels"]["telegram"]["token"], self.w.SECRET)
        self.w.save_alerts(self.w.clean_alerts(m))
        self.assertEqual(self.w.load_alerts()["channels"]["telegram"]["token"], "123:abc")
        bad = json.loads(json.dumps(m))
        bad["channels"]["whatsapp"]["on"] = True
        with self.assertRaises(ValueError):
            self.w.clean_alerts(bad)

    def test_noisy_and_causes(self):
        db = os.path.join(self.dir, "ftl.db")
        c = sqlite3.connect(db)
        c.executescript("""create table query_storage(id integer primary key, timestamp int, type int, status int, domain int, client int);
            create table domain_by_id(id integer primary key, domain text); create table client_by_id(id integer primary key, ip text, name text);
            create view queries as select q.id, q.timestamp, q.type, q.status, d.domain domain, cl.ip client from query_storage q
              join domain_by_id d on d.id = q.domain join client_by_id cl on cl.id = q.client;
            create table network_addresses(network_id int, ip text, name text);
            insert into network_addresses values (1, '192.168.2.187', 'homeassistant');
            insert into domain_by_id values (1, 'o427061.ingest.sentry.io'), (2, 'one.one.one.one');
            insert into client_by_id values (1, '192.168.2.187', null), (2, '192.168.2.148', null);""")
        now = int(time.time())
        rows = [(now - i * 10, 1, 1, 1) for i in range(3000)] + [(now - i * 60, 1, 2, 2) for i in range(1300)]
        for k in range(1, 255):
            rows.append((now - k, 12, 0, 0))
        c.execute("insert into domain_by_id values (3, 'x')")
        c.executemany("insert into query_storage(timestamp, status, domain, client) values (?, ?, ?, ?)", [r for r in rows if r[2]])
        for k in range(1, 255):
            c.execute("insert into domain_by_id values (?, ?)", (100 + k, f"{k}.2.168.192.in-addr.arpa"))
            c.execute("insert into query_storage(timestamp, status, domain, client) values (?, 2, ?, 1)", (now - k, 100 + k))
        c.commit()
        c.close()
        out = self.w.noisy(db, now - 86400, now + 1)["items"]
        top = out[0]
        self.assertEqual((top["name"], top["domain"]), ("homeassistant", "o427061.ingest.sentry.io"))
        self.assertIn("Home Assistant", top["cause"])
        self.assertTrue(any(i["domain"] == "one.one.one.one" and "bypass" in i["cause"] for i in out))
        self.assertTrue(any(i["kind"] == "scan" and i["name"] == "homeassistant" for i in out))
        d = self.w.device(db, "192.168.2.187", now - 86400, now + 1)
        self.assertEqual(d["domains"][0]["domain"], "o427061.ingest.sentry.io")


if __name__ == "__main__":
    unittest.main()
