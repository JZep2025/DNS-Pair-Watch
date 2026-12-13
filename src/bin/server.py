#!/usr/bin/env python3
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
#
# Serves the dashboard and this Pi's history, over HTTP or HTTPS, on the port set in conf/config.json (8099 by default).
# Read endpoints: /api/config, /api/stats, /api/latest, /api/raw, /api/hourly, /api/events, /api/upstreams, /api/backups, /info.json
# Actions (PIN protected): /api/config (save), /api/cert, /api/gravity, /api/action, /api/pin, /api/backup (download).
# /api/refresh needs no PIN.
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
import threading
import time
import urllib.parse

WWW = os.environ.get("DPW_WWW") or os.environ.get("PIWATCH_WWW") or "/var/lib/dnspairwatch/www"
BASE = os.path.dirname(WWW)
CONFIG = os.path.join(BASE, "conf", "config.json")     # the settings, written by the installer and the Settings panel
TLS = os.path.join(BASE, "tls")                        # cert.pem and key.pem for HTTPS
RAW = os.path.join(WWW, "data.csv")
UPS = os.path.join(BASE, "upstreams.csv")
GAP = 300  # seconds without a sample that count as the Pi being off
TOKEN = os.path.join(BASE, "auth", "token")            # "salt:sha256(salt+pin)"
SPOOLDIR = os.path.join(BASE, "spool")                 # requests picked up by the root services
GSTATE = os.path.join(WWW, "gravity.json")
ASTATE = os.path.join(WWW, "action.json")
BACKUPS = os.path.join(BASE, "backups")
ACTIONS = {"pihole-up", "apt-update", "apt-upgrade", "eeprom-update", "docker-update", "dpw-update", "proxy-servers", "nebula-sync", "reboot", "backup"}
NO_PEER = {"backup", "dpw-update"}      # tasks that cannot interrupt DNS
_last_refresh = [0.0]


DEFAULTS = {
    "pis": [{"name": "Pi 1", "role": "Primary", "ip": "", "ssh_user": ""}, {"name": "Pi 2", "role": "Secondary", "ip": "", "ssh_user": ""}],
    "shared_ip": "", "port": 8099, "https": False, "hot": 70, "alert": 80,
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
    return {"pis": out_pis, "shared_ip": shared, "port": port, "https": https, "hot": hot, "alert": alert}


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
        return None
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
    return {"expires": expires, "names": names, "self_signed": self_signed}


def make_cert(c):
    """Makes a self-signed certificate for this Pi for all its own addresses and the shared one.
    825 days is the longest validity Apple devices accept for a certificate the user trusts by hand."""
    os.makedirs(TLS, mode=0o700, exist_ok=True)
    names = set()
    try:
        names.update(subprocess.run(["hostname", "-I"], capture_output=True, text=True, timeout=5).stdout.split())
    except (OSError, subprocess.SubprocessError):
        pass
    names.update(x for x in [c["shared_ip"], c["pis"][0]["ip"], c["pis"][1]["ip"], "127.0.0.1"] if x)
    host = socket.gethostname()
    san = []
    for n in sorted(names):
        try:
            ipaddress.ip_address(n)
            san.append("IP:" + n)
        except ValueError:
            pass
    if re.fullmatch(r"[A-Za-z0-9-]{1,63}", host):
        san += ["DNS:" + host, "DNS:" + host + ".local", "DNS:" + host + ".lan"]
    cert, key = cert_paths()
    r = subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-sha256", "-days", "825",
                        "-keyout", key + ".tmp", "-out", cert + ".tmp", "-subj", f"/CN={host} DNS Pair Watch",
                        "-addext", "subjectAltName=" + ",".join(san),
                        "-addext", "basicConstraints=critical,CA:FALSE",
                        "-addext", "extendedKeyUsage=serverAuth"],
                       capture_output=True, text=True, timeout=60)
    if r.returncode != 0:
        raise RuntimeError((r.stderr.strip().splitlines() or ["openssl failed"])[-1])
    os.chmod(key + ".tmp", 0o600)
    os.replace(key + ".tmp", key)
    os.replace(cert + ".tmp", cert)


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


class Handler(http.server.SimpleHTTPRequestHandler):
    def end_headers(self):
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Cache-Control", "no-store")
        super().end_headers()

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
        if not u.path.startswith("/api/"):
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
        self.send_header("Access-Control-Allow-Headers", "X-DPW-Pin, X-Piwatch-Pin, Content-Type")
        self.send_header("Access-Control-Expose-Headers", "Content-Disposition")
        self.send_header("Access-Control-Max-Age", "600")
        self.end_headers()

    def _pin_ok(self):
        try:
            salt, digest = open(TOKEN).read().strip().split(":", 1)
        except (OSError, ValueError):
            self._json(403, {"error": "No PIN set on this Pi. Rerun the installer with a PIN."})
            return False
        pin = self.headers.get("X-DPW-Pin") or self.headers.get("X-Piwatch-Pin") or ""
        if not hmac.compare_digest(hashlib.sha256((salt + pin).encode()).hexdigest(), digest):
            time.sleep(1)  # slows down guessing
            self._json(401, {"error": "Wrong PIN"})
            return False
        return True

    def _set_pin(self, body):
        new = body.get("new", "")
        if not isinstance(new, str) or len(new) < 6 or len(new) > 64:
            return self._json(400, {"error": "The new PIN must have 6 to 64 characters"})
        salt = os.urandom(16).hex()
        tmp = TOKEN + ".tmp"
        with open(tmp, "w") as f:
            f.write(salt + ":" + hashlib.sha256((salt + new).encode()).hexdigest() + "\n")
        os.chmod(tmp, 0o600)
        os.replace(tmp, TOKEN)
        return self._json(200, {"changed": True})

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
                return self._json(500, {"error": f"Not saved, HTTPS needs a certificate and making one failed: {e}"})
        save_config(new)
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
        req = {"action": action, "peer": peer}
        if action == "proxy-servers":
            servers = body.get("servers")
            if (not isinstance(servers, list) or not 1 <= len(servers) <= 8
                    or not all(isinstance(s, str) and re.fullmatch(r"[A-Za-z0-9._-]{1,40}", s) for s in servers)):
                return self._json(400, {"error": "Tick between one and eight encrypted servers"})
            req["servers"] = servers
        if busy(now):
            return self._json(409, {"error": "This Pi is busy with another task right now"})
        with open(os.path.join(SPOOLDIR, "action.request"), "w") as f:
            json.dump(req, f)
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
        if path not in ("/api/gravity", "/api/pin", "/api/action", "/api/backup", "/api/config", "/api/cert"):
            return self.send_error(404)
        if not self._pin_ok():
            return
        body = self._body()
        if path == "/api/config":
            return self._save_config(body)
        if path == "/api/cert":
            try:
                make_cert(load_config())
            except Exception as e:
                return self._json(500, {"error": f"Could not make a certificate: {e}"})
            if SERVING_HTTPS:
                restart_soon()
            return self._json(200, {"made": True, "tls": cert_info(), "restart": SERVING_HTTPS})
        if path == "/api/pin":
            return self._set_pin(body)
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
        return self._json(202, {"queued": int(now)})

    def log_message(self, *a):
        pass


SERVING_HTTPS = False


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
    srv.serve_forever()


if __name__ == "__main__":
    main()
