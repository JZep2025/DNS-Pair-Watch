#!/usr/bin/env python3
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
"""The link to other systems, such as ResSec Control: link tokens, the names they send, and the findings they read.

* Link tokens are made on the Security page. A token is dpwl_ and 40 random URL safe characters. It is shown once and
  kept only as its SHA-256, with a name, its scopes (read, names, evidence, quarantine), an optional expiry and an
  optional list of source addresses or networks allowed to use it. It opens /api/link/v1 and nothing else.
* Names: the last set a linked system sent, shown next to the address in the device lists. Never used to change Pi-hole.
* Findings: every alert and finding this Pi raised, with the same key its syslog JSON carries, kept at least 30 days,
  so a linked system can read them with a cursor and store each once."""
import hashlib
import hmac
import ipaddress
import json
import os
import re
import secrets
import threading
import time

BASE = os.environ.get("DPW_BASE") or "/var/lib/dnspairwatch"
TOKENS = os.path.join(BASE, "auth", "link_tokens.json")
NAMES = os.path.join(BASE, "conf", "ressec_names.json")
FINDINGS_DIR = os.path.join(BASE, "findings")
FINDINGS = os.path.join(FINDINGS_DIR, "findings.jsonl")

SCOPES = ("read", "names", "evidence", "quarantine")
TOKEN_RE = re.compile(r"dpwl_[A-Za-z0-9_-]{40}")
MAC_RE = re.compile(r"([0-9a-f]{2}:){5}[0-9a-f]{2}")
NAME_RE = re.compile(r"(?=.{1,253}$)([a-z0-9_]([a-z0-9_-]{0,61}[a-z0-9_])?\.)*[a-z0-9_]([a-z0-9_-]{0,61}[a-z0-9_])?")
TEXT_RE = re.compile(r"[^\x00-\x1f\x7f]*")
PER_MINUTE = 60
MAX_BODY = 1024 * 1024
KEEP_DAYS = 35            # findings kept for the cursor, a little more than the 30 days promised
MAX_TOKENS = 20
MAX_NAMED = 2000

_lock = threading.Lock()


def _load(path, default):
    try:
        with open(path) as f:
            v = json.load(f)
        return v if isinstance(v, type(default)) else default
    except (OSError, ValueError):
        return default


def _save(path, obj, mode=0o600):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = path + ".tmp"
    with open(tmp, "w") as f:
        json.dump(obj, f)
    os.chmod(tmp, mode)
    os.replace(tmp, path)


def text(v, most, what):
    """A short line of text from a request: no control characters, at most `most` characters."""
    if v is None:
        return ""
    if not isinstance(v, str) or len(v) > most or not TEXT_RE.fullmatch(v):
        raise ValueError(f"{what} must be text of at most {most} characters")
    return v.strip()


def is_mac(v):
    return isinstance(v, str) and bool(MAC_RE.fullmatch(v))


def ip_or_none(v):
    try:
        return str(ipaddress.ip_address(str(v).strip()))
    except ValueError:
        return None


def allow_entry(v):
    """An allow list entry: a name, or *. and a name for the name and every name below it."""
    if not isinstance(v, str):
        return None
    v = v.strip().lower().rstrip(".")
    wild = v.startswith("*.")
    name = v[2:] if wild else v
    if not NAME_RE.fullmatch(name) or "." not in name and wild:
        return None
    return ("*." if wild else "") + name


# ---- link tokens

def _hash(token):
    return hashlib.sha256(token.encode()).hexdigest()


def load_tokens():
    return {k: v for k, v in _load(TOKENS, {}).items() if isinstance(v, dict) and re.fullmatch(r"[0-9a-f]{8}", k)}


def save_tokens(t):
    _save(TOKENS, t, 0o600)


def clean_sources(items):
    out = []
    for a in items or []:
        a = str(a).strip()
        if not a:
            continue
        try:
            out.append(str(ipaddress.ip_network(a, strict=False)))
        except ValueError:
            raise ValueError(f"{a[:45]} is not an address or a network such as 192.168.2.10 or 192.168.2.0/24")
    if len(out) > 16:
        raise ValueError("give at most 16 source addresses or networks")
    return sorted(set(out))


def clean_record(r):
    """A token record as it is kept, checked field by field. Used for new tokens and for tokens copied from another Pi."""
    if not isinstance(r, dict):
        raise ValueError("not a token")
    name = text(r.get("name"), 40, "The name")
    if not name:
        raise ValueError("give the token a name, such as ResSec on NAS")
    scopes = r.get("scopes")
    if not isinstance(scopes, list) or not scopes or any(s not in SCOPES for s in scopes):
        raise ValueError("pick at least one of the scopes read, names, evidence and quarantine")
    exp = r.get("expires")
    if exp in ("", None, 0):
        exp = None
    elif isinstance(exp, bool) or not isinstance(exp, int):
        raise ValueError("the expiry must be a date")
    h = r.get("hash", "")
    if not re.fullmatch(r"[0-9a-f]{64}", h or ""):
        raise ValueError("the token's fingerprint is not valid")
    return {"name": name, "scopes": [s for s in SCOPES if s in scopes], "expires": exp, "sources": clean_sources(r.get("sources")),
            "hash": h, "created": int(r.get("created") or time.time()), "by": text(str(r.get("by") or ""), 40, "by"),
            "last_used": None, "last_ip": None}


def create(name, scopes, expires, sources, by, now=None):
    """Makes a token. Returns (the token, which is never kept, its id and its record)."""
    now = int(now or time.time())
    if expires is not None and expires <= now:
        raise ValueError("the expiry date has already passed")
    token = "dpwl_" + secrets.token_urlsafe(30)
    rec = clean_record({"name": name, "scopes": scopes, "expires": expires, "sources": sources, "hash": _hash(token),
                        "created": now, "by": by})
    with _lock:
        t = load_tokens()
        if len(t) >= MAX_TOKENS:
            raise ValueError(f"at most {MAX_TOKENS} link tokens, withdraw one first")
        if any(x["name"].lower() == rec["name"].lower() for x in t.values()):
            raise ValueError(f"a token called {rec['name']} exists already")
        tid = secrets.token_hex(4)
        while tid in t:
            tid = secrets.token_hex(4)
        t[tid] = rec
        save_tokens(t)
    return token, tid, rec


def withdraw(tid):
    with _lock:
        t = load_tokens()
        rec = t.pop(tid, None)
        if rec:
            save_tokens(t)
    return rec


def export(tid):
    rec = load_tokens().get(tid)
    return dict(rec, id=tid) if rec else None


def import_token(r):
    """Copies a token from another Pi: the same id, name, scopes, expiry, sources and fingerprint, so one token works on both."""
    tid = str((r or {}).get("id", ""))
    if not re.fullmatch(r"[0-9a-f]{8}", tid):
        raise ValueError("not a token")
    rec = clean_record(r)
    with _lock:
        t = load_tokens()
        clash = [k for k, x in t.items() if x["name"].lower() == rec["name"].lower() and k != tid]
        if clash:
            raise ValueError(f"this Pi has another token called {rec['name']}, withdraw it first")
        if tid not in t and len(t) >= MAX_TOKENS:
            raise ValueError(f"at most {MAX_TOKENS} link tokens, withdraw one first")
        t[tid] = rec
        save_tokens(t)
    return tid, rec


def public(tid, rec, now=None):
    now = now or time.time()
    return {"id": tid, "name": rec["name"], "scopes": rec["scopes"], "expires": rec["expires"], "sources": rec["sources"],
            "created": rec["created"], "by": rec.get("by", ""), "last_used": rec.get("last_used"), "last_ip": rec.get("last_ip"),
            "expired": bool(rec["expires"] and rec["expires"] <= now), "fp": rec["hash"][:8]}


def listing(now=None):
    return sorted((public(k, v, now) for k, v in load_tokens().items()), key=lambda x: x["created"])


def source_ok(rec, ip):
    if not rec.get("sources"):
        return True
    a = ip_or_none(ip)
    if not a:
        return False
    addr = ipaddress.ip_address(a)
    return any(addr in ipaddress.ip_network(n) for n in rec["sources"])


def find(token):
    """The id and record a token belongs to, or (None, None). Every kept fingerprint is compared, in constant time."""
    if not isinstance(token, str) or not TOKEN_RE.fullmatch(token):
        return None, None
    given = _hash(token)
    hit = (None, None)
    for tid, rec in load_tokens().items():
        if hmac.compare_digest(given, rec.get("hash", "")):
            hit = (tid, rec)
    return hit


_last_touch = {}


def touch(tid, ip, now=None):
    """Notes when and from where a token was last used, at most once a minute per token, so a busy caller does not
    rewrite the file on every request."""
    now = int(now or time.time())
    if now - _last_touch.get(tid, 0) < 60:
        return
    _last_touch[tid] = now
    with _lock:
        t = load_tokens()
        if tid in t:
            t[tid]["last_used"], t[tid]["last_ip"] = now, ip
            save_tokens(t)


class Limiter:
    """At most `per` hits a minute for one key, over a sliding minute."""

    def __init__(self, per=PER_MINUTE, window=60):
        self.per, self.window, self.hits, self.lock = per, window, {}, threading.Lock()

    def blocked(self, key, now=None):
        """True when the key used up its minute already, without counting this look."""
        now = now or time.time()
        with self.lock:
            return len([t for t in self.hits.get(key, []) if now - t < self.window]) >= self.per

    def hit(self, key, now=None):
        now = now or time.time()
        with self.lock:
            h = [t for t in self.hits.get(key, []) if now - t < self.window]
            ok = len(h) < self.per
            if ok:
                h.append(now)
            self.hits[key] = h
            if len(self.hits) > 5000:
                self.hits = {k: v for k, v in self.hits.items() if v and now - v[-1] < self.window}
            return ok


# ---- names sent by a linked system

def clean_names(body):
    devs = (body or {}).get("devices")
    if not isinstance(devs, list) or len(devs) > MAX_NAMED:
        raise ValueError(f"devices must be a list of at most {MAX_NAMED} devices")
    out = []
    for n, d in enumerate(devs):
        if not isinstance(d, dict):
            raise ValueError(f"device {n} is not an object")
        macs, ips = d.get("macs") or [], d.get("ips") or []
        if not isinstance(macs, list) or not isinstance(ips, list) or len(macs) > 16 or len(ips) > 16:
            raise ValueError(f"device {n}: macs and ips must be lists of at most 16")
        m2 = []
        for m in macs:
            m = str(m).strip().lower()
            if not is_mac(m):
                raise ValueError(f"device {n}: {m[:20]} is not a MAC address like 3a:1f:00:12:ab:cd")
            m2.append(m)
        i2 = []
        for a in ips:
            a2 = ip_or_none(a)
            if not a2:
                raise ValueError(f"device {n}: {str(a)[:45]} is not an IP address")
            i2.append(a2)
        if not m2 and not i2:
            raise ValueError(f"device {n} has no MAC and no IP address")
        e = {"macs": sorted(set(m2)), "ips": sorted(set(i2)), "name": text(d.get("name"), 64, f"device {n}: the name"),
             "owner": text(d.get("owner"), 64, f"device {n}: the owner"), "platform": text(d.get("platform"), 32, f"device {n}: the platform"),
             "level": text(d.get("level"), 32, f"device {n}: the level")}
        for k in ("managed", "target_met"):
            if d.get(k) is not None and not isinstance(d.get(k), bool):
                raise ValueError(f"device {n}: {k} must be true or false")
            e[k] = bool(d.get(k))
        out.append(e)
    return out


def save_names(devices, by, now=None):
    """Replaces the whole set. Returns True when it differs from the set kept before."""
    old = _load(NAMES, {}).get("devices")
    _save(NAMES, {"ts": int(now or time.time()), "by": by, "devices": devices}, 0o600)
    return old != devices


def load_names():
    return _load(NAMES, {}).get("devices") or []


def names_index():
    """{"macs": {mac: entry}, "ips": {ip: entry}} with what the page shows: the name, the level and whether it is managed."""
    macs, ips = {}, {}
    for d in load_names():
        e = {"name": d.get("name", ""), "level": d.get("level", ""), "managed": bool(d.get("managed")), "target_met": bool(d.get("target_met"))}
        for m in d.get("macs", []):
            macs[m] = e
        for a in d.get("ips", []):
            ips[a] = e
    return {"macs": macs, "ips": ips}


def label_for(idx, mac, ips):
    e = (idx["macs"].get(mac) if mac else None) or next((idx["ips"][a] for a in ips or [] if a in idx["ips"]), None)
    return e["name"] if e else ""


# ---- findings, kept for the cursor

_seq = {"ts": 0, "n": 0, "pruned": 0}


def _tail_seq():
    try:
        with open(FINDINGS, "rb") as f:
            f.seek(0, 2)
            f.seek(max(0, f.tell() - 4096))
            last = f.read().splitlines()[-1]
        m = re.fullmatch(r"f-(\d+)-(\d+)", json.loads(last).get("id", ""))
        if m:
            _seq["ts"], _seq["n"] = int(m.group(1)), int(m.group(2))
    except (OSError, ValueError, IndexError, AttributeError):
        pass


def record(events, pi, now=None):
    """Keeps alerts and findings (the SIEM events the alert engine produced) for the cursor. Returns what was kept."""
    if not events:
        return []
    now = now or time.time()
    kept = []
    with _lock:
        if not _seq["ts"]:
            _tail_seq()
        os.makedirs(FINDINGS_DIR, mode=0o750, exist_ok=True)
        with open(FINDINGS, "a") as f:
            for e in events:
                if e.get("type") == "audit":
                    continue
                ts = int(e.get("ts") or now)
                if ts < _seq["ts"]:
                    ts = _seq["ts"]           # the cursor only moves forwards
                _seq["n"] = _seq["n"] + 1 if ts == _seq["ts"] else 1
                _seq["ts"] = ts
                x = {"id": f"f-{ts}-{_seq['n']}", "ts": ts, "type": e.get("type", "alert"), "kind": e.get("kind", ""),
                     "severity": int(e.get("severity") or 0), "key": e.get("key") or e.get("kind", ""), "text": e.get("text", ""),
                     "mitre": e.get("mitre") or [], "pi": pi}
                for src, dst in (("ip", "client_ip"), ("mac", "client_mac"), ("domain", "domain")):
                    if e.get(src):
                        x[dst] = e[src]
                f.write(json.dumps(x, ensure_ascii=False, sort_keys=True) + "\n")
                kept.append(x)
        os.chmod(FINDINGS, 0o640)
        if now - _seq["pruned"] > 86400:
            _seq["pruned"] = now
            _prune(now)
    return kept


def _prune(now):
    cut = now - KEEP_DAYS * 86400
    try:
        with open(FINDINGS) as f:
            lines = f.readlines()
    except OSError:
        return
    keep = []
    for ln in lines:
        try:
            if json.loads(ln).get("ts", 0) >= cut:
                keep.append(ln)
        except ValueError:
            continue
    if len(keep) != len(lines):
        tmp = FINDINGS + ".tmp"
        with open(tmp, "w") as f:
            f.writelines(keep)
        os.chmod(tmp, 0o640)
        os.replace(tmp, FINDINGS)


def read(since, limit, mac_of=None):
    """Findings at or after `since`, oldest first, at most `limit`, and the cursor for the next call. When the limit cuts
    through one second, the next cursor stays on that second, so nothing is skipped and the caller drops what it has by id."""
    out, more = [], False
    try:
        with open(FINDINGS) as f:
            for ln in f:
                try:
                    x = json.loads(ln)
                except ValueError:
                    continue
                if x.get("ts", 0) < since:
                    continue
                if len(out) >= limit:
                    more = x["ts"] == out[-1]["ts"]
                    break
                out.append(x)
    except OSError:
        pass
    if mac_of:
        for x in out:
            if x.get("client_ip") and not x.get("client_mac"):
                m = mac_of(x["client_ip"])
                if m:
                    x["client_mac"] = m
    if not out:
        nxt = since
    elif more and out[-1]["ts"] > since:
        nxt = out[-1]["ts"]
    else:
        nxt = out[-1]["ts"] + 1       # a full page inside the very second asked for moves on, or the caller would loop
    return out, nxt
