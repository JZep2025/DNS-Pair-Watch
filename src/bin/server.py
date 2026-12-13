#!/usr/bin/env python3
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
#
# Serves the dashboard and this Pi's history, over HTTP or HTTPS, on the port set in conf/config.json (8099 by default).
# Read endpoints: /api/config, /api/ca, /api/me, /api/users, /api/audit, /api/stats, /api/latest, /api/raw, /api/hourly, /api/events, /api/upstreams, /api/backups, /info.json
# Sign in: /api/login, /api/logout, /api/password. Operators: /api/gravity, /api/action, /api/backup (download).
# Admins: /api/config (save), /api/cert, /api/users, /api/unlock. /api/refresh needs no sign in.
# Every change and every sign in is written to the hash chained audit trail.
import base64
import bisect
import functools
import hashlib
import hmac
import http.server
import ipaddress
import json
import os
import re
import socket
import sqlite3
import ssl
import subprocess
import sys
import threading
import time
import urllib.parse

LIB = os.environ.get("DPW_LIB") or "/usr/local/lib/dnspairwatch"
sys.path.insert(0, LIB)
import dpw_sec as sec  # noqa: E402  users, roles, sessions, audit trail and the private CA
import dpw_watch as watch  # noqa: E402  alerts, noisy devices, device drill down
import dpw_backup as bkp  # noqa: E402  backup destinations
import dpw_qr  # noqa: E402  the QR code an authenticator app scans
import dpw_report  # noqa: E402  the monthly availability report
import dpw_maint  # noqa: E402  the maintenance window
import ssl as _ssl  # noqa: E402
import urllib.request  # noqa: E402

WWW = os.environ.get("DPW_WWW") or os.environ.get("PIWATCH_WWW") or "/var/lib/dnspairwatch/www"
BASE = os.path.dirname(WWW)
CONFIG = os.path.join(BASE, "conf", "config.json")     # the settings, written by the installer and the Settings panel
TLS = os.path.join(BASE, "tls")                        # cert.pem and key.pem for HTTPS
RAW = os.path.join(WWW, "data.csv")
UPS = os.path.join(BASE, "upstreams.csv")
GAP = 300  # seconds without a sample that count as the Pi being off
SPOOLDIR = os.path.join(BASE, "spool")                 # requests picked up by the root services
GSTATE = os.path.join(WWW, "gravity.json")
ASTATE = os.path.join(WWW, "action.json")
BACKUPS = os.path.join(BASE, "backups")
ACTIONS = {"pihole-up", "apt-update", "apt-upgrade", "eeprom-update", "docker-update", "dpw-update", "proxy-servers", "nebula-sync", "reboot", "backup", "backup-test", "failover-drill"}
NO_PEER = {"backup", "backup-test", "dpw-update"}      # tasks that cannot interrupt DNS
_last_refresh = [0.0]


DEFAULTS = {
    "pis": [{"name": "Pi 1", "role": "Primary", "ip": "", "ssh_user": ""}, {"name": "Pi 2", "role": "Secondary", "ip": "", "ssh_user": ""}],
    "shared_ip": "", "port": 8099, "https": False, "hot": 70, "alert": 80, "login_to_view": False,
}


def _ip(v, empty_ok=True):
    v = (v or "").strip() if isinstance(v, str) else None
    if v is None:
        raise ValueError("an address must be text")
    if not v:
        if empty_ok:
            return ""
        raise ValueError("an address is missing")
    try:
        return str(ipaddress.IPv4Address(v))
    except ValueError:
        raise ValueError(f"{v} is not an IPv4 address like 192.168.1.10") from None


def _text(v, most, what):
    if not isinstance(v, str) or any(ord(c) < 32 for c in v) or len(v.strip()) > most:
        raise ValueError(f"{what} must be plain text of at most {most} characters")
    return v.strip()


def _int(v, what):
    try:
        return int(v)
    except (ValueError, TypeError):
        raise ValueError(f"{what} must be a whole number") from None


def clean_config(c):
    """Checks a settings object field by field and returns a clean copy, or raises ValueError with the reason."""
    if not isinstance(c, dict):
        raise ValueError("settings must be an object")
    pis = c.get("pis")
    if not isinstance(pis, list) or len(pis) != 2 or not all(isinstance(p, dict) for p in pis):
        raise ValueError("there must be exactly two Pis")
    out_pis = []
    for n, p in enumerate(pis, 1):
        q = {"name": _text(p.get("name", ""), 40, f"the name of Pi {n}") or f"Pi {n}",
             "role": _text(p.get("role", ""), 20, f"the role of Pi {n}"),
             "ip": _ip(p.get("ip", "")),
             "ssh_user": _text(p.get("ssh_user", ""), 32, f"the SSH user of Pi {n}")}
        if q["ssh_user"] and not re.fullmatch(r"[a-z_][a-z0-9_.-]{0,31}", q["ssh_user"]):
            raise ValueError(f"the SSH user of Pi {n} must be a Linux user name such as pi")
        if p.get("port") not in (None, ""):
            q["port"] = _int(p["port"], f"the port of Pi {n}")
            if not 1024 <= q["port"] <= 65535:
                raise ValueError(f"the port of Pi {n} must be between 1024 and 65535")
        out_pis.append(q)
    if out_pis[0]["ip"] and out_pis[0]["ip"] == out_pis[1]["ip"] and out_pis[0].get("port") == out_pis[1].get("port"):
        raise ValueError("the two Pis cannot have the same address")
    shared = _ip(c.get("shared_ip", ""))
    if shared and shared in (out_pis[0]["ip"], out_pis[1]["ip"]):
        raise ValueError("the shared address must differ from the addresses of the Pis")
    port = _int(c.get("port", 8099), "the port")
    if not 1024 <= port <= 65535:
        raise ValueError("the port must be between 1024 and 65535")
    https = c.get("https", False)
    if not isinstance(https, bool):
        raise ValueError("HTTPS must be on or off")
    hot, alert = _int(c.get("hot", 70), "the warning temperature"), _int(c.get("alert", 80), "the alarm temperature")
    if not 40 <= hot <= 95 or not hot < alert <= 100:
        raise ValueError("the warning temperature must be 40 to 95 and the alarm higher, at most 100")
    view = c.get("login_to_view", False)
    if not isinstance(view, bool):
        raise ValueError("sign in to view must be on or off")
    return {"pis": out_pis, "shared_ip": shared, "port": port, "https": https, "hot": hot, "alert": alert, "login_to_view": view}


def load_config():
    try:
        return clean_config(json.load(open(CONFIG)))
    except (OSError, ValueError, TypeError):
        return json.loads(json.dumps(DEFAULTS))


def save_config(c):
    tmp = CONFIG + ".tmp"
    with open(tmp, "w") as f:
        json.dump(c, f, indent=1)
    os.chmod(tmp, 0o644)
    os.replace(tmp, CONFIG)


def cert_paths():
    return os.path.join(TLS, "cert.pem"), os.path.join(TLS, "key.pem")


def cert_info():
    cert, key = cert_paths()
    if not (os.path.isfile(cert) and os.path.isfile(key)):
        return {"ca": sec.ca_info()} if sec.ca_info() else None
    out = subprocess.run(["openssl", "x509", "-in", cert, "-noout", "-enddate", "-subject", "-ext", "subjectAltName"],
                         capture_output=True, text=True, timeout=10).stdout
    end = re.search(r"notAfter=(.+)", out)
    issuer_self = subprocess.run(["openssl", "x509", "-in", cert, "-noout", "-issuer", "-subject"],
                                 capture_output=True, text=True, timeout=10).stdout.splitlines()
    self_signed = len(issuer_self) == 2 and issuer_self[0].split("=", 1)[1:] == issuer_self[1].split("=", 1)[1:]
    names = re.findall(r"(?:IP Address|DNS):([^,\s]+)", out)
    try:
        expires = int(ssl.cert_time_to_seconds(end.group(1).strip())) if end else None
    except ValueError:
        expires = None
    issuer = subprocess.run(["openssl", "x509", "-in", cert, "-noout", "-issuer"], capture_output=True, text=True, timeout=10).stdout
    ca = sec.ca_info()
    return {"expires": expires, "names": names, "self_signed": self_signed,
            "by_ca": bool(ca and ca["name"] and ca["name"] in issuer), "ca": ca}


def pair_addresses(c):
    names = set()
    try:
        names.update(subprocess.run(["hostname", "-I"], capture_output=True, text=True, timeout=5).stdout.split())
    except (OSError, subprocess.SubprocessError):
        pass
    names.update(x for x in [c["shared_ip"], c["pis"][0]["ip"], c["pis"][1]["ip"], "127.0.0.1"] if x)
    return sorted(n for n in names if ":" not in n)


def make_cert(c):
    """A certificate for this Pi's own addresses and the shared one, signed by this Pi's private CA.
    Trust the CA once on each device and every renewal after that is trusted without a warning."""
    addrs = pair_addresses(c)
    sec.ensure_ca(addrs)
    sec.issue_cert(addrs, *cert_paths())


def renew_loop():
    """Once a day: a certificate from this Pi's CA that ends within 30 days is renewed and the server restarts."""
    while True:
        time.sleep(86400)
        try:
            i = cert_info() or {}
            if SERVING_HTTPS and i.get("by_ca") and i.get("expires") and i["expires"] - time.time() < 30 * 86400:
                make_cert(load_config())
                sec.audit("cert.renew", "ok", "system", "", "certificate renewed by this Pi's CA")
                restart_soon()
        except Exception as e:
            sec.audit("cert.renew", "failed", "system", "", str(e)[:200])


def restart_soon():
    """The service manager starts the server again within seconds, with the new port or protocol."""
    threading.Timer(1.0, os._exit, (0,)).start()


class TailCsv:
    """Keeps a CSV file parsed in memory and reads only what was appended since the last call."""

    def __init__(self, path, parse):
        self.path, self.parse = path, parse
        self.lock = threading.Lock()
        self.reset(None)

    def reset(self, ino):
        self.ino, self.pos, self.head, self.rows, self.ts = ino, 0, None, [], []

    def get(self):
        with self.lock:
            try:
                st = os.stat(self.path)
            except FileNotFoundError:
                return self.rows
            if self.ino != st.st_ino or st.st_size < self.pos:
                self.reset(st.st_ino)
            if st.st_size > self.pos:
                with open(self.path, "rb") as f:
                    f.seek(self.pos)
                    while True:
                        raw = f.readline()
                        if not raw.endswith(b"\n"):
                            break
                        self.pos += len(raw)
                        line = raw.decode(errors="ignore")
                        if self.head is None:
                            self.head = line.strip().split(",")
                            continue
                        v = line.rstrip("\n").split(",")
                        if len(v) > len(self.head) or len(v) < 2:
                            continue
                        try:
                            r = self.parse(dict(zip(self.head, v)))
                        except (ValueError, KeyError):
                            continue
                        if r and (not self.ts or r[0] >= self.ts[-1]):
                            self.rows.append(r)
                            self.ts.append(r[0])
            return self.rows

    def window(self, frm, to):
        rs = self.get()
        return rs[bisect.bisect_left(self.ts, frm):bisect.bisect_right(self.ts, to)]


def _f(r, k, conv):
    v = r.get(k)
    return conv(v) if v not in (None, "") else None


COLS = ["ts", "temp", "dns_ok", "dns_ms", "throttled", "ph_updates", "os_updates", "uptime",
        "fan_rpm", "volts", "watts", "nvme_temp", "vip"]


def _data(r):
    return (
        int(r["ts"]), _f(r, "temp", float), r.get("dns_ok") == "1", _f(r, "dns_ms", int),
        r.get("throttled") or "", int(r.get("ph_updates") or 0), int(r.get("os_updates") or 0),
        _f(r, "uptime", int), _f(r, "fan_rpm", int), _f(r, "volts", float), _f(r, "watts", float),
        _f(r, "nvme_temp", float), _f(r, "vip", int),
    )


def _ups(r):
    return (int(r["ts"]), r["provider"], _f(r, "doh_ms", float), _f(r, "dns53_ms", float))


DATA = TailCsv(RAW, _data)
UPSTREAMS = TailCsv(UPS, _ups)


def raw_csv(frm, to):
    out = [",".join(COLS)]
    for r in DATA.window(frm, to):
        out.append(",".join("" if x is None else ("1" if x is True else "0" if x is False else str(x)) for x in r))
    return "\n".join(out) + "\n"


def hourly_csv(frm, to):
    buckets = {}
    for r in DATA.window(frm, to):
        h = r[0] - r[0] % 3600
        b = buckets.setdefault(h, [0, 0, [], []])
        b[0] += 1
        b[1] += 1 if r[2] else 0
        if r[1] is not None:
            b[2].append(r[1])
        if r[3] is not None and r[2]:
            b[3].append(r[3])
    out = ["ts,temp_avg,temp_max,dns_ok_pct,ms_avg,ms_max,samples"]
    for h in sorted(buckets):
        n, ok, t, m = buckets[h]
        out.append(",".join([
            str(h), f"{sum(t) / len(t):.1f}" if t else "", f"{max(t):.1f}" if t else "",
            f"{100 * ok / n:.0f}", f"{sum(m) / len(m):.0f}" if m else "", str(max(m)) if m else "", str(n),
        ]))
    return "\n".join(out) + "\n"


def upstreams_csv(frm, to):
    """Raw probes for short periods, hourly averages and failure shares for long ones."""
    rs = UPSTREAMS.window(frm, to)
    if to - frm <= 8 * 86400:
        out = ["ts,provider,doh_ms,dns53_ms"]
        for ts, p, d, n in rs:
            out.append(f"{ts},{p},{'' if d is None else d},{'' if n is None else n}")
        return "\n".join(out) + "\n"
    buckets = {}
    for ts, p, d, n in rs:
        b = buckets.setdefault((ts - ts % 3600, p), [0, [], 0, [], 0])
        b[0] += 1
        if d is None:
            b[2] += 1
        else:
            b[1].append(d)
        if n is None:
            b[4] += 1
        else:
            b[3].append(n)
    out = ["ts,provider,doh_ms,dns53_ms,doh_fail_pct,dns53_fail_pct"]
    for (h, p) in sorted(buckets):
        c, d, df, n, nf = buckets[(h, p)]
        out.append(",".join([str(h), p, f"{sum(d) / len(d):.0f}" if d else "", f"{sum(n) / len(n):.0f}" if n else "",
                             f"{100 * df / c:.0f}", f"{100 * nf / c:.0f}"]))
    return "\n".join(out) + "\n"


def energy(frm, to):
    """Watt hours between frm and to from the power samples, skipping gaps."""
    wh, secs, prev = 0.0, 0, None
    for r in DATA.window(frm, to):
        if r[10] is None:
            prev = None
            continue
        if prev and r[0] - prev[0] <= GAP:
            dt = r[0] - prev[0]
            wh += (r[10] + prev[10]) / 2 * dt / 3600
            secs += dt
        prev = r
    return (round(wh, 1), round(wh * 3600 / secs, 2)) if secs else (None, None)


def events(frm, to):
    ev = []
    prev = None
    down = None
    for r in DATA.window(frm - GAP, to):
        if prev:
            if r[0] - prev[0] > GAP:
                ev.append({"kind": "gap", "start": prev[0], "end": r[0]})
            if r[7] is not None and prev[7] is not None and r[7] < prev[7]:
                ev.append({"kind": "restart", "start": r[0] - r[7], "end": None})
            if r[12] is not None and prev[12] is not None and r[12] != prev[12]:
                ev.append({"kind": "vip_on" if r[12] else "vip_off", "start": r[0], "end": None})
        if not r[2] and down is None:
            down = r[0]
        if r[2] and down is not None:
            ev.append({"kind": "dns", "start": down, "end": r[0]})
            down = None
        prev = r
    now = time.time()
    if down is not None:
        ev.append({"kind": "dns", "start": down, "end": None})
    if prev and to >= now - GAP and now - prev[0] > GAP:
        ev.append({"kind": "gap", "start": prev[0], "end": None})
    point = ("restart", "vip_on", "vip_off")

    def last(e):
        return e["start"] if e["kind"] in point else (e["end"] if e["end"] is not None else now)
    return [e for e in ev if last(e) >= frm]


BLOCKED = (1, 4, 5, 6, 7, 8, 9, 10, 11, 15, 16, 18)
_stats_cache = {}
_qcache = {}


def ftl_path():
    try:
        return open(os.path.join(BASE, "ftl_db")).read().strip()
    except OSError:
        return "/etc/pihole/pihole-FTL.db"


def cached(key, ttl, fn):
    now = time.time()
    hit = _qcache.get(key)
    if hit and now - hit[0] < ttl:
        return hit[1]
    try:
        val = fn()
    except sqlite3.Error as e:
        val = {"error": "not readable" if "unable to open" in str(e) or "readonly" in str(e) else str(e)[:120]}
    if len(_qcache) > 100:
        _qcache.clear()
    _qcache[key] = (now, val)
    return val


# ---- the other Pi, asked with the session the page holds for it. Its CA is pinned the first time.
PEER_CA = os.path.join(BASE, "conf", "peer_ca.pem")


def peer_get(c, me, path, token):
    p = c["pis"][1 - me]
    if not p["ip"]:
        return None
    scheme = "https" if c["https"] else "http"
    url = f"{scheme}://{p['ip']}:{p.get('port') or c['port']}{path}"
    ctx = None
    if scheme == "https":
        if not os.path.exists(PEER_CA):
            raw = _ssl.create_default_context()
            raw.check_hostname, raw.verify_mode = False, _ssl.CERT_NONE
            with urllib.request.urlopen(url.split(path)[0] + "/api/ca", timeout=10, context=raw) as r:
                open(PEER_CA, "wb").write(r.read())
        ctx = _ssl.create_default_context(cafile=PEER_CA)
    req = urllib.request.Request(url, headers={"Authorization": "Bearer " + token} if token else {})
    with urllib.request.urlopen(req, timeout=20, context=ctx) as r:
        return r.read()


def report(month, token, peer_token, user):
    c = load_config()
    me = whoami(c)
    frm, to = dpw_report.month_range(month)
    names = [c["pis"][0]["name"], c["pis"][1]["name"]]
    rows, drills, audits, chains = [[], []], [[], []], [[], []], [{}, {}]
    rows[me] = [(r[0], r[2], r[12]) for r in DATA.window(frm, to)]
    try:
        drills[me] = json.load(open(os.path.join(WWW, "drills.json")))
    except (OSError, ValueError):
        pass
    audits[me] = sec.audit_read(frm, to)
    chains[me] = sec.audit_verify()
    other = 1 - me
    if c["pis"][other]["ip"]:
        try:
            for line in peer_get(c, me, f"/api/raw?from={frm}&to={to}", peer_token).decode().splitlines()[1:]:
                v = dict(zip(COLS, line.split(",")))
                rows[other].append((int(v["ts"]), v.get("dns_ok") == "1", int(v["vip"]) if v.get("vip") not in (None, "") else None))
            try:
                drills[other] = json.loads(peer_get(c, me, "/drills.json", peer_token))
            except Exception:
                pass
            a = json.loads(peer_get(c, me, f"/api/audit?from={frm}&to={to}&limit=5000", peer_token))
            audits[other], chains[other] = a.get("entries", []), a.get("verify", {})
        except Exception as e:
            chains[other] = {"ok": False, "entries": 0, "broken_at": 0, "why": f"not reachable: {str(e)[:80]}"}
    return dpw_report.build(month, names, rows, drills, audits, chains, c["shared_ip"], user)


def metrics():
    """Prometheus text format: what a monitoring system needs to watch this Pi."""
    c = load_config()
    me = whoami(c)
    name = c["pis"][me]["name"].replace('"', "")
    lab = f'pi="{name}"'
    out = ["# HELP dpw_dns_up 1 when this Pi answered its last DNS check", "# TYPE dpw_dns_up gauge"]
    rs = DATA.get()
    last = rs[-1] if rs else None
    out.append(f"dpw_dns_up{{{lab}}} {1 if last and last[2] and time.time() - last[0] < 600 else 0}")
    if last:
        for key, i, help_ in (("dns_latency_ms", 3, "time of the last DNS check"), ("temperature_celsius", 1, "processor temperature"),
                              ("holds_shared_address", 12, "1 when this Pi holds the shared address"), ("uptime_seconds", 7, "time since boot"),
                              ("os_updates_pending", 6, "system updates waiting"), ("sample_timestamp_seconds", 0, "time of the last reading")):
            if last[i] is not None:
                val = float(last[i])
                out += [f"# HELP dpw_{key} {help_}", f"# TYPE dpw_{key} gauge", f"dpw_{key}{{{lab}}} {int(val) if val.is_integer() else round(val, 3)}"]
    st_ = stats(int(time.time()) - 86400, int(time.time()))
    if "total" in st_:
        out += ["# HELP dpw_queries_24h queries in the last 24 hours", "# TYPE dpw_queries_24h gauge", f"dpw_queries_24h{{{lab}}} {st_['total']}",
                "# HELP dpw_blocked_24h blocked queries in the last 24 hours", "# TYPE dpw_blocked_24h gauge", f"dpw_blocked_24h{{{lab}}} {st_['blocked']}"]
    b = backups()
    if b:
        out += ["# HELP dpw_last_backup_timestamp_seconds time of the newest configuration backup", "# TYPE dpw_last_backup_timestamp_seconds gauge",
                f"dpw_last_backup_timestamp_seconds{{{lab}}} {b[0]['time']}"]
    try:
        for did, d in json.load(open(os.path.join(WWW, "backup_dest.json"))).items():
            dn = str(d.get("name", did)).replace('"', "")
            out.append(f'dpw_backup_copy_ok{{{lab},dest="{dn}"}} {1 if d.get("ok") else 0}')
    except (OSError, ValueError):
        pass
    try:
        neb = (json.load(open(os.path.join(WWW, "info.json"))).get("nebula") or {})
        if neb.get("last_ok"):
            out += ["# TYPE dpw_nebula_last_ok_timestamp_seconds gauge", f"dpw_nebula_last_ok_timestamp_seconds{{{lab}}} {neb['last_ok']}"]
    except (OSError, ValueError):
        pass
    v = sec.audit_verify()
    out += ["# HELP dpw_audit_chain_ok 1 when the audit trail is intact", "# TYPE dpw_audit_chain_ok gauge", f"dpw_audit_chain_ok{{{lab}}} {1 if v['ok'] else 0}",
            "# TYPE dpw_audit_entries gauge", f"dpw_audit_entries{{{lab}}} {v['entries']}"]
    try:
        ver = json.load(open(os.path.join(WWW, "version.json")))["version"]
        out += ["# TYPE dpw_info gauge", f'dpw_info{{{lab},version="{ver}"}} 1']
    except (OSError, ValueError, KeyError):
        pass
    return "\n".join(out) + "\n"


# ---- settings as files: every saved change keeps a version, which can be compared, exported and restored

HISTORY = os.path.join(BASE, "conf", "history")


def bundle():
    """Everything that is set on the page, with every secret replaced by stars."""
    i = sec.integrations()
    return {"dns_pair_watch_settings": 1, "host": socket.gethostname(), "made": int(time.time()),
            "config": load_config(), "alerts": watch.masked(watch.load_alerts()), "backup_targets": bkp.masked(bkp.load_targets()),
            "maintenance": dpw_maint.load(), "integrations": {"syslog": i.get("syslog", {})},
            "users": [{"name": u["name"], "role": u["role"], "mfa": u["mfa"]} for u in sec.list_users()]}


def snapshot(user, what):
    os.makedirs(HISTORY, exist_ok=True)
    b = bundle()
    b["by"], b["what"] = user, what
    name = time.strftime("%Y%m%d-%H%M%S") + f"-{os.urandom(2).hex()}.json"
    with open(os.path.join(HISTORY, name), "w") as f:
        json.dump(b, f, indent=1)
    os.chmod(os.path.join(HISTORY, name), 0o600)
    for old in sorted(os.listdir(HISTORY))[:-60]:
        os.remove(os.path.join(HISTORY, old))


def history():
    out = []
    for n in sorted(os.listdir(HISTORY), reverse=True) if os.path.isdir(HISTORY) else []:
        try:
            b = json.load(open(os.path.join(HISTORY, n)))
            out.append({"id": n[:-5], "made": b.get("made"), "by": b.get("by", ""), "what": b.get("what", "")})
        except (OSError, ValueError):
            continue
    return out


def apply_bundle(b):
    """Checks every part before anything is written, then writes all of it. Users are never changed this way."""
    if not isinstance(b, dict) or b.get("dns_pair_watch_settings") != 1:
        raise ValueError("this is not a DNS Pair Watch settings file")
    parts = {}
    if "config" in b:
        parts["config"] = clean_config(b["config"])
    if "alerts" in b:
        parts["alerts"] = watch.clean_alerts(b["alerts"])
    if "backup_targets" in b:
        parts["backup_targets"] = bkp.clean_targets(b["backup_targets"])
    if "maintenance" in b:
        parts["maintenance"] = dpw_maint.clean(b["maintenance"])
    sl = (b.get("integrations") or {}).get("syslog")
    if sl is not None:
        if sl.get("host") and not re.fullmatch(r"[A-Za-z0-9.:-]{1,100}", str(sl["host"])):
            raise ValueError("the syslog host does not look right")
        parts["syslog"] = {"on": bool(sl.get("on")) and bool(sl.get("host")), "host": str(sl.get("host", "")),
                           "port": max(1, min(65535, int(sl.get("port", 514)))), "proto": "tcp" if sl.get("proto") == "tcp" else "udp"}
    old = load_config()
    if "config" in parts:
        save_config(parts["config"])
        _csp[0] = None
    if "alerts" in parts:
        watch.save_alerts(parts["alerts"])
    if "backup_targets" in parts:
        bkp.save_targets(parts["backup_targets"])
    if "maintenance" in parts:
        dpw_maint.save(parts["maintenance"])
    if "syslog" in parts:
        i = sec.integrations()
        i["syslog"] = parts["syslog"]
        sec._save(sec.INTEGRATIONS, i)
    new = load_config()
    return sorted(parts), new["port"] != old["port"] or new["https"] != SERVING_HTTPS


def qseries(frm, to, step):
    """Queries and blocked queries per hour, or per day for long periods, for the chart."""
    con = watch._open(ftl_path())
    try:
        inb = ",".join(map(str, BLOCKED))
        rows = con.execute(f"select (timestamp / {step}) * {step} b, count(*), sum(status in ({inb})) from queries "
                           "where timestamp >= ? and timestamp < ? group by b order by b", (frm, to)).fetchall()
        return {"step": step, "rows": [[b, n, k or 0] for b, n, k in rows]}
    finally:
        con.close()


def whoami(c):
    """Which of the two Pis this is, found from this machine's own addresses."""
    try:
        mine = set(subprocess.run(["hostname", "-I"], capture_output=True, text=True, timeout=5).stdout.split())
    except (OSError, subprocess.SubprocessError):
        mine = set()
    for i, p in enumerate(c["pis"]):
        if p["ip"] and p["ip"] in mine:
            return i
    return 0


def alert_loop():
    """Once a minute: is DNS answering here and on the other Pi, is it hot, did the shared address move,
    did a sync fail, does storage show wear. Sends what changed, with a back to normal message."""
    peer_down = 0
    while True:
        time.sleep(60)
        try:
            c = load_config()
            me = whoami(c)
            other = c["pis"][1 - me]
            if other["ip"]:
                peer_down = 0 if watch.dns_alive(other["ip"]) else peer_down + 1
            try:
                info = json.load(open(os.path.join(WWW, "info.json")))
            except (OSError, ValueError):
                info = {}
            try:
                info["maint"] = json.load(open(os.path.join(WWW, "maint.json")))
            except (OSError, ValueError):
                pass
            if SERVING_HTTPS:
                info["cert"] = cert_info() or {}
            watch.run_once(c["pis"][me]["name"], DATA.get()[-5:], info, c,
                           {"ip": other["ip"], "name": other["name"], "down": peer_down}, sec.audit)
        except Exception as e:
            try:
                sec.audit("alert.check", "failed", "system", "", str(e)[:200])
            except Exception:
                pass
_stats_lock = threading.Lock()


def stats(frm, to):
    """Queries, blocked share, top blocked domains and busiest devices for any period, counted live
    from Pi-hole's own query database, opened read only. Kept a few seconds so the page can ask often."""
    now = int(time.time())
    to = min(to, now)
    frm = max(0, min(frm, to - 60))
    span = to - frm
    step = 10 if span <= 2 * 86400 else 60 if span <= 15 * 86400 else 300
    key = (frm // step, to // step)
    with _stats_lock:
        hit = _stats_cache.get(key)
        if hit and now - hit[0] < step:
            return hit[1]
        try:
            path = open(os.path.join(BASE, "ftl_db")).read().strip()
        except OSError:
            path = "/etc/pihole/pihole-FTL.db"
        out = {"from": frm, "to": to, "counted": now}
        con = None
        try:
            try:
                con = sqlite3.connect(f"file:{path}?mode=ro", uri=True, timeout=10)
                con.execute("select 1 from query_storage limit 1").fetchone()
            except sqlite3.OperationalError:
                # a database kept in WAL mode needs its -shm file writable, read the main file as it stands
                con = sqlite3.connect(f"file:{path}?mode=ro&immutable=1", uri=True, timeout=10)
            inb = ",".join(map(str, BLOCKED))
            total, blocked = con.execute(
                f"select count(*), sum(status in ({inb})) from queries where timestamp >= ? and timestamp < ?", (frm, to)).fetchone()
            oldest = con.execute("select min(timestamp) from query_storage").fetchone()[0]
            top_blocked = con.execute(
                f"select domain, count(*) c from queries where timestamp >= ? and timestamp < ? and status in ({inb}) "
                "group by domain order by c desc limit 5", (frm, to)).fetchall()
            top_clients = con.execute(
                "select client, count(*) c from queries where timestamp >= ? and timestamp < ? "
                "group by client order by c desc limit 5", (frm, to)).fetchall()
            names = {}
            try:
                for ip, name in con.execute("select ip, name from network_addresses where name is not null and name != ''"):
                    names[ip] = name
            except sqlite3.Error:
                pass
            out.update({
                "total": total or 0, "blocked": blocked or 0, "oldest": int(oldest) if oldest else None,
                "top_blocked": [[d, c] for d, c in top_blocked],
                "top_clients": [[names.get(ip, ip), ip, c] for ip, c in top_clients],
            })
        except sqlite3.Error as e:
            out["error"] = "not readable" if "unable to open" in str(e) or "readonly" in str(e) else str(e)[:120]
        finally:
            if con:
                con.close()
        if len(_stats_cache) > 50:
            _stats_cache.clear()
        _stats_cache[key] = (now, out)
        return out


def backups():
    out = []
    try:
        for n in os.listdir(BACKUPS):
            if n.endswith(".zip"):
                st = os.stat(os.path.join(BACKUPS, n))
                out.append({"name": n, "size": st.st_size, "time": int(st.st_mtime)})
    except OSError:
        pass
    return sorted(out, key=lambda b: -b["time"])


def _state(path):
    try:
        return json.load(open(path))
    except (OSError, ValueError):
        return {}


def busy(now):
    """True when gravity or a maintenance action is queued or running on this Pi."""
    for s in (_state(GSTATE), _state(ASTATE)):
        if s.get("state") in ("running", "queued") and now - s.get("started", 0) < 2700:
            return True
        if s.get("state") == "restarting" and now - s.get("started", 0) < 900:
            return True
    return any(n.endswith(".request") and n != "refresh.request" for n in os.listdir(SPOOLDIR)) if os.path.isdir(SPOOLDIR) else False


PUBLIC_FILES = {"/", "/index.html", "/help.html", "/i18n.js", "/maint.json", "/favicon.ico", "/favicon.svg", "/favicon-32.png", "/manifest.json",
                "/apple-touch-icon.png", "/icon-192.png", "/icon-512.png"}
_csp = [None]


def csp():
    """Only this page's own script may run, it may only talk to the two Pis and GitHub, and it may not be framed."""
    if _csp[0] is None:
        hashes = set()
        for name in ("index.html", "help.html"):
            try:
                html = open(os.path.join(WWW, name), encoding="utf-8").read()
            except OSError:
                continue
            for js in re.findall(r"<script>(.*?)</script>", html, re.S):
                hashes.add("'sha256-" + base64.b64encode(hashlib.sha256(js.encode()).digest()).decode() + "'")
        c = load_config()
        hosts = []
        for i, p in enumerate(c["pis"]):
            if p["ip"]:
                port = p.get("port") or c["port"]
                hosts += [f"http://{p['ip']}:{port}", f"https://{p['ip']}:{port}"]
        if c["shared_ip"]:
            hosts += [f"http://{c['shared_ip']}:{c['port']}", f"https://{c['shared_ip']}:{c['port']}"]
        _csp[0] = ("default-src 'self'; script-src 'self' " + " ".join(sorted(hashes)) + "; style-src 'self' 'unsafe-inline'; "
                   "img-src 'self' data: blob:; connect-src 'self' https://api.github.com " + " ".join(hosts) + "; "
                   "frame-ancestors 'none'; base-uri 'none'; form-action 'self'; object-src 'none'")
    return _csp[0]


class Handler(http.server.SimpleHTTPRequestHandler):
    server_version = "DNSPairWatch"
    sys_version = ""

    def end_headers(self):
        # the dashboards of the two Pis read each other, so any page may ask, but no cookie is ever used:
        # a request only counts as signed in with the Authorization header the page adds itself
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("X-Frame-Options", "DENY")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("Permissions-Policy", "camera=(), microphone=(), geolocation=()")
        self.send_header("Cross-Origin-Opener-Policy", "same-origin")
        self.send_header("Content-Security-Policy", csp())
        if SERVING_HTTPS:
            self.send_header("Strict-Transport-Security", "max-age=31536000")
        super().end_headers()

    def _ip(self):
        return self.client_address[0]

    def _token(self):
        h = self.headers.get("Authorization", "")
        return h[7:].strip() if h.startswith("Bearer ") else ""

    def _auth(self, need):
        """The signed in user if their role is at least `need`, otherwise answers 401 or 403 and returns None."""
        s = sec.session(self._token())
        if not s:
            self._json(401, {"error": "Sign in first", "signin": True})
            return None
        if sec.ROLES.get(s["role"], 0) < sec.ROLES[need]:
            self._json(403, {"error": f"This needs the {need} role, you are {s['role']}"})
            return None
        return s

    def _viewer_ok(self):
        return not load_config()["login_to_view"] or self._auth("viewer") is not None

    def _send(self, body, ctype, code=200):
        data = body.encode() if isinstance(body, str) else body
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def _json(self, code, obj):
        return self._send(json.dumps(obj), "application/json", code)

    def _body(self):
        try:
            n = int(self.headers.get("Content-Length", "0"))
            b = json.loads(self.rfile.read(min(n, 8000)) or b"{}")
            return b if isinstance(b, dict) else {}
        except ValueError:
            return {}

    def do_GET(self):
        u = urllib.parse.urlparse(self.path)
        if u.path == "/metrics":
            tok = sec.integrations().get("metrics_token", "")
            if load_config()["login_to_view"] or tok:
                given = self._token()
                ok = bool(tok) and hmac.compare_digest(hashlib.sha256(given.encode()).hexdigest(), tok) or sec.session(given)
                if not ok:
                    return self._json(401, {"error": "Send the metrics token as a Bearer token"})
            return self._send(metrics(), "text/plain; version=0.0.4")
        if u.path == "/api/ca":
            ca, _ = sec.ca_paths()
            try:
                data = open(ca, "rb").read()
            except OSError:
                return self._json(404, {"error": "This Pi has no certificate authority yet, turn on HTTPS first"})
            self.send_response(200)
            self.send_header("Content-Type", "application/x-x509-ca-cert")
            self.send_header("Content-Disposition", f'attachment; filename="DNS-Pair-Watch-CA-{socket.gethostname()}.crt"')
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            return self.wfile.write(data)
        if not u.path.startswith("/api/"):
            if u.path not in PUBLIC_FILES and not self._viewer_ok():
                return
            return super().do_GET()
        q = urllib.parse.parse_qs(u.query)
        now = int(time.time())
        try:
            frm = int(q.get("from", [now - 86400])[0])
            to = int(q.get("to", [now])[0])
        except ValueError:
            return self.send_error(400)
        try:
            if u.path == "/api/config":
                c = load_config()
                c["tls"] = cert_info()
                c["serving"] = "https" if SERVING_HTTPS else "http"
                return self._json(200, c)
            if u.path == "/api/me":
                s = sec.session(self._token())
                users = sec.load_users()
                return self._json(200, {"user": s["user"], "role": s["role"], "expires": s["expires"],
                                        "from_pin": bool(users.get(s["user"], {}).get("from_pin")),
                                        "mfa": bool(users.get(s["user"], {}).get("totp")),
                                        "recovery_left": len(users.get(s["user"], {}).get("recovery", []))} if s else
                                  {"user": None, "have_users": bool(users)})
            if u.path == "/api/users":
                if not self._auth("admin"):
                    return
                return self._json(200, {"users": sec.list_users(), "locked": sec.lockouts()})
            if u.path in ("/api/report", "/api/report.pdf"):
                s = self._auth("admin")
                if not s:
                    return
                month = q.get("month", [time.strftime("%Y-%m")])[0]
                if not re.fullmatch(r"20\d\d-(0[1-9]|1[0-2])", month):
                    return self._json(400, {"error": "Give the month as YYYY-MM"})
                rep = report(month, self._token(), self.headers.get("X-DPW-Peer", ""), s["user"])
                if u.path == "/api/report":
                    return self._json(200, rep)
                data = dpw_report.pdf(rep)
                sec.audit("report.make", "ok", s["user"], self._ip(), f"availability {rep['availability']}%, fingerprint {rep['sha256']}", month)
                self.send_response(200)
                self.send_header("Content-Type", "application/pdf")
                self.send_header("Content-Disposition", f'attachment; filename="DNS-availability-{month}.pdf"')
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                return self.wfile.write(data)
            if u.path == "/api/maintenance":
                if not self._auth("admin"):
                    return
                return self._json(200, dpw_maint.load())
            if u.path in ("/api/settings", "/api/settings/history", "/api/settings/version"):
                s = self._auth("admin")
                if not s:
                    return
                if u.path == "/api/settings/history":
                    return self._json(200, {"versions": history()})
                if u.path == "/api/settings/version":
                    vid = q.get("id", [""])[0]
                    if not re.fullmatch(r"\d{8}-\d{6}-[0-9a-f]{4}", vid):
                        return self._json(400, {"error": "Bad version"})
                    try:
                        return self._json(200, json.load(open(os.path.join(HISTORY, vid + ".json"))))
                    except (OSError, ValueError):
                        return self._json(404, {"error": "No such version"})
                sec.audit("settings.export", "ok", s["user"], self._ip(), "settings exported, secrets left out")
                return self._json(200, bundle())
            if u.path == "/api/integrations":
                if not self._auth("admin"):
                    return
                i = sec.integrations()
                return self._json(200, {"syslog": i.get("syslog", {}), "metrics_token_set": bool(i.get("metrics_token"))})
            if u.path == "/api/backup-targets":
                if not self._auth("admin"):
                    return
                return self._json(200, bkp.masked(bkp.load_targets()))
            if u.path == "/api/alerts":
                if not self._auth("admin"):
                    return
                return self._json(200, watch.masked(watch.load_alerts()))
            if u.path in ("/api/audit", "/api/audit.csv", "/api/audit.jsonl"):
                s = self._auth("admin")
                if not s:
                    return
                if u.path == "/api/audit":
                    try:
                        lim = max(1, min(5000, int(q.get("limit", ["300"])[0])))
                    except ValueError:
                        lim = 300
                    return self._json(200, {"entries": sec.audit_read(frm, to, lim), "verify": sec.audit_verify()})
                rows = sec.audit_read(frm, to)
                sec.audit("audit.export", "ok", s["user"], self._ip(), f"{len(rows)} entries as {u.path[-4:].strip('.')}")
                body = sec.audit_csv(rows) if u.path.endswith(".csv") else "".join(json.dumps(e, sort_keys=True) + "\n" for e in rows)
                self.send_response(200)
                self.send_header("Content-Type", "text/csv" if u.path.endswith(".csv") else "application/x-ndjson")
                self.send_header("Content-Disposition", f'attachment; filename="dns-pair-watch-audit-{socket.gethostname()}{u.path[10:]}"')
                data = body.encode()
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                return self.wfile.write(data)
            if not self._viewer_ok():
                return
            if u.path == "/api/raw":
                return self._send(raw_csv(frm, to), "text/csv")
            if u.path == "/api/hourly":
                return self._send(hourly_csv(frm, to), "text/csv")
            if u.path == "/api/events":
                return self._json(200, events(frm, to))
            if u.path == "/api/upstreams":
                return self._send(upstreams_csv(frm, to), "text/csv")
            if u.path == "/api/stats":
                return self._json(200, stats(frm, to))
            if u.path == "/api/qseries":
                step = 3600 if to - frm <= 8 * 86400 else 86400
                return self._json(200, cached(("qs", frm // 300, to // 300), 120, lambda: qseries(frm, to, step)))
            if u.path == "/api/noisy":
                return self._json(200, cached(("noisy", frm // 300, to // 300), 120, lambda: watch.noisy(ftl_path(), frm, to)))
            if u.path == "/api/device":
                ip = q.get("ip", [""])[0]
                try:
                    ipaddress.ip_address(ip)
                except ValueError:
                    return self._json(400, {"error": "Bad address"})
                return self._json(200, cached(("dev", ip, frm // 60, to // 60), 30, lambda: watch.device(ftl_path(), ip, frm, to)))
            if u.path == "/api/backups":
                return self._json(200, backups())
            if u.path == "/api/latest":
                rs = DATA.get()
                if not rs:
                    return self._send("null", "application/json")
                keys = ["ts", "temp", "ok", "ms", "thr", "ph", "os", "up", "fan", "volts", "watts", "nvme", "vip"]
                out = dict(zip(keys, rs[-1]))
                out["wh_24h"], out["avg_w_24h"] = energy(now - 86400, now)
                lt = time.localtime(now)
                midnight = int(time.mktime((lt.tm_year, lt.tm_mon, lt.tm_mday, 0, 0, 0, 0, 0, -1)))
                out["wh_today"], _ = energy(midnight, now)
                return self._json(200, out)
        except Exception:
            return self.send_error(500)
        self.send_error(404)

    def do_OPTIONS(self):
        self.send_response(204)
        self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
        self.send_header("Access-Control-Allow-Headers", "Authorization, Content-Type, X-DPW-Peer")
        self.send_header("Access-Control-Expose-Headers", "Content-Disposition")
        self.send_header("Access-Control-Max-Age", "600")
        self.end_headers()

    def _login(self, body):
        name, pw, code = body.get("user", ""), body.get("password", ""), body.get("code")
        token, role, why = sec.login(name, pw, self._ip(), code)
        if not token:
            if why == "mfa":
                return self._json(401, {"mfa": True, "error": "Enter the code from your authenticator app"})
            sec.audit("login", "locked" if why == "locked" else "failed", str(name)[:40], self._ip(),
                      "wrong two factor code" if why == "mfa_wrong" else "")
            return self._json(429 if why == "locked" else 401,
                              {"error": "Too many wrong attempts, try again in 15 minutes" if why == "locked"
                               else "That code is not right, wait for the next one" if why == "mfa_wrong" else "Wrong user name or password",
                               "mfa": why == "mfa_wrong"})
        sec.audit("login", "ok", name, self._ip(), f"role {role}")
        u = sec.load_users().get(name, {})
        return self._json(200, {"token": token, "user": name, "role": role, "expires": int(time.time()) + sec.SESSION_HOURS * 3600,
                                "from_pin": bool(u.get("from_pin"))})

    def _password(self, s, body):
        cur, new = body.get("current", ""), body.get("new", "")
        token, _, why = sec.login(s["user"], cur, self._ip(), mfa=False)
        if not token:
            sec.audit("password.change", "failed", s["user"], self._ip(), "current password wrong")
            return self._json(401, {"error": "The current password is wrong" if why != "locked" else "Too many wrong attempts, try again in 15 minutes"})
        sec.logout(token)
        err = sec.set_user(s["user"], password=new)
        sec.audit("password.change", "failed" if err else "ok", s["user"], self._ip(), err or "")
        return self._json(400, {"error": err}) if err else self._json(200, {"changed": True, "signin": True})

    def _mfa(self, s, body):
        op, secret = body.get("op"), body.get("secret", "")
        if op == "qr":
            if not sec.valid_secret(secret):
                return self._json(400, {"error": "Bad secret"})
            uri = sec.otpauth(s["user"], secret)
            return self._json(200, {"uri": uri, "svg": dpw_qr.qr_svg(uri, 5)})
        if op == "enable":
            err = sec.set_mfa(s["user"], secret, body.get("code", ""), body.get("recovery"))
            sec.audit("mfa.on", "failed" if err else "ok", s["user"], self._ip(), err or "two factor sign in switched on")
            return self._json(400, {"error": err}) if err else self._json(200, {"on": True})
        if op == "disable":
            token, _, why = sec.login(s["user"], body.get("password", ""), self._ip(), mfa=False)
            if not token:
                sec.audit("mfa.off", "failed", s["user"], self._ip(), "password wrong")
                return self._json(401, {"error": "The password is wrong"})
            sec.logout(token)
            sec.mfa_off(s["user"])
            sec.audit("mfa.off", "ok", s["user"], self._ip(), "two factor sign in switched off by the user")
            return self._json(200, {"on": False})
        return self._json(400, {"error": "Unknown operation"})

    def _users(self, s, body):
        op, name = body.get("op"), body.get("name", "")
        if op == "set":
            role, pw = body.get("role"), body.get("password") or None
            err = sec.set_user(name, role, pw)
            sec.audit("user.set", "failed" if err else "ok", s["user"], self._ip(),
                      err or f"role {role}" + (", password set" if pw else ""), name)
        elif op == "mfa-reset":
            err = sec.mfa_off(name)
            sec.audit("mfa.reset", "failed" if err else "ok", s["user"], self._ip(), err or "two factor sign in switched off by an admin", name)
        elif op == "delete":
            err = "you cannot remove yourself" if name == s["user"] else sec.delete_user(name)
            sec.audit("user.delete", "failed" if err else "ok", s["user"], self._ip(), err or "", name)
        else:
            err = "unknown operation"
        return self._json(400, {"error": err}) if err else self._json(200, {"users": sec.list_users()})

    def _save_config(self, body):
        try:
            new = clean_config(body)
        except (ValueError, TypeError) as e:
            return self._json(400, {"error": f"Not saved: {e}"})
        old = load_config()
        if new["https"] and not cert_info():
            try:
                make_cert(new)
            except Exception as e:
                sec.audit("config.save", "failed", self._user, self._ip(), f"certificate: {e}")
                return self._json(500, {"error": f"Not saved, HTTPS needs a certificate and making one failed: {e}"})
        save_config(new)
        _csp[0] = None
        changed = sorted(k for k in new if new[k] != old.get(k))
        snapshot(self._user, "settings: " + (", ".join(changed) or "nothing"))
        sec.audit("config.save", "ok", self._user, self._ip(), "changed " + (", ".join(changed) or "nothing"))
        restart = new["port"] != old["port"] or new["https"] != SERVING_HTTPS
        if restart:
            restart_soon()
        return self._json(200, {"saved": True, "restart": restart})

    def _action(self, body, now):
        action, peer = body.get("action"), body.get("peer", "")
        if action not in ACTIONS:
            return self._json(400, {"error": "Unknown action"})
        parts = peer.split(".") if isinstance(peer, str) else []
        if action not in NO_PEER and (len(parts) != 4 or not all(p.isdigit() and int(p) < 256 for p in parts)):
            return self._json(400, {"error": "Bad address for the other Pi"})
        req = {"action": action, "peer": peer, "user": self._user}
        if action == "backup-test":
            dest = body.get("dest", "")
            if not isinstance(dest, str) or not re.fullmatch(r"[a-z0-9]{8}", dest):
                return self._json(400, {"error": "Unknown destination"})
            req["dest"] = dest
        if action == "proxy-servers":
            servers = body.get("servers")
            if (not isinstance(servers, list) or not 1 <= len(servers) <= 8
                    or not all(isinstance(s, str) and re.fullmatch(r"[A-Za-z0-9._-]{1,40}", s) for s in servers)):
                return self._json(400, {"error": "Tick between one and eight encrypted servers"})
            req["servers"] = servers
        if busy(now):
            sec.audit("task.request", "refused", self._user, self._ip(), "busy with another task", action)
            return self._json(409, {"error": "This Pi is busy with another task right now"})
        with open(os.path.join(SPOOLDIR, "action.request"), "w") as f:
            json.dump(req, f)
        sec.audit("task.request", "queued", self._user, self._ip(), ",".join(req.get("servers", [])), action)
        return self._json(202, {"queued": int(now)})

    def _download(self, body):
        name = body.get("name", "")
        if not isinstance(name, str) or not re.fullmatch(r"pi-hole_[\w.-]+_teleporter_[\w.-]+\.zip", name):
            return self._json(400, {"error": "Bad file name"})
        path = os.path.join(BACKUPS, name)
        try:
            data = open(path, "rb").read()
        except OSError:
            return self._json(404, {"error": "No such backup"})
        sec.audit("backup.download", "ok", self._user, self._ip(), "", name)
        self.send_response(200)
        self.send_header("Content-Type", "application/zip")
        self.send_header("Content-Disposition", f'attachment; filename="{name}"')
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self):
        path = urllib.parse.urlparse(self.path).path
        now = time.time()
        if path == "/api/refresh":
            # no PIN needed: it only takes a fresh reading, and is limited to once every 15 seconds
            if now - _last_refresh[0] < 15:
                return self._json(429, {"error": "Refreshed a moment ago"})
            _last_refresh[0] = now
            with open(os.path.join(SPOOLDIR, "refresh.request"), "w") as f:
                f.write(str(int(now)))
            return self._json(202, {"queued": int(now)})
        body = self._body()
        if path == "/api/login":
            with LOGIN_LOCK:
                return self._login(body)
        if path == "/api/pin":
            return self._json(410, {"error": "The shared PIN was replaced by named users. Sign in with your user name, or admin and your old PIN."})
        need = {"/api/logout": "viewer", "/api/password": "viewer", "/api/mfa": "viewer", "/api/gravity": "operator", "/api/action": "operator",
                "/api/backup": "operator", "/api/config": "admin", "/api/cert": "admin", "/api/users": "admin",
                "/api/unlock": "admin", "/api/alerts": "admin", "/api/alerts/test": "admin", "/api/backup-targets": "admin", "/api/integrations": "admin",
                "/api/maintenance": "admin", "/api/settings/import": "admin", "/api/settings/rollback": "admin"}.get(path)
        if not need:
            return self.send_error(404)
        s = self._auth(need)
        if not s:
            return
        self._user = s["user"]
        if path == "/api/logout":
            sec.logout(self._token())
            sec.audit("logout", "ok", s["user"], self._ip())
            return self._json(200, {"signed_out": True})
        if path == "/api/password":
            with LOGIN_LOCK:
                return self._password(s, body)
        if path == "/api/users":
            with LOGIN_LOCK:
                return self._users(s, body)
        if path == "/api/mfa":
            with LOGIN_LOCK:
                return self._mfa(s, body)
        if path == "/api/maintenance":
            try:
                m = dpw_maint.clean(body)
            except ValueError as e:
                return self._json(400, {"error": f"Not saved: {e}"})
            dpw_maint.save(m)
            snapshot(s["user"], "maintenance window")
            sec.audit("maint.save", "ok", s["user"], self._ip(), (f"{m['day']} {m['time']}, " + ", ".join(m["tasks"])) if m["on"] else "off")
            return self._json(200, {"saved": True})
        if path in ("/api/settings/import", "/api/settings/rollback"):
            if path.endswith("rollback"):
                vid = str(body.get("id", ""))
                if not re.fullmatch(r"\d{8}-\d{6}-[0-9a-f]{4}", vid):
                    return self._json(400, {"error": "Bad version"})
                try:
                    b = json.load(open(os.path.join(HISTORY, vid + ".json")))
                except (OSError, ValueError):
                    return self._json(404, {"error": "No such version"})
            else:
                b = body.get("bundle")
            try:
                parts, restart = apply_bundle(b)
            except (ValueError, TypeError, KeyError) as e:
                sec.audit("settings." + path.rsplit("/", 1)[1], "failed", s["user"], self._ip(), str(e)[:200])
                return self._json(400, {"error": f"Not applied: {e}"})
            what = ("restored version " + body["id"]) if path.endswith("rollback") else "imported from a file"
            snapshot(s["user"], what)
            sec.audit("settings." + path.rsplit("/", 1)[1], "ok", s["user"], self._ip(), what + ": " + ", ".join(parts))
            if restart:
                restart_soon()
            return self._json(200, {"applied": parts, "restart": restart})
        if path == "/api/integrations":
            i = sec.integrations()
            if body.get("op") == "metrics-token":
                tok = os.urandom(24).hex()
                i["metrics_token"] = hashlib.sha256(tok.encode()).hexdigest()
                sec._save(sec.INTEGRATIONS, i)
                sec.audit("metrics.token", "ok", s["user"], self._ip(), "new metrics token")
                return self._json(200, {"token": tok})
            sl = body.get("syslog") or {}
            host = str(sl.get("host", "")).strip()
            if host and not re.fullmatch(r"[A-Za-z0-9.:-]{1,100}", host):
                return self._json(400, {"error": "Not saved: the syslog host does not look right"})
            try:
                port = max(1, min(65535, int(sl.get("port", 514))))
            except (TypeError, ValueError):
                return self._json(400, {"error": "Not saved: the syslog port must be a number"})
            i["syslog"] = {"on": bool(sl.get("on")) and bool(host), "host": host, "port": port, "proto": "tcp" if sl.get("proto") == "tcp" else "udp"}
            sec._save(sec.INTEGRATIONS, i)
            snapshot(s["user"], "integrations")
            sec.audit("integrations.save", "ok", s["user"], self._ip(), f"syslog {'on to ' + host + ':' + str(port) + ' ' + i['syslog']['proto'] if i['syslog']['on'] else 'off'}")
            return self._json(200, {"saved": True})
        if path == "/api/backup-targets":
            try:
                t = bkp.clean_targets(body)
            except (ValueError, TypeError) as e:
                return self._json(400, {"error": f"Not saved: {e}"})
            bkp.save_targets(t)
            snapshot(s["user"], "backup destinations")
            sec.audit("backup.targets", "ok", s["user"], self._ip(), ", ".join(f"{d['name']} ({d['type']}{', on' if d['on'] else ', off'})" for d in t["targets"]) or "none")
            return self._json(200, {"saved": True, "targets": bkp.masked(t)["targets"]})
        if path == "/api/alerts":
            try:
                a = watch.clean_alerts(body)
            except ValueError as e:
                return self._json(400, {"error": f"Not saved: {e}"})
            watch.save_alerts(a)
            on = [k for k, v in a["channels"].items() if v["on"]]
            snapshot(s["user"], "alerts")
            sec.audit("alerts.save", "ok", s["user"], self._ip(), ("on, " if a["enabled"] else "off, ") + "channels " + (", ".join(on) or "none"))
            return self._json(200, {"saved": True})
        if path == "/api/alerts/test":
            a = watch.load_alerts()
            c = load_config()
            res = watch.send_all(a, "DNS Pair Watch test", f"A test message from {c['pis'][whoami(c)]['name']}, sent by {s['user']}. Alerts reach you here.", False)
            sec.audit("alerts.test", "ok" if any(v == "sent" for v in res.values()) else "failed", s["user"], self._ip(),
                      ", ".join(f"{k} {v}" for k, v in res.items()) or "no channel on")
            return self._json(200, {"results": res})
        if path == "/api/unlock":
            sec.unlock_all()
            sec.audit("lockout.clear", "ok", s["user"], self._ip())
            return self._json(200, {"unlocked": True})
        if path == "/api/config":
            return self._save_config(body)
        if path == "/api/cert":
            try:
                make_cert(load_config())
            except Exception as e:
                sec.audit("cert.make", "failed", s["user"], self._ip(), str(e)[:200])
                return self._json(500, {"error": f"Could not make a certificate: {e}"})
            sec.audit("cert.make", "ok", s["user"], self._ip(), "new certificate from this Pi's CA")
            if SERVING_HTTPS:
                restart_soon()
            return self._json(200, {"made": True, "tls": cert_info(), "restart": SERVING_HTTPS})
        if path == "/api/action":
            return self._action(body, now)
        if path == "/api/backup":
            return self._download(body)
        g = _state(GSTATE)
        if busy(now):
            return self._json(409, {"error": "This Pi is busy with another task right now"})
        if g.get("finished") and now - g["finished"] < 300:
            return self._json(429, {"error": "Gravity was updated less than 5 minutes ago"})
        with open(os.path.join(SPOOLDIR, "gravity.request"), "w") as f:
            f.write(str(int(now)))
        sec.audit("task.request", "queued", s["user"], self._ip(), "", "gravity")
        return self._json(202, {"queued": int(now)})

    def log_message(self, *a):
        pass


SERVING_HTTPS = False
LOGIN_LOCK = threading.Lock()


class Server(http.server.ThreadingHTTPServer):
    daemon_threads = True

    def get_request(self):
        sock, addr = super().get_request()
        if self.tls:
            sock.settimeout(10)        # a client that never finishes the handshake cannot hold a thread
        return sock, addr

    def finish_request(self, request, client_address):
        if self.tls:
            try:
                request = self.tls.wrap_socket(request, server_side=True)
                request.settimeout(None)
            except (ssl.SSLError, OSError):
                return                 # usually a browser that does not trust the certificate yet, or plain HTTP
        super().finish_request(request, client_address)


def main():
    global SERVING_HTTPS
    c = load_config()
    port = int(os.environ.get("DPW_PORT") or os.environ.get("PIWATCH_PORT") or c["port"])
    srv = Server(("0.0.0.0", port), functools.partial(Handler, directory=WWW))
    srv.tls = None
    if c["https"]:
        cert, key = cert_paths()
        try:
            ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            ctx.minimum_version = ssl.TLSVersion.TLSv1_2
            ctx.load_cert_chain(cert, key)
            srv.tls, SERVING_HTTPS = ctx, True
        except (OSError, ssl.SSLError):
            pass                       # no usable certificate: serve plain HTTP so the page stays reachable
    threading.Thread(target=renew_loop, daemon=True).start()
    threading.Thread(target=alert_loop, daemon=True).start()
    sec.audit("service.start", "ok", "system", "", "serving " + ("https" if SERVING_HTTPS else "http") + f" on port {port}")
    srv.serve_forever()


if __name__ == "__main__":
    main()
