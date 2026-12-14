#!/usr/bin/env python3
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
"""Feeds a SIEM: every audit entry, every alert and every finding, as one JSON shape.

Three ways out, any combination:
* syslog (RFC 5424) to Wazuh, Splunk, Graylog or Elastic, with the message as JSON or as CEF;
* Splunk's HTTP Event Collector (HEC);
* a JSON lines file on the Pi, for a Wazuh or Elastic agent installed there to collect.

Nothing here ever holds up the dashboard: HEC goes through a small queue in the background, syslog has a short
timeout, and a full queue drops the oldest events rather than waiting."""
import collections
import datetime
import json
import os
import socket
import ssl
import threading
import time
import urllib.request

BASE = os.environ.get("DPW_BASE") or "/var/lib/dnspairwatch"
EVENTS_DIR = os.path.join(BASE, "events")
EVENTS_FILE = os.path.join(EVENTS_DIR, "events.jsonl")
STATE = os.path.join(BASE, "conf", "siem_state.json")
MAX_FILE = 10 * 1024 * 1024
VERSION = "?"

# severity (0 to 10, as CEF counts) and MITRE ATT&CK techniques for every kind of alert
KINDS = {
    "dns": (8, []), "peer": (7, []), "vip": (4, []), "hot": (6, []), "sync": (5, []), "storage": (6, []), "maint": (3, []),
    "cert": (5, []), "gravity": (4, []), "fleet": (6, []),
    "threat": (8, []), "nrd": (5, ["T1583.001"]), "canary": (9, ["T1018"]), "host": (8, []), "dhcp": (8, ["T1557.003"]),
    "ra": (6, ["T1557"]), "device": (4, ["T1200"]), "bypass": (6, ["T1572"]), "scan": (5, ["T1595"]),
}
DEFAULT = {"format": "json", "findings": True, "jsonfile": False,
           "hec": {"on": False, "url": "", "token": "", "verify": True}}


def settings(integ):
    s = json.loads(json.dumps(DEFAULT))
    got = (integ or {}).get("siem") or {}
    if got.get("format") in ("json", "cef"):
        s["format"] = got["format"]
    for k in ("findings", "jsonfile"):
        if k in got:
            s[k] = bool(got[k])
    h = got.get("hec") or {}
    s["hec"].update({k: h[k] for k in ("on", "url", "token", "verify") if k in h})
    return s


def event(kind, text, host, ts=None, typ="alert", key="", mitre=None, severity=None, extra=None):
    sev, mit = KINDS.get(kind, (5, []))
    e = {"ts": int(ts or time.time()), "host": host, "source": "dnspairwatch", "type": typ, "kind": kind,
         "severity": sev if severity is None else severity, "text": text, "key": key or kind,
         "mitre": sorted(set((mitre or []) + mit)), "version": VERSION}
    if extra:
        e.update({k: v for k, v in extra.items() if k not in e})
    return e


# ---- CEF: https://www.microfocus.com/documentation/arcsight/ (Common Event Format, version 0)

def _cef_h(v):
    return str(v).replace("\\", "\\\\").replace("|", "\\|").replace("\r", " ").replace("\n", " ")


def _cef_x(v):
    return str(v).replace("\\", "\\\\").replace("=", "\\=").replace("\r", "\\r").replace("\n", "\\n")


def cef(e):
    sig = f"{e['type']}.{e['kind']}"
    ext = {"rt": e["ts"] * 1000, "dvchost": e["host"], "cat": e["kind"], "msg": e["text"][:1000]}
    if e.get("ip"):
        ext["src"] = e["ip"]
    if e.get("user"):
        ext["suser"] = e["user"]
    if e.get("result"):
        ext["outcome"] = e["result"]
    if e.get("mitre"):
        ext["cs1Label"], ext["cs1"] = "mitreAttack", ",".join(e["mitre"])
    if e.get("domain"):
        ext["cs2Label"], ext["cs2"] = "domain", e["domain"]
    if e.get("key"):
        ext["cs3Label"], ext["cs3"] = "key", e["key"]
    head = "|".join(_cef_h(x) for x in ("CEF:0", "John Zeppos", "DNS Pair Watch", e.get("version", "?"), sig, e["text"][:120], e["severity"]))
    return head + "|" + " ".join(f"{k}={_cef_x(v)}" for k, v in ext.items())


def syslog_line(e, fmt):
    pri = 16 * 8 + (4 if e["severity"] >= 7 else 5 if e["severity"] >= 5 else 6)
    ts = datetime.datetime.fromtimestamp(e["ts"]).astimezone().isoformat()
    body = cef(e) if fmt == "cef" else json.dumps(e, sort_keys=True, ensure_ascii=False)
    return f"<{pri}>1 {ts} {e['host']} dnspairwatch - {e['type']}.{e['kind']} - {body}"


def send_syslog(sl, line):
    try:
        if sl.get("proto") == "tcp":
            with socket.create_connection((sl["host"], int(sl.get("port", 514))), timeout=3) as s:
                data = line.encode()
                s.sendall(str(len(data)).encode() + b" " + data)
        else:
            fam, _, _, _, addr = socket.getaddrinfo(sl["host"], int(sl.get("port", 514)), type=socket.SOCK_DGRAM)[0]
            with socket.socket(fam, socket.SOCK_DGRAM) as s:
                s.sendto(line.encode()[:8000], addr)
        return None
    except (OSError, ValueError) as e:
        return str(e)[:200]


def write_file(e):
    try:
        os.makedirs(EVENTS_DIR, mode=0o755, exist_ok=True)
        if os.path.exists(EVENTS_FILE) and os.path.getsize(EVENTS_FILE) > MAX_FILE:
            if os.path.exists(EVENTS_FILE + ".1"):
                os.replace(EVENTS_FILE + ".1", EVENTS_FILE + ".2")
            os.replace(EVENTS_FILE, EVENTS_FILE + ".1")
        with open(EVENTS_FILE, "a") as f:
            f.write(json.dumps(e, sort_keys=True, ensure_ascii=False) + "\n")
        os.chmod(EVENTS_FILE, 0o644)
    except OSError:
        pass


# ---- Splunk HTTP Event Collector, sent in batches from a background thread

_q = collections.deque(maxlen=2000)
_cv = threading.Condition()
_hec_state = {"error": None, "sent": 0, "thread": None, "conf": None}


def _hec_post(conf, batch):
    url = conf["url"].rstrip("/")
    if not url.endswith("/services/collector/event") and not url.endswith("/services/collector"):
        url += "/services/collector/event"
    body = "\n".join(json.dumps({"time": e["ts"], "host": e["host"], "source": "dnspairwatch", "sourcetype": "dnspairwatch:json",
                                 "event": e}, ensure_ascii=False) for e in batch).encode()
    req = urllib.request.Request(url, data=body, method="POST", headers={"Authorization": "Splunk " + conf["token"],
                                                                          "Content-Type": "application/json"})
    ctx = ssl.create_default_context()
    if not conf.get("verify", True):
        ctx.check_hostname, ctx.verify_mode = False, ssl.CERT_NONE
    with urllib.request.urlopen(req, timeout=10, context=ctx if url.startswith("https") else None) as r:
        r.read(500)


def _hec_loop():
    while True:
        with _cv:
            while not _q:
                _cv.wait()
            batch = [_q.popleft() for _ in range(min(len(_q), 100))]
            conf = _hec_state["conf"]
        if not conf or not conf.get("on") or not conf.get("url") or not conf.get("token"):
            continue
        for attempt in range(3):
            try:
                _hec_post(conf, batch)
                _hec_state["error"], _hec_state["sent"] = None, _hec_state["sent"] + len(batch)
                break
            except Exception as ex:
                _hec_state["error"] = str(ex)[:200]
                time.sleep(2 * (attempt + 1))


def hec_queue(conf, e):
    with _cv:
        _hec_state["conf"] = conf
        if _hec_state["thread"] is None:
            _hec_state["thread"] = threading.Thread(target=_hec_loop, daemon=True)
            _hec_state["thread"].start()
        _q.append(e)
        _cv.notify()


def hec_test(conf, host):
    try:
        _hec_post(conf, [event("scan", "DNS Pair Watch test event", host, typ="test")])
        return None
    except Exception as ex:
        return str(ex)[:200]


def emit(integ, e):
    """Sends one event every way that is switched on. Audit entries go by syslog whenever syslog is on; alerts and
    findings only when the findings switch is on too."""
    s = settings(integ)
    sl = (integ or {}).get("syslog") or {}
    if e["type"] != "audit" and not s["findings"]:
        return
    if sl.get("on") and sl.get("host"):
        send_syslog(sl, syslog_line(e, s["format"]))
    if s["hec"].get("on") and s["hec"].get("url") and s["hec"].get("token"):
        hec_queue(s["hec"], e)
    if s["jsonfile"]:
        write_file(e)


def feed(integ, host, cond, events, now=None, state_path=STATE):
    """Turns the alert engine's conditions and events into SIEM events, each once: a condition when it starts and
    when it ends, an event the first time its key is seen. Returns them, sent or not, for the link API's findings."""
    now = now or time.time()
    s = settings(integ)
    try:
        with open(state_path) as f:
            st = json.load(f)
    except (OSError, ValueError):
        st = {"cond": {}, "seen": {}}
    out = []
    for k, v in cond.items():
        bad, text = bool(v[0]), v[1]
        meta = v[3] if len(v) > 3 and isinstance(v[3], dict) else {}
        if bad != bool(st["cond"].get(k)):
            kind = k.split(":")[0]
            out.append(event(kind, text if bad else "back to normal: " + text, host, now, typ="alert" if bad else "resolved", key=k,
                             mitre=meta.get("mitre"), severity=None if bad else 1, extra={x: meta[x] for x in ("ip", "domain") if x in meta}))
            st["cond"][k] = bad
    for ev in events:
        kind, text = ev[0], ev[1]
        key = f"{kind}:{ev[2] if len(ev) > 2 else text}"
        if key in st["seen"]:
            continue
        meta = ev[3] if len(ev) > 3 and isinstance(ev[3], dict) else {}
        st["seen"][key] = now
        out.append(event(kind, text, host, now, typ=meta.get("type", "alert"), key=key, mitre=meta.get("mitre"),
                         extra={x: meta[x] for x in ("ip", "domain", "mac") if x in meta}))
    st["seen"] = {k: t for k, t in st["seen"].items() if now - t < 30 * 86400}
    tmp = state_path + ".tmp"
    with open(tmp, "w") as f:
        json.dump(st, f)
    os.replace(tmp, state_path)
    # every finding is worked out even with the findings switch off, because linked systems read them from this Pi
    if s["findings"]:
        for e in out:
            emit(integ, e)
    return out


def from_audit(a):
    """An audit entry as a SIEM event."""
    bad = a.get("result") in ("failed", "locked", "refused", "held")
    sev = 6 if bad else 2
    if a.get("event", "").startswith(("login", "mfa", "user", "password")) and bad:
        sev = 7
    e = event("audit", f"{a.get('event')} {a.get('result')}: {a.get('detail', '')}".strip(), a.get("host", ""), a.get("ts"), typ="audit",
              key=a.get("event", ""), severity=sev, extra={"event": a.get("event"), "result": a.get("result"), "user": a.get("user"),
                                                          "ip": a.get("ip"), "target": a.get("target"), "seq": a.get("seq")})
    if a.get("event", "").startswith("login") and bad:
        e["mitre"] = ["T1110"]
    return e
