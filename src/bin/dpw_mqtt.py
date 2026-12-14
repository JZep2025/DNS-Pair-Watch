#!/usr/bin/env python3
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
"""Home Assistant over MQTT, with no library to install: a small MQTT 3.1.1 client that publishes, plus
Home Assistant's discovery messages, so every Pi shows up as a device with its sensors by itself.

Each Pi publishes about itself every two minutes. A sensor that stops getting news goes unavailable in
Home Assistant after ten minutes, which is how a Pi that died shows up there."""
import json
import os
import re
import socket
import ssl
import struct
import time

BASE = os.environ.get("DPW_BASE") or "/var/lib/dnspairwatch"
INTEGRATIONS = os.path.join(BASE, "conf", "integrations.json")
DEFAULT = {"on": False, "host": "", "port": 1883, "tls": False, "user": "", "password": "", "prefix": "homeassistant", "base": "dnspairwatch"}
SECRET = "********"
ME = socket.gethostname()   # the Pi's name from the settings, set by the web service on every round


def settings():
    try:
        with open(INTEGRATIONS) as f:
            m = json.load(f).get("mqtt") or {}
    except (OSError, ValueError):
        m = {}
    out = dict(DEFAULT)
    out.update({k: m[k] for k in DEFAULT if k in m})
    return out


def clean(new, old):
    """Checks MQTT settings from the page. A password sent back as ******** keeps the stored one."""
    if not isinstance(new, dict):
        raise ValueError("the MQTT settings must be an object")
    out = dict(DEFAULT)
    host = str(new.get("host", "")).strip()
    if host and not re.fullmatch(r"[A-Za-z0-9.:-]{1,100}", host):
        raise ValueError("the MQTT broker does not look right")
    try:
        port = int(new.get("port", 1883))
    except (TypeError, ValueError):
        raise ValueError("the MQTT port must be a number") from None
    if not 1 <= port <= 65535:
        raise ValueError("the MQTT port must be between 1 and 65535")
    for k, pat in (("prefix", r"[A-Za-z0-9_/-]{1,60}"), ("base", r"[A-Za-z0-9_/-]{1,60}")):
        v = str(new.get(k) or DEFAULT[k]).strip().strip("/")
        if not re.fullmatch(pat, v):
            raise ValueError(f"the MQTT {k} topic may only hold letters, digits, _, - and /")
        out[k] = v
    user = str(new.get("user", ""))
    pw = new.get("password", "")
    if pw == SECRET:
        pw = old.get("password", "")
    if len(user) > 100 or not isinstance(pw, str) or len(pw) > 200:
        raise ValueError("the MQTT user or password is too long")
    out.update(on=bool(new.get("on")) and bool(host), host=host, port=port, tls=bool(new.get("tls")), user=user, password=pw)
    return out


def masked(m):
    m = dict(m)
    if m.get("password"):
        m["password"] = SECRET
    return m


# ---- the client: CONNECT, PUBLISH at QoS 0, DISCONNECT

def _len(n):
    out = b""
    while True:
        b, n = n % 128, n // 128
        out += bytes([b | (0x80 if n else 0)])
        if not n:
            return out


def _str(s):
    b = s.encode() if isinstance(s, str) else s
    return struct.pack("!H", len(b)) + b


def _packet(kind, body):
    return bytes([kind]) + _len(len(body)) + body


class Client:
    def __init__(self, m, client_id, will=None):
        self.m = m
        raw = socket.create_connection((m["host"], int(m["port"])), timeout=10)
        if m.get("tls"):
            raw = ssl.create_default_context().wrap_socket(raw, server_hostname=m["host"])
        self.s = raw
        flags, payload = 0x02, _str(client_id)
        if will:
            flags |= 0x04 | 0x20          # a will at QoS 0, kept by the broker
            payload += _str(will[0]) + _str(will[1])
        if m.get("user"):
            flags |= 0x80
            payload += _str(m["user"])
            if m.get("password"):
                flags |= 0x40
                payload += _str(m["password"])
        try:
            self._connect(flags, payload)
        except BaseException:
            self.s.close()
            raise

    def _connect(self, flags, payload):
        self.s.sendall(_packet(0x10, _str("MQTT") + bytes([4, flags]) + struct.pack("!H", 60) + payload))
        ack = self._read(4)
        if len(ack) < 4 or ack[0] != 0x20:
            raise OSError("the broker did not answer like an MQTT broker")
        if ack[3]:
            raise OSError({1: "the broker does not speak MQTT 3.1.1", 2: "the broker refused the client id", 3: "the broker is not available",
                           4: "wrong MQTT user or password", 5: "not allowed by the broker"}.get(ack[3], f"refused, code {ack[3]}"))

    def _read(self, n):
        out = b""
        while len(out) < n:
            b = self.s.recv(n - len(out))
            if not b:
                break
            out += b
        return out

    def publish(self, topic, payload, retain=False):
        if not isinstance(payload, (bytes, str)):
            payload = json.dumps(payload, separators=(",", ":"))
        body = _str(topic) + (payload.encode() if isinstance(payload, str) else payload)
        self.s.sendall(_packet(0x30 | (1 if retain else 0), body))

    def close(self):
        try:
            self.s.sendall(b"\xe0\x00")
        finally:
            self.s.close()


# ---- what each Pi tells Home Assistant

def node(name):
    return "dpw_" + re.sub(r"[^a-z0-9]+", "_", name.lower()).strip("_")


SENSORS = [
    # component, key, name, extra
    ("binary_sensor", "dns", "DNS answering", {"device_class": "connectivity"}),
    ("binary_sensor", "serving", "Holds the shared address", {"icon": "mdi:ip-network"}),
    ("binary_sensor", "problem", "Problem", {"device_class": "problem", "json_attributes_topic": "{base}/{node}/problems"}),
    ("sensor", "temp", "Processor temperature", {"device_class": "temperature", "unit_of_measurement": "°C", "state_class": "measurement"}),
    ("sensor", "ms", "DNS answer time", {"unit_of_measurement": "ms", "state_class": "measurement", "icon": "mdi:timer-outline"}),
    ("sensor", "queries", "Queries today", {"state_class": "total_increasing", "icon": "mdi:dns"}),
    ("sensor", "blocked", "Blocked today", {"state_class": "total_increasing", "icon": "mdi:shield-check"}),
    ("sensor", "blocked_pct", "Blocked share today", {"unit_of_measurement": "%", "state_class": "measurement", "icon": "mdi:percent"}),
    ("sensor", "updates", "System updates waiting", {"icon": "mdi:package-up"}),
    ("sensor", "uptime", "Up since", {"device_class": "timestamp"}),
    ("sensor", "suspicious", "Suspicious names today", {"icon": "mdi:incognito"}),
    ("sensor", "last_alert", "Last alert", {"icon": "mdi:bell-alert", "state_topic": "{base}/{node}/last_alert", "value_template": "{{ value }}"}),
]


def discovery(m, name, version, url):
    n = node(name)
    dev = {"identifiers": [n], "name": f"{name} (DNS Pair Watch)", "manufacturer": "DNS Pair Watch", "model": "Pi-hole",
           "sw_version": str(version), "configuration_url": url}
    out = []
    for comp, key, label, extra in SENSORS:
        cfg = {"name": label, "unique_id": f"{n}_{key}", "object_id": f"{n}_{key}", "state_topic": f"{m['base']}/{n}/state",
               "value_template": "{{ value_json.%s }}" % key, "availability_topic": f"{m['base']}/{n}/availability", "device": dev}
        if key != "last_alert":
            cfg["expire_after"] = 600
        if comp == "binary_sensor":
            cfg.update(payload_on="ON", payload_off="OFF")
        for k, v in extra.items():
            cfg[k] = v.format(base=m["base"], node=n) if isinstance(v, str) else v
        out.append((f"{m['prefix']}/{comp}/{n}/{key}/config", cfg))
    return out


def publish_state(name, version, url, state, problems):
    """One visit to the broker: discovery, then the state, then this Pi's current problems. Returns None or the error."""
    m = settings()
    if not m["on"]:
        return None
    n = node(name)
    try:
        c = Client(m, f"{n}-{os.getpid()}", will=(f"{m['base']}/{n}/availability", "offline"))
        try:
            for topic, cfg in discovery(m, name, version, url):
                c.publish(topic, cfg, retain=True)
            c.publish(f"{m['base']}/{n}/availability", "online", retain=True)
            c.publish(f"{m['base']}/{n}/state", state, retain=True)
            c.publish(f"{m['base']}/{n}/problems", {"problems": problems, "count": len(problems)}, retain=True)
        finally:
            c.close()
        return None
    except (OSError, ValueError) as e:
        return str(e)[:200] or type(e).__name__


def alert(title, text, urgent, key=""):
    """An alert as an MQTT message, for an automation in Home Assistant, and as the Last alert sensor."""
    m = settings()
    if not m["on"]:
        raise RuntimeError("MQTT is not set up under Integrations")
    n = node(ME)
    c = Client(m, f"{n}-alert-{os.getpid()}")
    try:
        msg = {"title": title, "text": text, "urgent": bool(urgent), "kind": key.split(":")[0] if key else "", "ts": int(time.time())}
        c.publish(f"{m['base']}/{n}/alert", msg)
        c.publish(f"{m['base']}/{n}/last_alert", f"{title}: {text}"[:250], retain=True)
    finally:
        c.close()
