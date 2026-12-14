# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos. MIT licence.
# The Pi watch and the network checks: DHCP probe, SSH sign ins, accounts, newly registered domains.
import importlib.util
import json
import os
import shutil
import socket
import sqlite3
import struct
import sys
import tempfile
import threading
import time
import unittest

SRC = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "src", "bin")
sys.path.insert(0, SRC)


def mod(name):
    spec = importlib.util.spec_from_file_location(name, os.path.join(SRC, name + ".py"))
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


def free_port():
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.bind(("127.0.0.1", 0))
    p = s.getsockname()[1]
    s.close()
    return p


class FakeDHCP(threading.Thread):
    """Answers one DISCOVER with an OFFER that hands out the given DNS servers."""
    def __init__(self, port, client_port, server_id, dns):
        super().__init__(daemon=True)
        self.s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.s.bind(("127.0.0.1", port))
        self.client_port, self.server_id, self.dns = client_port, server_id, dns

    def run(self):
        data, _ = self.s.recvfrom(2048)
        xid = data[4:8]
        opts = b"\x35\x01\x02" + b"\x36\x04" + socket.inet_aton(self.server_id) + b"\x03\x04" + socket.inet_aton(self.server_id)
        opts += bytes([6, 4 * len(self.dns)]) + b"".join(socket.inet_aton(d) for d in self.dns) + b"\x0f\x04home\xff"
        reply = bytes([2, 1, 6, 0]) + xid + b"\0" * 8 + socket.inet_aton("192.168.2.77") + socket.inet_aton(self.server_id) + b"\0" * 4
        reply += data[28:44] + b"\0" * 192 + b"\x63\x82\x53\x63" + opts
        self.s.sendto(reply, ("127.0.0.1", self.client_port))
        self.s.close()


class Guard(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        os.makedirs(os.path.join(self.dir, "conf"))
        os.environ["DPW_BASE"] = self.dir
        self.g = mod("dpw_guard")

    def tearDown(self):
        shutil.rmtree(self.dir)

    def test_dhcp_probe_reads_offer(self):
        sp, cp = free_port(), free_port()
        FakeDHCP(sp, cp, "192.168.2.1", ["192.168.2.1", "8.8.8.8"]).start()
        r = self.g.dhcp_probe(None, timeout=1.5, server=("127.0.0.1", sp), bind=("127.0.0.1", cp))
        self.assertTrue(r["ok"], r)
        self.assertEqual(len(r["offers"]), 1)
        o = r["offers"][0]
        self.assertEqual(o["server"], "192.168.2.1")
        self.assertEqual(o["dns"], ["192.168.2.1", "8.8.8.8"])
        self.assertEqual(o["offered"], "192.168.2.77")
        self.assertEqual(o["domain"], "home")

    def test_dhcp_packet_is_a_discover_from_a_made_up_mac(self):
        pkt = self.g._dhcp_packet(0x1234, b"\x02\x01\x02\x03\x04\x05")
        self.assertEqual(pkt[0], 1)
        self.assertEqual(struct.unpack("!I", pkt[4:8])[0], 0x1234)
        self.assertEqual(pkt[28] & 2, 2)                       # locally administered, never a real card
        self.assertIn(b"\x35\x01\x01", pkt)                     # DHCPDISCOVER, never a REQUEST, so no address is taken
        self.assertNotIn(b"\x35\x01\x03", pkt)

    def test_ssh_new_address_and_failures(self):
        st = {}
        lines = [(time.time() - 3600, "Accepted publickey for john from 192.168.2.20 port 51000 ssh2: ED25519 SHA256:x")]
        self.g.ssh_lines = lambda st_, now: lines
        ev = []
        self.g.check_ssh(st, ev, time.time(), 10, True)
        self.assertEqual(ev, [])                                # the first run only learns
        now = time.time()
        lines[:] = [(now - 60, "Accepted password for john from 203.0.113.9 port 4000 ssh2")] + \
                   [(now - 30, f"Failed password for invalid user admin{i} from 198.51.100.7 port {i} ssh2") for i in range(4)] + \
                   [(now - 20, f"Invalid user test{i} from 198.51.100.7 port {i}") for i in range(4)] + \
                   [(now - 10, f"Failed password for root from 198.51.100.8 port {i} ssh2") for i in range(3)]
        self.g.check_ssh(st, ev, now, 5, False)
        kinds = [e["sub"] for e in ev]
        self.assertIn("ssh-new", kinds)
        self.assertNotIn("192.168.2.20", " ".join(e["text"] for e in ev))
        fail = next(e for e in ev if e["sub"] == "ssh-fail")
        self.assertIn("198.51.100.7 (4)", fail["text"])         # an invalid user with a password counts once, not twice
        self.assertIn("T1110", fail["mitre"])
        new = next(e for e in ev if e["sub"] == "ssh-new")
        self.assertIn("203.0.113.9", new["text"])
        self.assertEqual(new["mitre"], ["T1021.004", "T1078"])

    def test_accounts_and_pihole_changes(self):
        ph = os.path.join(self.dir, "pihole")
        os.makedirs(ph)
        toml = os.path.join(ph, "pihole.toml")

        def write(pw, ups):
            with open(toml, "w") as f:
                f.write('[dns]\n  upstreams = [\n    "%s"\n  ]\n[dns.specialDomains]\n  mozillaCanary = true\n'
                        '[webserver]\n  [webserver.api]\n    pwhash = "%s"\n    app_pwhash = ""\n' % (ups, pw))
        write("$BALLOON-SHA256$v=1$abc", "1.1.1.1")
        con = sqlite3.connect(os.path.join(ph, "gravity.db"))
        con.execute("create table adlist(address text, enabled int)")
        con.execute("insert into adlist values ('https://a.example/list.txt', 1)")
        con.commit()
        state = {"sudo": ["john"], "keys": {"john": ["SHA256:aaa john@mac (ED25519)"]}}
        self.g.sudo_members = lambda: list(state["sudo"])
        self.g.ssh_keys = lambda: {k: list(v) for k, v in state["keys"].items()}
        self.g.sudoers_fp = lambda: "s1"
        self.g.dashboard_did = lambda actions, within, now: False
        st, ev = {}, []
        p = self.g.check_accounts(st, ev, time.time(), True, ph)
        self.assertEqual(ev, [])
        self.assertTrue(p["special"]["mozillaCanary"])
        state["sudo"].append("mallory")
        state["keys"]["john"].append("SHA256:bbb evil@box (RSA)")
        write("$BALLOON-SHA256$v=1$other", "9.9.9.9")
        con.execute("insert into adlist values ('https://b.example/new.txt', 1)")
        con.commit()
        con.close()
        self.g.check_accounts(st, ev, time.time(), False, ph)
        subs = sorted(e["sub"] for e in ev)
        self.assertEqual(subs, ["adlists", "key", "pihole-pw", "sudo", "upstreams"])
        up = next(e for e in ev if e["sub"] == "upstreams")
        self.assertIn("9.9.9.9", up["text"])
        self.assertIn("1.1.1.1", up["text"])
        self.assertNotIn(";", up["text"])
        self.assertTrue(all(e["alert"] for e in ev))
        # the same change asked for from the dashboard is recorded but not alerted on
        self.g.dashboard_did = lambda actions, within, now: True
        con = sqlite3.connect(os.path.join(ph, "gravity.db"))
        con.execute("delete from adlist where address like 'https://b%'")
        con.commit()
        con.close()
        ev2 = []
        self.g.check_accounts(st, ev2, time.time(), False, ph)
        self.assertEqual([(e["sub"], e["alert"], e["detail"]["by"]) for e in ev2], [("adlists", False, "dashboard")])

    def test_nrd_list_and_lookup(self):
        domains = [f"site{i}.com" for i in range(3000)] + ["fresh-bank-login.com"]
        meta = self.g.nrd_refresh(7, fetch=lambda name: iter(["# Title: NRD\n"] + [d + "\n" for d in domains]))
        self.assertEqual(meta["count"], 3001)
        t = mod("dpw_threat")
        nrd = t.open_nrd()
        try:
            self.assertIn("fresh-bank-login.com", nrd)
            self.assertIn("site0.com", nrd)
            self.assertIn("site2999.com", nrd)
            self.assertNotIn("kathimerini.gr", nrd)
        finally:
            nrd.close()
        with self.assertRaises(RuntimeError):
            self.g.nrd_refresh(7, fetch=lambda name: iter(["only.com\n"]))
        self.assertTrue(os.path.exists(os.path.join(self.dir, "nrd", "keys")))   # the old list stays

    def test_ftl_dhcp_discover_output(self):
        out = ("Scanning all your interfaces for DHCP servers\n\n* Received 300 bytes from 192.168.2.1 @ eth0\n"
               "  Offered IP address: 192.168.2.60\n  Server IP address: 192.168.2.1\n  DHCP options:\n"
               "   Message type: DHCPOFFER (2)\n   server-identifier: 192.168.2.1\n   router: 192.168.2.1\n"
               "   dns-server: 192.168.2.252\n   dns-server: 192.168.2.1\n")
        self.g.sh = lambda cmd, timeout=30: out
        r = self.g.dhcp_via_ftl()
        self.assertEqual(r["offers"][0]["dns"], ["192.168.2.252", "192.168.2.1"])
        self.assertEqual(r["offers"][0]["offered"], "192.168.2.60")

    def test_neighbours_leases_and_addresses_by_mac(self):
        """Version 35: every address the Pi knows for a device, so a quarantine by MAC address catches all of them."""
        self.g.sh = lambda cmd, timeout=30: json.dumps([
            {"dst": "192.168.2.41", "dev": "eth0", "lladdr": "3a:1f:00:12:ab:cd", "state": ["REACHABLE"]},
            {"dst": "fd00::41", "dev": "eth0", "lladdr": "3A:1F:00:12:AB:CD", "state": ["STALE"]},
            {"dst": "fe80::1", "dev": "eth0", "lladdr": "3a:1f:00:12:ab:cd", "state": ["STALE"]},
            {"dst": "192.168.2.50", "dev": "eth0", "state": ["FAILED"]},
            {"dst": "192.168.2.51", "dev": "eth0", "lladdr": "02:00:00:00:00:51", "state": ["INCOMPLETE"]}])
        n = self.g.neighbours()
        self.assertEqual(n, {"3a:1f:00:12:ab:cd": ["192.168.2.41", "fd00::41"]}, "link local, failed and incomplete entries left out")
        ph = os.path.join(self.dir, "pihole")
        os.makedirs(ph)
        open(os.path.join(ph, "dhcp.leases"), "w").write("1800000000 02:00:00:00:00:44 192.168.2.44 printer 01:02\n"
                                                         "1800000000 02:00:00:00:00:45 192.168.2.45 * *\nbroken line\n"
                                                         "1800000000 zz 192.168.2.46 x *\n")
        le = self.g.leases(ph)
        self.assertEqual(le, {"02:00:00:00:00:44": {"ip": "192.168.2.44", "name": "printer", "expires": 1800000000},
                              "02:00:00:00:00:45": {"ip": "192.168.2.45", "name": "", "expires": 1800000000}})
        res = {"devices": {"3a:1f:00:12:ab:cd": {"ips": ["192.168.2.41"]}}, "present": {"3a:1f:00:12:ab:cd": {"ip": "192.168.2.40"}},
               "neigh": n, "leases": le}
        self.assertEqual(self.g.addresses_by_mac(res)["3a:1f:00:12:ab:cd"], ["192.168.2.40", "192.168.2.41", "fd00::41"])

    def test_link_queue_waits_for_a_free_pi_and_takes_only_quarantine(self):
        os.environ.update(DPW_NO_PIHOLE="1", DPW_PIHOLE_DIR=os.path.join(self.dir, "pihole"))
        try:
            q = os.path.join(self.dir, "spool", "link-q")
            os.makedirs(q)
            os.makedirs(os.path.join(self.dir, "www"))
            json.dump({"op": "q-remove", "client": "02:00:00:00:00:09"}, open(os.path.join(q, "1-a.json"), "w"))
            json.dump({"op": "list-add", "list": "tif"}, open(os.path.join(q, "2-b.json"), "w"))
            json.dump({"state": "running", "started": int(time.time())}, open(os.path.join(self.dir, "www", "gravity.json"), "w"))
            self.assertEqual(self.g.quarantine_work({}, time.time()), [], "nothing while gravity runs")
            self.assertEqual(len(os.listdir(q)), 2)
            os.remove(os.path.join(self.dir, "www", "gravity.json"))
            notes = self.g.quarantine_work({}, time.time())
            self.assertEqual([ok for _, ok in notes], [True, False])
            self.assertIn("not in quarantine", notes[0][0])
            self.assertIn("unknown request", notes[1][0])
            self.assertEqual(os.listdir(q), [])
        finally:
            for k in ("DPW_NO_PIHOLE", "DPW_PIHOLE_DIR"):
                os.environ.pop(k, None)


if __name__ == "__main__":
    unittest.main()
