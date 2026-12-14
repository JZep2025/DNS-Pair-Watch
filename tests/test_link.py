# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos. MIT licence.
# The link API for ResSec Control (version 35): link tokens, their scopes, expiry, source addresses, withdrawal and
# rate limit, and every endpoint of /api/link/v1 with its errors, against the real web service over HTTPS.
import hashlib
import http.client
import io
import json
import os
import shutil
import socket
import ssl
import subprocess
import sys
import tempfile
import time
import unittest
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(os.path.dirname(HERE), "src")
sys.path.insert(0, os.path.join(SRC, "bin"))

MAC = "3a:1f:00:12:ab:cd"


def free_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    p = s.getsockname()[1]
    s.close()
    return p


def make_base(https):
    base = tempfile.mkdtemp()
    for d in ("www", "conf", "auth", "spool", "audit", "tls", "backups", "findings"):
        os.makedirs(os.path.join(base, d))
    for f in os.listdir(os.path.join(SRC, "www")):
        shutil.copy(os.path.join(SRC, "www", f), os.path.join(base, "www", f))
    open(os.path.join(base, "www", "info.json"), "w").write('{"ip": "127.0.0.1"}')
    json.dump({"version": "35", "date": "2026-12-14"}, open(os.path.join(base, "www", "version.json"), "w"))
    port = free_port()
    json.dump({"pis": [{"name": "pi-master", "role": "Master", "ip": "127.0.0.1"}, {"name": "pi-backup", "role": "Backup", "ip": ""}],
               "shared_ip": "", "port": port, "https": https, "hot": 70, "alert": 80}, open(os.path.join(base, "conf", "config.json"), "w"))
    salt = "ab" * 8
    open(os.path.join(base, "auth", "token"), "w").write(salt + ":" + hashlib.sha256((salt + "oldpin1").encode()).hexdigest())
    subprocess.run(["openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1", "-nodes", "-days", "30",
                    "-subj", "/CN=pi-master", "-addext", "subjectAltName=IP:127.0.0.1",
                    "-keyout", os.path.join(base, "tls", "key.pem"), "-out", os.path.join(base, "tls", "cert.pem")],
                   check=True, capture_output=True)
    # Pi-hole's query and network tables, as far as this touches them
    import sqlite3
    db = os.path.join(base, "ftl.db")
    c = sqlite3.connect(db)
    c.executescript("""create table query_storage(id integer primary key, timestamp int, type int, status int, domain int, client int);
        create table domain_by_id(id integer primary key, domain text); create table client_by_id(id integer primary key, ip text, name text);
        create view queries as select q.id, q.timestamp, q.type, q.status, d.domain domain, cl.ip client from query_storage q
          join domain_by_id d on d.id = q.domain join client_by_id cl on cl.id = q.client;
        create table network(id integer primary key, hwaddr text, firstSeen int, lastQuery int, numQueries int, macVendor text);
        create table network_addresses(network_id int, ip text, name text, lastSeen int);
        insert into domain_by_id values (1, 'fine.example'), (2, 'honey.lan');
        insert into client_by_id values (1, '192.168.2.41', null), (2, 'fd00::41', null);""")
    now = int(time.time())
    c.execute("insert into network values (1, ?, ?, ?, 4210, 'Apple')", (MAC, now - 10 * 86400, now - 100))
    c.executemany("insert into network_addresses values (1, ?, 'studio-mac.lan', ?)", [("192.168.2.41", now), ("fd00::41", now)])
    c.executemany("insert into query_storage(timestamp, type, status, domain, client) values (?, 1, 2, 1, ?)",
                  [(now - i * 60, 1 if i % 2 else 2) for i in range(120)])
    c.commit()
    c.close()
    open(os.path.join(base, "ftl_db"), "w").write(db)
    # what the Pi watch found: Pi-hole's devices, the sweep, the neighbour tables and a DHCP lease
    json.dump({"ts": now, "events": [], "net": {"gateway": "192.168.2.1"},
               "devices": {MAC: {"first": now - 10 * 86400, "last_query": now - 100, "queries": 4210, "vendor": "Apple",
                                 "ips": ["192.168.2.41", "fd00::41"], "name": "studio-mac.lan"},
                           "02:00:00:00:00:02": {"first": now - 3600, "last_query": now - 60, "queries": 5, "vendor": "", "ips": ["192.168.2.42"], "name": ""}},
               "present": {MAC: {"ip": "192.168.2.41", "first": now - 9 * 86400, "last": now - 60, "sweeps": 50}},
               "neigh": {"02:00:00:00:00:03": ["192.168.2.43"]},
               "leases": {"02:00:00:00:00:04": {"ip": "192.168.2.44", "name": "printer", "expires": now + 3600}}},
              open(os.path.join(base, "guard.json"), "w"))
    return base, port


def start(base, port):
    env = dict(os.environ, DPW_WWW=os.path.join(base, "www"), DPW_BASE=base, DPW_LIB=os.path.join(SRC, "bin"))
    proc = subprocess.Popen([sys.executable, os.path.join(SRC, "bin", "server.py")], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
    for _ in range(80):
        try:
            socket.create_connection(("127.0.0.1", port), 0.2).close()
            break
        except OSError:
            time.sleep(0.1)
    time.sleep(0.3)
    return proc


class Tokens(unittest.TestCase):
    """dpw_link on its own: making, keeping only the hash, finding, sources, the limiter, names and the findings cursor."""

    def setUp(self):
        self.dir = tempfile.mkdtemp()
        import importlib
        os.environ["DPW_BASE"] = self.dir
        import dpw_link
        self.L = importlib.reload(dpw_link)

    def tearDown(self):
        shutil.rmtree(self.dir)

    def test_token_kept_as_hash_only(self):
        tok, tid, rec = self.L.create("ResSec on NAS", ["read", "quarantine"], None, ["192.168.2.10", "10.0.0.0/8"], "admin")
        self.assertRegex(tok, r"^dpwl_[A-Za-z0-9_-]{40}$")
        raw = open(self.L.TOKENS).read()
        self.assertNotIn(tok, raw)
        self.assertNotIn(tok[5:], raw)
        self.assertEqual(rec["hash"], hashlib.sha256(tok.encode()).hexdigest())
        self.assertEqual(oct(os.stat(self.L.TOKENS).st_mode & 0o777), "0o600")
        self.assertEqual(self.L.find(tok)[0], tid)
        self.assertEqual(self.L.find(tok[:-1] + ("A" if tok[-1] != "A" else "B")), (None, None))
        self.assertEqual(self.L.find("dpwl_short"), (None, None))
        self.assertTrue(self.L.source_ok(rec, "192.168.2.10"))
        self.assertTrue(self.L.source_ok(rec, "10.1.2.3"))
        self.assertFalse(self.L.source_ok(rec, "192.168.2.11"))
        self.assertNotIn("hash", self.L.listing()[0])
        with self.assertRaises(ValueError):
            self.L.create("resSEC on nas", ["read"], None, [], "admin")       # names are unique, whatever the case
        for bad in ([], ["write"], "read"):
            with self.assertRaises(ValueError):
                self.L.create("other", bad, None, [], "admin")
        with self.assertRaises(ValueError):
            self.L.create("other", ["read"], int(time.time()) - 5, [], "admin")
        with self.assertRaises(ValueError):
            self.L.create("other", ["read"], None, ["not a network"], "admin")
        with self.assertRaises(ValueError):
            self.L.create("bad\nname", ["read"], None, [], "admin")
        # copied to another Pi: the same id and fingerprint, so the same token works there
        exp = self.L.export(tid)
        self.assertTrue(self.L.withdraw(tid))
        self.assertEqual(self.L.find(tok), (None, None))
        self.L.import_token(exp)
        self.assertEqual(self.L.find(tok)[0], tid)
        with self.assertRaises(ValueError):
            self.L.import_token(dict(exp, hash="zz"))

    def test_limiter(self):
        lim = self.L.Limiter(per=60)
        t0 = 1000.0
        self.assertTrue(all(lim.hit("a", t0 + i * 0.1) for i in range(60)))
        self.assertFalse(lim.hit("a", t0 + 7))
        self.assertTrue(lim.blocked("a", t0 + 7))
        self.assertTrue(lim.hit("b", t0 + 7))
        self.assertTrue(lim.hit("a", t0 + 61))

    def test_names_and_allow_entries(self):
        good = {"devices": [{"macs": ["3A:1F:00:12:AB:CD"], "ips": ["192.168.2.41"], "name": "studio-mac", "owner": "John",
                             "platform": "macos", "managed": True, "level": "enhanced", "target_met": True}]}
        devs = self.L.clean_names(good)
        self.assertEqual(devs[0]["macs"], [MAC])
        for bad in ({"devices": "x"}, {"devices": [{"macs": ["zz"]}]}, {"devices": [{"ips": ["999.1.1.1"]}]}, {"devices": [{}]},
                    {"devices": [{"macs": [MAC], "managed": "yes"}]}, {"devices": [{"macs": [MAC], "name": "x" * 65}]}):
            with self.assertRaises(ValueError):
                self.L.clean_names(bad)
        self.assertEqual(self.L.allow_entry("*.Push.Apple.com."), "*.push.apple.com")
        self.assertEqual(self.L.allow_entry("nas.lan"), "nas.lan")
        for bad in ("*.com", "a b", "*", "**.x.com", "", 5, "x;rm"):
            self.assertIsNone(self.L.allow_entry(bad), bad)

    def test_findings_cursor(self):
        evs = [{"ts": 1000, "type": "alert", "kind": "canary", "severity": 9, "key": "canary:192.168.2.41:honey.lan:0", "text": "t",
                "ip": "192.168.2.41", "domain": "honey.lan", "mitre": ["T1018"]},
               {"ts": 1000, "type": "alert", "kind": "host", "severity": 8, "key": "host:ssh", "text": "ssh"},
               {"ts": 1001, "type": "resolved", "kind": "dns", "severity": 1, "key": "dns", "text": "back"},
               {"ts": 999, "type": "audit", "kind": "audit", "key": "login"}]
        kept = self.L.record(evs, "pi-master", now=2000)
        self.assertEqual([k["id"] for k in kept], ["f-1000-1", "f-1000-2", "f-1001-1"])
        self.assertNotIn("client_ip", kept[1], "a finding about the Pi itself names no client")
        items, nxt = self.L.read(0, 1, mac_of=lambda ip: MAC)
        self.assertEqual((len(items), items[0]["client_mac"], nxt), (1, MAC, 1000), "the next cursor stays on a second not yet read whole")
        items, nxt = self.L.read(1000, 1000)
        self.assertEqual(([x["id"] for x in items], nxt), (["f-1000-1", "f-1000-2", "f-1001-1"], 1002))
        self.assertEqual(self.L.read(5000, 10), ([], 5000))
        # an older finding arriving late is not put behind the cursor
        self.assertEqual(self.L.record([{"ts": 900, "type": "info", "kind": "x", "key": "x", "text": "late"}], "pi-master", now=2000)[0]["ts"], 1001)
        self.L._prune(1001 + 36 * 86400)
        self.assertEqual(self.L.read(0, 10)[0], [])


class LinkApi(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.dir, cls.port = make_base(True)
        cls.proc = start(cls.dir, cls.port)
        cls.ctx = ssl.create_default_context()
        cls.ctx.check_hostname, cls.ctx.verify_mode = False, ssl.CERT_NONE
        cls.admin = cls.call(cls, "/api/login", {"user": "admin", "password": "oldpin1"})[1]["token"]

    @classmethod
    def tearDownClass(cls):
        cls.proc.terminate()
        cls.proc.wait()
        shutil.rmtree(cls.dir)

    def call(self, path, body=None, token=None, method=None, raw=None):
        con = http.client.HTTPSConnection("127.0.0.1", self.port, context=self.ctx, timeout=20)
        data = raw if raw is not None else (json.dumps(body).encode() if body is not None else None)
        h = {"Content-Type": "application/json"}
        if token:
            h["Authorization"] = "Bearer " + token
        con.request(method or ("POST" if data is not None else "GET"), path, body=data, headers=h)
        r = con.getresponse()
        out = r.read()
        con.close()
        try:
            return r.status, (json.loads(out) if r.getheader("Content-Type", "").startswith("application/json") else out), r
        except ValueError:
            return r.status, out, r

    def make(self, name, scopes=("read", "names", "evidence", "quarantine"), sources=("127.0.0.1",), expires=None):
        code, b, _ = self.call("/api/security", {"op": "link-create", "name": name, "scopes": list(scopes), "sources": list(sources),
                                                 "expires": expires}, self.admin)
        self.assertEqual(code, 200, b)
        return b["token"], b["id"]

    def audit(self):
        return [json.loads(x) for x in open(os.path.join(self.dir, "audit", "audit.jsonl"))]

    def test_1_tokens_open_only_the_link_api(self):
        tok, tid = self.make("ResSec on NAS")
        code, b, _ = self.call("/api/link/v1/info", token=tok)
        self.assertEqual(code, 200, b)
        self.assertEqual(b, {"product": "DNS Pair Watch", "version": "35", "pi": "pi-master", "api": 1,
                             "scopes": ["read", "names", "evidence", "quarantine"], "token": "ResSec on NAS"})
        self.assertEqual(self.call("/api/link/v1/info")[0], 401)
        self.assertEqual(self.call("/api/link/v1/info", token="dpwl_" + "x" * 40)[0], 401)
        self.assertEqual(self.call("/api/link/v1/info", token=self.admin)[0], 401, "a session never opens the link API")
        for p in ("/api/security", "/api/users", "/api/audit", "/api/integrations", "/api/backup-targets"):
            self.assertEqual(self.call(p, token=tok)[0], 401, p)
        self.assertEqual(self.call("/api/me", token=tok)[1]["user"], None, "not signed in")
        self.assertEqual(self.call("/api/action", {"action": "backup"}, tok)[0], 401)
        self.assertEqual(self.call("/api/link/v1/nothing", token=tok)[0], 404)
        self.assertEqual(self.call("/api/link/v1/names", token=tok)[0], 404, "GET on a POST path")
        self.assertEqual(self.call("/api/link/v2/info", token=tok)[0], 404)
        # the Security page lists it without its secret, with the certificate's fingerprint
        b = self.call("/api/security", token=self.admin)[1]["link"]
        self.assertTrue(b["https"])
        der = ssl.PEM_cert_to_DER_cert(open(os.path.join(self.dir, "tls", "cert.pem")).read())
        self.assertEqual(b["fingerprint"], hashlib.sha256(der).hexdigest())
        self.assertRegex(b["fingerprint"], r"^[0-9a-f]{64}$")
        self.assertTrue(any(t["name"] == "ResSec on NAS" and "hash" not in t for t in b["tokens"]))
        self.assertNotIn(tok, json.dumps(b))
        ev = self.audit()
        self.assertTrue(any(e["event"] == "link.token" and e["target"] == "ResSec on NAS" and e["detail"].startswith("made") for e in ev))
        self.assertTrue(any(e["event"] == "link.auth" and e["result"] == "failed" for e in ev))

    def test_2_scopes_sources_expiry_withdrawal(self):
        tok, tid = self.make("read only", scopes=("read",))
        self.assertEqual(self.call("/api/link/v1/devices", token=tok)[0], 200)
        code, b, _ = self.call("/api/link/v1/names", {"devices": []}, tok)
        self.assertEqual((code, b["error"]), (403, "This link token does not have the names scope"))
        self.assertEqual(self.call("/api/link/v1/quarantine", {"op": "add", "client": MAC}, tok)[0], 403)
        self.assertEqual(self.call("/api/link/v1/evidence?client=192.168.2.41&from=1&to=2", token=tok)[0], 403)
        tok2, _ = self.make("from elsewhere", sources=("10.9.9.0/24",))
        code, b, _ = self.call("/api/link/v1/info", token=tok2)
        self.assertEqual(code, 403, b)
        self.assertIn("127.0.0.1", b["error"])
        tok3, tid3 = self.make("short lived", expires=int(time.time()) + 3600)
        self.assertEqual(self.call("/api/link/v1/info", token=tok3)[0], 200)
        p = os.path.join(self.dir, "auth", "link_tokens.json")
        t = json.load(open(p))
        t[tid3]["expires"] = int(time.time()) - 1
        json.dump(t, open(p, "w"))
        self.assertEqual(self.call("/api/link/v1/info", token=tok3)[1]["error"], "This link token has expired")
        self.assertEqual(self.call("/api/security", {"op": "link-withdraw", "id": tid}, self.admin)[0], 200)
        self.assertEqual(self.call("/api/link/v1/info", token=tok)[0], 401)
        self.assertEqual(self.call("/api/security", {"op": "link-withdraw", "id": tid}, self.admin)[0], 404)
        ev = self.audit()
        self.assertTrue(any(e["event"] == "link.auth" and e["target"] == "from elsewhere" for e in ev))
        self.assertTrue(any(e["event"] == "link.auth" and e["target"] == "short lived" and "expired" in e["detail"] for e in ev))
        self.assertTrue(any(e["event"] == "link.token" and e["target"] == "read only" and e["detail"] == "withdrawn" for e in ev))
        # copy to another Pi: export and import keep the same token working
        tok4, tid4 = self.make("copied")
        exp = self.call("/api/security", {"op": "link-export", "id": tid4}, self.admin)[1]["token"]
        self.assertNotIn(tok4, json.dumps(exp))
        self.call("/api/security", {"op": "link-withdraw", "id": tid4}, self.admin)
        self.assertEqual(self.call("/api/security", {"op": "link-import", "token": exp, "source": "pi-backup"}, self.admin)[0], 200)
        self.assertEqual(self.call("/api/link/v1/info", token=tok4)[0], 200)
        self.assertEqual(self.call("/api/security", {"op": "link-create", "name": "x", "scopes": []}, self.admin)[0], 400)
        tok5, _ = self.make("viewer cannot make tokens")
        self.assertEqual(self.call("/api/security", {"op": "link-create", "name": "y", "scopes": ["read"]}, tok5)[0], 401)

    def test_3_devices_and_names(self):
        tok, _ = self.make("devices")
        code, b, _ = self.call("/api/link/v1/devices", token=tok)
        self.assertEqual(code, 200, b)
        d = {x["mac"]: x for x in b["devices"]}
        m = d[MAC]
        self.assertEqual((m["ip"], m["ipv6"], m["name"], m["vendor"], m["state"], m["quarantined"]),
                         ("192.168.2.41", ["fd00::41"], "studio-mac.lan", "Apple", "ok", False))
        self.assertEqual(m["queries_24h"], 120)
        self.assertEqual(d["02:00:00:00:00:02"]["state"], "new")
        self.assertEqual(d["02:00:00:00:00:03"]["ip"], "192.168.2.43", "from the neighbour table")
        self.assertEqual((d["02:00:00:00:00:04"]["ip"], d["02:00:00:00:00:04"]["name"]), ("192.168.2.44", "printer"), "from the DHCP leases")
        self.assertEqual(d["02:00:00:00:00:04"]["state"], "never")
        self.assertEqual(set(m), {"mac", "ip", "ipv6", "name", "vendor", "first_seen", "last_seen", "last_query", "queries_24h", "state",
                                  "quarantined", "label"})
        names = {"devices": [{"macs": [MAC], "ips": ["192.168.2.41"], "name": "studio-mac", "owner": "John", "platform": "macos",
                              "managed": True, "level": "enhanced", "target_met": True},
                             {"macs": [], "ips": ["192.168.2.99"], "name": "nobody here"}]}
        code, b, _ = self.call("/api/link/v1/names", names, tok)
        self.assertEqual((code, b), (200, {"ok": True, "matched": 1}))
        self.assertEqual(self.call("/api/link/v1/names", {"devices": [{"macs": ["nope"]}]}, tok)[0], 400)
        self.assertEqual(self.call("/api/link/v1/names", raw=b"not json", token=tok)[0], 400)
        self.assertEqual(self.call("/api/link/v1/names", raw=b"[1,2]", token=tok)[0], 400)
        time.sleep(0)
        sec_ = self.call("/api/security", token=self.admin)[1]["ressec"]
        self.assertEqual(sec_["macs"][MAC], {"name": "studio-mac", "level": "enhanced", "managed": True, "target_met": True})
        # the cached device answer is at most 30 seconds old, so read the names on the Security page instead
        self.assertEqual(self.call("/api/threats", token=self.admin)[1]["ressec"]["ips"]["192.168.2.41"]["name"], "studio-mac")

    def test_4_body_limit(self):
        tok, _ = self.make("big")
        big = b'{"devices": [' + b'{"ips": ["192.168.2.1"]},' * 60000 + b'{"ips": ["192.168.2.1"]}]}'
        self.assertGreater(len(big), 1024 * 1024)
        try:
            code = self.call("/api/link/v1/names", raw=big, token=tok)[0]
        except (ConnectionError, ssl.SSLError):
            code = 413                  # the Pi may close before the whole body is sent
        self.assertEqual(code, 413)

    def test_5_findings(self):
        tok, _ = self.make("findings")
        import importlib
        os.environ["DPW_BASE"] = self.dir
        import dpw_link
        L = importlib.reload(dpw_link)
        now = int(time.time())
        L.record([{"ts": now - 10, "type": "alert", "kind": "canary", "severity": 9, "key": "canary:192.168.2.41:honey.lan:1",
                   "text": "Canary name honey.lan asked by 192.168.2.41", "ip": "192.168.2.41", "domain": "honey.lan", "mitre": ["T1018"]},
                  {"ts": now - 5, "type": "alert", "kind": "host", "severity": 8, "key": "host:key:j:1", "text": "pi-master: a new SSH key"}],
                 "pi-master")
        code, b, _ = self.call(f"/api/link/v1/findings?since={now - 60}&limit=10", token=tok)
        self.assertEqual(code, 200, b)
        f = b["findings"]
        self.assertEqual(len(f), 2)
        self.assertEqual((f[0]["client_ip"], f[0]["client_mac"], f[0]["domain"], f[0]["pi"]), ("192.168.2.41", MAC, "honey.lan", "pi-master"))
        self.assertEqual(set(f[0]) - {"client_ip", "client_mac", "domain"}, {"id", "ts", "type", "kind", "severity", "key", "text", "mitre", "pi"})
        self.assertNotIn("client_ip", f[1])
        self.assertEqual(b["next"], now - 4)
        self.assertEqual(self.call(f"/api/link/v1/findings?since={b['next']}", token=tok)[1]["findings"], [])
        for bad in ("since=x", "limit=0", "limit=1001", "since=-1"):
            self.assertEqual(self.call("/api/link/v1/findings?" + bad, token=tok)[0], 400, bad)

    def test_6_evidence(self):
        tok, _ = self.make("evidence")
        now = int(time.time())
        code, raw, r = self.call(f"/api/link/v1/evidence?client={MAC}&from={now - 86400}&to={now + 60}", token=tok)
        self.assertEqual(code, 200, raw)
        self.assertEqual(r.getheader("X-Evidence-SHA256"), hashlib.sha256(raw).hexdigest(), "the header carries the zip's SHA-256")
        z = zipfile.ZipFile(io.BytesIO(raw))
        man = json.loads(z.read("manifest.json"))
        self.assertEqual((man["rows"], man["device"]["mac"]), (120, MAC), "both addresses of the device")
        self.assertIn("queries.csv", z.namelist())
        ev = self.audit()
        self.assertTrue(any(e["event"] == "evidence.export" and e["user"] == "link:evidence" for e in ev))
        self.assertTrue(any(e["event"] == "link.evidence" and hashlib.sha256(raw).hexdigest() in e["detail"] for e in ev))
        for q in (f"client={MAC}&from={now - 40 * 86400}&to={now}", "client=nope&from=1&to=2", f"client={MAC}&from=x&to=2",
                  f"client={MAC}&from={now}&to={now - 1}"):
            self.assertEqual(self.call("/api/link/v1/evidence?" + q, token=tok)[0], 400, q)
        self.assertEqual(self.call(f"/api/link/v1/evidence?client=02:00:00:00:00:99&from={now - 60}&to={now}", token=tok)[0], 404)

    def test_7_quarantine(self):
        tok, _ = self.make("ResSec")
        self.call("/api/security", {"op": "settings", "settings": {"quarantine_allow": ["nas.lan"]}}, self.admin)
        spool = os.path.join(self.dir, "spool")
        body = {"op": "add", "client": MAC.upper(), "label": "studio-mac", "allow": ["*.push.apple.com", "gdmf.apple.com", "nas.lan"],
                "by": "john", "reason": "canary name asked", "ref": "alert:42"}
        code, b, _ = self.call("/api/link/v1/quarantine", body, tok)
        self.assertEqual((code, b), (202, {"ok": True, "state": "queued", "detail": "applied within 10 seconds"}))
        req = json.load(open(os.path.join(spool, "action.request")))
        self.assertEqual((req["action"], req["op"], req["client"], req["ips"]), ("quarantine", "q-add", MAC, ["192.168.2.41", "fd00::41"]))
        self.assertEqual(req["allow"], ["*.push.apple.com", "gdmf.apple.com", "nas.lan"])
        self.assertEqual((req["by"], req["reason"], req["ref"], req["via"]), ("john (ResSec)", "canary name asked", "alert:42", "ResSec"))
        # a second request while the first is still waiting goes to the queue the Pi watch works through
        code, b, _ = self.call("/api/link/v1/quarantine", dict(body, client="192.168.2.42"), tok)
        self.assertEqual((code, b["state"]), (202, "queued"))
        self.assertIn("2 minutes", b["detail"])
        q = os.listdir(os.path.join(spool, "link-q"))
        self.assertEqual(len(q), 1)
        self.assertEqual(json.load(open(os.path.join(spool, "link-q", q[0])))["client"], "02:00:00:00:00:02", "an IP address is resolved to its MAC")
        os.remove(os.path.join(spool, "action.request"))
        shutil.rmtree(os.path.join(spool, "link-q"))
        ev = self.audit()
        self.assertTrue(any(e["event"] == "link.quarantine" and e["user"] == "link:ResSec" and "alert:42" in e["detail"] and "by john (ResSec)" in e["detail"]
                            for e in ev))
        # refused: the Pi itself, the router, bad names, bad clients, bad op
        for bad, why in (({"op": "add", "client": "127.0.0.1"}, "cannot be put"), ({"op": "add", "client": "192.168.2.1"}, "cannot be put"),
                         ({"op": "add", "client": MAC, "allow": ["*.com"]}, "is not a name"), ({"op": "add", "client": MAC, "allow": "x"}, "list"),
                         ({"op": "add", "client": "nope"}, "client"), ({"op": "zap", "client": MAC}, "op"),
                         ({"op": "add", "client": MAC, "reason": "x" * 201}, "reason"), ({"op": "add", "client": MAC, "by": "a\nb"}, "by")):
            code, b, _ = self.call("/api/link/v1/quarantine", bad, tok)
            self.assertEqual(code, 400, bad)
            self.assertIn(why, b["error"])
        self.assertFalse(os.path.exists(os.path.join(spool, "action.request")))
        # what the Pi holds: listed with by, reason and label, and a second add or a remove of something absent is done at once
        json.dump({MAC: {"label": "studio-mac", "since": 1800000000, "by": "john (ResSec)", "reason": "canary name asked", "allow": [], "undo": {}}},
                  open(os.path.join(self.dir, "quarantine.json"), "w"))
        code, b, _ = self.call("/api/link/v1/quarantine", token=tok)
        self.assertEqual(b, {"clients": [{"client": MAC, "label": "studio-mac", "since": 1800000000, "by": "john (ResSec)", "reason": "canary name asked"}]})
        self.assertEqual(self.call("/api/link/v1/quarantine", {"op": "add", "client": "192.168.2.41"}, tok)[1]["state"], "done")
        self.assertEqual(self.call("/api/link/v1/quarantine", {"op": "remove", "client": "02:00:00:00:00:04"}, tok)[0:2],
                         (200, {"ok": True, "state": "done", "detail": "02:00:00:00:00:04 is not in quarantine"}))
        code, b, _ = self.call("/api/link/v1/quarantine", {"op": "remove", "client": "192.168.2.41"}, tok)
        self.assertEqual(code, 202, b)
        self.assertEqual(json.load(open(os.path.join(spool, "action.request")))["client"], MAC)
        os.remove(os.path.join(spool, "action.request"))
        self.assertTrue(self.call("/api/link/v1/devices", token=tok)[1]["devices"])
        os.remove(os.path.join(self.dir, "quarantine.json"))

    def test_8_rate_limit(self):
        tok, _ = self.make("busy caller")
        codes = [self.call("/api/link/v1/info", token=tok)[0] for _ in range(61)]
        self.assertEqual(codes[:60], [200] * 60)
        self.assertEqual(codes[60], 429)
        tok2, _ = self.make("another caller")
        self.assertEqual(self.call("/api/link/v1/info", token=tok2)[0], 200, "the limit is per token")

    def test_9_refused_requests_slow_down(self):
        # twenty refusals a minute from one address, counting the ones the tests above provoked, then 429
        codes = [self.call("/api/link/v1/info", token="dpwl_" + "y" * 40)[0] for _ in range(22)]
        self.assertEqual(codes[0], 401)
        self.assertEqual(codes[-1], 429)
        first = codes.index(429)
        self.assertTrue(all(c == 429 for c in codes[first:]))
        n = sum(1 for e in self.audit() if e["event"] == "link.auth")
        self.assertLessEqual(n, 10 + 3, "at most ten audit entries a minute from one address")


class PlainHttp(unittest.TestCase):
    def test_link_api_answers_nothing_over_http(self):
        base, port = make_base(False)
        proc = start(base, port)
        try:
            con = http.client.HTTPConnection("127.0.0.1", port, timeout=10)
            con.request("GET", "/api/link/v1/info", headers={"Authorization": "Bearer dpwl_" + "x" * 40})
            with self.assertRaises((http.client.RemoteDisconnected, http.client.BadStatusLine, ConnectionError)):
                con.getresponse()
            con.close()
            for m in ("POST", "HEAD", "DELETE"):
                con = http.client.HTTPConnection("127.0.0.1", port, timeout=10)
                con.request(m, "/api/link/v1/quarantine", body=b"{}" if m == "POST" else None)
                with self.assertRaises((http.client.RemoteDisconnected, http.client.BadStatusLine, ConnectionError)):
                    con.getresponse()
                con.close()
            con = http.client.HTTPConnection("127.0.0.1", port, timeout=10)
            con.request("GET", "/version.json")
            self.assertEqual(con.getresponse().status, 200, "the dashboard itself still answers")
            con.close()
            # the Security page says HTTPS comes first, and shows no fingerprint
            con = http.client.HTTPConnection("127.0.0.1", port, timeout=10)
            con.request("POST", "/api/login", body=json.dumps({"user": "admin", "password": "oldpin1"}), headers={"Content-Type": "application/json"})
            tok = json.loads(con.getresponse().read())["token"]
            con.close()
            con = http.client.HTTPConnection("127.0.0.1", port, timeout=10)
            con.request("GET", "/api/security", headers={"Authorization": "Bearer " + tok})
            b = json.loads(con.getresponse().read())["link"]
            con.close()
            self.assertEqual((b["https"], b["fingerprint"]), (False, ""))
        finally:
            proc.terminate()
            proc.wait()
            shutil.rmtree(base)


if __name__ == "__main__":
    unittest.main()
