#!/usr/bin/env python3
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
# Security for the dashboard: named users with roles, lockout after failed sign ins, sessions,
# a hash chained audit trail and a private certificate authority for HTTPS.
# The web service imports it, and the root scripts call it from the command line to add audit entries.
import base64
import datetime
import fcntl
import gzip
import hashlib
import hmac
import ipaddress
import json
import os
import re
import secrets
import socket
import struct
import subprocess
import sys
import time
import urllib.parse

BASE = os.environ.get("DPW_BASE") or "/var/lib/dnspairwatch"
AUTH = os.path.join(BASE, "auth")
USERS = os.path.join(AUTH, "users.json")
SESSIONS = os.path.join(AUTH, "sessions.json")
LOCKS = os.path.join(AUTH, "lockout.json")
LEGACY_TOKEN = os.path.join(AUTH, "token")
AUDIT_DIR = os.path.join(BASE, "audit")
AUDIT = os.path.join(AUDIT_DIR, "audit.jsonl")
# when the live file passes this size it is sealed into a compressed archive and the chain carries on in an empty file
AUDIT_ROTATE = int(os.environ.get("DPW_AUDIT_ROTATE", 10 * 1024 * 1024))
ANCHOR = os.path.join(AUDIT_DIR, "anchor.json")
TLS = os.path.join(BASE, "tls")
INTEGRATIONS = os.path.join(BASE, "conf", "integrations.json")

ROLES = {"viewer": 1, "operator": 2, "admin": 3}
ITER = 150_000
SESSION_HOURS = 12
MAX_FAILS_USER, MAX_FAILS_IP, LOCK_MIN = 5, 10, 15
NAME_RE = r"[a-z][a-z0-9._-]{1,31}"


# ---- small file helpers: every file is written whole and replaced at once

def _load(path, default):
    try:
        with open(path) as f:
            return json.load(f)
    except (OSError, ValueError):
        return default


def _save(path, obj, mode=0o600):
    tmp = path + ".tmp"
    with open(tmp, "w") as f:
        json.dump(obj, f, indent=1)
    os.chmod(tmp, mode)
    os.replace(tmp, path)


# ---- users

def _hash(password, salt, it=ITER):
    return hashlib.pbkdf2_hmac("sha256", password.encode(), bytes.fromhex(salt), it).hex()


def load_users():
    u = _load(USERS, None)
    if u is None:
        # the first run after the update: the old shared PIN becomes the password of a user called admin
        try:
            salt, digest = open(LEGACY_TOKEN).read().strip().split(":", 1)
            u = {"admin": {"role": "admin", "algo": "sha256", "salt": salt, "hash": digest,
                           "created": int(time.time()), "changed": int(time.time()), "from_pin": True}}
            _save(USERS, u)
        except (OSError, ValueError):
            u = {}
    return u


def check_password(password):
    if not isinstance(password, str) or not 8 <= len(password) <= 128:
        return "the password needs 8 to 128 characters"
    if len(set(password)) < 4:
        return "the password is too simple"
    return None


def set_user(name, role=None, password=None, by="installer"):
    """Adds a user or changes a role or password. Returns an error text or None."""
    if not isinstance(name, str) or not re.fullmatch(NAME_RE, name):
        return "a user name is 2 to 32 small letters, digits, dot, dash or underscore, starting with a letter"
    users = load_users()
    if name not in users and (role is None or password is None):
        return "a new user needs a role and a password"
    if role is not None and role not in ROLES:
        return "the role must be viewer, operator or admin"
    if role is not None and role != "admin" and users.get(name, {}).get("role") == "admin" and _admins(users) == 1:
        return "this is the only admin, make someone else admin first"
    u = users.get(name, {"created": int(time.time())})
    if role is not None:
        u["role"] = role
    if password is not None:
        err = check_password(password)
        if err:
            return err
        salt = secrets.token_hex(16)
        u.update({"algo": "pbkdf2", "iter": ITER, "salt": salt, "hash": _hash(password, salt)})
        u.pop("from_pin", None)
        drop_sessions(name)
    u["changed"] = int(time.time())
    users[name] = u
    _save(USERS, users)
    return None


def _admins(users):
    return sum(1 for x in users.values() if x.get("role") == "admin")


def delete_user(name):
    users = load_users()
    if name not in users:
        return "no such user"
    if users[name].get("role") == "admin" and _admins(users) == 1:
        return "this is the only admin and cannot be removed"
    del users[name]
    _save(USERS, users)
    drop_sessions(name)
    return None


USER_KEYS = {"role", "algo", "iter", "salt", "hash", "created", "changed", "from_pin", "totp", "recovery"}


def users_digest():
    """A fingerprint of the users, roles, passwords and two factor secrets, so Pis can tell whether they hold the same list."""
    return hashlib.sha256(_canon(load_users()).encode()).hexdigest()[:16]


def export_users():
    return {n: {k: v for k, v in u.items() if k in USER_KEYS} for n, u in load_users().items()}


def import_users(users, keep):
    """Replaces the users of this Pi with those of another Pi. Refused unless the list is well formed,
    has an admin, and still holds `keep`, the admin doing it, as an admin."""
    if not isinstance(users, dict) or not 1 <= len(users) <= 200:
        return "the list of users is empty or too long"
    clean = {}
    for n, u in users.items():
        if not isinstance(n, str) or not re.fullmatch(NAME_RE, n) or not isinstance(u, dict):
            return f"the user {str(n)[:32]!r} is not valid"
        u = {k: v for k, v in u.items() if k in USER_KEYS}
        if u.get("role") not in ROLES or not isinstance(u.get("salt"), str) or not isinstance(u.get("hash"), str):
            return f"the user {n} has no valid role or password"
        if not re.fullmatch(r"[0-9a-f]{8,128}", u["salt"]) or not re.fullmatch(r"[0-9a-f]{32,256}", u["hash"]):
            return f"the password of {n} is not stored in a known form"
        if u.get("algo") not in ("pbkdf2", "sha256") or not isinstance(u.get("iter", ITER), int):
            return f"the password of {n} is not stored in a known form"
        if "totp" in u and not (isinstance(u["totp"], str) and valid_secret(u["totp"])):
            return f"the two factor secret of {n} is not valid"
        if not isinstance(u.get("recovery", []), list):
            return f"the recovery codes of {n} are not valid"
        clean[n] = u
    if not _admins(clean):
        return "the list has no admin"
    if clean.get(keep, {}).get("role") != "admin":
        return "you would lose your own admin access on this Pi"
    old = load_users()
    _save(USERS, clean)
    for n in old:
        if n not in clean or old[n].get("hash") != clean[n].get("hash") or old[n].get("role") != clean[n].get("role"):
            drop_sessions(n)
    return None


def list_users():
    return [{"name": n, "role": u.get("role"), "created": u.get("created"), "changed": u.get("changed"),
             "from_pin": bool(u.get("from_pin")), "mfa": bool(u.get("totp")), "recovery_left": len(u.get("recovery", []))}
            for n, u in sorted(load_users().items())]


def _verify(u, password):
    if u.get("algo") == "pbkdf2":
        return hmac.compare_digest(_hash(password, u["salt"], u.get("iter", ITER)), u["hash"])
    if u.get("algo") == "sha256":
        return hmac.compare_digest(hashlib.sha256((u["salt"] + password).encode()).hexdigest(), u["hash"])
    return False


# ---- two factor sign in: time based codes (RFC 6238) as Microsoft Authenticator, Google Authenticator
# and most password managers make them, with one time recovery codes for a lost phone

def _b32(secret):
    return base64.b32decode(secret.upper() + "=" * (-len(secret) % 8))


def totp(secret, counter):
    h = hmac.new(_b32(secret), struct.pack(">Q", counter), hashlib.sha1).digest()
    o = h[-1] & 15
    return "%06d" % ((struct.unpack(">I", h[o:o + 4])[0] & 0x7FFFFFFF) % 1000000)


def valid_secret(secret):
    return isinstance(secret, str) and re.fullmatch(r"[A-Z2-7]{32}", secret or "") is not None


def _code_ok(u, code, now):
    """A code from the app, accepted 30 seconds either side and never twice, or a recovery code used once."""
    code = re.sub(r"\s", "", str(code or ""))
    if re.fullmatch(r"\d{6}", code):
        now_c = int(now // 30)
        for c in (now_c - 1, now_c, now_c + 1):
            if c > u.get("totp_last", -1) and hmac.compare_digest(totp(u["totp"], c), code):
                u["totp_last"] = c
                return True
        return False
    h = hashlib.sha256(code.lower().encode()).hexdigest()
    if h in u.get("recovery", []):
        u["recovery"].remove(h)
        return True
    return False


def set_mfa(name, secret, code, recovery):
    users = load_users()
    u = users.get(name)
    if not u:
        return "no such user"
    if not valid_secret(secret):
        return "the secret is not valid"
    if not isinstance(recovery, list) or len(recovery) != 8 or not all(isinstance(r, str) and re.fullmatch(r"[0-9a-f]{4}-[0-9a-f]{4}", r) for r in recovery):
        return "eight recovery codes are needed"
    trial = {"totp": secret}
    if not _code_ok(trial, code, time.time()):
        return "the code does not match, check the time on your phone and try the next code"
    u.update(totp=secret, totp_last=trial["totp_last"], recovery=[hashlib.sha256(r.encode()).hexdigest() for r in recovery])
    users[name] = u
    _save(USERS, users)
    return None


def mfa_off(name):
    users = load_users()
    if name not in users:
        return "no such user"
    for k in ("totp", "totp_last", "recovery"):
        users[name].pop(k, None)
    _save(USERS, users)
    return None


def otpauth(name, secret):
    q = urllib.parse.quote
    return f"otpauth://totp/{q('DNS Pair Watch')}:{q(name)}?secret={secret}&issuer={q('DNS Pair Watch')}&algorithm=SHA1&digits=6&period=30"


# ---- lockout: five wrong passwords lock the user, ten lock the address, each for fifteen minutes

def _locked(locks, key, now):
    e = locks.get(key)
    return bool(e and e.get("until", 0) > now)


def login(name, password, ip, code=None, mfa=True):
    """Returns (token, role, None) or (None, None, reason): 'locked', 'wrong', 'mfa' when the user has two factor
    sign in and gave no code yet, or 'mfa_wrong'. With mfa=False only the password is checked, to confirm a change."""
    now = time.time()
    locks = _load(LOCKS, {})
    ku, ki = "user:" + str(name)[:40], "ip:" + ip
    if _locked(locks, ku, now) or _locked(locks, ki, now):
        return None, None, "locked"
    users = load_users()
    u = users.get(name) if isinstance(name, str) else None
    ok = bool(u) and isinstance(password, str) and _verify(u, password)
    if ok and mfa and u.get("totp") and not code:
        return None, None, "mfa"
    if ok and mfa and u.get("totp"):
        ok = _code_ok(u, code, now)
        if ok:
            users[name] = u
            _save(USERS, users)
        else:
            u = None
    if not ok:
        for k, most in ((ku, MAX_FAILS_USER), (ki, MAX_FAILS_IP)):
            e = locks.get(k, {"n": 0})
            e["n"] = e.get("n", 0) + 1
            if e["n"] >= most:
                e["until"], e["n"] = now + LOCK_MIN * 60, 0
            locks[k] = e
        _save(LOCKS, locks)
        time.sleep(1)
        return None, None, "locked" if _locked(locks, ku, now) or _locked(locks, ki, now) else ("mfa_wrong" if code and bool(users.get(name, {}).get("totp")) else "wrong")
    locks.pop(ku, None)
    locks.pop(ki, None)
    _save(LOCKS, locks)
    if u.get("algo") != "pbkdf2":
        # the old PIN hash is replaced by a proper password hash at the first sign in
        salt = secrets.token_hex(16)
        u.update({"algo": "pbkdf2", "iter": ITER, "salt": salt, "hash": _hash(password, salt)})
        users[name] = u
        _save(USERS, users)
    token = secrets.token_urlsafe(32)
    s = _sessions(now)
    s[hashlib.sha256(token.encode()).hexdigest()] = {"user": name, "role": u["role"], "ip": ip,
                                                     "created": int(now), "expires": int(now + SESSION_HOURS * 3600)}
    _save(SESSIONS, s)
    return token, u["role"], None


def _sessions(now):
    return {k: v for k, v in _load(SESSIONS, {}).items() if v.get("expires", 0) > now}


def session(token):
    """The user and role behind a token, checked against the current users file, or None."""
    if not token:
        return None
    s = _sessions(time.time()).get(hashlib.sha256(token.encode()).hexdigest())
    if not s:
        return None
    u = load_users().get(s["user"])
    if not u:
        return None
    return {"user": s["user"], "role": u["role"], "expires": s["expires"]}


def logout(token):
    s = _sessions(time.time())
    s.pop(hashlib.sha256((token or "").encode()).hexdigest(), None)
    _save(SESSIONS, s)


def drop_sessions(name):
    s = {k: v for k, v in _sessions(time.time()).items() if v.get("user") != name}
    _save(SESSIONS, s)


def lockouts():
    now = time.time()
    return [{"what": k, "until": int(v["until"])} for k, v in _load(LOCKS, {}).items() if v.get("until", 0) > now]


def unlock_all():
    _save(LOCKS, {})


# ---- audit trail: one JSON line per event, each carrying the hash of the line before it

def _canon(e):
    return json.dumps(e, sort_keys=True, separators=(",", ":"), ensure_ascii=False)


def audit(event, result="ok", user="", ip="", detail="", target=""):
    os.makedirs(AUDIT_DIR, exist_ok=True)
    fd = os.open(AUDIT, os.O_RDWR | os.O_CREAT | os.O_APPEND, 0o600)
    with os.fdopen(fd, "r+") as f:
        fcntl.flock(f, fcntl.LOCK_EX)
        anc = _anchor()
        prev, seq = anc["hash"], anc["seq"]
        try:
            size = os.fstat(f.fileno()).st_size
            f.seek(max(0, size - 8192))
            tail = f.read().splitlines()
            if tail:
                last = json.loads(tail[-1])
                prev, seq = last["hash"], last["seq"]
        except (ValueError, KeyError, IndexError):
            prev, seq = "broken", -1
        e = {"seq": seq + 1, "ts": int(time.time()), "host": socket.gethostname(), "user": str(user)[:40],
             "ip": str(ip)[:45], "event": str(event)[:40], "target": str(target)[:80], "result": str(result)[:20],
             "detail": str(detail)[:300], "prev": prev}
        e["hash"] = hashlib.sha256(_canon(e).encode()).hexdigest()
        f.seek(0, 2)
        f.write(_canon(e) + "\n")
        f.flush()
        os.fsync(f.fileno())
        if f.tell() > AUDIT_ROTATE:
            try:
                _seal(f, anc, e)
            except OSError:
                pass   # the file keeps growing and the next entry tries again
        fcntl.flock(f, fcntl.LOCK_UN)
    forward(e)
    return e


def _anchor():
    """Where the live file's chain starts: after the last sealed archive, or at the very beginning."""
    try:
        with open(ANCHOR) as f:
            a = json.load(f)
        if isinstance(a.get("seq"), int) and isinstance(a.get("hash"), str) and isinstance(a.get("archives"), list):
            return a
    except (OSError, ValueError, AttributeError):
        pass
    return {"seq": 0, "hash": "0" * 64, "archives": []}


def _own_like(path, st):
    if os.geteuid() == 0:
        os.chown(path, st.st_uid, st.st_gid)
    os.chmod(path, 0o600)


def _seal(f, anc, last):
    """Called with the lock held. Compresses the live file into an archive, records its fingerprint
    and the chain head in anchor.json, then empties the live file. The next entry links to that head."""
    st = os.fstat(f.fileno())
    f.seek(0)
    first = json.loads(f.readline())
    f.seek(0)
    name = f"audit-{first['seq']:09d}-{last['seq']:09d}.jsonl.gz"
    path = os.path.join(AUDIT_DIR, name)
    with gzip.open(path + ".tmp", "wt", encoding="utf-8") as z:
        for line in f:
            z.write(line)
    with open(path + ".tmp", "rb") as z:
        digest = hashlib.sha256(z.read()).hexdigest()
    os.replace(path + ".tmp", path)
    _own_like(path, st)
    a = {"seq": last["seq"], "hash": last["hash"], "archives": anc["archives"] + [
        {"name": name, "sha256": digest, "first": first["seq"], "last": last["seq"],
         "from": first.get("ts", 0), "to": last.get("ts", 0), "start": first.get("prev", ""), "hash": last["hash"]}]}
    with open(ANCHOR + ".tmp", "w") as t:
        t.write(_canon(a))
        t.flush()
        os.fsync(t.fileno())
    _own_like(ANCHOR + ".tmp", st)
    os.replace(ANCHOR + ".tmp", ANCHOR)
    f.truncate(0)
    f.flush()
    os.fsync(f.fileno())


def integrations():
    return _load(INTEGRATIONS, {"syslog": {"on": False, "host": "", "port": 514, "proto": "udp"}, "metrics_token": ""})


def forward(e):
    """RFC 5424 syslog to a SIEM such as Wazuh, Splunk or Graylog. A slow or missing receiver never holds up the dashboard."""
    sl = integrations().get("syslog") or {}
    if not sl.get("on") or not sl.get("host"):
        return
    sev = 4 if e.get("result") in ("failed", "locked", "refused", "held") else 6
    ts = datetime.datetime.fromtimestamp(e["ts"]).astimezone().isoformat()
    msg = f"<{16 * 8 + sev}>1 {ts} {e['host']} dnspairwatch - {e['event']} - " + json.dumps(e, sort_keys=True, ensure_ascii=False)
    try:
        if sl.get("proto") == "tcp":
            with socket.create_connection((sl["host"], int(sl.get("port", 514))), timeout=3) as s:
                data = msg.encode()
                s.sendall(str(len(data)).encode() + b" " + data)
        else:
            fam, _, _, _, addr = socket.getaddrinfo(sl["host"], int(sl.get("port", 514)), type=socket.SOCK_DGRAM)[0]
            with socket.socket(fam, socket.SOCK_DGRAM) as s:
                s.sendto(msg.encode()[:8000], addr)
    except (OSError, ValueError):
        pass


def _lines(path):
    opener = gzip.open if path.endswith(".gz") else open
    with opener(path, "rt", encoding="utf-8") as f:
        yield from f


def audit_read(frm=0, to=None, limit=None):
    """Entries in the time range, from the sealed archives that overlap it and from the live file."""
    to = to or time.time() + 60
    out = []
    paths = [os.path.join(AUDIT_DIR, a["name"]) for a in _anchor()["archives"]
             if a.get("to", 0) >= frm and a.get("from", 0) <= to]
    for p in paths + [AUDIT]:
        try:
            for line in _lines(p):
                try:
                    e = json.loads(line)
                except ValueError:
                    continue
                if frm <= e.get("ts", 0) <= to:
                    out.append(e)
        except (OSError, EOFError):
            pass
    return out[-limit:] if limit else out


def _walk(lines, prev, n):
    for line in lines:
        n += 1
        try:
            e = json.loads(line)
        except ValueError:
            return prev, n, "a line is not valid"
        h = e.pop("hash", "")
        if e.get("prev") != prev or e.get("seq") != n or hashlib.sha256(_canon(e).encode()).hexdigest() != h:
            return prev, n, "the line was changed, removed or put in" if e.get("prev") == prev else "the chain does not link to the line before"
        prev = h
    return prev, n, None


_VERIFIED = {}


def audit_verify(full=False, cached=False):
    """Checks the chain. Any edited, removed or inserted line breaks it at that point.
    Sealed archives are checked against the fingerprints in anchor.json, and with full=True walked line by line
    as well. With cached=True an answer for the same file size, change time and inode is reused for up to a minute,
    because the metrics scrape asks every 15 seconds. Size and change time cannot be kept as they were by an edit."""
    try:
        key = tuple((st.st_size, st.st_ctime_ns, st.st_ino) for st in (os.stat(AUDIT), os.stat(ANCHOR) if os.path.exists(ANCHOR) else os.stat(AUDIT)))
    except OSError:
        key = None
    if cached and not full and key and _VERIFIED.get("key") == key and time.time() - _VERIFIED["at"] < 60:
        return dict(_VERIFIED["res"])
    anc = _anchor()
    prev, n = "0" * 64, 0
    for a in anc["archives"]:
        p = os.path.join(AUDIT_DIR, a["name"])
        try:
            with open(p, "rb") as z:
                good = hashlib.sha256(z.read()).hexdigest() == a["sha256"]
        except OSError:
            good = False
        if not good:
            return {"ok": False, "entries": a["first"], "broken_at": a["first"], "archive": a["name"],
                    "why": "a sealed archive is missing or was changed"}
        if full:
            try:
                prev, n, why = _walk(_lines(p), prev, n)
            except (OSError, EOFError):
                why = "a sealed archive cannot be read"
            if why or n != a["last"] or prev != a.get("hash"):
                return {"ok": False, "entries": n, "broken_at": n, "archive": a["name"], "why": why or "the archive ends early"}
        else:
            if a.get("start") != prev:
                return {"ok": False, "entries": a["first"], "broken_at": a["first"], "archive": a["name"],
                        "why": "the chain does not link to the archive before"}
            n, prev = a["last"], a.get("hash")
    if anc["archives"] and (n != anc["seq"] or prev != anc["hash"]):
        return {"ok": False, "entries": n, "broken_at": n, "why": "anchor.json does not match the last archive"}
    try:
        prev, n, why = _walk(_lines(AUDIT), prev, n)
    except OSError:
        why = None
    res = {"ok": False, "entries": n, "broken_at": n, "why": why} if why else {"ok": True, "entries": n, "head": prev, "archives": len(anc["archives"])}
    if key and not full:
        _VERIFIED.update(key=key, res=dict(res), at=time.time())
    return res


def audit_csv(entries):
    cols = ["seq", "ts", "time", "host", "user", "ip", "event", "target", "result", "detail", "hash"]
    q = lambda v: '"' + str(v).replace('"', '""') + '"'
    rows = [",".join(cols)]
    for e in entries:
        e = dict(e, time=time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(e.get("ts", 0))))
        rows.append(",".join(q(e.get(c, "")) for c in cols))
    return "\n".join(rows) + "\n"


# ---- private certificate authority: one per Pi, trusted once on each device, limited to the home network

def _openssl(args, inp=None):
    r = subprocess.run(["openssl"] + args, capture_output=True, text=True, timeout=60, input=inp)
    if r.returncode != 0:
        raise RuntimeError((r.stderr.strip().splitlines() or ["openssl failed"])[-1])
    return r.stdout


def ca_paths():
    return os.path.join(TLS, "ca.pem"), os.path.join(TLS, "ca.key")


def _nets(addrs):
    nets = set()
    for a in addrs:
        try:
            ip = ipaddress.ip_address(a)
        except ValueError:
            continue
        if ip.is_loopback:
            nets.add("IP:127.0.0.0/255.0.0.0" if ip.version == 4 else "IP:::1/ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff")
        elif ip.version == 4 and ip.is_private:
            n = ipaddress.ip_network(f"{a}/24", strict=False)
            nets.add(f"IP:{n.network_address}/{n.netmask}")
        elif ip.version == 6 and not ip.is_link_local and not ip.is_multicast:
            # the /64 of the home network: a unique local fd00::/8 prefix, or the one the provider hands out
            n = ipaddress.ip_network(f"{a}/64", strict=False)
            nets.add(f"IP:{n.network_address}/{n.netmask}")
    return sorted(nets)


def ensure_ca(addrs):
    """Makes this Pi's certificate authority once. It may only vouch for addresses in the home networks
    of this pair and for this machine's own names, so even a stolen CA key cannot fake any other site."""
    os.makedirs(TLS, mode=0o700, exist_ok=True)
    ca, key = ca_paths()
    if os.path.isfile(ca) and os.path.isfile(key):
        return False
    host = socket.gethostname()
    perm = _nets(list(addrs) + ["127.0.0.1", "::1"])
    if re.fullmatch(r"[A-Za-z0-9-]{1,63}", host):
        perm += [f"DNS:{host}", f"DNS:{host}.local", f"DNS:{host}.lan"]
    cons = "critical," + ",".join("permitted;" + p for p in perm)
    _openssl(["req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1", "-nodes", "-sha256",
              "-days", "3650", "-keyout", key + ".tmp", "-out", ca + ".tmp",
              "-subj", f"/O=DNS Pair Watch/CN=DNS Pair Watch CA {host}",
              "-addext", "basicConstraints=critical,CA:TRUE,pathlen:0",
              "-addext", "keyUsage=critical,keyCertSign,cRLSign",
              "-addext", "nameConstraints=" + cons])
    os.chmod(key + ".tmp", 0o600)
    os.replace(key + ".tmp", key)
    os.replace(ca + ".tmp", ca)
    return True


def ca_permitted():
    """The address ranges this Pi's CA may vouch for, read from the CA itself. None when it has no limits."""
    ca, _ = ca_paths()
    try:
        out = subprocess.run(["openssl", "x509", "-in", ca, "-noout", "-ext", "nameConstraints"],
                             capture_output=True, text=True, timeout=10).stdout
    except (OSError, subprocess.SubprocessError):
        return None
    nets = []
    for a, m in re.findall(r"IP:([0-9A-Fa-f.:]+)/([0-9A-Fa-f.:]+)", out):
        try:
            nets.append(ipaddress.ip_network(f"{a}/{m}", strict=False))
        except ValueError:
            continue
    return nets if "Permitted" in out else None


def issue_cert(addrs, cert, key, days=397):
    """A server certificate signed by this Pi's CA. 397 days is the longest browsers accept. An address the CA
    may not vouch for is left out, because one such name would make browsers reject the whole certificate."""
    ca, cakey = ca_paths()
    host = socket.gethostname()
    allowed = ca_permitted()
    san = []
    for a in sorted(set(addrs) | {"127.0.0.1"}):
        try:
            ip = ipaddress.ip_address(a)
        except ValueError:
            continue
        if allowed is not None and not any(ip.version == n.version and ip in n for n in allowed):
            continue
        san.append("IP:" + str(ip))
    if re.fullmatch(r"[A-Za-z0-9-]{1,63}", host):
        san += [f"DNS:{host}", f"DNS:{host}.local", f"DNS:{host}.lan"]
    csr = key + ".csr"
    ext = key + ".ext"
    _openssl(["req", "-new", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1", "-nodes",
              "-keyout", key + ".tmp", "-out", csr, "-subj", f"/O=DNS Pair Watch/CN={host}"])
    with open(ext, "w") as f:
        f.write("basicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\n"
                "extendedKeyUsage=serverAuth\nsubjectAltName=" + ",".join(san) + "\n")
    try:
        _openssl(["x509", "-req", "-in", csr, "-CA", ca, "-CAkey", cakey, "-CAcreateserial", "-sha256",
                  "-days", str(days), "-extfile", ext, "-out", cert + ".tmp"])
    finally:
        for p in (csr, ext):
            try:
                os.remove(p)
            except OSError:
                pass
    # the chain file carries the CA too, so a device that trusts the CA can build the path
    with open(cert + ".tmp", "a") as f, open(ca) as c:
        f.write(c.read())
    os.chmod(key + ".tmp", 0o600)
    os.replace(key + ".tmp", key)
    os.replace(cert + ".tmp", cert)


def ca_info():
    ca, _ = ca_paths()
    if not os.path.isfile(ca):
        return None
    out = _openssl(["x509", "-in", ca, "-noout", "-fingerprint", "-sha256", "-enddate", "-subject"])
    fp = re.search(r"Fingerprint=([0-9A-F:]+)", out)
    end = re.search(r"notAfter=(.+)", out)
    sub = re.search(r"CN\s*=\s*(.+)", out)
    return {"fingerprint": fp.group(1) if fp else "", "name": sub.group(1).strip() if sub else "",
            "expires": end.group(1).strip() if end else ""}


# ---- command line, for the installer and the root scripts

def main(argv):
    if len(argv) >= 2 and argv[1] == "audit":
        a = argv[2:] + [""] * 5
        audit(a[0], a[1] or "ok", a[2], "", a[3], a[4])
        return 0
    if len(argv) == 4 and argv[1] == "set-user":
        # the password comes from the DPW_PASSWORD variable, never from the command line where others could see it
        err = set_user(argv[2], argv[3], os.environ.get("DPW_PASSWORD"))
        if err:
            print(err)
            return 1
        audit("user.set", "ok", "installer", "", f"role {argv[3]}, password set", argv[2])
        return 0
    if len(argv) in (2, 3) and argv[1] == "verify":
        v = audit_verify(full=argv[2:] == ["--full"])
        print(json.dumps(v))
        return 0 if v["ok"] else 1
    if len(argv) == 3 and argv[1] == "mfa-off":
        err = mfa_off(argv[2])
        if err:
            print(err)
            return 1
        audit("mfa.off", "ok", "installer", "", "two factor sign in switched off on the Pi", argv[2])
        return 0
    if len(argv) == 2 and argv[1] == "unlock":
        unlock_all()
        audit("lockout.clear", "ok", "installer")
        return 0
    if len(argv) == 2 and argv[1] == "users":
        for u in list_users():
            print(f"{u['name']:20} {u['role']}")
        return 0
    print("usage: dpw_sec.py audit EVENT RESULT USER DETAIL TARGET | set-user NAME ROLE | mfa-off NAME | verify [--full] | unlock | users")
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
