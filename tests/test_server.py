# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos. MIT licence.
# Starts the real web service in a temporary folder and checks sign in, roles, lockout,
# the audit trail, the security headers and the live query counts over HTTP.
import hashlib
import json
import os
import shutil
import socket
import sqlite3
import subprocess
import sys
import tempfile
import time
import unittest
import urllib.error
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(os.path.dirname(HERE), "src")


def free_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    p = s.getsockname()[1]
    s.close()
    return p


class Server(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.dir = tempfile.mkdtemp()
        base = cls.dir
        for d in ("www", "conf", "auth", "spool", "audit", "tls", "backups"):
            os.makedirs(os.path.join(base, d))
        for f in os.listdir(os.path.join(SRC, "www")):
            shutil.copy(os.path.join(SRC, "www", f), os.path.join(base, "www", f))
        open(os.path.join(base, "www", "info.json"), "w").write('{"ip": "127.0.0.1"}')
        cls.port = free_port()
        json.dump({"pis": [{"name": "one", "role": "Master", "ip": "127.0.0.1"}, {"name": "two", "role": "Backup", "ip": ""}],
                   "shared_ip": "", "port": cls.port, "https": False, "hot": 70, "alert": 80},
                  open(os.path.join(base, "conf", "config.json"), "w"))
        # the PIN of an earlier version, which must become the admin password
        salt = "ab" * 8
        open(os.path.join(base, "auth", "token"), "w").write(salt + ":" + hashlib.sha256((salt + "oldpin1").encode()).hexdigest())
        # a small query database laid out like Pi-hole's
        db = os.path.join(base, "ftl.db")
        c = sqlite3.connect(db)
        c.executescript("""create table query_storage(id integer primary key, timestamp int, type int, status int, domain int, client int);
            create table domain_by_id(id integer primary key, domain text); create table client_by_id(id integer primary key, ip text, name text);
            create view queries as select q.id, q.timestamp, q.type, q.status, d.domain domain, cl.ip client from query_storage q
              join domain_by_id d on d.id = q.domain join client_by_id cl on cl.id = q.client;
            create table network_addresses(network_id int, ip text, name text);
            insert into domain_by_id values (1, 'blocked.example'), (2, 'fine.example');
            insert into client_by_id values (1, '192.168.2.148', null);""")
        now = int(time.time())
        c.executemany("insert into query_storage(timestamp, type, status, domain, client) values (?, 1, ?, ?, 1)",
                      [(now - i * 60, 1 if i % 3 == 0 else 2, 1 if i % 3 == 0 else 2) for i in range(300)])
        c.commit()
        c.close()
        open(os.path.join(base, "ftl_db"), "w").write(db)
        # the blocklist database next to it, laid out like Pi-hole 6's
        g = sqlite3.connect(os.path.join(base, "gravity.db"))
        g.executescript("""create table adlist(id integer primary key, address text, enabled int, type int default 0);
            create table gravity(domain text, adlist_id int); create table antigravity(domain text, adlist_id int);
            create table domainlist(id integer primary key, type int, domain text, enabled int);
            create table info(property text, value text);
            insert into adlist values (1, 'https://lists.example/ads.txt', 1, 0), (2, 'https://lists.example/allow.txt', 1, 1);
            insert into gravity values ('ads.example', 1); insert into antigravity values ('cdn.example', 2);
            insert into domainlist values (1, 1, 'ads.example', 1), (2, 3, '(\\.|^)tracker\\.example$', 1);
            insert into info values ('updated', '1700000000');""")
        g.commit()
        g.close()
        # dig as Pi-hole answers it: a blocked name gets 0.0.0.0
        cls.bin = os.path.join(base, "bin")
        os.makedirs(cls.bin)
        open(os.path.join(cls.bin, "dig"), "w").write("""#!/bin/sh
for a; do n=$a; done
[ "$n" = A ] && for a; do case $a in @*|+*|A) ;; *) n=$a ;; esac; done
echo ";; ->>HEADER<<- opcode: QUERY, status: NOERROR, id: 1"
if [ "$n" = ads.example ]; then echo "ads.example.		2	IN	A	0.0.0.0"; else echo "$n.		300	IN	A	93.184.216.34"; fi
echo ";; Query time: 3 msec"
""")
        os.chmod(os.path.join(cls.bin, "dig"), 0o755)
        env = dict(os.environ, DPW_WWW=os.path.join(base, "www"), DPW_BASE=base, DPW_LIB=os.path.join(SRC, "bin"),
                   PATH=os.path.join(base, "bin") + os.pathsep + os.environ.get("PATH", ""))
        cls.proc = subprocess.Popen([sys.executable, os.path.join(SRC, "bin", "server.py")], env=env,
                                    stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
        for _ in range(50):
            try:
                socket.create_connection(("127.0.0.1", cls.port), 0.2).close()
                break
            except OSError:
                time.sleep(0.1)

    @classmethod
    def tearDownClass(cls):
        cls.proc.terminate()
        cls.proc.wait()
        shutil.rmtree(cls.dir)

    def call(self, path, body=None, token=None, method=None):
        req = urllib.request.Request(f"http://127.0.0.1:{self.port}{path}", method=method or ("POST" if body is not None else "GET"),
                                     data=json.dumps(body).encode() if body is not None else None,
                                     headers=dict({"Content-Type": "application/json"}, **({"Authorization": "Bearer " + token} if token else {})))
        try:
            with urllib.request.urlopen(req, timeout=10) as r:
                raw = r.read()
                return r.status, (json.loads(raw) if r.headers.get("Content-Type", "").startswith("application/json") else raw), r.headers
        except urllib.error.HTTPError as e:
            raw = e.read()
            try:
                return e.code, json.loads(raw), e.headers
            except ValueError:
                return e.code, raw, e.headers

    def signin(self, user, pw):
        code, b, _ = self.call("/api/login", {"user": user, "password": pw})
        self.assertEqual(code, 200, b)
        return b["token"]

    def test_1_pin_becomes_admin_and_roles(self):
        tok = self.signin("admin", "oldpin1")
        code, b, _ = self.call("/api/me", token=tok)
        self.assertEqual((b["user"], b["role"]), ("admin", "admin"))
        self.assertEqual(self.call("/api/users", {"op": "set", "name": "olga", "role": "operator", "password": "Op-Pass-2026"}, tok)[0], 200)
        self.assertEqual(self.call("/api/users", {"op": "set", "name": "vera", "role": "viewer", "password": "View-Pass-2026"}, tok)[0], 200)
        op, vw = self.signin("olga", "Op-Pass-2026"), self.signin("vera", "View-Pass-2026")
        # a viewer may not run tasks, an operator may not change settings or users
        self.assertEqual(self.call("/api/gravity", {}, vw)[0], 403)
        self.assertEqual(self.call("/api/gravity", {}, op)[0], 202)
        self.assertEqual(self.call("/api/users", {"op": "delete", "name": "vera"}, op)[0], 403)
        self.assertEqual(self.call("/api/audit", token=op)[0], 403)
        self.assertEqual(self.call("/api/gravity", {})[0], 401)
        self.assertEqual(self.call("/api/pin", {"new": "x"})[0], 410)

    def test_2_lockout(self):
        for _ in range(5):
            code, _, _ = self.call("/api/login", {"user": "vera", "password": "wrong-one"})
        self.assertEqual(code, 429)
        self.assertEqual(self.call("/api/login", {"user": "vera", "password": "View-Pass-2026"})[0], 429)
        tok = self.signin("admin", "oldpin1")
        self.assertEqual(self.call("/api/unlock", {}, tok)[0], 200)
        self.signin("vera", "View-Pass-2026")

    def test_3_audit_chain_and_export(self):
        tok = self.signin("admin", "oldpin1")
        code, b, _ = self.call("/api/audit", token=tok)
        self.assertEqual(code, 200)
        self.assertTrue(b["verify"]["ok"], b["verify"])
        events = {(e["event"], e["result"]) for e in b["entries"]}
        for want in [("login", "ok"), ("login", "failed"), ("login", "locked"), ("user.set", "ok"), ("task.request", "queued"), ("lockout.clear", "ok")]:
            self.assertIn(want, events)
        code, csv, h = self.call("/api/audit.csv", token=tok)
        self.assertEqual(code, 200)
        self.assertIn(b"seq,ts,time,host,user", csv)

    def test_4_headers_and_view_lock(self):
        code, _, h = self.call("/index.html")
        self.assertEqual(code, 200)
        self.assertIn("script-src 'self' 'sha256-", h["Content-Security-Policy"])
        self.assertEqual(h["X-Frame-Options"], "DENY")
        self.assertEqual(self.call("/info.json")[0], 200)
        tok = self.signin("admin", "oldpin1")
        cfg = self.call("/api/config")[1]
        cfg = {k: cfg[k] for k in ("pis", "shared_ip", "port", "https", "hot", "alert")}
        cfg["login_to_view"] = True
        self.assertEqual(self.call("/api/config", cfg, tok)[0], 200)
        self.assertEqual(self.call("/info.json")[0], 401)
        self.assertEqual(self.call("/api/stats")[0], 401)
        self.assertEqual(self.call("/index.html")[0], 200)
        # the translations load before anyone signs in, so the sign in box is in the chosen language too
        code, body, h = self.call("/i18n.js")
        self.assertEqual(code, 200)
        self.assertIn("javascript", h["Content-Type"])
        self.assertIn(b"I18N_DATA", body)
        self.assertEqual(self.call("/info.json", token=tok)[0], 200)
        cfg["login_to_view"] = False
        self.assertEqual(self.call("/api/config", cfg, tok)[0], 200)

    def test_5_stats(self):
        code, b, _ = self.call("/api/stats?from=%d&to=%d" % (time.time() - 86400, time.time()))
        self.assertEqual(code, 200)
        self.assertEqual(b["total"], 300)
        self.assertEqual(b["blocked"], 100)
        self.assertEqual(b["top_blocked"][0], ["blocked.example", 100])

    def test_6_settings_history_and_rollback(self):
        tok = self.signin("admin", "oldpin1")
        cfg = self.call("/api/config")[1]
        cfg = {k: cfg[k] for k in ("pis", "shared_ip", "port", "https", "hot", "alert")}
        cfg["hot"] = 66
        self.assertEqual(self.call("/api/config", cfg, tok)[0], 200)
        cfg["hot"] = 61
        self.assertEqual(self.call("/api/config", cfg, tok)[0], 200)
        v = self.call("/api/settings/history", token=tok)[1]["versions"]
        self.assertGreaterEqual(len(v), 2)
        older = [x for x in v if self.call("/api/settings/version?id=" + x["id"], token=tok)[1]["config"]["hot"] == 66][0]
        self.assertEqual(self.call("/api/settings/rollback", {"id": older["id"]}, tok)[0], 200)
        self.assertEqual(self.call("/api/config")[1]["hot"], 66)
        exp = self.call("/api/settings", token=tok)[1]
        exp["config"]["hot"] = 64
        code, b, _ = self.call("/api/settings/import", {"bundle": exp}, tok)
        self.assertEqual(code, 200, b)
        self.assertEqual(self.call("/api/config")[1]["hot"], 64)
        self.assertEqual(self.call("/api/settings/import", {"bundle": {"config": {}}}, tok)[0], 400)
        self.assertEqual(self.call("/metrics")[0], 200)


    def test_7_sites_decide_who_covers(self):
        tok = self.signin("admin", "oldpin1")
        spool = os.path.join(self.dir, "spool")
        for n in os.listdir(spool):
            os.remove(os.path.join(spool, n))
        cfg = self.call("/api/config")[1]
        keep = {k: cfg[k] for k in ("port", "https", "hot", "alert")}
        alone = dict(keep, pis=[{"name": "one", "ip": "127.0.0.1", "site": "Lab"}, {"name": "two", "ip": "127.0.0.2", "site": "Home"},
                                {"name": "three", "ip": "fd00::3", "site": "Home"}],
                     sites=[{"name": "Lab", "shared_ip": ""}, {"name": "Home", "shared_ip": "fd00::53"}])
        self.assertEqual(self.call("/api/config", alone, tok)[0], 200)
        got = self.call("/api/config")[1]
        self.assertEqual([x["name"] for x in got["sites"]], ["Lab", "Home"])
        self.assertEqual(got["pis"][2]["ip"], "fd00::3")
        # alone at its site: a task that interrupts DNS is refused, whatever address the page sends
        code, b, _ = self.call("/api/action", {"action": "reboot", "peer": "127.0.0.2"}, tok)
        self.assertEqual(code, 400, b)
        self.assertIn("No other Pi at this site", b["error"])
        with_mates = dict(alone, pis=[dict(p, site="Home") for p in alone["pis"]], sites=[{"name": "Home", "shared_ip": "fd00::53"}])
        self.assertEqual(self.call("/api/config", with_mates, tok)[0], 200)
        code, b, _ = self.call("/api/action", {"action": "reboot", "peer": "6.6.6.6"}, tok)
        self.assertEqual(code, 202, b)
        req = json.load(open(os.path.join(spool, "action.request")))
        self.assertEqual(req["peer"], "127.0.0.2,fd00::3", "the covering Pis come from the settings, not the page")
        self.assertEqual(req["shared_ip"], "fd00::53")
        os.remove(os.path.join(spool, "action.request"))
        # the page may connect to every Pi, IPv6 ones in brackets
        self.assertIn("http://[fd00::3]:", self.call("/index.html")[2]["Content-Security-Policy"])
        self.assertEqual(self.call("/api/config", dict(with_mates, pis=with_mates["pis"][:1] * 2), tok)[0], 400, "the same Pi twice")


    def test_8_lookup_and_rules(self):
        code, b, _ = self.call("/api/lookup?name=ads.example")
        self.assertEqual(code, 200, b)
        self.assertTrue(b["blocked"])
        self.assertEqual(b["lists"], [{"list": "https://lists.example/ads.txt", "kind": "block", "on": True}])
        self.assertIn({"kind": "deny", "rule": "ads.example", "on": True}, b["rules"])
        b = self.call("/api/lookup?name=www.tracker.example")[1]
        self.assertEqual([r["kind"] for r in b["rules"]], ["deny regex"], "regex rules are matched too")
        self.assertFalse(b["blocked"])
        b = self.call("/api/lookup?name=cdn.example")[1]
        self.assertEqual(b["lists"][0]["kind"], "allow", "subscribed allowlists")
        self.assertEqual(self.call("/api/lookup?name=bad%20name%3Brm")[0], 400)
        tok = self.signin("admin", "oldpin1")
        spool = os.path.join(self.dir, "spool")
        for n in os.listdir(spool):
            os.remove(os.path.join(spool, n))
        self.assertEqual(self.call("/api/action", {"action": "domain-rule", "domain": "evil.example;reboot", "op": "deny"}, tok)[0], 400)
        self.assertEqual(self.call("/api/action", {"action": "domain-rule", "domain": "ads.example", "op": "wipe"}, tok)[0], 400)
        cfg = self.call("/api/config")[1]
        alone = {k: cfg[k] for k in ("port", "https", "hot", "alert")}
        alone.update(pis=[{"name": "one", "ip": "127.0.0.1", "site": "Lab"}], sites=[{"name": "Lab", "shared_ip": ""}])
        self.assertEqual(self.call("/api/config", alone, tok)[0], 200)
        code, b, _ = self.call("/api/action", {"action": "domain-rule", "domain": "Ads.Example.", "op": "allow"}, tok)
        self.assertEqual(code, 202, "a rule does not interrupt DNS, so a Pi alone at its site may change it")
        req = json.load(open(os.path.join(spool, "action.request")))
        self.assertEqual((req["domain"], req["op"]), ("ads.example", "allow"))
        os.remove(os.path.join(spool, "action.request"))


    def test_9_central_view_and_threats(self):
        tok = self.signin("admin", "oldpin1")
        self.assertEqual(self.call("/api/summary")[0], 401)
        code, b, _ = self.call("/api/integrations", {"op": "fleet-token"}, tok)
        self.assertEqual(code, 200, b)
        ftok = b["token"]
        code, su, _ = self.call("/api/summary", token=ftok)
        self.assertEqual(code, 200, su)
        self.assertEqual(su["pis"][0]["name"], "one")
        self.assertIn("queries_24h", su)
        self.assertEqual(self.call("/api/summary", token="0" * 48)[0], 401)
        # the token reads the summary only, nothing else
        self.assertEqual(self.call("/api/users", token=ftok)[0], 401)
        # this installation watches itself as if it were elsewhere
        bad = self.call("/api/fleet", {"list": [{"name": "Home", "url": "ftp://x", "token": ftok}]}, tok)
        self.assertEqual(bad[0], 400)
        code, b, _ = self.call("/api/fleet", {"list": [{"name": "Home", "url": f"http://127.0.0.1:{self.port}", "token": ftok}]}, tok)
        self.assertEqual(code, 200, b)
        self.assertEqual(b["list"][0]["token"], "********")
        code, b, _ = self.call("/api/fleet?now=1", token=tok)
        self.assertEqual(code, 200, b)
        self.assertTrue(b["items"][0]["ok"], b)
        self.assertEqual(b["items"][0]["summary"]["pis"][0]["name"], "one")
        # saving again with the masked token keeps it
        self.assertEqual(self.call("/api/fleet", {"list": [{"name": "Home", "url": f"http://127.0.0.1:{self.port}", "token": "********"}]}, tok)[0], 200)
        self.assertTrue(self.call("/api/fleet?now=1", token=tok)[1]["items"][0]["ok"])
        # suspicious traffic: the small test database has nothing, and the ignore list is admin only
        code, b, _ = self.call("/api/threats")
        self.assertEqual(code, 200, b)
        self.assertEqual(b["items"], [])
        code, b, _ = self.call("/api/threats", {"op": "ignore", "domain": "example.org"}, tok)
        self.assertEqual(b["ignore"], ["example.org"])
        self.assertEqual(self.call("/api/threats", {"op": "ignore", "domain": "bad name"}, tok)[0], 400)

    def test_9b_mqtt_and_heartbeat_settings(self):
        tok = self.signin("admin", "oldpin1")
        code, b, _ = self.call("/api/integrations", {"syslog": {}, "mqtt": {"on": True, "host": "127.0.0.1", "port": 1, "password": "pw"},
                                                     "heartbeat": {"on": True, "url": "https://hc-ping.com/abc"}}, tok)
        self.assertEqual(code, 200, b)
        b = self.call("/api/integrations", token=tok)[1]
        self.assertEqual(b["mqtt"]["password"], "********")
        self.assertTrue(b["heartbeat"]["on"])
        code, b, _ = self.call("/api/integrations", {"op": "mqtt-test", "mqtt": {"host": "127.0.0.1", "port": 1}}, tok)
        self.assertFalse(b["ok"])
        self.assertEqual(self.call("/api/integrations", {"syslog": {}, "heartbeat": {"on": True, "url": "javascript:x"}}, tok)[0], 400)


    def test_9c_lets_encrypt_settings(self):
        tok = self.signin("admin", "oldpin1")
        code, b, _ = self.call("/api/acme", {"token": "x" * 40, "agree": True}, tok)
        self.assertEqual(code, 400)
        self.assertIn("DNS name", b["error"])
        self.assertFalse(os.path.exists(os.path.join(self.dir, "conf", "acme.json")))

    def test_9d_security_page(self):
        import io
        import zipfile
        tok = self.signin("admin", "oldpin1")
        self.assertEqual(self.call("/api/security")[0], 401)
        code, b, _ = self.call("/api/security", token=tok)
        self.assertEqual(code, 200, b)
        self.assertEqual(b["pair"], "")
        self.assertEqual(b["settings"]["bypass_hours"], 12)
        code, b, _ = self.call("/api/security", {"op": "settings", "settings": {"canaries": ["backup-nas.home"], "trusted_dns": ["fd00::250"]}}, tok)
        self.assertEqual(code, 200, b)
        self.assertEqual(self.call("/api/security", {"op": "settings", "settings": {"canaries": ["two words"]}}, tok)[0], 400)
        # the pair key: read on one Pi, set on the others, and then the device view opens to it and to nothing else
        self.assertEqual(self.call("/api/pair/view", token="0" * 64)[0], 401)
        key = self.call("/api/security", {"op": "pair-get"}, tok)[1]["key"]
        code, v, _ = self.call("/api/pair/view", token=key)
        self.assertEqual(code, 200, v)
        self.assertIn("devices", v)
        self.assertEqual(self.call("/api/users", token=key)[0], 401)
        self.assertEqual(self.call("/api/security", {"op": "pair-set", "key": "short"}, tok)[0], 400)
        self.assertEqual(len(self.call("/api/security", token=tok)[1]["pair"]), 8)
        # quarantine refuses a Pi, and queues a real device
        code, b, _ = self.call("/api/action", {"action": "quarantine", "op": "add", "ip": "127.0.0.1"}, tok)
        self.assertEqual(code, 400, b)
        code, b, _ = self.call("/api/action", {"action": "quarantine", "op": "add", "ip": "192.168.2.148"}, tok)
        self.assertEqual(code, 202, b)
        req = json.load(open(os.path.join(self.dir, "spool", "action.request")))
        self.assertEqual((req["op"], req["client"]), ("q-add", "192.168.2.148"))
        os.remove(os.path.join(self.dir, "spool", "action.request"))
        self.assertEqual(self.call("/api/action", {"action": "blocklists", "op": "add", "list": "https://evil"}, tok)[0], 400)
        # the scan needs the ownership box and private ranges
        self.assertEqual(self.call("/api/action", {"action": "lan-scan"}, tok)[0], 400)
        self.assertEqual(self.call("/api/scan", {"targets": ["192.168.2.0/24"]}, tok)[0], 400)
        self.assertEqual(self.call("/api/scan", {"targets": ["8.8.8.0/24"], "consent": True}, tok)[0], 400)
        code, b, _ = self.call("/api/scan", {"targets": ["192.168.2.0/24"], "consent": True, "vulners": True}, tok)
        self.assertEqual(code, 200, b)
        conf = json.load(open(os.path.join(self.dir, "conf", "scan.json")))
        self.assertEqual(conf["consent"]["user"], "admin")
        self.assertIn("127.0.0.1", conf["pis"])
        # evidence: the zip holds the queries, and its fingerprint is in the audit trail
        now = int(time.time())
        code, raw, h = self.call("/api/evidence", {"ip": "192.168.2.148", "from": now - 86400, "to": now + 60}, tok)
        self.assertEqual(code, 200, raw)
        z = zipfile.ZipFile(io.BytesIO(raw))
        man = json.loads(z.read("manifest.json"))
        data = z.read("queries.csv")
        self.assertEqual(man["rows"], 300)
        self.assertEqual(hashlib.sha256(data).hexdigest(), man["sha256"])
        self.assertEqual(h["X-Evidence-SHA256"], man["sha256"])
        audit = self.call(f"/api/audit?from={now - 60}&to={now + 120}", token=tok)[1]["entries"]
        self.assertTrue(any(e["event"] == "evidence.export" and man["sha256"] in e["detail"] for e in audit))
        self.assertEqual(self.call("/api/evidence", {"ip": "192.168.2.148", "from": now - 40 * 86400, "to": now}, tok)[0], 400)
        # reputation without keys answers which keys are missing, and SIEM settings keep the token secret
        code, b, _ = self.call("/api/reputation?name=example.com", token=tok)
        self.assertEqual((code, b["keys"]), (200, {"abusech": False, "virustotal": False}))
        code, b, _ = self.call("/api/integrations", {"syslog": {}, "siem": {"format": "cef", "hec": {"on": True, "url": "https://splunk:8088",
                                                     "token": "11111111-2222-3333-4444-555555555555"}}}, tok)
        self.assertEqual(code, 200, b)
        b = self.call("/api/integrations", token=tok)[1]
        self.assertEqual((b["siem"]["format"], b["siem"]["hec"]["token"], b["siem"]["hec"]["token_set"]), ("cef", "", True))
        self.assertEqual(self.call("/api/integrations", {"syslog": {}, "siem": {"hec": {"url": "ftp://x"}}}, tok)[0], 400)


if __name__ == "__main__":
    unittest.main()
