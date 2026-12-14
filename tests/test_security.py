# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos. MIT licence.
# Quarantine and block lists against Pi-hole's gravity schema, the network verdicts, the SIEM formats and the scanner.
import http.server
import importlib.util
import json
import os
import shutil
import socket
import sqlite3
import sys
import tempfile
import threading
import time
import unittest

SRC = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "src", "bin")
sys.path.insert(0, SRC)

# the parts of Pi-hole 6's gravity.db this touches, with its own triggers that link every new entry to the Default group
GRAVITY = """
CREATE TABLE "group" (id INTEGER PRIMARY KEY AUTOINCREMENT, enabled BOOLEAN NOT NULL DEFAULT 1, name TEXT UNIQUE NOT NULL,
  date_added INTEGER NOT NULL DEFAULT (cast(strftime('%s', 'now') as int)), date_modified INTEGER NOT NULL DEFAULT (cast(strftime('%s', 'now') as int)), description TEXT);
INSERT INTO "group" (id, enabled, name, description) VALUES (0, 1, 'Default', 'The default group');
INSERT INTO "group" (enabled, name) VALUES (1, 'kids');
CREATE TABLE domainlist (id INTEGER PRIMARY KEY AUTOINCREMENT, type INTEGER NOT NULL DEFAULT 0, domain TEXT NOT NULL, enabled BOOLEAN NOT NULL DEFAULT 1,
  date_added INTEGER NOT NULL DEFAULT (cast(strftime('%s', 'now') as int)), date_modified INTEGER NOT NULL DEFAULT (cast(strftime('%s', 'now') as int)), comment TEXT, UNIQUE(domain, type));
CREATE TABLE adlist (id INTEGER PRIMARY KEY AUTOINCREMENT, address TEXT NOT NULL, enabled BOOLEAN NOT NULL DEFAULT 1,
  date_added INTEGER NOT NULL DEFAULT (cast(strftime('%s', 'now') as int)), date_modified INTEGER NOT NULL DEFAULT (cast(strftime('%s', 'now') as int)), comment TEXT,
  date_updated INTEGER, number INTEGER NOT NULL DEFAULT 0, invalid_domains INTEGER NOT NULL DEFAULT 0, status INTEGER NOT NULL DEFAULT 0,
  abp_entries INTEGER NOT NULL DEFAULT 0, type INTEGER NOT NULL DEFAULT 0, UNIQUE(address, type));
CREATE TABLE adlist_by_group (adlist_id INTEGER NOT NULL REFERENCES adlist (id), group_id INTEGER NOT NULL REFERENCES "group" (id), PRIMARY KEY (adlist_id, group_id));
CREATE TABLE gravity (domain TEXT NOT NULL, adlist_id INTEGER NOT NULL REFERENCES adlist (id));
CREATE TRIGGER tr_adlist_add AFTER INSERT ON adlist BEGIN INSERT INTO adlist_by_group (adlist_id, group_id) VALUES (NEW.id, 0); END;
CREATE TABLE client (id INTEGER PRIMARY KEY AUTOINCREMENT, ip TEXT NOT NULL UNIQUE, date_added INTEGER NOT NULL DEFAULT (cast(strftime('%s', 'now') as int)),
  date_modified INTEGER NOT NULL DEFAULT (cast(strftime('%s', 'now') as int)), comment TEXT);
CREATE TABLE client_by_group (client_id INTEGER NOT NULL REFERENCES client (id) ON DELETE CASCADE, group_id INTEGER NOT NULL REFERENCES "group" (id) ON DELETE CASCADE,
  PRIMARY KEY (client_id, group_id));
CREATE TABLE domainlist_by_group (domainlist_id INTEGER NOT NULL REFERENCES domainlist (id) ON DELETE CASCADE, group_id INTEGER NOT NULL REFERENCES "group" (id) ON DELETE CASCADE,
  PRIMARY KEY (domainlist_id, group_id));
CREATE TRIGGER tr_client_add AFTER INSERT ON client BEGIN INSERT INTO client_by_group (client_id, group_id) VALUES (NEW.id, 0); END;
CREATE TRIGGER tr_domainlist_add AFTER INSERT ON domainlist BEGIN INSERT INTO domainlist_by_group (domainlist_id, group_id) VALUES (NEW.id, 0); END;
"""


def mod(name):
    spec = importlib.util.spec_from_file_location(name, os.path.join(SRC, name + ".py"))
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


class Base(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        os.makedirs(os.path.join(self.dir, "conf"))
        self.ph = os.path.join(self.dir, "pihole")
        os.makedirs(self.ph)
        os.environ.update(DPW_BASE=self.dir, DPW_PIHOLE_DIR=self.ph, DPW_NO_PIHOLE="1")
        con = sqlite3.connect(os.path.join(self.ph, "gravity.db"))
        con.executescript(GRAVITY)
        con.commit()
        con.close()

    def tearDown(self):
        shutil.rmtree(self.dir)
        for k in ("DPW_PIHOLE_DIR", "DPW_NO_PIHOLE"):
            os.environ.pop(k, None)

    def gdb(self):
        return sqlite3.connect(os.path.join(self.ph, "gravity.db"))


class Quarantine(Base):
    def snapshot(self):
        con = self.gdb()
        try:
            return {t: con.execute(f'select * from "{t}" order by 1, 2').fetchall() if t.endswith("group") else
                    con.execute(f'select {"id, type, domain, comment" if t == "domainlist" else "id, ip, comment"} from {t} order by id').fetchall()
                    for t in ("domainlist", "client", "client_by_group", "domainlist_by_group")}
        finally:
            con.close()

    def test_new_device_in_and_out(self):
        r = mod("dpw_respond")
        con = self.gdb()
        con.execute("insert into domainlist (type, domain, comment) values (0, 'pi.hole', 'mine')")   # already allowed for everyone
        con.commit()
        con.close()
        before = self.snapshot()
        ok, note = r.quarantine_add("aa:bb:cc:dd:ee:01", "laptop (192.168.2.40)", ["pi.hole", "update.example.com"], "john")
        self.assertTrue(ok, note)
        con = self.gdb()
        gid = con.execute('select id from "group" where name = ?', (r.GROUP,)).fetchone()[0]
        cid = con.execute("select id from client where ip = 'aa:bb:cc:dd:ee:01'").fetchone()[0]
        self.assertEqual(con.execute("select group_id from client_by_group where client_id = ?", (cid,)).fetchall(), [(gid,)])
        block = con.execute("select id from domainlist where type = 3 and domain = '.*'").fetchone()[0]
        self.assertEqual(con.execute("select group_id from domainlist_by_group where domainlist_id = ?", (block,)).fetchall(), [(gid,)],
                         "the block everything rule must not reach the Default group")
        mine = con.execute("select id from domainlist where domain = 'pi.hole'").fetchone()[0]
        self.assertEqual(sorted(g for (g,) in con.execute("select group_id from domainlist_by_group where domainlist_id = ?", (mine,))), [0, gid])
        con.close()
        ok, note = r.quarantine_remove("aa:bb:cc:dd:ee:01")
        self.assertTrue(ok, note)
        self.assertEqual(self.snapshot(), before)
        con = self.gdb()
        self.assertIsNone(con.execute('select id from "group" where name = ?', (r.GROUP,)).fetchone())
        con.close()
        self.assertEqual(r.load_q(), {})

    def test_known_client_gets_its_groups_back_and_two_devices(self):
        r = mod("dpw_respond")
        con = self.gdb()
        con.execute("insert into client (ip, comment) values ('192.168.2.50', 'tablet')")
        cid = con.execute("select id from client where ip = '192.168.2.50'").fetchone()[0]
        con.execute("insert into client_by_group values (?, 1)", (cid,))       # Default and kids
        con.commit()
        con.close()
        before = self.snapshot()
        self.assertTrue(r.quarantine_add("192.168.2.50", "tablet", [], "john")[0])
        self.assertTrue(r.quarantine_add("aa:bb:cc:dd:ee:02", "tv", [], "john")[0])
        self.assertTrue(r.quarantine_add("192.168.2.50", "tablet", [], "john")[0])        # twice is fine
        self.assertTrue(r.quarantine_remove("192.168.2.50")[0])
        con = self.gdb()
        self.assertEqual(con.execute("select count(*) from domainlist where domain = '.*'").fetchone()[0], 1, "the tv is still inside")
        self.assertEqual(sorted(g for (g,) in con.execute("select group_id from client_by_group where client_id = ?", (cid,))), [0, 1])
        con.close()
        self.assertTrue(r.quarantine_remove("aa:bb:cc:dd:ee:02")[0])
        self.assertEqual(self.snapshot(), before)

    def test_release_all_and_bad_input(self):
        r = mod("dpw_respond")
        self.assertFalse(r.quarantine_add("not an address; drop table", "x", [], "john")[0])
        r.quarantine_add("aa:bb:cc:dd:ee:03", "x", [], "john")
        self.assertEqual(r.main(["x", json.dumps({"op": "q-release-all"})]), 0)
        self.assertEqual(r.load_q(), {})

    def test_mac_with_its_addresses_names_below_a_domain_and_following(self):
        """Version 35: a device named by its MAC address is caught on every address the Pi knows for it, an allow entry
        *.example.com becomes a regex for the name and every name below it, and the quarantine follows a new address."""
        import re
        r = mod("dpw_respond")
        con = self.gdb()
        con.execute("insert into client (ip, comment) values ('192.168.2.60', 'phone')")
        cid = con.execute("select id from client where ip = '192.168.2.60'").fetchone()[0]
        con.execute("insert into client_by_group values (?, 1)", (cid,))       # Default and kids
        con.commit()
        con.close()
        before = self.snapshot()
        mac = "3a:1f:00:12:ab:cd"
        out = json.loads(r.run(json.dumps({"op": "q-add", "client": mac, "ips": ["192.168.2.60", "fd00::60", "bad; drop"], "label": "studio-mac",
                                           "allow": ["*.push.apple.com", "gdmf.apple.com", "*.bad name"], "by": "john (ResSec)",
                                           "reason": "canary name asked", "ref": "alert:42", "via": "ResSec on NAS"})))
        self.assertTrue(out["ok"], out)
        con = self.gdb()
        gid = con.execute('select id from "group" where name = ?', (r.GROUP,)).fetchone()[0]
        for ident in (mac, "192.168.2.60", "fd00::60"):
            c = con.execute("select id from client where ip = ?", (ident,)).fetchone()
            self.assertIsNotNone(c, ident)
            self.assertEqual(con.execute("select group_id from client_by_group where client_id = ?", (c[0],)).fetchall(), [(gid,)], ident)
        self.assertIsNone(con.execute("select id from client where ip like 'bad%'").fetchone())
        rx = con.execute("select id, domain from domainlist where type = 2").fetchall()
        self.assertEqual([d for _, d in rx], [r"(^|\.)push\.apple\.com$"])
        self.assertEqual(con.execute("select group_id from domainlist_by_group where domainlist_id = ?", (rx[0][0],)).fetchall(), [(gid,)])
        self.assertIsNone(con.execute("select id from domainlist where domain like '%bad%'").fetchone())
        con.close()
        pat = re.compile(r"(^|\.)push\.apple\.com$")
        self.assertTrue(all(pat.search(n) for n in ("push.apple.com", "a.b.push.apple.com")))
        self.assertFalse(any(pat.search(n) for n in ("xpush.apple.com", "push.apple.com.evil")))
        item = r.load_q()[mac]
        self.assertEqual((item["by"], item["reason"], item["ref"], item["via"]), ("john (ResSec)", "canary name asked", "alert:42", "ResSec on NAS"))
        # the device moves from .60 to .61: .60 gets its own groups back, .61 is caught
        ok, note = r.quarantine_follow({mac: ["192.168.2.61", "fd00::60"], "aa:aa:aa:aa:aa:aa": ["192.168.2.9"]})
        self.assertTrue(ok, note)
        self.assertIn("+192.168.2.61", note)
        con = self.gdb()
        self.assertEqual(sorted(g for (g,) in con.execute("select group_id from client_by_group where client_id = ?", (cid,))), [0, 1])
        c61 = con.execute("select id from client where ip = '192.168.2.61'").fetchone()[0]
        self.assertEqual(con.execute("select group_id from client_by_group where client_id = ?", (c61,)).fetchall(), [(gid,)])
        con.close()
        self.assertEqual(r.quarantine_follow({mac: ["192.168.2.61", "fd00::60"]}), (True, ""), "nothing changed, nothing done")
        self.assertTrue(r.quarantine_remove(mac)[0])
        self.assertEqual(self.snapshot(), before)
        # requests from the link queue may only put in quarantine or let out
        self.assertFalse(json.loads(r.run(json.dumps({"op": "list-add", "list": "tif"}), only=("q-add", "q-remove")))["ok"])
        self.assertFalse(json.loads(r.run("not json", only=("q-add",)))["ok"])

    def test_record_from_before_version_35_still_lets_out(self):
        r = mod("dpw_respond")
        before = self.snapshot()
        self.assertTrue(r.quarantine_add("aa:bb:cc:dd:ee:09", "old", [], "john")[0])
        q = r.load_q()
        c = q["aa:bb:cc:dd:ee:09"]["undo"].pop("clients")[0]
        q["aa:bb:cc:dd:ee:09"]["undo"].update(client_id=c["id"], client_new=c["new"], groups=c["groups"])
        r.save_q(q)
        self.assertEqual(r.quarantine_follow({"aa:bb:cc:dd:ee:09": ["192.168.2.70"]}), (True, ""))
        self.assertTrue(r.quarantine_remove("aa:bb:cc:dd:ee:09")[0])
        self.assertEqual(self.snapshot(), before)

    def test_blocklists(self):
        r = mod("dpw_respond")
        ok, note = r.blocklist("add", "tif-medium")
        self.assertTrue(ok, note)
        self.assertIn("tif-medium", r.blocklist_state())
        self.assertTrue(r.blocklist_state()["tif-medium"]["on"])
        self.assertTrue(r.blocklist("add", "tif-medium")[0])      # twice adds once
        con = self.gdb()
        con.execute("insert into gravity select 'bad.example', id from adlist")   # what pihole -g leaves behind
        self.assertEqual(con.execute("select count(*) from adlist").fetchone()[0], 1)
        con.close()
        self.assertTrue(r.blocklist("remove", "tif-medium")[0])
        self.assertEqual(r.blocklist_state(), {})
        self.assertFalse(r.blocklist("add", "https://evil.example/list")[0])


class Verdicts(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        os.makedirs(os.path.join(self.dir, "conf"))
        os.environ["DPW_BASE"] = self.dir
        self.v = mod("dpw_secview")
        self.c = {"pis": [{"ip": "192.168.2.250", "name": "pi-hole"}, {"ip": "192.168.2.251", "name": "pi-backup"}],
                  "sites": [{"name": "Home", "shared_ip": "192.168.2.252"}]}

    def tearDown(self):
        shutil.rmtree(self.dir)

    def test_dhcp(self):
        allowed = self.v.allowed_dns(self.c, self.v.settings())
        good = {"dhcp": {"ok": True, "offers": [{"server": "192.168.2.1", "dns": ["192.168.2.252", "192.168.2.250"]}]}}
        self.assertFalse(self.v.dhcp_verdict(good, allowed)[0])
        bad = {"dhcp": {"ok": True, "offers": [{"server": "192.168.2.1", "dns": ["192.168.2.1"]}]}}
        v = self.v.dhcp_verdict(bad, allowed)
        self.assertTrue(v[0])
        self.assertIn("192.168.2.1 as DNS server", v[1])
        two = {"dhcp": {"ok": True, "offers": [{"server": "192.168.2.1", "dns": ["192.168.2.252"]}, {"server": "192.168.2.66", "dns": ["192.168.2.252"]}]}}
        self.assertIn("2 DHCP servers", self.v.dhcp_verdict(two, allowed)[1])
        self.assertIsNone(self.v.dhcp_verdict({"dhcp": {"ok": False, "offers": []}}, allowed))
        ra = {"ra": {"ok": True, "seen": True, "dns": ["fe80::1"]}}
        self.assertTrue(self.v.ra_verdict(ra, allowed)[0])
        self.assertFalse(self.v.ra_verdict(ra, allowed | {"fe80::1"})[0])

    def test_devices_new_and_bypass(self):
        now = time.time()
        a = {"devices": {"aa:00:00:00:00:01": {"first": now - 9e5, "last_query": now - 60, "queries": 900, "ips": ["192.168.2.10"], "name": "phone"},
                         "aa:00:00:00:00:02": {"first": now - 9e5, "last_query": now - 20 * 3600, "queries": 400, "ips": ["192.168.2.11"], "name": "tv"}},
             "present": {"aa:00:00:00:00:02": {"first": now - 2 * 86400, "last": now - 300, "sweeps": 50, "ip": "192.168.2.11"},
                         "aa:00:00:00:00:03": {"first": now - 2 * 86400, "last": now - 300, "sweeps": 50, "ip": "192.168.2.12"},
                         "aa:00:00:00:00:09": {"first": now - 2 * 86400, "last": now - 300, "sweeps": 50, "ip": "192.168.2.1"}}}
        # the tv asked the other Pi an hour ago, so it is not quiet
        b = {"devices": {"aa:00:00:00:00:02": {"first": now - 9e5, "last_query": now - 3600, "queries": 10, "ips": ["192.168.2.11"]}}, "present": {}}
        s = self.v.settings()
        m = self.v.merge([a])
        sus, never = self.v.bypass(m, s, {"192.168.2.1"}, now)
        self.assertEqual([d["mac"] for d in sus], ["aa:00:00:00:00:02"])
        self.assertEqual([d["mac"] for d in never], ["aa:00:00:00:00:03"])     # the router is left out
        sus, _ = self.v.bypass(self.v.merge([a, b]), s, {"192.168.2.1"}, now)
        self.assertEqual(sus, [])
        s["bypass_ignore"] = ["aa:00:00:00:00:02"]
        self.assertEqual(self.v.bypass(m, s, set(), now)[0], [])
        self.assertEqual(self.v.new_devices(m, now), [])                      # the first look learns
        m["aa:00:00:00:00:07"] = dict(m["aa:00:00:00:00:01"], mac="aa:00:00:00:00:07", name="new laptop")
        self.assertEqual([d["mac"] for d in self.v.new_devices(m, now)], ["aa:00:00:00:00:07"])
        self.assertEqual(self.v.new_devices(m, now), [])

    def test_conditions_and_settings(self):
        now = time.time()
        json.dump({"events": [{"id": 1, "ts": now - 60, "kind": "host", "sub": "key", "text": "A new SSH key", "key": "key:j:1",
                               "mitre": ["T1098.004"], "alert": True},
                              {"id": 2, "ts": now - 60, "kind": "host", "sub": "adlists", "text": "changed", "key": "adlists:x", "alert": False}],
                   "net": {"dhcp": {"ok": True, "offers": [{"server": "192.168.2.1", "dns": ["1.1.1.1"]}]}}}, open(self.v.GUARD, "w"))
        g = self.v.guard()
        cond, ev = self.v.conditions(self.c, "pi-hole", [{"net": g["net"], "devices": {}, "present": {}}], self.v.settings(), now, True, g["events"])
        self.assertTrue(cond["dhcp"][0])
        self.assertEqual(cond["dhcp"][3]["mitre"], ["T1557.003"])
        self.assertEqual([e[0] for e in ev], ["host"])
        self.assertIn("T1098.004", ev[0][1])
        cond, ev = self.v.conditions(self.c, "pi-backup", [{"net": g["net"]}], self.v.settings(), now, False, [])
        self.assertNotIn("dhcp", cond)                                          # only one Pi reports the network
        s = self.v.clean_settings({"canaries": ["Backup-NAS.home.", "fileserver.lan"], "trusted_dns": ["fd00::250"], "fail_limit": 1})
        self.assertEqual(s["canaries"], ["backup-nas.home", "fileserver.lan"])
        self.assertEqual(s["fail_limit"], 3)
        with self.assertRaises(ValueError):
            self.v.clean_settings({"canaries": ["no spaces allowed"]})
        with self.assertRaises(ValueError):
            self.v.clean_settings({"trusted_dns": ["not-an-ip"]})
        self.assertEqual(self.v.pair_key(), "")
        k = self.v.pair_key(create=True)
        self.assertTrue(self.v.pair_ok(k))
        self.assertFalse(self.v.pair_ok(k[:-1] + "0" if k[-1] != "0" else k[:-1] + "1"))
        self.assertEqual(oct(os.stat(self.v.PAIR).st_mode & 0o777), "0o600")


class Siem(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        os.makedirs(os.path.join(self.dir, "conf"))
        os.environ["DPW_BASE"] = self.dir
        self.s = mod("dpw_siem")

    def tearDown(self):
        shutil.rmtree(self.dir)

    def test_cef_escapes(self):
        e = self.s.event("canary", "asked for a=b|c\\d\nnext", "pi-hole", 1700000000, mitre=["T1018"], extra={"ip": "192.168.2.40", "domain": "nas.home"})
        line = self.s.cef(e)
        self.assertTrue(line.startswith("CEF:0|John Zeppos|DNS Pair Watch|"))
        head = line.split("|")
        self.assertEqual(head[4], "alert.canary")
        self.assertIn("a=b\\|c\\\\d next", line)                 # pipes escaped in the header
        self.assertIn("msg=asked for a\\=b|c\\\\d\\nnext", line)   # equals and newlines escaped in extensions
        self.assertIn("cs1=T1018", line)
        self.assertIn("src=192.168.2.40", line)
        self.assertEqual(e["severity"], 9)

    def test_feed_once_syslog_and_file(self):
        rx = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        rx.bind(("127.0.0.1", 0))
        rx.settimeout(2)
        integ = {"syslog": {"on": True, "host": "127.0.0.1", "port": rx.getsockname()[1], "proto": "udp"},
                 "siem": {"format": "cef", "findings": True, "jsonfile": True}}
        cond = {"dhcp": (True, "DHCP: the router hands out 1.1.1.1", False, {"mitre": ["T1557.003"]})}
        events = [("canary", "the device 192.168.2.40 asked for nas.home", "k1", {"mitre": ["T1018"], "ip": "192.168.2.40"})]
        out = self.s.feed(integ, "pi-hole", cond, events)
        self.assertEqual(len(out), 2)
        got = [rx.recv(9000).decode() for _ in range(2)]
        self.assertTrue(all("CEF:0|John Zeppos|DNS Pair Watch" in g for g in got))
        self.assertTrue(any("cs1=T1557.003" in g for g in got))
        self.assertEqual(self.s.feed(integ, "pi-hole", cond, events), [])       # nothing twice
        cond["dhcp"] = (False, "DHCP hands out only your Pis", False, {})
        out = self.s.feed(integ, "pi-hole", cond, events)
        self.assertEqual([e["type"] for e in out], ["resolved"])
        rx.recv(9000)
        lines = open(self.s.EVENTS_FILE).read().splitlines()
        self.assertEqual(len(lines), 3)
        self.assertEqual(json.loads(lines[0])["source"], "dnspairwatch")
        integ["siem"]["format"] = "json"
        self.s.emit(integ, self.s.from_audit({"ts": 1, "host": "pi", "event": "login", "result": "failed", "user": "x", "ip": "1.2.3.4"}))
        msg = rx.recv(9000).decode()
        body = json.loads(msg.split(" - ", 2)[2])
        self.assertEqual(body["type"], "audit")
        self.assertEqual(body["mitre"], ["T1110"])
        rx.close()

    def test_hec(self):
        got = []

        class H(http.server.BaseHTTPRequestHandler):
            def do_POST(self):
                got.append((self.path, self.headers.get("Authorization"), self.rfile.read(int(self.headers["Content-Length"]))))
                self.send_response(200)
                self.end_headers()
                self.wfile.write(b'{"text":"Success","code":0}')

            def log_message(self, *a):
                pass
        srv = http.server.HTTPServer(("127.0.0.1", 0), H)
        threading.Thread(target=srv.serve_forever, daemon=True).start()
        conf = {"on": True, "url": f"http://127.0.0.1:{srv.server_port}", "token": "11111111-2222-3333-4444-555555555555", "verify": True}
        self.assertIsNone(self.s.hec_test(conf, "pi-hole"))
        self.s.emit({"siem": {"findings": True, "hec": conf}}, self.s.event("device", "new device", "pi-hole"))
        for _ in range(50):
            if len(got) >= 2:
                break
            time.sleep(0.1)
        srv.shutdown()
        self.assertEqual(got[0][0], "/services/collector/event")
        self.assertEqual(got[0][1], "Splunk 11111111-2222-3333-4444-555555555555")
        self.assertEqual(json.loads(got[1][2])["event"]["kind"], "device")


SCAN_XML = """<?xml version="1.0"?><nmaprun><host><status state="up"/><address addr="192.168.2.30" addrtype="ipv4"/>
<address addr="AA:BB:CC:00:00:01" addrtype="mac" vendor="Hikvision"/><hostnames><hostname name="camera.home"/></hostnames>
<ports><port protocol="tcp" portid="23"><state state="open"/><service name="telnet" product="BusyBox telnetd"/></port>
<port protocol="tcp" portid="80"><state state="open"/><service name="http" product="lighttpd" version="1.4.35"/>
<script id="vulners" output="..."><table key="cpe:/a:lighttpd:lighttpd:1.4.35"><table><elem key="id">CVE-2018-19052</elem><elem key="cvss">7.5</elem>
<elem key="type">cve</elem><elem key="is_exploit">false</elem></table><table><elem key="id">EDB-1</elem><elem key="cvss">9.0</elem><elem key="type">exploitdb</elem></table>
</table></script></port><port protocol="tcp" portid="443"><state state="closed"/></port></ports></host>
<host><status state="up"/><address addr="192.168.2.250" addrtype="ipv4"/><ports><port protocol="tcp" portid="53"><state state="open"/>
<service name="domain" product="dnsmasq"/></port></ports></host></nmaprun>"""


class Scan(unittest.TestCase):
    def test_targets_only_private_and_small(self):
        s = mod("dpw_scan")
        self.assertEqual(s.check_targets(["192.168.2.0/24", "10.10.0.0/24"])[1], None)
        for bad in (["8.8.8.0/24"], ["100.64.0.0/24"], ["10.0.0.0/16"], ["192.168.0.0/20", "10.0.0.0/20"], ["fd00::/64"], ["nonsense"], []):
            self.assertIsNotNone(s.check_targets(bad)[1], bad)

    def test_parse(self):
        s = mod("dpw_scan")
        hosts = s.parse(SCAN_XML, {"192.168.2.250"})
        cam = hosts[0]
        self.assertEqual((cam["ip"], cam["mac"], cam["vendor"], cam["name"]), ("192.168.2.30", "aa:bb:cc:00:00:01", "Hikvision", "camera.home"))
        self.assertEqual([p["port"] for p in cam["ports"]], [23, 80])
        self.assertIn("Telnet", cam["ports"][0]["risk"])
        self.assertEqual(cam["ports"][1]["cves"], [{"id": "CVE-2018-19052", "cvss": 7.5, "exploit": False}])
        self.assertEqual(cam["findings"], 2)
        self.assertEqual(hosts[1]["ports"][0]["risk"], "", "DNS on a Pi is the point, not a finding")


if __name__ == "__main__":
    unittest.main()
