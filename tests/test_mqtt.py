# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos. MIT licence.
# Home Assistant over MQTT against a small fake broker, and the payloads of the new alert channels.
import importlib.util
import json
import os
import shutil
import socket
import struct
import sys
import tempfile
import threading
import unittest

SRC = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "src")
sys.path.insert(0, os.path.join(SRC, "bin"))


def load(name, base):
    os.environ["DPW_BASE"] = base
    spec = importlib.util.spec_from_file_location(name, os.path.join(SRC, "bin", name + ".py"))
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    sys.modules[name] = m
    return m


class Broker(threading.Thread):
    """Accepts connections, answers CONNECT with the given code and keeps every PUBLISH."""
    def __init__(self, code=0):
        super().__init__(daemon=True)
        self.code, self.pubs, self.connects = code, [], []
        self.s = socket.socket()
        self.s.bind(("127.0.0.1", 0))
        self.s.listen(5)
        self.port = self.s.getsockname()[1]
        self.start()

    def _read(self, c, n):
        out = b""
        while len(out) < n:
            b = c.recv(n - len(out))
            if not b:
                raise EOFError
            out += b
        return out

    def _packet(self, c):
        h = self._read(c, 1)[0]
        mult, n = 1, 0
        while True:
            b = self._read(c, 1)[0]
            n += (b & 127) * mult
            mult *= 128
            if not b & 128:
                break
        return h, self._read(c, n)

    def run(self):
        while True:
            try:
                c, _ = self.s.accept()
            except OSError:
                return
            try:
                while True:
                    h, body = self._packet(c)
                    if h >> 4 == 1:
                        self.connects.append(body)
                        c.sendall(bytes([0x20, 2, 0, self.code]))
                        if self.code:
                            break
                    elif h >> 4 == 3:
                        n = struct.unpack("!H", body[:2])[0]
                        self.pubs.append((body[2:2 + n].decode(), body[2 + n:].decode(), bool(h & 1)))
                    elif h >> 4 == 14:
                        break
            except (EOFError, OSError):
                pass
            c.close()


class Mqtt(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        os.makedirs(os.path.join(self.dir, "conf"))
        self.m = load("dpw_mqtt", self.dir)

    def tearDown(self):
        shutil.rmtree(self.dir)

    def conf(self, **kw):
        m = dict(self.m.DEFAULT, on=True, host="127.0.0.1", **kw)
        json.dump({"mqtt": m}, open(os.path.join(self.dir, "conf", "integrations.json"), "w"))

    def test_discovery_and_state(self):
        b = Broker()
        self.conf(port=b.port, user="ha", password="secret-pw")
        err = self.m.publish_state("Pi Hole", "33", "http://192.168.2.250:8099/", {"dns": "ON", "temp": 44.5, "queries": 1200}, ["pi-backup is not answering"])
        self.assertIsNone(err)
        import time
        time.sleep(0.3)
        topics = {t: (p, r) for t, p, r in b.pubs}
        cfg = json.loads(topics["homeassistant/binary_sensor/dpw_pi_hole/dns/config"][0])
        self.assertEqual(cfg["unique_id"], "dpw_pi_hole_dns")
        self.assertEqual(cfg["state_topic"], "dnspairwatch/dpw_pi_hole/state")
        self.assertEqual(cfg["device"]["sw_version"], "33")
        self.assertTrue(topics["homeassistant/binary_sensor/dpw_pi_hole/dns/config"][1])
        self.assertEqual(json.loads(topics["homeassistant/sensor/dpw_pi_hole/last_alert/config"][0])["state_topic"], "dnspairwatch/dpw_pi_hole/last_alert")
        self.assertEqual(json.loads(topics["dnspairwatch/dpw_pi_hole/state"][0])["temp"], 44.5)
        self.assertEqual(json.loads(topics["dnspairwatch/dpw_pi_hole/problems"][0])["count"], 1)
        self.assertEqual(topics["dnspairwatch/dpw_pi_hole/availability"][0], "online")
        self.assertIn(b"secret-pw", b.connects[0])
        self.assertIn(b"offline", b.connects[0])   # the will

    def test_refused_and_unreachable(self):
        b = Broker(code=4)
        self.conf(port=b.port)
        self.assertIn("wrong MQTT user or password", self.m.publish_state("x", "1", "", {}, []))
        s = socket.socket(); s.bind(("127.0.0.1", 0)); port = s.getsockname()[1]; s.close()
        self.conf(port=port)
        self.assertTrue(self.m.publish_state("x", "1", "", {}, []))

    def test_settings_checked(self):
        old = {"password": "kept"}
        c = self.m.clean({"on": True, "host": "mqtt.local", "port": 8883, "tls": True, "password": "********"}, old)
        self.assertEqual(c["password"], "kept")
        self.assertTrue(c["on"])
        for bad in ({"host": "a b"}, {"host": "h", "port": 70000}, {"host": "h", "base": "a b"}):
            with self.assertRaises(ValueError):
                self.m.clean(bad, old)
        self.assertEqual(self.m.masked({"password": "x"})["password"], "********")


class Channels(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        os.makedirs(os.path.join(self.dir, "conf"))
        self.w = load("dpw_watch", self.dir)
        self.sent = []
        self.w._http = lambda url, data=None, headers=None, method=None: (self.sent.append((url, json.loads(data) if data and data[:1] == b"{" else data, headers or {})) or (200, '{"status":0}'))

    def tearDown(self):
        shutil.rmtree(self.dir)

    def test_payloads(self):
        a = self.w.clean_alerts({"enabled": True, "channels": {
            "slack": {"on": True, "url": "https://hooks.slack.com/services/T/B/x"},
            "teams": {"on": True, "url": "https://prod-1.westeurope.logic.azure.com/workflows/x"},
            "discord": {"on": True, "url": "https://discord.com/api/webhooks/1/x"},
            "gotify": {"on": True, "url": "https://gotify.local", "token": "Abc.123"},
            "pushover": {"on": True, "user": "u" * 30, "token": "a" * 30},
            "pagerduty": {"on": True, "key": "R" * 32},
            "webhook": {"on": True, "url": "https://n8n.local/hook", "token": "tok"},
            "viber": {"on": True, "token": "4453b6ac1234567890-abcdef", "receiver": "01234567890A="}}})
        res = self.w.send_all(a, "DNS Pair Watch: problem", "pi-backup is not answering DNS", True, key="peer:192.168.2.251")
        self.assertEqual(set(res.values()), {"sent"}, res)
        by = {u.split("/")[2]: (body, h) for u, body, h in self.sent}
        self.assertIn("*DNS Pair Watch: problem*", by["hooks.slack.com"][0]["text"])
        card = by["prod-1.westeurope.logic.azure.com"][0]
        self.assertEqual(card["attachments"][0]["contentType"], "application/vnd.microsoft.card.adaptive")
        self.assertEqual(by["gotify.local"][1]["X-Gotify-Key"], "Abc.123")
        pd = by["events.pagerduty.com"][0]
        self.assertEqual(pd["event_action"], "trigger")
        self.assertIn("peer:192.168.2.251", pd["dedup_key"])
        self.assertEqual(by["n8n.local"][1]["Authorization"], "Bearer tok")
        self.assertEqual(by["n8n.local"][0]["kind"], "peer")
        self.assertEqual(by["chatapi.viber.com"][1]["X-Viber-Auth-Token"], "4453b6ac1234567890-abcdef")
        self.sent.clear()
        self.w.send_all(a, "DNS Pair Watch: back to normal", "pi-backup answers DNS again", False, only=["pagerduty"], key="peer:192.168.2.251")
        self.assertEqual(self.sent[0][1]["event_action"], "resolve")
        self.assertEqual(self.sent[0][1]["dedup_key"], pd["dedup_key"])
        # secrets are masked for the page and kept when sent back masked
        m = self.w.masked(a)
        self.assertEqual(m["channels"]["slack"]["url"], "********")
        self.w.save_alerts(a)
        b = self.w.clean_alerts(m)
        self.assertEqual(b["channels"]["slack"]["url"], a["channels"]["slack"]["url"])

    def test_wrong_addresses_refused(self):
        for ch in ({"slack": {"on": True, "url": "https://evil.example/x"}}, {"discord": {"on": True, "url": "http://discord.com/api/webhooks/1"}},
                   {"pagerduty": {"on": True, "key": "short"}}, {"teams": {"on": True, "url": ""}}):
            with self.assertRaises(ValueError):
                self.w.clean_alerts({"channels": ch})


if __name__ == "__main__":
    unittest.main()
