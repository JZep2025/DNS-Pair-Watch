#!/usr/bin/env python3
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
#
# Serves the dashboard and this Pi's history, over HTTP or HTTPS, on the port set in conf/config.json (8099 by default).
# Read endpoints: /api/config, /api/ca, /api/me, /api/users, /api/audit, /api/stats, /api/latest, /api/raw, /api/hourly, /api/events, /api/upstreams, /api/backups, /info.json
# Sign in: /api/login, /api/logout, /api/password. Operators: /api/gravity, /api/action, /api/backup (download).
# Admins: /api/config (save), /api/cert, /api/users, /api/unlock. /api/refresh needs no sign in.
# Linked systems such as ResSec Control: /api/link/v1/*, over HTTPS only, with a link token (see dpw_link.py).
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
import dpw_cfg as cfgm  # noqa: E402  the Pis, their sites and shared addresses
import dpw_mqtt  # noqa: E402  Home Assistant over MQTT
import dpw_threat  # noqa: E402  machine generated names and DNS tunnelling
import dpw_fleet  # noqa: E402  one central view across several installations
import dpw_secview  # noqa: E402  rogue DHCP, new devices, bypass, canary names and the Pi watch
import dpw_siem  # noqa: E402  alerts and findings to a SIEM
import dpw_link  # noqa: E402  link tokens and the link API for ResSec Control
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
ACTIONS = {"pihole-up", "apt-update", "apt-upgrade", "eeprom-update", "docker-update", "dpw-update", "proxy-servers", "nebula-sync", "reboot", "backup",
           "backup-test", "failover-drill", "domain-rule", "acme-issue", "quarantine", "blocklists", "special-domains", "lan-scan"}
NO_PEER = {"backup", "backup-test", "dpw-update", "domain-rule", "acme-issue", "quarantine", "blocklists", "special-domains", "lan-scan"}
QUARANTINE = os.path.join(BASE, "quarantine.json")
SCAN_CONF = os.path.join(BASE, "conf", "scan.json")
BLOCKLISTS = {"tif-mini": "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/adblock/tif.mini.txt",
              "tif-medium": "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/adblock/tif.medium.txt",
              "tif": "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/adblock/tif.txt",
              "doh": "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/adblock/doh.txt"}
ACME = os.path.join(BASE, "conf", "acme.json")      # tasks that cannot interrupt DNS
DOMAIN_RE = re.compile(r"(?=.{1,253}$)([a-z0-9_]([a-z0-9_-]{0,61}[a-z0-9_])?\.)*[a-z0-9_]([a-z0-9_-]{0,61}[a-z0-9_])?")
_last_refresh = [0.0]


DEFAULTS = cfgm.DEFAULTS
_ip = cfgm.ip
clean_config = cfgm.clean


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
            "by_ca": bool(ca and ca["name"] and ca["name"] in issuer), "ca": ca,
            "acme": "Let's Encrypt" in issuer or "(STAGING)" in issuer, "acme_set": os.path.exists(ACME)}


_cert_fp = {"key": None, "fp": ""}


def cert_fp():
    """The SHA-256 of the served certificate's DER encoding, as 64 lowercase hexadecimal characters: what a linked
    system pins and what a person compares on the Security page."""
    cert, _ = cert_paths()
    try:
        st = os.stat(cert)
        key = (st.st_mtime_ns, st.st_size)
        if _cert_fp["key"] != key:
            pem = open(cert).read()
            first = re.search(r"-----BEGIN CERTIFICATE-----.+?-----END CERTIFICATE-----", pem, re.S)
            _cert_fp.update(key=key, fp=hashlib.sha256(ssl.PEM_cert_to_DER_cert(first.group(0))).hexdigest() if first else "")
        return _cert_fp["fp"]
    except (OSError, ValueError):
        return ""


def pair_addresses(c):
    """This Pi's own addresses, its own entry in the settings and its site's shared address: the names its
    certificate covers. Link local IPv6 addresses are left out, browsers cannot use them in a URL."""
    me = whoami(c)
    names = {a for a in cfgm.local_addrs() if not ipaddress.ip_address(a).is_link_local}
    names.update(x for x in [cfgm.shared_of(c, me), c["pis"][me]["ip"], "127.0.0.1"] if x)
    return sorted(names)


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


def peer_get(c, j, path, token):
    p = c["pis"][j]
    if not p["ip"]:
        return None
    scheme = "https" if c["https"] else "http"
    url = cfgm.url(c, j, path)
    ctx = None
    if scheme == "https" and p.get("dns_name"):
        ctx = _ssl.create_default_context()     # a public certificate for its name, checked like any website
    elif scheme == "https":
        pin = PEER_CA if j == _first_peer(c) else os.path.join(os.path.dirname(PEER_CA), f"peer_ca_{re.sub(r'[^0-9a-f.]', '_', p['ip'].lower())}.pem")
        if not os.path.exists(pin):
            raw = _ssl.create_default_context()
            raw.check_hostname, raw.verify_mode = False, _ssl.CERT_NONE
            with urllib.request.urlopen(cfgm.url(c, j, "/api/ca"), timeout=10, context=raw) as r:
                open(pin, "wb").write(r.read())
        if not os.path.exists(PEER_CA):
            open(PEER_CA, "wb").write(open(pin, "rb").read())
        ctx = _ssl.create_default_context(cafile=PEER_CA)
        for extra in sorted(f for f in os.listdir(os.path.dirname(PEER_CA)) if f.startswith("peer_ca_")):
            ctx.load_verify_locations(os.path.join(os.path.dirname(PEER_CA), extra))
    req = urllib.request.Request(url, headers={"Authorization": "Bearer " + token} if token else {})
    with urllib.request.urlopen(req, timeout=20, context=ctx) as r:
        return r.read()


def _first_peer(c):
    o = cfgm.others(c, whoami(c))
    return o[0] if o else None


def report(month, token, peer_tokens, user):
    """peer_tokens: index of a Pi -> the session token this browser holds for it."""
    c = load_config()
    me = whoami(c)
    frm, to = dpw_report.month_range(month)
    n = len(c["pis"])
    names = [p["name"] for p in c["pis"]]
    rows, drills, audits, chains = [[] for _ in range(n)], [[] for _ in range(n)], [[] for _ in range(n)], [{} for _ in range(n)]
    rows[me] = [(r[0], r[2], r[12]) for r in DATA.window(frm, to)]
    try:
        drills[me] = json.load(open(os.path.join(WWW, "drills.json")))
    except (OSError, ValueError):
        pass
    audits[me] = sec.audit_read(frm, to)
    chains[me] = sec.audit_verify()
    for other in cfgm.others(c, me):
        peer_token = peer_tokens.get(other, "")
        try:
            for line in peer_get(c, other, f"/api/raw?from={frm}&to={to}", peer_token).decode().splitlines()[1:]:
                v = dict(zip(COLS, line.split(",")))
                rows[other].append((int(v["ts"]), v.get("dns_ok") == "1", int(v["vip"]) if v.get("vip") not in (None, "") else None))
            try:
                drills[other] = json.loads(peer_get(c, other, "/drills.json", peer_token))
            except Exception:
                pass
            a = json.loads(peer_get(c, other, f"/api/audit?from={frm}&to={to}&limit=5000", peer_token))
            audits[other], chains[other] = a.get("entries", []), a.get("verify", {})
        except Exception as e:
            chains[other] = {"ok": False, "entries": 0, "broken_at": 0, "why": f"not reachable: {str(e)[:80]}"}
    sites = [cfgm.site_of(c, i) for i in range(n)]
    return dpw_report.build(month, names, rows, drills, audits, chains, ", ".join(s["shared_ip"] for s in c["sites"] if s["shared_ip"]), user,
                            sites=sites)


# ---- the Security page

def clean_siem(new, cur):
    out = json.loads(json.dumps(cur))
    if new.get("format") in ("json", "cef"):
        out["format"] = new["format"]
    for k in ("findings", "jsonfile"):
        if k in new:
            out[k] = bool(new[k])
    h = new.get("hec") or {}
    url = str(h.get("url", out["hec"].get("url", ""))).strip()
    if url and not re.fullmatch(r"https?://[^\s]{4,300}", url):
        raise ValueError("the Splunk HEC address must start with http:// or https://")
    tok = str(h.get("token", "") or "").strip()
    if tok and not re.fullmatch(r"[A-Za-z0-9-]{8,64}", tok):
        raise ValueError("the Splunk HEC token does not look right")
    out["hec"] = {"on": bool(h.get("on", out["hec"].get("on"))) and bool(url), "url": url, "token": tok or out["hec"].get("token", ""),
                  "verify": bool(h.get("verify", out["hec"].get("verify", True)))}
    return out


def blocklist_state():
    try:
        con = sqlite3.connect(f"file:{gravity_path()}?mode=ro", uri=True, timeout=5)
        try:
            rows = {a: (e, n) for a, e, n in con.execute("select address, enabled, number from adlist")}
        finally:
            con.close()
    except sqlite3.Error:
        return None
    return {k: {"on": bool(rows[u][0]), "domains": rows[u][1]} for k, u in BLOCKLISTS.items() if u in rows}


def security_view(refresh=False):
    c = load_config()
    me = whoami(c)
    s = dpw_secview.settings()
    g = dpw_secview.guard()
    views = peer_views(c, me, refresh)
    merged = dpw_secview.merge(views)
    now = time.time()
    exclude = dpw_secview.allowed_dns(c, s)
    gw = (g.get("net") or {}).get("gateway")
    if gw:
        exclude.add(gw)
    sus, never = dpw_secview.bypass(merged, s, exclude, now)
    known = dpw_secview._load(dpw_secview.KNOWN, {})
    recent = sorted((d for m, d in merged.items() if known.get("macs", {}).get(m, 0) > (known.get("since") or now) + 60
                     and now - known["macs"][m] < 14 * 86400), key=lambda d: -known["macs"][d["mac"]])[:30]
    for d in recent:
        d["noticed"] = known["macs"][d["mac"]]
    try:
        q = json.load(open(QUARANTINE))
    except (OSError, ValueError):
        q = {}
    try:
        nrd = json.load(open(os.path.join(BASE, "nrd", "meta.json")))
    except (OSError, ValueError):
        nrd = {}
    hits = []
    if s["canaries"]:
        try:
            hits = dpw_threat.canary_hits(ftl_path(), s["canaries"], now - 7 * 86400, now)
        except sqlite3.Error:
            pass
    allowed = dpw_secview.allowed_dns(c, s)
    dv = dpw_secview.dhcp_verdict(g.get("net"), allowed)
    rv = dpw_secview.ra_verdict(g.get("net"), allowed)
    return {"pi": c["pis"][me]["name"], "settings": s, "pair": dpw_secview.pair_fp(), "peers_seen": len(views) - 1,
            "guard": {"ts": g.get("ts"), "baseline": g.get("baseline"), "events": g.get("events", [])[-60:], "net": g.get("net", {}),
                      "pihole": g.get("pihole", {}), "ssh_sources": g.get("ssh_sources")},
            "dhcp": dv and {"bad": dv[0], "text": dv[1]}, "ra": rv and {"bad": rv[0], "text": rv[1]},
            "devices": {"count": len(merged), "new": recent, "bypass": sus[:30], "never": never[:40]},
            "quarantine": {k: {kk: v.get(kk) for kk in ("label", "since", "by", "allow", "reason", "ref", "via")} for k, v in q.items()},
            "link": {"https": SERVING_HTTPS, "fingerprint": cert_fp() if SERVING_HTTPS else "", "tokens": dpw_link.listing()},
            "ressec": dpw_link.names_index(),
            "blocklists": blocklist_state(), "nrd": nrd, "canary_hits": [{"ts": t, "client": cl, "domain": d} for t, cl, d in hits][-30:],
            "scan": scan_view(brief=True)}


def scan_view(brief=False):
    out = {}
    for k, path in (("state", os.path.join(BASE, "scan", "state.json")), ("result", os.path.join(BASE, "scan", "result.json")),
                    ("conf", SCAN_CONF)):
        try:
            out[k] = json.load(open(path))
        except (OSError, ValueError):
            out[k] = None
    if brief and out["result"]:
        r = out["result"]
        out["result"] = {k: r.get(k) for k in ("started", "finished", "findings", "targets")}
        out["result"]["hosts"] = len(r.get("hosts") or [])
    return out


def reputation(name):
    """What abuse.ch (URLhaus and ThreatFox) and VirusTotal know about a domain, with the keys set under Integrations."""
    keys = sec.integrations().get("reputation") or {}
    base = dpw_threat.registrable(name)
    out = {"name": name, "domain": base}

    def post(url, data, headers):
        req = urllib.request.Request(url, data=data, headers=dict(headers, **{"User-Agent": "DNS Pair Watch"}), method="POST")
        with urllib.request.urlopen(req, timeout=15, context=_ssl.create_default_context()) as r:
            return json.loads(r.read(400000))
    if keys.get("abusech"):
        try:
            u = post("https://urlhaus-api.abuse.ch/v1/host/", urllib.parse.urlencode({"host": name}).encode(), {"Auth-Key": keys["abusech"]})
            out["urlhaus"] = {"listed": u.get("query_status") == "ok", "urls": u.get("url_count"), "link": u.get("urlhaus_reference"),
                              "online": sum(1 for x in u.get("urls") or [] if x.get("url_status") == "online"),
                              "threats": sorted({x.get("threat") for x in u.get("urls") or [] if x.get("threat")})[:5],
                              "blacklists": {k: v for k, v in (u.get("blacklists") or {}).items() if v not in ("not listed", None)}}
        except Exception as e:
            out["urlhaus"] = {"error": str(e)[:150]}
        try:
            t = post("https://threatfox-api.abuse.ch/api/v1/", json.dumps({"query": "search_ioc", "search_term": name, "exact_match": True}).encode(),
                     {"Auth-Key": keys["abusech"], "Content-Type": "application/json"})
            data = t.get("data") if isinstance(t.get("data"), list) else []
            out["threatfox"] = {"listed": bool(data), "malware": sorted({x.get("malware_printable") for x in data if x.get("malware_printable")})[:5],
                                "types": sorted({x.get("threat_type_desc") or x.get("threat_type") for x in data if x.get("threat_type")})[:5],
                                "first": min((x.get("first_seen") or "" for x in data), default="")}
        except Exception as e:
            out["threatfox"] = {"error": str(e)[:150]}
    if keys.get("virustotal"):
        try:
            req = urllib.request.Request(f"https://www.virustotal.com/api/v3/domains/{urllib.parse.quote(name)}",
                                         headers={"x-apikey": keys["virustotal"], "User-Agent": "DNS Pair Watch"})
            with urllib.request.urlopen(req, timeout=15, context=_ssl.create_default_context()) as r:
                a = json.loads(r.read(2000000)).get("data", {}).get("attributes", {})
            st = a.get("last_analysis_stats") or {}
            out["virustotal"] = {"malicious": st.get("malicious", 0), "suspicious": st.get("suspicious", 0), "harmless": st.get("harmless", 0),
                                 "undetected": st.get("undetected", 0), "reputation": a.get("reputation"), "created": a.get("creation_date"),
                                 "link": f"https://www.virustotal.com/gui/domain/{urllib.parse.quote(name)}"}
        except urllib.error.HTTPError as e:
            out["virustotal"] = {"error": "not known to VirusTotal" if e.code == 404 else f"HTTP {e.code}"}
        except Exception as e:
            out["virustotal"] = {"error": str(e)[:150]}
    out["keys"] = {"abusech": bool(keys.get("abusech")), "virustotal": bool(keys.get("virustotal"))}
    return out


def evidence(ip, frm, to, user, ipaddr, more_ips=None, mac_hint=None):
    """Every query of one device over a period, as a zip with the queries, a manifest and the fingerprint that is also
    written into the audit trail, where the hash chain keeps it from being changed later. more_ips and mac_hint come
    from the link API, which may name the device by its MAC address."""
    import csv
    import io
    import zipfile
    con = sqlite3.connect(f"file:{ftl_path()}?mode=ro", uri=True, timeout=10)
    try:
        names = dict(con.execute("select ip, name from network_addresses where name is not null").fetchall())
        mac = None
        try:
            r = con.execute("select n.hwaddr from network n join network_addresses a on a.network_id = n.id where a.ip = ?", (ip,)).fetchone()
            mac = r[0] if r and r[0] and not r[0].startswith("ip-") else None
            ips = [x for (x,) in con.execute("select a.ip from network_addresses a join network n on a.network_id = n.id where n.hwaddr = ?", (mac,))] if mac else [ip]
        except sqlite3.Error:
            ips = [ip]
        mac = mac or mac_hint
        ips = sorted(set(ips) | {ip} | set(more_ips or []))
        buf = io.StringIO()
        w = csv.writer(buf)
        w.writerow(["time_utc", "time_local", "client", "domain", "type", "status", "reply_type", "upstream"])
        n = 0
        q = ("select timestamp, client, domain, type, status, reply_type, forward from queries where timestamp >= ? and timestamp < ? and client in ("
             + ",".join("?" * len(ips)) + ") order by timestamp limit 500001")
        try:
            cur = con.execute(q, (frm, to, *ips))
        except sqlite3.OperationalError:
            cur = con.execute(q.replace(", reply_type, forward", ", null, null"), (frm, to, *ips))
        for ts, cl, dom, typ, st, rt, fw in cur:
            n += 1
            if n > 500000:
                break
            w.writerow([time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(ts)), time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(ts)), cl, dom,
                        typ, st, rt, fw or ""])
    finally:
        con.close()
    data = buf.getvalue().encode()
    digest = hashlib.sha256(data).hexdigest()
    c = load_config()
    manifest = {"what": "DNS queries of one device, read from Pi-hole's query database", "pi": c["pis"][whoami(c)]["name"],
                "host": socket.gethostname(), "device": {"ip": ip, "addresses": ips, "mac": mac, "name": names.get(ip, "")},
                "from": frm, "to": to, "rows": min(n, 500000), "truncated": n > 500000, "sha256": digest, "made_by": user,
                "made": int(time.time()), "made_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
                "columns": {"type": "Pi-hole query type number", "status": "Pi-hole status number (blocked, forwarded, cached and so on)",
                            "reply_type": "Pi-hole reply type number"}}
    sec.audit("evidence.export", "ok", user, ipaddr, f"{ip} from {frm} to {to}, {manifest['rows']} queries, sha256 {digest}", ip)
    head = sec.audit_verify(cached=True)
    manifest["audit"] = {"entries": head.get("entries"), "head": head.get("head"), "note": "the evidence.export entry in the audit "
                         "trail holds this sha256, and the audit trail's hash chain shows it was not changed later"}
    out = io.BytesIO()
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
        z.writestr("queries.csv", data)
        z.writestr("manifest.json", json.dumps(manifest, indent=1))
        z.writestr("SHA256SUMS", f"{digest}  queries.csv\n")
    return out.getvalue(), manifest


# ---- look up a name: what this Pi answers, and which of its lists and rules contain the name

def gravity_path():
    return os.path.join(os.path.dirname(ftl_path()), "gravity.db")


def lookup(name):
    out = {"name": name, "answers": [], "status": None, "ms": None, "blocked": False, "lists": [], "rules": []}
    try:
        r = subprocess.run(["dig", "+time=2", "+tries=1", "@127.0.0.1", name, "A"], capture_output=True, text=True, timeout=8).stdout
    except (OSError, subprocess.SubprocessError):
        r = ""
    m = re.search(r"status: (\w+)", r)
    out["status"] = m.group(1) if m else "no answer"
    m = re.search(r"Query time: (\d+)", r)
    out["ms"] = int(m.group(1)) if m else None
    out["answers"] = [f"{t} {v}" for t, v in re.findall(r"^\S+\s+\d+\s+IN\s+(A|AAAA|CNAME)\s+(\S+)\s*$", r, re.M)][:8]
    ede = re.search(r"EDE: \d+ \(([^)]*)\)", r)
    out["blocked"] = any(a.split()[-1] in ("0.0.0.0", "::") for a in out["answers"]) or bool(ede and re.search(r"Block|Filter|Prohibit", ede.group(1)))
    try:
        con = watch._open(gravity_path())
    except Exception:
        out["error"] = "not readable"
        return out
    try:
        for addr, en in con.execute("select a.address, a.enabled from gravity g join adlist a on a.id = g.adlist_id where g.domain = ? limit 20", (name,)):
            out["lists"].append({"list": addr, "kind": "block", "on": bool(en)})
        try:
            for addr, en in con.execute("select a.address, a.enabled from antigravity g join adlist a on a.id = g.adlist_id where g.domain = ? limit 20", (name,)):
                out["lists"].append({"list": addr, "kind": "allow", "on": bool(en)})
        except Exception:
            pass                       # Pi-hole before version 6 has no subscribed allowlists
        kinds = {0: "allow", 1: "deny", 2: "allow regex", 3: "deny regex"}
        for t, d, en in con.execute("select type, domain, enabled from domainlist where domain = ? and type in (0, 1)", (name,)):
            out["rules"].append({"kind": kinds[t], "rule": d, "on": bool(en)})
        for t, d, en in con.execute("select type, domain, enabled from domainlist where type in (2, 3) limit 3000"):
            try:
                if re.search(d.split(";")[0], name):
                    out["rules"].append({"kind": kinds[t], "rule": d, "on": bool(en)})
            except re.error:
                continue
    except Exception as e:
        out["error"] = str(e)[:120]
    finally:
        con.close()
    return out


def weekly_summary(c, me, now):
    """The text of the weekly summary this Pi sends about itself."""
    name = c["pis"][me]["name"]
    rows = DATA.window(now - 7 * 86400, now)
    oks = [r[2] for r in rows if r[2] is not None]
    temps = [r[1] for r in rows if r[1] is not None]
    st_ = stats(int(now) - 7 * 86400, int(now))
    last = rows[-1] if rows else None
    parts = [f"{name}, the last 7 days."]
    if oks:
        parts.append(f"DNS answered {100 * sum(1 for x in oks if x) / len(oks):.2f}% of its checks.")
    if "total" in st_:
        parts.append(f"{st_['total']:,} queries, {st_['blocked']:,} blocked ({100 * st_['blocked'] / (st_['total'] or 1):.1f}%).")
    if temps:
        parts.append(f"Warmest {max(temps):.0f} °C.")
    if last:
        waiting = [f"Pi-hole upgrade available" if last[5] else "", f"{int(last[6])} system updates waiting" if last[6] else ""]
        waiting = [w for w in waiting if w]
        parts.append(", ".join(waiting) + "." if waiting else "No updates waiting.")
    b = backups()
    if b:
        parts.append(f"Last configuration backup {time.strftime('%d %b %H:%M', time.localtime(b[0]['time']))}.")
    v = sec.audit_verify()
    parts.append("Audit trail intact." if v["ok"] else f"Audit trail BROKEN at entry {v.get('broken_at')}.")
    others = []
    for j in cfgm.others(c, me):
        others.append(f"{c['pis'][j]['name']} {'answers' if watch.dns_alive(c['pis'][j]['ip']) else 'does NOT answer'} DNS")
    if others:
        parts.append(", ".join(others) + ".")
    return " ".join(parts)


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
    v = sec.audit_verify(cached=True)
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


_who = [0.0, None, 0]


def whoami(c):
    """Which Pi in the list this is, found from this machine's own addresses (asked at most once a minute)."""
    key = json.dumps([p["ip"] for p in c["pis"]])
    if time.time() - _who[0] > 60 or _who[1] != key:
        _who[:] = [time.time(), key, cfgm.whoami(c)]
    return _who[2]


def alert_loop():
    """Once a minute: is DNS answering here and on the other Pi, is it hot, did the shared address move,
    did a sync fail, does storage show wear. Sends what changed, with a back to normal message."""
    down, loops, threat_seen = {}, 0, [[]]
    while True:
        time.sleep(60)
        try:
            c = load_config()
            me = whoami(c)
            alive = {me: True}
            for j in cfgm.others(c, me):
                ok = watch.dns_alive(c["pis"][j]["ip"])
                alive[j] = ok
                down[c["pis"][j]["ip"]] = 0 if ok else down.get(c["pis"][j]["ip"], 0) + 1
            # every Pi watches every other one, and only the first Pi in the list that still answers reports
            # a Pi that went down, so one outage gives one message, not one from each Pi
            peers = [{"ip": c["pis"][j]["ip"], "name": c["pis"][j]["name"], "down": down.get(c["pis"][j]["ip"], 0),
                      "quiet": cfgm.reporter(c, j, alive) != me} for j in cfgm.others(c, me)]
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
            mine = dict(c, shared_ip=cfgm.shared_of(c, me))
            if loops % 10 == 0:
                try:
                    threat_seen[0] = threats_today()
                except Exception:
                    pass
            info["threats"] = threat_seen[0]
            try:
                info["sec_cond"], info["sec_events"] = security_findings(c, me, alive, time.time())
            except Exception as e:
                sec.audit("security.check", "failed", "system", "", str(e)[:200])
            if os.path.exists(dpw_fleet.FLEET):
                try:
                    info["fleet"] = dpw_fleet.poll()
                except Exception:
                    pass
            watch.run_once(c["pis"][me]["name"], DATA.get()[-5:], info, mine, peers, sec.audit)
            try:
                cond_, events_ = watch.evaluate(c["pis"][me]["name"], DATA.get()[-5:], info, mine, peers)
                found = dpw_siem.feed(sec.integrations(), c["pis"][me]["name"], cond_, events_)
                dpw_link.record(found, c["pis"][me]["name"])
            except Exception:
                pass
            watch.maybe_summary(lambda: weekly_summary(c, me, time.time()), sec.audit)
            loops += 1
            if loops % 2 == 0:
                outside(c, me, info, mine, peers)
        except Exception as e:
            try:
                sec.audit("alert.check", "failed", "system", "", str(e)[:200])
            except Exception:
                pass
OUTSIDE = {"mqtt": None, "heartbeat": None}   # the last error of each, shown under Integrations


def outside(c, me, info, mine, peers):
    """Every two minutes: tell Home Assistant how this Pi is, and ping a heartbeat address while DNS answers here."""
    rows = DATA.get()
    last = dict(zip(["ts", "temp", "ok", "ms", "thr", "ph", "os", "up", "fan", "volts", "watts", "nvme", "vip"], rows[-1])) if rows else {}
    dns_ok = bool(last.get("ok")) and time.time() - (last.get("ts") or 0) < 600
    integ = sec.integrations()
    hb = integ.get("heartbeat") or {}
    if hb.get("on") and hb.get("url") and dns_ok:
        try:
            req = urllib.request.Request(hb["url"], headers={"User-Agent": "DNS Pair Watch"})
            with urllib.request.urlopen(req, timeout=10, context=_ssl.create_default_context()) as r:
                r.read(200)
            OUTSIDE["heartbeat"] = None
        except Exception as e:
            OUTSIDE["heartbeat"] = str(e)[:200]
    if not dpw_mqtt.settings()["on"]:
        return
    name = c["pis"][me]["name"]
    dpw_mqtt.ME = name
    lt = time.localtime()
    midnight = int(time.mktime((lt.tm_year, lt.tm_mon, lt.tm_mday, 0, 0, 0, 0, 0, -1)))
    try:
        st = stats(midnight, int(time.time()))
    except Exception:
        st = {}
    total, blocked = st.get("total") or 0, st.get("blocked") or 0
    try:
        cond, _ = watch.evaluate(name, rows[-5:], info, mine, peers)
        problems = [v[1] for v in cond.values() if v[0] and not (len(v) > 2 and v[2])]
    except Exception:
        problems = []
    try:
        sus = len(threats_today())
    except Exception:
        sus = 0
    up = last.get("up")
    state = {"dns": "ON" if dns_ok else "OFF", "serving": "ON" if str(last.get("vip")) == "1" else "OFF", "problem": "ON" if problems else "OFF",
             "temp": last.get("temp"), "ms": last.get("ms"), "queries": total, "blocked": blocked,
             "blocked_pct": round(100 * blocked / total, 1) if total else 0, "updates": last.get("os") or 0,
             "uptime": time.strftime("%Y-%m-%dT%H:%M:%S%z", time.localtime(time.time() - float(up))) if up not in (None, "") else None,
             "suspicious": sus}
    try:
        ver = json.load(open(os.path.join(WWW, "version.json")))["version"]
    except (OSError, ValueError, KeyError):
        ver = "?"
    OUTSIDE["mqtt"] = dpw_mqtt.publish_state(name, ver, cfgm.url(c, me, "/"), state, problems)


def summary():
    """What a central view shows about this installation, as this Pi sees it."""
    c = load_config()
    me = whoami(c)
    rows = DATA.get()
    keys = ["ts", "temp", "ok", "ms", "thr", "ph", "os", "up", "fan", "volts", "watts", "nvme", "vip"]
    last = dict(zip(keys, rows[-1])) if rows else {}
    try:
        info = json.load(open(os.path.join(WWW, "info.json")))
    except (OSError, ValueError):
        info = {}
    try:
        ver = json.load(open(os.path.join(WWW, "version.json")))["version"]
    except (OSError, ValueError, KeyError):
        ver = "?"
    now = int(time.time())
    try:
        st = stats(now - 86400, now)
    except Exception:
        st = {}
    try:
        cond, _ = watch.evaluate(c["pis"][me]["name"], rows[-5:], info, dict(c, shared_ip=cfgm.shared_of(c, me)), [])
        problems = [v[1] for v in cond.values() if v[0]]
    except Exception:
        problems = []
    pis = []
    for j, p in enumerate(c["pis"]):
        if not p["ip"]:
            continue
        if j == me:
            fresh = bool(last) and now - (last.get("ts") or 0) < 600
            pis.append({"name": p["name"], "site": cfgm.site_of(c, j), "me": True, "dns": bool(last.get("ok")) and fresh, "ms": last.get("ms"),
                        "temp": last.get("temp"), "updates": last.get("os"), "serving": str(last.get("vip")) == "1", "version": ver})
        else:
            pis.append({"name": p["name"], "site": cfgm.site_of(c, j), "me": False, "dns": watch.dns_alive(p["ip"])})
    try:
        sus = len(threats_today())
    except Exception:
        sus = 0
    return {"installation": ", ".join(sorted({s_["name"] for s_ in c.get("sites", [])})) or c["pis"][me]["name"], "from": c["pis"][me]["name"],
            "version": ver, "ts": now, "pis": pis, "problems": problems, "queries_24h": st.get("total"), "blocked_24h": st.get("blocked"),
            "suspicious": sus, "url": cfgm.url(c, me, "/")}


def run_threats(frm, to, ign=None):
    nrd = dpw_threat.open_nrd() if dpw_secview.settings()["nrd"] else None
    try:
        return dpw_threat.analyse(ftl_path(), frm, to, ign, nrd=nrd)
    finally:
        if nrd:
            nrd.close()


def threats_today():
    now = int(time.time())
    ign = dpw_threat.load_ignore()
    return cached(("threats", (now - 86400) // 300, now // 300, len(ign)), 300, lambda: run_threats(now - 86400, now, ign))["items"]


# ---- the security checks: what this Pi and the other Pis see, combined

PEER_VIEWS = {}     # index -> (time, view)


def peer_views(c, me, refresh=False):
    """This Pi's view and every other Pi's, asked with the pair key. A Pi that cannot be asked is left out."""
    views = [dpw_secview.view()]
    key = dpw_secview.pair_key()
    for j in cfgm.others(c, me):
        hit = PEER_VIEWS.get(j)
        if key and (refresh or not hit or time.time() - hit[0] > 600):
            try:
                PEER_VIEWS[j] = (time.time(), json.loads(peer_get(c, j, "/api/pair/view", key)))
            except Exception:
                PEER_VIEWS.pop(j, None)
        if PEER_VIEWS.get(j) and time.time() - PEER_VIEWS[j][0] < 1800:
            views.append(PEER_VIEWS[j][1])
    return views


_canary_since = [time.time() - 300]


def security_findings(c, me, alive, now):
    """The alert engine's extra conditions and events, worked out once a minute."""
    s = dpw_secview.settings()
    views = peer_views(c, me)
    reporter = cfgm.reporter(c, -1, alive) == me
    g = dpw_secview.guard()
    cond, events = dpw_secview.conditions(c, c["pis"][me]["name"], views, s, now, reporter, g.get("events", []))
    if s["canaries"]:
        try:
            hits = dpw_threat.canary_hits(ftl_path(), s["canaries"], _canary_since[0] - 120, now)
            events += dpw_secview.canary_events(c["pis"][me]["name"], hits)
        except sqlite3.Error:
            pass
    _canary_since[0] = now
    try:
        st = json.load(open(os.path.join(BASE, "scan", "state.json")))
        if st.get("state") == "done" and now - st.get("finished", 0) < 3 * 86400:
            events.append(("scan", f"{c['pis'][me]['name']}: the vulnerability scan finished, {st.get('note', '')}. See Security, Vulnerability scan",
                           f"scan:{st['finished']}", {"mitre": []}))
    except (OSError, ValueError):
        pass
    return cond, events


# ---- devices for the link API and for quarantine: every address the Pis know for each device

def devices_merged(refresh=False):
    c = load_config()
    return dpw_secview.merge(peer_views(c, whoami(c), refresh))


def load_quarantine():
    try:
        q = json.load(open(QUARANTINE))
        return q if isinstance(q, dict) else {}
    except (OSError, ValueError):
        return {}


def ftl_mac(ip):
    """(the MAC address Pi-hole's network table holds for an address or None, the name it holds)."""
    try:
        con = sqlite3.connect(f"file:{ftl_path()}?mode=ro", uri=True, timeout=5)
        try:
            r = con.execute("select n.hwaddr, a.name from network n join network_addresses a on a.network_id = n.id where a.ip = ?", (ip,)).fetchone()
        finally:
            con.close()
    except sqlite3.Error:
        return None, ""
    mac = (r[0] or "").lower() if r else ""
    return (mac if dpw_secview.MAC_RE.fullmatch(mac) else None), (r[1] if r and r[1] else "")


def resolve_client(target, merged=None):
    """(the quarantine key, the MAC address or None, every IP address known for the device, its name) for a MAC or an IP
    address. The key is the MAC address whenever one is known, so a quarantine follows the device to a new address."""
    merged = devices_merged() if merged is None else merged
    t = str(target).strip().lower()
    if dpw_secview.MAC_RE.fullmatch(t):
        d = merged.get(t) or {}
        return t, t, list(d.get("ips") or []), d.get("name") or ""
    ip = str(ipaddress.ip_address(t))
    mac, name = ftl_mac(ip)
    if not mac:
        mac = next((m for m, d in merged.items() if ip in (d.get("ips") or [])), None)
    if not mac:
        return ip, None, [ip], name
    d = merged.get(mac) or {}
    return mac, mac, [ip] + [a for a in d.get("ips") or [] if a != ip], name or d.get("name") or ""


def quarantine_refused(c, idents):
    """The ones among these addresses that are one of the Pis, a shared address, a trusted DNS server or the router."""
    st = dpw_secview.settings()
    refuse = dpw_secview.allowed_dns(c, st) | {(dpw_secview.guard().get("net") or {}).get("gateway") or ""}
    return sorted(set(idents) & refuse)


_q24 = {"t": 0, "v": {}}


def queries_24h():
    """Questions per client address over the last 24 hours, from Pi-hole's query database, read at most every 5 minutes."""
    now = time.time()
    if now - _q24["t"] > 300:
        try:
            con = sqlite3.connect(f"file:{ftl_path()}?mode=ro", uri=True, timeout=10)
            try:
                _q24["v"] = dict(con.execute("select client, count(*) from queries where timestamp >= ? group by client", (int(now) - 86400,)).fetchall())
            finally:
                con.close()
        except sqlite3.Error:
            _q24["v"] = {}
        _q24["t"] = now
    return _q24["v"]


def _ip_key(a):
    try:
        x = ipaddress.ip_address(a)
        return (x.version, int(x))
    except (ValueError, TypeError):
        return (9, 0)


def link_devices(now=None):
    """Every device the Pis know, with the state the link API's contract describes."""
    c = load_config()
    s = dpw_secview.settings()
    merged = devices_merged()
    now = now or time.time()
    exclude = dpw_secview.allowed_dns(c, s)
    gw = (dpw_secview.guard().get("net") or {}).get("gateway")
    if gw:
        exclude.add(gw)
    sus, never = dpw_secview.bypass(merged, s, exclude, now)
    sus, never = {d["mac"] for d in sus}, {d["mac"] for d in never}
    known = dpw_secview._load(dpw_secview.KNOWN, {}).get("macs", {})
    q, idx, q24, ign = load_quarantine(), dpw_link.names_index(), queries_24h(), set(s["bypass_ignore"])
    out = []
    for mac, d in merged.items():
        ips = d.get("ips") or []
        v4, v6 = [a for a in ips if ":" not in a], [a for a in ips if ":" in a]
        firsts = [x for x in (d.get("first"), d.get("present_first"), known.get(mac)) if x]
        first = int(min(firsts)) if firsts else None
        if mac in ign:
            state = "ignored"
        elif first and now - first < 86400:
            state = "new"
        elif mac in sus:
            state = "stopped"
        elif mac in never or not d.get("queries"):
            state = "never"
        else:
            state = "ok"
        seen = [x for x in (d.get("present_last"), d.get("last_query"), d.get("neigh")) if x]
        out.append({"mac": mac, "ip": (v4 or v6 or [None])[0], "ipv6": v6, "name": d.get("name") or "", "vendor": d.get("vendor") or "",
                    "first_seen": first, "last_seen": int(max(seen)) if seen else None, "last_query": d.get("last_query") or None,
                    "queries_24h": sum(q24.get(a, 0) for a in ips), "state": state,
                    "quarantined": mac in q or any(a in q for a in ips), "label": dpw_link.label_for(idx, mac, ips)})
    out.sort(key=lambda x: (_ip_key(x["ip"]), x["mac"]))
    return {"generated": int(now), "devices": out}


def queue_quarantine(c, req, now):
    """Hands a quarantine request to the root side: at once through the action spool when this Pi is free, otherwise into
    the link queue that the Pi watch works through on its next tick, every two minutes. Answers (state, detail)."""
    me = whoami(c)
    req = dict(req, action="quarantine", peer=",".join(c["pis"][j]["ip"] for j in cfgm.mates(c, me)), shared_ip=cfgm.shared_of(c, me))
    if not busy(now):
        with open(os.path.join(SPOOLDIR, "action.request"), "w") as f:
            json.dump(req, f)
        return "queued", "applied within 10 seconds"
    qd = os.path.join(SPOOLDIR, "link-q")
    os.makedirs(qd, mode=0o700, exist_ok=True)
    if len(os.listdir(qd)) >= 50:
        raise OSError("too many quarantine requests waiting")
    with open(os.path.join(qd, f"{int(now * 1000)}-{os.urandom(3).hex()}.json"), "w") as f:
        json.dump(req, f)
    return "queued", "this Pi is busy with another task, applied within 2 minutes of it finishing"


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


PUBLIC_FILES = {"/api/health", "/", "/index.html", "/help.html", "/help.de.html", "/help.fr.html", "/help.it.html", "/help.es.html", "/help.el.html", "/help.js", "/i18n.js", "/maint.json", "/favicon.ico", "/favicon.svg", "/favicon-32.png", "/manifest.json",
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
                hosts += [f"http://{cfgm.host(p['ip'])}:{port}", f"https://{cfgm.host(p['ip'])}:{port}"]
                if p.get("dns_name"):
                    hosts.append(f"https://{p['dns_name']}:{port}")
        for site in c["sites"]:
            if site["shared_ip"]:
                h = cfgm.host(site["shared_ip"])
                hosts += [f"http://{h}:{c['port']}", f"https://{h}:{c['port']}"]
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
        a = self.client_address[0]
        return a[7:] if a.startswith("::ffff:") else a

    def _peer_tokens(self):
        """X-DPW-Peers: JSON {index: token} for every other Pi. X-DPW-Peer, from version 28, is the token
        for the other Pi of a pair."""
        out = {}
        try:
            for k, v in json.loads(self.headers.get("X-DPW-Peers") or "{}").items():
                if str(k).isdigit() and isinstance(v, str) and len(v) < 200:
                    out[int(k)] = v
        except ValueError:
            pass
        old = self.headers.get("X-DPW-Peer", "")
        if old and not out:
            c = load_config()
            o = cfgm.others(c, whoami(c))
            if o:
                out[o[0]] = old
        return out

    def _token(self):
        h = self.headers.get("Authorization", "")
        tok = h[7:].strip() if h.startswith("Bearer ") else ""
        # a link token opens the link API and nothing else, not even what a session or another token could open
        return "" if tok.startswith("dpwl_") else tok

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

    def _body(self, limit=8000):
        try:
            n = int(self.headers.get("Content-Length", "0"))
            b = json.loads(self.rfile.read(min(n, limit)) or b"{}")
            return b if isinstance(b, dict) else {}
        except ValueError:
            return {}

    # ---- the link API for ResSec Control: /api/link/v1, HTTPS only, link tokens only

    LINK_ROUTES = {("GET", "/info"): "read", ("GET", "/devices"): "read", ("GET", "/findings"): "read",
                   ("GET", "/quarantine"): "read", ("POST", "/quarantine"): "quarantine", ("POST", "/names"): "names",
                   ("GET", "/evidence"): "evidence"}

    def _link_fail(self, code, why, name, detail):
        """A refused link request: counted against the source address and written to the audit trail, at most ten
        entries a minute from one address so a flood cannot fill the trail."""
        ip = self._ip()
        LINK_FAILS.hit(ip)
        if LINK_AUDIT.hit(ip):
            sec.audit("link.auth", "failed", "link:" + (name or "unknown"), ip, detail, name or "")
        return self._json(code, {"error": why})

    def _link(self, method):
        if not SERVING_HTTPS:
            # never over plain HTTP: no answer at all, so nothing can be read or sent in the clear
            self.close_connection = True
            return None
        u = urllib.parse.urlparse(self.path)
        ip = self._ip()
        # a body up to 1 MB is read before anything is answered, so a refusal does not cut the connection mid request
        raw, too_big, bad_len = b"", False, False
        if method in ("POST", "PUT", "PATCH", "DELETE"):
            try:
                n = int(self.headers.get("Content-Length", "0"))
            except ValueError:
                n = -1
            if n < 0 or n > dpw_link.MAX_BODY:
                too_big, bad_len = n > dpw_link.MAX_BODY, n < 0
                self.close_connection = True
            else:
                raw = self.rfile.read(n)
        if LINK_FAILS.blocked(ip):
            return self._json(429, {"error": "Too many refused requests from this address, wait a minute"})
        h = self.headers.get("Authorization", "")
        given = h[7:].strip() if h.startswith("Bearer ") else ""
        tid, rec = dpw_link.find(given)
        if not rec:
            return self._link_fail(401, "Send a link token as a Bearer token", None,
                                   "no token" if not given else "a token this Pi does not know, or one that was withdrawn")
        now = time.time()
        if rec["expires"] and rec["expires"] <= now:
            return self._link_fail(401, "This link token has expired", rec["name"], "expired token")
        if not dpw_link.source_ok(rec, ip):
            return self._link_fail(403, f"This link token may not be used from {ip}", rec["name"], f"source address {ip} not allowed")
        if not LINK_LIMIT.hit(tid):
            return self._json(429, {"error": f"More than {dpw_link.PER_MINUTE} requests a minute with this token"})
        sub = u.path[len("/api/link/v1"):] if u.path.startswith("/api/link/v1/") else ""
        scope = self.LINK_ROUTES.get((method, sub))
        if not scope:
            return self._json(404, {"error": "No such link API path"})
        if scope not in rec["scopes"]:
            return self._json(403, {"error": f"This link token does not have the {scope} scope"})
        body = None
        if method == "POST":
            if too_big:
                return self._json(413, {"error": "The body is larger than 1 MB"})
            if bad_len:
                return self._json(400, {"error": "Bad Content-Length"})
            try:
                body = json.loads(raw or b"{}")
            except ValueError:
                return self._json(400, {"error": "The body is not JSON"})
            if not isinstance(body, dict):
                return self._json(400, {"error": "The body must be a JSON object"})
        dpw_link.touch(tid, ip, now)
        q = urllib.parse.parse_qs(u.query)
        try:
            return getattr(self, "_link_" + sub[1:] + ("_post" if method == "POST" else ""))(rec, q, body, now)
        except Exception as e:
            sec.audit("link.error", "failed", "link:" + rec["name"], ip, f"{method} {sub}: {e}"[:250])
            return self._json(500, {"error": "Something went wrong on this Pi, see its audit trail"})

    def _link_info(self, rec, q, body, now):
        c = load_config()
        try:
            ver = str(json.load(open(os.path.join(WWW, "version.json"))).get("version", ""))
        except (OSError, ValueError):
            ver = ""
        return self._json(200, {"product": "DNS Pair Watch", "version": ver, "pi": c["pis"][whoami(c)]["name"], "api": 1,
                                "scopes": rec["scopes"], "token": rec["name"]})

    def _link_devices(self, rec, q, body, now):
        return self._json(200, cached(("link-devices",), 30, link_devices))

    def _link_findings(self, rec, q, body, now):
        try:
            since = int(q.get("since", ["0"])[0])
            limit = int(q.get("limit", ["500"])[0])
        except ValueError:
            return self._json(400, {"error": "since and limit must be whole numbers"})
        if since < 0 or not 1 <= limit <= 1000:
            return self._json(400, {"error": "since must be 0 or more and limit between 1 and 1000"})
        merged = {}

        def mac_of(ip):
            if not merged:
                merged.update({a: m for m, d in devices_merged().items() for a in d.get("ips") or []} or {"": ""})
            return merged.get(ip)
        items, nxt = dpw_link.read(since, limit, mac_of)
        return self._json(200, {"findings": items, "next": nxt})

    def _link_quarantine(self, rec, q, body, now):
        out = [{"client": k, "label": v.get("label", ""), "since": v.get("since"), "by": v.get("by", ""), "reason": v.get("reason", "")}
               for k, v in load_quarantine().items()]
        return self._json(200, {"clients": sorted(out, key=lambda x: x["since"] or 0)})

    def _link_quarantine_post(self, rec, q, body, now):
        op, client = body.get("op"), body.get("client")
        if op not in ("add", "remove"):
            return self._json(400, {"error": "op must be add or remove"})
        if not isinstance(client, str) or not (dpw_link.is_mac(client.strip().lower()) or dpw_link.ip_or_none(client)):
            return self._json(400, {"error": "client must be a MAC address like 3a:1f:00:12:ab:cd or an IP address"})
        try:
            label = dpw_link.text(body.get("label"), 80, "label")
            by = dpw_link.text(body.get("by"), 40, "by")
            reason = dpw_link.text(body.get("reason"), 200, "reason")
            ref = dpw_link.text(body.get("ref"), 80, "ref")
        except ValueError as e:
            return self._json(400, {"error": str(e)})
        allow = body.get("allow") or []
        if not isinstance(allow, list) or len(allow) > 100:
            return self._json(400, {"error": "allow must be a list of at most 100 names"})
        clean = []
        for a in allow:
            x = dpw_link.allow_entry(a)
            if not x:
                return self._json(400, {"error": f"{str(a)[:80]} is not a name like nas.lan or *.push.apple.com"})
            clean.append(x)
        c = load_config()
        key, mac, ips, name = resolve_client(client)
        who = f"{by} (ResSec)" if by else "ResSec"
        cur = load_quarantine()
        inside = next((k for k in [key] + ips if k in cur), None)
        if op == "remove":
            if not inside:
                return self._json(200, {"ok": True, "state": "done", "detail": f"{client} is not in quarantine"})
            req = {"op": "q-remove", "client": inside, "user": "link"}
        else:
            bad = quarantine_refused(c, [key] + ips)
            if bad:
                return self._json(400, {"error": f"{', '.join(bad)} is one of the Pis, the shared address or the router, which cannot be put in quarantine"})
            if inside:
                return self._json(200, {"ok": True, "state": "done", "detail": f"{client} is already in quarantine"})
            merged_allow = sorted(set(dpw_secview.settings()["quarantine_allow"]) | set(clean))
            req = {"op": "q-add", "client": key, "ips": ips, "label": label or name or client, "allow": merged_allow,
                   "user": "link", "by": who, "reason": reason, "ref": ref, "via": rec["name"]}
        try:
            state, detail = queue_quarantine(c, req, now)
        except OSError as e:
            return self._json(500, {"error": f"The request could not be queued: {e}"[:200]})
        sec.audit("link.quarantine", "queued", "link:" + rec["name"], self._ip(),
                  f"{op} {key}{' (' + ', '.join(ips) + ')' if ips and ips != [key] else ''} by {who}" + (f", reason: {reason}" if reason else "")
                  + (f", ref {ref}" if ref else "") + (f", allow {', '.join(clean)}" if clean else ""), key)
        return self._json(202, {"ok": True, "state": state, "detail": detail})

    def _link_names_post(self, rec, q, body, now):
        try:
            devs = dpw_link.clean_names(body)
        except ValueError as e:
            return self._json(400, {"error": str(e)})
        changed = dpw_link.save_names(devs, rec["name"], now)
        merged = devices_merged()
        ips = {a for d in merged.values() for a in d.get("ips") or []}
        matched = sum(1 for d in devs if set(d["macs"]) & set(merged) or set(d["ips"]) & ips)
        if changed:
            sec.audit("link.names", "ok", "link:" + rec["name"], self._ip(), f"{len(devs)} names, {matched} of them devices this Pi knows")
        return self._json(200, {"ok": True, "matched": matched})

    def _link_evidence(self, rec, q, body, now):
        client = q.get("client", [""])[0].strip().lower()
        try:
            frm, to = int(q.get("from", [""])[0]), int(q.get("to", [""])[0])
        except ValueError:
            return self._json(400, {"error": "Give client, from and to"})
        if to <= frm or to - frm > 31 * 86400:
            return self._json(400, {"error": "The period must be at most 31 days"})
        if not (dpw_link.is_mac(client) or dpw_link.ip_or_none(client)):
            return self._json(400, {"error": "client must be a MAC address or an IP address"})
        key, mac, ips, _ = resolve_client(client)
        if not ips:
            return self._json(404, {"error": "This Pi knows no address for that device"})
        try:
            data, man = evidence(ips[0], frm, to, "link:" + rec["name"], self._ip(), more_ips=ips[1:], mac_hint=mac)
        except sqlite3.Error as e:
            return self._json(500, {"error": f"The query database cannot be read: {e}"[:200]})
        zsha = hashlib.sha256(data).hexdigest()
        sec.audit("link.evidence", "ok", "link:" + rec["name"], self._ip(), f"{key}, {man['rows']} queries, zip sha256 {zsha}, queries sha256 {man['sha256']}", key)
        self.send_response(200)
        self.send_header("Content-Type", "application/zip")
        self.send_header("Content-Disposition", f'attachment; filename="evidence-{key.replace(":", "-")}-{time.strftime("%Y%m%d", time.localtime(frm))}.zip"')
        self.send_header("X-Evidence-SHA256", zsha)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)
        return None

    def do_HEAD(self):
        if urllib.parse.urlparse(self.path).path.startswith("/api/link/"):
            return self._link("HEAD")
        return super().do_HEAD()

    def _other_method(self):
        if urllib.parse.urlparse(self.path).path.startswith("/api/link/"):
            return self._link(self.command)
        return self.send_error(501)

    do_PUT = do_DELETE = do_PATCH = _other_method

    def do_GET(self):
        u = urllib.parse.urlparse(self.path)
        if u.path.startswith("/api/link/") or u.path == "/api/link":
            return self._link("GET")
        if u.path == "/metrics":
            tok = sec.integrations().get("metrics_token", "")
            if load_config()["login_to_view"] or tok:
                given = self._token()
                ok = bool(tok) and hmac.compare_digest(hashlib.sha256(given.encode()).hexdigest(), tok) or sec.session(given)
                if not ok:
                    return self._json(401, {"error": "Send the metrics token as a Bearer token"})
            return self._send(metrics(), "text/plain; version=0.0.4")
        if u.path == "/api/pair/view":
            # for the other Pis of this installation, with the pair key set from the Security page
            if not dpw_secview.pair_ok(self._token()):
                return self._json(401, {"error": "Send the pair key as a Bearer token"})
            return self._json(200, dpw_secview.view())
        if u.path == "/api/summary":
            # for a central view elsewhere: its read only token, or any signed in user here
            tok = sec.integrations().get("fleet_token", "")
            given = self._token()
            ok = bool(tok) and hmac.compare_digest(hashlib.sha256(given.encode()).hexdigest(), tok) or sec.session(given)
            if not ok:
                return self._json(401, {"error": "Send the central view token as a Bearer token"})
            return self._json(200, cached(("summary",), 30, summary))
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
                return self._json(200, {"users": sec.list_users(), "locked": sec.lockouts(), "digest": sec.users_digest()})
            if u.path in ("/api/report", "/api/report.pdf"):
                s = self._auth("admin")
                if not s:
                    return
                month = q.get("month", [time.strftime("%Y-%m")])[0]
                if not re.fullmatch(r"20\d\d-(0[1-9]|1[0-2])", month):
                    return self._json(400, {"error": "Give the month as YYYY-MM"})
                rep = report(month, self._token(), self._peer_tokens(), s["user"])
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
                si = dpw_siem.settings(i)
                si["hec"] = dict(si["hec"], token="", token_set=bool(si["hec"].get("token")))
                rp = i.get("reputation") or {}
                return self._json(200, {"syslog": i.get("syslog", {}), "metrics_token_set": bool(i.get("metrics_token")),
                                        "mqtt": dpw_mqtt.masked(dpw_mqtt.settings()), "heartbeat": i.get("heartbeat") or {"on": False, "url": ""},
                                        "siem": si, "reputation": {"abusech": bool(rp.get("abusech")), "virustotal": bool(rp.get("virustotal"))},
                                        "errors": dict(OUTSIDE, hec=dpw_siem._hec_state["error"])})
            if u.path == "/api/security":
                s_ = self._auth("admin")
                if not s_:
                    return
                return self._json(200, security_view(q.get("now", [""])[0] == "1"))
            if u.path == "/api/scan":
                if not self._auth("admin"):
                    return
                return self._json(200, scan_view())
            if u.path == "/api/reputation":
                if not self._auth("operator"):
                    return
                name = q.get("name", [""])[0].strip().lower().rstrip(".")
                if not DOMAIN_RE.fullmatch(name) or "." not in name:
                    return self._json(400, {"error": "That is not a name like example.com"})
                return self._json(200, cached(("rep", name), 3600, lambda: reputation(name)))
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
            if u.path == "/api/fleet":
                s_ = self._auth("viewer")
                if not s_:
                    return
                return self._json(200, {"list": dpw_fleet.masked() if s_["role"] == "admin" else [],
                                        "items": dpw_fleet.poll(force=q.get("now", ["0"])[0] == "1")})
            if u.path == "/api/threats":
                ign = dpw_threat.load_ignore()
                r = cached(("threats", frm // 300, to // 300, len(ign)), 300, lambda: run_threats(frm, to, ign))
                return self._json(200, dict(r, ignore=ign, ressec=dpw_link.names_index()))
            if u.path == "/api/noisy":
                return self._json(200, cached(("noisy", frm // 300, to // 300), 120, lambda: watch.noisy(ftl_path(), frm, to)))
            if u.path == "/api/health":
                # for an uptime monitor such as Uptime Kuma: 200 while this Pi answers DNS, 503 when it does not
                rs = DATA.get()
                last = rs[-1] if rs else None
                age = int(time.time() - last[0]) if last else None
                good = bool(last and last[2] and age < 600)
                return self._json(200 if good else 503, {"ok": good, "dns": bool(last and last[2]), "reading_age_s": age})
            if u.path == "/api/lookup":
                name = q.get("name", [""])[0].strip().lower().rstrip(".")
                if not DOMAIN_RE.fullmatch(name):
                    return self._json(400, {"error": "That is not a name like example.com"})
                # a finished task (an allow or block among them) changes action.json, which starts a fresh answer
                try:
                    done = os.stat(os.path.join(WWW, "action.json")).st_mtime_ns
                except OSError:
                    done = 0
                return self._json(200, cached(("lookup", name, done), 10, lambda: lookup(name)))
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
        self.send_header("Access-Control-Allow-Headers", "Authorization, Content-Type, X-DPW-Peer, X-DPW-Peers")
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
        elif op == "export":
            # the full records, password hashes and two factor secrets included, for copying to another Pi
            sec.audit("users.export", "ok", s["user"], self._ip(), f"{len(sec.load_users())} users")
            return self._json(200, {"users": sec.export_users(), "digest": sec.users_digest()})
        elif op == "import":
            err = sec.import_users(body.get("users"), s["user"])
            sec.audit("users.import", "failed" if err else "ok", s["user"], self._ip(),
                      err or f"{len(body.get('users') or {})} users copied from {str(body.get('source', 'another Pi'))[:40]}")
            if not err:
                return self._json(200, {"users": sec.list_users(), "digest": sec.users_digest()})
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
        action = body.get("action")
        if action not in ACTIONS:
            return self._json(400, {"error": "Unknown action"})
        # the Pis that keep DNS going meanwhile are the other Pis of this site, taken from the settings,
        # so a page cannot point the safety check at an address of its own choosing
        c = load_config()
        me = whoami(c)
        peer = ",".join(c["pis"][j]["ip"] for j in cfgm.mates(c, me))
        if action not in NO_PEER and not peer:
            return self._json(400, {"error": "No other Pi at this site is set up to answer DNS meanwhile"})
        req = {"action": action, "peer": peer, "user": self._user, "shared_ip": cfgm.shared_of(c, me)}
        if action == "domain-rule":
            dom, op = str(body.get("domain", "")).strip().lower().rstrip("."), body.get("op")
            if not DOMAIN_RE.fullmatch(dom) or op not in ("allow", "deny", "allow-remove", "deny-remove"):
                return self._json(400, {"error": "That is not a name like example.com"})
            req["domain"], req["op"] = dom, op
        if action == "quarantine":
            op = body.get("op")
            target = str(body.get("ip", "")).strip().lower()
            if not (dpw_secview.MAC_RE.fullmatch(target) or dpw_link.ip_or_none(target)):
                return self._json(400, {"error": "That is not a device address"})
            st = dpw_secview.settings()
            if op == "add" and quarantine_refused(c, [target]):
                return self._json(400, {"error": "That is one of the Pis, the shared address or the router, which cannot be put in quarantine"})
            client, _mac, ips, name = resolve_client(target)
            label = f"{name} ({target})" if name else target
            if op == "add" and quarantine_refused(c, ips):
                return self._json(400, {"error": "That device also holds the address of one of the Pis, the shared address or the router"})
            if op == "remove":
                qd = load_quarantine()
                client = next((k for k in [client, target] + ips if k in qd), client)
            elif op != "add":
                return self._json(400, {"error": "Unknown request"})
            req.update(op="q-" + op, client=client, ips=ips, label=label, allow=st["quarantine_allow"])
        if action == "blocklists":
            if body.get("list") not in BLOCKLISTS or body.get("op") not in ("add", "remove"):
                return self._json(400, {"error": "Unknown list"})
            req.update(op="list-" + body["op"], list=body["list"])
        if action == "special-domains":
            if body.get("name") not in ("mozillaCanary", "iCloudPrivateRelay", "designatedResolver"):
                return self._json(400, {"error": "Unknown setting"})
            req.update(op="special", name=body["name"])
        if action == "lan-scan":
            try:
                if not json.load(open(SCAN_CONF)).get("consent"):
                    raise ValueError
            except (OSError, ValueError):
                return self._json(400, {"error": "Save the scan settings first, with the box that confirms you own these networks"})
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
        if path.startswith("/api/link/") or path == "/api/link":
            return self._link("POST")
        if path == "/api/refresh":
            # no PIN needed: it only takes a fresh reading, and is limited to once every 15 seconds
            if now - _last_refresh[0] < 15:
                return self._json(429, {"error": "Refreshed a moment ago"})
            _last_refresh[0] = now
            with open(os.path.join(SPOOLDIR, "refresh.request"), "w") as f:
                f.write(str(int(now)))
            return self._json(202, {"queued": int(now)})
        body = self._body(300000 if urllib.parse.urlparse(self.path).path == "/api/users" else 8000)
        if path == "/api/login":
            with LOGIN_LOCK:
                return self._login(body)
        if path == "/api/pin":
            return self._json(410, {"error": "The shared PIN was replaced by named users. Sign in with your user name, or admin and your old PIN."})
        need = {"/api/logout": "viewer", "/api/password": "viewer", "/api/mfa": "viewer", "/api/gravity": "operator", "/api/action": "operator",
                "/api/backup": "operator", "/api/config": "admin", "/api/cert": "admin", "/api/users": "admin",
                "/api/unlock": "admin", "/api/alerts": "admin", "/api/alerts/test": "admin", "/api/backup-targets": "admin", "/api/integrations": "admin", "/api/threats": "admin", "/api/fleet": "admin", "/api/acme": "admin",
                "/api/security": "admin", "/api/scan": "admin", "/api/evidence": "admin",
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
        if path == "/api/fleet":
            try:
                lst = dpw_fleet.clean(body.get("list"))
            except ValueError as e:
                return self._json(400, {"error": f"Not saved: {e}"})
            dpw_fleet.save(lst)
            snapshot(s["user"], "central view")
            sec.audit("fleet.save", "ok", s["user"], self._ip(), ", ".join(x["name"] for x in lst) or "none")
            return self._json(200, {"saved": True, "list": dpw_fleet.masked()})
        if path == "/api/threats":
            cur = dpw_threat.load_ignore()
            d = str(body.get("domain", "")).strip().lower().rstrip(".")
            if not re.fullmatch(r"[a-z0-9._-]{2,253}", d):
                return self._json(400, {"error": "That is not a domain name"})
            new = dpw_threat.save_ignore(cur + [d] if body.get("op") == "ignore" else [x for x in cur if x != d])
            sec.audit("threat.ignore", "ok", s["user"], self._ip(), ("ignore " if body.get("op") == "ignore" else "watch again ") + d)
            return self._json(200, {"ignore": new})
        if path == "/api/security":
            op = body.get("op")
            if op == "settings":
                try:
                    new = dpw_secview.clean_settings(body.get("settings") or {})
                except (ValueError, TypeError) as e:
                    return self._json(400, {"error": f"Not saved: {e}"})
                dpw_secview.save_settings(new)
                snapshot(s["user"], "security")
                sec.audit("security.save", "ok", s["user"], self._ip(), f"canary names {len(new['canaries'])}, trusted DNS {len(new['trusted_dns'])}, "
                          f"DHCP check {'on' if new['dhcp'] else 'off'}, presence sweep {'on' if new['sweep'] else 'off'}, NRD {new['nrd_days'] if new['nrd'] else 'off'}")
                return self._json(200, {"saved": True, "settings": new})
            if op == "pair-get":
                k = dpw_secview.pair_key(create=True)
                sec.audit("pair.key", "ok", s["user"], self._ip(), "pair key read to link the Pis")
                return self._json(200, {"key": k, "fp": dpw_secview.pair_fp()})
            if op == "pair-set":
                try:
                    dpw_secview.set_pair_key(str(body.get("key", "")))
                except ValueError as e:
                    return self._json(400, {"error": str(e)})
                PEER_VIEWS.clear()
                sec.audit("pair.key", "ok", s["user"], self._ip(), "pair key set, this Pi now compares devices with the others")
                return self._json(200, {"fp": dpw_secview.pair_fp()})
            if op == "link-create":
                exp = body.get("expires")
                try:
                    exp = None if exp in (None, "", 0) else int(exp)
                    token, tid, rec = dpw_link.create(body.get("name"), body.get("scopes"), exp, body.get("sources"), s["user"])
                except (ValueError, TypeError) as e:
                    return self._json(400, {"error": f"Not made: {e}"})
                sec.audit("link.token", "ok", s["user"], self._ip(), f"made, scopes {', '.join(rec['scopes'])}, "
                          + (f"from {', '.join(rec['sources'])}" if rec["sources"] else "from any address")
                          + (f", ends {time.strftime('%Y-%m-%d', time.localtime(rec['expires']))}" if rec["expires"] else ", no end date"), rec["name"])
                return self._json(200, {"token": token, "id": tid, "tokens": dpw_link.listing()})
            if op == "link-withdraw":
                rec = dpw_link.withdraw(str(body.get("id", "")))
                if not rec:
                    return self._json(404, {"error": "No such link token on this Pi"})
                sec.audit("link.token", "ok", s["user"], self._ip(), "withdrawn", rec["name"])
                return self._json(200, {"tokens": dpw_link.listing()})
            if op == "link-export":
                rec = dpw_link.export(str(body.get("id", "")))
                if not rec:
                    return self._json(404, {"error": "No such link token on this Pi"})
                sec.audit("link.token", "ok", s["user"], self._ip(), "read to copy it to another Pi", rec["name"])
                return self._json(200, {"token": rec})
            if op == "link-import":
                try:
                    tid, rec = dpw_link.import_token(body.get("token"))
                except (ValueError, TypeError) as e:
                    return self._json(400, {"error": f"Not copied: {e}"})
                sec.audit("link.token", "ok", s["user"], self._ip(), f"copied from {str(body.get('source', 'another Pi'))[:40]}", rec["name"])
                return self._json(200, {"tokens": dpw_link.listing()})
            if op in ("bypass-ignore", "bypass-watch"):
                mac = str(body.get("mac", "")).lower()
                if not dpw_secview.MAC_RE.fullmatch(mac):
                    return self._json(400, {"error": "That is not a MAC address"})
                cur = dpw_secview.settings()
                ign = set(cur["bypass_ignore"])
                ign = ign | {mac} if op == "bypass-ignore" else ign - {mac}
                cur["bypass_ignore"] = sorted(ign)
                dpw_secview.save_settings(dpw_secview.clean_settings(cur))
                sec.audit("security.bypass", "ok", s["user"], self._ip(), ("ignore " if op == "bypass-ignore" else "watch again ") + mac)
                return self._json(200, {"saved": True})
            return self._json(400, {"error": "Unknown request"})
        if path == "/api/scan":
            nets = body.get("targets") or []
            if not isinstance(nets, list) or len(nets) > 16:
                return self._json(400, {"error": "Not saved: give at most 16 networks"})
            if nets:
                sys.path.insert(0, LIB)
                import dpw_scan
                _, why = dpw_scan.check_targets(nets)
                if why:
                    return self._json(400, {"error": "Not saved: " + why})
            if not body.get("consent"):
                return self._json(400, {"error": "Not saved: tick the box that says you own these networks or have written permission to scan them"})
            c = load_config()
            conf = {"targets": [str(n).strip() for n in nets], "vulners": bool(body.get("vulners")),
                    "ports": 1000 if body.get("ports") == 1000 else 100 if body.get("ports") == 100 else 300,
                    "pis": [p["ip"] for p in c["pis"] if p["ip"]] + [x["shared_ip"] for x in c.get("sites", []) if x.get("shared_ip")],
                    "consent": {"user": s["user"], "ts": int(time.time()), "ip": self._ip(),
                                "text": "I own these networks and every device on them, or I have the owner's written permission to scan them."}}
            with open(SCAN_CONF + ".tmp", "w") as f:
                json.dump(conf, f)
            os.chmod(SCAN_CONF + ".tmp", 0o644)
            os.replace(SCAN_CONF + ".tmp", SCAN_CONF)
            sec.audit("scan.consent", "ok", s["user"], self._ip(), "networks " + (", ".join(conf["targets"]) or "this Pi's own")
                      + f", {conf['ports']} ports, CVE lookup {'on' if conf['vulners'] else 'off'}, ownership confirmed")
            return self._json(200, {"saved": True})
        if path == "/api/evidence":
            ip = str(body.get("ip", "")).strip()
            try:
                ipaddress.ip_address(ip)
                frm, to = int(body.get("from")), int(body.get("to"))
            except (ValueError, TypeError):
                return self._json(400, {"error": "Give a device address and a period"})
            if to <= frm or to - frm > 31 * 86400:
                return self._json(400, {"error": "The period must be at most 31 days"})
            try:
                data, man = evidence(ip, frm, to, s["user"], self._ip())
            except sqlite3.Error as e:
                return self._json(500, {"error": f"The query database cannot be read: {e}"[:200]})
            self.send_response(200)
            self.send_header("Content-Type", "application/zip")
            self.send_header("Content-Disposition", f'attachment; filename="evidence-{ip.replace(":", "-")}-{time.strftime("%Y%m%d", time.localtime(frm))}.zip"')
            self.send_header("X-Evidence-SHA256", man["sha256"])
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return None
        if path == "/api/integrations":
            i = sec.integrations()
            if body.get("op") == "mqtt-test":
                try:
                    m = dpw_mqtt.clean(body.get("mqtt") or {}, dpw_mqtt.settings())
                    m["on"] = True
                    dpw_mqtt.Client(m, "dpw-test-" + os.urandom(3).hex()).close()
                    return self._json(200, {"ok": True})
                except (OSError, ValueError) as e:
                    return self._json(200, {"ok": False, "error": str(e)[:200]})
            if body.get("op") == "fleet-token":
                tok = os.urandom(24).hex()
                i["fleet_token"] = hashlib.sha256(tok.encode()).hexdigest()
                sec._save(sec.INTEGRATIONS, i)
                sec.audit("fleet.token", "ok", s["user"], self._ip(), "new token for a central view")
                return self._json(200, {"token": tok})
            if body.get("op") == "hec-test":
                h = dict(dpw_siem.settings(i)["hec"], **{k: v for k, v in (body.get("hec") or {}).items() if k in ("url", "verify")})
                tok = (body.get("hec") or {}).get("token") or h.get("token")
                err = dpw_siem.hec_test(dict(h, token=tok), socket.gethostname()) if h.get("url") and tok else "give the address and the token"
                return self._json(200, {"ok": not err, "error": err})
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
            try:
                if "mqtt" in body:
                    i["mqtt"] = dpw_mqtt.clean(body["mqtt"], dpw_mqtt.settings())
                if "heartbeat" in body:
                    hb = body["heartbeat"] or {}
                    url = str(hb.get("url", "")).strip()
                    if url and not re.fullmatch(r"https?://[^\s]{4,300}", url):
                        raise ValueError("the heartbeat address must start with http:// or https://")
                    i["heartbeat"] = {"on": bool(hb.get("on")) and bool(url), "url": url}
                if "siem" in body:
                    i["siem"] = clean_siem(body["siem"] or {}, dpw_siem.settings(i))
                if "reputation" in body:
                    rp = dict(i.get("reputation") or {})
                    for k in ("abusech", "virustotal"):
                        v = str((body["reputation"] or {}).get(k, "") or "").strip()
                        if v == "-":
                            rp.pop(k, None)
                        elif v:
                            if not re.fullmatch(r"[A-Za-z0-9_.-]{16,128}", v):
                                raise ValueError(f"the {'abuse.ch Auth-Key' if k == 'abusech' else 'VirusTotal API key'} does not look right")
                            rp[k] = v
                    i["reputation"] = rp
            except ValueError as e:
                return self._json(400, {"error": f"Not saved: {e}"})
            sec._save(sec.INTEGRATIONS, i)
            snapshot(s["user"], "integrations")
            m = i.get("mqtt") or {}
            sec.audit("integrations.save", "ok", s["user"], self._ip(), f"syslog {'on to ' + host + ':' + str(port) + ' ' + i['syslog']['proto'] if i['syslog']['on'] else 'off'}, "
                      f"MQTT {'on to ' + m.get('host', '') if m.get('on') else 'off'}, heartbeat {'on' if (i.get('heartbeat') or {}).get('on') else 'off'}")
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
        if path == "/api/acme":
            # Let's Encrypt for this Pi's DNS name, through Cloudflare's DNS. The token stays on the Pi.
            c = load_config()
            me = whoami(c)
            dn = c["pis"][me].get("dns_name", "")
            try:
                old = json.load(open(ACME))
            except (OSError, ValueError):
                old = {}
            if body.get("op") == "off":
                try:
                    os.remove(ACME)
                except OSError:
                    pass
                sec.audit("acme.off", "ok", s["user"], self._ip(), "")
                return self._json(200, {"off": True})
            email = str(body.get("email", "")).strip()
            tok = body.get("token", "")
            if tok == "********":
                tok = old.get("token", "")
            if not dn:
                return self._json(400, {"error": f"{c['pis'][me]['name']} has no DNS name yet. Give it one under Settings and save first."})
            if not c["https"]:
                return self._json(400, {"error": "Switch on HTTPS in Settings first."})
            if email and not re.fullmatch(r"[^@\s]{1,64}@[^@\s]{1,190}", email):
                return self._json(400, {"error": "The email address does not look right"})
            if not isinstance(tok, str) or not re.fullmatch(r"[A-Za-z0-9_-]{30,80}", tok):
                return self._json(400, {"error": "Paste a Cloudflare API token that may edit DNS of that zone"})
            if not body.get("agree"):
                return self._json(400, {"error": "Let's Encrypt only issues certificates to those who accept its Subscriber Agreement"})
            fd = os.open(ACME + ".tmp", os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
            with os.fdopen(fd, "w") as f:
                json.dump({"email": email, "token": tok, "staging": bool(body.get("staging")), "agreed": int(time.time()), "by": s["user"]}, f)
            os.replace(ACME + ".tmp", ACME)
            sec.audit("acme.save", "ok", s["user"], self._ip(), f"{dn}, Subscriber Agreement accepted" + (", test service" if body.get("staging") else ""))
            return self._action({"action": "acme-issue"}, now)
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
LINK_LIMIT = dpw_link.Limiter()                  # 60 requests a minute per link token
LINK_FAILS = dpw_link.Limiter(per=20)            # refused link requests per source address, then 429 for a minute
LINK_AUDIT = dpw_link.Limiter(per=10)            # audit entries for refused link requests per source address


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


class Server6(Server):
    """Listens on IPv6 and IPv4 at once, so a Pi is reachable on either kind of address."""
    address_family = socket.AF_INET6

    def server_bind(self):
        self.socket.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 0)
        super().server_bind()


def main():
    global SERVING_HTTPS
    c = load_config()
    port = int(os.environ.get("DPW_PORT") or os.environ.get("PIWATCH_PORT") or c["port"])
    handler = functools.partial(Handler, directory=WWW)
    try:
        srv = Server6(("::", port), handler)
    except OSError:
        srv = Server(("0.0.0.0", port), handler)          # IPv6 switched off on this machine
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
