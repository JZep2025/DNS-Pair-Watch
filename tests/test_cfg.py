# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos. MIT licence.
"""Settings with any number of Pis, sites with their own shared address, and IPv6."""
import os
import sys
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "src", "bin"))
import dpw_cfg as cfg  # noqa: E402

FOUR = {"pis": [{"name": "main", "ip": "192.168.2.250", "site": "Home"}, {"name": "backup", "ip": "192.168.2.251", "site": "Home"},
                {"name": "third", "ip": "fd00::0:53", "site": "Home"}, {"name": "office", "ip": "10.8.0.2", "site": "Office"}],
        "sites": [{"name": "Home", "shared_ip": "192.168.2.252"}, {"name": "Office", "shared_ip": "[fd00:1::53]"}]}


class Cfg(unittest.TestCase):
    def test_old_pair_settings_become_one_site(self):
        c = cfg.clean({"pis": [{"name": "a", "ip": "10.0.0.1"}, {"name": "b", "ip": "10.0.0.2"}], "shared_ip": "10.0.0.9"})
        self.assertEqual(c["sites"], [{"name": "Home", "shared_ip": "10.0.0.9"}])
        self.assertEqual([p["site"] for p in c["pis"]], ["Home", "Home"])
        self.assertEqual(c["shared_ip"], "10.0.0.9")

    def test_sites_and_ipv6(self):
        c = cfg.clean(FOUR)
        self.assertEqual(c["pis"][2]["ip"], "fd00::53", "written in its short form")
        self.assertEqual(c["sites"][1]["shared_ip"], "fd00:1::53", "brackets are taken off")
        self.assertEqual(cfg.mates(c, 0), [1, 2])
        self.assertEqual(cfg.mates(c, 3), [], "alone at its site")
        self.assertEqual(cfg.shared_of(c, 3), "fd00:1::53")
        self.assertEqual(cfg.url(dict(c, port=8099), 2, "/x"), "http://[fd00::53]:8099/x")
        self.assertEqual(cfg.whoami(c, {"10.8.0.2", "127.0.0.1"}), 3)

    def test_refusals(self):
        bad = [
            {"pis": []},
            {"pis": [{"ip": f"10.0.0.{k}"} for k in range(1, 10)]},
            {"pis": [{"ip": "10.0.0.1"}, {"ip": "10.0.0.1"}]},
            {"pis": [{"ip": "10.0.0.1"}], "shared_ip": "10.0.0.1"},
            {"pis": [{"ip": "10.0.0.1", "site": "A"}, {"ip": "10.0.0.2", "site": "B"}],
             "sites": [{"name": "A", "shared_ip": "10.0.0.9"}, {"name": "B", "shared_ip": "10.0.0.9"}]},
            {"pis": [{"ip": "fd00::zz"}]},
        ]
        for b in bad:
            with self.assertRaises(ValueError, msg=str(b)):
                cfg.clean(b)

    def test_one_reporter(self):
        c = cfg.clean(FOUR)
        self.assertEqual(cfg.reporter(c, 1, {0: True, 2: True, 3: True}), 0, "the first Pi that answers reports")
        self.assertEqual(cfg.reporter(c, 1, {0: False, 2: True, 3: True}), 2, "the next one when the first is down too")
        self.assertIsNone(cfg.reporter(c, 1, {}))


class DnsName(unittest.TestCase):
    def test_dns_name(self):
        import dpw_cfg as cfgm
        c = cfgm.clean({"pis": [{"name": "a", "ip": "192.168.2.250", "dns_name": "PiHole.Example.org."}, {"name": "b", "ip": "192.168.2.251"}], "https": True})
        self.assertEqual(c["pis"][0]["dns_name"], "pihole.example.org")
        self.assertNotIn("dns_name", c["pis"][1])
        self.assertEqual(cfgm.url(c, 0, "/x"), f"https://pihole.example.org:{c['port']}/x")
        self.assertEqual(cfgm.url(c, 1, "/x"), f"https://192.168.2.251:{c['port']}/x")
        c["https"] = False
        self.assertEqual(cfgm.url(c, 0, "/x"), f"http://192.168.2.250:{c['port']}/x")
        for bad in ("pihole", "a b.org", "-x.example.org", "x" * 300 + ".org"):
            with self.assertRaises(ValueError):
                cfgm.clean({"pis": [{"name": "a", "ip": "192.168.2.250", "dns_name": bad}]})


if __name__ == "__main__":
    unittest.main()
