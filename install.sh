#!/bin/bash
# DNS Pair Watch for Pi-hole, installer version 29 (2026-12-13).
# Copyright (c) 2026 John Zeppos. Released under the MIT licence, see the LICENSE file.
# Not affiliated with or endorsed by Pi-hole LLC. Pi-hole is a registered trademark of Pi-hole LLC.
#
# Run it on each of your two Pi-hole servers:
#   sudo DPW_PASSWORD='a-strong-password' bash install.sh
# It asks for the addresses of both Pis the first time. Every option can also be given up front:
#   DPW_ADMIN          user name of the first admin, admin by default
#   DPW_PASSWORD       password of that admin, at least 8 characters, the same on both Pis.
#                      Add more users, operators and viewers on the dashboard under Users.
#   DPW_PIN            the shared PIN of versions up to 22, still accepted as the admin password
#   DPW_PI1_NAME, DPW_PI1_ROLE, DPW_PI1_IP    name, short role (e.g. Master) and address of the first Pi
#   DPW_PI2_NAME, DPW_PI2_ROLE, DPW_PI2_IP    the same for the second Pi
#   DPW_SHARED_IP      the keepalived failover address, if you use one
#   DPW_PORT           port of the dashboard, 8099 by default
#   DPW_HTTPS=1        serve the dashboard over HTTPS (0 switches it off again)
#   DPW_CERT, DPW_KEY  your own certificate and key for HTTPS, instead of one the Pi makes itself
#   DPW_LOG2RAM=1      keep /var/log in memory to spare an SD card (needs a restart afterwards)
#   DPW_PIHOLE_CONTAINER  name of the Docker container Pi-hole runs in (found by itself when there is one)
# Works on a Raspberry Pi or any other Debian or Ubuntu machine, with Pi-hole installed directly or in Docker.
# Remove it with:  sudo bash install.sh --uninstall
set -e
if [ "$(id -u)" != 0 ]; then echo "Please run with sudo"; exit 1; fi
VERSION=29
D=/var/lib/dnspairwatch
OLD=/var/lib/piwatch
BINS="dnspairwatch-collect dnspairwatch-web dnspairwatch-info dnspairwatch-gravity dnspairwatch-refresh dnspairwatch-action dnspairwatch-backup dnspairwatch-doctor"
UNITS="dnspairwatch-web.service dnspairwatch-gravity.path dnspairwatch-gravity.service dnspairwatch-refresh.path dnspairwatch-refresh.service dnspairwatch-action.path dnspairwatch-action.service"
PATHS="dnspairwatch-gravity.path dnspairwatch-refresh.path dnspairwatch-action.path"

remove_old_dashboard() {
  # the earlier Pi-hole watch dashboard (versions up to 14); the separate alert scripts are left alone
  for u in piwatch-web.service piwatch-gravity.path piwatch-gravity.service piwatch-refresh.path piwatch-refresh.service \
           piwatch-action.path piwatch-action.service piwatch-upgrade.path piwatch-upgrade.service; do
    if [ -e "/etc/systemd/system/$u" ]; then
      systemctl disable --now "$u" >/dev/null 2>&1 || true
      rm -f "/etc/systemd/system/$u"
    fi
  done
  for b in collect web info gravity refresh action backup upgrade; do rm -f "/usr/local/bin/piwatch-$b"; done
  rm -f /etc/cron.d/piwatch-dash
  if [ -f /etc/systemd/journald.conf.d/piwatch.conf ]; then
    mv /etc/systemd/journald.conf.d/piwatch.conf /etc/systemd/journald.conf.d/dnspairwatch.conf
  fi
}

if [ "$1" = "--uninstall" ]; then
  # a keepalived setup this installer wrote goes; one it did not write stays untouched
  [ -f /usr/local/lib/dnspairwatch/dpw_failover.py ] && python3 /usr/local/lib/dnspairwatch/dpw_failover.py remove
  for u in $PATHS dnspairwatch-web.service; do systemctl disable --now "$u" >/dev/null 2>&1 || true; done
  for u in $UNITS; do rm -f "/etc/systemd/system/$u"; done
  for b in $BINS; do rm -f "/usr/local/bin/$b"; done
  rm -f /etc/cron.d/dnspairwatch /etc/systemd/journald.conf.d/dnspairwatch.conf
  rm -rf /usr/local/lib/dnspairwatch
  systemctl daemon-reload
  echo "DNS Pair Watch is removed. Pi-hole itself is untouched."
  echo "Your history, settings and backups are still in $D. Delete them with:  sudo rm -rf $D"
  command -v log2ram >/dev/null 2>&1 && echo "log2ram stays installed. Its own uninstaller is /usr/local/bin/uninstall-log2ram.sh"
  exit 0
fi

DPW_PIN=${DPW_PIN:-$PIWATCH_PIN}
DPW_ADMIN=${DPW_ADMIN:-admin}
DPW_PASSWORD=${DPW_PASSWORD:-$DPW_PIN}
DPW_LOG2RAM=${DPW_LOG2RAM:-$PIWATCH_LOG2RAM}
if [ -n "$DPW_PASSWORD" ] && [ ${#DPW_PASSWORD} -lt 8 ]; then echo "The admin password must have at least 8 characters"; exit 1; fi
command -v ssh-keygen >/dev/null 2>&1 || apt-get install -y openssh-client >/dev/null 2>&1 || echo "Note: could not install ssh-keygen, the Update dashboard button will refuse updates it cannot verify"
command -v apt-get >/dev/null 2>&1 || { echo "DNS Pair Watch needs a Debian based system (Raspberry Pi OS, Debian or Ubuntu)"; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "python3 is needed, install it with: sudo apt install python3"; exit 1; }
command -v dig >/dev/null 2>&1 || apt-get install -y dnsutils >/dev/null 2>&1 || echo "Note: could not install dig (dnsutils), DNS tests will fail"
command -v setfacl >/dev/null 2>&1 || apt-get install -y acl >/dev/null 2>&1 || echo "Note: could not install acl, the live query counts may stay empty"
# backups to a NAS or another machine
for t in smbclient rsync; do command -v $t >/dev/null 2>&1 || apt-get install -y $t >/dev/null 2>&1 || echo "Note: could not install $t"; done
# where Pi-hole runs: installed directly, or in a Docker container
PHC=${DPW_PIHOLE_CONTAINER:-}
if [ -z "$PHC" ] && ! command -v pihole >/dev/null 2>&1 && command -v docker >/dev/null 2>&1; then
  PHC=$(docker ps --format '{{.Names}} {{.Image}}' 2>/dev/null | awk 'tolower($2) ~ /pihole/ { print $1; exit }')
fi
if [ -n "$PHC" ]; then
  echo "$PHC" | grep -qE '^[A-Za-z0-9][A-Za-z0-9_.-]{0,62}$' || { echo "DPW_PIHOLE_CONTAINER is not a valid container name"; exit 1; }
  docker exec "$PHC" pihole -v >/dev/null 2>&1 || echo "Note: the container $PHC does not answer pihole -v, check its name"
  echo "Pi-hole runs in the Docker container $PHC."
elif ! command -v pihole >/dev/null 2>&1; then
  echo "Note: Pi-hole was not found on this machine or in a Docker container. The dashboard installs anyway, but most readings need Pi-hole."
fi
# memory type and speed on machines that are not a Raspberry Pi
if [ ! -e /proc/device-tree/model ] && ! command -v dmidecode >/dev/null 2>&1; then
  apt-get install -y dmidecode >/dev/null 2>&1 || true
fi

# move the history of the earlier Pi-hole watch dashboard across
if [ -d "$OLD" ] && [ ! -e "$D" ]; then
  echo "Moving the history, PIN and backups of Pi-hole watch to DNS Pair Watch..."
  remove_old_dashboard
  mv "$OLD" "$D"
elif [ -d "$OLD" ]; then
  echo "Note: $OLD from Pi-hole watch is still there next to $D. It is no longer used, delete it when you no longer need it."
fi
remove_old_dashboard

mkdir -p "$D/www" "$D/spool" "$D/auth" "$D/backups" "$D/conf" "$D/tls"
chown root:nogroup "$D/backups"
chmod 750 "$D/backups"
chown nobody:nogroup "$D/spool" "$D/auth" "$D/conf" "$D/tls"
chmod 700 "$D/spool" "$D/auth" "$D/tls"
chmod 755 "$D/conf"
# NVMe health needs nvme-cli
if ls /dev/nvme0 >/dev/null 2>&1 && ! command -v nvme >/dev/null 2>&1; then
  apt-get install -y nvme-cli >/dev/null 2>&1 || echo "Note: could not install nvme-cli, SSD health will stay empty"
fi
# the PIN of versions up to 22 moves to the auth folder, users are set up once the programs are in place
if [ -f "$D/token" ] && [ ! -f "$D/auth/token" ]; then mv "$D/token" "$D/auth/token"; fi
[ -f "$D/auth/token" ] && chown nobody:nogroup "$D/auth/token" && chmod 600 "$D/auth/token"
mkdir -p "$D/audit"
touch "$D/audit/audit.jsonl"
chown nobody:nogroup "$D/audit" "$D/audit/audit.jsonl"
chmod 700 "$D/audit"
chmod 600 "$D/audit/audit.jsonl"
# machine specific settings that only the installer may change (never the web page)
printf '{"pihole_container": "%s"}\n' "$PHC" > "$D/local.json"
chown root:root "$D/local.json"
chmod 644 "$D/local.json"
mkdir -p /usr/local/lib/dnspairwatch

cat > /usr/local/lib/dnspairwatch/common.sh <<'DPW_COMMON'
# shellcheck shell=bash
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
# Shared by the root scripts: reaches Pi-hole whether it is installed directly or runs in a Docker container.
# The container name lives in local.json, which only the installer writes (root owned, never editable from the page).
DPW_DIR=/var/lib/dnspairwatch
PH_CONTAINER=$(python3 -c 'import json, re, sys
try:
    v = json.load(open(sys.argv[1])).get("pihole_container") or ""
    print(v if re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,62}", v) else "")
except Exception:
    pass' "$DPW_DIR/local.json" 2>/dev/null)
ph() { if [ -n "$PH_CONTAINER" ]; then docker exec "$PH_CONTAINER" pihole "$@"; else pihole "$@"; fi; }
ftl() { if [ -n "$PH_CONTAINER" ]; then docker exec "$PH_CONTAINER" pihole-FTL "$@"; else pihole-FTL "$@"; fi; }
DPW_COMMON
cat > /usr/local/lib/dnspairwatch/dpw_sec.py <<'DPW_SEC'
#!/usr/bin/env python3
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
# Security for the dashboard: named users with roles, lockout after failed sign ins, sessions,
# a hash chained audit trail and a private certificate authority for HTTPS.
# The web service imports it, and the root scripts call it from the command line to add audit entries.
import base64
import datetime
import fcntl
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
        prev, seq = "0" * 64, 0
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
        fcntl.flock(f, fcntl.LOCK_UN)
    forward(e)
    return e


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


def audit_read(frm=0, to=None, limit=None):
    to = to or time.time() + 60
    out = []
    try:
        with open(AUDIT) as f:
            for line in f:
                try:
                    e = json.loads(line)
                except ValueError:
                    continue
                if frm <= e.get("ts", 0) <= to:
                    out.append(e)
    except OSError:
        pass
    return out[-limit:] if limit else out


def audit_verify():
    """Walks the whole chain. Any edited, removed or inserted line breaks it at that point."""
    prev, n = "0" * 64, 0
    try:
        with open(AUDIT) as f:
            for line in f:
                n += 1
                try:
                    e = json.loads(line)
                except ValueError:
                    return {"ok": False, "entries": n, "broken_at": n, "why": "a line is not valid"}
                h = e.pop("hash", "")
                if e.get("prev") != prev or e.get("seq") != n or hashlib.sha256(_canon(e).encode()).hexdigest() != h:
                    return {"ok": False, "entries": n, "broken_at": n,
                            "why": "the line was changed, removed or put in" if e.get("prev") == prev else "the chain does not link to the line before"}
                prev = h
    except OSError:
        pass
    return {"ok": True, "entries": n, "head": prev}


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
    if len(argv) == 2 and argv[1] == "verify":
        print(json.dumps(audit_verify()))
        return 0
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
    print("usage: dpw_sec.py audit EVENT RESULT USER DETAIL TARGET | set-user NAME ROLE | mfa-off NAME | verify | unlock | users")
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
DPW_SEC
cat > /usr/local/lib/dnspairwatch/dpw_watch.py <<'DPW_WATCH'
#!/usr/bin/env python3
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
# Watching on your behalf: alerts to ntfy, Telegram, email and WhatsApp with a back to normal
# message and a quiet period, the noisy device finder and the per device drill down.
import email.message
import json
import os
import random
import re
import smtplib
import socket
import sqlite3
import ssl
import struct
import time
import urllib.parse
import urllib.request

BASE = os.environ.get("DPW_BASE") or "/var/lib/dnspairwatch"
ALERTS = os.path.join(BASE, "conf", "alerts.json")
STATE = os.path.join(BASE, "conf", "alert_state.json")
SECRET = "********"
BLOCKED = (1, 4, 5, 6, 7, 8, 9, 10, 11, 15, 16, 18)

DEFAULT_ALERTS = {
    "enabled": False, "quiet_min": 30, "reminder_h": 6, "max_per_hour": 12,
    "channels": {
        "ntfy": {"on": False, "url": "https://ntfy.sh", "topic": "", "token": ""},
        "telegram": {"on": False, "token": "", "chat": ""},
        "email": {"on": False, "host": "", "port": 587, "security": "starttls", "user": "", "password": "", "from": "", "to": ""},
        "whatsapp": {"on": False, "phone": "", "apikey": ""},
    },
    "events": {"dns": True, "peer": True, "vip": True, "hot": True, "sync": True, "storage": True, "maint": True, "cert": True},
}
SECRETS = {("ntfy", "token"), ("telegram", "token"), ("email", "password"), ("whatsapp", "apikey")}


def _load(path, default):
    try:
        with open(path) as f:
            return json.load(f)
    except (OSError, ValueError):
        return json.loads(json.dumps(default))


def _save(path, obj, mode=0o600):
    tmp = path + ".tmp"
    with open(tmp, "w") as f:
        json.dump(obj, f, indent=1)
    os.chmod(tmp, mode)
    os.replace(tmp, path)


# ---- alert settings: kept apart from the public settings, secrets never leave the Pi

def load_alerts():
    a = _load(ALERTS, DEFAULT_ALERTS)
    out = json.loads(json.dumps(DEFAULT_ALERTS))
    out.update({k: a.get(k, v) for k, v in DEFAULT_ALERTS.items() if k not in ("channels", "events")})
    for ch, d in DEFAULT_ALERTS["channels"].items():
        out["channels"][ch].update({k: a.get("channels", {}).get(ch, {}).get(k, v) for k, v in d.items()})
    out["events"].update({k: bool(a.get("events", {}).get(k, v)) for k, v in DEFAULT_ALERTS["events"].items()})
    return out


def masked(a):
    a = json.loads(json.dumps(a))
    for ch, k in SECRETS:
        if a["channels"][ch][k]:
            a["channels"][ch][k] = SECRET
    return a


def _txt(v, most, what, pattern=None):
    if not isinstance(v, str) or len(v) > most or any(ord(c) < 32 for c in v):
        raise ValueError(f"{what} must be text of at most {most} characters")
    v = v.strip()
    if v and pattern and not re.fullmatch(pattern, v):
        raise ValueError(f"{what} does not look right")
    return v


def clean_alerts(new):
    """Checks alert settings from the page. A secret sent back as ******** keeps the stored value."""
    if not isinstance(new, dict):
        raise ValueError("alert settings must be an object")
    old = load_alerts()
    out = json.loads(json.dumps(DEFAULT_ALERTS))
    out["enabled"] = bool(new.get("enabled"))
    for k, lo, hi in (("quiet_min", 5, 1440), ("reminder_h", 1, 72), ("max_per_hour", 1, 60)):
        try:
            out[k] = max(lo, min(hi, int(new.get(k, DEFAULT_ALERTS[k]))))
        except (TypeError, ValueError):
            raise ValueError(f"{k} must be a whole number") from None
    ch = new.get("channels") or {}
    rules = {
        "ntfy": {"url": (200, r"https?://[^\s]+"), "topic": (64, r"[A-Za-z0-9_-]+"), "token": (200, None)},
        "telegram": {"token": (100, r"\d+:[A-Za-z0-9_-]+"), "chat": (40, r"-?\d+|@[A-Za-z0-9_]{4,}")},
        "email": {"host": (200, r"[A-Za-z0-9.-]+"), "security": (10, r"starttls|ssl|none"), "user": (200, None),
                  "password": (200, None), "from": (200, r"[^@\s]+@[^@\s]+"), "to": (500, r"[^@\s,]+@[^@\s,]+(,\s*[^@\s,]+@[^@\s,]+)*")},
        "whatsapp": {"phone": (20, r"\+?\d{6,16}"), "apikey": (40, r"[A-Za-z0-9]+")},
    }
    for name, fields in rules.items():
        src = ch.get(name) or {}
        out["channels"][name]["on"] = bool(src.get("on"))
        for f, (most, pat) in fields.items():
            v = src.get(f, "")
            if (name, f) in SECRETS and v == SECRET:
                out["channels"][name][f] = old["channels"][name][f]
                continue
            out["channels"][name][f] = _txt(v, most, f"{name} {f}", pat)
        if name == "email":
            try:
                out["channels"]["email"]["port"] = int(src.get("port", 587))
            except (TypeError, ValueError):
                raise ValueError("the email port must be a whole number") from None
    for k in DEFAULT_ALERTS["events"]:
        out["events"][k] = bool((new.get("events") or {}).get(k, True))
    need = {"ntfy": ("topic",), "telegram": ("token", "chat"), "email": ("host", "from", "to"), "whatsapp": ("phone", "apikey")}
    for name, keys in need.items():
        if out["channels"][name]["on"] and not all(out["channels"][name][k] for k in keys):
            raise ValueError(f"{name} is switched on but " + ", ".join(keys) + " must be filled in")
    return out


def save_alerts(a):
    _save(ALERTS, a)


# ---- the four ways a message leaves

def _http(url, data=None, headers=None, method=None):
    req = urllib.request.Request(url, data=data, headers=headers or {}, method=method)
    with urllib.request.urlopen(req, timeout=15, context=ssl.create_default_context()) as r:
        return r.status, r.read(2000).decode(errors="replace")


def send_ntfy(c, title, text, urgent):
    h = {"Title": title, "Priority": "high" if urgent else "default", "Tags": "warning" if urgent else "white_check_mark"}
    if c.get("token"):
        h["Authorization"] = "Bearer " + c["token"]
    _http(c["url"].rstrip("/") + "/" + c["topic"], text.encode(), h, "POST")


def send_telegram(c, title, text, urgent):
    body = json.dumps({"chat_id": c["chat"], "text": f"{title}\n{text}", "disable_web_page_preview": True}).encode()
    code, out = _http(f"https://api.telegram.org/bot{c['token']}/sendMessage", body, {"Content-Type": "application/json"}, "POST")
    if '"ok":true' not in out.replace(" ", ""):
        raise RuntimeError(out[:200])


def send_email(c, title, text, urgent):
    m = email.message.EmailMessage()
    m["Subject"], m["From"], m["To"] = title, c["from"], c["to"]
    m.set_content(text + "\n\nSent by DNS Pair Watch for Pi-hole.")
    ctx = ssl.create_default_context()
    if c["security"] == "ssl":
        s = smtplib.SMTP_SSL(c["host"], c["port"], timeout=20, context=ctx)
    else:
        s = smtplib.SMTP(c["host"], c["port"], timeout=20)
        if c["security"] == "starttls":
            s.starttls(context=ctx)
    try:
        if c.get("user"):
            s.login(c["user"], c["password"])
        s.send_message(m)
    finally:
        s.quit()


def send_whatsapp(c, title, text, urgent):
    # CallMeBot: a free gateway for personal use that sends WhatsApp messages to your own number
    q = urllib.parse.urlencode({"phone": c["phone"], "text": f"*{title}*\n{text}", "apikey": c["apikey"], "source": "dnspairwatch"})
    code, out = _http("https://api.callmebot.com/whatsapp.php?" + q)
    if "error" in out.lower() and "queued" not in out.lower():
        raise RuntimeError(re.sub(r"<[^>]+>", " ", out)[:200].strip())


SENDERS = {"ntfy": send_ntfy, "telegram": send_telegram, "email": send_email, "whatsapp": send_whatsapp}


def send_all(a, title, text, urgent=True, only=None):
    """Sends to every channel that is on. Returns {channel: "sent" or the error}."""
    res = {}
    for name, fn in SENDERS.items():
        c = a["channels"][name]
        if not c["on"] or (only and name not in only):
            continue
        try:
            fn(c, title, text, urgent)
            res[name] = "sent"
        except Exception as e:
            res[name] = str(e)[:200] or type(e).__name__
    return res


# ---- is DNS answering? A question for pi.hole, which Pi-hole answers itself, so nothing leaves the network

def dns_alive(ip, timeout=3):
    qid = random.randint(0, 65535)
    q = struct.pack(">HHHHHH", qid, 0x0100, 1, 0, 0, 0) + b"\x02pi\x04hole\x00" + struct.pack(">HH", 1, 1)
    s = socket.socket(socket.AF_INET6 if ":" in ip else socket.AF_INET, socket.SOCK_DGRAM)
    s.settimeout(timeout)
    try:
        for _ in range(2):
            try:
                s.sendto(q, (ip, 53))
                data, _ = s.recvfrom(512)
                if len(data) >= 12 and struct.unpack(">H", data[:2])[0] == qid:
                    return True
            except OSError:
                continue
        return False
    finally:
        s.close()


# ---- the alert engine: called once a minute by the web service

def evaluate(name, rows, info, cfg, peer, now=None):
    """Works out which conditions hold now. Returns a dict condition -> (bad, text, quiet) for the stateful
    ones and a list of one off events. peer is one Pi or a list of the other Pis, each {ip, name, down, quiet},
    where quiet means another Pi reports that one, so this Pi only keeps track."""
    now = now or time.time()
    cond, events = {}, []
    fresh = [r for r in rows[-3:] if now - r[0] < 600]
    if len(fresh) >= 2:
        cond["dns"] = (all(r[2] == 0 for r in fresh[-2:]), f"{name}: DNS is not answering on this Pi")
        temps = [r[1] for r in fresh[-2:] if r[1] is not None]
        if temps:
            cond["hot"] = (min(temps) >= cfg["alert"] or (temps[-1] >= cfg["hot"] and _was_bad("hot")),
                           f"{name}: processor at {temps[-1]:.0f} °C, the alarm line is {cfg['alert']} °C")
    peers = [peer] if isinstance(peer, dict) else list(peer or [])
    for p in peers:
        if p.get("ip"):
            k = "peer" if len(peers) == 1 and isinstance(peer, dict) else "peer:" + p["ip"]
            cond[k] = (p.get("down", 0) >= 3, f"{p['name']} ({p['ip']}) does not answer DNS, checked from {name}", bool(p.get("quiet")))
    if rows and len(rows) >= 2 and rows[-1][12] == 1 and rows[-2][12] == 0 and now - rows[-1][0] < 600:
        events.append(("vip", f"{name} took over the shared address {cfg.get('shared_ip') or ''} and now serves the network"))
    neb = info.get("nebula") or {}
    if neb.get("last_fail") and neb["last_fail"] > (neb.get("last_ok") or 0):
        events.append(("sync", f"{name}: nebula-sync failed at {time.strftime('%H:%M', time.localtime(neb['last_fail']))}. "
                               + (neb.get("last_error") or ""), neb["last_fail"]))
    ssd = info.get("ssd_health") or {}
    if ssd.get("critical_warning"):
        events.append(("storage", f"{name}: the SSD reports a critical warning ({ssd['critical_warning']})", "crit"))
    if isinstance(ssd.get("used_pct"), (int, float)) and ssd["used_pct"] >= 80:
        events.append(("storage", f"{name}: the SSD has used {ssd['used_pct']}% of its rated life", f"used{ssd['used_pct'] // 5}"))
    if isinstance(ssd.get("media_errors"), int) and ssd["media_errors"] > 0:
        events.append(("storage", f"{name}: the SSD reports {ssd['media_errors']} media errors", f"media{ssd['media_errors']}"))
    cert = info.get("cert") or {}
    if cert.get("expires"):
        days = int((cert["expires"] - now) // 86400)
        if days < 21:
            how = ("this Pi renews it by itself, so the renewal is failing, see the audit trail" if cert.get("by_ca")
                   else "press Make new certificates in Settings, or install a new certificate of your own")
            events.append(("cert", f"{name}: the HTTPS certificate " + (f"runs out in {days} days" if days >= 0 else "has run out") + f", {how}", f"cert{max(days, -1) // 7}"))
    mt = info.get("maint") or {}
    if mt.get("state") in ("failed", "skipped") and mt.get("finished"):
        events.append(("maint", f"{name}: the maintenance window {mt['state']}. {mt.get('note', '')}", mt["finished"]))
    if mt.get("state") == "done" and mt.get("finished") and now - mt["finished"] < 3600:
        events.append(("maint", f"{name}: maintenance done. " + ", ".join(f"{s_['task']} {s_['result']}" for s_ in mt.get("steps", [])), f"ok{mt['finished']}"))
    sd = info.get("sd_health") or {}
    if isinstance(sd.get("errors"), int) and sd["errors"] > 0:
        events.append(("storage", f"{name}: the SD card logged {sd['errors']} errors since the last restart", f"sd{sd['errors']}"))
    return cond, events


_state_cache = {}


def _was_bad(k):
    return bool(_state_cache.get(k, {}).get("bad"))


def run_once(name, rows, info, cfg, peer, audit, now=None):
    """Compares with the last state, sends what changed, honours the quiet period and the hourly cap."""
    global _state_cache
    now = now or time.time()
    a = load_alerts()
    st = _load(STATE, {"cond": {}, "seen": {}, "sent": []})
    _state_cache = st["cond"]
    if not a["enabled"] or not any(c["on"] for c in a["channels"].values()):
        return []
    cond, events = evaluate(name, rows, info, cfg, peer, now)
    st["sent"] = [t for t in st["sent"] if now - t < 3600]
    out = []

    def send(kind, title, text, urgent):
        if len(st["sent"]) >= a["max_per_hour"]:
            audit("alert.sent", "held", "system", "", f"hourly cap of {a['max_per_hour']} reached: {text[:120]}", kind)
            return
        res = send_all(a, title, text, urgent)
        st["sent"].append(now)
        ok = [k for k, v in res.items() if v == "sent"]
        audit("alert.sent", "ok" if ok else "failed", "system", "",
              text[:150] + " | " + ", ".join(f"{k} {v}" for k, v in res.items()), kind)
        out.append((kind, text, res))

    for k, v in cond.items():
        bad, text = v[0], v[1]
        quiet = len(v) > 2 and v[2]
        kind = k.split(":")[0]
        if not a["events"].get(kind, True):
            continue
        say = (lambda *x: None) if quiet else (lambda title, t, urgent: send(kind, title, t, urgent))
        s = st["cond"].get(k, {"bad": False})
        if bad and not s["bad"]:
            s = {"bad": True, "since": now, "last": now}
            say("DNS Pair Watch: problem", text, True)
        elif bad and now - s.get("last", 0) > a["reminder_h"] * 3600:
            s["last"] = now
            say("DNS Pair Watch: still a problem", text + f", since {time.strftime('%H:%M', time.localtime(s['since']))}", True)
        elif not bad and s["bad"]:
            mins = int((now - s.get("since", now)) / 60)
            say("DNS Pair Watch: back to normal", re.sub(r" (is not answering|does not answer DNS).*", " answers DNS again", text)
                .replace(" processor at", " processor back down from") + f", after {mins} min", False)
            s = {"bad": False}
        st["cond"][k] = s
    for ev in events:
        kind, text = ev[0], ev[1]
        key = f"{kind}:{ev[2] if len(ev) > 2 else text}"
        if not a["events"].get(kind, True) or key in st["seen"]:
            continue
        last = max([t for kk, t in st["seen"].items() if kk.startswith(kind + ":")] or [0])
        if now - last < a["quiet_min"] * 60:
            continue
        st["seen"][key] = now
        send(kind, "DNS Pair Watch", text, kind != "vip")
    st["seen"] = {k: t for k, t in st["seen"].items() if now - t < 30 * 86400}
    _save(STATE, st)
    return out


# ---- noisy devices: a device asking for the same blocked name again and again, and what usually causes it

CAUSES = [
    (r"sentry\.io$|sentry-cdn|bugsnag|crashlytics|crash", "crash reports retried after the block, often Home Assistant diagnostics or an app's crash reporting",
     "turn off diagnostics or crash reporting on that device, then restart it"),
    (r"^one\.one\.one\.one$|^dns\.google$|cloudflare-dns\.com$|dns\.quad9\.net$|^doh\.|^dot\.|dns\.adguard|nextdns",
     "a connectivity check or an encrypted DNS server, blocked by a DNS bypass list",
     "if the device thinks it is offline, allow just this name, which does not let it get round Pi-hole"),
    (r"_dns\.resolver\.arpa$", "the device looking for an encrypted DNS server on your network (DDR), blocked on purpose",
     "harmless, nothing to do"),
    (r"mask(-h2)?\.icloud\.com$|mask-api\.icloud\.com$", "iCloud Private Relay, which Pi-hole blocks so it can keep filtering",
     "switch off Private Relay for this Wi-Fi on the iPhone or Mac, or ignore it"),
    (r"logs\.netflix\.com$|nrdp", "the Netflix app sending its logs", "harmless, the app works without it"),
    (r"telemetry|metrics|analytics|stats\.|tracking|events\.|collector|beacon|log(s|ging)?\.", "telemetry or usage reporting",
     "look for an analytics or usage data switch in that device or app"),
    (r"doubleclick|googlesyndication|googleads|adservice|ads\.|adnxs|amazon-adsystem", "ads inside an app, a smart TV or a game",
     "harmless, the ad stays blank"),
    (r"xp\.apple\.com$|iadsdk\.apple\.com$", "Apple usage reporting", "turn off Share Analytics in the device's privacy settings"),
    (r"ugnas|ugreen", "the UGREEN NAS cloud service", "turn off UGREENlink in UGOS if you do not use remote access"),
]
GENERIC = ("an app keeps retrying an address that is blocked", "find which app it is and switch off its reporting, or allow the name if something stops working")


def explain(domain):
    for pat, cause, fix in CAUSES:
        if re.search(pat, domain, re.I):
            return cause, fix
    return GENERIC


def _open(path):
    try:
        con = sqlite3.connect(f"file:{path}?mode=ro", uri=True, timeout=10)
        con.execute("select 1 from query_storage limit 1").fetchone()
    except sqlite3.OperationalError:
        con = sqlite3.connect(f"file:{path}?mode=ro&immutable=1", uri=True, timeout=10)
    return con


def _names(con):
    names = {}
    try:
        for ip, n in con.execute("select ip, name from network_addresses where name is not null and name != ''"):
            names[ip] = n
    except sqlite3.Error:
        pass
    return names


def noisy(path, frm, to):
    days = max((to - frm) / 86400, 1 / 24)
    need = max(30, int(200 * days))
    con = _open(path)
    try:
        inb = ",".join(map(str, BLOCKED))
        names = _names(con)
        out = []
        for ip, dom, c in con.execute(
                f"select client, domain, count(*) c from queries where timestamp >= ? and timestamp < ? and status in ({inb}) "
                "group by client, domain having c >= ? order by c desc limit 20", (frm, to, need)):
            cause, fix = explain(dom)
            out.append({"kind": "blocked", "ip": ip, "name": names.get(ip, ip), "domain": dom, "count": c,
                        "per_day": round(c / days), "cause": cause, "fix": fix})
        for ip, n, c in con.execute(
                "select client, count(distinct domain) n, count(*) c from queries where timestamp >= ? and timestamp < ? "
                "and domain like '%.in-addr.arpa' group by client having n >= 50 order by c desc limit 5", (frm, to)):
            out.append({"kind": "scan", "ip": ip, "name": names.get(ip, ip), "domain": f"{n} addresses looked up by name",
                        "count": c, "per_day": round(c / days),
                        "cause": "a network scanner sweeping every address, for example Home Assistant's Nmap Tracker",
                        "fix": "narrow the scan to the devices you track, or add -n to nmap's options so it skips the names"})
        return {"need": need, "items": out}
    finally:
        con.close()


def device(path, ip, frm, to):
    con = _open(path)
    try:
        inb = ",".join(map(str, BLOCKED))
        total, blocked = con.execute(f"select count(*), sum(status in ({inb})) from queries where client = ? and timestamp >= ? and timestamp < ?",
                                     (ip, frm, to)).fetchone()
        rows = con.execute(f"select domain, count(*) c, sum(status in ({inb})) b from queries where client = ? and timestamp >= ? "
                           "and timestamp < ? group by domain order by c desc limit 25", (ip, frm, to)).fetchall()
        return {"ip": ip, "name": _names(con).get(ip, ip), "total": total or 0, "blocked": blocked or 0,
                "domains": [{"domain": d, "count": c, "blocked": b or 0} for d, c, b in rows]}
    finally:
        con.close()
DPW_WATCH
cat > /usr/local/lib/dnspairwatch/dpw_backup.py <<'DPW_BACKUP'
#!/usr/bin/env python3
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
# Copies each configuration backup to several places at once and checks that every copy arrived intact:
# a folder on this Pi (a second disk or a USB stick), a NAS share over SMB, any machine over rsync and ssh,
# and cloud storage through rclone (SharePoint, OneDrive, Google Drive, Dropbox, S3 and many more).
# The web service only edits the list of destinations. This file runs as root, from the nightly backup
# and from the dashboard's Back up now and Test buttons, and never passes a value through a shell.
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time

BASE = os.environ.get("DPW_BASE") or "/var/lib/dnspairwatch"
TARGETS = os.path.join(BASE, "conf", "backup_targets.json")
STATUS = os.path.join(BASE, "www", "backup_dest.json")
SSHKEY = os.path.join(BASE, "ssh", "id_ed25519")
SECRET = "********"
TYPES = ("local", "smb", "rsync", "rclone")
LOCAL_ROOTS = ("/mnt/", "/media/", "/srv/", "/home/", "/var/backups/")
PATTERN = re.compile(r"pi-hole_[\w.-]+_teleporter_[\w.-]+\.zip(\.enc)?$")
SAFE_PATH = r"[A-Za-z0-9._ /-]{1,200}"


def _load(path, default):
    try:
        with open(path) as f:
            return json.load(f)
    except (OSError, ValueError):
        return json.loads(json.dumps(default))


def _save(path, obj, mode=0o600):
    tmp = path + ".tmp"
    with open(tmp, "w") as f:
        json.dump(obj, f, indent=1)
    os.chmod(tmp, mode)
    os.replace(tmp, path)


# ---- the list of destinations, checked strictly because root acts on it later

def load_targets():
    return _load(TARGETS, {"targets": []})


def masked(t):
    t = json.loads(json.dumps(t))
    for d in t["targets"]:
        for k in ("password", "passphrase"):
            if d.get(k):
                d[k] = SECRET
    return t


def _f(v, pat, what, most=200, empty=False):
    if not isinstance(v, str) or len(v) > most:
        raise ValueError(f"{what} is too long")
    v = v.strip()
    if not v and empty:
        return ""
    if not re.fullmatch(pat, v):
        raise ValueError(f"{what} has characters that are not allowed")
    return v


def clean_targets(new):
    if not isinstance(new, dict) or not isinstance(new.get("targets"), list) or len(new["targets"]) > 6:
        raise ValueError("there can be at most six destinations")
    old = {d.get("id"): d for d in load_targets()["targets"]}
    out = []
    for n, d in enumerate(new["targets"], 1):
        if not isinstance(d, dict) or d.get("type") not in TYPES:
            raise ValueError(f"destination {n} needs a type: local, smb, rsync or rclone")
        did = d.get("id") if isinstance(d.get("id"), str) and re.fullmatch(r"[a-z0-9]{8}", d.get("id", "")) else os.urandom(4).hex()
        o = {"id": did, "type": d["type"], "on": bool(d.get("on", True)),
             "name": _f(d.get("name", "") or d["type"], r"[^<>\"'`\x00-\x1f]{1,40}", f"the name of destination {n}", 40),
             "keep": max(1, min(365, int(d.get("keep", 30) or 30))), "encrypt": bool(d.get("encrypt"))}
        if d["type"] == "local":
            p = _f(d.get("path", ""), SAFE_PATH, "the folder")
            if not p.startswith(LOCAL_ROOTS) or ".." in p.split("/"):
                raise ValueError("a folder on this Pi must be under /mnt, /media, /srv, /home or /var/backups")
            o["path"] = p.rstrip("/")
        elif d["type"] == "smb":
            o["host"] = _f(d.get("host", ""), r"[A-Za-z0-9.-]{1,100}", "the NAS address")
            o["share"] = _f(d.get("share", ""), r"[A-Za-z0-9._ $-]{1,80}", "the share")
            o["path"] = _f(d.get("path", ""), r"[A-Za-z0-9._ /-]{0,200}", "the folder in the share", empty=True).strip("/")
            o["user"] = _f(d.get("user", ""), r"[A-Za-z0-9._@\\-]{1,80}", "the NAS user")
            o["password"] = d.get("password", "")
        elif d["type"] == "rsync":
            o["user"] = _f(d.get("user", ""), r"[a-z_][a-z0-9_.-]{0,31}", "the ssh user")
            o["host"] = _f(d.get("host", ""), r"[A-Za-z0-9.-]{1,100}", "the machine")
            o["path"] = _f(d.get("path", ""), r"/" + SAFE_PATH[1:], "the folder on that machine")
            o["port"] = max(1, min(65535, int(d.get("port", 22) or 22)))
        else:
            o["remote"] = _f(d.get("remote", ""), r"[A-Za-z0-9_-]{1,60}", "the rclone remote")
            o["path"] = _f(d.get("path", ""), r"[A-Za-z0-9._ /-]{0,200}", "the folder in the cloud", empty=True).strip("/")
        for k in ("password", "passphrase"):
            if k == "password" and d["type"] != "smb":
                continue
            v = d.get(k, "")
            if v == SECRET:
                v = old.get(did, {}).get(k, "")
            if not isinstance(v, str) or len(v) > 200:
                raise ValueError(f"the {k} of destination {n} is too long")
            o[k] = v
        if o["encrypt"] and len(o.get("passphrase", "")) < 12:
            raise ValueError(f"destination {n} encrypts, so it needs a passphrase of at least 12 characters")
        out.append(o)
    return {"targets": out}


def save_targets(t):
    _save(TARGETS, t)


# ---- the copy and its check, one function per kind of destination

def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for b in iter(lambda: f.read(1 << 20), b""):
            h.update(b)
    return h.hexdigest()


def run(cmd, **kw):
    r = subprocess.run(cmd, capture_output=True, text=True, timeout=kw.pop("timeout", 600), **kw)
    if r.returncode != 0:
        raise RuntimeError(((r.stderr or r.stdout).strip().splitlines() or [f"{cmd[0]} failed"])[-1][:200])
    return r.stdout


def _prune(names, keep):
    """The newest `keep` backups of each Pi stay, so two Pis can share one folder. Test files always go."""
    groups = {}
    for n in names:
        if PATTERN.search(n):
            groups.setdefault(n.split("_teleporter_")[0], []).append(n)
    old = []
    for host, files in groups.items():
        files.sort(reverse=True)
        old += files if host.endswith("_dpwtest") else files[keep:]
    return old


def to_local(d, src, name):
    os.makedirs(d["path"], exist_ok=True)
    dst = os.path.join(d["path"], name)
    shutil.copyfile(src, dst + ".part")
    os.replace(dst + ".part", dst)
    if sha256(dst) != sha256(src):
        raise RuntimeError("the copy differs from the original")
    for old in _prune(os.listdir(d["path"]), d["keep"]):
        os.remove(os.path.join(d["path"], old))
    return "checksum matches"


def _smb(d, cmds):
    if not shutil.which("smbclient"):
        raise RuntimeError("smbclient is missing, install it with: sudo apt install smbclient")
    with tempfile.NamedTemporaryFile("w", delete=False) as a:
        a.write(f"username = {d['user']}\npassword = {d['password']}\n")
    os.chmod(a.name, 0o600)
    try:
        return run(["smbclient", f"//{d['host']}/{d['share']}", "-A", a.name, "-m", "SMB3", "-c", cmds], timeout=300)
    finally:
        os.remove(a.name)


def to_smb(d, src, name):
    folder = d["path"]
    mk = ""
    acc = ""
    for part in [p for p in folder.split("/") if p]:
        acc = f"{acc}/{part}" if acc else part
        mk += f'mkdir "{acc}"; '
    cd = f'cd "{folder}"; ' if folder else ""
    # smbclient keeps going after a mkdir that already exists, so the folders are made each time
    _smb(d, f'{mk}{cd}lcd "{os.path.dirname(src)}"; put "{os.path.basename(src)}" "{name}"')
    back = tempfile.mkdtemp()
    try:
        _smb(d, f'{cd}lcd "{back}"; get "{name}"')
        if sha256(os.path.join(back, name)) != sha256(src):
            raise RuntimeError("the copy on the NAS differs from the original")
    finally:
        shutil.rmtree(back, ignore_errors=True)
    listing = _smb(d, f"{cd}ls")
    names = re.findall(r"^\s+(\S+\.zip(?:\.enc)?)\s", listing, re.M)
    for old in _prune(names, d["keep"]):
        _smb(d, f'{cd}del "{old}"')
    return "checksum matches"


def _ssh(d):
    return ["ssh", "-i", SSHKEY, "-p", str(d["port"]), "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=accept-new",
            "-o", f"UserKnownHostsFile={os.path.join(BASE, 'ssh', 'known_hosts')}", "-o", "ConnectTimeout=15"]


def to_rsync(d, src, name):
    if not shutil.which("rsync"):
        raise RuntimeError("rsync is missing, install it with: sudo apt install rsync")
    ensure_key()
    target = f"{d['user']}@{d['host']}"
    run(_ssh(d) + [target, "mkdir", "-p", "--", d["path"]], timeout=60)
    run(["rsync", "-t", "--checksum", "-e", " ".join(_ssh(d)), src, f"{target}:{d['path']}/{name}"], timeout=600)
    remote = run(_ssh(d) + [target, "sha256sum", "--", f"{d['path']}/{name}"], timeout=60).split()[0]
    if remote != sha256(src):
        raise RuntimeError("the copy on that machine differs from the original")
    names = run(_ssh(d) + [target, "ls", "-1", "--", d["path"]], timeout=60).split()
    old = _prune(names, d["keep"])
    if old:
        run(_ssh(d) + [target, "rm", "-f", "--"] + [f"{d['path']}/{n}" for n in old], timeout=60)
    return "checksum matches"


def to_rclone(d, src, name):
    if not shutil.which("rclone"):
        raise RuntimeError("rclone is missing, the Help page shows how to install and connect it")
    where = f"{d['remote']}:{d['path']}" if d["path"] else f"{d['remote']}:"
    run(["rclone", "copyto", src, f"{where}/{name}", "--retries", "3"], timeout=900)
    # many cloud services report a hash, rclone compares it, and falls back to the size where none is offered
    run(["rclone", "check", os.path.dirname(src), where, "--one-way", "--include", name], timeout=300)
    names = run(["rclone", "lsf", where, "--files-only"], timeout=120).split()
    for old in _prune(names, d["keep"]):
        run(["rclone", "deletefile", f"{where}/{old}"], timeout=120)
    return "checked by rclone"


SENDERS = {"local": to_local, "smb": to_smb, "rsync": to_rsync, "rclone": to_rclone}


def ensure_key():
    os.makedirs(os.path.dirname(SSHKEY), mode=0o700, exist_ok=True)
    if not os.path.exists(SSHKEY):
        run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", "dns-pair-watch backup " + os.uname().nodename, "-f", SSHKEY])
    return open(SSHKEY + ".pub").read().strip()


def encrypt(src, passphrase, workdir):
    out = os.path.join(workdir, os.path.basename(src) + ".enc")
    run(["openssl", "enc", "-aes-256-cbc", "-pbkdf2", "-iter", "200000", "-salt", "-in", src, "-out", out, "-pass", "stdin"],
        input=passphrase + "\n")
    return out


def push(src, only=None, audit=None, who=""):
    """Copies one backup to every destination that is on, or to one destination for a test.
    Returns the status of each destination and writes it where the dashboard shows it."""
    t = load_targets()
    status = _load(STATUS, {})
    results = {}
    for d in t["targets"]:
        if only and d["id"] != only:
            continue
        if not d["on"] and not only:
            continue
        work = tempfile.mkdtemp()
        try:
            f = encrypt(src, d["passphrase"], work) if d.get("encrypt") else src
            note = SENDERS[d["type"]](d, f, os.path.basename(f))
            r = {"ok": True, "when": int(time.time()), "file": os.path.basename(f), "note": note + (", encrypted" if d.get("encrypt") else "")}
        except Exception as e:
            r = {"ok": False, "when": int(time.time()), "error": str(e)[:200] or type(e).__name__}
        finally:
            shutil.rmtree(work, ignore_errors=True)
        r.update(name=d["name"], type=d["type"])
        if only:
            r["test"] = True
        prev = status.get(d["id"], {})
        if r["ok"]:
            r["last_ok"] = r["when"]
        elif prev.get("last_ok"):
            r["last_ok"] = prev["last_ok"]
        status[d["id"]] = r
        results[d["id"]] = r
        if audit:
            audit("backup.copy" if not only else "backup.test", "ok" if r["ok"] else "failed", who, "",
                  r.get("note") or r.get("error", ""), d["name"])
    status = {k: v for k, v in status.items() if k in {d["id"] for d in t["targets"]}}
    _save(STATUS, status, 0o644)
    return results


def main(argv):
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    try:
        import dpw_sec
        audit = dpw_sec.audit
    except ImportError:
        audit = None
    if len(argv) == 3 and argv[1] == "push":
        res = push(argv[2], audit=audit, who="nightly" if os.environ.get("DPW_NIGHTLY") else os.environ.get("DPW_USER", ""))
        bad = [r["name"] for r in res.values() if not r["ok"]]
        print(f"copied to {len(res) - len(bad)} of {len(res)} destinations" + (", failed: " + ", ".join(bad) if bad else ""))
        return 1 if bad else 0
    if len(argv) == 3 and argv[1] == "test":
        work = tempfile.mkdtemp()
        try:
            name = os.path.join(work, time.strftime("pi-hole_dpwtest_teleporter_%Y-%m-%d_%H-%M-%S.zip"))
            with open(name, "wb") as f:
                f.write(b"DNS Pair Watch test file, safe to delete.\n")
            res = push(name, only=argv[2], audit=audit, who=os.environ.get("DPW_USER", ""))
        finally:
            shutil.rmtree(work, ignore_errors=True)
        r = next(iter(res.values()), {"ok": False, "error": "no such destination"})
        print(("works: " + r.get("note", "")) if r["ok"] else ("failed: " + r.get("error", "")))
        return 0 if r["ok"] else 1
    if len(argv) == 2 and argv[1] == "key":
        print(ensure_key())
        return 0
    print("usage: dpw_backup.py push FILE | test DESTINATION_ID | key")
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
DPW_BACKUP
cat > /usr/local/lib/dnspairwatch/dpw_qr.py <<'DPW_QR'
#!/usr/bin/env python3
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
# A small QR code maker (byte mode, error correction level M, versions 1 to 10), enough for the
# otpauth link an authenticator app scans. Drawn on the Pi, so the page loads nothing from elsewhere.

# per version: error correction codewords per block, then (blocks, data codewords) groups, for level M
EC_M = {1: (10, [(1, 16)]), 2: (16, [(1, 28)]), 3: (26, [(1, 44)]), 4: (18, [(2, 32)]), 5: (24, [(2, 43)]),
        6: (16, [(4, 27)]), 7: (18, [(4, 31)]), 8: (22, [(2, 38), (2, 39)]), 9: (22, [(3, 36), (2, 37)]),
        10: (26, [(4, 43), (1, 44)])}
ALIGN = {1: [], 2: [6, 18], 3: [6, 22], 4: [6, 26], 5: [6, 30], 6: [6, 34], 7: [6, 22, 38], 8: [6, 24, 42],
         9: [6, 26, 46], 10: [6, 28, 50]}

# arithmetic in GF(256) with the polynomial QR codes use
EXP, LOG = [0] * 512, [0] * 256
_x = 1
for _i in range(255):
    EXP[_i], LOG[_x] = _x, _i
    _x <<= 1
    if _x & 0x100:
        _x ^= 0x11D
for _i in range(255, 512):
    EXP[_i] = EXP[_i - 255]


def _mul(a, b):
    return 0 if a == 0 or b == 0 else EXP[LOG[a] + LOG[b]]


def _rs(data, n):
    gen = [1]
    for i in range(n):
        gen = [a ^ _mul(b, EXP[i]) for a, b in zip(gen + [0], [0] + gen)]
    rem = [0] * n
    for d in data:
        f = d ^ rem[0]
        rem = rem[1:] + [0]
        for i in range(n):
            rem[i] ^= _mul(gen[i + 1], f)
    return rem


def _codewords(data):
    for v in range(1, 11):
        ec, groups = EC_M[v]
        cap = sum(b * d for b, d in groups)
        bits = 4 + (8 if v < 10 else 16) + 8 * len(data)
        if bits <= cap * 8:
            break
    else:
        raise ValueError("too long for a small QR code")
    bb = []

    def put(val, n):
        bb.extend((val >> i) & 1 for i in range(n - 1, -1, -1))
    put(4, 4)
    put(len(data), 8 if v < 10 else 16)
    for byte in data:
        put(byte, 8)
    put(0, min(4, cap * 8 - len(bb)))
    bb += [0] * (-len(bb) % 8)
    pad = 0
    while len(bb) < cap * 8:
        put((0xEC, 0x11)[pad], 8)
        pad ^= 1
    words = [int("".join(map(str, bb[i:i + 8])), 2) for i in range(0, len(bb), 8)]
    blocks, k = [], 0
    for b, d in groups:
        for _ in range(b):
            blocks.append(words[k:k + d])
            k += d
    ecs = [_rs(bl, ec) for bl in blocks]
    out = []
    for i in range(max(len(bl) for bl in blocks)):
        out += [bl[i] for bl in blocks if i < len(bl)]
    for i in range(ec):
        out += [e[i] for e in ecs]
    return v, out


def _bch(value, poly, bits):
    v = value << bits
    while v.bit_length() > bits:
        v ^= poly << (v.bit_length() - poly.bit_length())
    return v


MASKS = [lambda r, c: (r + c) % 2 == 0, lambda r, c: r % 2 == 0, lambda r, c: c % 3 == 0, lambda r, c: (r + c) % 3 == 0,
         lambda r, c: (r // 2 + c // 3) % 2 == 0, lambda r, c: (r * c) % 2 + (r * c) % 3 == 0,
         lambda r, c: ((r * c) % 2 + (r * c) % 3) % 2 == 0, lambda r, c: ((r + c) % 2 + (r * c) % 3) % 2 == 0]


def _matrix(v, words, mask):
    n = 17 + 4 * v
    m = [[0] * n for _ in range(n)]
    fn = [[False] * n for _ in range(n)]

    def setf(r, c, val):
        if 0 <= r < n and 0 <= c < n:
            m[r][c], fn[r][c] = 1 if val else 0, True
    for i in range(n):
        setf(6, i, i % 2 == 0)
        setf(i, 6, i % 2 == 0)
    for (fr, fc) in ((0, 0), (0, n - 7), (n - 7, 0)):
        for dr in range(-1, 8):
            for dc in range(-1, 8):
                d = max(abs(dr - 3), abs(dc - 3))
                setf(fr + dr, fc + dc, d != 2 and d != 4)
    pos = ALIGN[v]
    for r in pos:
        for c in pos:
            if (r, c) in ((6, 6), (6, pos[-1]), (pos[-1], 6)):
                continue
            for dr in range(-2, 3):
                for dc in range(-2, 3):
                    setf(r + dr, c + dc, max(abs(dr), abs(dc)) != 1)
    # format information, level M is 00
    fmt = ((0 << 3 | mask) << 10 | _bch(0 << 3 | mask, 0x537, 10)) ^ 0x5412
    bit = lambda i: (fmt >> i) & 1
    for i in range(6):
        setf(i, 8, bit(i))
    setf(7, 8, bit(6))
    setf(8, 8, bit(7))
    setf(8, 7, bit(8))
    for i in range(9, 15):
        setf(8, 14 - i, bit(i))
    for i in range(8):
        setf(8, n - 1 - i, bit(i))
    for i in range(8, 15):
        setf(n - 15 + i, 8, bit(i))
    setf(n - 8, 8, 1)
    if v >= 7:
        vi = v << 12 | _bch(v, 0x1F25, 12)
        for i in range(18):
            b = (vi >> i) & 1
            setf(n - 11 + i % 3, i // 3, b)
            setf(i // 3, n - 11 + i % 3, b)
    bits = [(w >> (7 - j)) & 1 for w in words for j in range(8)]
    k = 0
    right = n - 1
    while right >= 1:
        if right == 6:
            right = 5
        for vert in range(n):
            for j in range(2):
                c = right - j
                up = ((right + 1) & 2) == 0
                r = n - 1 - vert if up else vert
                if not fn[r][c]:
                    val = bits[k] if k < len(bits) else 0
                    k += 1
                    m[r][c] = val ^ (1 if MASKS[mask](r, c) else 0)
        right -= 2
    return m


def _penalty(m):
    n, p = len(m), 0
    for grid in (m, [list(x) for x in zip(*m)]):
        for row in grid:
            run, last = 0, None
            for x in row:
                run = run + 1 if x == last else 1
                last = x
                if run == 5:
                    p += 3
                elif run > 5:
                    p += 1
    for r in range(n - 1):
        for c in range(n - 1):
            if m[r][c] == m[r + 1][c] == m[r][c + 1] == m[r + 1][c + 1]:
                p += 3
    dark = sum(map(sum, m)) * 100 // (n * n)
    return p + abs(dark - 50) // 5 * 10


def qr_matrix(text):
    v, words = _codewords(text.encode())
    return min((_matrix(v, words, k) for k in range(8)), key=_penalty)


def qr_svg(text, scale=6, border=4):
    m = qr_matrix(text)
    n = len(m)
    size = (n + 2 * border) * scale
    rects = "".join(f'<rect x="{(c + border) * scale}" y="{(r + border) * scale}" width="{scale}" height="{scale}"/>'
                    for r in range(n) for c in range(n) if m[r][c])
    return (f'<svg xmlns="http://www.w3.org/2000/svg" width="{size}" height="{size}" viewBox="0 0 {size} {size}">'
            f'<rect width="100%" height="100%" fill="#fff"/><g fill="#000">{rects}</g></svg>')
DPW_QR
cat > /usr/local/lib/dnspairwatch/dpw_pdf.py <<'DPW_PDF'
#!/usr/bin/env python3
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
# A small PDF writer for the availability report: A4 pages, headings, wrapped text and tables,
# in the PDF standard fonts, so nothing has to be installed on the Pi.
import time

W, H, M = 595.28, 841.89, 50
WIDTHS = {}
# average Helvetica widths per character class, close enough to wrap text and fit table cells
for ch in "il.,:;|!'`":
    WIDTHS[ch] = 0.28
for ch in "fjrt()[]-/ ":
    WIDTHS[ch] = 0.33
for ch in "mwMW%@":
    WIDTHS[ch] = 0.85
for ch in "ABCDEFGHKNOPQRSUVXYZ&":
    WIDTHS[ch] = 0.68


def tw(text, size, bold=False):
    return sum(WIDTHS.get(c, 0.56) for c in text) * size * (1.05 if bold else 1)


def _esc(t):
    return t.encode("cp1252", "replace").replace(b"\\", b"\\\\").replace(b"(", b"\\(").replace(b")", b"\\)")


class Pdf:
    def __init__(self, title, subtitle=""):
        self.title, self.subtitle = title, subtitle
        self.pages, self.ops, self.y = [], [], 0
        self.new_page()

    def new_page(self):
        if self.ops:
            self.pages.append(self.ops)
        self.ops, self.y = [], H - M
        self.text(M, H - 30, self.title, 8, gray=0.45)
        self.y -= 6

    def text(self, x, y, t, size, bold=False, gray=0.0):
        self.ops.append(b"BT /%s %d Tf %.2f g %.2f %.2f Td (" % (b"F2" if bold else b"F1", size, gray, x, y) + _esc(t) + b") Tj ET")

    def line(self, x1, y1, x2, y2, gray=0.8, width=0.6):
        self.ops.append(b"%.2f G %.2f w %.2f %.2f m %.2f %.2f l S" % (gray, width, x1, y1, x2, y2))

    def box(self, x, y, w, h, gray):
        self.ops.append(b"%.2f g %.2f %.2f %.2f %.2f re f" % (gray, x, y, w, h))

    def need(self, h):
        if self.y - h < M + 20:
            self.new_page()

    def wrap(self, t, size, width, bold=False):
        lines, cur = [], ""
        for word in str(t).split():
            trial = (cur + " " + word).strip()
            if tw(trial, size, bold) <= width or not cur:
                cur = trial
            else:
                lines.append(cur)
                cur = word
        return lines + ([cur] if cur else [""])

    def h1(self, t):
        self.need(40)
        self.text(M, self.y - 20, t, 18, True)
        self.y -= 32

    def h2(self, t):
        self.need(34)
        self.y -= 8
        self.text(M, self.y - 13, t, 12, True)
        self.y -= 20

    def p(self, t, size=10, gray=0.0):
        for ln in self.wrap(t, size, W - 2 * M):
            self.need(size + 4)
            self.text(M, self.y - size, ln, size, gray=gray)
            self.y -= size + 4
        self.y -= 4

    def kv(self, rows, size=10):
        for k, v in rows:
            lines = self.wrap(v, size, W - 2 * M - 190)
            self.need((size + 4) * len(lines))
            self.text(M, self.y - size, k, size, gray=0.35)
            for ln in lines:
                self.text(M + 190, self.y - size, ln, size)
                self.y -= size + 4
        self.y -= 4

    def table(self, head, rows, widths, size=8.5):
        total = W - 2 * M
        ws = [total * w / sum(widths) for w in widths]

        def row(cells, bold, shade):
            wrapped = [self.wrap(c, size, ws[i] - 8, bold) for i, c in enumerate(cells)]
            h = max(len(w) for w in wrapped) * (size + 3) + 6
            if self.y - h < M + 20:
                self.new_page()
                if not bold:
                    row(head, True, 0.92)
            if shade is not None:
                self.box(M, self.y - h, total, h, shade)
            x = M
            for i, lines in enumerate(wrapped):
                yy = self.y - 3 - size
                for ln in lines:
                    self.text(x + 4, yy, ln, size, bold)
                    yy -= size + 3
                x += ws[i]
            self.line(M, self.y - h, M + total, self.y - h)
            self.y -= h
        row(head, True, 0.92)
        for n, r in enumerate(rows):
            row([str(c) for c in r], False, None)
        self.y -= 8

    def render(self, footer=""):
        self.pages.append(self.ops)
        n = len(self.pages)
        objs = [b"<< /Type /Catalog /Pages 2 0 R >>", None,
                b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>",
                b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold /Encoding /WinAnsiEncoding >>"]
        kids = []
        for i, ops in enumerate(self.pages, 1):
            foot = [b"BT /F1 7 Tf 0.45 g %.2f %.2f Td (" % (M, 28) + _esc(footer) + b") Tj ET",
                    b"BT /F1 7 Tf 0.45 g %.2f %.2f Td (" % (W - M - 40, 28) + _esc(f"Page {i} of {n}") + b") Tj ET"]
            stream = b"\n".join(ops + foot)
            objs.append(b"<< /Length %d >>\nstream\n" % len(stream) + stream + b"\nendstream")
            content = len(objs)
            objs.append(b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 %.2f %.2f] /Contents %d 0 R "
                        b"/Resources << /Font << /F1 3 0 R /F2 4 0 R >> >> >>" % (W, H, content))
            kids.append(len(objs))
        objs[1] = b"<< /Type /Pages /Kids [" + b" ".join(b"%d 0 R" % k for k in kids) + b"] /Count %d >>" % n
        info = (b"<< /Title (" + _esc(self.title) + b") /Producer (DNS Pair Watch) /CreationDate (D:" +
                time.strftime("%Y%m%d%H%M%S").encode() + b") >>")
        objs.append(info)
        out, offs = b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n", []
        for i, o in enumerate(objs, 1):
            offs.append(len(out))
            out += b"%d 0 obj\n" % i + o + b"\nendobj\n"
        xref = len(out)
        out += b"xref\n0 %d\n0000000000 65535 f \n" % (len(objs) + 1) + b"".join(b"%010d 00000 n \n" % o for o in offs)
        out += b"trailer\n<< /Size %d /Root 1 0 R /Info %d 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (len(objs) + 1, len(objs), xref)
        return out
DPW_PDF
cat > /usr/local/lib/dnspairwatch/dpw_report.py <<'DPW_REPORT'
#!/usr/bin/env python3
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
# The monthly availability report for the pair: DNS availability, outages and the time to recover,
# failovers of the shared address, failover drills and every maintenance task, as JSON and as a PDF.
import calendar
import datetime
import hashlib
import json
import time

SLOT = 120  # the readings are taken every 2 minutes


def month_range(month):
    y, m = (int(x) for x in month.split("-"))
    start = int(datetime.datetime(y, m, 1).timestamp())
    end = int(datetime.datetime(y + (m == 12), m % 12 + 1, 1).timestamp())
    return start, end


def _site_state(s, members):
    """For one slot and one site: True when a Pi of the site answered, False when every Pi that reported could
    not answer, None when none of them reported."""
    vals = [s[i] for i in members if s[i] is not None]
    return None if not vals else any(vals)


def build(month, pis, rows, drills, audits, chains, shared_ip, who, sites=None):
    """pis: names. rows: per Pi a list of (ts, dns_ok, vip). drills, audits: per Pi lists. chains: per Pi verify result.
    sites: per Pi the name of its site. A slot counts as up when every site that reported had a Pi answering."""
    start, end = month_range(month)
    upto = min(end, int(time.time()))
    sites = sites or ["Home"] * len(pis)
    names = list(dict.fromkeys(sites))
    members = {n: [i for i, x in enumerate(sites) if x == n] for n in names}
    slots = {}
    for i, rs in enumerate(rows):
        for ts, ok, vip in rs:
            if start <= ts < upto and ok is not None:
                s = slots.setdefault(int((ts - start) // SLOT), [None] * len(pis))
                s[i] = bool(ok) or bool(s[i])
    total = max(0, (upto - start) // SLOT)
    state = {k: [_site_state(s, members[n]) for n in names] for k, s in slots.items()}
    up = sum(1 for v in state.values() if any(x is not None for x in v) and all(x is not False for x in v))
    down_slots = sorted(k for k, v in state.items() if any(x is False for x in v))
    measured = up + len(down_slots)
    per_site = []
    for n_, n in enumerate(names):
        u = sum(1 for v in state.values() if v[n_] is True)
        d = sum(1 for v in state.values() if v[n_] is False)
        per_site.append({"name": n, "pis": [pis[i] for i in members[n]], "up": u, "down": d,
                         "pct": round(100 * u / (u + d), 4) if u + d else None})
    outages, cur = [], None
    for k in down_slots:
        if cur and k == cur[1] + 1:
            cur[1] = k
        else:
            if cur:
                outages.append(cur)
            cur = [k, k]
    if cur:
        outages.append(cur)
    out = [{"start": start + a * SLOT, "end": start + (b + 1) * SLOT, "minutes": (b - a + 1) * SLOT // 60} for a, b in outages]
    per_pi = []
    for i, rs in enumerate(rows):
        r = [(ts, ok) for ts, ok, _ in rs if start <= ts < upto and ok is not None]
        per_pi.append({"name": pis[i], "samples": len(r), "ok": sum(1 for _, ok in r if ok),
                       "pct": round(100 * sum(1 for _, ok in r if ok) / len(r), 3) if r else None})
    moves = []
    for i, rs in enumerate(rows):
        prev = None
        for ts, ok, vip in sorted(rs):
            if start <= ts < upto and vip is not None:
                if prev == 0 and vip == 1:
                    moves.append({"when": ts, "to": pis[i]})
                prev = vip
    moves.sort(key=lambda m: m["when"])
    dr = sorted([dict(d, pi=pis[i]) for i, ds in enumerate(drills) for d in ds if start <= d.get("when", 0) < end], key=lambda d: d["when"])
    tasks = sorted([dict(e, pi=pis[i]) for i, es in enumerate(audits) for e in es
                    if start <= e.get("ts", 0) < end and e.get("event") in ("task.result", "config.save", "user.set", "user.delete",
                                                                           "cert.make", "cert.renew", "install", "mfa.on", "mfa.off",
                                                                           "backup.targets", "alerts.save")],
                   key=lambda e: e["ts"])
    mins = sum(o["minutes"] for o in out)
    hand = [d["handover_ms"] for d in dr if d.get("ok") and d.get("handover_ms")]
    rep = {
        "month": month, "pis": pis, "shared_ip": shared_ip, "from": start, "to": upto, "complete": upto >= end,
        "slots": total, "measured": measured, "up": up, "availability": round(100 * up / measured, 4) if measured else None,
        "coverage": min(100.0, round(100 * measured / total, 2)) if total else None, "downtime_min": mins, "outages": out,
        "longest_min": max((o["minutes"] for o in out), default=0),
        "mttr_min": round(mins / len(out), 1) if out else 0, "per_pi": per_pi, "per_site": per_site, "failovers": moves, "drills": dr,
        "drill_avg_s": round(sum(hand) / len(hand) / 1000, 1) if hand else None, "tasks": tasks, "chains": chains,
        "generated": int(time.time()), "by": who,
    }
    rep["sha256"] = hashlib.sha256(json.dumps({k: v for k, v in rep.items() if k not in ("generated", "by")}, sort_keys=True).encode()).hexdigest()
    return rep


def _t(ts):
    return time.strftime("%d %b %Y %H:%M", time.localtime(ts))


def pdf(rep):
    from dpw_pdf import Pdf
    y, m = (int(x) for x in rep["month"].split("-"))
    title = f"DNS availability report, {calendar.month_name[m]} {y}"
    d = Pdf("DNS Pair Watch for Pi-hole", title)
    d.h1(title)
    who = ", ".join(rep["pis"][:-1]) + " and " + rep["pis"][-1] if len(rep["pis"]) > 1 else rep["pis"][0]
    multi = len(rep.get("per_site") or []) > 1
    d.p(f"The DNS service of {who}" + (f" at {len(rep['per_site'])} sites" if multi else "")
        + (f", reached on the shared address{'es' if ', ' in rep['shared_ip'] else ''} {rep['shared_ip']}" if rep["shared_ip"] else "")
        + f". Period {_t(rep['from'])} to {_t(rep['to'])}" + ("" if rep["complete"] else ", the month is not over yet") + ".", 10, 0.25)
    d.h2("Summary")
    av = rep["availability"]
    d.kv([("DNS availability", f"{av:.3f}%" if av is not None else "not measured"),
          ("Downtime", f"{rep['downtime_min']} minutes in {len(rep['outages'])} outage" + ("" if len(rep["outages"]) == 1 else "s")),
          ("Longest outage", f"{rep['longest_min']} minutes"),
          ("Mean time to recover", f"{rep['mttr_min']} minutes" if rep["outages"] else "no outage"),
          ("Failovers of the shared address", str(len(rep["failovers"]))),
          ("Failover drills", f"{len(rep['drills'])}" + (f", handover on average in {rep['drill_avg_s']} s" if rep["drill_avg_s"] is not None else "")),
          ("Maintenance and changes", str(len(rep["tasks"]))),
          ("Measured", f"{rep['coverage']}% of the period" if rep["coverage"] is not None else "nothing")])
    d.h2("How it is measured")
    d.p("Each Pi asks itself a fresh DNS question every 2 minutes and records whether it was answered. The service counts as up in a "
        "2 minute slot when at least one Pi answered, because the network can always use the other one. A slot counts as down when every "
        "Pi that reported in that slot could not answer. Slots without any reading are left out of the availability and shown as coverage."
        + (" With more than one site, a slot counts as up only when every site that reported had a Pi answering." if multi else ""), 9, 0.25)
    if multi:
        d.h2("Per site")
        d.table(["Site", "Pis", "Availability"], [[x["name"], ", ".join(x["pis"]), f"{x['pct']:.3f}%" if x["pct"] is not None else "no data"]
                                                 for x in rep["per_site"]], [2, 5, 2])
    d.h2("Per Pi")
    d.table(["Pi", "Readings", "Answered", "Availability"],
            [[p["name"], p["samples"], p["ok"], f"{p['pct']:.3f}%" if p["pct"] is not None else "no data"] for p in rep["per_pi"]], [3, 2, 2, 2])
    d.h2("Outages of the service")
    if rep["outages"]:
        d.table(["Start", "End", "Minutes"], [[_t(o["start"]), _t(o["end"]), o["minutes"]] for o in rep["outages"]], [3, 3, 1])
    else:
        d.p("None. At least one Pi answered DNS in every measured slot.", 10)
    d.h2("Failovers of the shared address")
    if rep["failovers"]:
        d.table(["When", "Moved to"], [[_t(f["when"]), f["to"]] for f in rep["failovers"]], [3, 3])
    else:
        d.p("None.", 10)
    d.h2("Failover drills")
    if rep["drills"]:
        d.table(["When", "On", "Result", "Handover", "By"],
                [[_t(x["when"]), x["pi"], "passed" if x.get("ok") else "failed",
                  f"{x['handover_ms'] / 1000:.1f} s" if x.get("handover_ms") else "none", x.get("user") or ""] for x in rep["drills"]], [3, 2, 2, 2, 2])
    else:
        d.p("No drill in this period. A monthly drill proves the handover works.", 10)
    d.h2("Maintenance and changes")
    if rep["tasks"]:
        d.table(["When", "Pi", "User", "What", "Result", "Detail"],
                [[_t(e["ts"]), e["pi"], e.get("user") or "", (e.get("target") or e["event"]), e.get("result", ""), (e.get("detail") or "")[:120]]
                 for e in rep["tasks"]], [2.6, 1.6, 1.4, 2, 1.2, 4.5])
    else:
        d.p("None recorded.", 10)
    d.h2("Evidence")
    d.kv([("Audit trail, " + n, ("intact, " if c.get("ok") else "BROKEN, ") + f"{c.get('entries', 0)} entries" +
           (f", head {c.get('head', '')[:16]}" if c.get("ok") else f", at entry {c.get('broken_at')}")) for n, c in zip(rep["pis"], rep["chains"])] +
         [("Report fingerprint", "SHA-256 " + rep["sha256"]), ("Generated", f"{_t(rep['generated'])} by {rep['by']}")], 9)
    d.p("The fingerprint covers every figure in this report and is written to the audit trail when the report is made, "
        "so a later copy can be checked against it.", 8, 0.35)
    return d.render(f"{title}. Fingerprint {rep['sha256'][:16]}")
DPW_REPORT
cat > /usr/local/lib/dnspairwatch/dpw_maint.py <<'DPW_MAINT'
#!/usr/bin/env python3
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
# Maintenance window with rolling updates. Every 5 minutes cron calls this as root on every Pi. Within a site the
# Pis go one after the other: those that do not serve the network first, the one holding the site's shared
# address last. Each run is a backup, then the chosen updates, then a restart when one is needed. A Pi starts
# only when every Pi before it at the site finished in good health and answers DNS, otherwise it skips.
import datetime
import json
import os
import re
import socket
import struct
import subprocess
import sys
import time
import random
import urllib.request

sys.path.insert(0, os.environ.get("DPW_LIB") or os.path.dirname(os.path.abspath(__file__)))
import dpw_cfg as cfgm  # noqa: E402

BASE = os.environ.get("DPW_BASE") or "/var/lib/dnspairwatch"
CONF = os.path.join(BASE, "conf", "maintenance.json")
STATE = os.path.join(BASE, "www", "maint.json")
SPOOL = os.path.join(BASE, "spool", "action.request")
ACTION = os.environ.get("DPW_ACTION_BIN") or "/usr/local/bin/dnspairwatch-action"
DAYS = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]
TASKS = ["apt-upgrade", "pihole-up", "docker-update", "eeprom-update", "dpw-update"]
DEFAULT = {"on": False, "day": "sun", "time": "03:00", "offset_min": 45, "tasks": ["apt-upgrade", "pihole-up", "docker-update"],
           "restart": True}


def _load(path, default):
    try:
        with open(path) as f:
            return json.load(f)
    except (OSError, ValueError):
        return json.loads(json.dumps(default))


def _save(path, obj, mode=0o644):
    tmp = path + ".tmp"
    with open(tmp, "w") as f:
        json.dump(obj, f, indent=1)
    os.chmod(tmp, mode)
    os.replace(tmp, path)


def load():
    c = _load(CONF, DEFAULT)
    return {k: c.get(k, v) for k, v in DEFAULT.items()}


def clean(new):
    if not isinstance(new, dict):
        raise ValueError("the maintenance window must be an object")
    day = new.get("day", "sun")
    if day not in DAYS + ["daily"]:
        raise ValueError("the day must be a weekday or daily")
    t = str(new.get("time", "03:00"))
    if not re.fullmatch(r"([01]\d|2[0-3]):[0-5]\d", t):
        raise ValueError("the time must look like 03:00")
    try:
        off = max(20, min(240, int(new.get("offset_min", 45))))
    except (TypeError, ValueError):
        raise ValueError("the wait for the second Pi must be minutes") from None
    tasks = [x for x in new.get("tasks", []) if x in TASKS]
    return {"on": bool(new.get("on")), "day": day, "time": t, "offset_min": off, "tasks": tasks, "restart": bool(new.get("restart", True))}


def save(c):
    _save(CONF, c, 0o600)


# ---- the window and who goes first

def window_start(c, now):
    """The start of the window that contains `now`, or None. A window lasts from its start for 3 hours."""
    h, m = (int(x) for x in c["time"].split(":"))
    today = datetime.datetime.fromtimestamp(now).replace(hour=h, minute=m, second=0, microsecond=0)
    for d in (0, -1):
        start = today + datetime.timedelta(days=d)
        if c["day"] != "daily" and DAYS[start.weekday()] != c["day"]:
            continue
        ts = start.timestamp()
        if ts <= now < ts + 3 * 3600:
            return int(ts)
    return None


def cfg():
    return cfgm.load()


def holds_vip(vip):
    if not vip:
        return None
    return vip in cfgm.local_addrs()


def order(c, me, serving_of):
    """The order of the Pis of this Pi's site in the window. serving_of(j) says whether Pi j holds the shared
    address (None when unknown). Pis that do not serve go first, latest in the list first, so the first Pi in
    the list, usually the main one, comes last, as does the one serving the network."""
    site = [me] + cfgm.mates(c, me)
    site.sort()
    serving = [j for j in site if serving_of(j)]
    rest = [j for j in reversed(site) if j not in serving]
    return rest + serving


def dns_alive(ip):
    q = struct.pack(">HHHHHH", random.randint(0, 65535), 0x0100, 1, 0, 0, 0) + b"\x02pi\x04hole\x00" + struct.pack(">HH", 1, 1)
    with socket.socket(socket.AF_INET6 if ":" in ip else socket.AF_INET, socket.SOCK_DGRAM) as s:
        s.settimeout(3)
        for _ in range(3):
            try:
                s.sendto(q, (ip, 53))
                s.recvfrom(512)
                return True
            except OSError:
                time.sleep(1)
    return False


def peer_state(c, j):
    import ssl
    url = cfgm.url(c, j, "/maint.json")
    ctx = None
    if c["https"]:
        ctx = ssl.create_default_context()
        ca = os.path.join(BASE, "conf", "peer_ca.pem")
        if os.path.exists(ca):
            ctx.load_verify_locations(ca)
        else:
            ctx.check_hostname, ctx.verify_mode = False, ssl.CERT_NONE
    try:
        with urllib.request.urlopen(url, timeout=10, context=ctx) as r:
            return json.load(r)
    except Exception:
        return None


# ---- the run itself, one task after the other through the same task runner the buttons use

def run_task(action, peer_ip):
    os.makedirs(os.path.dirname(SPOOL), exist_ok=True)
    with open(SPOOL, "w") as f:
        json.dump({"action": action, "peer": peer_ip, "user": "schedule"}, f)
    subprocess.run([ACTION], timeout=3600)
    st = _load(os.path.join(BASE, "www", "action.json"), {})
    return st.get("state"), st.get("note", "")


def audit(event, result, detail, target=""):
    subprocess.run([sys.executable, os.path.join(os.path.dirname(os.path.abspath(__file__)), "dpw_sec.py"),
                    "audit", event, result, "schedule", detail, target], timeout=30)


def run(c, start, peer_ip, state):
    state.update(window=start, state="running", started=int(time.time()), steps=[])
    _save(STATE, state)
    audit("maint.start", "ok", "maintenance window started", "")
    for task in ["backup"] + c["tasks"]:
        if task == "eeprom-update" and not os.path.exists("/usr/bin/rpi-eeprom-update"):
            continue
        res, note = run_task(task, peer_ip)
        state["steps"].append({"task": task, "result": res, "note": note[:150]})
        _save(STATE, state)
        if res == "restarting":
            # boot firmware updates restart the Pi themselves, the next tick after boot finishes the record
            state["state"] = "restarting"
            _save(STATE, state)
            return
        if res in ("failed", "refused") and task != "dpw-update":
            state.update(state="failed", finished=int(time.time()), note=f"{task}: {note[:150]}")
            _save(STATE, state)
            audit("maint.end", "failed", state["note"])
            return
    if c["restart"] and os.path.exists("/var/run/reboot-required"):
        state["steps"].append({"task": "reboot", "result": "restarting", "note": "a restart was needed"})
        state["state"] = "restarting"
        _save(STATE, state)
        audit("maint.end", "ok", "updates done, restarting")
        run_task("reboot", peer_ip)
        return
    state.update(state="done", finished=int(time.time()), note="all steps done")
    _save(STATE, state)
    audit("maint.end", "ok", "all steps done")


def tick(now=None):
    now = now or time.time()
    c = load()
    state = _load(STATE, {})
    # a restart during the window: once back up and answering DNS, the run counts as done
    if state.get("state") == "restarting":
        boot = time.time() - float(open("/proc/uptime").read().split()[0])
        if boot > state.get("started", 0) and dns_alive("127.0.0.1"):
            state.update(state="done", finished=int(now), note="done, restarted and answering DNS")
            _save(STATE, state)
            audit("maint.end", "ok", state["note"])
        return
    if not c["on"]:
        return
    start = window_start(c, now)
    if start is None or state.get("window") == start:
        return
    g = cfg()
    me = cfgm.whoami(g)
    mates = cfgm.mates(g, me)
    peer_ips = ",".join(g["pis"][j]["ip"] for j in mates)
    vip = cfgm.shared_of(g, me)
    states = {j: peer_state(g, j) for j in mates}
    mine = holds_vip(vip)
    # each Pi writes whether it serves the network into its maint.json, so the others know the order
    if state.get("serving") != mine:
        state["serving"] = mine
        _save(STATE, state)
    seq = order(g, me, lambda j: mine if j == me else (states.get(j) or {}).get("serving"))
    pos = seq.index(me)
    if pos == 0:
        return run(c, start, peer_ips, state)
    # a later Pi waits its turn, then goes only when every Pi before it is healthy again
    if now < start + pos * c["offset_min"] * 60:
        return
    for j in seq[:pos]:
        ps = states.get(j)
        if ps and ps.get("window") == start and ps.get("state") == "done" and dns_alive(g["pis"][j]["ip"]):
            continue
        if now < start + pos * c["offset_min"] * 60 + 3600 and (ps or {}).get("state") in ("running", "restarting", None):
            return
        name = g["pis"][j]["name"]
        why = f"{name} did not finish its maintenance in good health" if ps else f"{name} could not be asked"
        state.update(window=start, state="skipped", finished=int(now), note=why, steps=[])
        _save(STATE, state)
        audit("maint.end", "skipped", why)
        return
    run(c, start, peer_ips, state)


if __name__ == "__main__":
    if len(sys.argv) == 2 and sys.argv[1] == "tick":
        tick()
    else:
        print("usage: dpw_maint.py tick")
DPW_MAINT
cat > /usr/local/lib/dnspairwatch/dpw_cfg.py <<'DPW_CFG'
#!/usr/bin/env python3
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
# The settings shared by every part: the Pis, the sites they belong to and each site's shared address.
# A site is a place whose Pis serve the same clients, usually one home or one office. Pis at the same site
# cover for each other, so a task that interrupts DNS on one Pi only starts when another Pi of that site answers.
import ipaddress
import json
import os
import re
import socket
import subprocess

BASE = os.environ.get("DPW_BASE") or "/var/lib/dnspairwatch"
CONFIG = os.path.join(BASE, "conf", "config.json")
MAX_PIS = 8
DEFAULT_SITE = "Home"

DEFAULTS = {
    "pis": [{"name": "Pi 1", "role": "Primary", "ip": "", "ssh_user": "", "site": DEFAULT_SITE},
            {"name": "Pi 2", "role": "Secondary", "ip": "", "ssh_user": "", "site": DEFAULT_SITE}],
    "sites": [{"name": DEFAULT_SITE, "shared_ip": ""}],
    "shared_ip": "", "port": 8099, "https": False, "hot": 70, "alert": 80, "login_to_view": False,
}


def ip(v, empty_ok=True):
    """An IPv4 or IPv6 address in its normal written form, or '' when empty is allowed."""
    v = (v or "").strip() if isinstance(v, str) else None
    if v is None:
        raise ValueError("an address must be text")
    v = v.strip("[]")
    if not v:
        if empty_ok:
            return ""
        raise ValueError("an address is missing")
    try:
        a = ipaddress.ip_address(v.split("%")[0])
    except ValueError:
        raise ValueError(f"{v} is not an IP address like 192.168.1.10 or fd00::10") from None
    return str(a)


def host(a):
    """The address as it goes into a URL: IPv6 in square brackets."""
    return f"[{a}]" if ":" in a else a


def family(a):
    return socket.AF_INET6 if ":" in a else socket.AF_INET


def _text(v, most, what):
    if not isinstance(v, str) or any(ord(c) < 32 for c in v) or len(v.strip()) > most:
        raise ValueError(f"{what} must be plain text of at most {most} characters")
    return v.strip()


def _int(v, what):
    try:
        return int(v)
    except (ValueError, TypeError):
        raise ValueError(f"{what} must be a whole number") from None


def clean(c):
    """Checks a settings object field by field and returns a clean copy, or raises ValueError with the reason.
    Settings from version 29 and earlier, with exactly two Pis and one shared_ip, are read as one site."""
    if not isinstance(c, dict):
        raise ValueError("settings must be an object")
    pis = c.get("pis")
    if not isinstance(pis, list) or not 1 <= len(pis) <= MAX_PIS or not all(isinstance(p, dict) for p in pis):
        raise ValueError(f"there must be between 1 and {MAX_PIS} Pis")
    raw_sites = c.get("sites")
    if raw_sites is None:
        raw_sites = [{"name": DEFAULT_SITE, "shared_ip": c.get("shared_ip", "")}]
    if not isinstance(raw_sites, list) or not all(isinstance(s, dict) for s in raw_sites):
        raise ValueError("the sites must be a list")
    shared_by = {}
    for s in raw_sites:
        name = _text(s.get("name", ""), 30, "a site name") or DEFAULT_SITE
        shared_by[name] = ip(s.get("shared_ip", ""))
    first_site = _text(raw_sites[0].get("name", ""), 30, "a site name") or DEFAULT_SITE if raw_sites else DEFAULT_SITE
    out_pis, seen = [], set()
    for n, p in enumerate(pis, 1):
        q = {"name": _text(p.get("name", ""), 40, f"the name of Pi {n}") or f"Pi {n}",
             "role": _text(p.get("role", ""), 20, f"the role of Pi {n}"),
             "ip": ip(p.get("ip", "")),
             "ssh_user": _text(p.get("ssh_user", ""), 32, f"the SSH user of Pi {n}"),
             "site": _text(p.get("site", "") or first_site, 30, f"the site of Pi {n}") or first_site}
        if q["ssh_user"] and not re.fullmatch(r"[a-z_][a-z0-9_.-]{0,31}", q["ssh_user"]):
            raise ValueError(f"the SSH user of Pi {n} must be a Linux user name such as pi")
        if p.get("port") not in (None, ""):
            q["port"] = _int(p["port"], f"the port of Pi {n}")
            if not 1024 <= q["port"] <= 65535:
                raise ValueError(f"the port of Pi {n} must be between 1024 and 65535")
        if q["ip"]:
            key = (q["ip"], q.get("port"))
            if key in seen:
                raise ValueError("two Pis cannot have the same address")
            seen.add(key)
        out_pis.append(q)
    sites = []
    for p in out_pis:
        if p["site"] not in [s["name"] for s in sites]:
            sites.append({"name": p["site"], "shared_ip": shared_by.get(p["site"], "")})
    pi_ips = {p["ip"] for p in out_pis if p["ip"]}
    vips = [s["shared_ip"] for s in sites if s["shared_ip"]]
    if len(vips) != len(set(vips)):
        raise ValueError("two sites cannot share one shared address")
    if any(v in pi_ips for v in vips):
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
    return {"pis": out_pis, "sites": sites, "shared_ip": sites[0]["shared_ip"], "port": port, "https": https,
            "hot": hot, "alert": alert, "login_to_view": view}


def load():
    try:
        with open(CONFIG) as f:
            return clean(json.load(f))
    except (OSError, ValueError, TypeError):
        return json.loads(json.dumps(DEFAULTS))


# ---- who am I, and who covers for me

def local_addrs():
    out = set()
    try:
        r = subprocess.run(["ip", "-o", "addr", "show"], capture_output=True, text=True, timeout=5).stdout
        for m in re.finditer(r"\binet6? ([0-9a-fA-F.:]+)/", r):
            out.add(str(ipaddress.ip_address(m.group(1))))
    except (OSError, subprocess.SubprocessError, ValueError):
        pass
    if not out:
        try:
            for a in subprocess.run(["hostname", "-I"], capture_output=True, text=True, timeout=5).stdout.split():
                out.add(ip(a))
        except (OSError, subprocess.SubprocessError, ValueError):
            pass
    return out


def whoami(c, mine=None):
    """Which Pi in the list this machine is, found from its own addresses. 0 when none matches."""
    mine = local_addrs() if mine is None else mine
    for i, p in enumerate(c["pis"]):
        if p["ip"] and p["ip"] in mine:
            return i
    return 0


def site_of(c, i):
    return c["pis"][i].get("site") or DEFAULT_SITE


def shared_of(c, i):
    s = site_of(c, i)
    return next((x["shared_ip"] for x in c.get("sites", []) if x["name"] == s), "")


def mates(c, i):
    """The other Pis at the same site with an address: the ones that keep DNS going while this one is busy."""
    s = site_of(c, i)
    return [j for j, p in enumerate(c["pis"]) if j != i and p["ip"] and site_of(c, j) == s]


def others(c, i):
    return [j for j, p in enumerate(c["pis"]) if j != i and p["ip"]]


def url(c, j, path=""):
    p = c["pis"][j]
    return f"{'https' if c['https'] else 'http'}://{host(p['ip'])}:{p.get('port') or c['port']}{path}"


def reporter(c, down, alive):
    """Of several Pis watching each other, only one reports that Pi `down` is down: the first in the list,
    other than `down`, that answers. `alive` maps index to True or False as this Pi sees it."""
    for j, p in enumerate(c["pis"]):
        if j != down and p["ip"] and alive.get(j):
            return j
    return None


if __name__ == "__main__":
    import sys
    c = load()
    me = whoami(c)
    if sys.argv[1:] == ["shared"]:
        print("\n".join(s["shared_ip"] for s in c["sites"] if s["shared_ip"]))
    elif sys.argv[1:] == ["mates"]:
        print(",".join(c["pis"][j]["ip"] for j in mates(c, me)))
    elif sys.argv[1:] == ["me"]:
        print(json.dumps({"index": me, "pi": c["pis"][me], "site": site_of(c, me), "shared_ip": shared_of(c, me),
                          "mates": [c["pis"][j]["ip"] for j in mates(c, me)]}))
    else:
        print("usage: dpw_cfg.py shared | mates | me")
DPW_CFG
cat > /usr/local/lib/dnspairwatch/dpw_failover.py <<'DPW_FAILOVER_PY_EOF'
#!/usr/bin/env python3
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
# Optional failover with keepalived, set up by the installer with DPW_FAILOVER=1. The Pis of a site share one
# address. The first Pi of the site in the settings is the main one and takes the address back 60 seconds after
# it is healthy again. A Pi only counts as healthy while pihole-FTL runs and answers a DNS question, so a Pi whose
# DNS stopped hands the address on even though the Pi itself is still up.
#
#   dpw_failover.py check     what setup would do, changes nothing
#   dpw_failover.py setup     writes /etc/keepalived/keepalived.conf and starts keepalived
#   dpw_failover.py remove    removes a configuration this script wrote, leaves any other one alone
#   dpw_failover.py notify    called by keepalived on every change of state
import hashlib
import ipaddress
import json
import os
import re
import shutil
import subprocess
import sys
import time
import urllib.request

sys.path.insert(0, os.environ.get("DPW_LIB") or os.path.dirname(os.path.abspath(__file__)))
import dpw_cfg as cfgm  # noqa: E402

KA_DIR = os.environ.get("DPW_KA_DIR") or "/etc/keepalived"
KA_CONF = os.path.join(KA_DIR, "keepalived.conf")
LIB = os.environ.get("DPW_LIB") or "/usr/local/lib/dnspairwatch"
CHECK = os.path.join(LIB, "keepalived-check.sh")
STATE = os.path.join(cfgm.BASE, "www", "keepalived.json")
MARK = "# Written by DNS Pair Watch."


def ours(path=KA_CONF):
    try:
        with open(path) as f:
            return MARK in f.read(4000)
    except OSError:
        return False


def iface_of(addr):
    """The network interface that carries this Pi's own address, and that address's prefix length."""
    out = subprocess.run(["ip", "-o", "addr", "show"], capture_output=True, text=True).stdout
    for line in out.splitlines():
        m = re.search(r"^\d+:\s+(\S+)\s+inet6?\s+([0-9a-fA-F.:]+)/(\d+)", line)
        if m and str(ipaddress.ip_address(m.group(2))) == addr:
            return m.group(1).split("@")[0], int(m.group(3))
    return None, None


def vrid(vip):
    """The VRRP router id: the same on every Pi of a site, worked out from the shared address."""
    return int(hashlib.sha256(vip.encode()).hexdigest(), 16) % 254 + 1


def in_use_by_stranger(c, vip):
    """True when some device answers on the shared address and it is not one of our Pis. A Pi of this site that
    already holds it (set up first) answers with its DNS Pair Watch page, which is fine."""
    fam = "-6" if ":" in vip else "-4"
    answered = subprocess.run(["ping", fam, "-c", "2", "-W", "1", vip], capture_output=True).returncode == 0
    if not answered or vip in cfgm.local_addrs():
        return False
    try:
        with urllib.request.urlopen(f"http://{cfgm.host(vip)}:{c['port']}/version.json", timeout=4) as r:
            return "version" not in json.load(r)
    except Exception:
        pass
    try:
        import ssl
        ctx = ssl.create_default_context()
        ctx.check_hostname, ctx.verify_mode = False, ssl.CERT_NONE
        with urllib.request.urlopen(f"https://{cfgm.host(vip)}:{c['port']}/version.json", timeout=4, context=ctx) as r:
            return "version" not in json.load(r)
    except Exception:
        return True


def plan(c=None):
    """Works out the keepalived configuration for this Pi, or raises ValueError with the reason it cannot."""
    c = c or cfgm.load()
    me = cfgm.whoami(c)
    my_ip = c["pis"][me]["ip"]
    vip = cfgm.shared_of(c, me)
    site = cfgm.site_of(c, me)
    if not my_ip:
        raise ValueError("this Pi has no address in the settings yet")
    if not vip:
        raise ValueError(f"the site {site} has no shared address, set DPW_SHARED_IP or set it in Settings")
    members = [me] + cfgm.mates(c, me)
    members.sort()
    peers = [c["pis"][j]["ip"] for j in members if j != me]
    if not peers:
        raise ValueError(f"no other Pi of the site {site} has an address yet, failover needs at least two Pis")
    fam = ":" in vip
    if any((":" in a) != fam for a in [my_ip] + peers):
        raise ValueError("the shared address and the addresses of the Pis must all be IPv4 or all IPv6")
    dev, plen = iface_of(my_ip)
    if not dev:
        raise ValueError(f"{my_ip} is not an address of this machine, check the settings")
    rank = members.index(me)
    return {"me": c["pis"][me]["name"], "site": site, "ip": my_ip, "vip": vip, "dev": dev, "prefix": plen,
            "peers": peers, "priority": 150 - 10 * rank, "main": rank == 0, "vrid": vrid(vip),
            "pass": hashlib.sha256(("dpw" + vip + site).encode()).hexdigest()[:8]}


def render(p):
    return f"""{MARK} install.sh --uninstall removes it again.
# Site {p['site']}: {p['me']} is the {'main' if p['main'] else 'backup'} Pi for {p['vip']}.
global_defs {{
    router_id dpw_{re.sub(r'[^A-Za-z0-9]', '_', p['me'])}
    enable_script_security
    script_user root
}}

vrrp_script dpw_dns {{
    script "{CHECK}"
    interval 5
    timeout 4
    fall 2
    rise 2
}}

vrrp_instance DPW_DNS {{
    state BACKUP
    interface {p['dev']}
    virtual_router_id {p['vrid']}
    priority {p['priority']}
    advert_int 1
    preempt_delay 60
    unicast_src_ip {p['ip']}
    unicast_peer {{
{chr(10).join('        ' + a for a in p['peers'])}
    }}
    authentication {{
        auth_type PASS
        auth_pass {p['pass']}
    }}
    virtual_ipaddress {{
        {p['vip']}/{p['prefix']} dev {p['dev']}
    }}
    track_script {{
        dpw_dns
    }}
    notify "{os.path.join(LIB, 'keepalived-notify.sh')}"
}}
"""


def setup(replace=False):
    c = cfgm.load()
    p = plan(c)
    if shutil.which("keepalived") is None:
        subprocess.run(["apt-get", "install", "-y", "keepalived"], check=True)
    if os.path.exists(KA_CONF) and not ours() and not replace:
        raise ValueError(f"{KA_CONF} exists and was not written by DNS Pair Watch. It stays as it is. "
                         "Set DPW_FAILOVER_REPLACE=1 to replace it, a copy of it is kept")
    if in_use_by_stranger(c, p["vip"]):
        raise ValueError(f"{p['vip']} already answers on the network and it is not one of your Pis. "
                         "Choose a free address for the shared address")
    os.makedirs(KA_DIR, exist_ok=True)
    if os.path.exists(KA_CONF) and not ours():
        keep = f"{KA_CONF}.before-dns-pair-watch-{time.strftime('%Y%m%d-%H%M%S')}"
        shutil.copy2(KA_CONF, keep)
        print(f"Your keepalived configuration is kept as {keep}")
    tmp = KA_CONF + ".tmp"
    with open(tmp, "w") as f:
        f.write(render(p))
    os.chmod(tmp, 0o640)
    test = subprocess.run(["keepalived", "-t", "-f", tmp], capture_output=True, text=True)
    if test.returncode not in (0,) and "unknown" not in (test.stderr or "").lower():
        os.remove(tmp)
        raise ValueError("keepalived does not accept the configuration: " + (test.stderr.strip().splitlines() or ["?"])[-1])
    os.replace(tmp, KA_CONF)
    subprocess.run(["systemctl", "enable", "keepalived"], capture_output=True)
    subprocess.run(["systemctl", "restart", "keepalived"], check=True)
    return p


def remove():
    if not ours():
        return "keepalived was not set up by DNS Pair Watch, nothing changed"
    subprocess.run(["systemctl", "stop", "keepalived"], capture_output=True)
    subprocess.run(["systemctl", "disable", "keepalived"], capture_output=True)
    keep = sorted(f for f in os.listdir(KA_DIR) if f.startswith("keepalived.conf.before-dns-pair-watch-"))
    os.remove(KA_CONF)
    if keep:
        shutil.copy2(os.path.join(KA_DIR, keep[-1]), KA_CONF)
        subprocess.run(["systemctl", "enable", "--now", "keepalived"], capture_output=True)
        return f"the keepalived configuration from before DNS Pair Watch is back, from {keep[-1]}"
    return "keepalived is stopped and its DNS Pair Watch configuration removed"


def notify(args):
    """keepalived calls: notify TYPE NAME STATE PRIORITY. The state goes to the dashboard."""
    state = (args[2] if len(args) > 2 else "").upper()
    os.makedirs(os.path.dirname(STATE), exist_ok=True)
    tmp = STATE + ".tmp"
    with open(tmp, "w") as f:
        json.dump({"state": state, "since": int(time.time()), "ours": ours()}, f)
    os.chmod(tmp, 0o644)
    os.replace(tmp, STATE)


if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else ""
    try:
        if cmd == "check":
            p = plan()
            print(f"{p['me']} would be the {'main' if p['main'] else 'backup'} Pi for {p['vip']} at the site {p['site']}, "
                  f"priority {p['priority']}, on {p['dev']}, with {', '.join(p['peers'])}")
        elif cmd == "setup":
            p = setup(os.environ.get("DPW_FAILOVER_REPLACE") == "1")
            print(f"Failover set up: {p['me']} is the {'main' if p['main'] else 'backup'} Pi for {p['vip']}. "
                  "Run the installer with DPW_FAILOVER=1 on every Pi of the site.")
        elif cmd == "remove":
            print(remove())
        elif cmd == "notify":
            notify(sys.argv[2:])
        else:
            print("usage: dpw_failover.py check | setup | remove")
    except ValueError as e:
        print(f"Failover not set up: {e}.")
        sys.exit(2)
DPW_FAILOVER_PY_EOF
cat > /usr/local/lib/dnspairwatch/keepalived-check.sh <<'DPW_KACHECK'
#!/bin/bash
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
# keepalived runs this every 5 seconds. This Pi counts as healthy only while pihole-FTL runs and answers a DNS
# question here, so a Pi whose DNS stopped hands the shared address on even when the Pi itself is still up.
pidof pihole-FTL >/dev/null 2>&1 || exit 1
dig +time=1 +tries=1 @127.0.0.1 pi.hole A 2>/dev/null | grep -qE 'status: (NOERROR|NXDOMAIN)' || exit 1
exit 0
DPW_KACHECK
cat > /usr/local/lib/dnspairwatch/keepalived-notify.sh <<'DPW_KANOTIFY'
#!/bin/bash
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
# keepalived calls this on every change of state (MASTER, BACKUP or FAULT), which the dashboard then shows.
exec /usr/bin/python3 /usr/local/lib/dnspairwatch/dpw_failover.py notify "$@"
DPW_KANOTIFY
chown root:root /usr/local/lib/dnspairwatch/keepalived-check.sh /usr/local/lib/dnspairwatch/keepalived-notify.sh
chmod 755 /usr/local/lib/dnspairwatch/keepalived-check.sh /usr/local/lib/dnspairwatch/keepalived-notify.sh
echo 'dpw-release namespaces="dpw-release" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICSRm37IbHMNzboOloPXCrnoA+6EruNUqrazcMBeDTli' > /usr/local/lib/dnspairwatch/allowed_signers
chmod 644 /usr/local/lib/dnspairwatch/common.sh /usr/local/lib/dnspairwatch/dpw_sec.py /usr/local/lib/dnspairwatch/dpw_watch.py /usr/local/lib/dnspairwatch/dpw_backup.py /usr/local/lib/dnspairwatch/dpw_qr.py /usr/local/lib/dnspairwatch/dpw_pdf.py /usr/local/lib/dnspairwatch/dpw_report.py /usr/local/lib/dnspairwatch/dpw_maint.py /usr/local/lib/dnspairwatch/dpw_cfg.py /usr/local/lib/dnspairwatch/dpw_failover.py /usr/local/lib/dnspairwatch/allowed_signers
cat > /usr/local/bin/dnspairwatch-collect <<'DPW_COLLECT'
#!/bin/bash
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
# Takes one sample (cron, every 2 minutes) and appends it to the history file, kept for about 13 months
. /usr/local/lib/dnspairwatch/common.sh
D=/var/lib/dnspairwatch
F=$D/www/data.csv
# the shared address that moves between the Pis on failover (keepalived), from the settings file
# every site's shared address: a Pi serves the network when it holds its own site's one
SHARED=$(python3 /usr/local/lib/dnspairwatch/dpw_cfg.py shared 2>/dev/null)
H="ts,temp,dns_ok,dns_ms,throttled,ph_updates,os_updates,uptime,fan_rpm,volts,watts,nvme_temp,vip"
if [ -s "$F" ]; then
  cur=$(head -1 "$F")
  if [ "$cur" != "$H" ]; then
    case "$H" in
      "$cur",*) sed -i "1s/.*/$H/" "$F" ;;   # older file with fewer columns: keep its history
      *) mv "$F" "$F.old" ;;
    esac
  fi
fi
[ -s "$F" ] || echo "$H" > "$F"
ts=$(date +%s)
temp=$(vcgencmd measure_temp 2>/dev/null | grep -oE '[0-9]+(\.[0-9]+)?' | head -1)
if [ -z "$temp" ]; then
  # not a Raspberry Pi: the processor's own thermal zone, or the first one there is
  for z in /sys/class/thermal/thermal_zone*; do
    case "$(cat "$z/type" 2>/dev/null)" in *cpu*|*x86_pkg*|*soc*|*core*) temp=$(awk '{ printf "%.1f", $1/1000 }' "$z/temp" 2>/dev/null); break ;; esac
  done
  [ -z "$temp" ] && temp=$(awk '{ printf "%.1f", $1/1000 }' /sys/class/thermal/thermal_zone0/temp 2>/dev/null)
fi
out=$(dig +time=3 +tries=1 @127.0.0.1 "chk$RANDOM$RANDOM.google.com" 2>/dev/null)
if echo "$out" | grep -qE 'status: (NXDOMAIN|NOERROR)'; then
  ok=1
  ms=$(echo "$out" | grep -oE 'Query time: [0-9]+' | grep -oE '[0-9]+')
else
  ok=0
  ms=
fi
up=$(cut -d. -f1 /proc/uptime)
thr=$(vcgencmd get_throttled 2>/dev/null | cut -d= -f2)
ph=$(ph -v 2>/dev/null | awk '/version is/ { v=$4; l=$6; gsub(/[()]/,"",l); if (l != "" && l != "null" && v != l) n++ } END { print n+0 }')
# packages waiting: counted like "apt full-upgrade" would see them, recounted every 30 minutes
# and straight after any apt update or install
C=$D/os_updates
if [ ! -f "$C" ] || [ -n "$(find "$C" -mmin +30 2>/dev/null)" ] || [ /var/lib/dpkg/status -nt "$C" ] || [ /var/lib/apt/lists -nt "$C" ]; then
  apt-get -s dist-upgrade 2>/dev/null | grep -c '^Inst ' > "$C" || true
fi
os=$(cat "$C" 2>/dev/null || echo 0)
# fan speed (Pi 5 Active Cooler or any fan with a tachometer)
fan=$(cat /sys/devices/platform/cooling_fan/hwmon/hwmon*/fan1_input 2>/dev/null | head -1)
[ -z "$fan" ] && fan=$(cat /sys/class/hwmon/hwmon*/fan1_input 2>/dev/null | awk '$1 > 0' | head -1)
# input voltage and power estimate from the Pi 5 power chip (a Pi 4 has no such chip)
volts=
watts=
pm=$(vcgencmd pmic_read_adc 2>/dev/null)
if [ -n "$pm" ]; then
  volts=$(echo "$pm" | awk -F= '/EXT5V_V/ { gsub(/V/,"",$2); printf "%.2f", $2 }')
  watts=$(echo "$pm" | awk '{ n=$1; split($2,a,"="); v=a[2]; if (n ~ /_A$/) { gsub(/A/,"",v); I[substr(n,1,length(n)-2)]=v } else if (n ~ /_V$/) { gsub(/V/,"",v); V[substr(n,1,length(n)-2)]=v } } END { for (k in I) if (k in V) p += I[k]*V[k]; if (p > 0) printf "%.2f", p }')
fi
# NVMe drive temperature
nvt=
for h in /sys/class/hwmon/hwmon*; do
  if [ "$(cat "$h/name" 2>/dev/null)" = nvme ] && [ -r "$h/temp1_input" ]; then
    nvt=$(awk '{ printf "%.1f", $1/1000 }' "$h/temp1_input"); break
  fi
done
# does this Pi hold the shared address right now
vip=
if [ -n "$SHARED" ]; then
  vip=0
  for v in $SHARED; do ip -o addr show 2>/dev/null | grep -qF " $v/" && vip=1; done
fi
echo "$ts,$temp,$ok,$ms,$thr,$ph,${os:-0},$up,$fan,$volts,$watts,$nvt,$vip" >> "$F"
# keep about 400 days (720 samples a day), trimmed in one go when it grows past that
if [ "$(wc -l < "$F")" -gt 295000 ]; then
  { head -1 "$F"; tail -n 288000 "$F"; } > "$F.tmp" && chmod 644 "$F.tmp" && mv "$F.tmp" "$F"
fi
chmod 644 "$F"
DPW_COLLECT
cat > /usr/local/bin/dnspairwatch-web <<'DPW_WEB'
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
import dpw_cfg as cfgm  # noqa: E402  the Pis, their sites and shared addresses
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
            "by_ca": bool(ca and ca["name"] and ca["name"] in issuer), "ca": ca}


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
    if scheme == "https":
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
    down = {}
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
            watch.run_once(c["pis"][me]["name"], DATA.get()[-5:], info, mine, peers, sec.audit)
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
                hosts += [f"http://{cfgm.host(p['ip'])}:{port}", f"https://{cfgm.host(p['ip'])}:{port}"]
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
DPW_WEB
cat > /usr/local/bin/dnspairwatch-info <<'DPW_INFO'
#!/usr/bin/env python3
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
# Writes this Pi's details to /var/lib/dnspairwatch/www/info.json (run as root every 5 minutes by cron).
# Also probes the public DNS services and appends the results to /var/lib/dnspairwatch/upstreams.csv.
import base64
import datetime
import hashlib
import json
import os
import re
import shlex
import shutil
import socket
import sqlite3
import struct
import subprocess
import time

BASE = os.environ.get("DPW_BASE") or os.environ.get("PIWATCH_BASE") or "/var/lib/dnspairwatch"
WWW = os.path.join(BASE, "www")
NOW = int(time.time())


def rd(p):
    try:
        with open(p, "rb") as f:
            return f.read().decode(errors="ignore").strip("\x00\n ")
    except OSError:
        return ""


def sh(cmd, timeout=20):
    try:
        return subprocess.run(cmd, shell=True, capture_output=True, text=True, timeout=timeout).stdout.strip()
    except Exception:
        return ""


def size(b):
    b = int(b or 0)
    if b >= 1e12:
        return f"{b / 1e12:.1f} TB"
    return f"{b / 1e9:.0f} GB"


def db(path):
    """Opens a Pi-hole database read only, so nothing here can change it."""
    return sqlite3.connect(f"file:{path}?mode=ro", uri=True, timeout=10)


def load(name, default):
    try:
        return json.load(open(os.path.join(BASE, name)))
    except (OSError, ValueError):
        return default


def save(name, obj):
    tmp = os.path.join(BASE, name + ".tmp")
    with open(tmp, "w") as f:
        json.dump(obj, f)
    os.replace(tmp, os.path.join(BASE, name))


# ---- where Pi-hole runs: installed directly, or in a Docker container named in local.json (written by the installer)
try:
    PHC = json.load(open(os.path.join(BASE, "local.json"))).get("pihole_container") or ""
except (OSError, ValueError):
    PHC = ""
if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,62}", PHC):
    PHC = ""
PH = f"docker exec {PHC} " if PHC else ""
PIHOLE_DIR = "/etc/pihole"
if PHC:
    PIHOLE_DIR = sh("docker inspect -f '{{range .Mounts}}{{if eq .Destination \"/etc/pihole\"}}{{.Source}}{{end}}{{end}}' " + PHC) or "/etc/pihole"

info = {"host": socket.gethostname(), "generated": NOW}
info["pihole_runtime"] = f"Docker container {PHC}" if PHC else "installed on the system"
ips = sh("hostname -I").split()
info["ip"] = ips[0] if ips else ""
info["model"] = rd("/proc/device-tree/model")
IS_PI = info["model"].startswith("Raspberry Pi")
if not info["model"]:
    # any other Linux machine: the maker and product name its firmware reports
    vendor, product = rd("/sys/class/dmi/id/sys_vendor"), rd("/sys/class/dmi/id/product_name")
    info["model"] = " ".join(x for x in (vendor, product) if x and "O.E.M" not in x and "Default string" not in x) or sh("uname -m")
info["is_pi"] = IS_PI

# ---- a restart started from the dashboard is finished once this runs again after the boot
try:
    act = json.load(open(os.path.join(WWW, "action.json")))
except (OSError, ValueError):
    act = {}
if act.get("state") == "restarting":
    m = re.search(r"^btime (\d+)", rd("/proc/stat"), re.M)
    btime = int(m.group(1)) if m else 0
    if btime > act.get("started", 0):
        note = f"back up {NOW - act['started']} s after the restart was asked for"
        if act.get("action") == "eeprom-update":
            m = re.search(r"^(\d{4}/\d{2}/\d{2})", sh("vcgencmd bootloader_version"), re.M)
            note = (f"boot firmware now dated {m.group(1)}, " if m else "") + note
        act.update(state="done", finished=NOW, note=note)
    elif NOW - act.get("started", 0) > 900:
        act.update(state="failed", finished=NOW, note="the Pi did not restart, try again or restart it by hand")
    if act["state"] != "restarting":
        with open(os.path.join(WWW, "action.json.tmp"), "w") as f:
            json.dump(act, f)
        os.chmod(os.path.join(WWW, "action.json.tmp"), 0o644)
        os.replace(os.path.join(WWW, "action.json.tmp"), os.path.join(WWW, "action.json"))

# ---- hardware
compat = rd("/proc/device-tree/compatible").split("\x00")
soc = next((c.split(",", 1)[1].upper() for c in compat if c.startswith("brcm,bcm")), "")
m = re.search(r"Model name:\s*(.+)", sh("LC_ALL=C lscpu"))
core = m.group(1).strip() if m else ""
khz = rd("/sys/devices/system/cpu/cpu0/cpufreq/cpuinfo_max_freq")
ghz = f"{int(khz) / 1e6:.1f} GHz" if khz.isdigit() else ""
cores = os.cpu_count() or 0
info["cpu"] = ", ".join(x for x in [soc, f"{cores} x {core}" if core else f"{cores} cores", ghz] if x)

m = re.search(r"MemTotal:\s+(\d+)", rd("/proc/meminfo"))
gib = int(m.group(1)) / 1024 / 1024 if m else 0
nominal = next((x for x in (1, 2, 4, 8, 16, 32) if x >= gib), round(gib))
info["memory"] = f"{nominal} GB ({gib:.1f} GiB usable)" if gib else ""

root_src = sh("findmnt -no SOURCE /")
try:
    disks = json.loads(sh("lsblk -J -b -d -o NAME,SIZE,TRAN,MODEL,TYPE") or "{}").get("blockdevices", [])
except ValueError:
    disks = []


def describe(d):
    label = size(d.get("size"))
    if d.get("model"):
        label += f", {d['model'].strip()}"
    if root_src.startswith("/dev/" + d["name"]):
        label += " (system disk)"
    return label


sd_disks = [d for d in disks if d["name"].startswith("mmcblk") and d.get("type") == "disk"]
ssd_disks = [d for d in disks if d.get("type") == "disk" and (d["name"].startswith("nvme") or d["name"].startswith("sd"))]
nvme = any(d["name"].startswith("nvme") for d in disks)
info["sd"] = "; ".join(describe(d) for d in sd_disks) if sd_disks else "none"
BUS = {"nvme": "NVMe", "usb": "USB", "sata": "SATA", "ata": "SATA", "sas": "SAS"}
info["ssd"] = "; ".join(f"{BUS.get(d.get('tran') or '', 'NVMe' if d['name'].startswith('nvme') else 'Disk')} {describe(d)}"
                        for d in ssd_disks) if ssd_disks else "none"

df = sh("df -B1 --output=size,used / | tail -1").split()
if len(df) == 2 and int(df[0]):
    info["disk_used"] = f"{100 * int(df[1]) / int(df[0]):.0f}% of {size(df[0])}"

m = re.search(r'^PRETTY_NAME="?([^"\n]+)', rd("/etc/os-release"), re.M)
info["os"] = m.group(1) if m else ""
info["kernel"] = sh("uname -r")
info["reboot_required"] = os.path.exists("/var/run/reboot-required")

# ---- Pi-hole versions
ver, vers = {}, []
for line in sh(PH + "pihole -v").splitlines():
    m = re.match(r"\s*(\w+) version is (\S+)(?:\s*\(Latest:\s*([^)]+)\))?", line)
    if m:
        ver[m.group(1)] = m.group(2)
        latest = (m.group(3) or "").strip()
        vers.append({"name": m.group(1), "cur": m.group(2), "latest": latest if latest not in ("", "null") else None})
info["pihole"] = " · ".join(f"{k} {v}" for k, v in ver.items())
info["pihole_versions"] = vers

# ---- DNS servers and the encrypted proxy
KNOWN = {"127.0.0.1#5053": "encrypted proxy", "1.1.1.1": "Cloudflare", "1.0.0.1": "Cloudflare",
         "8.8.8.8": "Google", "8.8.4.4": "Google", "9.9.9.9": "Quad9", "149.112.112.112": "Quad9"}
ups = [x.strip() for x in sh(PH + "pihole-FTL --config dns.upstreams").strip("[] ").split(",") if x.strip()]
info["upstreams"] = ", ".join(f"{u} ({KNOWN[u]})" if u in KNOWN else u for u in ups)

# Each public service is tested twice every 5 minutes: over encrypted DNS (port 443, what the proxy uses)
# and over ordinary DNS (port 53). The pair shows when a provider fails versus when the line blocks DNS.
PROVIDERS = [
    ("Quad9", "dns.quad9.net", "149.112.112.112", "9.9.9.9"),
    ("Google", "dns.google", "8.8.8.8", "8.8.8.8"),
    ("Cloudflare", "cloudflare-dns.com", "1.1.1.1", "1.1.1.1"),
]
q = struct.pack(">HHHHHH", 0, 0x0100, 1, 0, 0, 0) + b"".join(bytes([len(p)]) + p for p in (b"example", b"com")) + b"\0" + struct.pack(">HH", 1, 1)
qs = base64.urlsafe_b64encode(q).decode().rstrip("=")


def doh_ms(host, addr):
    url = f"https://{host}/dns-query?dns={qs}"
    # three questions over one connection: the first sets it up, the next two show the real answer time
    out = sh(f"curl -s --max-time 6 --resolve {host}:443:{addr} -H 'accept: application/dns-message' "
             f"-w '%{{http_code}} %{{time_total}} %{{time_appconnect}}\\n' -o /dev/null '{url}' -o /dev/null '{url}' -o /dev/null '{url}'")
    times = [float(p[1]) - float(p[2]) for p in (l.split() for l in out.splitlines()) if len(p) == 3 and p[0] == "200"]
    if len(times) >= 2:
        warm = sorted(times[1:])
        return round(warm[len(warm) // 2] * 1000, 1)
    return round(times[0] * 1000, 1) if times else None


def dns53_ms(addr):
    out = sh(f"dig +time=2 +tries=1 @{addr} example.com A")
    if not re.search(r"status: (NOERROR|NXDOMAIN)", out):
        return None
    m = re.search(r"Query time: (\d+)", out)
    return float(m.group(1)) if m else None


probe = {}
upath = os.path.join(BASE, "upstreams.csv")
new_file = not os.path.exists(upath)
with open(upath, "a") as f:
    if new_file:
        f.write("ts,provider,doh_ms,dns53_ms\n")
    for name, host, doh_addr, plain_addr in PROVIDERS:
        d, n = doh_ms(host, doh_addr), dns53_ms(plain_addr)
        probe[name] = (d, n)
        f.write(f"{NOW},{name},{'' if d is None else d},{'' if n is None else n}\n")
# keep about 400 days (3 lines every 5 minutes)
try:
    with open(upath) as f:
        lines = f.readlines()
    if len(lines) > 360000:
        with open(upath + ".tmp", "w") as f:
            f.writelines([lines[0]] + lines[-345000:])
        os.replace(upath + ".tmp", upath)
except OSError:
    pass
info["probe"] = {k: {"doh": v[0], "dns53": v[1]} for k, v in probe.items()}
info["probe_time"] = NOW

TOML = "/etc/dnscrypt-proxy/dnscrypt-proxy.toml"
if any(u.startswith("127.0.0.1#") for u in ups) or os.path.exists(TOML):
    info["proxy_state"] = sh("systemctl is-active dnscrypt-proxy") or "unknown"
    toml = rd(TOML)
    names = re.search(r"^server_names\s*=\s*\[(.*?)\]", toml, re.M)
    names = re.findall(r"""['"]([^'"]+)['"]""", names.group(1)) if names else []
    pretty = {"quad9-ip": "Quad9", "google-ip": "Google", "cloudflare-ip": "Cloudflare"}
    avail = re.findall(r"""^\s*\[static\.['"]([^'"]+)['"]\]""", toml, re.M)
    lb = re.search(r"""^lb_strategy\s*=\s*['"]([^'"]+)['"]""", toml, re.M)
    info["proxy_choice"] = {"available": [{"name": n, "label": pretty.get(n, n), "ms": probe.get(pretty.get(n, n), (None, None))[0],
                                           "used": n in names} for n in avail],
                            "strategy": lb.group(1) if lb else "p2"}
    res = []
    for n in names:
        label = pretty.get(n, n)
        d = probe.get(label, (None, None))[0]
        res.append(f"{label} {d:.0f} ms" if d is not None else f"{label}: no answer")
    info["proxy_servers"] = ", ".join(res)
    info["proxy_measured"] = NOW

# ---- blocklists and the sync fingerprint
GRAVITY = os.path.join(PIHOLE_DIR, "gravity.db")
parts, detail = {}, {}
try:
    con = db(GRAVITY)
    info["gravity_domains"] = con.execute("select count(*) from gravity").fetchone()[0]
    for key, sql in (("lists", "select address, enabled from adlist order by address"),
                     ("rules", "select type, domain, enabled from domainlist order by type, domain"),
                     ("groups", 'select name, enabled from "group" order by name')):
        rows = con.execute(sql).fetchall()
        parts[key] = hashlib.sha256(repr(rows).encode()).hexdigest()[:10]
        # the entries themselves, so the page can say exactly what differs between the two Pis
        TYPES = {0: "allow", 1: "deny", 2: "allow regex", 3: "deny regex"}
        if key == "lists":
            detail[key] = [f"{a}{'' if e else ' (off)'}" for a, e in rows][:400]
        elif key == "rules":
            detail[key] = [f"{TYPES.get(t, t)} {d}{'' if e else ' (off)'}" for t, d, e in rows][:1000]
        else:
            detail[key] = [f"{n}{'' if e else ' (off)'}" for n, e in rows][:200]
    con.close()
except sqlite3.Error:
    info["gravity_domains"] = None
parts["upstreams"] = hashlib.sha256(info["upstreams"].encode()).hexdigest()[:10]
detail["upstreams"] = [u.strip() for u in info["upstreams"].split(",") if u.strip()]
# local DNS records and CNAMEs live in pihole.toml
try:
    import tomllib
    with open(os.path.join(PIHOLE_DIR, "pihole.toml"), "rb") as f:
        toml_all = tomllib.load(f)
    dns = toml_all.get("dns", {})
    # where Pi-hole's own web interface listens, for the link on each card: "80o,443os,[::]:80o" and the like
    ports = [p.strip() for p in str(toml_all.get("webserver", {}).get("port", "80")).split(",") if p.strip() and not p.strip().startswith("[")]
    web = next(((("https" if "s" in p.split(":")[-1].lstrip("0123456789") else "http"), int(re.match(r"(?:[\d.]+:)?(\d+)", p).group(1)))
                for p in sorted(ports, key=lambda p: "s" not in p.split(":")[-1].lstrip("0123456789")) if re.match(r"(?:[\d.]+:)?\d+", p)), ("http", 80))
    if PHC:
        # in Docker the port inside the container is published on another port of the host
        try:
            pub = json.loads(sh(f"docker inspect -f '{{{{json .NetworkSettings.Ports}}}}' {shlex.quote(PHC)}") or "{}") or {}
            host = (pub.get(f"{web[1]}/tcp") or [{}])[0].get("HostPort")
            if host:
                web = (web[0], int(host))
        except (ValueError, IndexError, AttributeError):
            pass
    info["pihole_web"] = {"scheme": web[0], "port": web[1]}
    detail["records"] = sorted(" ".join(str(h).split()) for h in dns.get("hosts", []))
    detail["records"] += sorted("CNAME " + str(c) for c in dns.get("cnameRecords", []))
    parts["records"] = hashlib.sha256(repr(detail["records"]).encode()).hexdigest()[:10]
except (ImportError, OSError, ValueError):
    pass
info["lists_detail"] = detail
try:
    info["gravity_updated"] = int(os.path.getmtime(GRAVITY))
except OSError:
    info["gravity_updated"] = None
fp = load("fp_state.json", {})
if fp.get("parts") != parts:
    fp = {"parts": parts, "since": NOW}
    save("fp_state.json", fp)
info["fp"] = parts
info["fp_since"] = fp["since"]

# nebula-sync runs on the master in Docker; its log shows the last good run and the last error
log = sh("docker logs --since 50h nebula-sync 2>&1 | tail -n 3000", timeout=30)
if log:
    log = re.sub(r"\x1b\[[0-9;]*m", "", log)

    def stamp(line):
        try:
            return int(datetime.datetime.fromisoformat(line.split()[0]).timestamp())
        except (ValueError, IndexError):
            return None
    ok = [stamp(l) for l in log.splitlines() if "Sync completed" in l]
    err = [(stamp(l), l.split(None, 2)[-1][:160]) for l in log.splitlines() if re.search(r"\b(ERR|ERROR|FTL)\b", l)]
    ok = [t for t in ok if t]
    err = [e for e in err if e[0]]
    info["nebula"] = {"last_ok": ok[-1] if ok else None, "last_err": err[-1][0] if err else None,
                      "last_err_text": err[-1][1] if err else None}

# ---- storage health
# SD card: how much is written to it. The counter resets at each boot, so it is added up across boots here.
if sd_disks:
    dev = sd_disks[0]["name"]
    stat = rd(f"/sys/block/{dev}/stat").split()
    sectors = int(stat[6]) if len(stat) > 6 else 0
    boot = rd("/proc/sys/kernel/random/boot_id")
    w = load("sd_writes.json", {"boot": None, "last": 0, "total": 0, "since": NOW, "days": {}})
    delta = sectors - w["last"] if w["boot"] == boot and sectors >= w["last"] else sectors
    w.update(boot=boot, last=sectors)
    w["total"] += delta * 512
    day = time.strftime("%Y-%m-%d", time.localtime(NOW))
    w["days"][day] = w["days"].get(day, 0) + delta * 512
    w["days"] = dict(sorted(w["days"].items())[-31:])
    save("sd_writes.json", w)
    week = [v for k, v in w["days"].items() if k != day][-7:]
    errors = sh(f"dmesg 2>/dev/null | grep -ciE '{dev}.*(error|timeout|fail)|mmc[0-9].*(error|timeout)'")
    info["sd_health"] = {"today_gb": round(w["days"].get(day, 0) / 1e9, 2),
                         "avg_day_gb": round(sum(week) / len(week) / 1e9, 2) if week else None,
                         "total_gb": round(w["total"] / 1e9, 1), "since": w["since"],
                         "errors": int(errors) if errors.isdigit() else None,
                         "log2ram": "log2ram" in sh("mount | grep ' /var/log '")}

# NVMe: the drive reports its own wear, errors and lifetime writes
if nvme:
    try:
        s = json.loads(sh("nvme smart-log /dev/nvme0 -o json") or "{}")
    except ValueError:
        s = {}
    if s:
        used = s.get("percent_used", s.get("percentage_used"))
        units = s.get("data_units_written")
        info["ssd_health"] = {
            "used_pct": used, "spare_pct": s.get("avail_spare"), "media_errors": s.get("media_errors"),
            "critical_warning": s.get("critical_warning"), "unsafe_shutdowns": s.get("unsafe_shutdowns"),
            "power_on_hours": s.get("power_on_hours"),
            "written_tb": round(units * 512000 / 1e12, 2) if isinstance(units, (int, float)) else None,
        }
    else:
        info["ssd_health"] = {"missing_tool": True}

# ---- the web service runs as nobody and counts queries for any period straight from the query
# database. Say where that database is, and give nobody read access to that one file only.
FTLDB = os.path.join(PIHOLE_DIR, "pihole-FTL.db")
try:
    with open(os.path.join(BASE, "ftl_db"), "w") as f:
        f.write(FTLDB + "\n")
    os.chmod(os.path.join(BASE, "ftl_db"), 0o644)
except OSError:
    pass
if os.path.exists(FTLDB) and shutil.which("setfacl"):
    dmode = os.stat(PIHOLE_DIR).st_mode
    if not dmode & 0o001:
        sh(f"setfacl -m u:nobody:x {shlex.quote(PIHOLE_DIR)}")
    for f in (FTLDB, FTLDB + "-wal", FTLDB + "-shm"):
        if os.path.exists(f) and not os.stat(f).st_mode & 0o004 and "user:nobody:r" not in sh(f"getfacl -p {shlex.quote(f)}"):
            sh(f"setfacl -m u:nobody:r {shlex.quote(f)}")

# ---- what Pi-hole did today, read from its own query database
BLOCKED = (1, 4, 5, 6, 7, 8, 9, 10, 11, 15, 16, 18)
lt = time.localtime(NOW)
midnight = int(time.mktime((lt.tm_year, lt.tm_mon, lt.tm_mday, 0, 0, 0, 0, 0, -1)))
try:
    con = db(os.path.join(PIHOLE_DIR, "pihole-FTL.db"))
    inb = ",".join(map(str, BLOCKED))
    total, blocked = con.execute(
        f"select count(*), sum(status in ({inb})) from queries where timestamp >= ?", (midnight,)).fetchone()
    top_blocked = con.execute(
        f"select domain, count(*) c from queries where timestamp >= ? and status in ({inb}) group by domain order by c desc limit 5",
        (midnight,)).fetchall()
    top_clients = con.execute(
        "select client, count(*) c from queries where timestamp >= ? group by client order by c desc limit 5",
        (midnight,)).fetchall()
    names = {}
    try:
        for ip, name in con.execute("select ip, name from network_addresses where name is not null and name != ''"):
            names[ip] = name
    except sqlite3.Error:
        pass
    con.close()
    info["stats"] = {
        "total": total or 0, "blocked": blocked or 0,
        "top_blocked": [[d, c] for d, c in top_blocked],
        "top_clients": [[names.get(ip, ip), ip, c] for ip, c in top_clients],
    }
except sqlite3.Error as e:
    info["stats"] = {"error": str(e)[:120]}

# ---- cooling, network link and power source
fan = "none detected"
for cd in sorted(os.listdir("/sys/class/thermal")) if os.path.isdir("/sys/class/thermal") else []:
    if cd.startswith("cooling_device"):
        t = rd(f"/sys/class/thermal/{cd}/type")
        if "fan" in t:
            cur, mx = rd(f"/sys/class/thermal/{cd}/cur_state"), rd(f"/sys/class/thermal/{cd}/max_state")
            fan = ("Active Cooler" if t == "pwm-fan" and "Raspberry Pi 5" in info["model"] else t) + (f", level {cur} of {mx}" if cur and mx else "")
            break
info["fan"] = fan
# the network port the default route uses (eth0 on a Pi, enp1s0 and the like elsewhere)
m = re.search(r"\bdev (\S+)", sh("ip route show default"))
nic = m.group(1) if m else "eth0"
speed, duplex = rd(f"/sys/class/net/{nic}/speed"), rd(f"/sys/class/net/{nic}/duplex")
if os.path.isdir(f"/sys/class/net/{nic}/wireless"):
    info["link"] = f"Wi-Fi ({nic})"
elif speed.lstrip("-").isdigit() and int(speed) > 0:
    info["link"] = f"{int(speed)} Mb/s, {duplex} duplex" + ("" if nic == "eth0" else f" ({nic})")
else:
    info["link"] = "not connected" if rd(f"/sys/class/net/{nic}/operstate") != "up" else "up"
hat, vendor = rd("/proc/device-tree/hat/product"), rd("/proc/device-tree/hat/vendor")
if IS_PI:
    info["power_source"] = f"{vendor} {hat}".strip() if hat else "not reported (no HAT with an ID chip)"
else:
    info["power_source"] = "mains" if not os.path.isdir("/sys/class/power_supply/BAT0") else "battery or mains"

# ---- board, memory and boot firmware
cpuinfo = rd("/proc/cpuinfo")
MAKERS = {0: "Sony UK", 1: "Egoman", 2: "Embest", 3: "Sony Japan", 4: "Embest", 5: "Stadium"}
PROCS = {0: "BCM2835", 1: "BCM2836", 2: "BCM2837", 3: "BCM2711", 4: "BCM2712"}
RAM = {"BCM2712": ("LPDDR4X", "4267 MT/s"), "BCM2711": ("LPDDR4", "3200 MT/s"), "BCM2837": ("LPDDR2", None),
       "BCM2836": ("LPDDR2", None), "BCM2835": ("SDRAM", None)}
m = re.search(r"^Revision\s*:\s*([0-9a-fA-F]+)", cpuinfo, re.M)
if IS_PI and m and int(m.group(1), 16) & (1 << 23):
    code = int(m.group(1), 16)
    proc = PROCS.get((code >> 12) & 0xF, "")
    info["board"] = f"revision 1.{code & 0xF}, made by {MAKERS.get((code >> 16) & 0xF, 'an unknown factory')} (code {m.group(1).lower()})"
    kind, rated = RAM.get(proc, ("", None))
    cfg = re.search(r"=(\d+)", sh("vcgencmd get_config sdram_freq"))
    parts_ = [kind] if kind else []
    if rated:
        parts_.append(f"rated {rated}")
    if cfg and int(cfg.group(1)) > 0:
        parts_.append(f"clock set to {cfg.group(1)} MHz")
    info["ram"] = ", ".join(parts_)
    boot = sh("vcgencmd bootloader_version").splitlines()
    if boot and re.match(r"\d{4}/\d{2}/\d{2}", boot[0]):
        try:
            info["bootloader"] = datetime.datetime.strptime(boot[0][:10], "%Y/%m/%d").strftime("%-d %b %Y")
        except ValueError:
            pass
    info["board_year_note"] = "the Pi does not record when it was made"
    # boot firmware updates (Pi 4 and Pi 5 keep it on a chip on the board)
    if shutil.which("rpi-eeprom-update"):
        out = sh("rpi-eeprom-update", timeout=60)
        cur = re.search(r"CURRENT:.*\((\d+)\)", out)
        new = re.search(r"LATEST:.*\((\d+)\)", out)
        state = "update available" if "update available" in out else "up to date" if "up to date" in out else ""
        if state:
            info["eeprom"] = {"state": state, "current": int(cur.group(1)) if cur else None,
                              "latest": int(new.group(1)) if new else None}
elif not IS_PI:
    bv, bn = rd("/sys/class/dmi/id/board_vendor"), rd("/sys/class/dmi/id/board_name")
    bios = rd("/sys/class/dmi/id/bios_date")
    info["board"] = " ".join(x for x in (bv, bn) if x and "Default string" not in x) or "not reported"
    if bios:
        info["bootloader"] = f"firmware dated {bios}"
    dmi = sh("dmidecode -t memory 2>/dev/null")
    for block in dmi.split("\n\n"):
        if "Memory Device" in block and not re.search(r"Size:\s*No Module", block):
            t = re.search(r"^\s*Type:\s*(\S+)", block, re.M)
            s = re.search(r"^\s*Configured Memory Speed:\s*(\d+ MT/s)", block, re.M) or re.search(r"^\s*Speed:\s*(\d+ MT/s)", block, re.M)
            mk = re.search(r"^\s*Manufacturer:\s*(.+)", block, re.M)
            info["ram"] = ", ".join(x for x in [t.group(1) if t else "", f"running at {s.group(1)}" if s else "",
                                                mk.group(1).strip() if mk and "Unknown" not in mk.group(1) else ""] if x)
            break
    if "ram" not in info and not shutil.which("dmidecode"):
        info["ram"] = "install dmidecode to see the memory type"

# ---- SSD and SD card: who made them, what kind they are, how fast they are connected
GEN = {"2.5": 1, "5.0": 2, "8.0": 3, "16.0": 4, "32.0": 5, "64.0": 6}
LANE_MBS = {1: 250, 2: 500, 3: 985, 4: 1969, 5: 3938, 6: 7563}     # usable MB/s per PCIe lane


def pcie_link(dev, which):
    m = re.match(r"([\d.]+) GT/s", rd(f"{dev}/{which}_link_speed"))
    w = rd(f"{dev}/{which}_link_width")
    if not m or not w.isdigit() or m.group(1) not in GEN:
        return None
    g = GEN[m.group(1)]
    return {"gen": g, "lanes": int(w), "mbs": LANE_MBS[g] * int(w)}


if os.path.isdir("/sys/class/nvme/nvme0"):
    dev = os.path.realpath("/sys/class/nvme/nvme0/device")
    try:
        idc = json.loads(sh("nvme id-ctrl /dev/nvme0 -o json") or "{}")
    except ValueError:
        idc = {}
    slot = os.path.basename(dev)
    maker = ""
    try:
        f_ = shlex.split(sh(f"lspci -mm -s {slot}"))
        maker = f_[2] if len(f_) > 2 else ""
    except ValueError:
        pass
    v = idc.get("ver") or 0
    frmw = idc.get("frmw") or 0
    info["ssd_detail"] = {
        "maker": maker, "model": (idc.get("mn") or rd("/sys/class/nvme/nvme0/model")).strip(),
        "firmware": (idc.get("fr") or rd("/sys/class/nvme/nvme0/firmware_rev")).strip(),
        "fw_slots": (frmw >> 1) & 0x7 or None, "nvme": f"{v >> 16}.{(v >> 8) & 0xFF}" if v else "",
        "now": pcie_link(dev, "current"), "max": pcie_link(dev, "max"),
    }

SD_MAKERS = {0x01: "Panasonic", 0x02: "Toshiba (Kioxia)", 0x03: "SanDisk", 0x1b: "Samsung", 0x1d: "ADATA", 0x27: "Phison",
             0x28: "Lexar", 0x31: "Silicon Power", 0x41: "Kingston", 0x74: "Transcend", 0x76: "Patriot", 0x82: "Sony"}
SD_MODES = [("sdr104", "UHS-I SDR104", 104), ("ddr50", "UHS-I DDR50", 50), ("sdr50", "UHS-I SDR50", 50),
            ("sdr25", "UHS-I SDR25", 25), ("sdr12", "UHS-I SDR12", 12.5), ("high-speed", "High Speed", 25), ("legacy", "Default Speed", 12.5)]
if sd_disks:
    dev = sd_disks[0]["name"]
    cd = os.path.realpath(f"/sys/block/{dev}/device")
    if rd(f"{cd}/type") == "SD":
        sd = {"product": rd(f"{cd}/name"), "date": rd(f"{cd}/date"), "oem": ""}
        try:
            mid = int(rd(f"{cd}/manfid"), 16)
            sd["maker"] = SD_MAKERS.get(mid, f"maker code 0x{mid:02x}")
        except ValueError:
            pass
        try:
            oem = bytes.fromhex(rd(f"{cd}/oemid")[2:].rjust(4, "0")).decode("ascii")
            sd["oem"] = oem if oem.isalnum() else ""
        except ValueError:
            pass
        gb = int(sd_disks[0].get("size") or 0) / 1e9
        sd["kind"] = "SDXC" if gb > 33 else "SDHC" if gb > 2.1 else "SD"
        # the card's status register holds its speed class, UHS speed grade, video class and app performance class
        ssr = rd(f"{cd}/ssr")
        if len(ssr) >= 64:
            b = bytes.fromhex(ssr[:64])
            cls = {0: None, 1: 2, 2: 4, 3: 6, 4: 10}.get(b[8])
            uhs, vid, app = b[14] >> 4, b[15], b[21] & 0x0F
            sd["classes"] = [x for x in [f"Class {cls}" if cls else "", f"U{uhs}" if uhs else "", f"V{vid}" if vid else "", f"A{app}" if app else ""] if x]
            sd["min_write"] = max([cls or 0, 10 if uhs == 1 else 30 if uhs == 3 else 0, vid or 0]) or None
        # how the Pi runs the card right now (debugfs, readable by root)
        host = os.path.basename(os.path.dirname(cd))
        ios = rd(f"/sys/kernel/debug/{host}/ios").lower()
        m = re.search(r"timing spec:\s*\d+\s*\(([^)]*)\)", ios)
        if m:
            sd["mode"] = next(({"name": n, "mbs": s} for k, n, s in SD_MODES if k in m.group(1)), {"name": m.group(1), "mbs": None})
        info["sd_detail"] = sd

# ---- peripherals
USB_SPEED = {"1.5": "USB 1 low speed", "12": "USB 1.1 (12 Mb/s)", "480": "USB 2.0 (480 Mb/s)", "5000": "USB 3 (5 Gb/s)",
             "10000": "USB 3 (10 Gb/s)", "20000": "USB 3 (20 Gb/s)"}
USB_KIND = {"01": "audio", "02": "communications", "03": "keyboard, mouse or other input", "06": "camera or scanner",
            "07": "printer", "08": "storage", "0a": "communications", "0b": "smart card reader", "0e": "video",
            "e0": "wireless (Bluetooth or Wi-Fi)", "ef": "multi function", "ff": "vendor specific"}
periph = {}
usb = []
ub = "/sys/bus/usb/devices"
for d in sorted(os.listdir(ub)) if os.path.isdir(ub) else []:
    p_ = f"{ub}/{d}"
    if ":" in d or d.startswith("usb") or rd(f"{p_}/bDeviceClass") == "09":
        continue                                   # interfaces, root hubs and hubs are not devices you plugged in
    vid, pid = rd(f"{p_}/idVendor"), rd(f"{p_}/idProduct")
    name = " ".join(x for x in (rd(f"{p_}/manufacturer"), rd(f"{p_}/product")) if x)
    if not name:
        m = re.search(r"ID \S+ (.+)", sh(f"lsusb -d {vid}:{pid}"))
        name = m.group(1).strip() if m else f"USB device {vid}:{pid}"
    kinds = sorted({USB_KIND.get(rd(f"{ub}/{i}/bInterfaceClass"), "") for i in os.listdir(ub) if i.startswith(d + ":")} - {""})
    detail = [USB_SPEED.get(rd(f"{p_}/speed"), rd(f"{p_}/speed") + " Mb/s")]
    if kinds:
        detail.append(", ".join(kinds))
    if rd(f"{p_}/bMaxPower"):
        detail.append(f"draws up to {rd(f'{p_}/bMaxPower')}")
    detail.append(f"id {vid}:{pid}")
    usb.append({"name": name, "detail": ", ".join(detail)})
periph["usb"] = usb
pcie = []
for line in sh("lspci -mm").splitlines():
    try:
        f_ = shlex.split(line)
    except ValueError:
        continue
    if len(f_) >= 4 and "bridge" not in f_[1].lower():
        pcie.append({"name": f"{f_[2]} {f_[3]}", "detail": f_[1]})
periph["pcie"] = pcie
if hat:
    periph["hat"] = [{"name": f"{vendor} {hat}".strip(), "detail": f"version {rd('/proc/device-tree/hat/product_ver')}" if rd("/proc/device-tree/hat/product_ver") else ""}]
else:
    periph["hat"] = []


def edid_name(path):
    try:
        e = open(path, "rb").read()
    except OSError:
        return ""
    for o in (54, 72, 90, 108):
        if len(e) >= o + 18 and e[o:o + 3] == b"\0\0\0" and e[o + 3] == 0xFC:
            return e[o + 5:o + 18].split(b"\n")[0].decode(errors="ignore").strip()
    return ""


displays = []
drm = "/sys/class/drm"
for c_ in sorted(os.listdir(drm)) if os.path.isdir(drm) else []:
    if "-" in c_ and rd(f"{drm}/{c_}/status") == "connected":
        mode = (rd(f"{drm}/{c_}/modes").splitlines() or [""])[0]
        displays.append({"name": edid_name(f"{drm}/{c_}/edid") or "display", "detail": ", ".join(x for x in (c_.split("-", 1)[1], mode) if x)})
periph["displays"] = displays
cams = []
tool = shutil.which("rpicam-hello") or shutil.which("libcamera-hello")
if tool:
    for line in sh(f"{tool} --list-cameras -n -t 1", timeout=10).splitlines():
        m = re.match(r"\s*(\d+)\s*:\s*(\S+)\s*\[([^\]]+)\]", line)
        if m:
            cams.append({"name": m.group(2), "detail": m.group(3).split(" (")[0]})
periph["cameras"] = cams


def blocked(kind):
    for r_ in os.listdir("/sys/class/rfkill") if os.path.isdir("/sys/class/rfkill") else []:
        if rd(f"/sys/class/rfkill/{r_}/type") == kind:
            return rd(f"/sys/class/rfkill/{r_}/soft") == "1" or rd(f"/sys/class/rfkill/{r_}/hard") == "1"
    return None


wifi = []
for n_ in sorted(os.listdir("/sys/class/net")):
    if os.path.isdir(f"/sys/class/net/{n_}/wireless"):
        state = "switched off" if blocked("wlan") else ("connected" if rd(f"/sys/class/net/{n_}/operstate") == "up" else "on, not connected")
        m = re.search(rf"^\s*{re.escape(n_)}:\s*\S+\s+\S+\s+(-?\d+)", rd("/proc/net/wireless"), re.M)
        wifi.append({"name": n_, "detail": state + (f", signal {m.group(1)} dBm" if m and state == "connected" else "")})
periph["wifi"] = wifi
bt = []
if os.path.isdir("/sys/class/bluetooth"):
    for h_ in sorted(os.listdir("/sys/class/bluetooth")):
        if ":" not in h_:
            bt.append({"name": h_, "detail": "switched off" if blocked("bluetooth") else "on"})
periph["bluetooth"] = bt
nics = []
for n_ in sorted(os.listdir("/sys/class/net")):
    if os.path.exists(f"/sys/class/net/{n_}/device") and not os.path.isdir(f"/sys/class/net/{n_}/wireless"):
        sp = rd(f"/sys/class/net/{n_}/speed")
        up_ = rd(f"/sys/class/net/{n_}/operstate") == "up"
        nics.append({"name": n_, "detail": (f"{int(sp)} Mb/s" if up_ and sp.lstrip("-").isdigit() and int(sp) > 0 else "up" if up_ else "not connected")})
periph["network"] = nics
info["peripherals"] = periph

# ---- Docker containers on this machine, and whether Docker Compose manages them (then they can be updated)
cont = []
if shutil.which("docker"):
    fmt = '{{.Names}}|{{.Image}}|{{.Status}}|{{.Label "com.docker.compose.project"}}'
    for line in sh(f"docker ps --format '{fmt}'", timeout=20).splitlines():
        f_ = line.split("|")
        if len(f_) == 4:
            cont.append({"name": f_[0], "image": f_[1], "status": f_[2], "compose": f_[3]})
info["containers"] = cont

# ---- nebula-sync: where it sends to, how often, and how its last sync went. Passwords are never read out.
neb = None
for c in cont:
    if "nebula-sync" in c["image"].lower():
        neb = {"name": c["name"], "status": c["status"]}
        break
if neb is None and shutil.which("docker"):
    for line in sh("docker ps -a --format '{{.Names}}|{{.Image}}|{{.Status}}'", timeout=20).splitlines():
        f_ = line.split("|")
        if len(f_) == 3 and "nebula-sync" in f_[1].lower():
            neb = {"name": f_[0], "status": f_[2]}
            break
if neb:
    env = {}
    try:
        for kv in json.loads(sh(f"docker inspect -f '{{{{json .Config.Env}}}}' {shlex.quote(neb['name'])}") or "[]"):
            k, _, v = kv.partition("=")
            env[k] = v
    except ValueError:
        pass
    hosts = lambda v: [x.split("|")[0].strip() for x in v.split(",") if x.strip()]
    neb["running"] = neb["status"].startswith("Up")
    neb["cron"] = env.get("CRON", "")
    neb["full"] = env.get("FULL_SYNC", "").lower() == "true"
    neb["primary"] = (hosts(env.get("PRIMARY", "")) or [""])[0]
    neb["replicas"] = hosts(env.get("REPLICAS", ""))
    stamp = lambda l: int(datetime.datetime.fromisoformat(l.split()[0][:19] + "+00:00").timestamp())
    for line in sh(f"docker logs -t --tail 500 {shlex.quote(neb['name'])} 2>&1", timeout=20).splitlines():
        try:
            if "Sync completed" in line:
                neb["last_ok"] = stamp(line)
            elif "Sync failed" in line or re.search(r' (ERR|FTL) |"level":"(error|fatal)"', line):
                neb["last_fail"] = stamp(line)
                neb["last_error"] = re.sub(r'\|[^ ,"]+', "|***", line.split(" ", 1)[-1])[:160]
        except ValueError:
            pass
info["nebula"] = neb

# ---- keepalived: running or not, and the state it reported last (main, backup or fault)
if shutil.which("keepalived") or os.path.exists("/etc/keepalived/keepalived.conf"):
    ka = {"active": sh("systemctl is-active keepalived") == "active", "ours": False, "state": None, "since": None}
    try:
        ka["ours"] = "# Written by DNS Pair Watch." in open("/etc/keepalived/keepalived.conf").read(4000)
    except OSError:
        pass
    try:
        k = json.load(open(os.path.join(WWW, "keepalived.json")))
        ka["state"], ka["since"] = k.get("state"), k.get("since")
    except (OSError, ValueError):
        pass
    info["keepalived"] = ka
else:
    info["keepalived"] = None

# ---- backup destinations: the public half of the key rsync uses, and the cloud remotes rclone knows
try:
    targets = json.load(open(os.path.join(BASE, "conf", "backup_targets.json"))).get("targets", [])
except (OSError, ValueError):
    targets = []
key = os.path.join(BASE, "ssh", "id_ed25519")
if any(t.get("type") == "rsync" for t in targets) and not os.path.exists(key):
    os.makedirs(os.path.dirname(key), mode=0o700, exist_ok=True)
    sh(f"ssh-keygen -q -t ed25519 -N '' -C 'dns-pair-watch backup {socket.gethostname()}' -f {key}")
info["backup_ssh_pub"] = rd(key + ".pub") if os.path.exists(key + ".pub") else ""
info["rclone_remotes"] = [r.rstrip(":") for r in sh("rclone listremotes 2>/dev/null").split()] if shutil.which("rclone") else None
info["smbclient"] = bool(shutil.which("smbclient"))

tmp = os.path.join(WWW, "info.json.tmp")
with open(tmp, "w") as f:
    json.dump(info, f)
os.chmod(tmp, 0o644)
os.replace(tmp, os.path.join(WWW, "info.json"))
DPW_INFO
cat > /usr/local/bin/dnspairwatch-gravity <<'DPW_GRAVITY'
#!/bin/bash
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
# Runs a gravity update when the dashboard asks for one (started by dnspairwatch-gravity.path as root)
. /usr/local/lib/dnspairwatch/common.sh
D=/var/lib/dnspairwatch
S=$D/www/gravity.json
rm -f "$D/spool/gravity.request"
start=$(date +%s)
echo "{\"state\":\"running\",\"started\":$start}" > "$S.tmp" && mv "$S.tmp" "$S" && chmod 644 "$S"
if ph -g > "$D/gravity.log" 2>&1; then st=done; else st=failed; fi
n=$(ftl sqlite3 /etc/pihole/gravity.db "select count(*) from gravity;" 2>/dev/null | tr -dc 0-9)
echo "{\"state\":\"$st\",\"started\":$start,\"finished\":$(date +%s),\"domains\":${n:-0}}" > "$S.tmp" && mv "$S.tmp" "$S" && chmod 644 "$S"
python3 /usr/local/lib/dnspairwatch/dpw_sec.py audit task.result "$st" "" "gravity has ${n:-0} domains" gravity || true
/usr/bin/python3 /usr/local/bin/dnspairwatch-info || true
DPW_GRAVITY
cat > /usr/local/bin/dnspairwatch-refresh <<'DPW_REFRESH'
#!/bin/bash
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
# Takes a fresh reading when the dashboard asks for one (started by dnspairwatch-refresh.path as root)
rm -f /var/lib/dnspairwatch/spool/refresh.request
/usr/local/bin/dnspairwatch-collect
/usr/bin/python3 /usr/local/bin/dnspairwatch-info
DPW_REFRESH
cat > /usr/local/bin/dnspairwatch-action <<'DPW_ACTION'
#!/bin/bash
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
# Runs a maintenance task the dashboard asked for (started by dnspairwatch-action.path as root):
# pihole-up, apt-update, apt-upgrade, eeprom-update, docker-update, dpw-update, nebula-sync, reboot or backup.
# Every task that can interrupt DNS only starts when another Pi of the same site answers DNS, so the network is never
# left without one. The server fills in those Pis from the settings, as a comma separated list.
. /usr/local/lib/dnspairwatch/common.sh
D=/var/lib/dnspairwatch
S=$D/www/action.json
R=$D/spool/action.request
LOG=$D/action.log
req=$(cat "$R" 2>/dev/null)
rm -f "$R"
field() { echo "$req" | python3 -c "import json,sys; print(json.load(sys.stdin).get('$1',''))" 2>/dev/null; }
action=$(field action)
peer=$(field peer | tr -dc '0-9a-fA-F.:,')
shared=$(field shared_ip | tr -dc '0-9a-fA-F.:')
user=$(field user | tr -dc 'a-z0-9._-')
SEC=/usr/local/lib/dnspairwatch/dpw_sec.py
# every task ends with its result in the audit trail, whichever way the script leaves
audit_result() {
  python3 - "$S" "$SEC" "$user" <<'PY' 2>/dev/null || true
import json, subprocess, sys
try:
    d = json.load(open(sys.argv[1]))
except (OSError, ValueError):
    sys.exit(0)
if d.get("state") in ("done", "failed", "refused", "restarting"):
    subprocess.run(["python3", sys.argv[2], "audit", "task.result", d["state"], sys.argv[3], d.get("note", ""), d.get("action", "")])
PY
}
trap audit_result EXIT
servers=$(echo "$req" | python3 -c 'import json, re, sys
s = json.load(sys.stdin).get("servers") or []
print(",".join(x for x in s if isinstance(x, str) and re.fullmatch(r"[A-Za-z0-9._-]{1,40}", x)))' 2>/dev/null)
state() {
  python3 - "$S" "$@" <<'PY'
import json, os, sys
d = {}
for a in sys.argv[2:]:
    k, v = a.split("=", 1)
    d[k] = int(v) if v.isdigit() else v
json.dump(d, open(sys.argv[1] + ".tmp", "w"))
os.chmod(sys.argv[1] + ".tmp", 0o644)
os.replace(sys.argv[1] + ".tmp", sys.argv[1])
PY
}
probe() { dig +time=3 +tries=2 @"$1" "chk$RANDOM$RANDOM.google.com" 2>/dev/null | grep -qE 'status: (NXDOMAIN|NOERROR)'; }
# true when at least one of the Pis in the comma separated list answers DNS
probe_any() { local a; for a in ${1//,/ }; do probe "$a" && return 0; done; return 1; }
# true when every Pi in the list answers DNS
probe_all() { local a; for a in ${1//,/ }; do probe "$a" || return 1; done; return 0; }
versions() { ph -v 2>/dev/null | awk '/version is/ {printf "%s %s, ", $1, $4}' | sed 's/, $//'; }
case "$action" in pihole-up|apt-update|apt-upgrade|eeprom-update|docker-update|dpw-update|proxy-servers|nebula-sync|reboot|backup|backup-test|failover-drill) ;; *) exit 0 ;; esac
dest=$(field dest | tr -dc 'a-z0-9' | cut -c1-8)
start=$(date +%s)
if [ "$action" != backup ] && [ "$action" != backup-test ] && [ "$action" != dpw-update ] && { [ -z "$peer" ] || ! probe_any "$peer"; }; then
  state action=$action state=refused started=$start finished=$(date +%s) "note=no other Pi at this site (${peer:-none set up}) is answering DNS, so nothing was changed"
  exit 0
fi
if [ "$action" = pihole-up ] && [ -n "$PH_CONTAINER" ]; then
  state action=$action state=refused started=$start finished=$(date +%s) "note=Pi-hole runs in the Docker container $PH_CONTAINER, which is updated by pulling a new image, not with pihole -up"
  exit 0
fi
if [ "$action" = reboot ]; then
  # the state is written first, the next details run after the restart marks it done with the time it took
  state action=reboot state=restarting started=$start
  sync
  systemctl reboot
  exit 0
fi
if [ "$action" = dpw-update ]; then
  # download the latest release, check that it is our installer, then hand over to a runner so this file can be replaced
  state action=$action state=running started=$start
  U=$D/update-install.sh
  if ! curl -fsSL --max-time 180 -o "$U" https://github.com/JZep2025/DNS-Pair-Watch/releases/latest/download/install.sh; then
    state action=$action state=failed started=$start finished=$(date +%s) "note=could not download the latest release from GitHub"; exit 0
  fi
  if ! head -n 3 "$U" | grep -q "DNS Pair Watch for Pi-hole, installer version" || ! bash -n "$U"; then
    rm -f "$U"; state action=$action state=failed started=$start finished=$(date +%s) "note=the downloaded file is not a DNS Pair Watch installer"; exit 0
  fi
  # the signature must come from the release key that was installed with this version, not from the download
  AS=/usr/local/lib/dnspairwatch/allowed_signers
  if ! curl -fsSL --max-time 60 -o "$U.sig" https://github.com/JZep2025/DNS-Pair-Watch/releases/latest/download/install.sh.sig; then
    rm -f "$U"; state action=$action state=failed started=$start finished=$(date +%s) "note=the latest release has no signature file, so it was not installed"; exit 0
  fi
  if ! ssh-keygen -Y verify -f "$AS" -I dpw-release -n dpw-release -s "$U.sig" < "$U" >> "$LOG" 2>&1; then
    rm -f "$U" "$U.sig"; state action=$action state=failed started=$start finished=$(date +%s) "note=the signature of the latest release does not match the release key, so it was not installed"; exit 0
  fi
  rm -f "$U.sig"
  new=$(head -n 3 "$U" | grep -oE 'installer version [0-9]+' | grep -oE '[0-9]+')
  old=$(python3 -c 'import json; print(json.load(open("/var/lib/dnspairwatch/www/version.json"))["version"])' 2>/dev/null)
  cat > "$D/update-run.sh" <<RUN
#!/bin/bash
if bash "$U" > "$LOG" 2>&1 < /dev/null; then st=done; note="updated from version $old to $new, signature verified"; else st=failed; note="the installer failed, see $LOG"; fi
python3 /usr/local/lib/dnspairwatch/dpw_sec.py audit task.result "\$st" "$user" "\$note" dpw-update || true
python3 - "$S" "\$st" "\$note" <<'PY'
import json, os, sys, time
json.dump({"action": "dpw-update", "state": sys.argv[2], "started": $start, "finished": int(time.time()), "note": sys.argv[3]}, open(sys.argv[1] + ".tmp", "w"))
os.chmod(sys.argv[1] + ".tmp", 0o644)
os.replace(sys.argv[1] + ".tmp", sys.argv[1])
PY
rm -f "$U" "$D/update-run.sh"
RUN
  trap - EXIT
  exec bash "$D/update-run.sh"
fi
if [ "$action" = eeprom-update ] && ! command -v rpi-eeprom-update >/dev/null 2>&1; then
  state action=$action state=refused started=$start finished=$(date +%s) "note=this machine has no boot firmware chip that rpi-eeprom-update can update"
  exit 0
fi
state action=$action state=running started=$start
note=
before=
after=
case "$action" in
  pihole-up)
    before=$(versions)
    if timeout 1800 ph -up > "$LOG" 2>&1; then st=done; else st=failed; fi
    sleep 20
    after=$(versions)
    probe 127.0.0.1 || { st=failed; note="DNS is not answering after the upgrade, see $LOG"; }
    ;;
  apt-update)
    if timeout 900 apt-get update > "$LOG" 2>&1; then st=done; else st=failed; fi
    ;;
  apt-upgrade)
    export DEBIAN_FRONTEND=noninteractive
    if timeout 900 apt-get update > "$LOG" 2>&1 && timeout 2700 apt-get -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold full-upgrade >> "$LOG" 2>&1; then st=done; else st=failed; fi
    probe 127.0.0.1 || { st=failed; note="DNS is not answering after the update, see $LOG"; }
    [ -f /var/run/reboot-required ] && note="${note:+$note. }a restart is needed to finish (sudo reboot)"
    ;;
  eeprom-update)
    if timeout 300 rpi-eeprom-update -a > "$LOG" 2>&1; then
      if grep -q "pending" "$LOG"; then
        # the new firmware is written to the chip during the restart, the next details run reports the new date
        state action=$action state=restarting started=$start "note=writing the new boot firmware during a restart"
        sync
        systemctl reboot
        exit 0
      fi
      st=done; note="the boot firmware was already up to date"
    else
      st=failed
    fi
    ;;
  docker-update)
    # every Docker Compose project with a running container: pull newer images and recreate what changed
    : > "$LOG"
    n=0
    st=done
    while IFS='|' read -r dir files; do
      [ -n "$dir" ] && [ -d "$dir" ] || continue
      args=()
      IFS=, read -ra fl <<< "$files"
      for f in "${fl[@]}"; do [ -n "$f" ] && args+=(-f "$f"); done
      if docker compose version >/dev/null 2>&1; then dc=(docker compose); else dc=(docker-compose); fi
      echo "== $dir" >> "$LOG"
      (cd "$dir" && timeout 900 "${dc[@]}" "${args[@]}" pull && timeout 600 "${dc[@]}" "${args[@]}" up -d) >> "$LOG" 2>&1 || st=failed
      n=$((n + 1))
    done < <(docker ps --format '{{.Label "com.docker.compose.project.working_dir"}}|{{.Label "com.docker.compose.project.config_files"}}' 2>/dev/null | sort -u)
    if [ "$n" = 0 ]; then
      st=failed; note="no container here is managed by Docker Compose, so there is nothing it can update"
    else
      docker image prune -f >> "$LOG" 2>&1 || true
      sleep 15
      probe 127.0.0.1 || { st=failed; note="DNS is not answering after the container update, see $LOG"; }
      [ "$st" = done ] && note="$n Docker Compose project(s) updated"
    fi
    ;;
  failover-drill)
    # proves the handover: pause keepalived here, time how long until the other Pi answers on the shared
    # address, then resume keepalived and time the way back. keepalived is always resumed, whatever happens.
    VIP=$shared
    [ -n "$VIP" ] || VIP=$(python3 /usr/local/lib/dnspairwatch/dpw_cfg.py me 2>/dev/null | python3 -c 'import json, sys; print(json.load(sys.stdin).get("shared_ip") or "")' 2>/dev/null)
    has_vip() { ip -o addr show 2>/dev/null | grep -qF " $VIP/"; }
    answers() { dig +time=1 +tries=1 @"$VIP" pi.hole A 2>/dev/null | grep -qE 'status: (NOERROR|NXDOMAIN)'; }
    ms() { date +%s%3N; }
    : > "$LOG"
    if [ -z "$VIP" ]; then st=failed; note="no shared address is set, so there is no failover to test"
    elif ! systemctl is-active --quiet keepalived; then st=failed; note="keepalived is not running on this Pi"
    elif ! has_vip; then st=failed; note="this Pi does not hold $VIP right now, run the drill on the Pi that does"
    else
      trap 'systemctl start keepalived >/dev/null 2>&1; audit_result' EXIT
      t0=$(ms); systemctl stop keepalived >> "$LOG" 2>&1
      gone=; took=
      for k in $(seq 1 120); do
        has_vip || gone=1
        if [ -n "$gone" ] && answers; then took=$(( $(ms) - t0 )); break; fi
        sleep 0.5
      done
      sleep 5
      ok_later=; answers && ok_later=1
      t1=$(ms); systemctl start keepalived >> "$LOG" 2>&1
      back=
      for k in $(seq 1 120); do
        if has_vip && answers; then back=$(( $(ms) - t1 )); break; fi
        sleep 0.5
      done
      if [ -z "$took" ]; then st=failed; note="the other Pi did not answer on $VIP within 60 seconds of the pause, keepalived is running here again"
      elif [ -z "$ok_later" ]; then st=failed; note="the other Pi took $VIP after $((took / 1000)).$(( took % 1000 / 100 )) s but stopped answering"
      else
        st=done
        note="handover in $((took / 1000)).$(( took % 1000 / 100 )) s, "
        if [ -n "$back" ]; then note="${note}back on this Pi $((back / 1000)).$(( back % 1000 / 100 )) s after keepalived resumed"
        else note="${note}$VIP stays on the other Pi (keepalived without preemption), DNS answers"; fi
      fi
      python3 - "$D/www/drills.json" "$st" "$start" "${took:-}" "${back:-}" "$note" "$user" <<'PY'
import json, os, sys
p = sys.argv[1]
try:
    d = json.load(open(p))
except (OSError, ValueError):
    d = []
num = lambda v: int(v) if v.isdigit() else None
d.append({"when": int(sys.argv[3]), "ok": sys.argv[2] == "done", "handover_ms": num(sys.argv[4]), "back_ms": num(sys.argv[5]),
          "note": sys.argv[6], "user": sys.argv[7]})
json.dump(d[-60:], open(p + ".tmp", "w"))
os.chmod(p + ".tmp", 0o644)
os.replace(p + ".tmp", p)
PY
    fi
    ;;
  nebula-sync)
    # nebula-sync syncs once every time it starts, before its schedule begins, so a restart is a sync now.
    # "Sync completed" in its log means it worked. A failed first sync stops the program with an error.
    : > "$LOG"
    NC=$(docker ps -a --format '{{.Names}} {{.Image}}' 2>/dev/null | awk 'tolower($2) ~ /nebula-sync/ { print $1; exit }')
    if [ -z "$NC" ]; then
      st=failed; note="there is no nebula-sync container on this machine"
    else
      since=$(date -u +%Y-%m-%dT%H:%M:%SZ)
      docker restart "$NC" >> "$LOG" 2>&1
      st=failed; note="nebula-sync did not report a finished sync within 3 minutes, see $LOG"
      for k in $(seq 1 90); do
        sleep 2
        out=$(docker logs --since "$since" "$NC" 2>&1)
        if grep -q "Sync completed" <<< "$out"; then st=done; note="sync from this Pi to its replicas completed"; break; fi
        err=$(grep -E ' (ERR|FTL) |"level":"(error|fatal)"|Sync failed' <<< "$out" | tail -n 1 | sed -E 's/\|[^ ,"]+/|***/g' | cut -c 1-160)
        if [ -n "$err" ]; then note="nebula-sync failed: $err"; break; fi
        if [ "$(grep -c 'Starting nebula-sync' <<< "$out")" -gt 1 ] || [ "$(docker inspect -f '{{.State.Status}}' "$NC" 2>/dev/null)" = exited ]; then
          note="nebula-sync stopped before finishing the sync, see $LOG"; break
        fi
      done
      docker logs --since "$since" "$NC" 2>&1 | sed -E 's/\|[^ ,"]+/|***/g' >> "$LOG"
      if [ "$st" = done ] && [ -n "$peer" ]; then
        # a full sync restarts Pi-hole on the replica, so wait until it answers again
        ok=
        for k in $(seq 1 15); do probe_all "$peer" && { ok=1; break; }; sleep 2; done
        [ -n "$ok" ] || { st=failed; note="the sync completed, but not every other Pi of this site ($peer) is answering DNS 30 seconds later"; }
      fi
    fi
    ;;
  proxy-servers)
    # choose which encrypted servers dnscrypt-proxy uses, from those its configuration already defines
    T=/etc/dnscrypt-proxy/dnscrypt-proxy.toml
    avail=$(sed -nE "s/^[[:space:]]*\[static\.'([^']+)'\].*/\1/p; s/^[[:space:]]*\[static\.\"([^\"]+)\"\].*/\1/p" "$T" 2>/dev/null)
    bad=
    for s in ${servers//,/ }; do printf '%s\n' "$avail" | grep -qxF "$s" || bad="$bad $s"; done
    if [ ! -f "$T" ] || ! grep -qE '^server_names[[:space:]]*=' "$T"; then
      st=failed; note="no dnscrypt-proxy configuration with a server_names line was found"
    elif [ -z "$servers" ] || [ -n "$bad" ]; then
      st=failed; note="not servers this proxy knows:${bad:- none ticked}"
    else
      cp "$T" "$D/dnscrypt-proxy.toml.before"
      list=$(printf '%s' "$servers" | sed "s/[^,][^,]*/'&'/g; s/,/, /g")
      sed -i -E "s/^server_names[[:space:]]*=.*/server_names = [$list]/" "$T"
      systemctl restart dnscrypt-proxy >> "$LOG" 2>&1
      sleep 4
      if dig +time=3 +tries=3 -p 5053 @127.0.0.1 example.com A 2>/dev/null | grep -q "status: NOERROR" && probe 127.0.0.1; then
        st=done; note="the encrypted proxy now uses ${servers//,/, }"
      else
        cp "$D/dnscrypt-proxy.toml.before" "$T"
        systemctl restart dnscrypt-proxy >> "$LOG" 2>&1
        st=failed; note="DNS did not answer with the new servers, so the previous list was put back"
      fi
    fi
    ;;
  backup)
    if DPW_USER="$user" /usr/local/bin/dnspairwatch-backup > "$LOG" 2>&1; then st=done; else st=failed; fi
    note=$(grep -m1 '^copied to' "$LOG" || true)
    ;;
  backup-test)
    if out=$(DPW_USER="$user" python3 /usr/local/lib/dnspairwatch/dpw_backup.py test "$dest" 2>&1); then st=done; else st=failed; fi
    note=$(printf '%s' "$out" | tail -n 1 | tr -d '"\\' | cut -c1-180)
    ;;
esac
[ "$st" = failed ] && [ -z "$note" ] && note="$(tail -n 1 "$LOG" | tr -d '"\\' | cut -c1-150)"
state action=$action state=$st started=$start finished=$(date +%s) "before=$before" "after=$after" "note=$note"
/usr/local/bin/dnspairwatch-collect || true
/usr/bin/python3 /usr/local/bin/dnspairwatch-info || true
DPW_ACTION
cat > /usr/local/bin/dnspairwatch-backup <<'DPW_BACKUP'
#!/bin/bash
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
# Nightly Pi-hole configuration backup (Teleporter). Keeps the newest 14, and never more than 2 GB.
. /usr/local/lib/dnspairwatch/common.sh
B=/var/lib/dnspairwatch/backups
mkdir -p "$B"
chown root:nogroup "$B"
chmod 750 "$B"
cd "$B" || exit 1
if [ -n "$PH_CONTAINER" ]; then
  # in a container Teleporter writes inside it, so the archive is copied out and removed there
  f=$(docker exec -w /tmp "$PH_CONTAINER" sh -c 'pihole-FTL --teleporter >/dev/null 2>&1; ls -t /tmp/pi-hole_*_teleporter_*.zip 2>/dev/null | head -n 1')
  [ -n "$f" ] && docker cp "$PH_CONTAINER:$f" . >/dev/null && docker exec "$PH_CONTAINER" rm -f "$f" || { echo "Teleporter export failed in container $PH_CONTAINER"; exit 1; }
else
  pihole-FTL --teleporter || { echo "Teleporter export failed"; exit 1; }
fi
ls pi-hole_*_teleporter_*.zip >/dev/null 2>&1 || { echo "Teleporter wrote no file"; exit 1; }
chown root:nogroup pi-hole_*_teleporter_*.zip
chmod 640 pi-hole_*_teleporter_*.zip
ls -t pi-hole_*_teleporter_*.zip | tail -n +15 | xargs -r rm -f
while [ "$(ls pi-hole_*_teleporter_*.zip | wc -l)" -gt 1 ] && [ "$(du -cb pi-hole_*_teleporter_*.zip | tail -1 | cut -f1)" -gt 2000000000 ]; do
  ls -t pi-hole_*_teleporter_*.zip | tail -n 1 | xargs -r rm -f
done
newest=$(ls -t pi-hole_*_teleporter_*.zip | head -n 1)
echo "$newest"
# then a copy to every destination set under Backups, each checked after it arrives
T=/var/lib/dnspairwatch/conf/backup_targets.json
if [ -s "$T" ] && grep -q '"id"' "$T"; then
  python3 /usr/local/lib/dnspairwatch/dpw_backup.py push "$B/$newest" || true
fi
DPW_BACKUP
cat > /usr/local/bin/dnspairwatch-doctor <<'DPW_DOCTOR'
#!/usr/bin/env python3
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
# The self check: sudo dnspairwatch-doctor
# Goes through everything DNS Pair Watch relies on, on this Pi and towards the other Pis, and says for each
# whether it is fine, worth a look, or broken, with what to do. It changes nothing. --json gives the same as JSON.
# The exit code is 0 when nothing is broken, 1 when something is.
import json
import os
import shutil
import ssl
import subprocess
import sys
import time
import urllib.request

LIB = os.environ.get("DPW_LIB") or "/usr/local/lib/dnspairwatch"
sys.path.insert(0, LIB)
import dpw_cfg as cfgm  # noqa: E402

BASE = cfgm.BASE
WWW = os.path.join(BASE, "www")
OK, WARN, FAIL = "ok", "warn", "FAIL"
results = []


def add(level, what, detail="", fix=""):
    results.append({"level": level, "what": what, "detail": detail, "fix": fix})


def run(cmd, timeout=10):
    try:
        r = subprocess.run(cmd, shell=isinstance(cmd, str), capture_output=True, text=True, timeout=timeout)
        return r.returncode, r.stdout.strip()
    except (OSError, subprocess.SubprocessError):
        return 1, ""


def load(path, default=None):
    try:
        with open(path) as f:
            return json.load(f)
    except (OSError, ValueError):
        return default


def fetch(url, timeout=6):
    ctx = None
    if url.startswith("https"):
        ctx = ssl.create_default_context()
        ctx.check_hostname, ctx.verify_mode = False, ssl.CERT_NONE
    with urllib.request.urlopen(url, timeout=timeout, context=ctx) as r:
        return json.load(r)


def age(sec):
    return f"{int(sec)} s" if sec < 120 else f"{int(sec // 60)} min" if sec < 7200 else f"{sec / 3600:.1f} h"


def check():
    try:
        version = load(os.path.join(WWW, "version.json"), {}).get("version", "?")
    except AttributeError:
        version = "?"
    # ---- settings and who this Pi is
    try:
        with open(cfgm.CONFIG) as f:
            c = cfgm.clean(json.load(f))
        add(OK, "Settings are valid", f"{len(c['pis'])} Pi(s) at {len(c['sites'])} site(s)")
    except (OSError, ValueError) as e:
        c = cfgm.load()
        add(FAIL, "Settings", str(e), "save the settings again from the dashboard, or run the installer once more")
    mine = cfgm.local_addrs()
    me = cfgm.whoami(c, mine)
    if c["pis"][me]["ip"] in mine:
        add(OK, "This Pi is in the settings", f"{c['pis'][me]['name']}, {c['pis'][me]['ip']}, site {cfgm.site_of(c, me)}")
    else:
        add(FAIL, "This Pi is not in the settings", f"none of its addresses ({', '.join(sorted(mine)) or 'none found'}) is listed",
            "add this Pi's address in Settings and save to every Pi")
    # ---- Pi-hole itself
    code, _ = run("pidof pihole-FTL")
    add(OK if code == 0 else FAIL, "Pi-hole runs", "" if code == 0 else "pihole-FTL is not running",
        "" if code == 0 else "sudo systemctl restart pihole-FTL, or restart its Docker container")
    code, out = run("dig +time=2 +tries=1 @127.0.0.1 pi.hole A")
    good = "status: NOERROR" in out or "status: NXDOMAIN" in out
    add(OK if good else FAIL, "DNS answers on this Pi", "" if good else "no answer from 127.0.0.1",
        "" if good else "check Pi-hole, sudo pihole status")
    # ---- the dashboard's own services
    for unit in ("dnspairwatch-web.service", "dnspairwatch-gravity.path", "dnspairwatch-refresh.path", "dnspairwatch-action.path"):
        code, out = run(["systemctl", "is-active", unit])
        add(OK if out == "active" else FAIL, f"Service {unit}", out or "unknown", "" if out == "active" else f"sudo systemctl restart {unit}, then journalctl -u {unit}")
    scheme = "https" if c["https"] else "http"
    try:
        v = fetch(f"{scheme}://127.0.0.1:{c['port']}/version.json")
        add(OK, "The dashboard answers", f"{scheme} on port {c['port']}, version {v.get('version')}")
    except Exception as e:
        add(FAIL, "The dashboard answers", f"{scheme}://127.0.0.1:{c['port']}: {str(e)[:80]}", "journalctl -u dnspairwatch-web -n 50")
    if any(":" in a for a in mine if not a.startswith("fe80")):
        try:
            fetch(f"{scheme}://[::1]:{c['port']}/version.json")
            add(OK, "The dashboard answers on IPv6", "")
        except Exception as e:
            add(WARN, "The dashboard answers on IPv6", str(e)[:80], "only needed when the Pis use IPv6 addresses")
    # ---- readings
    try:
        with open(os.path.join(WWW, "data.csv"), "rb") as f:
            f.seek(-200, 2)
            last = int(f.read().decode(errors="replace").strip().splitlines()[-1].split(",")[0])
        a = time.time() - last
        add(OK if a < 300 else FAIL, "Readings every 2 minutes", f"last one {age(a)} ago",
            "" if a < 300 else "sudo /usr/local/bin/dnspairwatch-collect shows the error; check /etc/cron.d/dnspairwatch")
    except (OSError, ValueError, IndexError):
        add(FAIL, "Readings every 2 minutes", "no readings yet", "sudo /usr/local/bin/dnspairwatch-collect")
    info = load(os.path.join(WWW, "info.json"), {}) or {}
    a = time.time() - (info.get("generated") or 0)
    add(OK if a < 900 else WARN, "Details every 5 minutes", f"last {age(a)} ago" if info else "none yet",
        "" if a < 900 else "sudo python3 /usr/local/bin/dnspairwatch-info shows the error")
    db = open(os.path.join(BASE, "ftl_db")).read().strip() if os.path.exists(os.path.join(BASE, "ftl_db")) else ""
    if db:
        code, _ = run(["sudo", "-u", "nobody", "test", "-r", db])
        add(OK if code == 0 else FAIL, "The query counts can be read", db, "" if code == 0 else "run the installer once more, it grants read access")
    else:
        add(WARN, "The query counts can be read", "Pi-hole's query database was not found yet", "it is found with the next details, within 5 minutes")
    # ---- time, which two factor codes and certificates depend on
    code, out = run(["timedatectl", "show", "-p", "NTPSynchronized", "--value"])
    add(OK if out == "yes" else WARN, "The clock is synchronised", out or "unknown",
        "" if out == "yes" else "two factor codes need the right time: sudo timedatectl set-ntp true")
    # ---- certificates and the release key
    if c["https"]:
        cert = os.path.join(BASE, "tls", "cert.pem")
        code, out = run(["openssl", "x509", "-in", cert, "-noout", "-checkend", str(30 * 86400)])
        add(OK if code == 0 else WARN, "HTTPS certificate", "valid for at least 30 more days" if code == 0 else "runs out within 30 days or is missing",
            "" if code == 0 else "press Make new certificates in Settings")
    add(OK if os.path.exists(os.path.join(LIB, "allowed_signers")) else FAIL, "The release key is installed", "",
        "run the installer once more" if not os.path.exists(os.path.join(LIB, "allowed_signers")) else "")
    # ---- users and the audit trail
    try:
        import dpw_sec as sec
        users = sec.list_users()
        admins = [u for u in users if u["role"] == "admin"]
        add(OK if admins else FAIL, "There is an admin", ", ".join(u["name"] for u in admins) or "none",
            "" if admins else "sudo DPW_PASSWORD='...' python3 /usr/local/lib/dnspairwatch/dpw_sec.py set-user admin admin")
        old = [u["name"] for u in users if u.get("from_pin")]
        if old:
            add(WARN, "Passwords", f"{', '.join(old)} still use the old shared PIN", "sign in and choose a proper password")
        v = sec.audit_verify()
        add(OK if v["ok"] else FAIL, "The audit trail is intact", f"{v['entries']} entries" if v["ok"] else f"broken at entry {v.get('broken_at')}",
            "" if v["ok"] else "keep the file for evidence and export what is left")
    except Exception as e:
        add(WARN, "Users and audit trail", f"could not be checked: {str(e)[:80]}")
    # ---- room on the disk
    st = shutil.disk_usage(BASE)
    free = 100 * st.free / st.total
    add(OK if free > 10 else WARN if free > 3 else FAIL, "Free disk space", f"{free:.0f}% free", "" if free > 10 else "free some space, history and backups live in " + BASE)
    # ---- the other Pis
    sys.path.insert(0, LIB)
    import dpw_watch as watch
    for j in cfgm.others(c, me):
        p = c["pis"][j]
        same = cfgm.site_of(c, j) == cfgm.site_of(c, me)
        dns = watch.dns_alive(p["ip"])
        add(OK if dns else FAIL if same else WARN, f"{p['name']} answers DNS", p["ip"],
            "" if dns else "the safety checks need another Pi of this site that answers DNS" if same else "a Pi at another site")
        try:
            pv = fetch(cfgm.url(c, j, "/version.json")).get("version")
            add(OK if str(pv) == str(version) else WARN, f"{p['name']} runs DNS Pair Watch", f"version {pv}",
                "" if str(pv) == str(version) else f"this Pi runs version {version}, update the other one too")
        except Exception as e:
            add(WARN, f"{p['name']} runs DNS Pair Watch", str(e)[:80], "check its address and that the installer ran there")
    if not cfgm.mates(c, me):
        add(WARN, "Another Pi at this site", "none set up", "tasks that interrupt DNS wait until another Pi of the site answers")
    # ---- failover, sync and backups, when used
    vip = cfgm.shared_of(c, me)
    if vip:
        code, out = run(["systemctl", "is-active", "keepalived"])
        installed = bool(shutil.which("keepalived"))
        add(OK if out == "active" else FAIL if installed else WARN, "keepalived runs", f"for {vip}" if out == "active" else out if installed else "not installed",
            "" if out == "active" else "sudo systemctl restart keepalived" if installed
            else "the site has a shared address: install with DPW_FAILOVER=1, unless another tool moves it")
    neb = info.get("nebula") or {}
    if neb:
        late = not neb.get("last_ok") or time.time() - neb["last_ok"] > 3 * 3600
        add(WARN if late or not neb.get("running") else OK, "nebula-sync", "running" if neb.get("running") else "not running",
            "sudo docker logs nebula-sync" if late or not neb.get("running") else "")
    for did, d in (load(os.path.join(WWW, "backup_dest.json"), {}) or {}).items():
        add(OK if d.get("ok") else WARN, f"Backup copy to {d.get('name', did)}", d.get("note", "")[:80], "" if d.get("ok") else "open Backups and press Test")
    return version


def main():
    version = check()
    if "--json" in sys.argv:
        print(json.dumps({"version": version, "results": results}, indent=1))
    else:
        print(f"DNS Pair Watch self check, version {version}\n")
        for r in results:
            mark = {"ok": " ok ", "warn": "WARN", "FAIL": "FAIL"}[r["level"]]
            print(f"  {mark}  {r['what']}" + (f": {r['detail']}" if r["detail"] else ""))
            if r["fix"] and r["level"] != OK:
                print(f"        {r['fix']}")
        bad, warn = sum(r["level"] == FAIL for r in results), sum(r["level"] == WARN for r in results)
        print("\n" + ("Everything checked is fine." if not bad and not warn else
                      f"{bad} broken, {warn} worth a look." if bad else f"Nothing broken, {warn} worth a look."))
    sys.exit(1 if any(r["level"] == FAIL for r in results) else 0)


if __name__ == "__main__":
    if os.geteuid() != 0 and "--json" not in sys.argv:
        print("Run it as root: sudo dnspairwatch-doctor")
        sys.exit(2)
    main()
DPW_DOCTOR
chmod 755 /usr/local/bin/dnspairwatch-collect /usr/local/bin/dnspairwatch-web /usr/local/bin/dnspairwatch-info /usr/local/bin/dnspairwatch-gravity /usr/local/bin/dnspairwatch-refresh /usr/local/bin/dnspairwatch-action /usr/local/bin/dnspairwatch-backup /usr/local/bin/dnspairwatch-doctor

cat > /etc/systemd/system/dnspairwatch-web.service <<'DPW_UNIT'
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
[Unit]
Description=DNS Pair Watch for Pi-hole
After=network-online.target

[Service]
ExecStart=/usr/bin/python3 /usr/local/bin/dnspairwatch-web
User=nobody
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
DPW_UNIT
cat > /etc/systemd/system/dnspairwatch-gravity.path <<'DPW_UNIT'
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
[Unit]
Description=Watch for gravity update requests from DNS Pair Watch

[Path]
PathExists=/var/lib/dnspairwatch/spool/gravity.request
Unit=dnspairwatch-gravity.service

[Install]
WantedBy=multi-user.target
DPW_UNIT
cat > /etc/systemd/system/dnspairwatch-gravity.service <<'DPW_UNIT'
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
[Unit]
Description=Gravity update requested from DNS Pair Watch

[Service]
Type=oneshot
ExecStart=/usr/local/bin/dnspairwatch-gravity
TimeoutStartSec=1800
DPW_UNIT
cat > /etc/systemd/system/dnspairwatch-refresh.path <<'DPW_UNIT'
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
[Unit]
Description=Watch for refresh requests from DNS Pair Watch

[Path]
PathExists=/var/lib/dnspairwatch/spool/refresh.request
Unit=dnspairwatch-refresh.service

[Install]
WantedBy=multi-user.target
DPW_UNIT
cat > /etc/systemd/system/dnspairwatch-refresh.service <<'DPW_UNIT'
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
[Unit]
Description=Fresh reading requested from DNS Pair Watch

[Service]
Type=oneshot
ExecStart=/usr/local/bin/dnspairwatch-refresh
TimeoutStartSec=120
DPW_UNIT
cat > /etc/systemd/system/dnspairwatch-action.path <<'DPW_UNIT'
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
[Unit]
Description=Watch for maintenance requests from DNS Pair Watch

[Path]
PathExists=/var/lib/dnspairwatch/spool/action.request
Unit=dnspairwatch-action.service

[Install]
WantedBy=multi-user.target
DPW_UNIT
cat > /etc/systemd/system/dnspairwatch-action.service <<'DPW_UNIT'
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
[Unit]
Description=Maintenance task requested from DNS Pair Watch

[Service]
Type=oneshot
ExecStart=/usr/local/bin/dnspairwatch-action
TimeoutStartSec=3900
DPW_UNIT
cat > /etc/cron.d/dnspairwatch <<'DPW_CRON'
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
*/2 * * * * root /usr/local/bin/dnspairwatch-collect
*/5 * * * * root /usr/bin/python3 /usr/local/bin/dnspairwatch-info
@reboot root sleep 60 && /usr/bin/python3 /usr/local/bin/dnspairwatch-info
*/5 * * * * root /usr/bin/python3 /usr/local/lib/dnspairwatch/dpw_maint.py tick >/dev/null 2>&1
30 3 * * * root DPW_NIGHTLY=1 /usr/local/bin/dnspairwatch-backup >/dev/null 2>&1
DPW_CRON
cat > "$D/www/index.html" <<'DPW_WWW'
<!DOCTYPE html>
<!-- DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
     Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC. -->
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>DNS Pair Watch</title>
<link rel="icon" href="favicon.ico?v=28" sizes="any">
<link rel="icon" type="image/svg+xml" href="favicon.svg?v=28">
<link rel="icon" id="favicon" type="image/png" sizes="32x32" href="favicon-32.png?v=28">
<link rel="apple-touch-icon" href="apple-touch-icon.png?v=28">
<link rel="manifest" href="manifest.json?v=28">
<meta name="theme-color" content="#1d2330">
<meta name="apple-mobile-web-app-title" content="DNS Pair Watch">
<meta name="mobile-web-app-capable" content="yes">
<meta name="apple-mobile-web-app-capable" content="yes">
<style>
  :root {
    --bg: #f6f7f9; --card: #ffffff; --text: #1d2330; --muted: #6b7385; --line: #e3e6ec;
    --ok: #1f9d55; --bad: #d64545; --warn: #d98a14; --gap: #b8bdc8;
    --s0: #2f6fdf; --s1: #c2410c; --s2: #15803d; --s3: #be185d; --s4: #0e7490; --s5: #a16207; --s6: #6d28d9; --s7: #4d7c0f; --p0: #7c3aed; --p1: #0f9d8a; --p2: #d97706;
  }
  :root { color-scheme: light; }
  :root[data-theme="dark"] {
    --bg: #12151b; --card: #1b2029; --text: #e6e9ef; --muted: #98a1b3; --line: #2c3340;
    --ok: #3fbf7f; --bad: #f06a6a; --warn: #f0a83a; --gap: #4a5262;
    --s0: #6d9cf2; --s1: #f08a4b; --s2: #4ade80; --s3: #f472b6; --s4: #22d3ee; --s5: #facc15; --s6: #a78bfa; --s7: #a3e635; --p0: #a78bfa; --p1: #34d3bd; --p2: #f5b041; color-scheme: dark;
  }
  @media (prefers-color-scheme: dark) {
    :root:not([data-theme="light"]) {
      --bg: #12151b; --card: #1b2029; --text: #e6e9ef; --muted: #98a1b3; --line: #2c3340;
      --ok: #3fbf7f; --bad: #f06a6a; --warn: #f0a83a; --gap: #4a5262;
      --s0: #6d9cf2; --s1: #f08a4b; --s2: #4ade80; --s3: #f472b6; --s4: #22d3ee; --s5: #facc15; --s6: #a78bfa; --s7: #a3e635; --p0: #a78bfa; --p1: #34d3bd; --p2: #f5b041; color-scheme: dark;
    }
  }
  * { box-sizing: border-box; }
  body { margin: 0; background: var(--bg); color: var(--text);
         font: 14px/1.45 -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, Helvetica, Arial, sans-serif; }
  .layout { display: grid; grid-template-columns: 236px minmax(0, 1fr); min-height: 100vh; }
  .side { position: sticky; top: 0; height: 100vh; overflow-y: auto; background: var(--card); border-right: 1px solid var(--line);
          padding: 20px 16px; display: flex; flex-direction: column; gap: 14px; }
  .side h1 { font-size: 18px; line-height: 1.2; }
  .side h1 .for { display: block; margin: 2px 0 0; font-size: 13px; }
  .side .appver { display: inline-block; margin: 8px 0 0; }
  .sstat { font-size: 12px; display: flex; flex-direction: column; gap: 5px; border-top: 1px solid var(--line); padding-top: 12px; }
  .sstat .k { color: var(--muted); }
  .sstat .row2 { display: flex; justify-content: space-between; gap: 8px; }
  .nav { display: flex; flex-direction: column; gap: 2px; border-top: 1px solid var(--line); padding-top: 10px; }
  .nav button, .nav a { display: flex; align-items: center; gap: 9px; border: 0; background: none; color: var(--text); font: inherit; font-size: 13px;
                        padding: 7px 8px; border-radius: 6px; cursor: pointer; text-decoration: none; text-align: left; }
  .nav button:hover, .nav a:hover, .nav .on { background: var(--bg); }
  .ni { width: 16px; height: 16px; flex: none; fill: none; stroke: currentColor; stroke-width: 1.5; stroke-linecap: round; stroke-linejoin: round; color: var(--muted); }
  .nav .sec { font-size: 11px; color: var(--muted); text-transform: uppercase; letter-spacing: .04em; padding: 10px 8px 2px; }
  .side .who { margin: 0; }
  .side .langpick { margin-top: auto; font-size: 13px; display: flex; align-items: center; gap: 6px; color: var(--muted); }
  .side .theme { align-self: flex-start; }
  .menubtn { display: none; }
  main { max-width: 1100px; margin: 0 auto; padding: 24px 20px 40px; width: 100%; }
  @media (max-width: 900px) {
    .layout { grid-template-columns: minmax(0, 1fr); }
    .side { position: static; height: auto; border-right: 0; border-bottom: 1px solid var(--line); }
    .side .nav, .side .theme, .side .langpick { display: none; }
    .side.open .nav, .side.open .langpick { display: flex; }
    .side.open .theme { display: inline-flex; }
    .menubtn { display: flex; align-items: center; gap: 8px; flex: none; }
    .side h1 { font-size: 17px; }
    .sidetop { display: flex; justify-content: space-between; align-items: flex-start; gap: 10px; }
  }
  header { display: flex; align-items: flex-start; justify-content: space-between; flex-wrap: wrap; gap: 12px; margin-bottom: 18px; }
  h1 { font-size: 20px; margin: 0; font-weight: 600; }
  .clock { font-size: 15px; font-variant-numeric: tabular-nums; margin: 2px 0 1px; }
  .sub { color: var(--muted); font-size: 13px; }
  .controls { display: flex; flex-direction: column; align-items: flex-end; gap: 8px; }
  .ranges { display: flex; flex-wrap: wrap; gap: 4px; justify-content: flex-end; }
  .ranges button, .custom button { border: 1px solid var(--line); background: var(--card); color: var(--text);
                   padding: 5px 11px; border-radius: 6px; cursor: pointer; font: inherit; }
  .ranges button.on { background: var(--text); color: var(--card); border-color: var(--text); }
  .custom { display: flex; gap: 6px; align-items: center; color: var(--muted); font-size: 13px; flex-wrap: wrap; justify-content: flex-end; }
  .custom input { border: 1px solid var(--line); background: var(--card); color: var(--text); border-radius: 6px;
                  padding: 4px 6px; font: inherit; }
  .theme { display: inline-flex; border: 1px solid var(--line); border-radius: 6px; overflow: hidden; margin-top: 10px; }
  .theme button { border: 0; background: var(--card); color: var(--muted); padding: 4px 10px; font: inherit; font-size: 12px; cursor: pointer; }
  .theme button + button { border-left: 1px solid var(--line); }
  .theme button.on { background: var(--text); color: var(--card); }
  .cards { display: grid; grid-template-columns: repeat(var(--cols, 2), minmax(0, 1fr)); column-gap: 14px; margin-bottom: 14px; }
  .sitehead { grid-column: 1 / -1; font-weight: 600; margin: 6px 2px 8px; }
  .sitehead .muted { font-weight: 400; }
  #s_pis { display: contents; }
  .tobox { display: inline-flex; flex-wrap: wrap; gap: 4px 14px; align-items: center; }
  .tobox .chk { display: inline-flex; }
  .pihead { display: flex; justify-content: space-between; align-items: baseline; gap: 8px; }
  @media (max-width: 760px) { .cards { grid-template-columns: minmax(0, 1fr); row-gap: 14px; } }
  .card { background: var(--card); border: 1px solid var(--line); border-radius: 10px; padding: 16px 18px;
          display: grid; grid-template-rows: subgrid; align-content: start; }
  .card h2 { font-size: 15px; margin: 0 0 6px; display: flex; flex-wrap: wrap; align-items: center; gap: 4px 8px; font-weight: 600; }
  .card h2 .pname, .card h2 .gbtn, .card h2 .badge { white-space: nowrap; }
  .row { display: flex; justify-content: space-between; align-items: baseline; gap: 16px; padding: 3px 0; }
  .row > span:first-child { color: var(--muted); white-space: nowrap; }
  .row > span:last-child { text-align: right; font-variant-numeric: tabular-nums; }
  .cat { font-weight: 700; font-size: 13px; border-top: 1px solid var(--line); padding-top: 12px; margin-top: 8px; margin-bottom: 2px; }
  .cat.first { border-top: 0; padding-top: 0; margin-top: 0; }
  /* the compact view for phones: a summary line per Pi, card sections that fold, ranges in one sliding row */
  .compact { display: none; }
  .crow { display: grid; grid-template-columns: auto minmax(0, 1fr) auto; gap: 2px 10px; align-items: baseline; width: 100%;
          border: 0; background: none; color: inherit; font: inherit; text-align: left; padding: 7px 0; cursor: pointer; }
  .crow + .crow { border-top: 1px solid var(--line); }
  .crow .cname { font-weight: 600; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .crow .cmeta { grid-column: 2 / 4; color: var(--muted); font-size: 13px; }
  @media (max-width: 760px) {
    .compact { display: block; }
    .card { display: block; grid-row: auto !important; }
    .card .row.shut { display: none; }
    .cat { cursor: pointer; user-select: none; display: flex; justify-content: space-between; }
    .cat::after { content: "+"; color: var(--muted); font-weight: 400; }
    .cat.open::after { content: "−"; }
    header { flex-direction: column; align-items: stretch; flex-wrap: nowrap; }
    header > div { min-width: 0; max-width: 100%; }
    .controls { align-items: stretch; min-width: 0; }
    .ranges, .custom { flex-wrap: nowrap; overflow-x: auto; justify-content: flex-start; scrollbar-width: none; -webkit-overflow-scrolling: touch; }
    .ranges::-webkit-scrollbar, .custom::-webkit-scrollbar { display: none; }
    .ranges button, .custom > * { flex: none; }
  }
  .ip { color: var(--muted); font-weight: 400; font-size: 13px; margin-left: auto; font-variant-numeric: tabular-nums; }
  .dot { width: 10px; height: 10px; border-radius: 50%; display: inline-block; flex: none; }
  .muted { color: var(--muted); }
  .ok { color: var(--ok); } .bad { color: var(--bad); } .warn { color: var(--warn); }
  .hot { color: var(--bad); font-weight: 700; }
  .panel { background: var(--card); border: 1px solid var(--line); border-radius: 10px; padding: 16px 18px; margin-bottom: 14px; }
  .panel h3 { font-size: 14px; margin: 0 0 10px; font-weight: 600; }
  .legend { display: flex; gap: 16px; color: var(--muted); font-size: 12px; margin-bottom: 6px; flex-wrap: wrap; }
  .legend i { display: inline-block; width: 14px; height: 3px; border-radius: 2px; vertical-align: middle; margin-right: 6px; }
  svg { display: block; width: 100%; height: auto; overflow: visible; }
  svg text { fill: var(--muted); font-size: 11px; font-variant-numeric: tabular-nums; }
  .strip-label { font-size: 12px; color: var(--muted); margin: 8px 0 4px; }
  table { width: 100%; border-collapse: collapse; font-size: 13px; }
  th, td { text-align: left; padding: 7px 8px; border-bottom: 1px solid var(--line); }
  th { color: var(--muted); font-weight: 500; }
  td.num { font-variant-numeric: tabular-nums; }
  .empty { color: var(--muted); padding: 8px 0; }
  .note { color: var(--muted); font-size: 12px; margin-top: 6px; }
  .gbtn { border: 1px solid var(--line); background: var(--card); color: var(--text); padding: 4px 10px;
          border-radius: 6px; cursor: pointer; font: inherit; font-size: 13px; }
  .rbtn { font-size: 12px; padding: 2px 9px; font-weight: 400; }
  .pchk { display: inline-flex; align-items: center; gap: 5px; cursor: pointer; }
  a.tbtn { text-decoration: none; color: var(--text); display: inline-block; margin-left: 6px; }
  .gbtn:disabled { opacity: .5; cursor: default; }
  .linkbtn { border: 0; background: none; color: var(--muted); font: inherit; font-size: 12px; text-decoration: underline;
             cursor: pointer; margin-left: 10px; padding: 0; }
  .hlinks { margin-top: 8px; font-size: 12px; }
  .hlinks .linkbtn, .hlinks a { margin-left: 0; margin-right: 12px; color: var(--muted); font-size: 12px; }
  h1 .for { font-weight: 400; color: var(--muted); font-size: 15px; margin-left: 6px; }
  h1 .appver { font-weight: 500; font-size: 12px; color: var(--muted); border: 1px solid var(--line); border-radius: 10px; padding: 1px 8px; margin-left: 10px; vertical-align: 3px; white-space: nowrap; }
  .setform { display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 14px 24px; }
  @media (max-width: 760px) { .setform { grid-template-columns: minmax(0, 1fr); } }
  .setform fieldset { border: 1px solid var(--line); border-radius: 8px; padding: 10px 12px 12px; margin: 0; min-width: 0; }
  .setform legend { font-weight: 700; font-size: 13px; padding: 0 4px; }
  .setform label { display: flex; flex-direction: column; gap: 3px; font-size: 12px; color: var(--muted); margin-top: 8px; }
  .setform label.chk { flex-direction: row; align-items: center; gap: 6px; font-size: 13px; color: var(--text); }
  .setform input[type=text], .setform input[type=number] { border: 1px solid var(--line); background: var(--card); color: var(--text);
                   border-radius: 6px; padding: 5px 8px; font: inherit; width: 100%; max-width: 260px; }
  .setform .wide { grid-column: 1 / -1; }
  .setform .hint { font-size: 12px; color: var(--muted); margin-top: 4px; }
  .pinform { display: flex; flex-wrap: wrap; gap: 10px 14px; align-items: flex-end; }
  .pinform label { display: flex; flex-direction: column; gap: 4px; font-size: 12px; color: var(--muted); }
  .pinform label.chk { flex-direction: row; align-items: center; gap: 6px; font-size: 13px; color: var(--text); padding-bottom: 6px; }
  .pinform input[type=password] { border: 1px solid var(--line); background: var(--card); color: var(--text);
                                  border-radius: 6px; padding: 5px 8px; font: inherit; width: 150px; }
  .pinform label.gbtn { color: var(--text); font-size: 13px; cursor: pointer; justify-content: center; }
  .pinform input[type=text], .pinform select { border: 1px solid var(--line); background: var(--card); color: var(--text);
                                  border-radius: 6px; padding: 5px 8px; font: inherit; width: 150px; }
  .who { color: var(--text); font-size: 12px; margin-right: 12px; }
  .who b { font-weight: 600; }
  .ulist { width: 100%; border-collapse: collapse; font-size: 13px; margin-bottom: 12px; }
  .ulist td, .ulist th { text-align: left; padding: 5px 8px; border-bottom: 1px solid var(--line); vertical-align: top; }
  .ulist th { font-size: 12px; color: var(--muted); font-weight: 600; }
  .auditwrap { max-height: 460px; overflow: auto; border: 1px solid var(--line); border-radius: 8px; margin-top: 10px; }
  .auditwrap .ulist { margin: 0; font-size: 12px; }
  .auditwrap .ulist th { position: sticky; top: 0; background: var(--card); }
  .devlink { border: 0; background: none; padding: 0; font: inherit; color: inherit; cursor: pointer; text-decoration: underline dotted; text-underline-offset: 3px; }
  #driftbox h4, #devbox h4 { font-size: 13px; margin: 10px 0 4px; }
  #driftbox ul { margin: 0; padding-left: 18px; font-size: 13px; }
  .afs { display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 12px 24px; }
  @media (max-width: 760px) { .afs { grid-template-columns: minmax(0, 1fr); } }
  .afs fieldset { border: 1px solid var(--line); border-radius: 8px; padding: 8px 12px 12px; margin: 0; min-width: 0; }
  .afs legend { font-weight: 700; font-size: 13px; padding: 0 4px; }
  .afs label { display: flex; flex-direction: column; gap: 3px; font-size: 12px; color: var(--muted); margin-top: 6px; }
  .afs label.chk { flex-direction: row; align-items: center; gap: 6px; font-size: 13px; color: var(--text); }
  .afs input[type=text], .afs input[type=password], .afs input[type=number], .afs select { border: 1px solid var(--line); background: var(--card); color: var(--text);
                   border-radius: 6px; padding: 5px 8px; font: inherit; width: 100%; max-width: 320px; }
  .afs .wide { grid-column: 1 / -1; }
  .pair { display: grid; grid-template-columns: repeat(3, minmax(0, 1fr)); gap: 6px 24px; }
  @media (max-width: 760px) { .pair { grid-template-columns: minmax(0, 1fr); } }
  .pair .lbl { color: var(--muted); font-size: 12px; }
  .pair .val { font-size: 14px; }
  .badge { font-size: 11px; font-weight: 600; padding: 2px 7px; border-radius: 10px; background: var(--ok); color: var(--card); white-space: nowrap; }
  .btnrow { display: inline-flex; flex-wrap: wrap; gap: 6px; justify-content: flex-end; margin-top: 4px; }
  .bsel { border: 1px solid var(--line); background: var(--card); color: var(--text); border-radius: 6px; padding: 3px 6px; font: inherit; font-size: 12px; max-width: 210px; }
  .live { color: var(--s0); font-weight: 700; font-variant-numeric: tabular-nums; border-radius: 4px; padding: 0 2px; }
  .live.blk { color: var(--bad); }
  .live.flash { animation: flash 1.6s ease-out; }
  @keyframes flash { 0% { background: color-mix(in srgb, var(--s0) 30%, transparent); } 100% { background: transparent; } }
  .pulse { display: inline-block; width: 7px; height: 7px; border-radius: 50%; background: var(--ok); margin-right: 5px; vertical-align: 1px; animation: pulse 2s infinite; }
  @keyframes pulse { 0%, 100% { opacity: 1; } 50% { opacity: .25; } }
  .foot { color: var(--muted); font-size: 12px; text-align: center; padding: 8px 0 4px; }
  .tip { position: fixed; pointer-events: none; background: var(--text); color: var(--card); padding: 6px 9px;
         border-radius: 6px; font-size: 12px; display: none; white-space: nowrap; z-index: 5; }
</style>
</head>
<body>
<div class="layout">
<aside class="side" id="side">
  <div class="sidetop">
    <div>
      <h1>DNS Pair Watch<span class="for">for Pi-hole</span></h1>
      <span class="appver" id="appver"></span>
    </div>
    <button type="button" class="gbtn menubtn" id="menubtn" aria-label="Menu"><svg class="ni" viewBox="0 0 20 20" aria-hidden="true"><path d="M7 5h10M7 10h10M7 15h10"/><circle cx="3.5" cy="5" r=".8"/><circle cx="3.5" cy="10" r=".8"/><circle cx="3.5" cy="15" r=".8"/></svg>Menu</button>
  </div>
  <div class="sstat" id="sstat"></div>
  <div class="who" id="who"></div>
  <nav class="nav" id="nav">
    <button type="button" id="homebtn"><svg class="ni" viewBox="0 0 20 20" aria-hidden="true"><path d="M3 10l7-6 7 6v7H3z"/><path d="M8 17v-5h4v5"/></svg>Dashboard</button>
    <button type="button" id="signbtn"><svg class="ni" viewBox="0 0 20 20" aria-hidden="true"><circle cx="6.5" cy="13.5" r="3"/><path d="M8.6 11.4L16 4M13 7l2 2"/></svg><span id="signlbl">Sign in</span></button>
    <button type="button" id="pwopen" hidden><svg class="ni" viewBox="0 0 20 20" aria-hidden="true"><circle cx="10" cy="7" r="3"/><path d="M4 17c.8-3.3 3.2-5 6-5s5.2 1.7 6 5"/></svg>My account</button>
    <div class="sec" id="adminsec" hidden>Administration</div>
    <button type="button" id="setopen"><svg class="ni" viewBox="0 0 20 20" aria-hidden="true"><circle cx="10" cy="10" r="3"/><path d="M10 2v2M10 16v2M2 10h2M16 10h2M4.3 4.3l1.4 1.4M14.3 14.3l1.4 1.4M4.3 15.7l1.4-1.4M14.3 5.7l1.4-1.4"/></svg>Settings</button>
    <button type="button" id="usersopen" hidden><svg class="ni" viewBox="0 0 20 20" aria-hidden="true"><circle cx="7.5" cy="7" r="2.6"/><path d="M2.5 16c.6-3 2.6-4.5 5-4.5s4.4 1.5 5 4.5"/><circle cx="14" cy="7.5" r="2"/><path d="M14 11.5c1.9 0 3.2 1.2 3.6 3.5"/></svg>Users</button>
    <button type="button" id="alertsopen" hidden><svg class="ni" viewBox="0 0 20 20" aria-hidden="true"><path d="M5 14V9a5 5 0 0110 0v5l1.5 1.5h-13z"/><path d="M8.5 17.5a1.7 1.7 0 003 0"/></svg>Alerts</button>
    <button type="button" id="bkopen" hidden><svg class="ni" viewBox="0 0 20 20" aria-hidden="true"><path d="M3 6l7-3 7 3v8l-7 3-7-3z"/><path d="M3 6l7 3 7-3M10 9v8"/></svg>Backups</button>
    <button type="button" id="mtopen" hidden><svg class="ni" viewBox="0 0 20 20" aria-hidden="true"><circle cx="10" cy="10" r="7.5"/><path d="M10 5.5V10l3 2"/></svg>Maintenance</button>
    <button type="button" id="hiopen" hidden><svg class="ni" viewBox="0 0 20 20" aria-hidden="true"><path d="M3.5 10a6.5 6.5 0 106.5-6.5c-2 0-3.8.9-5 2.4"/><path d="M4.5 3v3.5H8M10 6.5V10l2.5 1.5"/></svg>Settings history</button>
    <button type="button" id="repopen" hidden><svg class="ni" viewBox="0 0 20 20" aria-hidden="true"><path d="M5 2.5h7l3 3v12H5z"/><path d="M12 2.5v3h3M7.5 10h5M7.5 13h5"/></svg>Report</button>
    <button type="button" id="auditopen" hidden><svg class="ni" viewBox="0 0 20 20" aria-hidden="true"><path d="M7 5h10M7 10h10M7 15h10"/><circle cx="3.5" cy="5" r=".8"/><circle cx="3.5" cy="10" r=".8"/><circle cx="3.5" cy="15" r=".8"/></svg>Audit trail</button>
    <button type="button" id="intopen" hidden><svg class="ni" viewBox="0 0 20 20" aria-hidden="true"><path d="M7 2v4M13 2v4M5 6h10v3a5 5 0 01-10 0z"/><path d="M10 14v4"/></svg>Integrations</button>
    <a href="help.html" target="_blank" rel="noopener"><svg class="ni" viewBox="0 0 20 20" aria-hidden="true"><circle cx="10" cy="10" r="7.5"/><path d="M8 8a2 2 0 113 1.7c-.7.4-1 .9-1 1.6M10 14v.2"/></svg>Help</a>
  </nav>
  <label class="langpick notr"><svg class="ni" viewBox="0 0 20 20" aria-hidden="true"><circle cx="10" cy="10" r="7.5"/><path d="M2.5 10h15M10 2.5c2.2 2.3 3.2 4.8 3.2 7.5s-1 5.2-3.2 7.5c-2.2-2.3-3.2-4.8-3.2-7.5s1-5.2 3.2-7.5z"/></svg><select id="langsel" class="bsel" aria-label="Language"><option value="en">English</option><option value="de">Deutsch</option><option value="fr">Français</option><option value="it">Italiano</option><option value="es">Español</option></select></label>
  <div class="theme" id="theme" role="group" aria-label="Colour theme">
    <button data-t="light">Light</button><button data-t="dark">Dark</button><button data-t="system">System</button>
  </div>
</aside>
<main>
  <header>
    <div>
      <div class="clock" id="clock"></div>
      <div class="sub" id="updated">Loading…</div>
    </div>
    <div class="controls">
      <div class="ranges" id="ranges">
        <button data-h="6">6h</button><button data-h="12">12h</button><button data-h="24" class="on">24h</button><button data-h="72">3d</button><button data-h="168">7d</button><button data-h="336">14d</button><button data-h="730">1m</button><button data-h="2190">3m</button><button data-h="4380">6m</button><button data-h="8760">1y</button>
      </div>
      <form class="custom" id="custom">
        <span>or pick dates</span>
        <input type="date" id="dfrom" required> <span>to</span> <input type="date" id="dto" required>
        <button type="submit">Show</button>
      </form>
    </div>
  </header>

  <section class="panel" id="setpanel" hidden>
    <h3>Settings</h3>
    <form id="setform" class="setform" autocomplete="off">
      <div id="s_pis"></div>
      <div class="wide pinform"><button type="button" class="gbtn" id="s_addpi">Add a Pi</button></div>
      <fieldset class="wide"><legend>Sites and failover</legend>
        <div id="s_sites" class="afs"></div>
        <div class="hint">Pis at the same site serve the same clients and cover for each other: a task that interrupts DNS on one Pi only starts while another Pi of its site answers. Give each place its own site, for example Home and Office.</div>
        <div class="hint">The shared address is the one your router hands out as DNS server and that moves to another Pi of the site when one fails. The dashboard shows which Pi holds it.</div>
      </fieldset>
      <fieldset><legend>Temperatures (°C)</legend>
        <label>Warning, shown red and bold from <input type="number" id="s_hot" min="40" max="95" required></label>
        <label>Alarm line on the chart <input type="number" id="s_alert" min="41" max="100" required></label>
      </fieldset>
      <fieldset class="wide"><legend>Connection</legend>
        <label>Port <input type="number" id="s_port" min="1024" max="65535" required></label>
        <label class="chk"><input type="checkbox" id="s_https"> Use HTTPS (encrypted)</label>
        <div class="hint" id="s_tls"></div>
        <div class="hint">Each Pi has its own certificate authority, which may only vouch for addresses on your home network. Download it from each Pi with the link above and trust it once on each Mac, iPhone or PC, and the browser never warns again, renewals included. The Help page shows the steps. Changing the port or HTTPS restarts the dashboard on the Pis you save to, and this page then moves to the new address.</div>
        <label class="chk"><input type="checkbox" id="s_view"> Everyone must sign in before seeing the dashboard</label>
      </fieldset>
      <div class="wide pinform">
        <span class="muted" style="font-size:12px;padding-bottom:6px">Save to</span>
        <span id="s_to" class="tobox"></span>
        <button type="submit" class="gbtn">Save settings</button>
        <button type="button" class="gbtn" id="certnew">Make new certificates</button>
        <button type="button" class="gbtn" id="setclose">Close</button>
      </div>
    </form>
    <div class="note" id="setmsg">Saving needs an admin. Save to both Pis so they show the same dashboard.</div>
  </section>

  <section class="panel" id="signpanel" hidden>
    <h3>Sign in</h3>
    <form id="signform" class="pinform">
      <label>User name <input type="text" id="su" autocomplete="username" autocapitalize="off" spellcheck="false" required></label>
      <label>Password <input type="password" id="sp" autocomplete="current-password" required></label>
      <label id="scodel" hidden>Code from your authenticator app <input type="text" id="scode" inputmode="numeric" autocomplete="one-time-code" maxlength="9" placeholder="123456"></label>
      <button type="submit" class="gbtn">Sign in</button>
      <button type="button" class="gbtn" id="signclose">Close</button>
    </form>
    <div class="note" id="signmsg">Signs you in on both Pis for 12 hours. After the update from the shared PIN, sign in as admin with the old PIN and choose a password.</div>
  </section>

  <section class="panel" id="pwpanel" hidden>
    <h3>My account</h3>
    <form id="pwform" class="pinform" autocomplete="off">
      <label>Current password <input type="password" id="pwcur" autocomplete="current-password" required></label>
      <label>New password <input type="password" id="pwnew" autocomplete="new-password" required minlength="8" maxlength="128"></label>
      <label>New password again <input type="password" id="pwnew2" autocomplete="new-password" required minlength="8" maxlength="128"></label>
      <button type="submit" class="gbtn">Change password</button>
      <button type="button" class="gbtn" id="pwclose">Close</button>
    </form>
    <div class="note" id="pwmsg">At least 8 characters. It changes on both Pis, then you sign in again.</div>
    <h3 style="margin-top:18px">Two factor sign in</h3>
    <div id="mfastate" class="note"></div>
    <div id="mfasetup" hidden>
      <div class="note">Open Microsoft Authenticator, choose Add account, Other account, and scan this code. Or choose Enter code manually and type the key below it.</div>
      <div id="mfaqr" style="margin:8px 0"></div>
      <div class="note">Key <code id="mfakey"></code></div>
      <form id="mfaform" class="pinform" autocomplete="off" style="margin-top:8px">
        <label>The 6 digit code the app now shows <input type="text" id="mfacode" inputmode="numeric" autocomplete="one-time-code" maxlength="6" required></label>
        <button type="submit" class="gbtn">Switch on</button>
        <button type="button" class="gbtn" id="mfacancel">Cancel</button>
      </form>
    </div>
    <div id="mfarec" class="note" hidden></div>
    <form id="mfaoff" class="pinform" autocomplete="off" hidden>
      <label>Password, to switch it off <input type="password" id="mfapw" autocomplete="current-password" required></label>
      <button type="submit" class="gbtn">Switch off</button>
    </form>
    <div class="pinform" style="margin-top:8px"><button type="button" class="gbtn" id="mfastart" hidden>Set up two factor sign in</button></div>
  </section>

  <section class="panel" id="userpanel" hidden>
    <h3>Users</h3>
    <div id="userlist">Loading…</div>
    <form id="userform" class="pinform" autocomplete="off">
      <label>User name <input type="text" id="un" pattern="[a-z][a-z0-9._\-]{1,31}" autocapitalize="off" spellcheck="false" required></label>
      <label>Role <select id="ur"><option value="viewer">viewer</option><option value="operator">operator</option><option value="admin">admin</option></select></label>
      <label>Password, empty keeps the current one <input type="password" id="upw" autocomplete="new-password" maxlength="128"></label>
      <button type="submit" class="gbtn">Add or change</button>
      <button type="button" class="gbtn" id="userclose">Close</button>
    </form>
    <div class="note" id="usermsg">Saved on both Pis, so the same users work everywhere. Viewers see the dashboard, operators also run tasks, admins also change settings and users and read the audit trail. Five wrong passwords lock a user for 15 minutes.</div>
  </section>

  <section class="panel" id="auditpanel" hidden>
    <h3>Audit trail</h3>
    <div class="pinform">
      <label>Pi <select id="apick"></select></label>
      <button type="button" class="gbtn" id="auditcsv">Export CSV</button>
      <button type="button" class="gbtn" id="auditjson">Export JSON lines</button>
      <button type="button" class="gbtn" id="auditclose">Close</button>
    </div>
    <div class="note" id="auditver"></div>
    <div class="auditwrap"><table class="ulist" id="audittab"></table></div>
  </section>

  <section class="panel" id="alertpanel" hidden>
    <h3>Alerts</h3>
    <form id="alertform" class="afs" autocomplete="off">
      <fieldset class="wide"><legend>When to send</legend>
        <label class="chk"><input type="checkbox" id="a_on"> Send alerts</label>
        <label class="chk"><input type="checkbox" id="a_e_dns"> DNS stops answering on a Pi</label>
        <label class="chk"><input type="checkbox" id="a_e_peer"> The other Pi stops answering DNS</label>
        <label class="chk"><input type="checkbox" id="a_e_vip"> The shared address moves to another Pi</label>
        <label class="chk"><input type="checkbox" id="a_e_hot"> A Pi runs hotter than the alarm line</label>
        <label class="chk"><input type="checkbox" id="a_e_sync"> nebula-sync fails</label>
        <label class="chk"><input type="checkbox" id="a_e_storage"> The SSD or SD card shows wear or errors</label>
        <label class="chk"><input type="checkbox" id="a_e_maint"> The maintenance window finished, failed or was skipped</label>
        <label class="chk"><input type="checkbox" id="a_e_cert"> An HTTPS certificate runs out within three weeks</label>
        <label>Quiet period between alerts of the same kind, minutes <input type="number" id="a_quiet" min="5" max="1440"></label>
        <label>Remind about a problem that lasts, every so many hours <input type="number" id="a_rem" min="1" max="72"></label>
        <label>At most this many messages an hour <input type="number" id="a_max" min="1" max="60"></label>
      </fieldset>
      <fieldset><legend>ntfy</legend>
        <label class="chk"><input type="checkbox" id="a_ntfy_on"> Use ntfy</label>
        <label>Server <input type="text" id="a_ntfy_url" placeholder="https://ntfy.sh"></label>
        <label>Topic, hard to guess <input type="text" id="a_ntfy_topic" placeholder="dpw-alerts-7f3k9q"></label>
        <label>Access token, if your topic needs one <input type="password" id="a_ntfy_token"></label>
      </fieldset>
      <fieldset><legend>Telegram</legend>
        <label class="chk"><input type="checkbox" id="a_tg_on"> Use Telegram</label>
        <label>Bot token, from @BotFather <input type="password" id="a_tg_token"></label>
        <label>Chat id <input type="text" id="a_tg_chat" placeholder="123456789"></label>
      </fieldset>
      <fieldset><legend>Email</legend>
        <label class="chk"><input type="checkbox" id="a_em_on"> Use email</label>
        <label>SMTP server <input type="text" id="a_em_host" placeholder="smtp.office365.com"></label>
        <label>Port <input type="number" id="a_em_port" min="1" max="65535"></label>
        <label>Security <select id="a_em_sec"><option value="starttls">STARTTLS</option><option value="ssl">SSL</option><option value="none">none</option></select></label>
        <label>User <input type="text" id="a_em_user"></label>
        <label>Password <input type="password" id="a_em_pw"></label>
        <label>From <input type="text" id="a_em_from"></label>
        <label>To, several separated by commas <input type="text" id="a_em_to"></label>
      </fieldset>
      <fieldset><legend>WhatsApp, through CallMeBot</legend>
        <label class="chk"><input type="checkbox" id="a_wa_on"> Use WhatsApp</label>
        <label>Your number with country code <input type="text" id="a_wa_phone" placeholder="+41791234567"></label>
        <label>CallMeBot API key <input type="password" id="a_wa_key"></label>
        <div class="note">Free for personal use. Send "I allow callmebot to send me messages" to the CallMeBot number on WhatsApp first, it answers with your API key. The Help page has the steps.</div>
      </fieldset>
      <div class="wide pinform">
        <button type="submit" class="gbtn">Save to both Pis</button>
        <button type="button" class="gbtn" id="alerttest">Send a test</button>
        <button type="button" class="gbtn" id="alertclose">Close</button>
      </div>
    </form>
    <div class="note" id="alertmsg">Each Pi watches itself and the other one, so an alert still comes when one Pi is down. Every problem gets a back to normal message. Secrets stay on the Pis and show as stars here.</div>
  </section>

  <section class="panel" id="bkpanel" hidden>
    <h3>Backup destinations</h3>
    <div class="note">Every configuration backup, the nightly one at 03:30 and Back up now, is copied to each destination that is on, and every copy is checked after it arrives. Use at least one destination that is not this Pi's own disk.</div>
    <form id="bkform" class="afs" autocomplete="off"><div id="bklist" class="wide afs"></div>
      <div class="wide pinform">
        <label>Add <select id="bkadd"><option value="">a destination…</option><option value="smb">NAS share (SMB)</option><option value="rsync">another machine (rsync over ssh)</option><option value="rclone">cloud (rclone: SharePoint, OneDrive, Google Drive, S3…)</option><option value="local">a folder on this Pi (USB stick, second disk)</option></select></label>
        <span class="muted" style="font-size:12px;padding-bottom:6px">Save to</span>
        <span id="bk_to" class="tobox"></span>
        <button type="submit" class="gbtn">Save</button>
        <button type="button" class="gbtn" id="bkclose">Close</button>
      </div>
    </form>
    <div class="note" id="bkmsg"></div>
    <div class="note" id="bkkeys"></div>
  </section>

  <section class="panel" id="reppanel" hidden>
    <h3>Availability report</h3>
    <div class="pinform">
      <label>Month <select id="repmonth"></select></label>
      <button type="button" class="gbtn" id="repshow">Show</button>
      <button type="button" class="gbtn" id="reppdf">Download PDF</button>
      <button type="button" class="gbtn" id="repclose">Close</button>
    </div>
    <div id="repbox" class="note">DNS availability of the pair, outages and the time to recover, failovers, failover drills and every maintenance task, with a fingerprint written to the audit trail. Both Pis must be reachable for a complete report.</div>
  </section>

  <section class="panel" id="mtpanel" hidden>
    <h3>Maintenance window</h3>
    <form id="mtform" class="afs" autocomplete="off">
      <fieldset><legend>When</legend>
        <label class="chk"><input type="checkbox" id="m_on"> Update automatically in this window</label>
        <label>Day <select id="m_day"><option value="daily">every day</option><option value="mon">Monday</option><option value="tue">Tuesday</option><option value="wed">Wednesday</option><option value="thu">Thursday</option><option value="fri">Friday</option><option value="sat">Saturday</option><option value="sun">Sunday</option></select></label>
        <label>Start, local time of the Pis <input type="text" id="m_time" placeholder="03:00" pattern="[0-2][0-9]:[0-5][0-9]"></label>
        <label>The Pi that serves the network starts this many minutes later <input type="number" id="m_off" min="20" max="240"></label>
      </fieldset>
      <fieldset><legend>What, after a configuration backup</legend>
        <label class="chk"><input type="checkbox" data-t="apt-upgrade"> System updates</label>
        <label class="chk"><input type="checkbox" data-t="pihole-up"> Pi-hole</label>
        <label class="chk"><input type="checkbox" data-t="docker-update"> Docker containers</label>
        <label class="chk"><input type="checkbox" data-t="eeprom-update"> Boot firmware, restarts the Pi when there is one</label>
        <label class="chk"><input type="checkbox" data-t="dpw-update"> DNS Pair Watch itself, signed releases only</label>
        <label class="chk"><input type="checkbox" id="m_restart"> Restart when the updates need it</label>
      </fieldset>
      <div class="wide pinform"><button type="submit" class="gbtn">Save to both Pis</button><button type="button" class="gbtn" id="mtclose">Close</button></div>
    </form>
    <div class="note">The Pi that does not serve the network goes first. The other starts later and only if the first finished in good health and answers DNS, otherwise it skips this window and an alert says why. Every task keeps the usual safeguards.</div>
    <div class="note" id="mtmsg"></div>
  </section>

  <section class="panel" id="hipanel" hidden>
    <h3>Settings history</h3>
    <div class="pinform">
      <label>Pi <select id="hipick"></select></label>
      <button type="button" class="gbtn" id="hiexport">Export the settings</button>
      <label class="gbtn" style="flex-direction:row">Import a file <input type="file" id="hiimport" accept=".json,application/json" hidden></label>
      <button type="button" class="gbtn" id="hiclose">Close</button>
    </div>
    <div class="note">Every saved change keeps a version, the last 60 on each Pi. Secrets never leave the Pi: an exported file has stars instead, and a restore or import keeps the secrets that are set now. Users are not part of it.</div>
    <div id="hilist"></div>
    <div id="hidiff"></div>
    <div class="note" id="himsg"></div>
  </section>

  <section class="panel" id="intpanel" hidden>
    <h3>Integrations</h3>
    <form id="intform" class="afs" autocomplete="off">
      <fieldset><legend>Syslog to a SIEM</legend>
        <label class="chk"><input type="checkbox" id="i_on"> Send every audit entry by syslog (RFC 5424)</label>
        <label>Receiver, for example Wazuh, Splunk or Graylog <input type="text" id="i_host" placeholder="192.168.2.20"></label>
        <label>Port <input type="number" id="i_port" min="1" max="65535"></label>
        <label>Protocol <select id="i_proto"><option value="udp">UDP</option><option value="tcp">TCP</option></select></label>
      </fieldset>
      <fieldset><legend>Prometheus</legend>
        <div class="note" id="i_murl"></div>
        <div class="note" id="i_tok"></div>
        <div class="pinform"><button type="button" class="gbtn" id="i_newtok">Make a new metrics token</button></div>
      </fieldset>
      <div class="wide pinform"><button type="submit" class="gbtn">Save to both Pis</button><button type="button" class="gbtn" id="intclose">Close</button></div>
    </form>
    <div class="note" id="intmsg"></div>
  </section>

  <section class="panel" id="driftpanel" hidden>
    <h3>What differs between the two Pis</h3>
    <div id="driftbox"></div>
    <div class="note">nebula-sync copies the master to the backup. If something stays different after a sync, it is usually set on the backup by hand, or nebula-sync does not copy that part.</div>
    <div class="pinform" style="margin-top:8px"><button type="button" class="gbtn" id="driftclose">Close</button></div>
  </section>

  <section class="panel" id="devpanel" hidden>
    <h3 id="devtitle">Device</h3>
    <div id="devbox"></div>
    <div class="pinform" style="margin-top:8px"><button type="button" class="gbtn" id="devclose">Close</button></div>
  </section>

  <section class="panel compact" id="compact"></section>

  <section class="panel pair" id="pair"></section>

  <section class="cards" id="cards"></section>

  <section class="panel">
    <h3>Queries over time</h3>
    <div class="legend" id="qlegend"></div>
    <div id="qchart"></div>
  </section>

  <section class="panel" id="noisysec">
    <h3>Noisy devices in this period</h3>
    <div id="noisy" class="muted">Looking…</div>
  </section>

  <section class="panel">
    <h3>Temperature</h3>
    <div class="legend" id="tlegend"></div>
    <div id="tchart"></div>
    <div class="note" id="tnote"></div>
  </section>

  <section class="panel">
    <h3>DNS answering</h3>
    <div class="legend" id="slegend"></div>
    <div id="strips"></div>
  </section>

  <div id="lboxes"></div>

  <section class="panel">
    <h3>Public DNS services seen from your line, encrypted (what the Pis use)</h3>
    <div class="legend" id="ulegend0"></div>
    <div id="uchart0"></div>
  </section>

  <section class="panel">
    <h3>Public DNS services seen from your line, ordinary DNS on port 53 (for comparison)</h3>
    <div class="legend" id="ulegend1"></div>
    <div id="uchart1"></div>
    <div class="note">Red marks along the bottom are tests that got no answer. Encrypted answering while ordinary DNS fails means something on the line is blocking DNS, not that the service is down.</div>
  </section>

  <section class="panel">
    <h3 id="evtitle">Outages and restarts in this period</h3>
    <div id="events"></div>
  </section>
  <footer class="foot" id="foot"></footer>
</main>
</div>
<div class="tip" id="tip"></div>

<script src="i18n.js"></script>
<script>
// The two Pis, the shared address and the temperature limits come from /api/config (the Settings panel).
const PIS = [];
let CFG = null;
let HOT = 70, ALERT = 80;         // °C: from HOT a temperature shows red and bold, ALERT is the alarm line on the chart
let SHARED = "";                  // the address that moves between the Pis on failover, empty when there is none
const RAW_GAP = 300;              // raw samples every 2 min, a longer silence is a gap
const HOUR_GAP = 2 * 3600 + 60;   // hourly points
let view = { hours: 24, from: null, to: null };   // from/to set when dates are picked
let showAll = false;
const emptyState = () => ({ latest: null, info: null, gravity: null, action: null, backups: [], series: [], hourly: false, events: [], err: null });
let st = [emptyState(), emptyState()];
const qstats = [null, null];        // live query counts for the chosen period, one per Pi
let SITES = [{ name: "Home", shared_ip: "" }];
const shown = {};                   // the number each live count shows now, so changes can roll over
let ups = { rows: [], hourly: false, from: 0, to: 0 };
const $ = id => document.getElementById(id);
const APP_VERSION = "29", APP_DATE = "2026-12-13";   // shown in the footer, and compared with what each Pi runs
const COLORS = [0, 1, 2, 3, 4, 5, 6, 7].map(k => `var(--s${k})`);
// an IPv6 address goes into a URL in square brackets
const hostOf = ip => ip && ip.includes(":") ? `[${ip}]` : ip;
const isIP = v => /^(25[0-5]|2[0-4]\d|1?\d?\d)(\.(25[0-5]|2[0-4]\d|1?\d?\d)){3}$/.test(v) ||
  (/^[0-9a-f:.]+$/i.test(v) && v.includes(":") && (() => { try { new URL(`http://[${v}]/`); return true; } catch (e) { return false; } })());
// Pis at the same site cover for each other; each site may have its own shared address
const sharedOf = i => (SITES.find(x => x.name === PIS[i].site) || {}).shared_ip || "";
const matesOf = i => PIS.map((p, j) => j).filter(j => j !== i && PIS[j].ip && PIS[j].site === PIS[i].site);
const firstPi = pred => { const i = PIS.findIndex((p, k) => pred(k)); return i < 0 ? undefined : i; };
const multiSite = () => SITES.length > 1;
function applyConfig(c) {
  CFG = c;
  HOT = c.hot; ALERT = c.alert;
  SITES = (c.sites && c.sites.length) ? c.sites : [{ name: "Home", shared_ip: c.shared_ip || "" }];
  SHARED = SITES[0].shared_ip || "";
  PIS.length = 0;
  c.pis.forEach((p, i) => {
    const port = p.port || c.port;
    PIS.push({ name: p.name, short: p.role || p.name, ip: p.ip, port, color: COLORS[i % COLORS.length], ssh: p.ssh_user || "",
               site: p.site || SITES[0].name, base: p.ip ? `${location.protocol}//${hostOf(p.ip)}:${port}` : null });
  });
  // every per Pi list grows or shrinks with the number of Pis
  const fit = (arr, make) => { while (arr.length < PIS.length) arr.push(make()); arr.length = PIS.length; };
  fit(st, emptyState); fit(qstats, () => null); fit(proxySel, () => null); fit(refreshing, () => false);
  const box = n => PIS.map((p, i) => `<label class="chk"><input type="checkbox" data-pi="${i}" checked> ${esc(p.short)}</label>`).join("");
  $("s_to").innerHTML = box(); $("bk_to").innerHTML = box();
  $("lboxes").innerHTML = PIS.map((p, i) => `<section class="panel"><h3>Lookup time for a new name, ${esc(p.short.toLowerCase())} (ms)</h3>` +
    `<div class="legend" id="llegend${i}"></div><div id="lchart${i}"></div></section>`).join("");
  const biggest = Math.max(...SITES.map(x => PIS.filter(p => p.site === x.name).length));
  $("cards").style.setProperty("--cols", Math.min(3, Math.max(2, biggest)));
}
const ticked = id => [...document.querySelectorAll(`#${id} input[data-pi]`)].filter(x => x.checked).map(x => +x.dataset.pi);
async function loadConfig() {
  // ask the Pi this page came from, then remember the answer in case it is away next time
  try {
    const r = await fetch("/api/config?t=" + Date.now(), { cache: "no-store" });
    if (r.ok) { const c = await r.json(); try { localStorage.setItem("dpw-config", JSON.stringify(c)); } catch (e) {} return c; }
  } catch (e) {}
  try { const c = JSON.parse(localStorage.getItem("dpw-config")); if (c && c.pis) return c; } catch (e) {}
  return { pis: [{ name: "Pi 1", role: "", ip: location.hostname }, { name: "Pi 2", role: "", ip: "" }], shared_ip: "",
           port: +location.port || 8099, https: location.protocol === "https:", hot: 70, alert: 80 };
}
var proxySel = [null, null];         // proxy servers ticked but not applied yet, per Pi
const ACTION_NAMES = { "proxy-servers": "Proxy servers change", "pihole-up": "Pi-hole upgrade", "apt-update": "Check for updates", "apt-upgrade": "System update", "eeprom-update": "Boot firmware update",
  "docker-update": "Container update", "nebula-sync": "Sync with nebula-sync", "backup-test": "Backup destination test", "failover-drill": "Failover drill", "dpw-update": "Dashboard update", "reboot": "Restart", "backup": "Configuration backup" };
// the newest published release, asked from GitHub by this browser (the Pis only contact GitHub when you press Update dashboard)
const RELEASES = "https://api.github.com/repos/JZep2025/DNS-Pair-Watch/releases/latest";
let LATEST = null;
async function checkRelease() {
  try {
    const r = await fetch(RELEASES, { cache: "no-store" });
    if (!r.ok) return;
    const j = await r.json(), m = /(\d+)/.exec(j.tag_name || "");
    if (m) LATEST = { version: +m[1], url: j.html_url };
  } catch (e) {}
}
const newerRelease = c => LATEST && c.s.version && LATEST.version > +c.s.version.version;
const isBusy = (x, now) => !!x && (((x.state === "running" || x.state === "queued") && now - (x.started || 0) < 2700) || (x.state === "restarting" && now - (x.started || 0) < 900));
const busyPi = (i, now) => isBusy(st[i].action, now) || isBusy(st[i].gravity, now);
const PROVIDERS = [["Quad9", "var(--p0)"], ["Google", "var(--p1)"], ["Cloudflare", "var(--p2)"]];

function csvRows(text) {
  const lines = text.trim().split("\n");
  const head = lines.shift().split(",");
  return lines.filter(l => l).map(l => { const v = l.split(","), r = {}; head.forEach((h, i) => r[h] = v[i]); return r; });
}
const num = v => v === undefined || v === "" ? null : +v;

function range() {
  if (view.from) return [view.from, view.to];
  const now = Date.now() / 1000;
  return [now - view.hours * 3600, now];
}

async function loadPi(i) {
  const p = PIS[i];
  if (!p.base) { st[i] = { ...emptyState(), err: "not set" }; return; }
  const [from, to] = range().map(Math.floor);
  const hourly = to - from > 8 * 86400;
  {
    const get = async (path, json) => {
      const r = await fetch(p.base + path + (path.includes("?") ? "&" : "?") + "t=" + Date.now(), { cache: "no-store", headers: authH(i) });
      if (!r.ok) throw new Error(r.status);
      return json ? r.json() : r.text();
    };
    try {
      const [latest, info, gravity, action, backups, version, bdest, drills, maint, series, events] = await Promise.all([
        get("/api/latest", true),
        get("/info.json", true).catch(e => { if (e.message === "401") throw e; return null; }),
        get("/gravity.json", true).catch(() => null),
        get("/action.json", true).catch(() => null),
        get("/api/backups", true).catch(() => []),
        get("/version.json", true).catch(() => null),
        get("/backup_dest.json", true).catch(() => ({})),
        get("/drills.json", true).catch(() => []),
        get("/maint.json", true).catch(() => ({})),
        get(`/api/${hourly ? "hourly" : "raw"}?from=${from}&to=${to}`, false),
        get(`/api/events?from=${from}&to=${to}`, true)
      ]);
      const rows = csvRows(series).map(r => hourly
        ? { ts: +r.ts, temp: num(r.temp_avg), tmax: num(r.temp_max), pct: +r.dns_ok_pct, ok: +r.dns_ok_pct === 100, ms: num(r.ms_avg), msmax: num(r.ms_max) }
        : { ts: +r.ts, temp: num(r.temp), tmax: num(r.temp), pct: r.dns_ok === "1" ? 100 : 0, ok: r.dns_ok === "1", ms: num(r.dns_ms), msmax: num(r.dns_ms) });
      st[i] = { latest, info, gravity, action, backups, version, bdest, drills, maint, series: rows, hourly, events, err: null };
    } catch (e) {
      st[i] = { ...st[i], err: e.message === "401" ? "signin" : "unreachable" };
    }
  }
}
async function loadUpstreams() {
  // both Pis share the same internet line, so the master's tests are shown, or the backup's if the master is away
  const [from, to] = range().map(Math.floor);
  for (const p of PIS) {
    if (!p.base) continue;
    try {
      const r = await fetch(`${p.base}/api/upstreams?from=${from}&to=${to}&t=${Date.now()}`, { cache: "no-store" });
      if (!r.ok) continue;
      const hourly = to - from > 8 * 86400;
      ups = { hourly, from, to, source: p.short, rows: csvRows(await r.text()).map(x => ({
        ts: +x.ts, p: x.provider, doh: num(x.doh_ms), d53: num(x.dns53_ms),
        dohFail: hourly ? +x.doh_fail_pct : (x.doh_ms === "" ? 100 : 0), d53Fail: hourly ? +x.dns53_fail_pct : (x.dns53_ms === "" ? 100 : 0) })) };
      return;
    } catch (e) {}
  }
}
async function load() {
  await Promise.all([...PIS.map((p, i) => loadPi(i)), ...PIS.map((p, i) => loadStats(i)), loadUpstreams(), loadNoisy(), loadQseries()]);
  render();
}

// Refresh one Pi: ask it for a fresh reading, then reload only that Pi until the new data arrives
var refreshing = [false, false];
async function refreshPi(i) {
  if (refreshing[i]) return;
  refreshing[i] = true; render();
  const before = { ts: st[i].latest?.ts || 0, gen: st[i].info?.generated || 0 };
  if (!PIS[i].base) { refreshing[i] = false; return; }
  try { await fetch(PIS[i].base + "/api/refresh", { method: "POST" }); } catch (e) {}
  for (let k = 0; k < 20; k++) {
    await new Promise(r => setTimeout(r, 2000));
    await loadPi(i);
    const s = st[i];
    if (s.err || ((s.latest?.ts || 0) > before.ts && (s.info?.generated || 0) > before.gen)) break;
  }
  refreshing[i] = false; render();
}

const H24 = { hour: "2-digit", minute: "2-digit", hourCycle: "h23" };
const fmtTime = ts => new Date(ts * 1000).toLocaleString(DPW_LOC(), { day: "2-digit", month: "short", year: "numeric", ...H24 });
const fmtClock = ts => new Date(ts * 1000).toLocaleTimeString(DPW_LOC(), H24);
const fmtDay = ts => new Date(ts * 1000).toLocaleDateString(DPW_LOC(), { day: "numeric", month: "short", year: "numeric" });
function showVer() { document.getElementById("appver").textContent = `Version ${APP_VERSION}, ${fmtDay(Date.parse(APP_DATE) / 1000)}`; }
showVer();
function fmtDur(s) {
  s = Math.round(s);
  if (s < 90) return s + " s";
  const m = Math.round(s / 60);
  if (m < 90) return m + " min";
  const h = Math.floor(m / 60);
  if (h < 48) return h + " h " + (m % 60) + " min";
  return Math.floor(h / 24) + " " + DPW_I18N.unit("d") + " " + (h % 24) + " h";
}
function fmtUptime(s) {
  const d = Math.floor(s / 86400), h = Math.floor(s % 86400 / 3600), m = Math.floor(s % 3600 / 60);
  return (d ? d + " " + DPW_I18N.unit("d") + " " : "") + (d || h ? h + " h " : "") + m + " min";
}
function throttleText(hex) {
  if (!hex) return { text: "not reported on this machine", cls: "muted" };
  const v = parseInt(hex, 16) || 0, now = [];
  if (v & 0x1) now.push("under-voltage");
  if (v & 0x4) now.push("throttled");
  if (v & 0x8) now.push("soft temp limit");
  if (now.length) return { text: now.join(", "), cls: "bad" };
  if (v & 0xF0000) return { text: "earlier since boot", cls: "warn" };
  return { text: "none", cls: "ok" };
}
const lines = s => s ? String(s).split(", ").map(esc).join("<br>") : "–";
const esc = s => String(s ?? "").replace(/[&<>"]/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c]));

function cards(now) {
  // Both cards get exactly the same rows in the same order, so they line up like a mirror.
  const C = PIS.map((p, i) => {
    const s = st[i], last = s.latest || {}, inf = s.info || {}, g = s.gravity || {};
    const has = !!s.latest, age = has ? now - last.ts : Infinity, stale = !has || age > RAW_GAP || !!s.err;
    const pi5 = /Pi 5/.test(inf.model || "");
    return { p, i, s, last, inf, g, has, age, stale, pi5, nomeas: inf.is_pi === false ? "not measured on this machine" : pi5 ? "no reading" : "a Pi 4 cannot measure it" };
  });
  const tempCell = v => v == null ? "–" : `<span class="${v >= HOT ? "hot" : "ok"}">${v.toFixed(1)} °C</span>`;
  const ROWS = [
    { cat: "Status" },
    ["DNS", c => c.s.err === "not set" ? `<span class="warn">not set up, add its address in Settings</span>`
      : c.s.err === "signin" ? `<span class="warn">sign in to see this Pi</span>`
      : c.s.err && location.protocol === "https:" ? `<span class="bad">cannot reach</span><br><a href="${esc(c.p.base)}/" target="_blank" rel="noopener">open it once to accept its certificate</a>`
      : c.s.err ? `<span class="bad">cannot reach</span>` : !c.has ? "no data yet" : c.stale ? `<span class="warn">no recent data</span>` : c.last.ok ? `<span class="ok">answering</span>` : `<span class="bad">NOT answering</span>`],
    ["DNS answered", c => {
      const r = (c.s.series || []).filter(x => x.pct != null);
      if (!r.length) return "–";
      const pct = r.reduce((a, x) => a + x.pct, 0) / r.length;
      return `<span class="${pct >= 99.9 ? "ok" : pct >= 99 ? "warn" : "bad"}">${pct >= 99.995 ? "100" : pct.toFixed(pct >= 99 ? 2 : 1)}%</span> <span class="muted">of checks, ${rangeLabel()}</span>`;
    }],
    ["Failover drill", c => {
      const d = (c.s.drills || []).slice(-1)[0];
      if (!d) return sharedOf(c.i) ? `<span class="muted">none yet</span>` : "–";
      return `<span class="${d.ok ? (now - d.when > 35 * 86400 ? "warn" : "ok") : "bad"}">${d.ok ? "passed" : "failed"} ${fmtTime(d.when)}</span><br><span class="muted">${esc(d.note || "")}</span>`;
    }],
    ["keepalived", c => {
      const k = c.inf.keepalived;
      if (k == null) return "–";
      const who = `<br><span class="muted">${k.ours ? "set up by DNS Pair Watch" : "your own setup"}</span>`;
      if (!k.active) return `<span class="${sharedOf(c.i) ? "bad" : "muted"}">not running</span>` + who;
      if (k.state === "FAULT") return `<span class="bad">fault, its DNS check fails</span>` + who;
      if (k.state === "MASTER" || (!k.state && c.last.vip === 1)) return `<span class="ok">holds the shared address</span>` + who;
      if (k.state === "BACKUP" || c.last.vip === 0) return `<span class="ok">standing by</span>` + who;
      return `<span class="ok">running</span>` + who;
    }],
    ["Last lookup time", c => c.has && c.last.ok && c.last.ms != null ? c.last.ms + " ms" : "–"],
    ["Up for", c => c.has && c.last.up != null && !c.stale ? fmtUptime(c.last.up + c.age) : "–"],
    ["Last sample", c => c.has ? `${fmtClock(c.last.ts)} (${fmtDur(c.age)} ago)` : "–"],
    { cat: "Updates" },
    ["Pi-hole", c => !c.has ? "–" : c.last.ph > 0 ? `<span class="hot">upgrade available</span>` : `<span class="ok">up to date</span>`],
    ["Pi-hole versions", c => {
      const v = c.inf.pihole_versions || [];
      if (!v.length) return "–";
      return v.map(x => x.latest && x.latest !== x.cur ? `${esc(x.name)} ${esc(x.cur)} <span class="hot">→ ${esc(x.latest)}</span>` : `${esc(x.name)} ${esc(x.cur)}`).join("<br>");
    }],
    ["Pi-hole sync", c => {
      const n = c.inf.nebula, me = c.p.ip || c.inf.ip;
      const src = me ? firstPi(j => j !== c.i && (((st[j].info || {}).nebula || {}).replicas || []).some(u => u.includes(hostOf(me)) || u.includes(me))) : undefined;
      const o = src != null ? st[src].info.nebula : null;
      const when = ts => `${fmtTime(ts)} (${fmtDur(now - ts)} ago)`;
      const last = x => x.last_ok && (!x.last_fail || x.last_ok >= x.last_fail) ? `<span class="ok">last sync ${when(x.last_ok)}</span>`
        : x.last_fail ? `<span class="bad">last sync failed ${when(x.last_fail)}</span>${x.last_error ? `<br><span class="muted">${esc(x.last_error)}</span>` : ""}`
        : `<span class="muted">no sync in its recent log</span>`;
      if (n) {
        const to = (n.replicas || []).map(u => u.replace(/^https?:\/\//, "").replace(/\/.*$/, "")).join(", ");
        return (n.running ? "" : `<span class="bad">nebula-sync is not running</span><br>`) + last(n) +
          `<br><span class="muted">sends ${n.full ? "everything" : "the chosen parts"} to ${esc(to || "no replica")}, ${esc(cronText(n.cron))}</span>`;
      }
      if (o && me && (o.replicas || []).some(u => u.includes(me))) return last(o) + `<br><span class="muted">receives from ${esc(PIS[src].name)} through nebula-sync</span>`;
      return `<span class="muted">no nebula-sync seen</span>`;
    }],
    ["System packages", c => {
      if (!c.has) return "–";
      const n = c.last.os > 0 ? `<span class="warn">${c.last.os} waiting</span>` : `<span class="ok">up to date</span>`;
      return n + (c.inf.reboot_required ? `<br><span class="hot">restart needed</span>` : "");
    }],
    ["Docker containers", c => {
      const l = c.inf.containers;
      if (!l) return "–";
      if (!l.length) return `<span class="muted">none</span>`;
      return l.map(x => `${esc(x.name)}<br><span class="muted">${esc(x.image)}, ${esc(x.status)}${x.compose ? "" : ", not managed by Compose"}</span>`).join("<br>");
    }],
    ["Maintenance window", c => {
      const m = c.s.maint || {};
      if (!m.state) return `<span class="muted">no run yet</span>`;
      const cls = { done: "ok", running: "warn", restarting: "warn", failed: "bad", skipped: "bad" }[m.state] || "";
      return `<span class="${cls}">${esc(m.state)} ${fmtTime(m.finished || m.started || m.window)}</span>` + (m.note ? `<br><span class="muted">${esc(m.note)}</span>` : "");
    }],
    ["Last task", c => {
      const a = c.s.action || {};
      if (!a.action) return `<span class="muted">none yet</span>`;
      const what = ACTION_NAMES[a.action] || a.action;
      if (isBusy(a, now)) return `<span class="warn">${what}, ${a.state === "restarting" ? "restarting" : "running"} since ${fmtClock(a.started)}</span>`;
      if (a.state === "done") return `<span class="ok">${what}, done ${fmtTime(a.finished)}</span>` + (a.after && a.before !== a.after ? `<br><span class="muted">${esc(a.after)}</span>` : "") + (a.note ? `<br><span class="warn">${esc(a.note)}</span>` : "");
      return `<span class="bad">${what}, ${a.state === "refused" ? "not started" : "failed"} ${fmtTime(a.finished)}</span>${a.note ? "<br>" + esc(a.note) : ""}`;
    }],
    ["Maintenance", c => {
      const mates = matesOf(c.i), mine = busyPi(c.i, now), other = mates.some(j => busyPi(j, now)), off = !c.has || !!c.s.err, nopeer = !mates.length;
      const viewer = !!sessionOf(c.i) && !can("operator", c.i);
      const dis = off || mine || other || nopeer || viewer;
      const btn = (act, label, extra) => `<button class="gbtn abtn" data-pi="${c.i}" data-act="${act}" ${dis || extra ? "disabled" : ""}>${label}</button>`;
      const docker = /^Docker/.test(c.inf.pihole_runtime || "");
      const ee = c.inf.eeprom, composed = (c.inf.containers || []).some(x => x.compose);
      const dpw = `<button class="gbtn abtn" data-pi="${c.i}" data-act="dpw-update" ${off || mine || !newerRelease(c) ? "disabled" : ""}>Update dashboard</button>`;
      return `<span class="btnrow">${btn("pihole-up", "Upgrade Pi-hole", docker || !(c.last.ph > 0))}${btn("apt-update", "Check for updates")}${btn("apt-upgrade", "Install system updates", !(c.last.os > 0))}` +
        (ee ? btn("eeprom-update", "Update boot firmware", ee.state !== "update available") : "") +
        (composed ? btn("docker-update", "Update containers") : "") + (c.inf.nebula ? btn("nebula-sync", "Sync now", !c.inf.nebula.running && !/^Exited/.test(c.inf.nebula.status || "")) : "") +
        (sharedOf(c.i) && c.last.vip === 1 ? btn("failover-drill", "Failover drill") : "") + dpw + `${btn("reboot", "Restart")}</span>` +
        (docker && c.last.ph > 0 ? `<br><span class="muted">Pi-hole runs in Docker, update it by pulling a new image</span>` : "") +
        (viewer ? `<br><span class="muted">you are a viewer, an operator or admin can run these</span>` : "") +
        (nopeer ? `<br><span class="muted">set up another Pi at this site first, these tasks need it to answer DNS meanwhile</span>` : other && !mine ? `<br><span class="muted">waiting for another Pi at this site to finish</span>` : "");
    }],
    { cat: "Temperatures" },
    ["Processor", c => tempCell(c.has ? c.last.temp : null)],
    ["SSD", c => c.last.nvme != null ? tempCell(c.last.nvme) : (c.inf.ssd && c.inf.ssd !== "none" ? "no sensor reading" : "no SSD")],
    ["SD card", c => c.inf.sd && c.inf.sd !== "none" ? `<span class="muted">SD cards have no sensor</span>` : "no SD card"],
    ["Throttling now", c => { if (!c.has) return "–"; const t = throttleText(c.last.thr); return `<span class="${t.cls}">${t.text}</span>`; }],
    { cat: "Power and cooling" },
    ["Fan", c => { const f = c.inf.fan || "–"; return c.last.fan != null ? `${esc(f)}<br>${c.last.fan.toLocaleString(DPW_LOC())} rpm` : esc(f); }],
    ["Input voltage", c => c.last.volts != null ? `<span class="${c.last.volts < 4.8 ? "bad" : "ok"}">${c.last.volts.toFixed(2)} V</span>` : `<span class="muted">${c.nomeas}</span>`],
    ["Power draw now", c => c.last.watts != null ? `${c.last.watts.toFixed(2)} W` : `<span class="muted">${c.nomeas}</span>`],
    ["Energy last 24 h", c => c.last.wh_24h != null ? `${c.last.wh_24h} Wh (average ${c.last.avg_w_24h} W)` : c.has && !c.pi5 ? `<span class="muted">${c.nomeas}</span>` : "–"],
    ["Energy today", c => c.last.wh_today != null ? `${c.last.wh_today} Wh` : c.has && !c.pi5 ? `<span class="muted">${c.nomeas}</span>` : "–"],
    { cat: "Network" },
    ["Ethernet link", c => esc(c.inf.link || "–")],
    ["Power source", c => esc(c.inf.power_source || "–")],
    { cat: "DNS servers" },
    ["Pi-hole forwards to", c => lines(c.inf.upstreams)],
    ["Encrypted proxy", c => !c.inf.proxy_state ? "–" : `<span class="${c.inf.proxy_state === "active" ? "ok" : "bad"}">${esc(c.inf.proxy_state)}</span>`],
    ["Proxy servers", c => {
      const pc = c.inf.proxy_choice;
      if (!pc || !pc.available.length) {
        if (!c.inf.proxy_servers) return "–";
        const l = c.inf.proxy_servers.split(", ").map(x => /no answer/.test(x) ? `<span class="bad">${esc(x)}</span>` : esc(x)).join("<br>");
        return l + (c.inf.proxy_measured ? `<br><span class="muted">measured ${fmtClock(c.inf.proxy_measured)}</span>` : "");
      }
      // tick boxes for every server the proxy knows, the fastest marked, ticks kept until applied
      const timed = pc.available.filter(s => s.ms != null).sort((a, b) => a.ms - b.ms);
      const fastest = timed.length ? timed[0].name : null;
      const sel = proxySel[c.i] || pc.available.filter(s => s.used).map(s => s.name);
      const changed = proxySel[c.i] && proxySel[c.i].slice().sort().join() !== pc.available.filter(s => s.used).map(s => s.name).sort().join();
      const boxes = pc.available.map(s => `<label class="pchk"><input type="checkbox" class="pbox" data-pi="${c.i}" value="${esc(s.name)}" ${sel.includes(s.name) ? "checked" : ""}> ${esc(s.label)} <span class="${s.ms == null ? "bad" : s.name === fastest ? "ok" : "muted"}">${s.ms == null ? "no answer" : Math.round(s.ms) + " ms"}</span>${s.name === fastest ? ` <span class="ok">fastest</span>` : ""}</label>`).join("<br>");
      const slow = timed.length > 1 && sel.includes(timed[timed.length - 1].name) && timed[timed.length - 1].ms > 3 * timed[0].ms
        ? `<br><span class="muted">${esc(timed[timed.length - 1].label)} is much slower from your line. The proxy already sends most questions to the two fastest it may use (strategy ${esc(pc.strategy)}), so keeping it mainly adds a spare.</span>` : "";
      return boxes + `<br><span class="btnrow"><button class="gbtn pxbtn" data-pi="${c.i}" ${changed && sel.length ? "" : "disabled"}>Apply</button></span>` +
        (c.inf.proxy_measured ? `<br><span class="muted">measured ${fmtClock(c.inf.proxy_measured)}</span>` : "") + slow;
    }],
    { cat: "Blocklists" },
    ["Domains blocked", c => c.inf.gravity_domains != null ? c.inf.gravity_domains.toLocaleString(DPW_LOC()) : "–"],
    ["Last gravity update", c => c.inf.gravity_updated ? fmtTime(c.inf.gravity_updated) : "–"],
    ["Gravity status", c => {
      const g = c.g, running = g.state === "running" && now - (g.started || 0) < 1800;
      const label = running ? `<span class="warn">updating since ${fmtClock(g.started)}</span>` : g.state === "queued" ? `<span class="warn">queued</span>` : g.state === "failed" ? `<span class="bad">last update failed</span>` : `<span class="ok">idle</span>`;
      const block = busyPi(c.i, now) || matesOf(c.i).some(j => busyPi(j, now));
      return `${label}<br><button class="gbtn" data-pi="${c.i}" ${running || block || c.s.err ? "disabled" : ""}>${running ? "Updating…" : "Update gravity now"}</button>`;
    }],
    { cat: () => `Queries, ${rangeLabel()}`, key: "Queries" },
    ["Counted", c => `<span id="sq-${c.i}-meta"></span>`],
    ["Queries", c => `<span id="sq-${c.i}-total"></span>`],
    ["Blocked", c => `<span id="sq-${c.i}-blocked"></span>`],
    ["Top blocked domains", c => `<span id="sq-${c.i}-dom"></span>`],
    ["Busiest devices", c => `<span id="sq-${c.i}-dev"></span>`],
    { cat: "Storage health" },
    ["SD card writes", c => {
      const h = c.inf.sd_health;
      if (!h) return "no SD card";
      return `${h.today_gb} GB today` + (h.avg_day_gb != null ? `<br>${h.avg_day_gb} GB a day on average` : "") + `<br><span class="muted">${h.total_gb} GB since ${fmtDay(h.since)}</span>`;
    }],
    ["SD card condition", c => {
      const h = c.inf.sd_health;
      if (!h) return "no SD card";
      const e = h.errors ? `<span class="hot">${h.errors} card errors since start</span>` : `<span class="ok">no card errors since start</span>`;
      return e + `<br><span class="muted">logs ${h.log2ram ? "kept in memory (log2ram)" : "written to the card"}</span>`;
    }],
    ["SSD wear", c => {
      const h = c.inf.ssd_health;
      if (!h) return c.inf.ssd && c.inf.ssd !== "none" ? "no reading" : "no SSD";
      if (h.missing_tool) return `<span class="muted">nvme-cli missing</span>`;
      const used = h.used_pct != null ? `<span class="${h.used_pct >= 80 ? "hot" : "ok"}">${h.used_pct}% of rated life used</span>` : "–";
      return used + (h.spare_pct != null ? `<br><span class="muted">${h.spare_pct}% spare blocks left</span>` : "");
    }],
    ["SSD errors", c => {
      const h = c.inf.ssd_health;
      if (!h || h.missing_tool) return h ? "–" : (c.inf.ssd && c.inf.ssd !== "none" ? "no reading" : "no SSD");
      const bad = (h.media_errors || 0) > 0 || (h.critical_warning || 0) > 0;
      return `<span class="${bad ? "hot" : "ok"}">${h.media_errors || 0} media errors${h.critical_warning ? ", warning flag set" : ""}</span><br><span class="muted">${h.unsafe_shutdowns ?? "–"} power cuts while running</span>`;
    }],
    ["SSD writes", c => {
      const h = c.inf.ssd_health;
      if (!h || h.missing_tool) return h ? "–" : (c.inf.ssd && c.inf.ssd !== "none" ? "no reading" : "no SSD");
      return `${h.written_tb ?? "–"} TB written in total<br><span class="muted">${h.power_on_hours != null ? Math.round(h.power_on_hours / 24).toLocaleString(DPW_LOC()) + " days powered on" : ""}</span>`;
    }],
    { cat: "Backups" },
    ["Last configuration backup", c => {
      const b = c.s.backups || [];
      if (!b.length) return `<span class="warn">none yet</span>`;
      const age = now - b[0].time;
      return `<span class="${age > 30 * 3600 ? "warn" : "ok"}">${fmtTime(b[0].time)}</span><br><span class="muted">${b[0].size >= 1e6 ? (b[0].size / 1e6).toFixed(1) + " MB" : Math.max(1, Math.round(b[0].size / 1e3)) + " KB"}, ${b.length} kept</span>`;
    }],
    ["Copies elsewhere", c => {
      const d = Object.values(c.s.bdest || {});
      if (!d.length) return `<span class="muted">none set, see Backups</span>`;
      return d.map(x => `${esc(x.name)} ` + (x.ok ? `<span class="${now - x.when > 30 * 3600 ? "warn" : "ok"}">${x.test ? "test passed" : "copied"} ${fmtTime(x.when)}</span>`
        : `<span class="bad">failed ${fmtTime(x.when)}</span><br><span class="muted">${esc(x.error || "")}${x.last_ok ? ", last good copy " + fmtTime(x.last_ok) : ""}</span>`)).join("<br>");
    }],
    ["Download", c => {
      const b = c.s.backups || [];
      if (!b.length) return "–";
      const opts = b.map(x => `<option value="${esc(x.name)}">${fmtTime(x.time)}</option>`).join("");
      return `<select class="bsel" id="bsel${c.i}">${opts}</select><br><span class="btnrow"><button class="gbtn dbtn" data-pi="${c.i}">Download</button><button class="gbtn abtn" data-pi="${c.i}" data-act="backup" ${busyPi(c.i, now) ? "disabled" : ""}>Back up now</button></span>`;
    }],
    { cat: "Hardware" },
    ["Model", c => esc(c.inf.model || "–")],
    ["Board", c => c.inf.board ? esc(c.inf.board) + (c.inf.board_year_note ? `<br><span class="muted">year made: ${esc(c.inf.board_year_note)}</span>` : "") : "–"],
    ["Processor", c => esc(c.inf.cpu || "–")],
    ["Memory", c => esc(c.inf.memory || "–")],
    ["Memory type and speed", c => esc(c.inf.ram || "–")],
    ["Boot firmware", c => {
      const e = c.inf.eeprom, d = e && e.current ? fmtDay(e.current) : esc(c.inf.bootloader || "–");
      if (!e) return d;
      return d + (e.state === "update available" ? `<br><span class="hot">update available${e.latest ? ", dated " + fmtDay(e.latest) : ""}</span>` : `<br><span class="ok">up to date</span>`);
    }],
    ["SD card", c => esc(c.inf.sd || "–")],
    ["SSD", c => esc(c.inf.ssd || "–")],
    ["SSD details", c => {
      const d = c.inf.ssd_detail;
      if (!d) return c.inf.ssd && c.inf.ssd !== "none" ? `<span class="muted">details only for NVMe drives</span>` : "no SSD";
      const link = l => `PCIe Gen&nbsp;${l.gen} x${l.lanes}, up to about ${l.mbs.toLocaleString(DPW_LOC())}&nbsp;MB/s`;
      const out = [`made by ${esc(d.maker || "an unknown maker")}`, `NVMe${d.nvme ? " " + esc(d.nvme) : ""} SSD${d.model ? ", " + esc(d.model) : ""}`];
      if (d.max) out.push(`built for ${link(d.max)}`);
      if (d.now) out.push(`<span class="${d.max && d.now.mbs < d.max.mbs ? "warn" : "ok"}">connected at ${link(d.now)}</span>`);
      if (d.now && d.max && d.now.mbs < d.max.mbs) out.push(`<span class="muted">the port, not the drive, sets this limit</span>`);
      out.push(`firmware ${esc(d.firmware || "–")}${d.fw_slots ? `, ${d.fw_slots} firmware slots` : ""}`);
      out.push(`<span class="muted">firmware updates come only from the drive's maker</span>`);
      return out.join("<br>");
    }],
    ["SD card details", c => {
      const d = c.inf.sd_detail;
      if (!d) return c.inf.sd && c.inf.sd !== "none" ? "–" : "no SD card";
      const out = [`made by ${esc(d.maker || "an unknown maker")}${d.oem ? ` (${esc(d.oem)})` : ""}${d.date ? `, in ${esc(d.date)}` : ""}`,
                   `${esc(d.kind || "SD")} card${d.product ? " " + esc(d.product) : ""}`];
      if (d.classes && d.classes.length) out.push(`${d.classes.map(esc).join(", ")}${d.min_write ? `, writes at least ${d.min_write} MB/s` : ""}`);
      if (d.mode) out.push(`running at ${esc(d.mode.name)}${d.mode.mbs ? `, up to ${d.mode.mbs} MB/s` : ""}`);
      return out.join("<br>");
    }],
    ["System disk used", c => esc(c.inf.disk_used || "–")],
    ["OS", c => esc(c.inf.os || "–")],
    ["Pi-hole", c => lines((c.inf.pihole || "").replace(/ · /g, ", ")) + (c.inf.pihole_runtime ? `<br><span class="muted">${esc(c.inf.pihole_runtime)}</span>` : "")],
    ["Dashboard version", c => { const v = c.s.version && c.s.version.version ? c.s.version : null; if (!v) return c.has ? `<span class="warn">an older version, update this Pi</span>` : "–"; const same = v.version === APP_VERSION; return `<span class="${same ? "" : "hot"}">version ${esc(v.version)}, ${fmtDay(Date.parse(v.date) / 1000)}</span>` + (same ? "" : `<br><span class="muted">this page is version ${APP_VERSION}, update this Pi</span>`) + (newerRelease(c) ? `<br><span class="hot">version ${LATEST.version} is out</span> <a href="${esc(LATEST.url)}" target="_blank" rel="noopener">what is new</a>` : ""); }],
    { cat: "Peripherals" },
    ...[["usb", "USB devices", "nothing plugged in"], ["pcie", "PCIe devices", "none"], ["hat", "HAT board", "none reported"],
        ["displays", "Displays", "none connected"], ["cameras", "Cameras", "none"], ["wifi", "Wi-Fi", "none"],
        ["bluetooth", "Bluetooth", "none"], ["network", "Network ports", "none"]].map(([k, label, none]) => [label, c => {
      const per = c.inf.peripherals;
      if (!per) return "–";
      const l = per[k] || [];
      return l.length ? l.map(x => `${esc(x.name)}${x.detail ? `<br><span class="muted">${esc(x.detail)}</span>` : ""}`).join("<br>") : `<span class="muted">${none}</span>`;
    }])
  ];
  const span = ROWS.length + 1;
  const one = c => {
    const dot = c.stale ? "var(--gap)" : c.last.ok ? "var(--ok)" : "var(--bad)";
    let first = true, sec = "";
    const body = ROWS.map(r => {
      if (r.cat) {
        sec = typeof r.cat === "function" ? r.cat() : r.cat;
        const h = `<div class="cat${first ? " first" : ""}${openSecs().includes(r.key || sec) ? " open" : ""}" data-sec="${esc(r.key || sec)}">${sec}</div>`;
        sec = r.key || sec; first = false; return h;
      }
      return `<div class="row${openSecs().includes(sec) ? "" : " shut"}" data-sec="${esc(sec)}"><span>${r[0]}</span><span>${r[1](c)}</span></div>`;
    }).join("");
    return `<div class="card" data-pi="${c.i}" style="grid-row: span ${span}">
      <h2><span class="dot" style="background:${dot}"></span><span class="pname">${esc(c.p.name)}</span>${sharedOf(c.i) && c.has && c.last.vip === 1 && !c.stale ? ` <span class="badge" title="holds ${esc(sharedOf(c.i))}">Serving the network</span>` : ""}<span class="ip">${esc(c.inf.ip || c.p.ip || "no address")}</span>
        <button class="gbtn rbtn" data-pi="${c.i}" ${refreshing[c.i] ? "disabled" : ""}>${refreshing[c.i] ? "Refreshing…" : "Refresh"}</button>${c.p.ip && c.inf.pihole_web ? `<a class="gbtn rbtn tbtn" href="${c.inf.pihole_web.scheme}://${esc(hostOf(c.p.ip))}${[80, 443].includes(c.inf.pihole_web.port) ? "" : ":" + c.inf.pihole_web.port}/admin/" target="_blank" rel="noopener" title="Opens the Pi-hole web interface of ${esc(c.p.name)}">Pi-hole</a>` : ""}${c.p.ip ? `<a class="gbtn rbtn tbtn" href="ssh://${c.p.ssh ? encodeURIComponent(c.p.ssh) + "@" : ""}${esc(hostOf(c.p.ip))}" title="Opens your computer's own terminal with ssh ${c.p.ssh ? esc(c.p.ssh) + "@" : ""}${esc(c.p.ip)}">Terminal</a>` : ""}</h2>${body}</div>`;
  };
  // with more than one site, the cards are grouped under the name of their site
  document.getElementById("cards").innerHTML = multiSite()
    ? SITES.map(x => `<div class="sitehead">${esc(x.name)}${x.shared_ip ? ` <span class="muted">· ${esc(x.shared_ip)}</span>` : ""}</div>` +
        C.filter(c => c.p.site === x.name).map(one).join("")).join("")
    : C.map(one).join("");
  PIS.forEach((p, i) => paintStats(i));
  compactView(C, now);
}
// the sections a phone shows open; the same on every card, remembered in this browser
function openSecs() {
  if (!openSecs.v) { try { openSecs.v = JSON.parse(localStorage.getItem("dpw-open")); } catch (e) {} if (!Array.isArray(openSecs.v)) openSecs.v = ["Status"]; }
  return openSecs.v;
}
document.getElementById("cards").addEventListener("click", e => {
  const h = e.target.closest(".cat"); if (!h || window.innerWidth > 760) return;
  const k = h.dataset.sec, l = openSecs(), on = !l.includes(k);
  openSecs.v = on ? [...l, k] : l.filter(x => x !== k);
  try { localStorage.setItem("dpw-open", JSON.stringify(openSecs.v)); } catch (err) {}
  document.querySelectorAll(`#cards .cat[data-sec="${CSS.escape(k)}"]`).forEach(x => x.classList.toggle("open", on));
  document.querySelectorAll(`#cards .row[data-sec="${CSS.escape(k)}"]`).forEach(x => x.classList.toggle("shut", !on));
});
// one line per Pi at the top of a phone: answering or not, temperature and waiting updates; a tap goes to its card
function compactView(C, now) {
  $("compact").innerHTML = C.map(c => {
    const dot = c.stale ? "var(--gap)" : c.last.ok ? "var(--ok)" : "var(--bad)";
    const dns = c.s.err === "not set" ? `<span class="muted">not set up</span>` : c.s.err === "signin" ? `<span class="warn">sign in to see</span>`
      : c.s.err ? `<span class="bad">cannot reach</span>` : !c.has ? `<span class="muted">no data yet</span>` : c.stale ? `<span class="warn">no recent data</span>`
      : c.last.ok ? `<span class="ok">answering</span>` : `<span class="bad">NOT answering</span>`;
    const t = c.has && c.last.temp != null ? `<span class="${c.last.temp >= HOT ? "hot" : ""}">${c.last.temp.toFixed(1)} °C</span>` : "";
    const ups = !c.has ? "" : c.last.ph > 0 ? `<span class="hot">upgrade available</span>` : c.last.os > 0 ? `<span class="warn">${c.last.os} waiting</span>` : `<span class="ok">up to date</span>`;
    return `<button type="button" class="crow" data-pi="${c.i}"><span class="dot" style="background:${dot}"></span><span class="cname">${esc(c.p.name)}</span><span>${dns}</span>` +
      `<span class="cmeta">${[multiSite() ? esc(c.p.site) : "", t, ups, sharedOf(c.i) && c.last.vip === 1 && !c.stale ? `<span class="ok">Serving the network</span>` : ""].filter(Boolean).join(" · ")}</span></button>`;
  }).join("");
}
document.getElementById("compact").addEventListener("click", e => {
  const b = e.target.closest(".crow"); if (!b) return;
  const card = document.querySelector(`#cards .card[data-pi="${b.dataset.pi}"]`);
  if (card) card.scrollIntoView({ behavior: "smooth", block: "start" });
});

// ---- live query counts: asked from each Pi every 15 seconds for the chosen period
const RANGE_NAMES = { 6: "last 6 hours", 12: "last 12 hours", 24: "last 24 hours", 72: "last 3 days", 168: "last 7 days", 336: "last 14 days", 730: "last month", 2190: "last 3 months", 4380: "last 6 months", 8760: "last year" };
function rangeLabel() {
  if (view.from) return `${fmtDay(view.from)} to ${fmtDay(view.to - 86400)}`;
  return RANGE_NAMES[view.hours] || `last ${view.hours} hours`;
}
const rangeKey = () => view.from ? `${view.from}-${view.to}` : `h${view.hours}`;
async function loadStats(i) {
  const p = PIS[i];
  if (!p.base) { qstats[i] = null; return; }
  const key = rangeKey(), [from, to] = range().map(Math.floor);
  try {
    const r = await fetch(`${p.base}/api/stats?from=${from}&to=${to}&t=${Date.now()}`, { cache: "no-store", headers: authH(i) });
    if (!r.ok) throw new Error(r.status);
    const d = await r.json();
    if (key === rangeKey()) qstats[i] = { ...d, key };
  } catch (e) {
    if (key === rangeKey()) qstats[i] = { error: "unreachable", key };
  }
}
const nf = n => Math.round(n).toLocaleString(DPW_LOC());
// a nebula-sync CRON schedule in words, for the common shapes
function cronText(c) {
  if (!c) return "no schedule, syncs only when started";
  const f = c.trim().split(/\s+/);
  if (f.length !== 5) return `schedule ${c}`;
  const [mi, h, dom, mon, dow] = f, rest = dom === "*" && mon === "*" && dow === "*";
  if (rest && /^\d+$/.test(mi) && h === "*") return `every hour at minute ${mi}`;
  if (rest && /^\*\/\d+$/.test(mi) && h === "*") return `every ${mi.slice(2)} minutes`;
  if (rest && /^\d+$/.test(mi) && /^\*\/\d+$/.test(h)) return `every ${h.slice(2)} hours`;
  if (rest && /^\d+$/.test(mi) && /^\d+$/.test(h)) return `every day at ${h.padStart(2, "0")}:${mi.padStart(2, "0")}`;
  return `schedule ${c}`;
}
const liveNum = (k, v, cls) => `<b class="live${cls ? " " + cls : ""}" data-k="${esc(k)}" data-v="${v}">${nf(shown[k] != null ? shown[k] : v)}</b>`;
function paintStats(i) {
  const box = id => document.getElementById(`sq-${i}-${id}`);
  if (!box("meta")) return;
  let q = qstats[i];
  const fresh = q && q.key === rangeKey() && !q.error;
  let note = "";
  if (!fresh) {
    // the Pi runs an older version or cannot open the database yet: show what info.json counted since midnight
    const old = (st[i].info || {}).stats;
    if (q && q.key === rangeKey() && q.error === "not readable") note = `<span class="warn">this Pi cannot read the query database yet, run the installer once more</span><br>`;
    else if (q && q.key === rangeKey() && q.error === "unreachable") note = `<span class="warn">no live counts from this Pi</span><br>`;
    if (!old || old.total == null) {
      box("meta").innerHTML = note || `<span class="muted">counting…</span>`;
      ["total", "blocked", "dom", "dev"].forEach(id => box(id).innerHTML = "–");
      return;
    }
    q = old;
    note += `<span class="muted">showing today since midnight, as counted at ${fmtClock((st[i].info || {}).generated || 0)}</span>`;
  }
  const pre = `${i}|`;
  box("meta").innerHTML = fresh
    ? `<span class="pulse"></span>${fmtClock(q.counted)}, refreshes every 15 seconds` + (q.oldest && q.oldest > q.from + 3600 ? `<br><span class="muted">Pi-hole keeps queries since ${fmtTime(q.oldest)}, so the count starts there</span>` : "")
    : note;
  box("total").innerHTML = liveNum(pre + "total", q.total || 0);
  box("blocked").innerHTML = q.total ? `${liveNum(pre + "blocked", q.blocked || 0, "blk")} <span class="muted">(${(100 * (q.blocked || 0) / q.total).toFixed(1)}%)</span>` : "–";
  const dom = q.top_blocked || [], dev = q.top_clients || [];
  box("dom").innerHTML = dom.length ? dom.map(([d, n]) => `${esc(d)} ${liveNum(pre + "d|" + d, n, "blk")}`).join("<br>") : "–";
  box("dev").innerHTML = dev.length ? dev.map(([name, ip, n]) => `<button type="button" class="devlink" data-ip="${esc(ip)}">${esc(name)}</button>${name !== ip ? ` <span class="muted">${esc(ip)}</span>` : ""} ${liveNum(pre + "c|" + ip, n)}`).join("<br>") : "–";
  rollNumbers(i);
}
// a count that changed rolls from the old number to the new one and lights up for a moment
function rollNumbers(i) {
  document.querySelectorAll(`#cards [id^="sq-${i}-"] .live`).forEach(el => {
    const k = el.dataset.k, to = +el.dataset.v, from = shown[k];
    shown[k] = to;
    if (from == null || from === to) { el.textContent = nf(to); return; }
    el.classList.remove("flash"); void el.offsetWidth; el.classList.add("flash");
    const t0 = performance.now(), dur = 900;
    const step = t => {
      if (!el.isConnected) return;
      const f = Math.min(1, (t - t0) / dur), e = 1 - Math.pow(1 - f, 3);
      el.textContent = nf(from + (to - from) * e);
      if (f < 1) requestAnimationFrame(step);
    };
    requestAnimationFrame(step);
  });
}
// ---- noisy devices: both Pis are asked, and the same device and name are added up
async function loadNoisy() {
  const [from, to] = range().map(Math.floor);
  const res = await Promise.all(PIS.map(async (p, i) => {
    if (!p.base) return null;
    try { const r = await fetch(`${p.base}/api/noisy?from=${from}&to=${to}&t=${Date.now()}`, { cache: "no-store", headers: authH(i) }); return r.ok ? await r.json() : null; } catch (e) { return null; }
  }));
  const m = new Map();
  res.forEach(x => (x && x.items || []).forEach(it => {
    const k = it.ip + "|" + it.domain, o = m.get(k);
    if (o) { o.count += it.count; o.per_day += it.per_day; } else m.set(k, { ...it });
  }));
  const items = [...m.values()].sort((a, b) => b.per_day - a.per_day).slice(0, 12);
  if (!res.some(x => x && !x.error)) { $("noisy").innerHTML = `<span class="muted">${res.some(x => x && x.error) ? "the Pis cannot read the query database yet" : "no answer from the Pis, or they run an older version"}</span>`; return; }
  $("noisy").innerHTML = items.length ? `<table class="ulist"><tr><th>Device</th><th>Keeps asking for</th><th>A day</th><th>What usually causes it</th><th>What to do</th></tr>` +
    items.map(it => `<tr><td><button type="button" class="devlink" data-ip="${esc(it.ip)}">${esc(it.name)}</button><br><span class="muted">${esc(it.ip)}</span></td>` +
      `<td>${esc(it.domain)}${it.kind === "blocked" ? ` <span class="muted">blocked</span>` : ""}</td><td class="num"><b class="live blk">${nf(it.per_day)}</b></td><td>${esc(it.cause)}</td><td>${esc(it.fix)}</td></tr>`).join("") + `</table>`
    : `<span class="ok">No device keeps hammering a blocked name in this period.</span>`;
}
async function openDevice(ip) {
  closeAll(); $("devpanel").hidden = false;
  $("devtitle").textContent = `Device ${ip}`; $("devbox").textContent = "Looking…";
  const [from, to] = range().map(Math.floor);
  const res = await Promise.all(PIS.map(async (p, i) => {
    if (!p.base) return null;
    try { const r = await fetch(`${p.base}/api/device?ip=${encodeURIComponent(ip)}&from=${from}&to=${to}&t=${Date.now()}`, { cache: "no-store", headers: authH(i) }); return r.ok ? await r.json() : null; } catch (e) { return null; }
  }));
  const ok = res.filter(x => x && !x.error && Array.isArray(x.domains));
  if (!ok.length) { $("devbox").innerHTML = `<span class="bad">No answer from the Pis.</span>`; return; }
  const m = new Map();
  ok.forEach(x => x.domains.forEach(d => { const o = m.get(d.domain); if (o) { o.count += d.count; o.blocked += d.blocked; } else m.set(d.domain, { ...d }); }));
  const total = ok.reduce((a, x) => a + x.total, 0), blocked = ok.reduce((a, x) => a + x.blocked, 0);
  $("devtitle").textContent = `${ok[0].name}${ok[0].name !== ip ? " " + ip : ""}, ${rangeLabel()}`;
  $("devbox").innerHTML = `<div>${nf(total)} queries, ${nf(blocked)} blocked${total ? ` (${(100 * blocked / total).toFixed(1)}%)` : ""}</div>` +
    `<table class="ulist"><tr><th>Name it asks for</th><th>Queries</th><th>Blocked</th></tr>` +
    [...m.values()].sort((a, b) => b.count - a.count).slice(0, 25).map(d => `<tr><td>${esc(d.domain)}</td><td class="num">${nf(d.count)}</td><td class="num ${d.blocked ? "bad" : "muted"}">${d.blocked ? nf(d.blocked) : "none"}</td></tr>`).join("") + `</table>`;
}
document.addEventListener("click", e => {
  const d = e.target.closest(".devlink"); if (d) openDevice(d.dataset.ip);
  if (e.target.id === "driftopen") { closeAll(); $("driftpanel").hidden = false; $("driftbox").innerHTML = driftDetail(); }
});
$("devclose").onclick = () => { $("devpanel").hidden = true; };
$("driftclose").onclick = () => { $("driftpanel").hidden = true; };

// ---- alerts: the same settings on both Pis, each Pi sends about itself and about the other
const AF = { ntfy: { on: "a_ntfy_on", url: "a_ntfy_url", topic: "a_ntfy_topic", token: "a_ntfy_token" },
             telegram: { on: "a_tg_on", token: "a_tg_token", chat: "a_tg_chat" },
             email: { on: "a_em_on", host: "a_em_host", port: "a_em_port", security: "a_em_sec", user: "a_em_user", password: "a_em_pw", from: "a_em_from", to: "a_em_to" },
             whatsapp: { on: "a_wa_on", phone: "a_wa_phone", apikey: "a_wa_key" } };
const AEV = ["dns", "peer", "vip", "hot", "sync", "storage", "maint", "cert"];
function fillAlerts(a) {
  $("a_on").checked = a.enabled; $("a_quiet").value = a.quiet_min; $("a_rem").value = a.reminder_h; $("a_max").value = a.max_per_hour;
  AEV.forEach(k => $("a_e_" + k).checked = a.events[k]);
  Object.entries(AF).forEach(([ch, f]) => Object.entries(f).forEach(([k, id]) => { const el = $(id); if (el.type === "checkbox") el.checked = a.channels[ch][k]; else el.value = a.channels[ch][k]; }));
}
function readAlerts() {
  const a = { enabled: $("a_on").checked, quiet_min: +$("a_quiet").value, reminder_h: +$("a_rem").value, max_per_hour: +$("a_max").value, events: {}, channels: {} };
  AEV.forEach(k => a.events[k] = $("a_e_" + k).checked);
  Object.entries(AF).forEach(([ch, f]) => { a.channels[ch] = {}; Object.entries(f).forEach(([k, id]) => { const el = $(id); a.channels[ch][k] = el.type === "checkbox" ? el.checked : el.type === "number" ? +el.value : el.value.trim(); }); });
  return a;
}
$("alertsopen").onclick = async () => {
  closeAll(); $("alertpanel").hidden = false;
  const i = firstPi(i => PIS[i].base && can("admin", i));
  if (i == null) { $("alertmsg").innerHTML = `<span class="bad">Sign in as admin first.</span>`; return; }
  const r = await api(i, "/api/alerts", null, "GET"); if (!r) return;
  if (r.ok) fillAlerts(await r.json()); else $("alertmsg").innerHTML = `<span class="bad">Could not read the alert settings.</span>`;
};
$("alertclose").onclick = () => { $("alertpanel").hidden = true; };
$("alertform").addEventListener("submit", async e => {
  e.preventDefault();
  const a = readAlerts();
  // a secret shown as stars is only kept on a Pi that already has it, so fill it in again when one Pi is new
  const res = await Promise.all(PIS.map(async (p, i) => {
    if (!p.base) return null;
    if (!can("admin", i)) return { i, ok: false, text: "not signed in as admin here" };
    try { const r = await fetch(p.base + "/api/alerts", { method: "POST", headers: authH(i, { "Content-Type": "application/json" }), body: JSON.stringify(a) });
          const b = await r.json().catch(() => ({})); return { i, ok: r.ok, text: r.ok ? "saved" : b.error || "refused" }; } catch (err) { return { i, ok: false, text: "unreachable" }; }
  }));
  $("alertmsg").innerHTML = res.filter(Boolean).map(r => `${esc(PIS[r.i].short)}: <span class="${r.ok ? "ok" : "bad"}">${esc(r.text)}</span>`).join(" · ");
});
$("alerttest").onclick = async () => {
  const i = firstPi(i => PIS[i].base && can("admin", i));
  if (i == null) return;
  $("alertmsg").textContent = "Sending a test from " + PIS[i].name + "…";
  const r = await api(i, "/api/alerts/test", {}); if (!r) return;
  const b = await r.json().catch(() => ({}));
  const res = Object.entries(b.results || {});
  $("alertmsg").innerHTML = res.length ? res.map(([k, v]) => `${esc(k)}: <span class="${v === "sent" ? "ok" : "bad"}">${esc(v)}</span>`).join(" · ") + `<br><span class="muted">The test uses the settings saved on ${esc(PIS[i].name)}, so save first.</span>`
    : `<span class="warn">No channel is switched on and saved yet.</span>`;
};

// ---- backup destinations: edited here, saved to the ticked Pis, copied to by each Pi as root
let BK = [];
const BKF = {
  local: [["path", "Folder on this Pi, under /mnt, /media, /srv, /home or /var/backups", "/mnt/usb/dpw-backups"]],
  smb: [["host", "NAS address", "192.168.2.148"], ["share", "Share", "backup"], ["path", "Folder in the share", "dns-pair-watch"], ["user", "NAS user", "dpw"], ["password", "NAS password", "", "password"]],
  rsync: [["user", "ssh user on that machine", "dpw"], ["host", "Machine", "192.168.2.148"], ["port", "ssh port", "22", "number"], ["path", "Folder on that machine", "/volume1/backup/dns-pair-watch"]],
  rclone: [["remote", "rclone remote, as set up with rclone config", "sharepoint"], ["path", "Folder in the cloud", "DNS Pair Watch"]]
};
const BKT = { local: "Folder on this Pi", smb: "NAS share", rsync: "Another machine", rclone: "Cloud" };
function bkRender() {
  const all = PIS.map((p, i) => i);
  const remotes = [...new Set(all.flatMap(i => ((st[i].info || {}).rclone_remotes || [])))];
  $("bklist").innerHTML = BK.length ? BK.map((d, n) => `<fieldset data-n="${n}"><legend>${esc(BKT[d.type])}</legend>
    <label class="chk"><input type="checkbox" data-k="on" ${d.on ? "checked" : ""}> On</label>
    <label>Name <input type="text" data-k="name" value="${esc(d.name || "")}" maxlength="40"></label>` +
    BKF[d.type].map(([k, l, ph, t]) => `<label>${l} <input type="${t || "text"}" data-k="${k}" value="${esc(String(d[k] ?? ""))}" placeholder="${esc(ph)}" ${k === "remote" ? 'list="bkremotes"' : ""}></label>`).join("") +
    `<label>Keep the newest, per Pi <input type="number" data-k="keep" min="1" max="365" value="${d.keep || 30}"></label>
    <label class="chk"><input type="checkbox" data-k="encrypt" ${d.encrypt ? "checked" : ""}> Encrypt before it leaves the Pi</label>
    <label>Passphrase, at least 12 characters, keep it somewhere safe <input type="password" data-k="passphrase" value="${esc(d.passphrase || "")}"></label>
    <div class="pinform">${d.id ? PIS.map((p, i) => p.base ? `<button type="button" class="gbtn bktest" data-pi="${i}" data-n="${n}">Test from ${esc(p.short)}</button>` : "").join("") : `<span class="muted">save first, then test</span>`}
    <button type="button" class="gbtn bkdel" data-n="${n}">Remove</button></div></fieldset>`).join("") + `<datalist id="bkremotes">${remotes.map(r => `<option value="${esc(r)}">`).join("")}</datalist>`
    : `<span class="muted">No destinations yet. Add one below.</span>`;
  const keys = all.map(i => (st[i].info || {}).backup_ssh_pub ? `<b>${esc(PIS[i].name)}</b> <code>${esc(st[i].info.backup_ssh_pub)}</code>` : "").filter(Boolean);
  const rc = all.map(i => { const r = (st[i].info || {}).rclone_remotes; return r === null ? `${esc(PIS[i].name)}: rclone is not installed` : r ? `${esc(PIS[i].name)}: rclone remotes ${r.length ? r.map(esc).join(", ") : "none yet"}` : ""; }).filter(Boolean);
  $("bkkeys").innerHTML = (keys.length ? `For rsync, add this line to <code>~/.ssh/authorized_keys</code> of the ssh user on that machine:<br>${keys.join("<br>")}<br>` : "") + rc.join("<br>") +
    `<br>The Help page shows how to set up a NAS share, rsync and a cloud remote such as SharePoint.`;
}
function bkRead() {
  document.querySelectorAll("#bklist fieldset").forEach(f => {
    const d = BK[+f.dataset.n];
    f.querySelectorAll("[data-k]").forEach(el => { d[el.dataset.k] = el.type === "checkbox" ? el.checked : el.type === "number" ? +el.value : el.value; });
  });
}
$("bkopen").onclick = async () => {
  closeAll(); $("bkpanel").hidden = false; $("bkmsg").textContent = "";
  const i = firstPi(i => PIS[i].base && can("admin", i));
  if (i == null) { $("bkmsg").innerHTML = `<span class="bad">Sign in as admin first.</span>`; return; }
  const r = await api(i, "/api/backup-targets", null, "GET"); if (!r) return;
  BK = r.ok ? (await r.json()).targets : [];
  bkRender();
};
$("bkclose").onclick = () => { $("bkpanel").hidden = true; };
$("bkadd").onchange = () => { const t = $("bkadd").value; if (!t) return; bkRead(); BK.push({ type: t, on: true, name: BKT[t], keep: 30 }); $("bkadd").value = ""; bkRender(); };
$("bklist").addEventListener("click", e => {
  const del = e.target.closest(".bkdel"), test = e.target.closest(".bktest");
  if (del) { bkRead(); BK.splice(+del.dataset.n, 1); bkRender(); }
  if (test) { const d = BK[+test.dataset.n]; runAction(+test.dataset.pi, "backup-test", { id: d.id, name: d.name }); }
});
$("bkform").addEventListener("submit", async e => {
  e.preventDefault(); bkRead();
  // the same id on both Pis, so a test from either Pi finds the destination
  BK.forEach(d => { if (!/^[a-z0-9]{8}$/.test(d.id || "")) d.id = [...crypto.getRandomValues(new Uint8Array(4))].map(b => b.toString(16).padStart(2, "0")).join(""); });
  const res = await Promise.all(PIS.map(async (p, i) => {
    if (!p.base || !ticked("bk_to").includes(i)) return null;
    if (!can("admin", i)) return { i, ok: false, text: "not signed in as admin here" };
    try { const r = await fetch(p.base + "/api/backup-targets", { method: "POST", headers: authH(i, { "Content-Type": "application/json" }), body: JSON.stringify({ targets: BK }) });
          const b = await r.json().catch(() => ({})); return { i, ok: r.ok, text: r.ok ? "saved" : b.error || "refused" }; } catch (err) { return { i, ok: false, text: "unreachable" }; }
  }));
  $("bkmsg").innerHTML = res.filter(Boolean).map(r => `${esc(PIS[r.i].short)}: <span class="${r.ok ? "ok" : "bad"}">${esc(r.text)}</span>`).join(" · ");
  bkRender();
});

// ---- availability report: made on one Pi, which reads the other with the session this browser holds for it
const repPi = () => firstPi(i => PIS[i].base && can("admin", i));
// the Pi that makes the report reads every other Pi with the session this browser holds for it
const repHeaders = i => {
  const peers = {};
  PIS.forEach((p, j) => { if (j !== i && sessionOf(j)) peers[j] = sessionOf(j).token; });
  const first = Object.values(peers)[0];
  return authH(i, Object.assign({ "X-DPW-Peers": JSON.stringify(peers) }, first ? { "X-DPW-Peer": first } : {}));
};
$("repopen").onclick = () => {
  closeAll(); $("reppanel").hidden = false;
  const d = new Date(); const opts = [];
  for (let k = 0; k < 13; k++) { const x = new Date(d.getFullYear(), d.getMonth() - k, 1); opts.push(`${x.getFullYear()}-${String(x.getMonth() + 1).padStart(2, "0")}`); }
  $("repmonth").innerHTML = opts.map(m => `<option>${m}</option>`).join("");
};
$("repclose").onclick = () => { $("reppanel").hidden = true; };
$("repshow").onclick = async () => {
  const i = repPi(); if (i == null) return;
  $("repbox").textContent = "Working it out…";
  try {
    const r = await fetch(`${PIS[i].base}/api/report?month=${$("repmonth").value}`, { headers: repHeaders(i) });
    const b = await r.json();
    if (!r.ok) { $("repbox").innerHTML = `<span class="bad">${esc(b.error || "refused")}</span>`; return; }
    const av = b.availability;
    $("repbox").innerHTML = `<table class="ulist"><tr><td>DNS availability</td><td><b class="${av >= 99.9 ? "ok" : av >= 99 ? "warn" : "bad"}">${av != null ? av.toFixed(3) + "%" : "not measured"}</b>${b.complete ? "" : " <span class='muted'>so far this month</span>"}</td></tr>` +
      `<tr><td>Downtime</td><td>${b.downtime_min} min in ${b.outages.length} outages, longest ${b.longest_min} min, mean time to recover ${b.mttr_min} min</td></tr>` +
      `<tr><td>Failovers</td><td>${b.failovers.length}</td></tr><tr><td>Failover drills</td><td>${b.drills.length}${b.drill_avg_s != null ? `, handover on average in ${b.drill_avg_s} s` : ""}</td></tr>` +
      `<tr><td>Maintenance and changes</td><td>${b.tasks.length}</td></tr><tr><td>Measured</td><td>${b.coverage}% of the period</td></tr>` +
      (b.per_site && b.per_site.length > 1 ? b.per_site.map(x => `<tr><td>${esc(x.name)}</td><td>${x.pct != null ? x.pct.toFixed(3) + "%" : "not measured"} <span class="muted">${x.pis.map(esc).join(", ")}</span></td></tr>`).join("") : "") +
      `<tr><td>Audit trails</td><td>${b.pis.map((n, k) => `${esc(n)} <span class="${b.chains[k].ok ? "ok" : "bad"}">${b.chains[k].ok ? "intact" : esc(b.chains[k].why || "not checked")}</span>`).join(", ")}</td></tr></table>`;
  } catch (e) { $("repbox").innerHTML = `<span class="bad">Cannot reach ${esc(PIS[i].name)}.</span>`; }
};
$("reppdf").onclick = async () => {
  const i = repPi(); if (i == null) return;
  const m = $("repmonth").value;
  try {
    const r = await fetch(`${PIS[i].base}/api/report.pdf?month=${m}`, { headers: repHeaders(i) });
    if (!r.ok) { const b = await r.json().catch(() => ({})); alert(b.error || "Refused."); return; }
    const blob = await r.blob(), a = document.createElement("a");
    a.href = URL.createObjectURL(blob); a.download = `DNS-availability-${m}.pdf`;
    document.body.appendChild(a); a.click(); a.remove();
    setTimeout(() => URL.revokeObjectURL(a.href), 10000);
  } catch (e) { alert(`Cannot reach ${PIS[i].name}.`); }
};

// ---- integrations: syslog to a SIEM and the Prometheus metrics token
$("intopen").onclick = async () => {
  closeAll(); $("intpanel").hidden = false; $("intmsg").textContent = ""; $("i_tok").textContent = "";
  const i = repPi(); if (i == null) return;
  const r = await api(i, "/api/integrations", null, "GET"); if (!r || !r.ok) return;
  const b = await r.json(), sl = b.syslog || {};
  $("i_on").checked = !!sl.on; $("i_host").value = sl.host || ""; $("i_port").value = sl.port || 514; $("i_proto").value = sl.proto || "udp";
  $("i_murl").innerHTML = `Scrape <code>${PIS.filter(p => p.base).map(p => esc(p.base) + "/metrics").join("</code> and <code>")}</code>` +
    (b.metrics_token_set || CFG.login_to_view ? ", with the metrics token as a Bearer token." : ". Anyone on your network can read it until you make a token.");
};
$("intclose").onclick = () => { $("intpanel").hidden = true; };
$("intform").addEventListener("submit", async e => {
  e.preventDefault();
  const body = { syslog: { on: $("i_on").checked, host: $("i_host").value.trim(), port: +$("i_port").value, proto: $("i_proto").value } };
  const res = await Promise.all(PIS.map(async (p, i) => {
    if (!p.base || !can("admin", i)) return null;
    try { const r = await fetch(p.base + "/api/integrations", { method: "POST", headers: authH(i, { "Content-Type": "application/json" }), body: JSON.stringify(body) });
          const b = await r.json().catch(() => ({})); return { i, ok: r.ok, text: r.ok ? "saved" : b.error || "refused" }; } catch (err) { return { i, ok: false, text: "unreachable" }; }
  }));
  $("intmsg").innerHTML = res.filter(Boolean).map(r => `${esc(PIS[r.i].short)}: <span class="${r.ok ? "ok" : "bad"}">${esc(r.text)}</span>`).join(" · ");
});
$("i_newtok").onclick = async () => {
  if (!confirm("Make a new metrics token on both Pis? A token made earlier stops working.")) return;
  const out = await Promise.all(PIS.map(async (p, i) => {
    if (!p.base || !can("admin", i)) return "";
    try { const r = await fetch(p.base + "/api/integrations", { method: "POST", headers: authH(i, { "Content-Type": "application/json" }), body: JSON.stringify({ op: "metrics-token" }) });
          const b = await r.json(); return r.ok ? `${esc(p.name)}: <code>${esc(b.token)}</code>` : ""; } catch (e) { return ""; }
  }));
  $("i_tok").innerHTML = `Copy these now, they are shown only once:<br>${out.filter(Boolean).join("<br>")}`;
};

// ---- maintenance window: the same on both Pis
async function postBoth(path, body) {
  return (await Promise.all(PIS.map(async (p, i) => {
    if (!p.base || !can("admin", i)) return null;
    try { const r = await fetch(p.base + path, { method: "POST", headers: authH(i, { "Content-Type": "application/json" }), body: JSON.stringify(body) });
          const b = await r.json().catch(() => ({})); return { i, ok: r.ok, b, text: r.ok ? "saved" : b.error || "refused" }; } catch (e) { return { i, ok: false, b: {}, text: "unreachable" }; }
  }))).filter(Boolean);
}
const resLine = res => res.map(r => `${esc(PIS[r.i].short)}: <span class="${r.ok ? "ok" : "bad"}">${esc(r.text)}</span>`).join(" · ");
$("mtopen").onclick = async () => {
  closeAll(); $("mtpanel").hidden = false; $("mtmsg").textContent = "";
  const i = repPi(); if (i == null) return;
  const r = await api(i, "/api/maintenance", null, "GET"); if (!r || !r.ok) return;
  const m = await r.json();
  $("m_on").checked = m.on; $("m_day").value = m.day; $("m_time").value = m.time; $("m_off").value = m.offset_min; $("m_restart").checked = m.restart;
  document.querySelectorAll("#mtform [data-t]").forEach(x => x.checked = m.tasks.includes(x.dataset.t));
};
$("mtclose").onclick = () => { $("mtpanel").hidden = true; };
$("mtform").addEventListener("submit", async e => {
  e.preventDefault();
  const body = { on: $("m_on").checked, day: $("m_day").value, time: $("m_time").value.trim(), offset_min: +$("m_off").value, restart: $("m_restart").checked,
                 tasks: [...document.querySelectorAll("#mtform [data-t]")].filter(x => x.checked).map(x => x.dataset.t) };
  $("mtmsg").innerHTML = resLine(await postBoth("/api/maintenance", body));
});

// ---- settings history: versions, differences, restore, export and import
const flat = (o, pre = "", out = {}) => {
  if (o && typeof o === "object" && !Array.isArray(o)) Object.keys(o).forEach(k => flat(o[k], pre ? pre + "." + k : k, out));
  else out[pre] = JSON.stringify(o);
  return out;
};
const SKIP = /^(made|by|what|host|dns_pair_watch_settings)$/;
function diffTable(a, b, la, lb) {
  const A = flat(a), B = flat(b), keys = [...new Set([...Object.keys(A), ...Object.keys(B)])].filter(k => !SKIP.test(k) && A[k] !== B[k]).sort();
  if (!keys.length) return `<span class="ok">No differences.</span>`;
  return `<table class="ulist"><tr><th>Setting</th><th>${esc(la)}</th><th>${esc(lb)}</th></tr>` +
    keys.map(k => `<tr><td>${esc(k)}</td><td>${A[k] === undefined ? `<span class="muted">not set</span>` : esc(A[k])}</td><td>${B[k] === undefined ? `<span class="muted">not set</span>` : esc(B[k])}</td></tr>`).join("") + `</table>`;
}
async function hiLoad() {
  const i = +$("hipick").value;
  $("hidiff").innerHTML = ""; $("hilist").textContent = "Reading…";
  const r = await api(i, "/api/settings/history", null, "GET"); if (!r || !r.ok) { $("hilist").textContent = "Cannot read the history."; return; }
  const v = (await r.json()).versions;
  $("hilist").innerHTML = v.length ? `<table class="ulist"><tr><th>Saved</th><th>By</th><th>What</th><th></th></tr>` +
    v.map(x => `<tr><td>${fmtTime(x.made)}</td><td>${esc(x.by)}</td><td>${esc(x.what)}</td><td><button type="button" class="linkbtn hicmp" data-id="${x.id}">Compare with now</button> <button type="button" class="linkbtn hirest" data-id="${x.id}">Restore</button></td></tr>`).join("") + `</table>`
    : `<span class="muted">No saved versions yet. The next change in Settings, Alerts, Backups, Maintenance or Integrations makes the first.</span>`;
}
$("hiopen").onclick = () => {
  closeAll(); $("hipanel").hidden = false; $("himsg").textContent = "";
  $("hipick").innerHTML = PIS.map((p, i) => p.base && can("admin", i) ? `<option value="${i}">${esc(p.name)}</option>` : "").join("");
  hiLoad();
};
$("hipick").onchange = hiLoad;
$("hiclose").onclick = () => { $("hipanel").hidden = true; };
$("hilist").addEventListener("click", async e => {
  const i = +$("hipick").value, cmp = e.target.closest(".hicmp"), rest = e.target.closest(".hirest");
  if (cmp) {
    const [a, b] = await Promise.all([api(i, "/api/settings/version?id=" + cmp.dataset.id, null, "GET"), api(i, "/api/settings", null, "GET")]);
    if (!a || !b || !a.ok || !b.ok) return;
    $("hidiff").innerHTML = `<h4>That version compared with now</h4>` + diffTable(await a.json(), await b.json(), "that version", "now");
  }
  if (rest && confirm(`Restore the settings saved then on ${PIS[i].name}? The current settings are kept as a version first, so you can go back.`)) {
    const r = await api(i, "/api/settings/rollback", { id: rest.dataset.id }); if (!r) return;
    const b = await r.json().catch(() => ({}));
    $("himsg").innerHTML = r.ok ? `<span class="ok">Restored ${esc(b.applied.join(", "))} on ${esc(PIS[i].name)}.</span> Restore the same on the other Pi, or import an exported file there, so both stay alike.` + (b.restart ? " The dashboard restarts with the restored connection settings." : "")
      : `<span class="bad">${esc(b.error || "refused")}</span>`;
    hiLoad(); load();
  }
});
$("hiexport").onclick = () => { const i = +$("hipick").value; download(i, "/api/settings", `dns-pair-watch-settings-${PIS[i].name}-${new Date().toISOString().slice(0, 10)}.json`); };
$("hiimport").onchange = async e => {
  const f = e.target.files[0]; if (!f) return;
  let bundle;
  try { bundle = JSON.parse(await f.text()); } catch (err) { $("himsg").innerHTML = `<span class="bad">That file is not a settings file.</span>`; return; }
  if (!confirm(`Apply the settings from ${f.name} to both Pis? Each Pi keeps its current settings as a version first.`)) return;
  const res = await postBoth("/api/settings/import", { bundle });
  $("himsg").innerHTML = res.map(r => `${esc(PIS[r.i].short)}: <span class="${r.ok ? "ok" : "bad"}">${r.ok ? "applied " + esc(r.b.applied.join(", ")) : esc(r.text)}</span>`).join(" · ");
  e.target.value = ""; hiLoad(); load();
};

// ---- queries over time: both Pis added up per hour, or per day for long periods
let QS = null;
async function loadQseries() {
  const [from, to] = range().map(Math.floor);
  const res = await Promise.all(PIS.map(async (p, i) => {
    if (!p.base) return null;
    try { const r = await fetch(`${p.base}/api/qseries?from=${from}&to=${to}&t=${Date.now()}`, { cache: "no-store", headers: authH(i) }); return r.ok ? await r.json() : null; } catch (e) { return null; }
  }));
  const m = new Map(); let step = 3600;
  res.forEach(x => { if (!x || !x.rows) return; step = x.step; x.rows.forEach(([b, n, k]) => { const o = m.get(b) || [0, 0]; m.set(b, [o[0] + n, o[1] + k]); }); });
  QS = { from, to, step, rows: [...m.entries()].sort((a, b) => a[0] - b[0]) };
}
function qChart() {
  const el = $("qchart"), lg = $("qlegend");
  if (!QS || !QS.rows.length) { el.innerHTML = `<div class="empty">No query counts for this period.</div>`; lg.innerHTML = ""; return; }
  const { from, to, step, rows } = QS, W = 1000, H = 200, L = 54, R = 62, T = 10, B = 26;
  const mx = Math.max(...rows.map(r => r[1][0]));
  const st_ = niceStep(mx / 4), hi = Math.ceil(mx / st_) * st_ || 1;
  const x = ts => L + (ts - from) / (to - from) * (W - L - R), y = v => T + (1 - v / hi) * (H - T - B);
  const bw = Math.max(1, (W - L - R) * step / (to - from) - 1);
  let s = `<svg viewBox="0 0 ${W} ${H}" preserveAspectRatio="none">`;
  for (let v = 0; v <= hi + 1e-9; v += st_) s += `<line x1="${L}" x2="${W - R}" y1="${y(v)}" y2="${y(v)}" stroke="var(--line)"/><text x="${L - 6}" y="${y(v) + 4}" text-anchor="end">${v >= 1000 ? (v / 1000) + "k" : v}</text>`;
  timeTicks(from, to).forEach(ts => { s += `<text x="${x(ts)}" y="${H - 6}" text-anchor="middle">${tickLabel(ts, to - from)}</text>`; });
  rows.forEach(([b, [n, k]]) => {
    const x0 = Math.max(L, x(b)), w = Math.max(0.5, Math.min(bw, x(b + step) - 1 - x0));
    s += `<rect x="${x0.toFixed(1)}" y="${y(n).toFixed(1)}" width="${w.toFixed(1)}" height="${(y(k) - y(n)).toFixed(1)}" fill="var(--s0)" opacity=".75"/>`;
    s += `<rect x="${x0.toFixed(1)}" y="${y(k).toFixed(1)}" width="${w.toFixed(1)}" height="${(y(0) - y(k)).toFixed(1)}" fill="var(--bad)" opacity=".85"/>`;
  });
  s += `</svg>`;
  el.innerHTML = s;
  const tot = rows.reduce((a, r) => a + r[1][0], 0), blk = rows.reduce((a, r) => a + r[1][1], 0);
  lg.innerHTML = `<span><i style="background:var(--s0)"></i>allowed</span><span><i style="background:var(--bad)"></i>blocked</span>` +
    `<span>${nf(tot)} queries, ${nf(blk)} blocked (${tot ? (100 * blk / tot).toFixed(1) : 0}%), per ${step === 3600 ? "hour" : "day"}, both Pis together</span>`;
  const svg = el.querySelector("svg");
  svg.addEventListener("mousemove", ev => {
    const b = svg.getBoundingClientRect(), ts = from + ((ev.clientX - b.left) / b.width * W - L) / (W - L - R) * (to - from);
    const r = rows.find(([t]) => ts >= t && ts < t + step);
    if (r) showTip(ev, `${fmtTime(r[0])} · ${nf(r[1][0])} queries · ${nf(r[1][1])} blocked (${(100 * r[1][1] / (r[1][0] || 1)).toFixed(1)}%)`); else hideTip();
  });
  svg.addEventListener("mouseleave", hideTip);
}

let statsBusy = false;
async function statsTick() {
  if (statsBusy || document.hidden) return;
  statsBusy = true;
  try { await Promise.all(PIS.map((p, i) => loadStats(i))); PIS.forEach((p, i) => paintStats(i)); }
  finally { statsBusy = false; }
}

function niceStep(raw) { const p = Math.pow(10, Math.floor(Math.log10(raw || 1))); for (const m of [1, 2, 5, 10]) if (m * p >= raw) return m * p; return 10 * p; }
function timeTicks(from, to) {
  const span = to - from, steps = [3600, 3 * 3600, 6 * 3600, 12 * 3600, 86400, 2 * 86400, 7 * 86400, 14 * 86400, 30 * 86400, 61 * 86400];
  const stp = steps.find(s => span / s <= 8) || 61 * 86400;
  const off = new Date().getTimezoneOffset() * 60;
  const out = []; for (let t = Math.ceil((from - off) / stp) * stp + off; t <= to; t += stp) out.push(t);
  return out;
}
function tickLabel(ts, span) {
  const d = new Date(ts * 1000);
  if (span > 120 * 86400) return d.toLocaleDateString(DPW_LOC(), { month: "short", year: "2-digit" });
  if (span <= 36 * 3600) return fmtClock(ts);
  const day = d.toLocaleDateString(DPW_LOC(), { day: "2-digit", month: "short" });
  return d.getHours() === 0 && d.getMinutes() === 0 ? day : day + " " + fmtClock(ts);
}
const fmtNum = v => Number.isInteger(v) ? v : v.toFixed(1);

function lineChart(id, legendId, key, maxKey, unit, refs, from, to, only) {
  const W = 1000, H = 230, L = 44, R = 62, T = 10, B = 26;
  const gap = st[0].hourly ? HOUR_GAP : RAW_GAP;
  const series = PIS.map((p, i) => only !== undefined && only !== i ? [] : st[i].series.filter(r => r.ts >= from && r.ts <= to && r[key] != null));
  const vals = series.flat().map(r => r[key]);
  const el = document.getElementById(id), lg = document.getElementById(legendId);
  if (!vals.length) { el.innerHTML = `<div class="empty">No data in this period.</div>`; lg.innerHTML = ""; return; }
  let lo = Math.min(...vals, ...refs.map(r => r.v)), hi = Math.max(...vals, ...refs.map(r => r.v));
  if (key === "ms") { lo = 0; hi = Math.max(hi, 10); }
  const pad = (hi - lo) * 0.08 || 5; lo = lo - pad; hi = hi + pad;
  if (key === "ms") lo = 0;
  const step = niceStep((hi - lo) / 5);
  hi = Math.ceil(hi / step) * step; lo = Math.floor(lo / step) * step;
  const x = ts => L + (ts - from) / (to - from) * (W - L - R);
  const y = v => T + (1 - (v - lo) / (hi - lo)) * (H - T - B);
  let s = `<svg viewBox="0 0 ${W} ${H}" preserveAspectRatio="none">`;
  for (let v = lo; v <= hi + 1e-9; v += step) {
    s += `<line x1="${L}" x2="${W - R}" y1="${y(v)}" y2="${y(v)}" stroke="var(--line)"/>`;
    s += `<text x="${L - 6}" y="${y(v) + 4}" text-anchor="end">${+v.toFixed(1)}</text>`;
  }
  timeTicks(from, to).forEach(ts => { s += `<text x="${x(ts)}" y="${H - 6}" text-anchor="middle">${tickLabel(ts, to - from)}</text>`; });
  refs.forEach(r => { s += `<line x1="${L}" x2="${W - R}" y1="${y(r.v)}" y2="${y(r.v)}" stroke="${r.c}" stroke-dasharray="5 4" stroke-width="1.2"/>`; });
  series.forEach((rows, i) => {
    let d = "", prev = null;
    rows.forEach(r => { d += (prev && r.ts - prev.ts <= gap ? "L" : "M") + x(r.ts).toFixed(1) + " " + y(r[key]).toFixed(1); prev = r; });
    s += `<path d="${d}" fill="none" stroke="${PIS[i].color}" stroke-width="1.6" stroke-linejoin="round" vector-effect="non-scaling-stroke"/>`;
  });
  refs.forEach(r => { s += `<text x="${W - R + 6}" y="${y(r.v) + 4}" style="fill:${r.c}">${r.label}</text>`; });
  s += `<rect x="${L}" y="${T}" width="${W - L - R}" height="${H - T - B}" fill="transparent"/></svg>`;
  el.innerHTML = s;
  lg.innerHTML = PIS.map((p, i) => {
    if (only !== undefined && only !== i) return "";
    const r = series[i];
    if (!r.length) return `<span><i style="background:${p.color}"></i>${p.short}, no data</span>`;
    const last = r[r.length - 1][key];
    const avg = r.reduce((a, z) => a + z[key], 0) / r.length;
    const mx = Math.max(...r.map(z => z[maxKey] ?? z[key]));
    const v = n => { const t = `${fmtNum(n)} ${unit}`; return key === "temp" && n >= HOT ? `<b class="hot">${t}</b>` : t; };
    return `<span><i style="background:${p.color}"></i>${p.short} latest ${v(last)}, average ${v(+avg.toFixed(1))}, highest ${v(mx)}</span>`;
  }).join("");
  const svg = el.querySelector("svg");
  svg.addEventListener("mousemove", ev => {
    const b = svg.getBoundingClientRect();
    const ts = from + ((ev.clientX - b.left) / b.width * W - L) / (W - L - R) * (to - from);
    const parts = series.map((rows, i) => {
      let best = null;
      rows.forEach(r => { if (!best || Math.abs(r.ts - ts) < Math.abs(best.ts - ts)) best = r; });
      return best && Math.abs(best.ts - ts) < gap ? `${PIS[i].short} ${fmtNum(best[key])} ${unit}` : null;
    }).filter(Boolean);
    showTip(ev, fmtTime(ts) + (parts.length ? " · " + parts.join(" · ") : ""));
  });
  svg.addEventListener("mouseleave", hideTip);
}

function strips(from, to) {
  const W = 1000, H = 18, L = 44, R = 62;
  const hourly = st[0].hourly, step = hourly ? 3600 : 120, gap = hourly ? HOUR_GAP : RAW_GAP;
  const x = ts => L + (ts - from) / (to - from) * (W - L - R);
  const col = pct => pct === 100 ? "var(--ok)" : pct === 0 ? "var(--bad)" : "var(--warn)";
  document.getElementById("slegend").innerHTML = `<span><i style="background:var(--ok)"></i>answering</span>` +
    (hourly ? `<span><i style="background:var(--warn)"></i>down for part of the hour</span>` : "") +
    `<span><i style="background:var(--bad)"></i>not answering</span><span><i style="background:var(--gap)"></i>no data (Pi off, restarting or unreachable)</span>`;
  document.getElementById("strips").innerHTML = PIS.map((p, i) => {
    const rows = st[i].series;
    const segs = [];
    rows.forEach((r, k) => {
      const next = rows[k + 1];
      const end = next && next.ts - r.ts <= gap ? next.ts : Math.min(r.ts + step, to);
      const c = col(r.pct), last = segs[segs.length - 1];
      if (last && last.c === c && Math.abs(last.end - r.ts) < 1) last.end = end;
      else segs.push({ c, start: r.ts, end });
    });
    let s = `<div class="strip-label">${esc(p.name)}</div><svg viewBox="0 0 ${W} ${H}" preserveAspectRatio="none">`;
    s += `<rect x="${L}" y="0" width="${W - L - R}" height="${H}" rx="3" fill="var(--gap)"/>`;
    segs.forEach(g => {
      const a = Math.max(x(g.start), L), b = Math.min(x(g.end), W - R);
      if (b > a) s += `<rect x="${a}" y="0" width="${Math.max(b - a, 0.8)}" height="${H}" fill="${g.c}"/>`;
    });
    return s + `</svg>`;
  }).join("") + `<svg viewBox="0 0 1000 18">${timeTicks(from, to).map(ts => `<text x="${x(ts)}" y="14" text-anchor="middle">${tickLabel(ts, to - from)}</text>`).join("")}</svg>`;
}

function events(now) {
  const kindsOf = i => ({ dns: ["DNS not answering", "bad"], gap: ["No data (off, restarting or unreachable)", "warn"], restart: ["Restarted", "warn"],
    vip_on: ["Took over the shared address " + sharedOf(i), "ok"], vip_off: ["Handed over the shared address " + sharedOf(i), "muted"] });
  const ev = [];
  PIS.forEach((p, i) => st[i].events.forEach(e => ev.push({ ...e, pi: p.short, i })));
  ev.sort((a, b) => b.start - a.start);
  const dns = ev.filter(e => e.kind === "dns").reduce((a, e) => a + ((e.end || now) - e.start), 0);
  document.getElementById("evtitle").textContent = "Outages, restarts and failovers in this period" + (ev.length ? ` (${ev.length}, DNS down ${fmtDur(dns)} in total)` : "");
  const shown = showAll ? ev : ev.slice(0, 25);
  document.getElementById("events").innerHTML = ev.length
    ? `<table><tr><th>Pi</th><th>What</th><th>From</th><th>Until</th><th>Duration</th></tr>${shown.map(e => {
        const [label, cls] = kindsOf(e.i)[e.kind] || [e.kind, ""], point = ["restart", "vip_on", "vip_off"].includes(e.kind);
        return `<tr><td>${e.pi}</td><td class="${cls}">${label}</td><td class="num">${fmtTime(e.start)}</td><td class="num">${point ? "" : e.end ? fmtTime(e.end) : "ongoing"}</td><td class="num">${point ? "" : fmtDur((e.end || now) - e.start)}</td></tr>`;
      }).join("")}</table>` + (ev.length > 25 ? `<div class="custom" style="justify-content:flex-start;margin-top:10px"><button type="button" id="moreev">${showAll ? "Show only the latest 25" : "Show all " + ev.length}</button></div>` : "")
    : `<div class="empty ok">No outages or restarts in this period.</div>`;
  const more = document.getElementById("moreev");
  if (more) more.onclick = () => { showAll = !showAll; events(Date.now() / 1000); };
}

// The tab icon shows both Pis as two dots: green answering, red not answering, grey no data
function favicon(now) {
  const col = PIS.map((p, i) => {
    const s = st[i], l = s.latest;
    if (!l || s.err || now - l.ts > RAW_GAP) return "#8a93a5";
    return l.ok ? "#3fbf7f" : "#f06a6a";
  });
  const key = col.join();
  const safari = /Safari/.test(navigator.userAgent) && !/Chrome|Chromium|Edg|Firefox/.test(navigator.userAgent);
  if (!safari && key !== favicon.last) {
    favicon.last = key;
    try {
      const cv = document.createElement("canvas"); cv.width = cv.height = 64;
      const g = cv.getContext("2d");
      g.fillStyle = "#1d2330"; g.beginPath(); g.roundRect(0, 0, 64, 64, 14); g.fill();
      g.strokeStyle = "#fff"; g.lineWidth = 4; g.lineJoin = "round";
      g.stroke(new Path2D("M32 9 L50 16 V30 C50 42 42 51 32 55 C22 51 14 42 14 30 V16 Z"));
      const n = col.length, rows = n > 4 ? 2 : 1, per = Math.ceil(n / rows), r = n <= 2 ? 5 : n <= 4 ? 4 : 3.4, gap = n <= 2 ? 12 : n <= 4 ? 8.5 : 7.5;
      col.forEach((c, k) => {
        const row = Math.floor(k / per), inRow = Math.min(per, n - row * per), pos = k - row * per;
        const cx = 32 + (pos - (inRow - 1) / 2) * gap, cy = rows === 1 ? 31 : 26 + row * 11;
        g.fillStyle = c; g.beginPath(); g.arc(cx, cy, r, 0, 2 * Math.PI); g.fill();
      });
      // replace the link element, some browsers only notice a new one
      const old = document.getElementById("favicon"), link = old.cloneNode();
      link.href = cv.toDataURL("image/png");
      old.replaceWith(link);
    } catch (e) {}
  }
  const bad = col.filter(c => c !== "#3fbf7f").length;
  document.title = bad ? `(${bad}) DNS Pair Watch` : "DNS Pair Watch";
}

const DRIFT_NAMES = { lists: "blocklists", rules: "allow and deny rules", groups: "groups", records: "local DNS records", upstreams: "DNS servers" };
// what exactly differs: entries one Pi has and the other does not, per kind
function driftDetail() {
  const det = PIS.map((p, i) => (st[i].info || {}).lists_detail);
  const r = det.findIndex(Boolean), a = det[r] || {};
  const out = r < 0 ? "" : Object.keys(DRIFT_NAMES).map(k => {
    const A = new Set(a[k] || []);
    const li = (l, who) => l.slice(0, 50).map(x => `<li><span class="muted">only on ${esc(who)}:</span> ${esc(x)}</li>`).join("") + (l.length > 50 ? `<li class="muted">and ${l.length - 50} more</li>` : "");
    const parts = det.map((b, j) => {
      if (!b || j === r) return "";
      const B = new Set(b[k] || []);
      const onlyA = [...A].filter(x => !B.has(x)), onlyB = [...B].filter(x => !A.has(x));
      return li(onlyA, PIS[r].name) + li(onlyB, PIS[j].name);
    }).join("");
    return parts ? `<h4>${DRIFT_NAMES[k]}</h4><ul>${parts}</ul>` : "";
  }).join("");
  return out || `<span class="muted">The details are not available yet. They arrive with the next reading of both Pis, at most 5 minutes after the update.</span>`;
}
// the kinds of settings that differ between the Pis that reported them, or null while fewer than two did
function driftKinds() {
  const fps = PIS.map((p, i) => (st[i].info || {}).fp).filter(Boolean);
  if (fps.length < 2) return null;
  return Object.keys(DRIFT_NAMES).filter(k => fps.some(f => (f[k] || fps[0][k]) && f[k] !== fps[0][k]));
}
function sideStatus(now) {
  const rows = PIS.map((p, i) => {
    const l = st[i].latest, fresh = l && !st[i].err && now - l.ts <= RAW_GAP;
    const dot = !p.base ? "var(--gap)" : fresh ? (l.ok ? "var(--ok)" : "var(--bad)") : "var(--gap)";
    const up = fresh && l.up != null ? "up " + fmtUptime(l.up + (now - l.ts)) : p.base ? (st[i].err === "signin" ? "sign in to see" : "no recent data") : "not set up";
    return `<div class="row2"><span><span class="dot" style="background:${dot}"></span> ${esc(p.name)}</span><span class="k">${esc(up)}</span></div>`;
  });
  const diff = driftKinds();
  const lists = !diff ? `<span class="k">waiting for every Pi</span>` : diff.length ? `<span class="hot">drifted</span>` : `<span class="ok">in step</span>`;
  const n = PIS.map((p, i) => (st[i].info || {}).nebula).find(Boolean);
  const fail = n && (n.last_fail || n.last_err);
  const neb = !n ? `<span class="k">not seen</span>` : fail && (!n.last_ok || fail > n.last_ok) ? `<span class="bad">failed ${fmtClock(fail)}</span>`
    : n.last_ok ? `<span class="${now - n.last_ok > 2 * 3600 + 600 ? "warn" : "ok"}">synced ${fmtClock(n.last_ok)}</span>` : `<span class="k">no run yet</span>`;
  $("sstat").innerHTML = rows.join("") + `<div class="row2"><span class="k">Lists on every Pi</span>${lists}</div><div class="row2"><span class="k">nebula-sync</span>${neb}</div>`;
}
function pairPanel(now) {
  sideStatus(now);
  const C = PIS.map((p, i) => ({ p, s: st[i], l: st[i].latest, inf: st[i].info || {} }));
  const live = c => c.l && !c.s.err && now - c.l.ts <= RAW_GAP;
  // one line per site: which Pi holds that site's shared address
  const serving = SITES.map(x => {
    const vip = x.shared_ip, pre = multiSite() ? `<b>${esc(x.name)}</b> ` : "";
    const holders = C.filter(c => c.p.site === x.name && live(c) && c.l.vip === 1).map(c => esc(c.p.short));
    if (!vip) return pre + `<span class="muted">no shared address set, see Settings</span>`;
    if (holders.length === 1) return pre + `<span class="ok">${holders[0]}</span> <span class="muted">holds ${esc(vip)}</span>`;
    if (holders.length > 1) return pre + `<span class="hot">several Pis claim ${esc(vip)}</span>`;
    return pre + `<span class="hot">no Pi holds ${esc(vip)}</span>`;
  }).join("<br>");
  const names = DRIFT_NAMES, diff = driftKinds(), fps = C.map(c => c.inf.fp).filter(Boolean);
  let sync;
  if (!diff) sync = `<span class="muted">waiting for every Pi</span>`;
  else {
    const since = Math.max(...C.map(c => c.inf.fp_since || 0));
    const sizes = new Set(C.filter(c => c.inf.fp).map(c => c.inf.gravity_domains));
    sync = diff.length ? `<span class="hot">drifted since ${fmtTime(since)}</span><br><span class="muted">${diff.map(k => names[k]).join(", ")} differ</span> <button type="button" class="linkbtn" id="driftopen">show what</button>`
      : `<span class="ok">in step</span> <span class="muted">${Object.keys(names).filter(k => fps[0][k]).map(k => names[k]).join(", ")} match</span>` + (sizes.size > 1 ? `<br><span class="muted">blocklist sizes differ until the next gravity run</span>` : "");
  }
  const n = C.map(c => c.inf.nebula).find(Boolean);
  let neb = `<span class="muted">no sync log found</span>`;
  if (n) {
    const ok = n.last_ok, late = !ok || now - ok > 2 * 3600 + 600;
    neb = ok ? `<span class="${late ? "hot" : "ok"}">last good run ${fmtTime(ok)}</span>` : `<span class="hot">no good run in the last 2 days</span>`;
    const fail = n.last_fail || n.last_err, ftxt = n.last_error || n.last_err_text;
    if (fail && (!ok || fail > ok)) neb += `<br><span class="bad">error ${fmtTime(fail)}: ${esc(ftxt || "")}</span>`;
  }
  document.getElementById("pair").innerHTML =
    `<div><div class="lbl">Serving the network</div><div class="val">${serving}</div></div>` +
    `<div><div class="lbl">Settings on every Pi</div><div class="val">${sync}</div></div>` +
    `<div><div class="lbl">Sync tool (nebula-sync)</div><div class="val">${neb}</div></div>`;
}

function upChart(id, legendId, key, failKey, from, to) {
  const W = 1000, H = 240, L = 44, R = 62, T = 10, B = 46;
  const el = document.getElementById(id), lg = document.getElementById(legendId);
  const gap = ups.hourly ? HOUR_GAP : 600;
  const series = PROVIDERS.map(([name]) => ups.rows.filter(r => r.p === name && r.ts >= from && r.ts <= to));
  const vals = series.flat().map(r => r[key]).filter(v => v != null);
  if (!series.flat().length) { el.innerHTML = `<div class="empty">No tests in this period yet.</div>`; lg.innerHTML = ""; return; }
  let hi = Math.max(20, ...vals) * 1.08;
  const step = niceStep(hi / 5); hi = Math.ceil(hi / step) * step;
  const x = ts => L + (ts - from) / (to - from) * (W - L - R);
  const y = v => T + (1 - v / hi) * (H - T - B);
  let s = `<svg viewBox="0 0 ${W} ${H}" preserveAspectRatio="none">`;
  for (let v = 0; v <= hi + 1e-9; v += step) {
    s += `<line x1="${L}" x2="${W - R}" y1="${y(v)}" y2="${y(v)}" stroke="var(--line)"/><text x="${L - 6}" y="${y(v) + 4}" text-anchor="end">${+v.toFixed(1)}</text>`;
  }
  timeTicks(from, to).forEach(ts => { s += `<text x="${x(ts)}" y="${H - 4}" text-anchor="middle">${tickLabel(ts, to - from)}</text>`; });
  series.forEach((rows, k) => {
    let d = "", prev = null;
    rows.forEach(r => {
      if (r[key] == null) { prev = null; return; }
      d += (prev && r.ts - prev.ts <= gap ? "L" : "M") + x(r.ts).toFixed(1) + " " + y(r[key]).toFixed(1); prev = r;
    });
    s += `<path d="${d}" fill="none" stroke="${PROVIDERS[k][1]}" stroke-width="1.6" stroke-linejoin="round" vector-effect="non-scaling-stroke"/>`;
    const fy = H - B + 5 + k * 5;
    rows.forEach(r => { if (r[failKey] > 0) s += `<rect x="${x(r.ts) - 1}" y="${fy}" width="2.5" height="4" fill="var(--bad)" opacity="${Math.max(0.35, r[failKey] / 100)}"/>`; });
  });
  s += `</svg>`;
  el.innerHTML = s;
  lg.innerHTML = PROVIDERS.map(([name, col], k) => {
    const r = series[k], ok = r.filter(z => z[key] != null);
    const fails = r.length ? r.reduce((a, z) => a + z[failKey], 0) / r.length : 0;
    const avg = ok.length ? ok.reduce((a, z) => a + z[key], 0) / ok.length : null;
    const f = fails > 0 ? `<b class="hot">${fails.toFixed(fails < 10 ? 1 : 0)}% no answer</b>` : `<span class="ok">always answered</span>`;
    return `<span><i style="background:${col}"></i>${name}${avg != null ? ` average ${avg.toFixed(0)} ms,` : ""} ${f}</span>`;
  }).join("") + (ups.source ? `<span>tests from the ${ups.source.toLowerCase()}</span>` : "");
}

function render() {
  const now = Date.now() / 1000, [from, to] = range();
  pairPanel(now);
  document.getElementById("foot").innerHTML = `DNS Pair Watch for Pi-hole, version ${APP_VERSION}, released ${fmtDay(Date.parse(APP_DATE) / 1000)}<br>© 2026 John Zeppos, released under the MIT licence · <a href="help.html" target="_blank" rel="noopener">Help</a><br>Not affiliated with or endorsed by Pi-hole LLC. Pi-hole is a registered trademark of Pi-hole LLC.`;
  cards(now);
  qChart();
  upChart("uchart0", "ulegend0", "doh", "dohFail", from, to);
  upChart("uchart1", "ulegend1", "d53", "d53Fail", from, to);
  favicon(now);
  const hourly = st[0].hourly;
  lineChart("tchart", "tlegend", "temp", "tmax", "°C", [{ v: ALERT, c: "var(--bad)", label: ALERT + " alarm" }, { v: HOT, c: "var(--warn)", label: HOT + " warning" }], from, to);
  document.getElementById("tnote").textContent = hourly ? "Long periods show hourly averages. The highest value in the legend is the true peak." : "";
  PIS.forEach((p, i) => lineChart("lchart" + i, "llegend" + i, "ms", "msmax", "ms", [], from, to, i));
  strips(from, to);
  events(now);
  const errs = PIS.filter((p, i) => st[i].err && st[i].err !== "not set").map(p => p.short);
  const period = view.from ? `${fmtDay(from)} to ${fmtDay(to - 1)}` : "";
  document.getElementById("updated").textContent = (period ? "Showing " + period + " · " : "") + "Updated " + fmtClock(now) +
    (errs.length ? " · cannot reach " + errs.join(", ") : "") + " · refreshes every minute";
}

const tip = document.getElementById("tip");
function showTip(ev, text) { tip.textContent = text; tip.style.display = "block"; tip.style.left = Math.min(ev.clientX + 14, innerWidth - tip.offsetWidth - 8) + "px"; tip.style.top = (ev.clientY + 14) + "px"; }
function hideTip() { tip.style.display = "none"; }

document.getElementById("ranges").addEventListener("click", e => {
  const b = e.target.closest("button"); if (!b) return;
  view = { hours: +b.dataset.h, from: null, to: null };
  document.querySelectorAll("#ranges button").forEach(x => x.classList.toggle("on", x === b));
  load();
});
document.getElementById("custom").addEventListener("submit", e => {
  e.preventDefault();
  const f = document.getElementById("dfrom").value, t = document.getElementById("dto").value;
  const a = new Date(f + "T00:00").getTime() / 1000, b = new Date(t + "T00:00").getTime() / 1000 + 86400;
  if (!(b > a)) return;
  view = { hours: null, from: a, to: b };
  document.querySelectorAll("#ranges button").forEach(x => x.classList.remove("on"));
  load();
});
(function initDates() {
  const iso = d => new Date(d - new Date().getTimezoneOffset() * 60000).toISOString().slice(0, 10);
  const today = new Date();
  document.getElementById("dto").value = iso(today);
  document.getElementById("dfrom").value = iso(new Date(today - 7 * 86400000));
  document.getElementById("dto").max = iso(today);
})();
async function updateGravity(i) {
  const p = PIS[i];
  if (!confirm(`Update gravity on ${p.name} now? It takes a few minutes and DNS keeps working meanwhile.`)) return;
  try {
    const r = await api(i, "/api/gravity");
    if (!r) return;
    const body = await r.json().catch(() => ({}));
    if (!r.ok) { alert(body.error || "The Pi refused the request."); return; }
    st[i].gravity = { state: "queued", started: Date.now() / 1000 };
    render();
    fastPoll();
  } catch (e) { alert(`Cannot reach ${p.name}.`); }
}
// ---- sign in: one session per Pi, kept in this browser, sent as a header and never as a cookie
const ROLE_N = { viewer: 1, operator: 2, admin: 3 };
const tokKey = i => "dpw-session-" + (PIS[i] && PIS[i].ip || i);
function sessionOf(i) {
  try { const s = JSON.parse(localStorage.getItem(tokKey(i))); if (s && s.expires > Date.now() / 1000) return s; } catch (e) {}
  return null;
}
function dropSession(i) { try { localStorage.removeItem(tokKey(i)); } catch (e) {} }
const authH = (i, extra) => { const s = sessionOf(i); return Object.assign(s ? { Authorization: "Bearer " + s.token } : {}, extra || {}); };
const me = () => { for (let i = 0; i < Math.max(PIS.length, 1); i++) { const s = sessionOf(i); if (s) return s; } return null; };
const can = (need, i) => { const s = i == null ? me() : sessionOf(i); return !!s && ROLE_N[s.role] >= ROLE_N[need]; };
function showWho() {
  const s = me();
  $("who").innerHTML = s ? `Signed in as <b>${esc(s.user)}</b>, ${esc(s.role)}` : "";
  $("signlbl").textContent = s ? "Sign out" : "Sign in";
  $("usersopen").hidden = $("auditopen").hidden = $("alertsopen").hidden = $("bkopen").hidden = $("repopen").hidden = $("intopen").hidden = $("mtopen").hidden = $("hiopen").hidden = $("adminsec").hidden = !can("admin");
  $("pwopen").hidden = !s;
}
let signWait = null;
function askSignIn(msg) {
  ["setpanel", "pwpanel", "userpanel", "auditpanel", "alertpanel", "driftpanel", "devpanel", "bkpanel", "reppanel", "intpanel", "mtpanel", "hipanel"].forEach(id => $(id).hidden = true);
  $("signpanel").hidden = false;
  $("signmsg").textContent = msg || "Signs you in on both Pis for 12 hours.";
  $("su").focus();
  if (signWait) signWait(false);
  return new Promise(res => { signWait = res; });
}
function endSignIn(ok) { $("signpanel").hidden = true; if (signWait) { const w = signWait; signWait = null; w(ok); } }
$("signclose").onclick = () => endSignIn(false);
$("signform").addEventListener("submit", async e => {
  e.preventDefault();
  const user = $("su").value.trim().toLowerCase(), password = $("sp").value, code = $("scode").value.trim();
  $("signmsg").textContent = "Signing in…";
  const res = await Promise.all(PIS.map(async (p, i) => {
    if (!p.base) return { i, ok: false, text: "not set up" };
    try {
      const r = await fetch(p.base + "/api/login", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(Object.assign({ user, password }, code ? { code } : {})) });
      const b = await r.json().catch(() => ({}));
      if (r.ok) { try { localStorage.setItem(tokKey(i), JSON.stringify(b)); } catch (err) {} }
      return { i, ok: r.ok, b, mfa: !!b.mfa, text: r.ok ? "signed in" : (r.status === 410 || r.status === 404 ? "runs an older version, update it" : b.error || "refused") };
    } catch (err) { return { i, ok: false, text: "unreachable" }; }
  }));
  if (!res.some(r => r.ok) && res.some(r => r.mfa)) {
    // the password was right and this user has two factor sign in: ask for the code, keep the password for the second try
    $("scodel").hidden = false; $("scode").value = ""; $("scode").focus();
    $("signmsg").innerHTML = esc(res.find(r => r.mfa).text);
    return;
  }
  $("sp").value = ""; $("scode").value = ""; $("scodel").hidden = true;
  if (!res.some(r => r.ok)) { $("signmsg").innerHTML = res.map(r => `${esc(PIS[r.i].short)}: <span class="bad">${esc(r.text)}</span>`).join(" · "); return; }
  showWho();
  endSignIn(true);
  render();
  const bad = res.filter(r => !r.ok && PIS[r.i].base);
  if (bad.length) alert(bad.map(r => `${PIS[r.i].name}: ${r.text}`).join("\n"));
  if (res.some(r => r.ok && r.b.from_pin)) {
    $("pwpanel").hidden = false;
    $("pwmsg").innerHTML = `<span class="warn">You signed in with the old shared PIN. Choose a proper password now, at least 8 characters.</span>`;
  }
  load();
});
$("homebtn").onclick = () => { closeAll(); window.scrollTo({ top: 0, behavior: "smooth" }); $("side").classList.remove("open"); };
$("menubtn").onclick = () => $("side").classList.toggle("open");
$("nav").addEventListener("click", e => { if (e.target.closest("button, a") && e.target.closest("#nav") && window.innerWidth <= 900 && !e.target.closest("#homebtn")) { $("side").classList.remove("open"); window.scrollTo({ top: 0 }); } });
$("signbtn").onclick = async () => {
  if (!me()) return askSignIn();
  await Promise.all(PIS.map(async (p, i) => {
    if (p.base && sessionOf(i)) { try { await fetch(p.base + "/api/logout", { method: "POST", headers: authH(i) }); } catch (e) {} }
    dropSession(i);
  }));
  showWho(); render();
};
// a request that needs a user: asks to sign in when there is no session, and once more if the Pi refuses it
async function api(i, path, body, method) {
  const p = PIS[i];
  const go = () => fetch(p.base + path, { method: method || "POST", headers: authH(i, body ? { "Content-Type": "application/json" } : {}),
                                          body: body ? JSON.stringify(body) : undefined });
  if (!sessionOf(i) && !await askSignIn(`Sign in to continue on ${p.name}.`)) return null;
  let r = await go();
  if (r.status === 401) {
    dropSession(i); showWho();
    if (!await askSignIn(`Your session on ${p.name} ended, sign in again.`)) return null;
    r = await go();
  }
  return r;
}
async function download(i, path, name) {
  const r = await api(i, path, null, "GET");
  if (!r) return;
  if (!r.ok) { const b = await r.json().catch(() => ({})); alert(b.error || "Refused."); return; }
  const blob = await r.blob(), a = document.createElement("a");
  a.href = URL.createObjectURL(blob); a.download = name;
  document.body.appendChild(a); a.click(); a.remove();
  setTimeout(() => URL.revokeObjectURL(a.href), 10000);
}

const ACTION_CONFIRM = {
  "pihole-up": (p, o) => `Upgrade Pi-hole on ${p.name} now?\n\nIts DNS stops for a minute or two while ${o.name} answers. It only starts if ${o.name} is answering DNS. Upgrade the other Pi only after this one shows done.`,
  "apt-update": (p, o) => `Check for system updates on ${p.name}?\n\nThis only refreshes the package lists, nothing is installed.`,
  "apt-upgrade": (p, o) => `Install all system updates on ${p.name} now?\n\nThis runs apt full-upgrade and can take several minutes. It only starts if ${o.name} is answering DNS. Some updates need a restart afterwards, the card will say so.`,
  "eeprom-update": (p, o) => `Update the boot firmware of ${p.name} now?\n\nIt writes the new firmware during a restart, so ${p.name} is off the network for about a minute while ${o.name} answers DNS. Do not cut its power during that restart. It only starts if ${o.name} is answering DNS.`,
  "docker-update": (p, o) => `Update the Docker containers on ${p.name} now?\n\nIt pulls newer images for every container managed by Docker Compose and restarts the ones that changed. If Pi-hole runs in a container, its DNS stops for a moment while ${o.name} answers. It only starts if ${o.name} is answering DNS.`,
  "nebula-sync": (p, o) => `Sync ${p.name} to its replicas with nebula-sync now?\n\nIt restarts the nebula-sync container, which copies the settings, lists and local DNS records from ${p.name} to ${o.name} at once instead of waiting for its schedule. Pi-hole on ${o.name} may pause for a few seconds while the copy is applied. It only starts if ${o.name} is answering DNS.`,
  "dpw-update": (p, o) => `Update DNS Pair Watch on ${p.name} to version ${LATEST ? LATEST.version : "?"}?\n\n${p.name} downloads the latest release from GitHub and installs it, keeping your settings, users, audit trail and history. It installs only a release signed with the DNS Pair Watch release key. DNS is not affected. Update the other Pi afterwards too.`,
  "proxy-servers": (p, o, extra) => `Let the encrypted proxy on ${p.name} use only ${extra.join(", ")}?\n\nIt restarts the proxy, which takes a few seconds, and checks that DNS answers. If it does not, the previous servers are put back. It only starts if ${o.name} is answering DNS.`,
  "reboot": (p, o) => `Restart ${p.name} now?\n\nIt is off the network for about a minute while ${o.name} answers DNS. It only restarts if ${o.name} is answering DNS. Restart the other Pi only after this one is back.`,
  "backup": (p, o) => `Make a configuration backup of ${p.name} now?\n\nIt is also copied to every backup destination that is on.`,
  "failover-drill": (p, o) => `Run a failover drill on ${p.name} now?\n\nkeepalived pauses here, so ${o.name} should take over ${sharedOf(PIS.indexOf(p))} within seconds. The drill times how long until DNS answers there, then resumes keepalived here. DNS keeps answering throughout, except for those seconds. It only starts if ${o.name} is answering DNS.`,
  "backup-test": (p, o, d) => `Test the backup destination ${d} from ${p.name}?\n\nA small test file is copied there, checked and removed again.`
};
async function runAction(i, act, extra) {
  const p = PIS[i], mates = matesOf(i);
  const names = js => js.map(j => PIS[j].name).join(", ");
  const repl = ((st[i].info || {}).nebula || {}).replicas || [];
  const targets = PIS.map((q, j) => j).filter(j => j !== i && PIS[j].ip && repl.some(u => u.includes(hostOf(PIS[j].ip))));
  const other = { name: act === "nebula-sync" && targets.length ? names(targets) : names(mates) || "–", ip: mates.length ? PIS[mates[0]].ip : "" };
  const labels = act === "backup-test" ? extra.name : extra && (st[i].info && st[i].info.proxy_choice ? extra.map(n => (st[i].info.proxy_choice.available.find(s => s.name === n) || { label: n }).label) : extra);
  if (!confirm(ACTION_CONFIRM[act](p, other, labels))) return;
  try {
    const r = await api(i, "/api/action", Object.assign({ action: act, peer: other.ip }, act === "backup-test" ? { dest: extra.id } : extra ? { servers: extra } : {}));
    if (!r) return;
    const body = await r.json().catch(() => ({}));
    if (!r.ok) { alert(body.error || "The Pi refused the request."); return; }
    if (act === "proxy-servers") proxySel[i] = null;
    st[i].action = { action: act, state: "queued", started: Date.now() / 1000 };
    render();
    fastPoll();
  } catch (e) { alert(`Cannot reach ${p.name}.`); }
}
async function downloadBackup(i) {
  const p = PIS[i], sel = document.getElementById("bsel" + i);
  if (!sel) return;
  try {
    const r = await api(i, "/api/backup", { name: sel.value });
    if (!r) return;
    if (!r.ok) { const b = await r.json().catch(() => ({})); alert(b.error || "Download refused."); return; }
    const blob = await r.blob(), a = document.createElement("a");
    a.href = URL.createObjectURL(blob); a.download = sel.value;
    document.body.appendChild(a); a.click(); a.remove();
    setTimeout(() => URL.revokeObjectURL(a.href), 10000);
  } catch (e) { alert(`Cannot reach ${p.name}.`); }
}
let fastTimer = null;
function fastPoll() {
  clearInterval(fastTimer);
  let n = 0;
  fastTimer = setInterval(async () => {
    await load();
    n++;
    const busy = PIS.some((p, i) => busyPi(i, Date.now() / 1000));
    if (!busy || n > 480) clearInterval(fastTimer);
  }, 5000);
}
document.getElementById("cards").addEventListener("click", e => {
  const b = e.target.closest(".gbtn"); if (!b || b.disabled) return;
  if (b.classList.contains("rbtn")) refreshPi(+b.dataset.pi);
  else if (b.classList.contains("abtn")) runAction(+b.dataset.pi, b.dataset.act);
  else if (b.classList.contains("dbtn")) downloadBackup(+b.dataset.pi);
  else if (b.classList.contains("pxbtn")) runAction(+b.dataset.pi, "proxy-servers", proxySel[+b.dataset.pi]);
  else updateGravity(+b.dataset.pi);
});
document.getElementById("cards").addEventListener("change", e => {
  const x = e.target.closest(".pbox"); if (!x) return;
  const i = +x.dataset.pi;
  proxySel[i] = [...document.querySelectorAll(`.pbox[data-pi="${i}"]`)].filter(b => b.checked).map(b => b.value);
  render();
});
const closeAll = () => ["setpanel", "pwpanel", "userpanel", "auditpanel", "signpanel", "alertpanel", "driftpanel", "devpanel", "bkpanel", "reppanel", "intpanel", "mtpanel", "hipanel"].forEach(id => $(id).hidden = true);
$("pwopen").onclick = () => { closeAll(); $("pwpanel").hidden = false; $("pwcur").focus(); mfaShow(); };
// two factor sign in: the browser makes the key and the recovery codes, both Pis store the same ones
const B32 = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";
const b32 = bytes => { let bits = 0, val = 0, out = ""; for (const b of bytes) { val = (val << 8) | b; bits += 8; while (bits >= 5) { out += B32[(val >>> (bits - 5)) & 31]; bits -= 5; } } return out; };
const hex = n => [...crypto.getRandomValues(new Uint8Array(n))].map(b => b.toString(16).padStart(2, "0")).join("");
let MFA = null;
async function mfaShow() {
  const i = firstPi(i => PIS[i].base && sessionOf(i));
  if (i == null) return;
  let me_ = {};
  try { const r = await fetch(PIS[i].base + "/api/me", { headers: authH(i) }); me_ = await r.json(); } catch (e) {}
  $("mfasetup").hidden = true; $("mfarec").hidden = true;
  $("mfastate").innerHTML = me_.mfa ? `<span class="ok">On.</span> Signing in asks for the code from your authenticator app. ${me_.recovery_left} recovery codes left.` : "Off. Add a code from Microsoft Authenticator, or any authenticator app, to your password.";
  $("mfastart").hidden = !!me_.mfa; $("mfaoff").hidden = !me_.mfa;
}
$("mfastart").onclick = async () => {
  const i = firstPi(i => PIS[i].base && sessionOf(i));
  MFA = { secret: b32(crypto.getRandomValues(new Uint8Array(20))), recovery: Array.from({ length: 8 }, () => hex(2) + "-" + hex(2)) };
  const r = await api(i, "/api/mfa", { op: "qr", secret: MFA.secret }); if (!r) return;
  const b = await r.json().catch(() => ({}));
  if (!r.ok) { $("mfastate").innerHTML = `<span class="bad">${esc(b.error || "refused")}</span>`; return; }
  const img = new Image(); img.alt = "QR code for your authenticator app"; img.src = "data:image/svg+xml;base64," + btoa(b.svg);
  $("mfaqr").replaceChildren(img);
  $("mfakey").textContent = MFA.secret.match(/.{4}/g).join(" ");
  $("mfasetup").hidden = false; $("mfastart").hidden = true; $("mfacode").focus();
};
$("mfacancel").onclick = () => { MFA = null; mfaShow(); };
$("mfaform").addEventListener("submit", async e => {
  e.preventDefault();
  const code = $("mfacode").value.trim();
  const res = await Promise.all(PIS.map(async (p, i) => {
    if (!p.base || !sessionOf(i)) return null;
    try { const r = await fetch(p.base + "/api/mfa", { method: "POST", headers: authH(i, { "Content-Type": "application/json" }), body: JSON.stringify({ op: "enable", secret: MFA.secret, code, recovery: MFA.recovery }) });
          const b = await r.json().catch(() => ({})); return { i, ok: r.ok, text: r.ok ? "on" : b.error || "refused" }; } catch (err) { return { i, ok: false, text: "unreachable" }; }
  }));
  const ok = res.filter(Boolean);
  $("mfastate").innerHTML = ok.map(r => `${esc(PIS[r.i].short)}: <span class="${r.ok ? "ok" : "bad"}">${esc(r.text)}</span>`).join(" · ");
  if (ok.some(r => r.ok)) {
    $("mfasetup").hidden = true; $("mfacode").value = "";
    $("mfarec").hidden = false;
    $("mfarec").innerHTML = `<b>Keep these recovery codes somewhere safe.</b> Each one signs you in once in place of a code, if you lose your phone. They are shown only now.<br><code>${MFA.recovery.join("&nbsp;&nbsp; ")}</code>`;
    MFA = null;
  }
});
$("mfaoff").addEventListener("submit", async e => {
  e.preventDefault();
  const password = $("mfapw").value;
  const res = await Promise.all(PIS.map(async (p, i) => {
    if (!p.base || !sessionOf(i)) return null;
    try { const r = await fetch(p.base + "/api/mfa", { method: "POST", headers: authH(i, { "Content-Type": "application/json" }), body: JSON.stringify({ op: "disable", password }) });
          const b = await r.json().catch(() => ({})); return { i, ok: r.ok, text: r.ok ? "off" : b.error || "refused" }; } catch (err) { return { i, ok: false, text: "unreachable" }; }
  }));
  $("mfapw").value = "";
  await mfaShow();
  $("mfastate").innerHTML += "<br>" + res.filter(Boolean).map(r => `${esc(PIS[r.i].short)}: <span class="${r.ok ? "ok" : "bad"}">${esc(r.text)}</span>`).join(" · ");
});
$("pwclose").onclick = () => { $("pwpanel").hidden = true; };
$("pwform").addEventListener("submit", async e => {
  e.preventDefault();
  const cur = $("pwcur").value, nw = $("pwnew").value;
  if (nw !== $("pwnew2").value) { $("pwmsg").innerHTML = `<span class="bad">The two new passwords do not match.</span>`; return; }
  $("pwmsg").textContent = "Changing…";
  const res = await Promise.all(PIS.map(async (p, i) => {
    if (!p.base || !sessionOf(i)) return { i, ok: false, text: "not signed in here" };
    try {
      const r = await fetch(p.base + "/api/password", { method: "POST", headers: authH(i, { "Content-Type": "application/json" }), body: JSON.stringify({ current: cur, new: nw }) });
      const b = await r.json().catch(() => ({}));
      return { i, ok: r.ok, text: r.ok ? "changed" : (b.error || "refused") };
    } catch (err) { return { i, ok: false, text: "unreachable" }; }
  }));
  $("pwmsg").innerHTML = res.map(r => `${esc(PIS[r.i].short)}: <span class="${r.ok ? "ok" : "bad"}">${esc(r.text)}</span>`).join(" · ");
  if (res.some(r => r.ok)) {
    ["pwcur", "pwnew", "pwnew2"].forEach(id => $(id).value = "");
    res.filter(r => r.ok).forEach(r => dropSession(r.i));
    showWho();
    askSignIn("Your password changed. Sign in with the new one.");
  }
});

// users: the same list on both Pis, every change is sent to both
async function adminTargets() { return PIS.map((p, i) => i).filter(i => PIS[i].base && can("admin", i)); }
async function loadUsers() {
  const lists = await Promise.all(PIS.map(async (p, i) => {
    if (!p.base || !can("admin", i)) return null;
    try { const r = await fetch(p.base + "/api/users?t=" + Date.now(), { headers: authH(i) }); return r.ok ? await r.json() : null; } catch (e) { return null; }
  }));
  const main = lists.find(Boolean);
  if (!main) { $("userlist").innerHTML = `<span class="bad">Cannot read the users, sign in as admin.</span>`; return; }
  const key = l => l && JSON.stringify(l.users.map(u => [u.name, u.role]));
  const differ = lists.filter(Boolean).some(l => key(l) !== key(main));
  const locked = lists.filter(Boolean).flatMap(l => l.locked);
  $("userlist").innerHTML = `<table class="ulist"><tr><th>User</th><th>Role</th><th>Two factor</th><th>Last changed</th><th></th></tr>` +
    main.users.map(u => `<tr><td>${esc(u.name)}${u.from_pin ? ` <span class="warn">still the old PIN</span>` : ""}</td><td>${esc(u.role)}</td>` +
      `<td>${u.mfa ? `<span class="ok">on</span> <button type="button" class="linkbtn umfa" data-n="${esc(u.name)}">Reset</button>` : `<span class="muted">off</span>`}</td><td>${u.changed ? fmtTime(u.changed) : "–"}</td>` +
      `<td><button type="button" class="linkbtn uedit" data-n="${esc(u.name)}" data-r="${esc(u.role)}">Edit</button> <button type="button" class="linkbtn udel" data-n="${esc(u.name)}">Remove</button></td></tr>`).join("") + `</table>` +
    (differ ? `<div class="warn">The two Pis have different users. Saving a user writes it to both.</div>` : "") +
    (locked.length ? `<div class="warn">Locked after wrong passwords: ${locked.map(l => esc(l.what.replace(/^(user|ip):/, "")) + " until " + fmtClock(l.until)).join(", ")} <button type="button" class="linkbtn" id="unlockall">Unlock now</button></div>` : "");
}
async function userChange(body, done) {
  const t = await adminTargets();
  if (!t.length) { $("usermsg").innerHTML = `<span class="bad">Sign in as admin first.</span>`; return; }
  const res = await Promise.all(t.map(async i => {
    try {
      const r = await fetch(PIS[i].base + "/api/users", { method: "POST", headers: authH(i, { "Content-Type": "application/json" }), body: JSON.stringify(body) });
      const b = await r.json().catch(() => ({}));
      return { i, ok: r.ok, text: r.ok ? done : (b.error || "refused") };
    } catch (e) { return { i, ok: false, text: "unreachable" }; }
  }));
  $("usermsg").innerHTML = res.map(r => `${esc(PIS[r.i].short)}: <span class="${r.ok ? "ok" : "bad"}">${esc(r.text)}</span>`).join(" · ");
  loadUsers();
}
$("usersopen").onclick = () => { closeAll(); $("userpanel").hidden = false; loadUsers(); };
$("userclose").onclick = () => { $("userpanel").hidden = true; };
$("userform").addEventListener("submit", e => {
  e.preventDefault();
  const name = $("un").value.trim().toLowerCase(), role = $("ur").value, pw = $("upw").value;
  userChange(Object.assign({ op: "set", name, role }, pw ? { password: pw } : {}), pw ? "saved with the new password" : "saved");
  $("upw").value = "";
});
$("userlist").addEventListener("click", async e => {
  const ed = e.target.closest(".uedit"), del = e.target.closest(".udel");
  if (ed) { $("un").value = ed.dataset.n; $("ur").value = ed.dataset.r; $("upw").focus(); }
  if (del && confirm(`Remove the user ${del.dataset.n} from both Pis?`)) userChange({ op: "delete", name: del.dataset.n }, "removed");
  const mr = e.target.closest(".umfa");
  if (mr && confirm(`Switch off two factor sign in for ${mr.dataset.n} on both Pis? Do this when they lost their phone and their recovery codes. They can set it up again after signing in.`)) userChange({ op: "mfa-reset", name: mr.dataset.n }, "two factor switched off");
  if (e.target.id === "unlockall") {
    await Promise.all((await adminTargets()).map(i => fetch(PIS[i].base + "/api/unlock", { method: "POST", headers: authH(i) }).catch(() => null)));
    loadUsers();
  }
});

// audit trail: newest first, with the result of the chain check, exported as CSV or JSON lines
async function loadAudit() {
  const i = +$("apick").value;
  $("auditver").textContent = "Reading…";
  const r = await api(i, "/api/audit", null, "GET");
  if (!r) return;
  const b = await r.json().catch(() => ({}));
  if (!r.ok) { $("auditver").innerHTML = `<span class="bad">${esc(b.error || "refused")}</span>`; return; }
  const v = b.verify || {};
  $("auditver").innerHTML = v.ok ? `<span class="ok">Chain intact</span>, ${v.entries} entries, none changed, removed or put in. Last hash ${esc((v.head || "").slice(0, 16))}…`
    : `<span class="bad">Chain broken at entry ${v.broken_at}</span>, ${esc(v.why || "")}. Everything from that entry on cannot be trusted.`;
  $("audittab").innerHTML = `<tr><th>Time</th><th>User</th><th>Event</th><th>What</th><th>Result</th><th>Detail</th><th>From</th></tr>` +
    (b.entries || []).slice().reverse().map(e => `<tr><td>${fmtTime(e.ts)}</td><td>${esc(e.user || "")}</td><td>${esc(e.event)}</td><td>${esc(e.target || "")}</td>` +
      `<td class="${e.result === "ok" || e.result === "done" ? "ok" : e.result === "queued" ? "" : "bad"}">${esc(e.result)}</td><td>${esc(e.detail || "")}</td><td class="muted">${esc(e.ip || "")}</td></tr>`).join("");
}
$("auditopen").onclick = () => {
  closeAll(); $("auditpanel").hidden = false;
  $("apick").innerHTML = PIS.map((p, i) => p.base ? `<option value="${i}">${esc(p.name)}</option>` : "").join("");
  loadAudit();
};
$("apick").onchange = loadAudit;
$("auditclose").onclick = () => { $("auditpanel").hidden = true; };
$("auditcsv").onclick = () => { const i = +$("apick").value; download(i, "/api/audit.csv", `dns-pair-watch-audit-${PIS[i].name}.csv`); };
$("auditjson").onclick = () => { const i = +$("apick").value; download(i, "/api/audit.jsonl", `dns-pair-watch-audit-${PIS[i].name}.jsonl`); };
// Settings panel: reads the settings of both Pis, saves the same settings to the ticked Pis
// one fieldset per Pi, any number up to eight, and one shared address per site
let SROWS = [], SVIPS = {};
function piRows() {
  const sites = [...new Set(SROWS.map(r => r.site || "Home"))];
  $("s_pis").innerHTML = SROWS.map((r, i) => `<fieldset data-row="${i}"><legend class="pihead"><span>Pi ${i + 1}</span>` +
    (SROWS.length > 1 ? `<button type="button" class="linkbtn s_del" data-row="${i}">Remove this Pi</button>` : "") + `</legend>
    <label>Name <input type="text" data-k="name" maxlength="40" required value="${esc(r.name || "")}"></label>
    <label>Role, shown in short labels <input type="text" data-k="role" maxlength="20" placeholder="Master" value="${esc(r.role || "")}"></label>
    <label>Address on your network <input type="text" data-k="ip" placeholder="192.168.1.10" autocapitalize="off" spellcheck="false" value="${esc(r.ip || "")}"></label>
    <label>SSH user, for the Terminal button <input type="text" data-k="ssh_user" maxlength="32" placeholder="pi" autocapitalize="off" spellcheck="false" value="${esc(r.ssh_user || "")}"></label>
    <label>Site <input type="text" data-k="site" maxlength="30" list="s_sitelist" value="${esc(r.site || "Home")}"></label></fieldset>`).join("") +
    `<datalist id="s_sitelist">${sites.map(x => `<option value="${esc(x)}">`).join("")}</datalist>`;
  $("s_sites").innerHTML = sites.map(x => `<label>Shared address of ${esc(x)} (keepalived), leave empty if you do not use one ` +
    `<input type="text" data-site="${esc(x)}" placeholder="192.168.1.12" autocapitalize="off" spellcheck="false" value="${esc(SVIPS[x] || "")}"></label>`).join("");
  $("s_addpi").disabled = SROWS.length >= 8;
}
function readRows() {
  document.querySelectorAll("#s_pis fieldset").forEach(f => {
    const r = SROWS[+f.dataset.row];
    f.querySelectorAll("[data-k]").forEach(el => { r[el.dataset.k] = el.value.trim(); });
  });
  document.querySelectorAll("#s_sites input[data-site]").forEach(el => { SVIPS[el.dataset.site] = el.value.trim(); });
}
function fillSettings(c) {
  SROWS = c.pis.map(p => ({ ...p, site: p.site || ((c.sites || [])[0] || {}).name || "Home" }));
  SVIPS = {};
  (c.sites && c.sites.length ? c.sites : [{ name: "Home", shared_ip: c.shared_ip || "" }]).forEach(x => { SVIPS[x.name] = x.shared_ip; });
  piRows();
  $("s_port").value = c.port; $("s_https").checked = !!c.https;
  $("s_hot").value = c.hot; $("s_alert").value = c.alert; $("s_view").checked = !!c.login_to_view;
}
$("s_addpi").onclick = () => {
  readRows();
  if (SROWS.length >= 8) return;
  SROWS.push({ name: `Pi ${SROWS.length + 1}`, role: "", ip: "", ssh_user: "", site: (SROWS[SROWS.length - 1] || {}).site || "Home" });
  piRows();
};
$("s_pis").addEventListener("click", e => {
  const d = e.target.closest(".s_del"); if (!d) return;
  readRows(); SROWS.splice(+d.dataset.row, 1); piRows();
});
// a new site name gets its own shared address field at once
$("s_pis").addEventListener("change", e => { if (e.target.dataset.k === "site") { readRows(); piRows(); } });
async function peerConfigs() {
  return Promise.all(PIS.map(async p => {
    if (!p.base) return null;
    try { const r = await fetch(p.base + "/api/config?t=" + Date.now(), { cache: "no-store" }); return r.ok ? await r.json() : null; } catch (e) { return null; }
  }));
}
function certText(cs) {
  return PIS.map((p, i) => {
    const c = cs[i];
    if (!p.base) return `${esc(p.short)}: not set up`;
    if (!c) return `${esc(p.short)}: <span class="bad">cannot reach</span>`;
    const t = c.tls || {};
    const tls = t.expires ? `${t.by_ca ? "certificate from its own CA" : t.self_signed ? "older self made certificate, make a new one to use the CA" : "your own certificate"}, valid until ${fmtDay(t.expires)}` : "no certificate yet, one is made when you switch HTTPS on";
    const ca = t.ca ? `<br><a href="${esc(p.base)}/api/ca">Download the certificate authority of ${esc(p.name)}</a> <span class="muted">SHA-256 ${esc(t.ca.fingerprint.slice(0, 23))}…</span>` : "";
    return `${esc(p.short)}: serving <b>${c.serving === "https" ? "HTTPS" : "HTTP"}</b>, ${tls}${ca}`;
  }).join("<br>");
}
async function openSettings() {
  closeAll(); $("setpanel").hidden = false;
  fillSettings(CFG);
  $("setmsg").textContent = "Reading the settings of every Pi…";
  const cs = await peerConfigs();
  $("s_tls").innerHTML = certText(cs);
  const strip = c => c && JSON.stringify({ pis: c.pis, sites: c.sites, shared_ip: c.shared_ip, port: c.port, https: c.https, hot: c.hot, alert: c.alert, login_to_view: !!c.login_to_view });
  const got = cs.filter(Boolean);
  $("setmsg").innerHTML = got.some(c => strip(c) !== strip(got[0]))
    ? `<span class="warn">The Pis have different settings. These are the settings of the Pi this page came from. Saving to all of them makes them the same.</span>`
    : "Saving needs an admin. Save to every Pi so they all show the same dashboard.";
}
function readSettings() {
  readRows();
  const sites = [...new Set(SROWS.map(r => r.site || "Home"))];
  return { pis: SROWS.map(r => ({ name: r.name, role: r.role, ip: r.ip, ssh_user: r.ssh_user, site: r.site || "Home", ...(r.port ? { port: r.port } : {}) })),
           sites: sites.map(x => ({ name: x, shared_ip: SVIPS[x] || "" })),
           shared_ip: SVIPS[sites[0]] || "", port: +$("s_port").value, https: $("s_https").checked, hot: +$("s_hot").value, alert: +$("s_alert").value,
           login_to_view: $("s_view").checked };
}
async function postTo(targets, path, body) {
  // targets are Pi numbers, or [number, address] for a Pi reached on an address just typed in
  return Promise.all(targets.map(async x => {
    const [i, base] = Array.isArray(x) ? x : [x, PIS[x].base];
    // a Pi just typed in is not in the list yet: its session is found by its address
    let sess = Array.isArray(x) ? null : sessionOf(i);
    if (Array.isArray(x)) { try { const z = JSON.parse(localStorage.getItem("dpw-session-" + base.replace(/^https?:\/\/\[?|\]?:\d+$/g, ""))); if (z && z.expires > Date.now() / 1000) sess = z; } catch (e) {} }
    try {
      if (!sess) return { i, ok: false, status: 401, b: {}, text: "not signed in here" };
      const r = await fetch(base + path, { method: "POST", headers: { Authorization: "Bearer " + sess.token, "Content-Type": "application/json" }, body: JSON.stringify(body || {}) });
      const b = await r.json().catch(() => ({}));
      return { i, ok: r.ok, status: r.status, b, text: r.ok ? "" : (b.error || "refused") };
    } catch (e) { return { i, ok: false, status: 0, b: {}, text: "unreachable" }; }
  }));
}
function savedTargets(typed) {
  // the ticked Pis; a Pi without an address yet, or a new one, is reached on the address just typed in
  const t = ticked("s_to").map(i => PIS[i].base ? i : null).filter(x => x !== null);
  if (typed) SROWS.forEach((r, i) => {
    const known = PIS.findIndex(p => p.ip && p.ip === r.ip);
    if (r.ip && known < 0) t.push([i, `${location.protocol}//${hostOf(r.ip)}:${r.port || CFG.port}`]);
  });
  if (!t.length) $("setmsg").innerHTML = `<span class="bad">Tick at least one Pi that has an address.</span>`;
  return t;
}
$("setform").addEventListener("submit", async e => {
  e.preventDefault();
  const c = readSettings(), msg = $("setmsg");
  const bad = [...c.pis.map(p => p.ip), ...c.sites.map(x => x.shared_ip)].find(v => v && !isIP(v));
  if (bad) { msg.innerHTML = `<span class="bad">${esc(bad)} is not an IP address like 192.168.1.10 or fd00::10.</span>`; return; }
  if (!(c.alert > c.hot)) { msg.innerHTML = `<span class="bad">The alarm temperature must be higher than the warning.</span>`; return; }
  const targets = savedTargets(true); if (!targets.length) return;
  if (!can("admin") && !await askSignIn("Sign in as admin to save the settings.")) return;
  $("setpanel").hidden = false;
  msg.textContent = "Saving…";
  const res = await postTo(targets, "/api/config", c);
  msg.innerHTML = res.map(r => `${esc((PIS[r.i] || c.pis[r.i] || {}).short || (c.pis[r.i] || {}).name || "")}: <span class="${r.ok ? "ok" : "bad"}">${r.ok ? "saved" : esc(r.text)}</span>`).join(" · ");
  if (res.some(r => r.status === 401 && !PIS[r.i])) msg.innerHTML += `<br><span class="warn">Sign out and in again so you are signed in on the new Pi too, then save once more.</span>`;
  if (!res.some(r => r.ok)) return;
  try { localStorage.setItem("dpw-config", JSON.stringify(c)); } catch (err) {}
  if (res.some(r => r.ok && r.b.restart)) {
    // the port or protocol changed: go to the same Pi on its new address once it is back
    const scheme = c.https ? "https:" : "http:";
    const url = `${scheme}//${hostOf(location.hostname.replace(/^\[|\]$/g, ""))}:${c.port}/`;
    msg.innerHTML += `<br>The dashboard restarts with the new connection settings. This page moves to <b>${esc(url)}</b> in 10 seconds.` +
      (c.https ? " Your browser will ask you once per Pi to accept its certificate." : "");
    setTimeout(() => { location.href = url; }, 10000);
    return;
  }
  applyConfig({ ...CFG, ...c });
  st.forEach((x, k) => { st[k] = emptyState(); });
  load();
});
$("certnew").onclick = async () => {
  const targets = savedTargets(); if (!targets.length) return;
  if (!confirm("Make a new certificate on the ticked Pis? Do this after their addresses change. A certificate you installed yourself is replaced, and your browser will ask you once again to accept each Pi.")) return;
  if (!can("admin") && !await askSignIn("Sign in as admin to make new certificates.")) return;
  $("setpanel").hidden = false;
  const res = await postTo(targets, "/api/cert");
  $("setmsg").innerHTML = res.map(r => `${esc((PIS[r.i] || {}).short || "")}: <span class="${r.ok ? "ok" : "bad"}">${r.ok ? "new certificate made" + (r.b.restart ? ", restarting" : "") : esc(r.text)}</span>`).join(" · ");
  setTimeout(async () => { $("s_tls").innerHTML = certText(await peerConfigs()); }, 8000);
};
$("setopen").onclick = openSettings;
$("setclose").onclick = () => { $("setpanel").hidden = true; };
function setTheme(t) {
  if (t === "system") document.documentElement.removeAttribute("data-theme");
  else document.documentElement.setAttribute("data-theme", t);
  document.querySelectorAll("#theme button").forEach(b => b.classList.toggle("on", b.dataset.t === t));
  try { localStorage.setItem("dpw-theme", t); } catch (e) {}
}
document.getElementById("theme").addEventListener("click", e => { const b = e.target.closest("button"); if (b) setTheme(b.dataset.t); });
(function () { let t = "system"; try { t = localStorage.getItem("dpw-theme") || localStorage.getItem("piwatch-theme") || "system"; } catch (e) {} setTheme(t); })();
function tick() {
  document.getElementById("clock").textContent = new Date().toLocaleString(DPW_LOC(), { weekday: "long", day: "numeric", month: "long", year: "numeric", hour: "2-digit", minute: "2-digit", second: "2-digit", hourCycle: "h23" });
}
tick();
setInterval(tick, 1000);
(async function boot() {
  DPW_I18N.start();
  $("langsel").value = DPW_I18N.get();
  $("langsel").onchange = () => { DPW_I18N.set($("langsel").value); showVer(); tick(); render(); };
  applyConfig(await loadConfig());
  showWho();
  if (CFG.login_to_view && !me()) askSignIn("This dashboard asks everyone to sign in first.").then(ok => { if (ok) load(); });
  checkRelease().then(() => render());
  await load();
  setInterval(load, 60000);
  setInterval(statsTick, 15000);
  document.addEventListener("visibilitychange", () => { if (!document.hidden) statsTick(); });
})();
</script>
</body>
</html>
DPW_WWW
cat > "$D/www/help.html" <<'DPW_WWW'
<!DOCTYPE html>
<!-- DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
     Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC. -->
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Help, DNS Pair Watch</title>
<link rel="icon" href="favicon.ico?v=15" sizes="any">
<link rel="icon" type="image/svg+xml" href="favicon.svg?v=15">
<link rel="apple-touch-icon" href="apple-touch-icon.png?v=15">
<style>
  :root { --bg: #f6f7f9; --card: #ffffff; --text: #1d2330; --muted: #6b7385; --line: #e3e6ec; --link: #2f6fdf; --code: #eef0f4; color-scheme: light; }
  :root[data-theme="dark"] { --bg: #12151b; --card: #1b2029; --text: #e6e9ef; --muted: #98a1b3; --line: #2c3340; --link: #6d9cf2; --code: #252b36; color-scheme: dark; }
  @media (prefers-color-scheme: dark) {
    :root:not([data-theme="light"]) { --bg: #12151b; --card: #1b2029; --text: #e6e9ef; --muted: #98a1b3; --line: #2c3340; --link: #6d9cf2; --code: #252b36; color-scheme: dark; }
  }
  * { box-sizing: border-box; }
  body { margin: 0; background: var(--bg); color: var(--text); font: 15px/1.6 -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, Helvetica, Arial, sans-serif; }
  main { max-width: 860px; margin: 0 auto; padding: 28px 20px 60px; }
  h1 { font-size: 24px; margin: 0 0 4px; font-weight: 600; }
  h1 .for { font-weight: 400; color: var(--muted); font-size: 17px; margin-left: 6px; }
  h2 { font-size: 18px; margin: 34px 0 8px; padding-top: 18px; border-top: 1px solid var(--line); }
  h3 { font-size: 15px; margin: 20px 0 4px; }
  p, li { max-width: 72ch; }
  a { color: var(--link); }
  code, pre { font: 13px/1.5 ui-monospace, SFMono-Regular, Menlo, Consolas, monospace; background: var(--code); border-radius: 5px; }
  code { padding: 1px 5px; }
  pre { padding: 10px 12px; overflow-x: auto; }
  .sub { color: var(--muted); }
  nav { background: var(--card); border: 1px solid var(--line); border-radius: 10px; padding: 12px 18px; margin: 18px 0; }
  nav ol { margin: 0; padding-left: 20px; columns: 2; column-gap: 30px; }
  @media (max-width: 640px) { nav ol { columns: 1; } }
  table { border-collapse: collapse; width: 100%; font-size: 14px; margin: 8px 0; }
  th, td { text-align: left; vertical-align: top; padding: 7px 8px; border-bottom: 1px solid var(--line); }
  th { color: var(--muted); font-weight: 500; }
  td ul { margin: 0; padding-left: 18px; }
  .box { background: var(--card); border: 1px solid var(--line); border-radius: 10px; padding: 10px 16px; margin: 12px 0; }
  .foot { color: var(--muted); font-size: 13px; margin-top: 40px; border-top: 1px solid var(--line); padding-top: 14px; }
</style>
</head>
<body>
<main>
<h1>DNS Pair Watch<span class="for">for Pi-hole</span></h1>
<div class="sub" id="ver">Help and user guide</div>

<nav>
<ol>
  <li><a href="#what">What it is</a></li>
  <li><a href="#goals">What it helps you do</a></li>
  <li><a href="#how">How it works</a></li>
  <li><a href="#need">What you need</a></li>
  <li><a href="#install">Installing</a></li>
  <li><a href="#settings">Settings</a></li>
  <li><a href="#pin">Users, roles and the audit trail</a></li>
  <li><a href="#backups">Backups in more than one place</a></li>
  <li><a href="#proof">Proving resilience</a></li>
  <li><a href="#maint">Maintenance window and settings history</a></li>
  <li><a href="#alerts">Alerts</a></li>
  <li><a href="#read">Reading the dashboard</a></li>
  <li><a href="#buttons">Buttons and their safeguards</a></li>
  <li><a href="#https">HTTPS</a></li>
  <li><a href="#app">Opening it as an app</a></li>
  <li><a href="#remote">Seeing it away from home</a></li>
  <li><a href="#data">Your data</a></li>
  <li><a href="#trouble">Troubleshooting</a></li>
  <li><a href="#update">Updating and removing</a></li>
  <li><a href="#licence">Licence and support</a></li>
</ol>
</nav>

<h2 id="what">1. What it is</h2>
<p>DNS Pair Watch is a small dashboard for people who run two Pi-hole DNS servers side by side, usually one as the main server and one as the backup. It runs on both Raspberry Pis and shows them next to each other as mirrored cards, so you see at a glance whether both answer, whether they are set up the same way, how hot they run and whether they need updates.</p>
<p>It is an independent project. It is not made, endorsed or supported by Pi-hole LLC, and it works alongside Pi-hole without changing how Pi-hole itself works.</p>

<h2 id="goals">2. What it helps you do</h2>
<ul>
  <li>Know straight away when DNS stops answering on either Pi, and see every outage, restart and failover of the last 13 months.</li>
  <li>Check that both Pis really block the same things, by comparing their blocklists, rules, groups and DNS servers.</li>
  <li>See which Pi currently serves your network when you use a shared failover address.</li>
  <li>Catch hardware trouble early: temperature, throttling, fan speed, input voltage, SD card wear and SSD health.</li>
  <li>See whether the public DNS services your Pis rely on answer from your line, both encrypted and on ordinary port 53, so you can tell a blocked line from a failed service.</li>
  <li>Update gravity, upgrade Pi-hole, install system updates and take configuration backups from the browser, one Pi at a time, without leaving your network without DNS.</li>
</ul>

<h2 id="how">3. How it works</h2>
<p>Every Pi runs its own copy, and every copy only measures itself. The page you open in the browser asks both Pis for their readings and puts them side by side. That is why you can open the dashboard from either Pi, or from the shared address, and still see both.</p>
<table>
  <tr><th>Part</th><th>What it does</th></tr>
  <tr><td>Sampler</td><td>Runs every 2 minutes and records temperature, a test lookup, throttling, waiting updates, fan, power and whether the Pi holds the shared address.</td></tr>
  <tr><td>Details</td><td>Runs every 5 minutes and records the hardware, versions, DNS servers, blocklist size, today's statistics, storage health and tests of three public DNS services (Quad9, Google and Cloudflare).</td></tr>
  <tr><td>Web server</td><td>Serves the page and the history on port 8099 by default. It runs as the unprivileged user <code>nobody</code>.</td></tr>
  <tr><td>Task runners</td><td>Small system services that carry out the tasks you start from the page, after the web server has checked that the signed in user may start them.</td></tr>
  <tr><td>Nightly backup</td><td>Exports the Pi-hole configuration with Teleporter at 03:30 and keeps the newest 14.</td></tr>
</table>
<p>The web server never runs anything as administrator itself. It leaves a request file in a folder, and a system service started for that one purpose picks it up. This keeps the part that faces the network as small and as powerless as possible.</p>

<h2 id="need">4. What you need</h2>
<ul>
  <li>Two Raspberry Pis (a Pi 4 or Pi 5 is ideal) running Pi-hole version 6 on Raspberry Pi OS or Debian. It also works with one Pi, the second card then stays empty.</li>
  <li>Instead of a Raspberry Pi, any other machine with Debian or Ubuntu works too, for example a mini PC or a virtual machine. Readings only a Pi has, such as throttling, input voltage and the board revision, then show that they are not measured there.</li>
  <li>Pi-hole may be installed directly or run in a Docker container. The installer finds the container by itself, or you name it with <code>DPW_PIHOLE_CONTAINER</code>.</li>
  <li>Fixed addresses on your network for both Pis.</li>
  <li>Optional extras that the dashboard shows when it finds them: a shared failover address with keepalived, nebula-sync to copy settings from one Pi to the other, dnscrypt-proxy for encrypted DNS, an NVMe SSD and a fan. Rows for things you do not have simply show a dash.</li>
</ul>
<p>Some readings only exist on some hardware. A Pi 5 can measure its input voltage and power draw, a Pi 4 cannot. SD cards have no temperature sensor.</p>

<h2 id="install">5. Installing</h2>
<p>Copy <code>install.sh</code> to each Pi and run it there. It asks for the addresses of both Pis and the shared address, and you should give the same answers on both.</p>
<pre>sudo DPW_PASSWORD='a-strong-password' bash install.sh</pre>
<p>You can also answer everything up front, which suits a script or a second run:</p>
<pre>sudo DPW_PASSWORD='a-strong-password' \
     DPW_PI1_NAME='pi-hole' DPW_PI1_ROLE='Master' DPW_PI1_IP='192.168.1.10' \
     DPW_PI2_NAME='pi-backup' DPW_PI2_ROLE='Backup' DPW_PI2_IP='192.168.1.11' \
     DPW_SHARED_IP='192.168.1.12' bash install.sh</pre>
<table>
  <tr><th>Option</th><th>Meaning</th></tr>
  <tr><td><code>DPW_ADMIN</code></td><td>The user name of the first admin, admin unless you choose another.</td></tr>
  <tr><td><code>DPW_PASSWORD</code></td><td>The password of that admin, at least 8 characters. Use the same on both Pis. Without it, the first install asks for one.</td></tr>
  <tr><td><code>DPW_PIN</code></td><td>The shared PIN of versions up to 22. Still accepted as the admin password.</td></tr>
  <tr><td><code>DPW_PI1_*</code>, <code>DPW_PI2_*</code></td><td>Name, role and address of the first and the second Pi.</td></tr>
  <tr><td><code>DPW_SHARED_IP</code></td><td>The failover address, or leave it out if you do not use one.</td></tr>
  <tr><td><code>DPW_PORT</code></td><td>The port, 8099 unless you choose another.</td></tr>
  <tr><td><code>DPW_HTTPS=1</code></td><td>Starts with HTTPS switched on.</td></tr>
  <tr><td><code>DPW_CERT</code>, <code>DPW_KEY</code></td><td>Paths to your own certificate and key, used instead of one the Pi makes itself.</td></tr>
  <tr><td><code>DPW_LOG2RAM=1</code></td><td>Keeps the system logs in memory to spare an SD card. Needs a restart afterwards.</td></tr>
  <tr><td><code>DPW_PIHOLE_CONTAINER</code></td><td>The name of the Docker container Pi-hole runs in, when the installer should not look for it by itself.</td></tr>
</table>
<p>When the installer finishes it prints the address of the dashboard, for example <code>http://192.168.1.10:8099</code>. A second run keeps your settings, your users, the audit trail and all history.</p>

<h2 id="settings">6. Settings</h2>
<p>Every function sits in the menu on the left, under the name, version and the status of both Pis. On a phone it folds into the Menu button. Open <b>Settings</b> there. Saving needs an admin. Tick both Pis under <b>Save to</b> so they keep the same settings, because each Pi keeps its own copy.</p>
<table>
  <tr><th>Setting</th><th>What it is for</th></tr>
  <tr><td>Name</td><td>How the Pi is called on its card and in the charts, for example its host name.</td></tr>
  <tr><td>Role</td><td>A short label such as Master or Backup, used in the legends, buttons and event list.</td></tr>
  <tr><td>SSH user</td><td>The user you log in with on that Pi, for example <code>pi</code>. The Terminal button on its card uses it.</td></tr>
  <tr><td>Address</td><td>The fixed IPv4 address of the Pi on your network. The page uses it to reach the Pi, and the maintenance tasks use it to check that the other Pi answers DNS before they start.</td></tr>
  <tr><td>Shared address</td><td>The keepalived address that your router hands out as DNS server and that moves to the other Pi on failover. Leave it empty if you do not use one.</td></tr>
  <tr><td>Warning temperature</td><td>From this temperature readings show in red and bold. 70 °C suits most Pis.</td></tr>
  <tr><td>Alarm temperature</td><td>A second line on the temperature chart. A Pi starts to slow itself down at 80 °C.</td></tr>
  <tr><td>Port</td><td>The port the dashboard listens on, between 1024 and 65535.</td></tr>
  <tr><td>Use HTTPS</td><td>Encrypts the connection between your browser and the Pis. See <a href="#https">HTTPS</a>.</td></tr>
</table>
<p>Changing the port or HTTPS restarts the dashboard on the Pis you saved to, and the page moves to the new address by itself after about 10 seconds. The other settings take effect at once.</p>

<h2 id="pin">7. Users, roles and the audit trail</h2>
<p>Everyone who changes anything signs in with their own name, so the audit trail can show who did what. <b>Sign in</b> at the top left signs you in on both Pis for 12 hours. The session is kept in this browser and sent with each request, never as a cookie, so another website cannot act in your name.</p>
<table>
  <tr><th>Role</th><th>May</th></tr>
  <tr><td>viewer</td><td>See the dashboard. Useful when <b>Everyone must sign in before seeing the dashboard</b> is ticked in Settings.</td></tr>
  <tr><td>operator</td><td><ul><li>Everything a viewer may</li><li>Update gravity, run the maintenance tasks, restart a Pi, sync, take and download backups</li></ul></td></tr>
  <tr><td>admin</td><td><ul><li>Everything an operator may</li><li>Change the settings and certificates</li><li>Add, change and remove users</li><li>Read and export the audit trail</li></ul></td></tr>
</table>
<p>An admin manages users under <b>Users</b>. Every change is saved on both Pis, so the same names and passwords work everywhere. There is always at least one admin, and nobody can remove themselves. Passwords need at least 8 characters and are stored only as salted PBKDF2 hashes. Five wrong passwords lock that user for 15 minutes, and ten from one address lock that address. An admin can lift a lock under <b>Users</b>.</p>
<p>After the update from version 22 or earlier, sign in as <b>admin</b> with your old PIN. The page then asks you to choose a proper password.</p>
<h3>Two factor sign in</h3>
<p>Under <b>My account</b> anyone can add a code from an authenticator app to their password. Microsoft Authenticator works, as do Google Authenticator, 1Password and other apps that show six digit codes. Press <b>Set up two factor sign in</b>, then in Microsoft Authenticator choose <b>Add account</b>, <b>Other account</b> and scan the code on the screen, or choose <b>Enter code manually</b> and type the key shown under it. Type the code the app shows to switch it on. It is stored on both Pis.</p>
<p>The page then shows eight recovery codes, once. Keep them somewhere safe: each one signs you in once in place of a code if you lose your phone. A code from the app is accepted only once and only for about a minute, and wrong codes count towards the lockout like wrong passwords. An admin can switch two factor sign in off for someone under <b>Users</b>, and on the Pi itself <code>sudo python3 /usr/local/lib/dnspairwatch/dpw_sec.py mfa-off NAME</code> does the same.</p>
<h3>The audit trail</h3>
<p>Each Pi records every sign in, failed sign in and lock, every task with who asked for it and how it ended, every settings, user and certificate change, every backup download and every update. Each entry carries the hash of the one before it, so changing, removing or inserting an entry breaks the chain from that point. <b>Audit trail</b> shows the newest 300 entries with the result of that check, and exports the whole record as CSV or JSON lines for your own archive. Keep regular exports somewhere else: someone with full administrator rights on the Pi could rewrite the whole chain, but not the copies you already hold.</p>
<h3>Forgotten password or locked out</h3>
<p>On the Pi, set a new admin password and lift every lock:</p>
<pre>sudo DPW_PASSWORD='a-new-password' python3 /usr/local/lib/dnspairwatch/dpw_sec.py set-user admin admin
sudo python3 /usr/local/lib/dnspairwatch/dpw_sec.py unlock</pre>
<p>Do the same on the other Pi so both keep the same password.</p>

<h2 id="read">8. Reading the dashboard</h2>
<h3>The top panel</h3>
<p>It says which Pi holds the shared address and therefore serves your network, whether the two Pis have the same blocklists, rules, groups and DNS servers, and when nebula-sync last copied the settings across. A warning appears when both Pis claim the shared address, when neither does, or when their settings have drifted apart.</p>
<h3>The two cards</h3>
<p>Both cards always show the same rows in the same order, even when one Pi has nothing to report for a row, so you can read across. The dot next to the name is green when DNS answers, red when it does not and grey when the Pi cannot be reached or has sent nothing for over 5 minutes.</p>
<table>
  <tr><th>Section</th><th>What you see</th></tr>
  <tr><td>Status</td><td><ul><li>Whether DNS answers, and the last lookup time</li><li>How long the Pi has been running</li><li>When it last sent a reading</li></ul></td></tr>
  <tr><td>Updates</td><td><ul><li>Pi-hole versions and whether an upgrade is waiting</li><li>System packages waiting and whether a restart is needed</li><li>The last task and the maintenance buttons</li></ul></td></tr>
  <tr><td>Temperatures</td><td><ul><li>Processor and SSD temperature</li><li>Whether the Pi is slowing itself down now</li></ul></td></tr>
  <tr><td>Power and cooling</td><td><ul><li>Fan and its speed</li><li>Input voltage and power draw on a Pi 5</li><li>Energy over the last 24 hours and today</li></ul></td></tr>
  <tr><td>Network</td><td><ul><li>Ethernet link speed</li><li>Power source, for example PoE</li></ul></td></tr>
  <tr><td>DNS servers</td><td><ul><li>Where Pi-hole sends its questions</li><li>State of dnscrypt-proxy when installed, with a tick box for each encrypted server it knows, its answer time from your line and the fastest one marked</li></ul></td></tr>
  <tr><td>Blocklists</td><td><ul><li>Number of blocked domains</li><li>Last gravity update and its button</li></ul></td></tr>
  <tr><td>Queries</td><td><ul><li>Queries and the share blocked for the period picked at the top</li><li>Most blocked domains and busiest devices for that period</li><li>Counted live and refreshed every 15 seconds, a number that changes rolls over and lights up</li></ul></td></tr>
  <tr><td>Storage health</td><td><ul><li>SD card writes and card errors</li><li>SSD wear, errors and data written</li></ul></td></tr>
  <tr><td>Backups</td><td><ul><li>Last configuration backup</li><li>Download and back up now</li></ul></td></tr>
  <tr><td>SSD and SD card details</td><td><ul><li>Who made the SSD, its NVMe version, the PCIe link it was built for and the link it is connected at, each with its top data rate, and its firmware version</li><li>Who made the SD card and when, whether it is SDHC or SDXC, its speed classes (Class 10, U3, V30, A2) with the write speed they promise, and the bus mode the Pi runs it at</li></ul></td></tr>
  <tr><td>Hardware</td><td><ul><li>Model, board revision and the factory that made it, processor, memory with its type and speed, boot firmware date, storage and operating system</li><li>Pi-hole parts, whether Pi-hole runs in Docker, and the dashboard version</li></ul></td></tr>
  <tr><td>Peripherals</td><td><ul><li>USB devices with their speed, kind and power draw</li><li>PCIe devices, HAT board, displays and cameras</li><li>Wi-Fi, Bluetooth and network ports with their state</li></ul></td></tr>
</table>
<h3>The charts</h3>
<p>Choose a period at the top right, from 6 hours to a year, or pick your own dates. Periods longer than 8 days show hourly averages, and the highest value in each legend is still the true peak. Move the pointer over a chart to read the exact values.</p>
<ul>
  <li><b>Temperature</b> shows both Pis with the warning and alarm lines.</li>
  <li><b>DNS answering</b> shows a green, red or grey strip per Pi. Grey means no data, usually because the Pi was off or restarting.</li>
  <li><b>Lookup time</b> shows how long each Pi takes to resolve a name it has never seen. Cached names answer far faster.</li>
  <li><b>Public DNS services</b> shows Quad9, Google and Cloudflare tested from your line, once encrypted and once on ordinary port 53. Red marks along the bottom are tests without an answer. When encrypted tests answer and port 53 tests fail, something on your line is blocking ordinary DNS.</li>
</ul>
<h3>Events and the tab icon</h3>
<p>The table at the bottom lists outages, gaps, restarts and failovers in the chosen period. The browser tab shows two dots, one per Pi, in the same colours as the cards, and the tab title shows how many Pis need attention. Safari keeps the plain icon.</p>

<h3>Queries over time and the Pi-hole link</h3>
<p><b>Queries over time</b> shows the queries of both Pis together per hour, or per day for periods longer than a week, with the blocked part in red. Hover over a bar for its numbers. The <b>Pi-hole</b> button in each card's title opens that Pi's own Pi-hole web interface, on the port and protocol Pi-hole itself uses.</p>
<h3>Noisy devices</h3>
<p>Below the cards, <b>Noisy devices in this period</b> lists any device that asks for the same blocked name hundreds of times a day, and any device that looks up every address on your network by name, which is what a network scanner does. Each line says what usually causes it and what to do. Click a device, here or under Busiest devices, to see the names it asked for most and how many were blocked.</p>
<h3>Lists on both Pis</h3>
<p>The top panel compares the blocklists, allow and deny rules, groups, local DNS records and DNS servers of the two Pis. When they differ, <b>show what</b> lists every entry that only one Pi has.</p>

<h2 id="backups">Backups in more than one place</h2>
<p>Each Pi keeps its last 14 configuration backups on its own disk. That copy dies with the disk, so an admin can add up to six more destinations under <b>Backups</b>. Every backup, the nightly one at 03:30 and <b>Back up now</b>, is copied to each destination that is on, and every copy is checked after it arrives. The card shows where the last copy went and when. <b>Test</b> sends a small file, checks it and removes it again. Each destination keeps the newest copies of each Pi, 30 unless you choose otherwise, so both Pis can share one folder.</p>
<table>
  <tr><th>Destination</th><th>How to set it up</th></tr>
  <tr><td>NAS share (SMB)</td><td><ul><li>Make a shared folder on the NAS, for example backup, and a NAS user that may write to it</li><li>Enter the NAS address, the share, a folder inside it, the user and the password</li></ul></td></tr>
  <tr><td>Another machine (rsync over ssh)</td><td><ul><li>Save the destination once, then open Backups again: it shows each Pi's own key</li><li>Add that line to <code>~/.ssh/authorized_keys</code> of the user on that machine, then press Test</li></ul></td></tr>
  <tr><td>Cloud (rclone)</td><td><ul><li>On the Pi: <code>sudo apt install rclone</code>, then <code>sudo rclone config</code> and create a remote</li><li>For SharePoint or OneDrive choose onedrive. The Pi has no browser, so answer No to auto config and run <code>rclone authorize "onedrive"</code> on your Mac, sign in, and paste the result back</li><li>For SharePoint choose the site and its document library when rclone asks</li><li>Enter the remote's name and a folder here. Google Drive, Dropbox, S3, Backblaze and many more work the same way</li></ul></td></tr>
  <tr><td>A folder on this Pi</td><td><ul><li>A USB stick or second disk mounted under /mnt or /media</li><li>Protects against a corrupted file, not against losing the Pi</li></ul></td></tr>
</table>
<p>Tick <b>Encrypt before it leaves the Pi</b> for any destination you do not fully control, such as a cloud service. The copy is then encrypted with AES 256 and your passphrase, and can be opened only with that passphrase:</p>
<pre>openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -in backup.zip.enc -out backup.zip</pre>
<p>Keep the passphrase somewhere other than the Pis. Passwords and passphrases stay on the Pis and show as stars on the page. Every copy, test and failure is written to the audit trail.</p>

<h2 id="proof">Proving resilience</h2>
<h3>Failover drill</h3>
<p>On the Pi that holds the shared address, <b>Failover drill</b> pauses keepalived there and times how long the other Pi takes to answer DNS on the shared address. It waits five seconds to confirm DNS stays up, resumes keepalived, and times the way back. keepalived is always resumed, whatever happens. The card shows the last drill and its times. It needs an operator or admin, and starts only when the other Pi answers DNS. Run it once a month: it turns "it should fail over" into a measured result.</p>
<h3>Availability report</h3>
<p>Under <b>Report</b> an admin picks a month and sees, or downloads as a PDF, the DNS availability of the pair, every outage with its duration, the mean time to recover, every move of the shared address, every failover drill and every maintenance task and change from both audit trails. The service counts as up in a 2 minute slot when at least one Pi answered its DNS check. The report carries a SHA-256 fingerprint of its figures, which is written to the audit trail when the PDF is made, so a copy can be checked later. Both Pis must be reachable and you must be signed in on both for a complete report.</p>
<h3>Monitoring and SIEM</h3>
<p>Each Pi serves Prometheus metrics at <code>/metrics</code>: DNS up, lookup time, temperature, which Pi holds the shared address, queries and blocked queries in the last 24 hours, backup times and copies, nebula-sync, and whether the audit trail is intact. Under <b>Integrations</b> an admin makes a metrics token, which Prometheus then sends as a Bearer token. Without a token, and while the dashboard does not ask everyone to sign in, anyone on your network can read the metrics.</p>
<p>Under <b>Integrations</b> every audit entry can also go by syslog (RFC 5424, UDP or TCP) to Wazuh, Splunk, Graylog or another SIEM. That also keeps a copy of the audit trail outside the Pis, which protects it best.</p>

<h2 id="maint">Maintenance window and settings history</h2>
<h3>Maintenance window</h3>
<p>Under <b>Maintenance</b> an admin picks a day and a time, and which updates run then: system updates, Pi-hole, Docker containers, boot firmware and DNS Pair Watch itself. Each run starts with a configuration backup and ends with a restart when the updates need one. The Pi that does not serve the network goes first. The Pi that serves it starts later, 45 minutes by default, and only when the first finished in good health and answers DNS. Otherwise it skips this window, and an alert says why. A failed step stops that Pi's run. Each card shows how its last window went, and every step is in the audit trail.</p>
<h3>Settings history</h3>
<p>Every saved change in Settings, Alerts, Backups, Maintenance and Integrations keeps a version, the last 60 on each Pi. Under <b>Settings history</b> you see who changed what and when, compare any version with now, and restore it. Restoring first keeps the current settings as a version, so you can always go back. <b>Export the settings</b> downloads them as a file, and <b>Import a file</b> applies such a file to both Pis, which is also the quickest way to set up a new pair the same way. Passwords, tokens and keys never leave the Pis: an exported file has stars in their place, and a restore or import keeps the ones that are set now. Users are not part of it.</p>

<h2 id="alerts">Alerts</h2>
<p>An admin sets alerts under <b>Alerts</b> and saves them to both Pis. Each Pi checks once a minute whether DNS answers on itself and on the other Pi, whether it runs hotter than the alarm line, whether the shared address moved to it, whether nebula-sync failed, and whether its SSD or SD card reports wear or errors. Because each Pi also watches the other, an alert still comes when one Pi is down completely. A problem gets one message, a reminder every few hours while it lasts, and a back to normal message when it ends. A quiet period and an hourly cap stop a bad hour flooding your phone. <b>Send a test</b> checks the channels you saved.</p>
<table>
  <tr><th>Channel</th><th>How to set it up</th></tr>
  <tr><td>ntfy</td><td><ul><li>Install the ntfy app on your phone and subscribe to a topic name that is hard to guess</li><li>Enter the same topic here, the server stays https://ntfy.sh unless you run your own</li></ul></td></tr>
  <tr><td>Telegram</td><td><ul><li>Talk to @BotFather in Telegram, send /newbot and copy the token it gives you</li><li>Send any message to your new bot, then open https://api.telegram.org/bot&lt;token&gt;/getUpdates and copy the chat id</li></ul></td></tr>
  <tr><td>Email</td><td><ul><li>Use any mailbox that allows SMTP, for example Microsoft 365 with smtp.office365.com, port 587 and STARTTLS</li><li>Many providers need an app password instead of your normal one</li></ul></td></tr>
  <tr><td>WhatsApp</td><td><ul><li>Uses CallMeBot, a free gateway for personal use, because WhatsApp itself needs a business account</li><li>Add +34 644 66 32 62 to your contacts and send it the message I allow callmebot to send me messages</li><li>It answers with your API key, enter it here with your number including the country code</li></ul></td></tr>
</table>
<p>Tokens, passwords and keys stay on the Pis, readable only by the dashboard, and the page shows them as stars. Every alert sent, and every failure to send one, is written to the audit trail.</p>

<h2 id="buttons">9. Buttons and their safeguards</h2>
<table>
  <tr><th>Button</th><th>What happens</th><th>Safeguards</th></tr>
  <tr><td>Refresh</td><td>Takes a fresh reading of that Pi.</td><td><ul><li>No sign in needed</li><li>At most once every 15 seconds</li></ul></td></tr>
  <tr><td>Update gravity now</td><td>Downloads the blocklists again. DNS keeps working meanwhile.</td><td><ul><li>Operator or admin</li><li>Not within 5 minutes of the last update</li><li>Not while another task runs on either Pi</li></ul></td></tr>
  <tr><td>Upgrade Pi-hole</td><td>Runs <code>pihole -up</code>. DNS on that Pi stops for a minute or two.</td><td><ul><li>Operator or admin</li><li>Starts only when the other Pi answers DNS</li><li>One Pi at a time</li><li>Checks DNS again afterwards</li></ul></td></tr>
  <tr><td>Check for updates</td><td>Refreshes the package lists, installs nothing.</td><td><ul><li>Operator or admin</li><li>Same checks as above</li></ul></td></tr>
  <tr><td>Install system updates</td><td>Runs a full system upgrade and keeps your configuration files.</td><td><ul><li>Operator or admin</li><li>Starts only when the other Pi answers DNS</li><li>Says when a restart is needed</li></ul></td></tr>
  <tr><td>Update boot firmware</td><td>On a Pi 4 or Pi 5, installs newer boot firmware on the chip on the board, which happens during a restart. Shown only when an update is available.</td><td><ul><li>Operator or admin</li><li>Starts only when the other Pi answers DNS</li><li>Do not cut the power during that restart</li></ul></td></tr>
  <tr><td>Sync now</td><td>Shown on the Pi that runs nebula-sync. Restarts the nebula-sync container, which copies the settings, lists and local DNS records to the other Pi at once instead of waiting for its schedule. The card shows when the last sync worked, where it sends to and how often.</td><td><ul><li>Operator or admin</li><li>Starts only when the other Pi answers DNS</li><li>Waits for nebula-sync to report the sync completed</li><li>Checks that the other Pi answers DNS afterwards</li></ul></td></tr>
  <tr><td>Update containers</td><td>Pulls newer images for every Docker container managed by Docker Compose on that machine, for example nebula-sync or Pi-hole itself, and restarts the ones that changed.</td><td><ul><li>Operator or admin</li><li>Starts only when the other Pi answers DNS</li><li>Checks DNS again afterwards</li></ul></td></tr>
  <tr><td>Update dashboard</td><td>Downloads the latest DNS Pair Watch release from GitHub and installs it on that Pi, keeping settings, users, the audit trail, history and backups. Enabled when a newer release exists.</td><td><ul><li>Operator or admin</li><li>Installs only a release signed with the DNS Pair Watch release key</li><li>DNS is not affected</li></ul></td></tr>
  <tr><td>Proxy servers, Apply</td><td>Changes which of the encrypted servers dnscrypt-proxy may use. Only servers already defined in its configuration can be ticked. dnscrypt-proxy itself sends most questions to the two fastest servers it may use, so a slower one mostly serves as a spare.</td><td><ul><li>Operator or admin</li><li>Starts only when the other Pi answers DNS</li><li>Puts the previous list back if DNS does not answer afterwards</li></ul></td></tr>
  <tr><td>Restart</td><td>Restarts the Pi. It is off the network for about a minute.</td><td><ul><li>Operator or admin</li><li>Starts only when the other Pi answers DNS</li><li>One Pi at a time</li></ul></td></tr>
  <tr><td>Back up now and Download</td><td>Makes a Teleporter backup, or downloads one of the last 14.</td><td><ul><li>Operator or admin</li><li>Backups stay on the Pi, readable only by the dashboard</li></ul></td></tr>
</table>
<p>A Raspberry Pi does not record the year it was made anywhere its software can read, so the Board row shows the revision and the factory instead. The Model row also names the revision.</p>
<p>A Raspberry Pi 5 connects an NVMe SSD at PCIe Gen 2 with one lane, about 500 MB/s, even when the drive itself is built for much more. The SSD details row then shows the connection in orange. Raspberry Pi lets you raise this to Gen 3 with the line <code>dtparam=pciex1_gen=3</code> in <code>/boot/firmware/config.txt</code>, but does not certify it, so not every drive runs reliably that way. For a Pi-hole, Gen 2 is far more than it needs.</p>
<p>DNS Pair Watch does not update SSD firmware. Makers publish it, if at all, through their own programs, usually for Windows.</p>
<h3>Restart</h3>
<p>The Restart button restarts that Pi, as <code>sudo reboot</code> would. It needs an operator or admin, only starts when the other Pi answers DNS, and the card shows how long the Pi took to come back. It cannot help a Pi that has frozen completely, because that Pi no longer runs anything. Only cutting its power helps then, by hand or with a smart plug.</p>
<h3>Terminal</h3>
<p>The Terminal button in each card's title opens your computer's own terminal and connects to that Pi with <code>ssh</code>, using the SSH user from Settings. On a Mac it opens Terminal, and your browser asks the first time whether it may. On Windows it needs a program that handles ssh links, such as Windows Terminal or PuTTY. On a phone you need an SSH app such as Termius. The dashboard never runs a terminal itself, so nobody can reach a shell on your Pis through the web page.</p>
<p>Upgrade one Pi, wait until its card says done, and only then upgrade the other. The page blocks a second task while one is running, so you cannot take both down by accident.</p>

<h2 id="https">10. HTTPS</h2>
<p>Without HTTPS the dashboard and your password travel unencrypted across your home network. That is acceptable on a private network you trust, and HTTPS is better as soon as other people or guest devices share it.</p>
<h3>Switching it on</h3>
<p>Tick <b>Use HTTPS</b> in Settings and save to both Pis. Each Pi then creates its own small certificate authority and signs a certificate for its own addresses and the shared address. The authority may only vouch for addresses in your home networks and for that Pi's own names, so even someone who stole it could not fake any other website. The Pi renews its certificate by itself a month before it runs out, and devices that trust the authority accept the new one without a warning.</p>
<h3>Trusting each Pi once</h3>
<p>Open each Pi once over HTTPS and accept the warning (in Safari <b>Show Details</b> and <b>visit this website</b>, in Chrome or Edge <b>Advanced</b> and <b>Proceed</b>). Then open Settings, where each Pi has a link <b>Download the certificate authority</b>, and trust that file on every device you use. Check that the SHA-256 fingerprint shown next to the link matches the one your device shows.</p>
<table>
  <tr><th>Device</th><th>Steps</th></tr>
  <tr><td>Mac</td><td><ul><li>Double click the downloaded file, Keychain Access opens and adds it to the login keychain</li><li>Double click the new entry DNS Pair Watch CA, open Trust</li><li>Set When using this certificate to Always Trust, close the window and confirm with your password</li><li>Quit the browser completely and open the dashboard again</li></ul></td></tr>
  <tr><td>iPhone or iPad</td><td><ul><li>Open the link in Safari and allow the download</li><li>Settings, General, VPN and Device Management, tap the downloaded profile and install it</li><li>Settings, General, About, Certificate Trust Settings, switch on full trust for DNS Pair Watch CA</li></ul></td></tr>
  <tr><td>Windows</td><td><ul><li>Double click the file, Install Certificate, Current User</li><li>Place it in Trusted Root Certification Authorities</li><li>Restart the browser</li></ul></td></tr>
</table>
<p>Do this for both Pis. After you change a Pi's address, press <b>Make new certificates</b> in Settings. A new address on the same home network keeps the same authority, so nothing needs trusting again.</p>
<h3>Using your own certificate instead</h3>
<p>If you already run your own certificate authority, for example with mkcert, install your files with the installer options <code>DPW_CERT</code> and <code>DPW_KEY</code>, or copy them to <code>/var/lib/dnspairwatch/tls/cert.pem</code> and <code>key.pem</code> owned by <code>nobody</code> and restart the service. Do not press <b>Make new certificates</b> afterwards, because that replaces them with one from the Pi's own authority.</p>
<h3>If HTTPS stops working</h3>
<p>A Pi that cannot load its certificate falls back to plain HTTP, so you can always reach it. To switch HTTPS off by hand, edit <code>/var/lib/dnspairwatch/conf/config.json</code>, set <code>"https": false</code> and restart the service.</p>

<h2 id="app">11. Opening it as an app</h2>
<p>Browsers do not let a web page install itself, so this takes one step from you. Afterwards the dashboard opens in its own window with its own icon, without tabs or an address bar.</p>
<table>
  <tr><th>Where</th><th>How</th></tr>
  <tr><td>Mac, Safari</td><td>Open the dashboard, then <b>File</b> and <b>Add to Dock</b>. It needs macOS Sonoma or later. The app then sits in the Dock and in the Applications folder of your home folder.</td></tr>
  <tr><td>Chrome</td><td>Menu, <b>Cast, save and share</b>, <b>Create shortcut</b>, and tick <b>Open as window</b>. Chrome adds it to the desktop or the Applications folder.</td></tr>
  <tr><td>Edge</td><td>Menu, <b>Apps</b>, <b>Install this site as an app</b>.</td></tr>
  <tr><td>iPhone and iPad</td><td>Safari, <b>Share</b>, <b>Add to Home Screen</b>.</td></tr>
  <tr><td>Android</td><td>Chrome menu, <b>Add to Home screen</b>.</td></tr>
</table>
<p>Use the shared address in the app if you have one, so the app opens whichever Pi is serving. Browsers may refuse to install a page over HTTPS while its certificate is not trusted, in which case use HTTP for the app or your own trusted certificate.</p>

<h2 id="remote">12. Seeing it away from home</h2>
<p>Never open port 8099 on your router to the internet. The dashboard is built for a private network and would then be exposed to anyone.</p>
<p>Use a private network link instead. Tailscale works well: install it on one Pi, advertise your home network as a subnet route, approve the route in the Tailscale admin page, and install Tailscale on your laptop or phone. The dashboard then opens on the same home addresses from anywhere. A WireGuard VPN on your router does the same.</p>

<h2 id="data">13. Your data</h2>
<ul>
  <li>Everything stays on the two Pis, in <code>/var/lib/dnspairwatch</code>. Nothing is sent to the author or any other service.</li>
  <li>Readings are kept for about 13 months, which takes less than 20 MB per Pi.</li>
  <li>The query counts, the most blocked domains and the busiest devices are read from Pi-hole's own database without changing it. The dashboard's web service may read that one file and nothing else in the Pi-hole folder.</li>
  <li>The only traffic the Pis create outside your network is a test lookup of a random name every 2 minutes and the tests of Quad9, Google and Cloudflare every 5 minutes. They contact GitHub only when you press Update dashboard, and the update buttons fetch packages, images and firmware from their usual sources.</li>
  <li>Your browser asks GitHub once per page load whether a newer DNS Pair Watch release exists. Nothing about you or your Pis is sent, only the ordinary request any visitor to GitHub makes.</li>
  <li>Configuration backups contain your Pi-hole settings and are readable only by the dashboard and the administrator.</li>
</ul>

<h2 id="trouble">14. Troubleshooting</h2>
<h3>A card says it cannot reach a Pi</h3>
<p>Check that the Pi is on and that its address in Settings is right. Over HTTPS, open the link on the card and accept the certificate. On the Pi, <code>systemctl status dnspairwatch-web</code> shows whether the dashboard runs.</p>
<h3>A card says not set up</h3>
<p>That Pi has no address yet. Add it in Settings and save to both Pis.</p>
<h3>The two Pis show different settings or a different version</h3>
<p>Run the same installer on both Pis, then save the settings to both from one page.</p>
<h3>Readings are old or missing</h3>
<p>The sampler runs from cron. <code>sudo /usr/local/bin/dnspairwatch-collect</code> takes a reading by hand and shows any error.</p>
<h3>Chrome does not open the dashboard</h3>
<p>Type the address in full, starting with <code>https://</code>. With HTTPS switched on the Pis no longer answer plain HTTP, and Chrome tries plain HTTP for a bare address such as 192.168.1.10.</p>
<h3>Safari still says Not Secure with a trusted certificate</h3>
<p>Safari keeps the decision you made at the earlier warning until it restarts. Restart the computer and open the <code>https://</code> address again.</p>
<h3>The tab icon does not appear in Safari</h3>
<p>Safari keeps icons in its own cache. Quit Safari, delete the folder <code>~/Library/Safari/Favicon Cache</code> and open Safari again.</p>

<h2 id="update">15. Updating and removing</h2>
<p>To update, press <b>Update dashboard</b> on each card when the Dashboard version row says a new version is out, or run the new <code>install.sh</code> on each Pi, one after the other. Your settings, users, audit trail, history and backups stay. The dashboard version row in the Hardware section shows when a Pi runs an older version than the page.</p>
<h3>Signed releases</h3>
<p>Every release carries a signature, <code>install.sh.sig</code>, made with the DNS Pair Watch release key. Each installed Pi keeps the public half of that key, and <b>Update dashboard</b> installs a download only when its signature matches. Someone who took over the download or the repository still could not get their own code onto your Pis this way. To check a downloaded installer by hand before the first install:</p>
<pre>echo 'dpw-release namespaces="dpw-release" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICSRm37IbHMNzboOloPXCrnoA+6EruNUqrazcMBeDTli' > allowed_signers
ssh-keygen -Y verify -f allowed_signers -I dpw-release -n dpw-release -s install.sh.sig &lt; install.sh</pre>
<p>It must answer Good "dpw-release" signature. The key fingerprint is <code>SHA256:qLHP0tzHUo9A3j5nvlLgevMJFpdRrHdGDVdZV3z0D3s</code>.</p>
<p>To remove it, run <code>sudo bash install.sh --uninstall</code>. It stops and removes the services and the programs. Your history and backups stay in <code>/var/lib/dnspairwatch</code> until you delete that folder yourself.</p>
<p>Version 15 replaces the earlier dashboard called Pi-hole watch. The installer moves its history, PIN and backups across automatically, and version 23 turns that PIN into the password of the user admin.</p>

<h2 id="licence">16. Licence and support</h2>
<p>DNS Pair Watch is © 2026 John Zeppos and released under the MIT licence. You may use, copy, change and share it, also commercially, as long as the copyright notice and the licence stay with it. It comes without any warranty. It was written with AI assistance under the design and direction of John Zeppos.</p>
<p>Pi-hole is a registered trademark of Pi-hole LLC. This project is not affiliated with or endorsed by Pi-hole LLC. If DNS Pair Watch is useful to you, consider supporting Pi-hole itself too.</p>
<p>Questions, ideas and bug reports are welcome on the <a href="https://github.com/JZep2025/DNS-Pair-Watch" target="_blank" rel="noopener">project page on GitHub</a>. If DNS Pair Watch is useful to you, you can support its further work at <a href="https://buymeacoffee.com/jzeppos" target="_blank" rel="noopener">buymeacoffee.com/jzeppos</a>.</p>

<div class="foot" id="foot">DNS Pair Watch for Pi-hole · © 2026 John Zeppos · MIT licence</div>
</main>
<script>
(function () {
  let t = "system";
  try { t = localStorage.getItem("dpw-theme") || "system"; } catch (e) {}
  if (t !== "system") document.documentElement.setAttribute("data-theme", t);
  fetch("version.json", { cache: "no-store" }).then(r => r.json()).then(v => {
    document.getElementById("ver").textContent = `Help and user guide for version ${v.version}`;
  }).catch(() => {});
})();
</script>
</body>
</html>
DPW_WWW
cat > "$D/www/i18n.js" <<'DPW_WWW'
// DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos. MIT licence.
// Made by i18n/build_i18n.py from i18n/strings.py, edit those and run build.py.
const I18N_DATA = {
"de": {
", with the metrics token as a Bearer token.": ", mit dem Metrik-Token als Bearer-Token.",
"A Pi runs hotter than the alarm line": "Ein Pi ist heisser als die Alarmlinie",
"A day": "Pro Tag",
"Access token, if your topic needs one": "Zugriffstoken, falls Ihr Thema eines braucht",
"Add": "Hinzufügen",
"Add or change": "Hinzufügen oder ändern",
"Address on your network": "Adresse in Ihrem Netzwerk",
"Administration": "Verwaltung",
"Alarm line on the chart": "Alarmlinie im Diagramm",
"Alerts": "Warnungen",
"An HTTPS certificate runs out within three weeks": "Ein HTTPS-Zertifikat läuft innert drei Wochen ab",
"Another machine": "Anderer Rechner",
"Anyone on your network can read it until you make a token": "Jeder in Ihrem Netzwerk kann sie lesen, bis Sie ein Token erstellen",
"Apple usage reporting": "Apple-Nutzungsberichte",
"Apply": "Anwenden",
"Apply the settings from {0} to both Pis? Each Pi keeps its current settings as a version first.": "Die Einstellungen aus {0} auf beide Pis anwenden? Jeder Pi behält zuerst seine aktuellen Einstellungen als Version.",
"At least {0} characters. It changes on both Pis, then you sign in again.": "Mindestens {0} Zeichen. Es ändert sich auf beiden Pis, danach melden Sie sich neu an.",
"At most this many messages an hour": "Höchstens so viele Nachrichten pro Stunde",
"Audit trail": "Prüfprotokoll",
"Audit trails": "Prüfprotokolle",
"Availability report": "Verfügbarkeitsbericht",
"Back up now": "Jetzt sichern",
"Backup destination test": "Test des Sicherungsziels",
"Backup destinations": "Sicherungsziele",
"Backups": "Sicherungen",
"Blocked": "Gesperrt",
"Blocklists": "Blocklisten",
"Bluetooth": "Bluetooth",
"Board": "Platine",
"Boot firmware": "Boot-Firmware",
"Boot firmware update": "Boot-Firmware-Update",
"Boot firmware, restarts the Pi when there is one": "Boot-Firmware, startet den Pi neu, falls vorhanden",
"Bot token, from @BotFather": "Bot-Token, von @BotFather",
"Busiest devices": "Aktivste Geräte",
"By": "Von",
"CallMeBot API key": "CallMeBot-API-Schlüssel",
"Cameras": "Kameras",
"Cancel": "Abbrechen",
"Cannot reach {0}.": "{0} ist nicht erreichbar.",
"Cannot read the history.": "Verlauf nicht lesbar.",
"Cannot read the users, sign in as admin.": "Benutzer nicht lesbar, melden Sie sich als admin an.",
"Chain broken at entry {0}": "Kette unterbrochen bei Eintrag {0}",
"Chain intact": "Kette intakt",
"Change password": "Passwort ändern",
"Chat id": "Chat-ID",
"Check for system updates on {0}?": "Auf {0} nach Systemupdates suchen?",
"Check for updates": "Nach Updates suchen",
"Close": "Schliessen",
"Cloud": "Cloud",
"Code from your authenticator app": "Code aus Ihrer Authenticator-App",
"Colour theme": "Farbschema",
"Compare with now": "Mit jetzt vergleichen",
"Configuration backup": "Konfigurationssicherung",
"Connection": "Verbindung",
"Container update": "Container-Update",
"Copies elsewhere": "Kopien anderswo",
"Copy these now, they are shown only once:": "Kopieren Sie diese jetzt, sie werden nur einmal angezeigt:",
"Could not read the alert settings.": "Warnungseinstellungen nicht lesbar.",
"Counted": "Gezählt",
"Current password": "Aktuelles Passwort",
"DNS": "DNS",
"DNS Pair Watch for Pi-hole, version {0}, released {1}": "DNS Pair Watch für Pi-hole, Version {0}, veröffentlicht am {1}",
"DNS Pair Watch itself, signed releases only": "DNS Pair Watch selbst, nur signierte Versionen",
"DNS answered": "DNS beantwortet",
"DNS answering": "DNS-Antworten",
"DNS availability": "DNS-Verfügbarkeit",
"DNS availability of the pair, outages and the time to recover, failovers, failover drills and every maintenance task, with a fingerprint written to the audit trail. Both Pis must be reachable for a complete report.": "DNS-Verfügbarkeit des Paars, Ausfälle und Wiederherstellungszeit, Failovers, Failover-Übungen und jede Wartungsaufgabe, mit einem Fingerabdruck im Prüfprotokoll. Für einen vollständigen Bericht müssen beide Pis erreichbar sein.",
"DNS not answering": "DNS antwortet nicht",
"DNS servers": "DNS-Server",
"DNS stops answering on a Pi": "DNS antwortet auf einem Pi nicht mehr",
"Dark": "Dunkel",
"Dashboard": "Übersicht",
"Dashboard update": "Dashboard-Update",
"Dashboard version": "Dashboard-Version",
"Day": "Tag",
"Detail": "Detail",
"Device": "Gerät",
"Device {0}": "Gerät {0}",
"Displays": "Bildschirme",
"Docker containers": "Docker-Container",
"Domains blocked": "Gesperrte Domains",
"Download": "Herunterladen",
"Download PDF": "PDF herunterladen",
"Download refused.": "Download abgelehnt.",
"Download the certificate authority of {0}": "Zertifizierungsstelle von {0} herunterladen",
"Downtime": "Ausfallzeit",
"Duration": "Dauer",
"Each Pi has its own certificate authority, which may only vouch for addresses on your home network. Download it from each Pi with the link above and trust it once on each Mac, iPhone or PC, and the browser never warns again, renewals included. The Help page shows the steps. Changing the port or HTTPS restarts the dashboard on the Pis you save to, and this page then moves to the new address.": "Jeder Pi hat eine eigene Zertifizierungsstelle, die nur für Adressen in Ihrem Heimnetz bürgen darf. Laden Sie sie über den Link oben von jedem Pi herunter und vertrauen Sie ihr einmal auf jedem Mac, iPhone oder PC, dann warnt der Browser nie wieder, auch nach Erneuerungen nicht. Die Hilfe zeigt die Schritte. Ein neuer Port oder HTTPS startet das Dashboard auf den gespeicherten Pis neu, und diese Seite wechselt zur neuen Adresse.",
"Each Pi watches itself and the other one, so an alert still comes when one Pi is down. Every problem gets a back to normal message. Secrets stay on the Pis and show as stars here.": "Jeder Pi überwacht sich und den anderen, so kommt auch eine Warnung, wenn ein Pi ausfällt. Jedes Problem erhält eine Entwarnung. Geheimnisse bleiben auf den Pis und erscheinen hier als Sterne.",
"Each one signs you in once in place of a code, if you lose your phone. They are shown only now.": "Jeder meldet Sie einmal statt eines Codes an, falls Sie Ihr Telefon verlieren. Sie werden nur jetzt angezeigt.",
"Edit": "Bearbeiten",
"Email": "E-Mail",
"Encrypt before it leaves the Pi": "Verschlüsseln, bevor es den Pi verlässt",
"Encrypted proxy": "Verschlüsselter Proxy",
"Energy last {0} h": "Energie letzte {0} h",
"Energy today": "Energie heute",
"Enter the code from your authenticator app": "Geben Sie den Code aus Ihrer Authenticator-App ein",
"Ethernet link": "Ethernet-Verbindung",
"Event": "Ereignis",
"Every configuration backup, the nightly one at {0} and Back up now, is copied to each destination that is on, and every copy is checked after it arrives. Use at least one destination that is not this Pi's own disk.": "Jede Konfigurationssicherung, die nächtliche um {0} und Jetzt sichern, wird an jedes eingeschaltete Ziel kopiert, und jede Kopie wird nach dem Eintreffen geprüft. Nutzen Sie mindestens ein Ziel, das nicht die eigene Platte dieses Pi ist.",
"Every saved change keeps a version, the last {0} on each Pi. Secrets never leave the Pi: an exported file has stars instead, and a restore or import keeps the secrets that are set now. Users are not part of it.": "Jede gespeicherte Änderung behält eine Version, die letzten {0} auf jedem Pi. Geheimnisse verlassen den Pi nie: Eine exportierte Datei enthält stattdessen Sterne, und Wiederherstellen oder Importieren behält die aktuell gesetzten Geheimnisse. Benutzer gehören nicht dazu.",
"Everyone must sign in before seeing the dashboard": "Jeder muss sich anmelden, bevor er das Dashboard sieht",
"Everything from that entry on cannot be trusted.": "Ab diesem Eintrag ist nichts mehr vertrauenswürdig.",
"Export CSV": "CSV exportieren",
"Export JSON lines": "JSON-Zeilen exportieren",
"Export the settings": "Einstellungen exportieren",
"Failover": "Failover",
"Failover drill": "Failover-Übung",
"Failover drills": "Failover-Übungen",
"Failovers": "Failovers",
"Fan": "Lüfter",
"First Pi": "Erster Pi",
"Folder in the cloud": "Ordner in der Cloud",
"Folder in the share": "Ordner in der Freigabe",
"Folder on that machine": "Ordner auf diesem Rechner",
"Folder on this Pi": "Ordner auf diesem Pi",
"Folder on this Pi, under /mnt, /media, /srv, /home or /var/backups": "Ordner auf diesem Pi, unter /mnt, /media, /srv, /home oder /var/backups",
"For rsync, add this line to": "Für rsync fügen Sie diese Zeile hinzu zu",
"Free for personal use. Send \"I allow callmebot to send me messages\" to the CallMeBot number on WhatsApp first, it answers with your API key. The Help page has the steps.": "Kostenlos für den privaten Gebrauch. Senden Sie zuerst \"I allow callmebot to send me messages\" an die CallMeBot-Nummer auf WhatsApp, sie antwortet mit Ihrem API-Schlüssel. Die Hilfe zeigt die Schritte.",
"Friday": "Freitag",
"From": "Von",
"Gravity status": "Gravity-Status",
"Gravity was updated less than 5 minutes ago": "Gravity wurde vor weniger als 5 Minuten aktualisiert",
"HAT board": "HAT-Platine",
"Hardware": "Hardware",
"Help": "Hilfe",
"Import a file": "Datei importieren",
"Input voltage": "Eingangsspannung",
"Install all system updates on {0} now?": "Alle Systemupdates auf {0} jetzt installieren?",
"Install system updates": "Systemupdates installieren",
"Integrations": "Integrationen",
"It is also copied to every backup destination that is on.": "Sie wird auch an jedes eingeschaltete Sicherungsziel kopiert.",
"It is off the network for about a minute while {0} answers DNS. It only restarts if {1} is answering DNS. Restart the other Pi only after this one is back.": "Er ist etwa eine Minute offline, während {0} DNS beantwortet. Er startet nur neu, wenn {1} DNS beantwortet. Starten Sie den anderen Pi erst neu, wenn dieser wieder da ist.",
"It pulls newer images for every container managed by Docker Compose and restarts the ones that changed. If Pi-hole runs in a container, its DNS stops for a moment while {0} answers. It only starts if {1} is answering DNS.": "Es lädt neuere Images für jeden von Docker Compose verwalteten Container und startet geänderte neu. Läuft Pi-hole in einem Container, stoppt sein DNS kurz, während {0} antwortet. Es startet nur, wenn {1} DNS beantwortet.",
"It restarts the nebula-sync container, which copies the settings, lists and local DNS records from {0} to {1} at once instead of waiting for its schedule. Pi-hole on {2} may pause for a few seconds while the copy is applied. It only starts if {3} is answering DNS.": "Es startet den nebula-sync-Container neu, der Einstellungen, Listen und lokale DNS-Einträge sofort von {0} nach {1} kopiert, statt auf seinen Zeitplan zu warten. Pi-hole auf {2} kann dabei einige Sekunden pausieren. Es startet nur, wenn {3} DNS beantwortet.",
"It restarts the proxy, which takes a few seconds, and checks that DNS answers. If it does not, the previous servers are put back. It only starts if {0} is answering DNS.": "Es startet den Proxy neu, was einige Sekunden dauert, und prüft, ob DNS antwortet. Falls nicht, werden die vorherigen Server wiederhergestellt. Es startet nur, wenn {0} DNS beantwortet.",
"It writes the new firmware during a restart, so {0} is off the network for about a minute while {1} answers DNS. Do not cut its power during that restart. It only starts if {2} is answering DNS.": "Die neue Firmware wird bei einem Neustart geschrieben, {0} ist also etwa eine Minute offline, während {1} DNS beantwortet. Unterbrechen Sie dabei nicht den Strom. Es startet nur, wenn {2} DNS beantwortet.",
"Its DNS stops for a minute or two while {0} answers. It only starts if {1} is answering DNS. Upgrade the other Pi only after this one shows done.": "Sein DNS stoppt für ein bis zwei Minuten, während {0} antwortet. Es startet nur, wenn {1} DNS beantwortet. Aktualisieren Sie den anderen Pi erst, wenn dieser erledigt zeigt.",
"Keep the newest, per Pi": "Die neuesten behalten, pro Pi",
"Keep these recovery codes somewhere safe.": "Bewahren Sie diese Wiederherstellungscodes sicher auf.",
"Keeps asking for": "Fragt immer wieder nach",
"Key": "Schlüssel",
"Language": "Sprache",
"Last changed": "Zuletzt geändert",
"Last configuration backup": "Letzte Konfigurationssicherung",
"Last gravity update": "Letzte Gravity-Aktualisierung",
"Last lookup time": "Letzte Abfragezeit",
"Last sample": "Letzte Messung",
"Last task": "Letzte Aufgabe",
"Let the encrypted proxy on {0} use only {1}?": "Den verschlüsselten Proxy auf {0} nur {1} nutzen lassen?",
"Light": "Hell",
"Lists on both Pis": "Listen auf beiden Pis",
"Loading…": "Lädt…",
"Locked after wrong passwords:": "Gesperrt nach falschen Passwörtern:",
"Long periods show hourly averages. The highest value in the legend is the true peak.": "Lange Zeiträume zeigen Stundenmittel. Der höchste Wert in der Legende ist der echte Spitzenwert.",
"Looking…": "Suche…",
"Lookup time for a new name, {0} (ms)": "Abfragezeit für einen neuen Namen, {0} (ms)",
"Machine": "Rechner",
"Maintenance": "Wartung",
"Maintenance and changes": "Wartung und Änderungen",
"Maintenance window": "Wartungsfenster",
"Make a configuration backup of {0} now?": "Jetzt eine Konfigurationssicherung von {0} erstellen?",
"Make a new certificate on the ticked Pis? Do this after their addresses change. A certificate you installed yourself is replaced, and your browser will ask you once again to accept each Pi.": "Ein neues Zertifikat auf den gewählten Pis erstellen? Tun Sie das nach einer Adressänderung. Ein selbst installiertes Zertifikat wird ersetzt, und Ihr Browser fragt erneut, ob er jedem Pi vertrauen soll.",
"Make a new metrics token": "Neues Metrik-Token erstellen",
"Make a new metrics token on both Pis? A token made earlier stops working.": "Auf beiden Pis ein neues Metrik-Token erstellen? Ein früheres Token funktioniert dann nicht mehr.",
"Make new certificates": "Neue Zertifikate erstellen",
"Measured": "Gemessen",
"Memory": "Arbeitsspeicher",
"Memory type and speed": "Speichertyp und Takt",
"Menu": "Menü",
"Model": "Modell",
"Monday": "Montag",
"Month": "Monat",
"My account": "Mein Konto",
"NAS address": "NAS-Adresse",
"NAS password": "NAS-Passwort",
"NAS share": "NAS-Freigabe",
"NAS share (SMB)": "NAS-Freigabe (SMB)",
"NAS user": "NAS-Benutzer",
"NOT answering": "antwortet NICHT",
"Name": "Name",
"Name it asks for": "Angefragter Name",
"Network": "Netzwerk",
"Network ports": "Netzwerkanschlüsse",
"New password": "Neues Passwort",
"New password again": "Neues Passwort wiederholen",
"No answer from the Pis.": "Keine Antwort von den Pis.",
"No channel is switched on and saved yet.": "Noch kein Kanal eingeschaltet und gespeichert.",
"No data in this period.": "Keine Daten in diesem Zeitraum.",
"No destinations yet. Add one below.": "Noch keine Ziele. Fügen Sie unten eines hinzu.",
"No device keeps hammering a blocked name in this period.": "Kein Gerät fragt in diesem Zeitraum ständig nach einem gesperrten Namen.",
"No differences.": "Keine Unterschiede.",
"No outages or restarts in this period.": "Keine Ausfälle oder Neustarts in diesem Zeitraum.",
"No query counts for this period.": "Keine Abfragezahlen für diesen Zeitraum.",
"No saved versions yet. The next change in Settings, Alerts, Backups, Maintenance or Integrations makes the first.": "Noch keine gespeicherten Versionen. Die nächste Änderung in Einstellungen, Warnungen, Sicherungen, Wartung oder Integrationen erstellt die erste.",
"No tests in this period yet.": "Noch keine Tests in diesem Zeitraum.",
"Noisy devices in this period": "Laute Geräte in diesem Zeitraum",
"Not affiliated with or endorsed by Pi-hole LLC. Pi-hole is a registered trademark of Pi-hole LLC.": "Nicht mit Pi-hole LLC verbunden oder von ihr unterstützt. Pi-hole ist eine eingetragene Marke von Pi-hole LLC.",
"OS": "Betriebssystem",
"Off. Add a code from Microsoft Authenticator, or any authenticator app, to your password.": "Aus. Ergänzen Sie Ihr Passwort um einen Code aus Microsoft Authenticator oder einer anderen Authenticator-App.",
"On": "Ein",
"On.": "Ein.",
"Open Microsoft Authenticator, choose Add account, Other account, and scan this code. Or choose Enter code manually and type the key below it.": "Öffnen Sie Microsoft Authenticator, wählen Sie Konto hinzufügen, Anderes Konto, und scannen Sie diesen Code. Oder wählen Sie Code manuell eingeben und tippen Sie den Schlüssel darunter ein.",
"Opens the Pi-hole web interface of {0}": "Öffnet die Pi-hole-Weboberfläche von {0}",
"Opens your computer's own terminal with ssh {0}": "Öffnet das Terminal Ihres Computers mit ssh {0}",
"Outages and restarts in this period": "Ausfälle und Neustarts in diesem Zeitraum",
"Outages, restarts and failovers in this period": "Ausfälle, Neustarts und Failovers in diesem Zeitraum",
"Outages, restarts and failovers in this period ({0}, DNS down {1} in total)": "Ausfälle, Neustarts und Failovers in diesem Zeitraum ({0}, DNS insgesamt {1} ausgefallen)",
"PCIe devices": "PCIe-Geräte",
"Passphrase, at least {0} characters, keep it somewhere safe": "Passphrase, mindestens {0} Zeichen, sicher aufbewahren",
"Password": "Passwort",
"Password, empty keeps the current one": "Passwort, leer lässt das aktuelle",
"Password, to switch it off": "Passwort, zum Ausschalten",
"Peripherals": "Peripheriegeräte",
"Pi": "Pi",
"Pi-hole": "Pi-hole",
"Pi-hole forwards to": "Pi-hole leitet weiter an",
"Pi-hole keeps queries since {0}, so the count starts there": "Pi-hole speichert Abfragen seit {0}, daher beginnt die Zählung dort",
"Pi-hole runs in Docker, update it by pulling a new image": "Pi-hole läuft in Docker, Aktualisierung durch Laden eines neuen Images",
"Pi-hole sync": "Pi-hole-Synchronisierung",
"Pi-hole upgrade": "Pi-hole-Upgrade",
"Pi-hole versions": "Pi-hole-Versionen",
"Port": "Port",
"Power and cooling": "Strom und Kühlung",
"Power draw now": "Leistung jetzt",
"Power source": "Stromquelle",
"Processor": "Prozessor",
"Protocol": "Protokoll",
"Proxy servers": "Proxy-Server",
"Proxy servers change": "Änderung der Proxy-Server",
"Public DNS services seen from your line, encrypted (what the Pis use)": "Öffentliche DNS-Dienste von Ihrer Leitung aus, verschlüsselt (was die Pis nutzen)",
"Public DNS services seen from your line, ordinary DNS on port {0} (for comparison)": "Öffentliche DNS-Dienste von Ihrer Leitung aus, normales DNS auf Port {0} (zum Vergleich)",
"QR code for your authenticator app": "QR-Code für Ihre Authenticator-App",
"Queries": "Abfragen",
"Queries over time": "Abfragen im Zeitverlauf",
"Queries, {0}": "Abfragen, {0}",
"Quiet period between alerts of the same kind, minutes": "Ruhezeit zwischen Warnungen gleicher Art, Minuten",
"Reading the settings of both Pis…": "Lese die Einstellungen beider Pis…",
"Reading…": "Lese…",
"Receiver, for example Wazuh, Splunk or Graylog": "Empfänger, zum Beispiel Wazuh, Splunk oder Graylog",
"Red marks along the bottom are tests that got no answer. Encrypted answering while ordinary DNS fails means something on the line is blocking DNS, not that the service is down.": "Rote Markierungen unten sind Tests ohne Antwort. Antwortet das verschlüsselte, während normales DNS ausfällt, sperrt etwas auf der Leitung DNS, der Dienst ist nicht ausgefallen.",
"Refresh": "Aktualisieren",
"Refreshing…": "Aktualisiere…",
"Refused.": "Abgelehnt.",
"Remind about a problem that lasts, every so many hours": "An ein anhaltendes Problem erinnern, alle so viele Stunden",
"Remove": "Entfernen",
"Remove the user {0} from both Pis?": "Den Benutzer {0} von beiden Pis entfernen?",
"Report": "Bericht",
"Reset": "Zurücksetzen",
"Restart": "Neu starten",
"Restart when the updates need it": "Neu starten, wenn die Updates es brauchen",
"Restart {0} now?": "{0} jetzt neu starten?",
"Restore": "Wiederherstellen",
"Restore the same on the other Pi, or import an exported file there, so both stay alike.": "Stellen Sie dasselbe auf dem anderen Pi wieder her oder importieren Sie dort eine exportierte Datei, damit beide gleich bleiben.",
"Restore the settings saved then on {0}? The current settings are kept as a version first, so you can go back.": "Die damals gespeicherten Einstellungen auf {0} wiederherstellen? Die aktuellen werden zuerst als Version behalten, Sie können also zurück.",
"Restored {0} on {1}.": "{0} auf {1} wiederhergestellt.",
"Result": "Ergebnis",
"Role": "Rolle",
"Role, shown in short labels": "Rolle, in kurzen Beschriftungen gezeigt",
"Run a failover drill on {0} now?": "Jetzt eine Failover-Übung auf {0} durchführen?",
"SD card": "SD-Karte",
"SD card condition": "Zustand SD-Karte",
"SD card details": "Details SD-Karte",
"SD card writes": "Schreibvorgänge SD-Karte",
"SMTP server": "SMTP-Server",
"SSD": "SSD",
"SSD details": "SSD-Details",
"SSD errors": "SSD-Fehler",
"SSD wear": "SSD-Verschleiss",
"SSD writes": "SSD-Schreibvorgänge",
"SSH user, for the Terminal button": "SSH-Benutzer, für die Schaltfläche Terminal",
"Saturday": "Samstag",
"Save": "Speichern",
"Save settings": "Einstellungen speichern",
"Save to": "Speichern auf",
"Save to both Pis": "Auf beiden Pis speichern",
"Saved": "Gespeichert",
"Saved on both Pis, so the same users work everywhere. Viewers see the dashboard, operators also run tasks, admins also change settings and users and read the audit trail. Five wrong passwords lock a user for 15 minutes.": "Auf beiden Pis gespeichert, damit dieselben Benutzer überall gelten. Betrachter sehen das Dashboard, Bediener führen zusätzlich Aufgaben aus, admins ändern zusätzlich Einstellungen und Benutzer und lesen das Prüfprotokoll. Fünf falsche Passwörter sperren einen Benutzer für 15 Minuten.",
"Saving needs an admin. Save to both Pis so they show the same dashboard.": "Speichern braucht einen admin. Speichern Sie auf beiden Pis, damit sie dasselbe Dashboard zeigen.",
"Saving…": "Speichere…",
"Scrape": "Abrufen",
"Second Pi": "Zweiter Pi",
"Security": "Sicherheit",
"Send a test": "Test senden",
"Send alerts": "Warnungen senden",
"Send every audit entry by syslog (RFC {0})": "Jeden Protokolleintrag per Syslog senden (RFC {0})",
"Sending a test from {0}…": "Sende einen Test von {0}…",
"Server": "Server",
"Serving the network": "Bedient das Netzwerk",
"Set up two factor sign in": "Zwei-Faktor-Anmeldung einrichten",
"Setting": "Einstellung",
"Settings": "Einstellungen",
"Settings history": "Einstellungsverlauf",
"Settings on both Pis": "Einstellungen auf beiden Pis",
"Share": "Freigabe",
"Shared address (keepalived), leave empty if you do not use one": "Gemeinsame Adresse (keepalived), leer lassen, wenn Sie keine nutzen",
"Show": "Zeigen",
"Sign in": "Anmelden",
"Sign in as admin first.": "Melden Sie sich zuerst als admin an.",
"Sign in as admin to make new certificates.": "Melden Sie sich als admin an, um neue Zertifikate zu erstellen.",
"Sign in as admin to save the settings.": "Melden Sie sich als admin an, um die Einstellungen zu speichern.",
"Sign in to continue on {0}.": "Melden Sie sich an, um auf {0} fortzufahren.",
"Sign out": "Abmelden",
"Signed in as": "Angemeldet als",
"Signing in asks for the code from your authenticator app.": "Bei der Anmeldung wird der Code aus Ihrer Authenticator-App abgefragt.",
"Signing in…": "Anmeldung…",
"Signs you in on both Pis for 12 hours.": "Meldet Sie für 12 Stunden auf beiden Pis an.",
"Signs you in on both Pis for {0} hours.": "Meldet Sie für {0} Stunden auf beiden Pis an.",
"Signs you in on both Pis for {0} hours. After the update from the shared PIN, sign in as admin with the old PIN and choose a password.": "Meldet Sie für {0} Stunden auf beiden Pis an. Nach dem Update von der gemeinsamen PIN melden Sie sich als admin mit der alten PIN an und wählen ein Passwort.",
"Start, local time of the Pis": "Beginn, Ortszeit der Pis",
"Status": "Status",
"Storage health": "Speicherzustand",
"Sunday": "Sonntag",
"Switch off": "Ausschalten",
"Switch off two factor sign in for {0} on both Pis? Do this when they lost their phone and their recovery codes. They can set it up again after signing in.": "Zwei-Faktor-Anmeldung für {0} auf beiden Pis ausschalten? Tun Sie das, wenn Telefon und Wiederherstellungscodes verloren sind. Nach der Anmeldung lässt sie sich neu einrichten.",
"Switch on": "Einschalten",
"Sync now": "Jetzt synchronisieren",
"Sync tool (nebula-sync)": "Synchronisierung (nebula-sync)",
"Sync with nebula-sync": "Synchronisierung mit nebula-sync",
"Sync {0} to its replicas with nebula-sync now?": "{0} jetzt mit nebula-sync auf seine Replikate synchronisieren?",
"Syslog to a SIEM": "Syslog an ein SIEM",
"System": "System",
"System disk used": "Systemplatte belegt",
"System packages": "Systempakete",
"System update": "Systemupdate",
"System updates": "Systemupdates",
"Temperature": "Temperatur",
"Temperatures": "Temperaturen",
"Temperatures (°C)": "Temperaturen (°C)",
"Terminal": "Terminal",
"Test from {0}": "Test von {0}",
"Test the backup destination {0} from {1}?\n\nA small test file is copied there, checked and removed again.": "Das Sicherungsziel {0} von {1} aus testen?\n\nEine kleine Testdatei wird dorthin kopiert, geprüft und wieder entfernt.",
"That code is not right, wait for the next one": "Dieser Code stimmt nicht, warten Sie auf den nächsten",
"That file is not a settings file.": "Diese Datei ist keine Einstellungsdatei.",
"That version compared with now": "Diese Version verglichen mit jetzt",
"The Help page shows how to set up a NAS share, rsync and a cloud remote such as SharePoint.": "Die Hilfe zeigt, wie man eine NAS-Freigabe, rsync und ein Cloud-Ziel wie SharePoint einrichtet.",
"The Pi refused the request.": "Der Pi hat die Anfrage abgelehnt.",
"The Pi that does not serve the network goes first. The other starts later and only if the first finished in good health and answers DNS, otherwise it skips this window and an alert says why. Every task keeps the usual safeguards.": "Der Pi, der das Netzwerk nicht bedient, beginnt. Der andere startet später und nur, wenn der erste gesund fertig ist und DNS beantwortet, sonst überspringt er dieses Fenster und eine Warnung sagt warum. Jede Aufgabe behält die üblichen Sicherungen.",
"The Pi that serves the network starts this many minutes later": "Der Pi, der das Netzwerk bedient, beginnt so viele Minuten später",
"The SSD or SD card shows wear or errors": "Die SSD oder SD-Karte zeigt Verschleiss oder Fehler",
"The address your router hands out as DNS server and that moves to the other Pi when one fails. The dashboard shows which Pi holds it.": "Die Adresse, die Ihr Router als DNS-Server verteilt und die zum anderen Pi wechselt, wenn einer ausfällt. Das Dashboard zeigt, welcher Pi sie hält.",
"The alarm temperature must be higher than the warning.": "Die Alarmtemperatur muss höher sein als die Warnung.",
"The current password is wrong": "Das aktuelle Passwort ist falsch",
"The dashboard restarts with the new connection settings. This page moves to {0} in 10 seconds.": "Das Dashboard startet mit den neuen Verbindungseinstellungen neu. Diese Seite wechselt in 10 Sekunden zu {0}.",
"The details are not available yet. They arrive with the next reading of both Pis, at most 5 minutes after the update.": "Die Details sind noch nicht da. Sie kommen mit der nächsten Messung beider Pis, spätestens 5 Minuten nach dem Update.",
"The maintenance window finished, failed or was skipped": "Das Wartungsfenster ist beendet, fehlgeschlagen oder übersprungen",
"The other Pi stops answering DNS": "Der andere Pi beantwortet DNS nicht mehr",
"The shared address moves to another Pi": "Die gemeinsame Adresse wechselt zu einem anderen Pi",
"The test uses the settings saved on {0}, so save first.": "Der Test nutzt die auf {0} gespeicherten Einstellungen, also zuerst speichern.",
"The two Pis have different settings. These are the settings of the Pi this page came from. Saving to both makes them the same.": "Die beiden Pis haben unterschiedliche Einstellungen. Dies sind die Einstellungen des Pi, von dem diese Seite stammt. Speichern auf beiden gleicht sie an.",
"The two Pis have different users. Saving a user writes it to both.": "Die beiden Pis haben unterschiedliche Benutzer. Ein gespeicherter Benutzer wird auf beide geschrieben.",
"The two new passwords do not match.": "Die beiden neuen Passwörter stimmen nicht überein.",
"The {0} digit code the app now shows": "Der {0}-stellige Code, den die App jetzt zeigt",
"This Pi is busy with another task right now": "Dieser Pi ist gerade mit einer anderen Aufgabe beschäftigt",
"This dashboard asks everyone to sign in first.": "Für dieses Dashboard muss sich jeder zuerst anmelden.",
"This only refreshes the package lists, nothing is installed.": "Das aktualisiert nur die Paketlisten, nichts wird installiert.",
"This runs apt full-upgrade and can take several minutes. It only starts if {0} is answering DNS. Some updates need a restart afterwards, the card will say so.": "Das führt apt full-upgrade aus und kann mehrere Minuten dauern. Es startet nur, wenn {0} DNS beantwortet. Manche Updates brauchen danach einen Neustart, die Karte zeigt es an.",
"Throttling now": "Drosselung jetzt",
"Thursday": "Donnerstag",
"Tick at least one Pi that has an address.": "Wählen Sie mindestens einen Pi mit Adresse.",
"Time": "Zeit",
"To, several separated by commas": "An, mehrere durch Kommas getrennt",
"Too many wrong attempts, try again in 15 minutes": "Zu viele Fehlversuche, versuchen Sie es in 15 Minuten wieder",
"Top blocked domains": "Meistgesperrte Domains",
"Topic, hard to guess": "Thema, schwer zu erraten",
"Tuesday": "Dienstag",
"Two factor": "Zwei Faktoren",
"Two factor sign in": "Zwei-Faktor-Anmeldung",
"USB devices": "USB-Geräte",
"Unlock now": "Jetzt entsperren",
"Until": "Bis",
"Up for": "Läuft seit",
"Update DNS Pair Watch on {0} to version {1}?": "DNS Pair Watch auf {0} auf Version {1} aktualisieren?",
"Update automatically in this window": "In diesem Fenster automatisch aktualisieren",
"Update boot firmware": "Boot-Firmware aktualisieren",
"Update containers": "Container aktualisieren",
"Update dashboard": "Dashboard aktualisieren",
"Update gravity now": "Gravity jetzt aktualisieren",
"Update gravity on {0} now? It takes a few minutes and DNS keeps working meanwhile.": "Gravity auf {0} jetzt aktualisieren? Es dauert einige Minuten, DNS arbeitet währenddessen weiter.",
"Update the Docker containers on {0} now?": "Die Docker-Container auf {0} jetzt aktualisieren?",
"Update the boot firmware of {0} now?": "Die Boot-Firmware von {0} jetzt aktualisieren?",
"Updated {0} · cannot reach {1} · refreshes every minute": "Aktualisiert {0} · {1} nicht erreichbar · jede Minute neu",
"Updated {0} · refreshes every minute": "Aktualisiert {0} · jede Minute neu",
"Updates": "Updates",
"Updating…": "Aktualisiere…",
"Upgrade Pi-hole": "Pi-hole aktualisieren",
"Upgrade Pi-hole on {0} now?": "Pi-hole auf {0} jetzt aktualisieren?",
"Use HTTPS (encrypted)": "HTTPS verwenden (verschlüsselt)",
"Use Telegram": "Telegram verwenden",
"Use WhatsApp": "WhatsApp verwenden",
"Use email": "E-Mail verwenden",
"Use ntfy": "ntfy verwenden",
"User": "Benutzer",
"User name": "Benutzername",
"Users": "Benutzer",
"Version {0}, {1}": "Version {0}, {1}",
"Warning, shown red and bold from": "Warnung, rot und fett ab",
"Wednesday": "Mittwoch",
"What": "Was",
"What differs between the two Pis": "Was sich zwischen den beiden Pis unterscheidet",
"What to do": "Was tun",
"What usually causes it": "Was es meist verursacht",
"What, after a configuration backup": "Was, nach einer Konfigurationssicherung",
"WhatsApp, through CallMeBot": "WhatsApp, über CallMeBot",
"When": "Wann",
"When to send": "Wann senden",
"Wi-Fi": "WLAN",
"Working it out…": "Wird berechnet…",
"Wrong user name or password": "Falscher Benutzername oder falsches Passwort",
"You signed in with the old shared PIN. Choose a proper password now, at least 8 characters.": "Sie haben sich mit der alten gemeinsamen PIN angemeldet. Wählen Sie jetzt ein richtiges Passwort mit mindestens 8 Zeichen.",
"Your browser will ask you once per Pi to accept its certificate.": "Ihr Browser fragt einmal pro Pi, ob er dessen Zertifikat akzeptieren soll.",
"Your number with country code": "Ihre Nummer mit Ländervorwahl",
"Your password changed. Sign in with the new one.": "Ihr Passwort wurde geändert. Melden Sie sich mit dem neuen an.",
"Your session on {0} ended, sign in again.": "Ihre Sitzung auf {0} ist abgelaufen, bitte erneut anmelden.",
"a Pi 4 cannot measure it": "ein Pi 4 kann das nicht messen",
"a connectivity check or an encrypted DNS server, blocked by a DNS bypass list": "eine Verbindungsprüfung oder ein verschlüsselter DNS-Server, von einer DNS-Umgehungsliste gesperrt",
"a destination…": "ein Ziel…",
"a folder on this Pi (USB stick, second disk)": "ein Ordner auf diesem Pi (USB-Stick, zweite Platte)",
"a network scanner sweeping every address, for example Home Assistant's Nmap Tracker": "ein Netzwerkscanner, der jede Adresse abfragt, zum Beispiel der Nmap Tracker von Home Assistant",
"admin": "admin",
"ads inside an app, a smart TV or a game": "Werbung in einer App, einem Smart-TV oder einem Spiel",
"alerts": "Warnungen",
"all steps done": "alle Schritte erledigt",
"allow and deny rules": "Erlauben- und Sperrregeln",
"allowed": "erlaubt",
"an app keeps retrying an address that is blocked": "eine App versucht es immer wieder bei einer gesperrten Adresse",
"an older version, update this Pi": "eine ältere Version, aktualisieren Sie diesen Pi",
"and {0} more": "und {0} weitere",
"another machine (rsync over ssh)": "anderer Rechner (rsync über ssh)",
"answering": "antwortet",
"applied {0}": "angewendet {0}",
"backup destinations": "Sicherungsziele",
"blocked": "gesperrt",
"blocklist sizes differ until the next gravity run": "Grösse der Blocklisten unterscheidet sich bis zum nächsten Gravity-Lauf",
"blocklists": "Blocklisten",
"both Pis claim {0}": "beide Pis beanspruchen {0}",
"cannot reach": "nicht erreichbar",
"certificate from its own CA": "Zertifikat der eigenen Zertifizierungsstelle",
"changed": "geändert",
"cloud (rclone: SharePoint, OneDrive, Google Drive, S{0}…)": "Cloud (rclone: SharePoint, OneDrive, Google Drive, S{0}…)",
"copied {0}": "kopiert {0}",
"counting…": "zähle…",
"crash reports retried after the block, often Home Assistant diagnostics or an app's crash reporting": "nach der Sperre wiederholte Absturzberichte, oft die Diagnose von Home Assistant oder die Absturzmeldung einer App",
"done": "erledigt",
"done {0}": "erledigt {0}",
"done, restarted and answering DNS": "erledigt, neu gestartet und DNS antwortet",
"down for part of the hour": "einen Teil der Stunde ausgefallen",
"drifted": "abweichend",
"drifted since {0}": "abweichend seit {0}",
"error {0}: {1}": "Fehler {0}: {1}",
"every day": "jeden Tag",
"every day at {0}": "jeden Tag um {0}",
"every hour at minute {0}": "jede Stunde zur Minute {0}",
"every {0} hours": "alle {0} Stunden",
"every {0} minutes": "alle {0} Minuten",
"failed": "fehlgeschlagen",
"failed {0}": "fehlgeschlagen {0}",
"fastest": "am schnellsten",
"find which app it is and switch off its reporting, or allow the name if something stops working": "die App finden und ihre Berichte ausschalten, oder den Namen erlauben, wenn etwas nicht mehr geht",
"firmware updates come only from the drive's maker": "Firmware-Updates kommen nur vom Laufwerkshersteller",
"for Pi-hole": "für Pi-hole",
"groups": "Gruppen",
"handover in {0}, back on this Pi {1} after keepalived resumed": "Übergabe in {0}, zurück auf diesem Pi {1} nach dem Fortsetzen von keepalived",
"handover in {0}, {1} stays on the other Pi (keepalived without preemption), DNS answers": "Übergabe in {0}, {1} bleibt auf dem anderen Pi (keepalived ohne Preemption), DNS antwortet",
"harmless, nothing to do": "harmlos, nichts zu tun",
"harmless, the ad stays blank": "harmlos, die Werbung bleibt leer",
"harmless, the app works without it": "harmlos, die App funktioniert ohne",
"holds {0}": "hält {0}",
"iCloud Private Relay, which Pi-hole blocks so it can keep filtering": "iCloud Privat-Relay, das Pi-hole sperrt, um weiter filtern zu können",
"idle": "untätig",
"if the device thinks it is offline, allow just this name, which does not let it get round Pi-hole": "wenn das Gerät sich für offline hält, nur diesen Namen erlauben, das umgeht Pi-hole nicht",
"imported from a file": "aus einer Datei importiert",
"in step": "gleich",
"intact": "intakt",
"integrations": "Integrationen",
"keepalived pauses here, so {0} should take over {1} within seconds. The drill times how long until DNS answers there, then resumes keepalived here. DNS keeps answering throughout, except for those seconds. It only starts if {2} is answering DNS.": "keepalived pausiert hier, also sollte {0} innert Sekunden {1} übernehmen. Die Übung misst, wie lange es dauert, bis DNS dort antwortet, und setzt keepalived hier dann fort. DNS antwortet die ganze Zeit, ausser in diesen Sekunden. Es startet nur, wenn {2} DNS beantwortet.",
"last 12 hours": "letzte 12 Stunden",
"last 14 days": "letzte 14 Tage",
"last 24 hours": "letzte 24 Stunden",
"last 3 days": "letzte 3 Tage",
"last 3 months": "letzte 3 Monate",
"last 6 hours": "letzte 6 Stunden",
"last 6 months": "letzte 6 Monate",
"last 7 days": "letzte 7 Tage",
"last good run {0}": "letzter erfolgreicher Lauf {0}",
"last month": "letzter Monat",
"last sync failed {0} ({1} ago)": "letzte Synchronisierung fehlgeschlagen {0} (vor {1})",
"last sync {0} ({1} ago)": "letzte Synchronisierung {0} (vor {1})",
"last update failed": "letzte Aktualisierung fehlgeschlagen",
"last year": "letztes Jahr",
"local DNS records": "lokale DNS-Einträge",
"look for an analytics or usage data switch in that device or app": "in diesem Gerät oder dieser App nach einem Schalter für Analyse- oder Nutzungsdaten suchen",
"made by {0}": "hergestellt von {0}",
"maintenance window": "Wartungsfenster",
"narrow the scan to the devices you track, or add -n to nmap's options so it skips the names": "den Scan auf die verfolgten Geräte beschränken, oder -n zu den nmap-Optionen hinzufügen, damit die Namen entfallen",
"nebula-sync": "nebula-sync",
"nebula-sync copies the master to the backup. If something stays different after a sync, it is usually set on the backup by hand, or nebula-sync does not copy that part.": "nebula-sync kopiert den Master auf den Backup. Bleibt nach einer Synchronisierung etwas verschieden, wurde es meist von Hand auf dem Backup gesetzt, oder nebula-sync kopiert diesen Teil nicht.",
"nebula-sync fails": "nebula-sync schlägt fehl",
"nebula-sync is not running": "nebula-sync läuft nicht",
"new certificate made": "neues Zertifikat erstellt",
"no Pi holds {0}": "kein Pi hält {0}",
"no SD card": "keine SD-Karte",
"no SSD": "keine SSD",
"no answer from the Pis, or they run an older version": "keine Antwort der Pis, oder sie laufen mit einer älteren Version",
"no certificate yet, one is made when you switch HTTPS on": "noch kein Zertifikat, eines wird beim Einschalten von HTTPS erstellt",
"no data (Pi off, restarting or unreachable)": "keine Daten (Pi aus, im Neustart oder nicht erreichbar)",
"no data yet": "noch keine Daten",
"no good run in the last 2 days": "kein erfolgreicher Lauf in den letzten 2 Tagen",
"no live counts from this Pi": "keine Live-Zahlen von diesem Pi",
"no nebula-sync seen": "kein nebula-sync gefunden",
"no reading": "kein Messwert",
"no recent data": "keine aktuellen Daten",
"no run yet": "noch kein Lauf",
"no schedule, syncs only when started": "kein Zeitplan, synchronisiert nur beim Start",
"no shared address set, see Settings": "keine gemeinsame Adresse gesetzt, siehe Einstellungen",
"no sync in its recent log": "keine Synchronisierung im aktuellen Protokoll",
"no sync log found": "kein Synchronisierungsprotokoll gefunden",
"none": "keine",
"none connected": "keine angeschlossen",
"none reported": "keine gemeldet",
"none set, see Backups": "keine festgelegt, siehe Sicherungen",
"none yet": "noch keine",
"not answering": "antwortet nicht",
"not managed by Compose": "nicht von Compose verwaltet",
"not measured": "nicht gemessen",
"not measured on this machine": "auf diesem Rechner nicht gemessen",
"not readable": "nicht lesbar",
"not reported on this machine": "auf diesem Rechner nicht gemeldet",
"not seen": "nicht gefunden",
"not set": "nicht gesetzt",
"not set up": "nicht eingerichtet",
"not set up, add its address in Settings": "nicht eingerichtet, Adresse in den Einstellungen ergänzen",
"not signed in as admin here": "hier nicht als admin angemeldet",
"not signed in here": "hier nicht angemeldet",
"nothing plugged in": "nichts eingesteckt",
"now": "jetzt",
"of checks, {0}": "der Prüfungen, {0}",
"of the ssh user on that machine:": "des ssh-Benutzers auf diesem Rechner:",
"off": "aus",
"ok": "ok",
"older self made certificate, make a new one to use the CA": "älteres selbst erstelltes Zertifikat, erstellen Sie ein neues für die Zertifizierungsstelle",
"on": "ein",
"only on {0}:": "nur auf {0}:",
"open it once to accept its certificate": "einmal öffnen, um sein Zertifikat zu akzeptieren",
"operator": "Bediener",
"or pick dates": "oder Daten wählen",
"passed {0}": "bestanden {0}",
"queued": "in der Warteschlange",
"rclone remote, as set up with rclone config": "rclone-Remote, wie mit rclone config eingerichtet",
"receives from {0} through nebula-sync": "empfängt von {0} über nebula-sync",
"refused": "abgelehnt",
"removed": "entfernt",
"restart needed": "Neustart nötig",
"restarting": "Neustart",
"restored version {0}": "Version {0} wiederhergestellt",
"running {0}": "läuft {0}",
"runs an older version, update it": "läuft mit einer älteren Version, bitte aktualisieren",
"save first, then test": "zuerst speichern, dann testen",
"saved": "gespeichert",
"saved with the new password": "mit dem neuen Passwort gespeichert",
"sends everything to {0}, {1}": "sendet alles an {0}, {1}",
"sends the chosen parts to {0}, {1}": "sendet die gewählten Teile an {0}, {1}",
"sent": "gesendet",
"serving": "bedient",
"set up the other Pi first, these tasks need it to answer DNS meanwhile": "richten Sie zuerst den anderen Pi ein, diese Aufgaben brauchen ihn währenddessen für DNS",
"settings: {0}": "Einstellungen: {0}",
"show what": "zeigen",
"showing today since midnight, as counted at {0}": "zeigt heute seit Mitternacht, gezählt um {0}",
"sign in to see": "zum Ansehen anmelden",
"sign in to see this Pi": "zum Ansehen dieses Pi anmelden",
"signed in": "angemeldet",
"skipped": "übersprungen",
"skipped {0}": "übersprungen {0}",
"so far this month": "bisher in diesem Monat",
"ssh port": "ssh-Port",
"ssh user on that machine": "ssh-Benutzer auf diesem Rechner",
"still the old PIN": "noch die alte PIN",
"switch off Private Relay for this Wi-Fi on the iPhone or Mac, or ignore it": "Privat-Relay für dieses WLAN auf iPhone oder Mac ausschalten, oder ignorieren",
"synced {0}": "synchronisiert {0}",
"telemetry or usage reporting": "Telemetrie oder Nutzungsberichte",
"test passed {0}": "Test bestanden {0}",
"that version": "diese Version",
"the Netflix app sending its logs": "die Netflix-App sendet ihre Protokolle",
"the Pis cannot read the query database yet": "die Pis können die Abfragedatenbank noch nicht lesen",
"the UGREEN NAS cloud service": "der Cloud-Dienst des UGREEN NAS",
"the code does not match, check the time on your phone and try the next code": "der Code passt nicht, prüfen Sie die Uhrzeit Ihres Telefons und versuchen Sie den nächsten Code",
"the device looking for an encrypted DNS server on your network (DDR), blocked on purpose": "das Gerät sucht einen verschlüsselten DNS-Server im Netzwerk (DDR), absichtlich gesperrt",
"the line was changed, removed or put in": "die Zeile wurde geändert, entfernt oder eingefügt",
"the port, not the drive, sets this limit": "der Anschluss, nicht das Laufwerk, setzt diese Grenze",
"this Pi cannot read the query database yet, run the installer once more": "dieser Pi kann die Abfragedatenbank noch nicht lesen, führen Sie das Installationsprogramm noch einmal aus",
"this page is version {0}, update this Pi": "diese Seite ist Version {0}, aktualisieren Sie diesen Pi",
"to": "bis",
"turn off Share Analytics in the device's privacy settings": "Analysedaten teilen in den Datenschutzeinstellungen des Geräts ausschalten",
"turn off UGREENlink in UGOS if you do not use remote access": "UGREENlink in UGOS ausschalten, wenn Sie keinen Fernzugriff nutzen",
"turn off diagnostics or crash reporting on that device, then restart it": "Diagnose oder Absturzmeldungen auf diesem Gerät ausschalten, dann neu starten",
"two factor switched off": "Zwei Faktoren ausgeschaltet",
"unreachable": "nicht erreichbar",
"up to date": "aktuell",
"up {0}": "läuft seit {0}",
"updating since {0}": "aktualisiert seit {0}",
"upgrade available": "Upgrade verfügbar",
"valid until {0}": "gültig bis {0}",
"version {0} is out": "Version {0} ist erschienen",
"version {0}, {1}": "Version {0}, {1}",
"viewer": "Betrachter",
"waiting for both Pis": "warte auf beide Pis",
"waiting for the other Pi to finish": "warte, bis der andere Pi fertig ist",
"what is new": "was ist neu",
"with the metrics token as a Bearer token": "mit dem Metrik-Token als Bearer-Token",
"you are a viewer, an operator or admin can run these": "Sie sind Betrachter, ein Bediener oder admin kann diese ausführen",
"your own certificate": "Ihr eigenes Zertifikat",
"{0} ({1} ago)": "{0} (vor {1})",
"{0} GB a day on average": "{0} GB pro Tag im Mittel",
"{0} GB since {1}": "{0} GB seit {1}",
"{0} GB today": "{0} GB heute",
"{0} TB written in total": "{0} TB insgesamt geschrieben",
"{0} Wh (average {1} W)": "{0} Wh (Mittel {1} W)",
"{0} addresses looked up by name": "{0} Adressen nach Namen abgefragt",
"{0} alarm": "{0} Alarm",
"{0} days powered on": "{0} Tage eingeschaltet",
"{0} differ": "{0} unterscheiden sich",
"{0} downloads the latest release from GitHub and installs it, keeping your settings, users, audit trail and history. It installs only a release signed with the DNS Pair Watch release key. DNS is not affected. Update the other Pi afterwards too.": "{0} lädt die neueste Version von GitHub und installiert sie, Einstellungen, Benutzer, Prüfprotokoll und Verlauf bleiben erhalten. Es installiert nur eine mit dem DNS Pair Watch-Schlüssel signierte Version. DNS ist nicht betroffen. Aktualisieren Sie danach auch den anderen Pi.",
"{0} entries, none changed, removed or put in. Last hash {1}": "{0} Einträge, keiner geändert, entfernt oder eingefügt. Letzter Hash {1}",
"{0} holds {1}": "{0} hält {1}",
"{0} in {1} outages, longest {2}, mean time to recover {3}": "{0} in {1} Ausfällen, längster {2}, mittlere Wiederherstellungszeit {3}",
"{0} is not an IPv4 address like 192.168.1.10.": "{0} ist keine IPv4-Adresse wie 192.168.1.10.",
"{0} latest {1}, average {2}, highest {3}": "{0} zuletzt {1}, Mittel {2}, höchstens {3}",
"{0} match": "{0} stimmen überein",
"{0} media errors": "{0} Medienfehler",
"{0} power cuts while running": "{0} Stromunterbrüche im Betrieb",
"{0} queries, {1} blocked": "{0} Abfragen, {1} gesperrt",
"{0} queries, {1} blocked ({2}%)": "{0} Abfragen, {1} gesperrt ({2} %)",
"{0} queries, {1} blocked ({2}%), per day, both Pis together": "{0} Abfragen, {1} gesperrt ({2} %), pro Tag, beide Pis zusammen",
"{0} queries, {1} blocked ({2}%), per hour, both Pis together": "{0} Abfragen, {1} gesperrt ({2} %), pro Stunde, beide Pis zusammen",
"{0} recovery codes left.": "{0} Wiederherstellungscodes übrig.",
"{0} to {1}": "{0} bis {1}",
"{0} waiting": "{0} ausstehend",
"{0} warning": "{0} Warnung",
"{0}% of rated life used": "{0} % der Nennlebensdauer verbraucht",
"{0}% of the period": "{0} % des Zeitraums",
"{0}% spare blocks left": "{0} % Reserveblöcke übrig",
"{0}, done {1}": "{0}, erledigt {1}",
"{0}, failed {1}": "{0}, fehlgeschlagen {1}",
"{0}, handover on average in {1}": "{0}, Übergabe im Schnitt in {1}",
"{0}, last good copy {1}": "{0}, letzte gute Kopie {1}",
"{0}, no data": "{0}, keine Daten",
"{0}, not started {1}": "{0}, nicht gestartet {1}",
"{0}, refreshes every 15 seconds": "{0}, alle 15 Sekunden neu",
"{0}, restarting since {1}": "{0}, Neustart seit {1}",
"{0}, running since {1}": "{0}, läuft seit {1}",
"{0}, {1} kept": "{0}, {1} aufbewahrt",
"{0}: rclone is not installed": "{0}: rclone ist nicht installiert",
"{0}: rclone remotes {1}": "{0}: rclone-Remotes {1}",
"{0}: {1}": "{0}: {1}",
"© {0} John Zeppos, released under the MIT licence": "© {0} John Zeppos, veröffentlicht unter der MIT-Lizenz"
},
"es": {
", with the metrics token as a Bearer token.": ", con el token de métricas como token Bearer.",
"A Pi runs hotter than the alarm line": "Una Pi supera la línea de alarma de temperatura",
"A day": "Al día",
"Access token, if your topic needs one": "Token de acceso, si su tema lo requiere",
"Add": "Añadir",
"Add or change": "Añadir o cambiar",
"Address on your network": "Dirección en su red",
"Administration": "Administración",
"Alarm line on the chart": "Línea de alarma en el gráfico",
"Alerts": "Alertas",
"An HTTPS certificate runs out within three weeks": "Un certificado HTTPS caduca en menos de tres semanas",
"Another machine": "Otro equipo",
"Anyone on your network can read it until you make a token": "Cualquiera en su red puede leerlas hasta que cree un token",
"Apple usage reporting": "informes de uso de Apple",
"Apply": "Aplicar",
"Apply the settings from {0} to both Pis? Each Pi keeps its current settings as a version first.": "¿Aplicar los ajustes de {0} a ambas Pi? Cada Pi guarda antes sus ajustes actuales como versión.",
"At least {0} characters. It changes on both Pis, then you sign in again.": "Al menos {0} caracteres. Cambia en ambas Pi y después vuelve a iniciar sesión.",
"At most this many messages an hour": "Como máximo estos mensajes por hora",
"Audit trail": "Registro de auditoría",
"Audit trails": "Registros de auditoría",
"Availability report": "Informe de disponibilidad",
"Back up now": "Copiar ahora",
"Backup destination test": "Prueba del destino de copia",
"Backup destinations": "Destinos de las copias",
"Backups": "Copias de seguridad",
"Blocked": "Bloqueadas",
"Blocklists": "Listas de bloqueo",
"Bluetooth": "Bluetooth",
"Board": "Placa",
"Boot firmware": "Firmware de arranque",
"Boot firmware update": "Actualización del firmware de arranque",
"Boot firmware, restarts the Pi when there is one": "Firmware de arranque, reinicia la Pi si hay uno nuevo",
"Bot token, from @BotFather": "Token del bot, de @BotFather",
"Busiest devices": "Dispositivos más activos",
"By": "Por",
"CallMeBot API key": "Clave API de CallMeBot",
"Cameras": "Cámaras",
"Cancel": "Cancelar",
"Cannot reach {0}.": "{0} no responde.",
"Cannot read the history.": "No se puede leer el historial.",
"Cannot read the users, sign in as admin.": "No se pueden leer los usuarios, inicie sesión como admin.",
"Chain broken at entry {0}": "Cadena rota en la entrada {0}",
"Chain intact": "Cadena intacta",
"Change password": "Cambiar contraseña",
"Chat id": "ID del chat",
"Check for system updates on {0}?": "¿Buscar actualizaciones del sistema en {0}?",
"Check for updates": "Buscar actualizaciones",
"Close": "Cerrar",
"Cloud": "Nube",
"Code from your authenticator app": "Código de su aplicación de autenticación",
"Colour theme": "Tema de color",
"Compare with now": "Comparar con ahora",
"Configuration backup": "Copia de la configuración",
"Connection": "Conexión",
"Container update": "Actualización de contenedores",
"Copies elsewhere": "Copias en otro lugar",
"Copy these now, they are shown only once:": "Cópielos ahora, solo se muestran una vez:",
"Could not read the alert settings.": "No se pudieron leer los ajustes de alertas.",
"Counted": "Contado",
"Current password": "Contraseña actual",
"DNS": "DNS",
"DNS Pair Watch for Pi-hole, version {0}, released {1}": "DNS Pair Watch para Pi-hole, versión {0}, publicada el {1}",
"DNS Pair Watch itself, signed releases only": "El propio DNS Pair Watch, solo versiones firmadas",
"DNS answered": "DNS respondido",
"DNS answering": "Respuestas DNS",
"DNS availability": "Disponibilidad DNS",
"DNS availability of the pair, outages and the time to recover, failovers, failover drills and every maintenance task, with a fingerprint written to the audit trail. Both Pis must be reachable for a complete report.": "Disponibilidad DNS de la pareja, cortes y tiempo de recuperación, conmutaciones, simulacros de conmutación y cada tarea de mantenimiento, con una huella escrita en el registro de auditoría. Para un informe completo ambas Pi deben responder.",
"DNS not answering": "El DNS no responde",
"DNS servers": "servidores DNS",
"DNS stops answering on a Pi": "El DNS deja de responder en una Pi",
"Dark": "Oscuro",
"Dashboard": "Panel",
"Dashboard update": "Actualización del panel",
"Dashboard version": "Versión del panel",
"Day": "Día",
"Detail": "Detalle",
"Device": "Dispositivo",
"Device {0}": "Dispositivo {0}",
"Displays": "Pantallas",
"Docker containers": "Contenedores Docker",
"Domains blocked": "Dominios bloqueados",
"Download": "Descargar",
"Download PDF": "Descargar PDF",
"Download refused.": "Descarga rechazada.",
"Download the certificate authority of {0}": "Descargar la autoridad de certificación de {0}",
"Downtime": "Tiempo sin servicio",
"Duration": "Duración",
"Each Pi has its own certificate authority, which may only vouch for addresses on your home network. Download it from each Pi with the link above and trust it once on each Mac, iPhone or PC, and the browser never warns again, renewals included. The Help page shows the steps. Changing the port or HTTPS restarts the dashboard on the Pis you save to, and this page then moves to the new address.": "Cada Pi tiene su propia autoridad de certificación, que solo puede avalar direcciones de su red doméstica. Descárguela de cada Pi con el enlace de arriba y confíe en ella una vez en cada Mac, iPhone o PC, y el navegador no volverá a avisar, renovaciones incluidas. La ayuda muestra los pasos. Cambiar el puerto o HTTPS reinicia el panel en las Pi donde guarde, y esta página pasa a la nueva dirección.",
"Each Pi watches itself and the other one, so an alert still comes when one Pi is down. Every problem gets a back to normal message. Secrets stay on the Pis and show as stars here.": "Cada Pi se vigila a sí misma y a la otra, así que la alerta llega aunque una Pi esté caída. Cada problema recibe un mensaje de vuelta a la normalidad. Los secretos se quedan en las Pi y aquí aparecen como asteriscos.",
"Each one signs you in once in place of a code, if you lose your phone. They are shown only now.": "Cada uno le permite iniciar sesión una vez en lugar de un código si pierde el teléfono. Solo se muestran ahora.",
"Edit": "Editar",
"Email": "Correo electrónico",
"Encrypt before it leaves the Pi": "Cifrar antes de salir de la Pi",
"Encrypted proxy": "Proxy cifrado",
"Energy last {0} h": "Energía últimas {0} h",
"Energy today": "Energía hoy",
"Enter the code from your authenticator app": "Introduzca el código de su aplicación de autenticación",
"Ethernet link": "Enlace Ethernet",
"Event": "Evento",
"Every configuration backup, the nightly one at {0} and Back up now, is copied to each destination that is on, and every copy is checked after it arrives. Use at least one destination that is not this Pi's own disk.": "Cada copia de la configuración, la nocturna de las {0} y Copiar ahora, se copia a cada destino activado, y cada copia se comprueba al llegar. Use al menos un destino que no sea el propio disco de esta Pi.",
"Every saved change keeps a version, the last {0} on each Pi. Secrets never leave the Pi: an exported file has stars instead, and a restore or import keeps the secrets that are set now. Users are not part of it.": "Cada cambio guardado conserva una versión, las últimas {0} en cada Pi. Los secretos nunca salen de la Pi: un archivo exportado lleva asteriscos en su lugar, y restaurar o importar conserva los secretos actuales. Los usuarios no forman parte.",
"Everyone must sign in before seeing the dashboard": "Todos deben iniciar sesión antes de ver el panel",
"Everything from that entry on cannot be trusted.": "Nada desde esa entrada es fiable.",
"Export CSV": "Exportar CSV",
"Export JSON lines": "Exportar líneas JSON",
"Export the settings": "Exportar los ajustes",
"Failover": "Conmutación por error",
"Failover drill": "Simulacro de conmutación",
"Failover drills": "Simulacros de conmutación",
"Failovers": "Conmutaciones",
"Fan": "Ventilador",
"First Pi": "Primera Pi",
"Folder in the cloud": "Carpeta en la nube",
"Folder in the share": "Carpeta dentro de la compartida",
"Folder on that machine": "Carpeta en ese equipo",
"Folder on this Pi": "Carpeta en esta Pi",
"Folder on this Pi, under /mnt, /media, /srv, /home or /var/backups": "Carpeta en esta Pi, bajo /mnt, /media, /srv, /home o /var/backups",
"For rsync, add this line to": "Para rsync, añada esta línea a",
"Free for personal use. Send \"I allow callmebot to send me messages\" to the CallMeBot number on WhatsApp first, it answers with your API key. The Help page has the steps.": "Gratis para uso personal. Envíe primero \"I allow callmebot to send me messages\" al número de CallMeBot en WhatsApp, que responde con su clave API. La ayuda muestra los pasos.",
"Friday": "Viernes",
"From": "Desde",
"Gravity status": "Estado de gravity",
"Gravity was updated less than 5 minutes ago": "Gravity se actualizó hace menos de 5 minutos",
"HAT board": "Placa HAT",
"Hardware": "Hardware",
"Help": "Ayuda",
"Import a file": "Importar un archivo",
"Input voltage": "Tensión de entrada",
"Install all system updates on {0} now?": "¿Instalar ahora todas las actualizaciones del sistema en {0}?",
"Install system updates": "Instalar actualizaciones del sistema",
"Integrations": "Integraciones",
"It is also copied to every backup destination that is on.": "También se copia a cada destino de copia activado.",
"It is off the network for about a minute while {0} answers DNS. It only restarts if {1} is answering DNS. Restart the other Pi only after this one is back.": "Queda fuera de la red cerca de un minuto mientras {0} responde al DNS. Solo se reinicia si {1} responde al DNS. Reinicie la otra Pi solo cuando esta haya vuelto.",
"It pulls newer images for every container managed by Docker Compose and restarts the ones that changed. If Pi-hole runs in a container, its DNS stops for a moment while {0} answers. It only starts if {1} is answering DNS.": "Descarga imágenes más nuevas para cada contenedor gestionado por Docker Compose y reinicia los que cambiaron. Si Pi-hole funciona en un contenedor, su DNS se detiene un momento mientras responde {0}. Solo empieza si {1} responde al DNS.",
"It restarts the nebula-sync container, which copies the settings, lists and local DNS records from {0} to {1} at once instead of waiting for its schedule. Pi-hole on {2} may pause for a few seconds while the copy is applied. It only starts if {3} is answering DNS.": "Reinicia el contenedor de nebula-sync, que copia al momento los ajustes, las listas y los registros DNS locales de {0} a {1} en lugar de esperar a su programación. Pi-hole en {2} puede pararse unos segundos mientras se aplica la copia. Solo empieza si {3} responde al DNS.",
"It restarts the proxy, which takes a few seconds, and checks that DNS answers. If it does not, the previous servers are put back. It only starts if {0} is answering DNS.": "Reinicia el proxy, lo que tarda unos segundos, y comprueba que el DNS responde. Si no, vuelve a poner los servidores anteriores. Solo empieza si {0} responde al DNS.",
"It writes the new firmware during a restart, so {0} is off the network for about a minute while {1} answers DNS. Do not cut its power during that restart. It only starts if {2} is answering DNS.": "El firmware nuevo se escribe durante un reinicio, así que {0} queda fuera de la red cerca de un minuto mientras {1} responde al DNS. No corte la corriente durante ese reinicio. Solo empieza si {2} responde al DNS.",
"Its DNS stops for a minute or two while {0} answers. It only starts if {1} is answering DNS. Upgrade the other Pi only after this one shows done.": "Su DNS se detiene uno o dos minutos mientras responde {0}. Solo empieza si {1} responde al DNS. Actualice la otra Pi solo cuando esta muestre hecho.",
"Keep the newest, per Pi": "Conservar las más recientes, por Pi",
"Keep these recovery codes somewhere safe.": "Guarde estos códigos de recuperación en un lugar seguro.",
"Keeps asking for": "Pide una y otra vez",
"Key": "Clave",
"Language": "Idioma",
"Last changed": "Último cambio",
"Last configuration backup": "Última copia de la configuración",
"Last gravity update": "Última actualización de gravity",
"Last lookup time": "Último tiempo de resolución",
"Last sample": "Última medición",
"Last task": "Última tarea",
"Let the encrypted proxy on {0} use only {1}?": "¿Hacer que el proxy cifrado de {0} use solo {1}?",
"Light": "Claro",
"Lists on both Pis": "Listas en ambas Pi",
"Loading…": "Cargando…",
"Locked after wrong passwords:": "Bloqueado tras contraseñas erróneas:",
"Long periods show hourly averages. The highest value in the legend is the true peak.": "Los periodos largos muestran medias horarias. El valor más alto de la leyenda es el pico real.",
"Looking…": "Buscando…",
"Lookup time for a new name, {0} (ms)": "Tiempo de resolución de un nombre nuevo, {0} (ms)",
"Machine": "Equipo",
"Maintenance": "Mantenimiento",
"Maintenance and changes": "Mantenimiento y cambios",
"Maintenance window": "Ventana de mantenimiento",
"Make a configuration backup of {0} now?": "¿Hacer ahora una copia de la configuración de {0}?",
"Make a new certificate on the ticked Pis? Do this after their addresses change. A certificate you installed yourself is replaced, and your browser will ask you once again to accept each Pi.": "¿Crear un certificado nuevo en las Pi marcadas? Hágalo después de cambiar sus direcciones. Un certificado instalado por usted se sustituye y el navegador le pedirá de nuevo que acepte cada Pi.",
"Make a new metrics token": "Crear un token de métricas nuevo",
"Make a new metrics token on both Pis? A token made earlier stops working.": "¿Crear un token de métricas nuevo en ambas Pi? El token anterior deja de funcionar.",
"Make new certificates": "Crear certificados nuevos",
"Measured": "Medido",
"Memory": "Memoria",
"Memory type and speed": "Tipo y velocidad de memoria",
"Menu": "Menú",
"Model": "Modelo",
"Monday": "Lunes",
"Month": "Mes",
"My account": "Mi cuenta",
"NAS address": "Dirección del NAS",
"NAS password": "Contraseña del NAS",
"NAS share": "Carpeta compartida de NAS",
"NAS share (SMB)": "Carpeta compartida de NAS (SMB)",
"NAS user": "Usuario del NAS",
"NOT answering": "NO responde",
"Name": "Nombre",
"Name it asks for": "Nombre que pide",
"Network": "Red",
"Network ports": "Puertos de red",
"New password": "Contraseña nueva",
"New password again": "Repita la contraseña nueva",
"No answer from the Pis.": "Sin respuesta de las Pi.",
"No channel is switched on and saved yet.": "Aún no hay ningún canal activado y guardado.",
"No data in this period.": "Sin datos en este periodo.",
"No destinations yet. Add one below.": "Aún no hay destinos. Añada uno abajo.",
"No device keeps hammering a blocked name in this period.": "Ningún dispositivo insiste en un nombre bloqueado en este periodo.",
"No differences.": "Sin diferencias.",
"No outages or restarts in this period.": "Sin cortes ni reinicios en este periodo.",
"No query counts for this period.": "Sin recuentos de consultas en este periodo.",
"No saved versions yet. The next change in Settings, Alerts, Backups, Maintenance or Integrations makes the first.": "Aún no hay versiones guardadas. El próximo cambio en Ajustes, Alertas, Copias de seguridad, Mantenimiento o Integraciones crea la primera.",
"No tests in this period yet.": "Aún no hay pruebas en este periodo.",
"Noisy devices in this period": "Dispositivos ruidosos en este periodo",
"Not affiliated with or endorsed by Pi-hole LLC. Pi-hole is a registered trademark of Pi-hole LLC.": "Sin relación con Pi-hole LLC ni respaldado por ella. Pi-hole es una marca registrada de Pi-hole LLC.",
"OS": "Sistema operativo",
"Off. Add a code from Microsoft Authenticator, or any authenticator app, to your password.": "Desactivado. Añada a su contraseña un código de Microsoft Authenticator o de cualquier aplicación de autenticación.",
"On": "Activado",
"On.": "Activado.",
"Open Microsoft Authenticator, choose Add account, Other account, and scan this code. Or choose Enter code manually and type the key below it.": "Abra Microsoft Authenticator, elija Agregar cuenta, Otra cuenta, y escanee este código. O elija Escribir el código manualmente e introduzca la clave que aparece debajo.",
"Opens the Pi-hole web interface of {0}": "Abre la interfaz web de Pi-hole de {0}",
"Opens your computer's own terminal with ssh {0}": "Abre el terminal de su ordenador con ssh {0}",
"Outages and restarts in this period": "Cortes y reinicios en este periodo",
"Outages, restarts and failovers in this period": "Cortes, reinicios y conmutaciones en este periodo",
"Outages, restarts and failovers in this period ({0}, DNS down {1} in total)": "Cortes, reinicios y conmutaciones en este periodo ({0}, DNS caído {1} en total)",
"PCIe devices": "Dispositivos PCIe",
"Passphrase, at least {0} characters, keep it somewhere safe": "Frase de contraseña, al menos {0} caracteres, guárdela en un lugar seguro",
"Password": "Contraseña",
"Password, empty keeps the current one": "Contraseña, vacía conserva la actual",
"Password, to switch it off": "Contraseña, para desactivarlo",
"Peripherals": "Periféricos",
"Pi": "Pi",
"Pi-hole": "Pi-hole",
"Pi-hole forwards to": "Pi-hole reenvía a",
"Pi-hole keeps queries since {0}, so the count starts there": "Pi-hole guarda consultas desde el {0}, así que el recuento empieza ahí",
"Pi-hole runs in Docker, update it by pulling a new image": "Pi-hole funciona en Docker, actualícelo descargando una imagen nueva",
"Pi-hole sync": "Sincronización de Pi-hole",
"Pi-hole upgrade": "Actualización de Pi-hole",
"Pi-hole versions": "Versiones de Pi-hole",
"Port": "Puerto",
"Power and cooling": "Alimentación y refrigeración",
"Power draw now": "Consumo ahora",
"Power source": "Fuente de alimentación",
"Processor": "Procesador",
"Protocol": "Protocolo",
"Proxy servers": "Servidores del proxy",
"Proxy servers change": "Cambio de servidores del proxy",
"Public DNS services seen from your line, encrypted (what the Pis use)": "Servicios DNS públicos vistos desde su línea, cifrados (lo que usan las Pi)",
"Public DNS services seen from your line, ordinary DNS on port {0} (for comparison)": "Servicios DNS públicos vistos desde su línea, DNS normal en el puerto {0} (para comparar)",
"QR code for your authenticator app": "Código QR para su aplicación de autenticación",
"Queries": "Consultas",
"Queries over time": "Consultas en el tiempo",
"Queries, {0}": "Consultas, {0}",
"Quiet period between alerts of the same kind, minutes": "Pausa entre alertas del mismo tipo, minutos",
"Reading the settings of both Pis…": "Leyendo los ajustes de ambas Pi…",
"Reading…": "Leyendo…",
"Receiver, for example Wazuh, Splunk or Graylog": "Receptor, por ejemplo Wazuh, Splunk o Graylog",
"Red marks along the bottom are tests that got no answer. Encrypted answering while ordinary DNS fails means something on the line is blocking DNS, not that the service is down.": "Las marcas rojas de abajo son pruebas sin respuesta. Si el cifrado responde mientras el DNS normal falla, algo en la línea bloquea el DNS, no es que el servicio esté caído.",
"Refresh": "Actualizar",
"Refreshing…": "Actualizando…",
"Refused.": "Rechazado.",
"Remind about a problem that lasts, every so many hours": "Recordar un problema que persiste, cada tantas horas",
"Remove": "Quitar",
"Remove the user {0} from both Pis?": "¿Quitar el usuario {0} de ambas Pi?",
"Report": "Informe",
"Reset": "Restablecer",
"Restart": "Reiniciar",
"Restart when the updates need it": "Reiniciar cuando las actualizaciones lo necesiten",
"Restart {0} now?": "¿Reiniciar {0} ahora?",
"Restore": "Restaurar",
"Restore the same on the other Pi, or import an exported file there, so both stay alike.": "Restaure lo mismo en la otra Pi, o importe allí un archivo exportado, para que ambas sigan iguales.",
"Restore the settings saved then on {0}? The current settings are kept as a version first, so you can go back.": "¿Restaurar los ajustes guardados entonces en {0}? Los ajustes actuales se guardan antes como versión, así que puede volver atrás.",
"Restored {0} on {1}.": "{0} restaurado en {1}.",
"Result": "Resultado",
"Role": "Función",
"Role, shown in short labels": "Función, en las etiquetas cortas",
"Run a failover drill on {0} now?": "¿Hacer ahora un simulacro de conmutación en {0}?",
"SD card": "Tarjeta SD",
"SD card condition": "Estado de la tarjeta SD",
"SD card details": "Detalles de la tarjeta SD",
"SD card writes": "Escrituras en la tarjeta SD",
"SMTP server": "Servidor SMTP",
"SSD": "SSD",
"SSD details": "Detalles del SSD",
"SSD errors": "Errores del SSD",
"SSD wear": "Desgaste del SSD",
"SSD writes": "Escrituras del SSD",
"SSH user, for the Terminal button": "Usuario SSH, para el botón Terminal",
"Saturday": "Sábado",
"Save": "Guardar",
"Save settings": "Guardar ajustes",
"Save to": "Guardar en",
"Save to both Pis": "Guardar en ambas Pi",
"Saved": "Guardado",
"Saved on both Pis, so the same users work everywhere. Viewers see the dashboard, operators also run tasks, admins also change settings and users and read the audit trail. Five wrong passwords lock a user for 15 minutes.": "Se guarda en ambas Pi, así los mismos usuarios valen en todas partes. Los lectores ven el panel, los operadores además ejecutan tareas, los admins además cambian ajustes y usuarios y leen el registro de auditoría. Cinco contraseñas erróneas bloquean a un usuario 15 minutos.",
"Saving needs an admin. Save to both Pis so they show the same dashboard.": "Guardar requiere un admin. Guarde en ambas Pi para que muestren el mismo panel.",
"Saving…": "Guardando…",
"Scrape": "Recoger",
"Second Pi": "Segunda Pi",
"Security": "Seguridad",
"Send a test": "Enviar una prueba",
"Send alerts": "Enviar alertas",
"Send every audit entry by syslog (RFC {0})": "Enviar cada entrada de auditoría por syslog (RFC {0})",
"Sending a test from {0}…": "Enviando una prueba desde {0}…",
"Server": "Servidor",
"Serving the network": "Sirve la red",
"Set up two factor sign in": "Configurar el inicio de sesión en dos pasos",
"Setting": "Ajuste",
"Settings": "Ajustes",
"Settings history": "Historial de ajustes",
"Settings on both Pis": "Ajustes en ambas Pi",
"Share": "Carpeta compartida",
"Shared address (keepalived), leave empty if you do not use one": "Dirección compartida (keepalived), déjela vacía si no usa ninguna",
"Show": "Mostrar",
"Sign in": "Iniciar sesión",
"Sign in as admin first.": "Inicie sesión primero como admin.",
"Sign in as admin to make new certificates.": "Inicie sesión como admin para crear certificados nuevos.",
"Sign in as admin to save the settings.": "Inicie sesión como admin para guardar los ajustes.",
"Sign in to continue on {0}.": "Inicie sesión para continuar en {0}.",
"Sign out": "Cerrar sesión",
"Signed in as": "Sesión iniciada como",
"Signing in asks for the code from your authenticator app.": "Al iniciar sesión se pide el código de su aplicación de autenticación.",
"Signing in…": "Iniciando sesión…",
"Signs you in on both Pis for 12 hours.": "Inicia sesión en ambas Pi durante 12 horas.",
"Signs you in on both Pis for {0} hours.": "Inicia sesión en ambas Pi durante {0} horas.",
"Signs you in on both Pis for {0} hours. After the update from the shared PIN, sign in as admin with the old PIN and choose a password.": "Inicia sesión en ambas Pi durante {0} horas. Tras la actualización desde el PIN compartido, inicie sesión como admin con el PIN antiguo y elija una contraseña.",
"Start, local time of the Pis": "Inicio, hora local de las Pi",
"Status": "Estado",
"Storage health": "Estado del almacenamiento",
"Sunday": "Domingo",
"Switch off": "Desactivar",
"Switch off two factor sign in for {0} on both Pis? Do this when they lost their phone and their recovery codes. They can set it up again after signing in.": "¿Desactivar el inicio de sesión en dos pasos de {0} en ambas Pi? Hágalo si ha perdido el teléfono y los códigos de recuperación. Podrá configurarlo de nuevo tras iniciar sesión.",
"Switch on": "Activar",
"Sync now": "Sincronizar ahora",
"Sync tool (nebula-sync)": "Sincronización (nebula-sync)",
"Sync with nebula-sync": "Sincronización con nebula-sync",
"Sync {0} to its replicas with nebula-sync now?": "¿Sincronizar ahora {0} con sus réplicas mediante nebula-sync?",
"Syslog to a SIEM": "Syslog hacia un SIEM",
"System": "Sistema",
"System disk used": "Disco del sistema usado",
"System packages": "Paquetes del sistema",
"System update": "Actualización del sistema",
"System updates": "Actualizaciones del sistema",
"Temperature": "Temperatura",
"Temperatures": "Temperaturas",
"Temperatures (°C)": "Temperaturas (°C)",
"Terminal": "Terminal",
"Test from {0}": "Probar desde {0}",
"Test the backup destination {0} from {1}?\n\nA small test file is copied there, checked and removed again.": "¿Probar el destino de copia {0} desde {1}?\n\nSe copia allí un pequeño archivo de prueba, se comprueba y se vuelve a borrar.",
"That code is not right, wait for the next one": "El código no es correcto, espere al siguiente",
"That file is not a settings file.": "Ese archivo no es un archivo de ajustes.",
"That version compared with now": "Esa versión comparada con ahora",
"The Help page shows how to set up a NAS share, rsync and a cloud remote such as SharePoint.": "La ayuda muestra cómo configurar una carpeta de NAS, rsync y un remoto en la nube como SharePoint.",
"The Pi refused the request.": "La Pi rechazó la solicitud.",
"The Pi that does not serve the network goes first. The other starts later and only if the first finished in good health and answers DNS, otherwise it skips this window and an alert says why. Every task keeps the usual safeguards.": "Empieza la Pi que no sirve la red. La otra empieza después y solo si la primera terminó en buen estado y responde al DNS. Si no, omite esta ventana y una alerta explica el motivo. Cada tarea mantiene las protecciones habituales.",
"The Pi that serves the network starts this many minutes later": "La Pi que sirve la red empieza estos minutos más tarde",
"The SSD or SD card shows wear or errors": "El SSD o la tarjeta SD muestra desgaste o errores",
"The address your router hands out as DNS server and that moves to the other Pi when one fails. The dashboard shows which Pi holds it.": "La dirección que su router reparte como servidor DNS y que pasa a la otra Pi cuando una falla. El panel muestra qué Pi la tiene.",
"The alarm temperature must be higher than the warning.": "La temperatura de alarma debe ser mayor que la de aviso.",
"The current password is wrong": "La contraseña actual es incorrecta",
"The dashboard restarts with the new connection settings. This page moves to {0} in 10 seconds.": "El panel se reinicia con los nuevos ajustes de conexión. Esta página pasa a {0} en 10 segundos.",
"The details are not available yet. They arrive with the next reading of both Pis, at most 5 minutes after the update.": "Los detalles aún no están disponibles. Llegan con la próxima lectura de ambas Pi, como mucho 5 minutos después de la actualización.",
"The maintenance window finished, failed or was skipped": "La ventana de mantenimiento terminó, falló o se omitió",
"The other Pi stops answering DNS": "La otra Pi deja de responder al DNS",
"The shared address moves to another Pi": "La dirección compartida pasa a otra Pi",
"The test uses the settings saved on {0}, so save first.": "La prueba usa los ajustes guardados en {0}, así que guarde primero.",
"The two Pis have different settings. These are the settings of the Pi this page came from. Saving to both makes them the same.": "Las dos Pi tienen ajustes distintos. Estos son los de la Pi de la que viene esta página. Guardar en ambas los iguala.",
"The two Pis have different users. Saving a user writes it to both.": "Las dos Pi tienen usuarios distintos. Guardar un usuario lo escribe en ambas.",
"The two new passwords do not match.": "Las dos contraseñas nuevas no coinciden.",
"The {0} digit code the app now shows": "El código de {0} cifras que muestra ahora la aplicación",
"This Pi is busy with another task right now": "Esta Pi está ocupada con otra tarea ahora mismo",
"This dashboard asks everyone to sign in first.": "Este panel pide a todos que inicien sesión primero.",
"This only refreshes the package lists, nothing is installed.": "Solo renueva las listas de paquetes, no se instala nada.",
"This runs apt full-upgrade and can take several minutes. It only starts if {0} is answering DNS. Some updates need a restart afterwards, the card will say so.": "Ejecuta apt full-upgrade y puede tardar varios minutos. Solo empieza si {0} responde al DNS. Algunas actualizaciones necesitan reiniciar después, la tarjeta lo indicará.",
"Throttling now": "Limitación ahora",
"Thursday": "Jueves",
"Tick at least one Pi that has an address.": "Marque al menos una Pi que tenga dirección.",
"Time": "Hora",
"To, several separated by commas": "Para, varios separados por comas",
"Too many wrong attempts, try again in 15 minutes": "Demasiados intentos fallidos, vuelva a intentarlo en 15 minutos",
"Top blocked domains": "Dominios más bloqueados",
"Topic, hard to guess": "Tema, difícil de adivinar",
"Tuesday": "Martes",
"Two factor": "Dos pasos",
"Two factor sign in": "Inicio de sesión en dos pasos",
"USB devices": "Dispositivos USB",
"Unlock now": "Desbloquear ahora",
"Until": "Hasta",
"Up for": "Activa desde hace",
"Update DNS Pair Watch on {0} to version {1}?": "¿Actualizar DNS Pair Watch en {0} a la versión {1}?",
"Update automatically in this window": "Actualizar automáticamente en esta ventana",
"Update boot firmware": "Actualizar firmware de arranque",
"Update containers": "Actualizar contenedores",
"Update dashboard": "Actualizar panel",
"Update gravity now": "Actualizar gravity ahora",
"Update gravity on {0} now? It takes a few minutes and DNS keeps working meanwhile.": "¿Actualizar gravity en {0} ahora? Tarda unos minutos y el DNS sigue funcionando mientras tanto.",
"Update the Docker containers on {0} now?": "¿Actualizar ahora los contenedores Docker en {0}?",
"Update the boot firmware of {0} now?": "¿Actualizar ahora el firmware de arranque de {0}?",
"Updated {0} · cannot reach {1} · refreshes every minute": "Actualizado {0} · {1} no responde · se renueva cada minuto",
"Updated {0} · refreshes every minute": "Actualizado {0} · se renueva cada minuto",
"Updates": "Actualizaciones",
"Updating…": "Actualizando…",
"Upgrade Pi-hole": "Actualizar Pi-hole",
"Upgrade Pi-hole on {0} now?": "¿Actualizar Pi-hole en {0} ahora?",
"Use HTTPS (encrypted)": "Usar HTTPS (cifrado)",
"Use Telegram": "Usar Telegram",
"Use WhatsApp": "Usar WhatsApp",
"Use email": "Usar correo electrónico",
"Use ntfy": "Usar ntfy",
"User": "Usuario",
"User name": "Nombre de usuario",
"Users": "Usuarios",
"Version {0}, {1}": "Versión {0}, {1}",
"Warning, shown red and bold from": "Aviso, en rojo y negrita a partir de",
"Wednesday": "Miércoles",
"What": "Qué",
"What differs between the two Pis": "Qué difiere entre las dos Pi",
"What to do": "Qué hacer",
"What usually causes it": "Causa habitual",
"What, after a configuration backup": "Qué, después de una copia de la configuración",
"WhatsApp, through CallMeBot": "WhatsApp, a través de CallMeBot",
"When": "Cuándo",
"When to send": "Cuándo enviar",
"Wi-Fi": "Wi-Fi",
"Working it out…": "Calculando…",
"Wrong user name or password": "Nombre de usuario o contraseña incorrectos",
"You signed in with the old shared PIN. Choose a proper password now, at least 8 characters.": "Ha iniciado sesión con el antiguo PIN compartido. Elija ahora una contraseña de verdad, de al menos 8 caracteres.",
"Your browser will ask you once per Pi to accept its certificate.": "El navegador le pedirá una vez por Pi que acepte su certificado.",
"Your number with country code": "Su número con prefijo de país",
"Your password changed. Sign in with the new one.": "Su contraseña ha cambiado. Inicie sesión con la nueva.",
"Your session on {0} ended, sign in again.": "Su sesión en {0} ha caducado, inicie sesión de nuevo.",
"a Pi 4 cannot measure it": "una Pi 4 no puede medirlo",
"a connectivity check or an encrypted DNS server, blocked by a DNS bypass list": "una comprobación de conectividad o un servidor DNS cifrado, bloqueado por una lista contra la evasión del DNS",
"a destination…": "un destino…",
"a folder on this Pi (USB stick, second disk)": "una carpeta en esta Pi (memoria USB, segundo disco)",
"a network scanner sweeping every address, for example Home Assistant's Nmap Tracker": "un escáner de red que recorre cada dirección, por ejemplo el Nmap Tracker de Home Assistant",
"admin": "admin",
"ads inside an app, a smart TV or a game": "anuncios dentro de una aplicación, una smart TV o un juego",
"alerts": "alertas",
"all steps done": "todos los pasos hechos",
"allow and deny rules": "reglas de permitir y denegar",
"allowed": "permitido",
"an app keeps retrying an address that is blocked": "una aplicación reintenta una y otra vez una dirección bloqueada",
"an older version, update this Pi": "una versión anterior, actualice esta Pi",
"and {0} more": "y {0} más",
"another machine (rsync over ssh)": "otro equipo (rsync por ssh)",
"answering": "responde",
"applied {0}": "aplicado {0}",
"backup destinations": "destinos de las copias",
"blocked": "bloqueado",
"blocklist sizes differ until the next gravity run": "el tamaño de las listas difiere hasta el próximo gravity",
"blocklists": "listas de bloqueo",
"both Pis claim {0}": "ambas Pi reclaman {0}",
"cannot reach": "no responde",
"certificate from its own CA": "certificado de su propia autoridad",
"changed": "cambiada",
"cloud (rclone: SharePoint, OneDrive, Google Drive, S{0}…)": "nube (rclone: SharePoint, OneDrive, Google Drive, S{0}…)",
"copied {0}": "copiado {0}",
"counting…": "contando…",
"crash reports retried after the block, often Home Assistant diagnostics or an app's crash reporting": "informes de fallos reintentados tras el bloqueo, a menudo el diagnóstico de Home Assistant o los informes de una aplicación",
"done": "hecho",
"done {0}": "hecho {0}",
"done, restarted and answering DNS": "hecho, reiniciada y respondiendo al DNS",
"down for part of the hour": "caída parte de la hora",
"drifted": "distintas",
"drifted since {0}": "distintas desde {0}",
"error {0}: {1}": "error {0}: {1}",
"every day": "cada día",
"every day at {0}": "cada día a las {0}",
"every hour at minute {0}": "cada hora en el minuto {0}",
"every {0} hours": "cada {0} horas",
"every {0} minutes": "cada {0} minutos",
"failed": "fallido",
"failed {0}": "fallido {0}",
"fastest": "el más rápido",
"find which app it is and switch off its reporting, or allow the name if something stops working": "averigüe qué aplicación es y desactive sus informes, o permita el nombre si algo deja de funcionar",
"firmware updates come only from the drive's maker": "las actualizaciones de firmware solo llegan del fabricante de la unidad",
"for Pi-hole": "para Pi-hole",
"groups": "grupos",
"handover in {0}, back on this Pi {1} after keepalived resumed": "traspaso en {0}, de vuelta en esta Pi {1} tras reanudar keepalived",
"handover in {0}, {1} stays on the other Pi (keepalived without preemption), DNS answers": "traspaso en {0}, {1} se queda en la otra Pi (keepalived sin preferencia), el DNS responde",
"harmless, nothing to do": "inofensivo, nada que hacer",
"harmless, the ad stays blank": "inofensivo, el anuncio queda en blanco",
"harmless, the app works without it": "inofensivo, la aplicación funciona sin ello",
"holds {0}": "tiene {0}",
"iCloud Private Relay, which Pi-hole blocks so it can keep filtering": "Relay privado de iCloud, que Pi-hole bloquea para poder seguir filtrando",
"idle": "inactivo",
"if the device thinks it is offline, allow just this name, which does not let it get round Pi-hole": "si el dispositivo cree que no tiene conexión, permita solo este nombre, que no le deja saltarse Pi-hole",
"imported from a file": "importado de un archivo",
"in step": "iguales",
"intact": "intacto",
"integrations": "integraciones",
"keepalived pauses here, so {0} should take over {1} within seconds. The drill times how long until DNS answers there, then resumes keepalived here. DNS keeps answering throughout, except for those seconds. It only starts if {2} is answering DNS.": "keepalived se pausa aquí, así que {0} debería tomar {1} en segundos. El simulacro mide cuánto tarda el DNS en responder allí y después reanuda keepalived aquí. El DNS responde todo el tiempo salvo esos segundos. Solo empieza si {2} responde al DNS.",
"last 12 hours": "últimas 12 horas",
"last 14 days": "últimos 14 días",
"last 24 hours": "últimas 24 horas",
"last 3 days": "últimos 3 días",
"last 3 months": "últimos 3 meses",
"last 6 hours": "últimas 6 horas",
"last 6 months": "últimos 6 meses",
"last 7 days": "últimos 7 días",
"last good run {0}": "última ejecución correcta {0}",
"last month": "último mes",
"last sync failed {0} ({1} ago)": "última sincronización fallida {0} (hace {1})",
"last sync {0} ({1} ago)": "última sincronización {0} (hace {1})",
"last update failed": "la última actualización falló",
"last year": "último año",
"local DNS records": "registros DNS locales",
"look for an analytics or usage data switch in that device or app": "busque una opción de análisis o datos de uso en ese dispositivo o aplicación",
"made by {0}": "fabricado por {0}",
"maintenance window": "ventana de mantenimiento",
"narrow the scan to the devices you track, or add -n to nmap's options so it skips the names": "limite el escaneo a los dispositivos que sigue, o añada -n a las opciones de nmap para que omita los nombres",
"nebula-sync": "nebula-sync",
"nebula-sync copies the master to the backup. If something stays different after a sync, it is usually set on the backup by hand, or nebula-sync does not copy that part.": "nebula-sync copia la principal a la de respaldo. Si algo sigue distinto tras una sincronización, normalmente se configuró a mano en la de respaldo, o nebula-sync no copia esa parte.",
"nebula-sync fails": "nebula-sync falla",
"nebula-sync is not running": "nebula-sync no está en marcha",
"new certificate made": "certificado nuevo creado",
"no Pi holds {0}": "ninguna Pi tiene {0}",
"no SD card": "sin tarjeta SD",
"no SSD": "sin SSD",
"no answer from the Pis, or they run an older version": "sin respuesta de las Pi, o usan una versión anterior",
"no certificate yet, one is made when you switch HTTPS on": "aún sin certificado, se crea uno al activar HTTPS",
"no data (Pi off, restarting or unreachable)": "sin datos (Pi apagada, reiniciando o sin respuesta)",
"no data yet": "aún sin datos",
"no good run in the last 2 days": "ninguna ejecución correcta en los últimos 2 días",
"no live counts from this Pi": "sin recuentos en directo de esta Pi",
"no nebula-sync seen": "no se ve nebula-sync",
"no reading": "sin lectura",
"no recent data": "sin datos recientes",
"no run yet": "aún sin ejecución",
"no schedule, syncs only when started": "sin programación, sincroniza solo al iniciarse",
"no shared address set, see Settings": "sin dirección compartida, vea Ajustes",
"no sync in its recent log": "ninguna sincronización en su registro reciente",
"no sync log found": "no hay registro de sincronización",
"none": "ninguna",
"none connected": "ninguno conectado",
"none reported": "ninguno indicado",
"none set, see Backups": "ninguno configurado, vea Copias de seguridad",
"none yet": "todavía no",
"not answering": "no responde",
"not managed by Compose": "no gestionado por Compose",
"not measured": "sin medir",
"not measured on this machine": "no se mide en este equipo",
"not readable": "ilegible",
"not reported on this machine": "no se informa en este equipo",
"not seen": "no encontrado",
"not set": "sin definir",
"not set up": "sin configurar",
"not set up, add its address in Settings": "sin configurar, añada su dirección en Ajustes",
"not signed in as admin here": "sin sesión de admin aquí",
"not signed in here": "sin sesión aquí",
"nothing plugged in": "nada conectado",
"now": "ahora",
"of checks, {0}": "de las comprobaciones, {0}",
"of the ssh user on that machine:": "del usuario ssh en ese equipo:",
"off": "desactivado",
"ok": "ok",
"older self made certificate, make a new one to use the CA": "certificado propio antiguo, cree uno nuevo para usar la autoridad",
"on": "activado",
"only on {0}:": "solo en {0}:",
"open it once to accept its certificate": "ábrala una vez para aceptar su certificado",
"operator": "operador",
"or pick dates": "o elija fechas",
"passed {0}": "superado {0}",
"queued": "en cola",
"rclone remote, as set up with rclone config": "remoto de rclone, tal como se configuró con rclone config",
"receives from {0} through nebula-sync": "recibe de {0} mediante nebula-sync",
"refused": "rechazado",
"removed": "quitado",
"restart needed": "requiere reinicio",
"restarting": "reiniciando",
"restored version {0}": "versión {0} restaurada",
"running {0}": "en curso {0}",
"runs an older version, update it": "usa una versión anterior, actualícela",
"save first, then test": "guarde primero, después pruebe",
"saved": "guardado",
"saved with the new password": "guardado con la contraseña nueva",
"sends everything to {0}, {1}": "envía todo a {0}, {1}",
"sends the chosen parts to {0}, {1}": "envía las partes elegidas a {0}, {1}",
"sent": "enviado",
"serving": "sirviendo",
"set up the other Pi first, these tasks need it to answer DNS meanwhile": "configure primero la otra Pi, estas tareas la necesitan para responder al DNS mientras tanto",
"settings: {0}": "ajustes: {0}",
"show what": "ver qué",
"showing today since midnight, as counted at {0}": "muestra hoy desde medianoche, contado a las {0}",
"sign in to see": "inicie sesión para verlo",
"sign in to see this Pi": "inicie sesión para ver esta Pi",
"signed in": "sesión iniciada",
"skipped": "omitido",
"skipped {0}": "omitido {0}",
"so far this month": "en lo que va de mes",
"ssh port": "puerto ssh",
"ssh user on that machine": "usuario ssh en ese equipo",
"still the old PIN": "aún el PIN antiguo",
"switch off Private Relay for this Wi-Fi on the iPhone or Mac, or ignore it": "desactive Relay privado para esta Wi-Fi en el iPhone o el Mac, o ignórelo",
"synced {0}": "sincronizado {0}",
"telemetry or usage reporting": "telemetría o informes de uso",
"test passed {0}": "prueba superada {0}",
"that version": "esa versión",
"the Netflix app sending its logs": "la aplicación de Netflix enviando sus registros",
"the Pis cannot read the query database yet": "las Pi aún no pueden leer la base de datos de consultas",
"the UGREEN NAS cloud service": "el servicio en la nube del NAS UGREEN",
"the code does not match, check the time on your phone and try the next code": "el código no coincide, compruebe la hora del teléfono y pruebe con el siguiente",
"the device looking for an encrypted DNS server on your network (DDR), blocked on purpose": "el dispositivo busca un servidor DNS cifrado en su red (DDR), bloqueado a propósito",
"the line was changed, removed or put in": "la línea se cambió, se quitó o se insertó",
"the port, not the drive, sets this limit": "este límite lo fija el puerto, no la unidad",
"this Pi cannot read the query database yet, run the installer once more": "esta Pi aún no puede leer la base de datos de consultas, ejecute el instalador otra vez",
"this page is version {0}, update this Pi": "esta página es la versión {0}, actualice esta Pi",
"to": "a",
"turn off Share Analytics in the device's privacy settings": "desactive Compartir análisis en los ajustes de privacidad del dispositivo",
"turn off UGREENlink in UGOS if you do not use remote access": "desactive UGREENlink en UGOS si no usa el acceso remoto",
"turn off diagnostics or crash reporting on that device, then restart it": "desactive el diagnóstico o los informes de fallos en ese dispositivo y reinícielo",
"two factor switched off": "dos pasos desactivado",
"unreachable": "no responde",
"up to date": "al día",
"up {0}": "activa desde hace {0}",
"updating since {0}": "actualizando desde las {0}",
"upgrade available": "actualización disponible",
"valid until {0}": "válido hasta el {0}",
"version {0} is out": "ha salido la versión {0}",
"version {0}, {1}": "versión {0}, {1}",
"viewer": "lector",
"waiting for both Pis": "esperando a ambas Pi",
"waiting for the other Pi to finish": "esperando a que termine la otra Pi",
"what is new": "novedades",
"with the metrics token as a Bearer token": "con el token de métricas como token Bearer",
"you are a viewer, an operator or admin can run these": "usted es lector, un operador o admin puede ejecutarlas",
"your own certificate": "su propio certificado",
"{0} ({1} ago)": "{0} (hace {1})",
"{0} GB a day on average": "{0} GB al día de media",
"{0} GB since {1}": "{0} GB desde el {1}",
"{0} GB today": "{0} GB hoy",
"{0} TB written in total": "{0} TB escritos en total",
"{0} Wh (average {1} W)": "{0} Wh (media {1} W)",
"{0} addresses looked up by name": "{0} direcciones consultadas por nombre",
"{0} alarm": "{0} alarma",
"{0} days powered on": "{0} días encendido",
"{0} differ": "{0} difieren",
"{0} downloads the latest release from GitHub and installs it, keeping your settings, users, audit trail and history. It installs only a release signed with the DNS Pair Watch release key. DNS is not affected. Update the other Pi afterwards too.": "{0} descarga la última versión de GitHub y la instala, conservando ajustes, usuarios, registro de auditoría e historial. Solo instala una versión firmada con la clave de DNS Pair Watch. El DNS no se ve afectado. Actualice después también la otra Pi.",
"{0} entries, none changed, removed or put in. Last hash {1}": "{0} entradas, ninguna cambiada, quitada ni insertada. Último hash {1}",
"{0} holds {1}": "{0} tiene {1}",
"{0} in {1} outages, longest {2}, mean time to recover {3}": "{0} en {1} cortes, el más largo {2}, tiempo medio de recuperación {3}",
"{0} is not an IPv4 address like 192.168.1.10.": "{0} no es una dirección IPv4 como 192.168.1.10.",
"{0} latest {1}, average {2}, highest {3}": "{0} último {1}, media {2}, máximo {3}",
"{0} match": "{0} coinciden",
"{0} media errors": "{0} errores del soporte",
"{0} power cuts while running": "{0} cortes de corriente en marcha",
"{0} queries, {1} blocked": "{0} consultas, {1} bloqueadas",
"{0} queries, {1} blocked ({2}%)": "{0} consultas, {1} bloqueadas ({2} %)",
"{0} queries, {1} blocked ({2}%), per day, both Pis together": "{0} consultas, {1} bloqueadas ({2} %), por día, ambas Pi juntas",
"{0} queries, {1} blocked ({2}%), per hour, both Pis together": "{0} consultas, {1} bloqueadas ({2} %), por hora, ambas Pi juntas",
"{0} recovery codes left.": "Quedan {0} códigos de recuperación.",
"{0} to {1}": "del {0} al {1}",
"{0} waiting": "{0} pendientes",
"{0} warning": "{0} aviso",
"{0}% of rated life used": "{0} % de la vida útil nominal usada",
"{0}% of the period": "{0} % del periodo",
"{0}% spare blocks left": "quedan {0} % de bloques de reserva",
"{0}, done {1}": "{0}, hecho {1}",
"{0}, failed {1}": "{0}, fallido {1}",
"{0}, handover on average in {1}": "{0}, traspaso de media en {1}",
"{0}, last good copy {1}": "{0}, última copia correcta {1}",
"{0}, no data": "{0}, sin datos",
"{0}, not started {1}": "{0}, no iniciado {1}",
"{0}, refreshes every 15 seconds": "{0}, se renueva cada 15 segundos",
"{0}, restarting since {1}": "{0}, reiniciando desde las {1}",
"{0}, running since {1}": "{0}, en curso desde las {1}",
"{0}, {1} kept": "{0}, {1} conservadas",
"{0}: rclone is not installed": "{0}: rclone no está instalado",
"{0}: rclone remotes {1}": "{0}: remotos de rclone {1}",
"{0}: {1}": "{0}: {1}",
"© {0} John Zeppos, released under the MIT licence": "© {0} John Zeppos, publicado con licencia MIT"
},
"fr": {
", with the metrics token as a Bearer token.": ", avec le jeton de métriques comme jeton Bearer.",
"A Pi runs hotter than the alarm line": "Un Pi chauffe au-delà de la ligne d'alarme",
"A day": "Par jour",
"Access token, if your topic needs one": "Jeton d'accès, si votre sujet en exige un",
"Add": "Ajouter",
"Add or change": "Ajouter ou modifier",
"Address on your network": "Adresse sur votre réseau",
"Administration": "Administration",
"Alarm line on the chart": "Ligne d'alarme sur le graphique",
"Alerts": "Alertes",
"An HTTPS certificate runs out within three weeks": "Un certificat HTTPS expire dans les trois semaines",
"Another machine": "Autre machine",
"Anyone on your network can read it until you make a token": "Toute personne sur votre réseau peut les lire tant que vous n'avez pas créé de jeton",
"Apple usage reporting": "rapports d'utilisation Apple",
"Apply": "Appliquer",
"Apply the settings from {0} to both Pis? Each Pi keeps its current settings as a version first.": "Appliquer les paramètres de {0} aux deux Pi ? Chaque Pi conserve d'abord ses paramètres actuels comme version.",
"At least {0} characters. It changes on both Pis, then you sign in again.": "Au moins {0} caractères. Il change sur les deux Pi, puis vous vous reconnectez.",
"At most this many messages an hour": "Au plus ce nombre de messages par heure",
"Audit trail": "Journal d'audit",
"Audit trails": "Journaux d'audit",
"Availability report": "Rapport de disponibilité",
"Back up now": "Sauvegarder maintenant",
"Backup destination test": "Test de destination de sauvegarde",
"Backup destinations": "Destinations de sauvegarde",
"Backups": "Sauvegardes",
"Blocked": "Bloquées",
"Blocklists": "Listes de blocage",
"Bluetooth": "Bluetooth",
"Board": "Carte",
"Boot firmware": "Firmware de démarrage",
"Boot firmware update": "Mise à jour du firmware de démarrage",
"Boot firmware, restarts the Pi when there is one": "Firmware de démarrage, redémarre le Pi s'il y en a une",
"Bot token, from @BotFather": "Jeton du bot, fourni par @BotFather",
"Busiest devices": "Appareils les plus actifs",
"By": "Par",
"CallMeBot API key": "Clé API CallMeBot",
"Cameras": "Caméras",
"Cancel": "Annuler",
"Cannot reach {0}.": "{0} est injoignable.",
"Cannot read the history.": "Impossible de lire l'historique.",
"Cannot read the users, sign in as admin.": "Impossible de lire les utilisateurs, connectez-vous en tant qu'admin.",
"Chain broken at entry {0}": "Chaîne rompue à l'entrée {0}",
"Chain intact": "Chaîne intacte",
"Change password": "Changer le mot de passe",
"Chat id": "ID de chat",
"Check for system updates on {0}?": "Rechercher des mises à jour système sur {0} ?",
"Check for updates": "Rechercher des mises à jour",
"Close": "Fermer",
"Cloud": "Cloud",
"Code from your authenticator app": "Code de votre application d'authentification",
"Colour theme": "Thème de couleur",
"Compare with now": "Comparer avec maintenant",
"Configuration backup": "Sauvegarde de configuration",
"Connection": "Connexion",
"Container update": "Mise à jour des conteneurs",
"Copies elsewhere": "Copies ailleurs",
"Copy these now, they are shown only once:": "Copiez-les maintenant, ils ne s'affichent qu'une fois :",
"Could not read the alert settings.": "Impossible de lire les paramètres d'alerte.",
"Counted": "Compté",
"Current password": "Mot de passe actuel",
"DNS": "DNS",
"DNS Pair Watch for Pi-hole, version {0}, released {1}": "DNS Pair Watch pour Pi-hole, version {0}, publiée le {1}",
"DNS Pair Watch itself, signed releases only": "DNS Pair Watch lui-même, versions signées uniquement",
"DNS answered": "DNS répondu",
"DNS answering": "Réponses DNS",
"DNS availability": "Disponibilité DNS",
"DNS availability of the pair, outages and the time to recover, failovers, failover drills and every maintenance task, with a fingerprint written to the audit trail. Both Pis must be reachable for a complete report.": "Disponibilité DNS de la paire, pannes et temps de rétablissement, basculements, exercices de basculement et chaque tâche de maintenance, avec une empreinte inscrite au journal d'audit. Les deux Pi doivent être joignables pour un rapport complet.",
"DNS not answering": "DNS sans réponse",
"DNS servers": "serveurs DNS",
"DNS stops answering on a Pi": "Le DNS ne répond plus sur un Pi",
"Dark": "Sombre",
"Dashboard": "Tableau de bord",
"Dashboard update": "Mise à jour du tableau de bord",
"Dashboard version": "Version du tableau de bord",
"Day": "Jour",
"Detail": "Détail",
"Device": "Appareil",
"Device {0}": "Appareil {0}",
"Displays": "Écrans",
"Docker containers": "Conteneurs Docker",
"Domains blocked": "Domaines bloqués",
"Download": "Télécharger",
"Download PDF": "Télécharger le PDF",
"Download refused.": "Téléchargement refusé.",
"Download the certificate authority of {0}": "Télécharger l'autorité de certification de {0}",
"Downtime": "Temps d'arrêt",
"Duration": "Durée",
"Each Pi has its own certificate authority, which may only vouch for addresses on your home network. Download it from each Pi with the link above and trust it once on each Mac, iPhone or PC, and the browser never warns again, renewals included. The Help page shows the steps. Changing the port or HTTPS restarts the dashboard on the Pis you save to, and this page then moves to the new address.": "Chaque Pi possède sa propre autorité de certification, qui ne peut garantir que des adresses de votre réseau domestique. Téléchargez-la depuis chaque Pi avec le lien ci-dessus et faites-lui confiance une fois sur chaque Mac, iPhone ou PC : le navigateur ne vous avertira plus, renouvellements compris. L'aide montre les étapes. Changer le port ou HTTPS redémarre le tableau de bord sur les Pi enregistrés, et cette page passe à la nouvelle adresse.",
"Each Pi watches itself and the other one, so an alert still comes when one Pi is down. Every problem gets a back to normal message. Secrets stay on the Pis and show as stars here.": "Chaque Pi se surveille lui-même et l'autre, donc une alerte arrive même quand un Pi est hors service. Chaque problème reçoit un message de retour à la normale. Les secrets restent sur les Pi et s'affichent ici en étoiles.",
"Each one signs you in once in place of a code, if you lose your phone. They are shown only now.": "Chacun vous connecte une fois à la place d'un code si vous perdez votre téléphone. Ils ne s'affichent que maintenant.",
"Edit": "Modifier",
"Email": "E-mail",
"Encrypt before it leaves the Pi": "Chiffrer avant de quitter le Pi",
"Encrypted proxy": "Proxy chiffré",
"Energy last {0} h": "Énergie dernières {0} h",
"Energy today": "Énergie aujourd'hui",
"Enter the code from your authenticator app": "Saisissez le code de votre application d'authentification",
"Ethernet link": "Liaison Ethernet",
"Event": "Événement",
"Every configuration backup, the nightly one at {0} and Back up now, is copied to each destination that is on, and every copy is checked after it arrives. Use at least one destination that is not this Pi's own disk.": "Chaque sauvegarde de configuration, celle de la nuit à {0} et Sauvegarder maintenant, est copiée vers chaque destination activée, et chaque copie est vérifiée à son arrivée. Utilisez au moins une destination autre que le disque de ce Pi.",
"Every saved change keeps a version, the last {0} on each Pi. Secrets never leave the Pi: an exported file has stars instead, and a restore or import keeps the secrets that are set now. Users are not part of it.": "Chaque modification enregistrée garde une version, les {0} dernières sur chaque Pi. Les secrets ne quittent jamais le Pi : un fichier exporté contient des étoiles à la place, et une restauration ou un import conserve les secrets actuels. Les utilisateurs n'en font pas partie.",
"Everyone must sign in before seeing the dashboard": "Chacun doit se connecter avant de voir le tableau de bord",
"Everything from that entry on cannot be trusted.": "À partir de cette entrée, rien n'est fiable.",
"Export CSV": "Exporter en CSV",
"Export JSON lines": "Exporter en lignes JSON",
"Export the settings": "Exporter les paramètres",
"Failover": "Basculement",
"Failover drill": "Exercice de basculement",
"Failover drills": "Exercices de basculement",
"Failovers": "Basculements",
"Fan": "Ventilateur",
"First Pi": "Premier Pi",
"Folder in the cloud": "Dossier dans le cloud",
"Folder in the share": "Dossier dans le partage",
"Folder on that machine": "Dossier sur cette machine",
"Folder on this Pi": "Dossier sur ce Pi",
"Folder on this Pi, under /mnt, /media, /srv, /home or /var/backups": "Dossier sur ce Pi, sous /mnt, /media, /srv, /home ou /var/backups",
"For rsync, add this line to": "Pour rsync, ajoutez cette ligne à",
"Free for personal use. Send \"I allow callmebot to send me messages\" to the CallMeBot number on WhatsApp first, it answers with your API key. The Help page has the steps.": "Gratuit pour un usage personnel. Envoyez d'abord \"I allow callmebot to send me messages\" au numéro CallMeBot sur WhatsApp, il répond avec votre clé API. L'aide montre les étapes.",
"Friday": "Vendredi",
"From": "De",
"Gravity status": "État de gravity",
"Gravity was updated less than 5 minutes ago": "Gravity a été mis à jour il y a moins de 5 minutes",
"HAT board": "Carte HAT",
"Hardware": "Matériel",
"Help": "Aide",
"Import a file": "Importer un fichier",
"Input voltage": "Tension d'entrée",
"Install all system updates on {0} now?": "Installer toutes les mises à jour système sur {0} maintenant ?",
"Install system updates": "Installer les mises à jour système",
"Integrations": "Intégrations",
"It is also copied to every backup destination that is on.": "Elle est aussi copiée vers chaque destination de sauvegarde activée.",
"It is off the network for about a minute while {0} answers DNS. It only restarts if {1} is answering DNS. Restart the other Pi only after this one is back.": "Il est hors réseau environ une minute pendant que {0} répond au DNS. Il ne redémarre que si {1} répond au DNS. Redémarrez l'autre Pi seulement quand celui-ci est revenu.",
"It pulls newer images for every container managed by Docker Compose and restarts the ones that changed. If Pi-hole runs in a container, its DNS stops for a moment while {0} answers. It only starts if {1} is answering DNS.": "Cela tire des images plus récentes pour chaque conteneur géré par Docker Compose et redémarre ceux qui ont changé. Si Pi-hole tourne dans un conteneur, son DNS s'arrête un instant pendant que {0} répond. Cela ne démarre que si {1} répond au DNS.",
"It restarts the nebula-sync container, which copies the settings, lists and local DNS records from {0} to {1} at once instead of waiting for its schedule. Pi-hole on {2} may pause for a few seconds while the copy is applied. It only starts if {3} is answering DNS.": "Cela redémarre le conteneur nebula-sync, qui copie aussitôt paramètres, listes et enregistrements DNS locaux de {0} vers {1} au lieu d'attendre son planning. Pi-hole sur {2} peut faire une pause de quelques secondes pendant la copie. Cela ne démarre que si {3} répond au DNS.",
"It restarts the proxy, which takes a few seconds, and checks that DNS answers. If it does not, the previous servers are put back. It only starts if {0} is answering DNS.": "Cela redémarre le proxy, ce qui prend quelques secondes, et vérifie que le DNS répond. Sinon, les serveurs précédents sont remis. Cela ne démarre que si {0} répond au DNS.",
"It writes the new firmware during a restart, so {0} is off the network for about a minute while {1} answers DNS. Do not cut its power during that restart. It only starts if {2} is answering DNS.": "Le nouveau firmware s'écrit pendant un redémarrage, {0} est donc hors réseau environ une minute pendant que {1} répond au DNS. Ne coupez pas l'alimentation pendant ce redémarrage. Cela ne démarre que si {2} répond au DNS.",
"Its DNS stops for a minute or two while {0} answers. It only starts if {1} is answering DNS. Upgrade the other Pi only after this one shows done.": "Son DNS s'arrête une à deux minutes pendant que {0} répond. Cela ne démarre que si {1} répond au DNS. Mettez à niveau l'autre Pi seulement quand celui-ci affiche terminé.",
"Keep the newest, per Pi": "Garder les plus récentes, par Pi",
"Keep these recovery codes somewhere safe.": "Conservez ces codes de récupération en lieu sûr.",
"Keeps asking for": "Demande sans cesse",
"Key": "Clé",
"Language": "Langue",
"Last changed": "Dernière modification",
"Last configuration backup": "Dernière sauvegarde de configuration",
"Last gravity update": "Dernière mise à jour de gravity",
"Last lookup time": "Dernier temps de résolution",
"Last sample": "Dernière mesure",
"Last task": "Dernière tâche",
"Let the encrypted proxy on {0} use only {1}?": "Laisser le proxy chiffré de {0} n'utiliser que {1} ?",
"Light": "Clair",
"Lists on both Pis": "Listes sur les deux Pi",
"Loading…": "Chargement…",
"Locked after wrong passwords:": "Bloqué après des mots de passe erronés :",
"Long periods show hourly averages. The highest value in the legend is the true peak.": "Les longues périodes montrent des moyennes horaires. La valeur la plus haute de la légende est le vrai pic.",
"Looking…": "Recherche…",
"Lookup time for a new name, {0} (ms)": "Temps de résolution d'un nouveau nom, {0} (ms)",
"Machine": "Machine",
"Maintenance": "Maintenance",
"Maintenance and changes": "Maintenance et modifications",
"Maintenance window": "Fenêtre de maintenance",
"Make a configuration backup of {0} now?": "Faire une sauvegarde de configuration de {0} maintenant ?",
"Make a new certificate on the ticked Pis? Do this after their addresses change. A certificate you installed yourself is replaced, and your browser will ask you once again to accept each Pi.": "Créer un nouveau certificat sur les Pi cochés ? Faites-le après un changement d'adresse. Un certificat installé par vous est remplacé, et votre navigateur vous demandera à nouveau d'accepter chaque Pi.",
"Make a new metrics token": "Créer un nouveau jeton de métriques",
"Make a new metrics token on both Pis? A token made earlier stops working.": "Créer un nouveau jeton de métriques sur les deux Pi ? Un jeton créé avant cesse de fonctionner.",
"Make new certificates": "Créer de nouveaux certificats",
"Measured": "Mesuré",
"Memory": "Mémoire",
"Memory type and speed": "Type et vitesse de mémoire",
"Menu": "Menu",
"Model": "Modèle",
"Monday": "Lundi",
"Month": "Mois",
"My account": "Mon compte",
"NAS address": "Adresse du NAS",
"NAS password": "Mot de passe du NAS",
"NAS share": "Partage NAS",
"NAS share (SMB)": "Partage NAS (SMB)",
"NAS user": "Utilisateur du NAS",
"NOT answering": "NE répond PAS",
"Name": "Nom",
"Name it asks for": "Nom demandé",
"Network": "Réseau",
"Network ports": "Ports réseau",
"New password": "Nouveau mot de passe",
"New password again": "Confirmer le nouveau mot de passe",
"No answer from the Pis.": "Pas de réponse des Pi.",
"No channel is switched on and saved yet.": "Aucun canal n'est encore activé et enregistré.",
"No data in this period.": "Aucune donnée sur cette période.",
"No destinations yet. Add one below.": "Aucune destination. Ajoutez-en une ci-dessous.",
"No device keeps hammering a blocked name in this period.": "Aucun appareil ne martèle un nom bloqué sur cette période.",
"No differences.": "Aucune différence.",
"No outages or restarts in this period.": "Aucune panne ni redémarrage sur cette période.",
"No query counts for this period.": "Aucun décompte de requêtes pour cette période.",
"No saved versions yet. The next change in Settings, Alerts, Backups, Maintenance or Integrations makes the first.": "Aucune version enregistrée. La prochaine modification dans Paramètres, Alertes, Sauvegardes, Maintenance ou Intégrations crée la première.",
"No tests in this period yet.": "Pas encore de tests sur cette période.",
"Noisy devices in this period": "Appareils bavards sur cette période",
"Not affiliated with or endorsed by Pi-hole LLC. Pi-hole is a registered trademark of Pi-hole LLC.": "Ni affilié à Pi-hole LLC ni approuvé par elle. Pi-hole est une marque déposée de Pi-hole LLC.",
"OS": "Système",
"Off. Add a code from Microsoft Authenticator, or any authenticator app, to your password.": "Désactivée. Ajoutez à votre mot de passe un code de Microsoft Authenticator ou d'une autre application d'authentification.",
"On": "Activé",
"On.": "Activée.",
"Open Microsoft Authenticator, choose Add account, Other account, and scan this code. Or choose Enter code manually and type the key below it.": "Ouvrez Microsoft Authenticator, choisissez Ajouter un compte, Autre compte, et scannez ce code. Ou choisissez Entrer le code manuellement et tapez la clé indiquée dessous.",
"Opens the Pi-hole web interface of {0}": "Ouvre l'interface web Pi-hole de {0}",
"Opens your computer's own terminal with ssh {0}": "Ouvre le terminal de votre ordinateur avec ssh {0}",
"Outages and restarts in this period": "Pannes et redémarrages sur cette période",
"Outages, restarts and failovers in this period": "Pannes, redémarrages et basculements sur cette période",
"Outages, restarts and failovers in this period ({0}, DNS down {1} in total)": "Pannes, redémarrages et basculements sur cette période ({0}, DNS en panne {1} au total)",
"PCIe devices": "Appareils PCIe",
"Passphrase, at least {0} characters, keep it somewhere safe": "Phrase secrète, au moins {0} caractères, à conserver en lieu sûr",
"Password": "Mot de passe",
"Password, empty keeps the current one": "Mot de passe, vide garde l'actuel",
"Password, to switch it off": "Mot de passe, pour la désactiver",
"Peripherals": "Périphériques",
"Pi": "Pi",
"Pi-hole": "Pi-hole",
"Pi-hole forwards to": "Pi-hole transfère vers",
"Pi-hole keeps queries since {0}, so the count starts there": "Pi-hole garde les requêtes depuis le {0}, le décompte commence donc là",
"Pi-hole runs in Docker, update it by pulling a new image": "Pi-hole tourne dans Docker, mettez-le à jour en tirant une nouvelle image",
"Pi-hole sync": "Synchronisation Pi-hole",
"Pi-hole upgrade": "Mise à niveau de Pi-hole",
"Pi-hole versions": "Versions de Pi-hole",
"Port": "Port",
"Power and cooling": "Alimentation et refroidissement",
"Power draw now": "Consommation actuelle",
"Power source": "Source d'alimentation",
"Processor": "Processeur",
"Protocol": "Protocole",
"Proxy servers": "Serveurs proxy",
"Proxy servers change": "Changement des serveurs proxy",
"Public DNS services seen from your line, encrypted (what the Pis use)": "Services DNS publics vus depuis votre ligne, chiffrés (ce qu'utilisent les Pi)",
"Public DNS services seen from your line, ordinary DNS on port {0} (for comparison)": "Services DNS publics vus depuis votre ligne, DNS ordinaire sur le port {0} (pour comparaison)",
"QR code for your authenticator app": "Code QR pour votre application d'authentification",
"Queries": "Requêtes",
"Queries over time": "Requêtes dans le temps",
"Queries, {0}": "Requêtes, {0}",
"Quiet period between alerts of the same kind, minutes": "Période de silence entre alertes du même type, minutes",
"Reading the settings of both Pis…": "Lecture des paramètres des deux Pi…",
"Reading…": "Lecture…",
"Receiver, for example Wazuh, Splunk or Graylog": "Récepteur, par exemple Wazuh, Splunk ou Graylog",
"Red marks along the bottom are tests that got no answer. Encrypted answering while ordinary DNS fails means something on the line is blocking DNS, not that the service is down.": "Les marques rouges en bas sont des tests sans réponse. Si le chiffré répond alors que le DNS ordinaire échoue, quelque chose sur la ligne bloque le DNS, le service n'est pas en panne.",
"Refresh": "Actualiser",
"Refreshing…": "Actualisation…",
"Refused.": "Refusé.",
"Remind about a problem that lasts, every so many hours": "Rappeler un problème persistant, toutes les tant d'heures",
"Remove": "Supprimer",
"Remove the user {0} from both Pis?": "Supprimer l'utilisateur {0} des deux Pi ?",
"Report": "Rapport",
"Reset": "Réinitialiser",
"Restart": "Redémarrer",
"Restart when the updates need it": "Redémarrer quand les mises à jour l'exigent",
"Restart {0} now?": "Redémarrer {0} maintenant ?",
"Restore": "Restaurer",
"Restore the same on the other Pi, or import an exported file there, so both stay alike.": "Restaurez la même chose sur l'autre Pi, ou importez-y un fichier exporté, pour que les deux restent identiques.",
"Restore the settings saved then on {0}? The current settings are kept as a version first, so you can go back.": "Restaurer les paramètres enregistrés alors sur {0} ? Les paramètres actuels sont d'abord conservés comme version, vous pouvez donc revenir en arrière.",
"Restored {0} on {1}.": "{0} restauré sur {1}.",
"Result": "Résultat",
"Role": "Rôle",
"Role, shown in short labels": "Rôle, affiché dans les libellés courts",
"Run a failover drill on {0} now?": "Lancer un exercice de basculement sur {0} maintenant ?",
"SD card": "Carte SD",
"SD card condition": "État de la carte SD",
"SD card details": "Détails de la carte SD",
"SD card writes": "Écritures carte SD",
"SMTP server": "Serveur SMTP",
"SSD": "SSD",
"SSD details": "Détails du SSD",
"SSD errors": "Erreurs SSD",
"SSD wear": "Usure du SSD",
"SSD writes": "Écritures SSD",
"SSH user, for the Terminal button": "Utilisateur SSH, pour le bouton Terminal",
"Saturday": "Samedi",
"Save": "Enregistrer",
"Save settings": "Enregistrer les paramètres",
"Save to": "Enregistrer sur",
"Save to both Pis": "Enregistrer sur les deux Pi",
"Saved": "Enregistré",
"Saved on both Pis, so the same users work everywhere. Viewers see the dashboard, operators also run tasks, admins also change settings and users and read the audit trail. Five wrong passwords lock a user for 15 minutes.": "Enregistré sur les deux Pi, pour que les mêmes utilisateurs fonctionnent partout. Les lecteurs voient le tableau de bord, les opérateurs lancent aussi des tâches, les admins modifient aussi paramètres et utilisateurs et lisent le journal d'audit. Cinq mots de passe erronés bloquent un utilisateur 15 minutes.",
"Saving needs an admin. Save to both Pis so they show the same dashboard.": "L'enregistrement nécessite un admin. Enregistrez sur les deux Pi pour qu'ils affichent le même tableau de bord.",
"Saving…": "Enregistrement…",
"Scrape": "Collecter",
"Second Pi": "Second Pi",
"Security": "Sécurité",
"Send a test": "Envoyer un test",
"Send alerts": "Envoyer des alertes",
"Send every audit entry by syslog (RFC {0})": "Envoyer chaque entrée d'audit par syslog (RFC {0})",
"Sending a test from {0}…": "Envoi d'un test depuis {0}…",
"Server": "Serveur",
"Serving the network": "Sert le réseau",
"Set up two factor sign in": "Configurer la connexion à deux facteurs",
"Setting": "Paramètre",
"Settings": "Paramètres",
"Settings history": "Historique des paramètres",
"Settings on both Pis": "Paramètres sur les deux Pi",
"Share": "Partage",
"Shared address (keepalived), leave empty if you do not use one": "Adresse partagée (keepalived), laissez vide si vous n'en utilisez pas",
"Show": "Afficher",
"Sign in": "Se connecter",
"Sign in as admin first.": "Connectez-vous d'abord en tant qu'admin.",
"Sign in as admin to make new certificates.": "Connectez-vous en tant qu'admin pour créer de nouveaux certificats.",
"Sign in as admin to save the settings.": "Connectez-vous en tant qu'admin pour enregistrer les paramètres.",
"Sign in to continue on {0}.": "Connectez-vous pour continuer sur {0}.",
"Sign out": "Se déconnecter",
"Signed in as": "Connecté en tant que",
"Signing in asks for the code from your authenticator app.": "La connexion demande le code de votre application d'authentification.",
"Signing in…": "Connexion…",
"Signs you in on both Pis for 12 hours.": "Vous connecte sur les deux Pi pour 12 heures.",
"Signs you in on both Pis for {0} hours.": "Vous connecte sur les deux Pi pour {0} heures.",
"Signs you in on both Pis for {0} hours. After the update from the shared PIN, sign in as admin with the old PIN and choose a password.": "Vous connecte sur les deux Pi pour {0} heures. Après la mise à jour depuis le code PIN commun, connectez-vous en tant qu'admin avec l'ancien PIN et choisissez un mot de passe.",
"Start, local time of the Pis": "Début, heure locale des Pi",
"Status": "État",
"Storage health": "État du stockage",
"Sunday": "Dimanche",
"Switch off": "Désactiver",
"Switch off two factor sign in for {0} on both Pis? Do this when they lost their phone and their recovery codes. They can set it up again after signing in.": "Désactiver la connexion à deux facteurs pour {0} sur les deux Pi ? Faites-le si le téléphone et les codes de récupération sont perdus. Elle pourra être reconfigurée après la connexion.",
"Switch on": "Activer",
"Sync now": "Synchroniser maintenant",
"Sync tool (nebula-sync)": "Outil de synchronisation (nebula-sync)",
"Sync with nebula-sync": "Synchronisation avec nebula-sync",
"Sync {0} to its replicas with nebula-sync now?": "Synchroniser {0} vers ses réplicas avec nebula-sync maintenant ?",
"Syslog to a SIEM": "Syslog vers un SIEM",
"System": "Système",
"System disk used": "Disque système utilisé",
"System packages": "Paquets système",
"System update": "Mise à jour système",
"System updates": "Mises à jour système",
"Temperature": "Température",
"Temperatures": "Températures",
"Temperatures (°C)": "Températures (°C)",
"Terminal": "Terminal",
"Test from {0}": "Tester depuis {0}",
"Test the backup destination {0} from {1}?\n\nA small test file is copied there, checked and removed again.": "Tester la destination de sauvegarde {0} depuis {1} ?\n\nUn petit fichier de test y est copié, vérifié puis supprimé.",
"That code is not right, wait for the next one": "Ce code n'est pas correct, attendez le suivant",
"That file is not a settings file.": "Ce fichier n'est pas un fichier de paramètres.",
"That version compared with now": "Cette version comparée à maintenant",
"The Help page shows how to set up a NAS share, rsync and a cloud remote such as SharePoint.": "L'aide montre comment configurer un partage NAS, rsync et un remote cloud comme SharePoint.",
"The Pi refused the request.": "Le Pi a refusé la demande.",
"The Pi that does not serve the network goes first. The other starts later and only if the first finished in good health and answers DNS, otherwise it skips this window and an alert says why. Every task keeps the usual safeguards.": "Le Pi qui ne sert pas le réseau passe en premier. L'autre commence plus tard et seulement si le premier a fini en bonne santé et répond au DNS, sinon il saute cette fenêtre et une alerte dit pourquoi. Chaque tâche garde les protections habituelles.",
"The Pi that serves the network starts this many minutes later": "Le Pi qui sert le réseau commence autant de minutes plus tard",
"The SSD or SD card shows wear or errors": "Le SSD ou la carte SD montre de l'usure ou des erreurs",
"The address your router hands out as DNS server and that moves to the other Pi when one fails. The dashboard shows which Pi holds it.": "L'adresse que votre routeur distribue comme serveur DNS et qui passe à l'autre Pi quand l'un tombe en panne. Le tableau de bord indique quel Pi la détient.",
"The alarm temperature must be higher than the warning.": "La température d'alarme doit être supérieure à l'avertissement.",
"The current password is wrong": "Le mot de passe actuel est incorrect",
"The dashboard restarts with the new connection settings. This page moves to {0} in 10 seconds.": "Le tableau de bord redémarre avec les nouveaux paramètres de connexion. Cette page passe à {0} dans 10 secondes.",
"The details are not available yet. They arrive with the next reading of both Pis, at most 5 minutes after the update.": "Les détails ne sont pas encore disponibles. Ils arrivent avec la prochaine lecture des deux Pi, au plus 5 minutes après la mise à jour.",
"The maintenance window finished, failed or was skipped": "La fenêtre de maintenance s'est terminée, a échoué ou a été sautée",
"The other Pi stops answering DNS": "L'autre Pi ne répond plus au DNS",
"The shared address moves to another Pi": "L'adresse partagée passe à un autre Pi",
"The test uses the settings saved on {0}, so save first.": "Le test utilise les paramètres enregistrés sur {0}, enregistrez donc d'abord.",
"The two Pis have different settings. These are the settings of the Pi this page came from. Saving to both makes them the same.": "Les deux Pi ont des paramètres différents. Voici ceux du Pi d'où vient cette page. Enregistrer sur les deux les rend identiques.",
"The two Pis have different users. Saving a user writes it to both.": "Les deux Pi ont des utilisateurs différents. Enregistrer un utilisateur l'écrit sur les deux.",
"The two new passwords do not match.": "Les deux nouveaux mots de passe ne correspondent pas.",
"The {0} digit code the app now shows": "Le code à {0} chiffres que l'application affiche",
"This Pi is busy with another task right now": "Ce Pi est occupé par une autre tâche",
"This dashboard asks everyone to sign in first.": "Ce tableau de bord demande à chacun de se connecter d'abord.",
"This only refreshes the package lists, nothing is installed.": "Cela actualise seulement les listes de paquets, rien n'est installé.",
"This runs apt full-upgrade and can take several minutes. It only starts if {0} is answering DNS. Some updates need a restart afterwards, the card will say so.": "Cela lance apt full-upgrade et peut prendre plusieurs minutes. Cela ne démarre que si {0} répond au DNS. Certaines mises à jour demandent ensuite un redémarrage, la carte l'indiquera.",
"Throttling now": "Bridage actuel",
"Thursday": "Jeudi",
"Tick at least one Pi that has an address.": "Cochez au moins un Pi qui a une adresse.",
"Time": "Heure",
"To, several separated by commas": "À, plusieurs séparés par des virgules",
"Too many wrong attempts, try again in 15 minutes": "Trop de tentatives erronées, réessayez dans 15 minutes",
"Top blocked domains": "Domaines les plus bloqués",
"Topic, hard to guess": "Sujet, difficile à deviner",
"Tuesday": "Mardi",
"Two factor": "Deux facteurs",
"Two factor sign in": "Connexion à deux facteurs",
"USB devices": "Appareils USB",
"Unlock now": "Débloquer maintenant",
"Until": "Jusqu'à",
"Up for": "Actif depuis",
"Update DNS Pair Watch on {0} to version {1}?": "Mettre à jour DNS Pair Watch sur {0} vers la version {1} ?",
"Update automatically in this window": "Mettre à jour automatiquement dans cette fenêtre",
"Update boot firmware": "Mettre à jour le firmware de démarrage",
"Update containers": "Mettre à jour les conteneurs",
"Update dashboard": "Mettre à jour le tableau de bord",
"Update gravity now": "Mettre à jour gravity maintenant",
"Update gravity on {0} now? It takes a few minutes and DNS keeps working meanwhile.": "Mettre à jour gravity sur {0} maintenant ? Cela prend quelques minutes et le DNS continue de fonctionner.",
"Update the Docker containers on {0} now?": "Mettre à jour les conteneurs Docker sur {0} maintenant ?",
"Update the boot firmware of {0} now?": "Mettre à jour le firmware de démarrage de {0} maintenant ?",
"Updated {0} · cannot reach {1} · refreshes every minute": "Mis à jour {0} · {1} injoignable · actualisé chaque minute",
"Updated {0} · refreshes every minute": "Mis à jour {0} · actualisé chaque minute",
"Updates": "Mises à jour",
"Updating…": "Mise à jour…",
"Upgrade Pi-hole": "Mettre à niveau Pi-hole",
"Upgrade Pi-hole on {0} now?": "Mettre à niveau Pi-hole sur {0} maintenant ?",
"Use HTTPS (encrypted)": "Utiliser HTTPS (chiffré)",
"Use Telegram": "Utiliser Telegram",
"Use WhatsApp": "Utiliser WhatsApp",
"Use email": "Utiliser l'e-mail",
"Use ntfy": "Utiliser ntfy",
"User": "Utilisateur",
"User name": "Nom d'utilisateur",
"Users": "Utilisateurs",
"Version {0}, {1}": "Version {0}, {1}",
"Warning, shown red and bold from": "Avertissement, en rouge et gras à partir de",
"Wednesday": "Mercredi",
"What": "Quoi",
"What differs between the two Pis": "Ce qui diffère entre les deux Pi",
"What to do": "Que faire",
"What usually causes it": "Ce qui le cause généralement",
"What, after a configuration backup": "Quoi, après une sauvegarde de configuration",
"WhatsApp, through CallMeBot": "WhatsApp, via CallMeBot",
"When": "Quand",
"When to send": "Quand envoyer",
"Wi-Fi": "Wi-Fi",
"Working it out…": "Calcul en cours…",
"Wrong user name or password": "Nom d'utilisateur ou mot de passe incorrect",
"You signed in with the old shared PIN. Choose a proper password now, at least 8 characters.": "Vous vous êtes connecté avec l'ancien PIN commun. Choisissez maintenant un vrai mot de passe d'au moins 8 caractères.",
"Your browser will ask you once per Pi to accept its certificate.": "Votre navigateur vous demandera une fois par Pi d'accepter son certificat.",
"Your number with country code": "Votre numéro avec l'indicatif du pays",
"Your password changed. Sign in with the new one.": "Votre mot de passe a changé. Connectez-vous avec le nouveau.",
"Your session on {0} ended, sign in again.": "Votre session sur {0} a expiré, reconnectez-vous.",
"a Pi 4 cannot measure it": "un Pi 4 ne peut pas le mesurer",
"a connectivity check or an encrypted DNS server, blocked by a DNS bypass list": "un test de connectivité ou un serveur DNS chiffré, bloqué par une liste anti-contournement",
"a destination…": "une destination…",
"a folder on this Pi (USB stick, second disk)": "un dossier sur ce Pi (clé USB, second disque)",
"a network scanner sweeping every address, for example Home Assistant's Nmap Tracker": "un scanner réseau qui balaie chaque adresse, par exemple le Nmap Tracker de Home Assistant",
"admin": "admin",
"ads inside an app, a smart TV or a game": "publicités dans une application, une TV connectée ou un jeu",
"alerts": "alertes",
"all steps done": "toutes les étapes terminées",
"allow and deny rules": "règles d'autorisation et de refus",
"allowed": "autorisé",
"an app keeps retrying an address that is blocked": "une application réessaie sans cesse une adresse bloquée",
"an older version, update this Pi": "une ancienne version, mettez ce Pi à jour",
"and {0} more": "et {0} de plus",
"another machine (rsync over ssh)": "autre machine (rsync via ssh)",
"answering": "répond",
"applied {0}": "appliqué {0}",
"backup destinations": "destinations de sauvegarde",
"blocked": "bloqué",
"blocklist sizes differ until the next gravity run": "la taille des listes diffère jusqu'au prochain gravity",
"blocklists": "listes de blocage",
"both Pis claim {0}": "les deux Pi revendiquent {0}",
"cannot reach": "injoignable",
"certificate from its own CA": "certificat de sa propre autorité",
"changed": "modifié",
"cloud (rclone: SharePoint, OneDrive, Google Drive, S{0}…)": "cloud (rclone : SharePoint, OneDrive, Google Drive, S{0}…)",
"copied {0}": "copié {0}",
"counting…": "décompte…",
"crash reports retried after the block, often Home Assistant diagnostics or an app's crash reporting": "rapports de plantage renvoyés après le blocage, souvent les diagnostics de Home Assistant ou les rapports d'une application",
"done": "terminé",
"done {0}": "terminé {0}",
"done, restarted and answering DNS": "terminé, redémarré et répond au DNS",
"down for part of the hour": "en panne une partie de l'heure",
"drifted": "divergentes",
"drifted since {0}": "divergent depuis {0}",
"error {0}: {1}": "erreur {0} : {1}",
"every day": "chaque jour",
"every day at {0}": "chaque jour à {0}",
"every hour at minute {0}": "chaque heure à la minute {0}",
"every {0} hours": "toutes les {0} heures",
"every {0} minutes": "toutes les {0} minutes",
"failed": "échec",
"failed {0}": "échec {0}",
"fastest": "le plus rapide",
"find which app it is and switch off its reporting, or allow the name if something stops working": "trouvez l'application et désactivez ses rapports, ou autorisez le nom si quelque chose ne fonctionne plus",
"firmware updates come only from the drive's maker": "les mises à jour du firmware viennent seulement du fabricant du disque",
"for Pi-hole": "pour Pi-hole",
"groups": "groupes",
"handover in {0}, back on this Pi {1} after keepalived resumed": "bascule en {0}, retour sur ce Pi {1} après la reprise de keepalived",
"handover in {0}, {1} stays on the other Pi (keepalived without preemption), DNS answers": "bascule en {0}, {1} reste sur l'autre Pi (keepalived sans préemption), le DNS répond",
"harmless, nothing to do": "inoffensif, rien à faire",
"harmless, the ad stays blank": "inoffensif, la publicité reste vide",
"harmless, the app works without it": "inoffensif, l'application fonctionne sans",
"holds {0}": "détient {0}",
"iCloud Private Relay, which Pi-hole blocks so it can keep filtering": "Relais privé iCloud, que Pi-hole bloque pour continuer à filtrer",
"idle": "inactif",
"if the device thinks it is offline, allow just this name, which does not let it get round Pi-hole": "si l'appareil se croit hors ligne, autorisez seulement ce nom, cela ne contourne pas Pi-hole",
"imported from a file": "importé depuis un fichier",
"in step": "identiques",
"intact": "intact",
"integrations": "intégrations",
"keepalived pauses here, so {0} should take over {1} within seconds. The drill times how long until DNS answers there, then resumes keepalived here. DNS keeps answering throughout, except for those seconds. It only starts if {2} is answering DNS.": "keepalived se met en pause ici, {0} devrait donc reprendre {1} en quelques secondes. L'exercice mesure le temps jusqu'à ce que le DNS y réponde, puis relance keepalived ici. Le DNS répond tout du long, sauf pendant ces secondes. Cela ne démarre que si {2} répond au DNS.",
"last 12 hours": "12 dernières heures",
"last 14 days": "14 derniers jours",
"last 24 hours": "24 dernières heures",
"last 3 days": "3 derniers jours",
"last 3 months": "3 derniers mois",
"last 6 hours": "6 dernières heures",
"last 6 months": "6 derniers mois",
"last 7 days": "7 derniers jours",
"last good run {0}": "dernière exécution réussie {0}",
"last month": "dernier mois",
"last sync failed {0} ({1} ago)": "dernière synchronisation échouée {0} (il y a {1})",
"last sync {0} ({1} ago)": "dernière synchronisation {0} (il y a {1})",
"last update failed": "dernière mise à jour échouée",
"last year": "dernière année",
"local DNS records": "enregistrements DNS locaux",
"look for an analytics or usage data switch in that device or app": "cherchez un réglage d'analyse ou de données d'utilisation dans cet appareil ou cette application",
"made by {0}": "fabriqué par {0}",
"maintenance window": "fenêtre de maintenance",
"narrow the scan to the devices you track, or add -n to nmap's options so it skips the names": "limitez le scan aux appareils suivis, ou ajoutez -n aux options de nmap pour ignorer les noms",
"nebula-sync": "nebula-sync",
"nebula-sync copies the master to the backup. If something stays different after a sync, it is usually set on the backup by hand, or nebula-sync does not copy that part.": "nebula-sync copie le maître vers le secours. Si une différence subsiste après une synchronisation, elle a généralement été définie à la main sur le secours, ou nebula-sync ne copie pas cette partie.",
"nebula-sync fails": "nebula-sync échoue",
"nebula-sync is not running": "nebula-sync ne tourne pas",
"new certificate made": "nouveau certificat créé",
"no Pi holds {0}": "aucun Pi ne détient {0}",
"no SD card": "pas de carte SD",
"no SSD": "pas de SSD",
"no answer from the Pis, or they run an older version": "pas de réponse des Pi, ou ils utilisent une ancienne version",
"no certificate yet, one is made when you switch HTTPS on": "pas encore de certificat, il est créé quand vous activez HTTPS",
"no data (Pi off, restarting or unreachable)": "aucune donnée (Pi éteint, en redémarrage ou injoignable)",
"no data yet": "pas encore de données",
"no good run in the last 2 days": "aucune exécution réussie ces 2 derniers jours",
"no live counts from this Pi": "pas de décompte en direct de ce Pi",
"no nebula-sync seen": "aucun nebula-sync trouvé",
"no reading": "aucune mesure",
"no recent data": "pas de données récentes",
"no run yet": "aucune exécution",
"no schedule, syncs only when started": "pas de planning, synchronise seulement au démarrage",
"no shared address set, see Settings": "aucune adresse partagée, voir Paramètres",
"no sync in its recent log": "aucune synchronisation dans son journal récent",
"no sync log found": "aucun journal de synchronisation",
"none": "aucun",
"none connected": "aucun connecté",
"none reported": "aucun signalé",
"none set, see Backups": "aucune définie, voir Sauvegardes",
"none yet": "pas encore",
"not answering": "ne répond pas",
"not managed by Compose": "non géré par Compose",
"not measured": "non mesuré",
"not measured on this machine": "non mesuré sur cette machine",
"not readable": "illisible",
"not reported on this machine": "non signalé sur cette machine",
"not seen": "non trouvé",
"not set": "non défini",
"not set up": "non configuré",
"not set up, add its address in Settings": "non configuré, ajoutez son adresse dans Paramètres",
"not signed in as admin here": "pas connecté en tant qu'admin ici",
"not signed in here": "pas connecté ici",
"nothing plugged in": "rien de branché",
"now": "maintenant",
"of checks, {0}": "des vérifications, {0}",
"of the ssh user on that machine:": "de l'utilisateur ssh sur cette machine :",
"off": "désactivé",
"ok": "ok",
"older self made certificate, make a new one to use the CA": "ancien certificat auto-signé, créez-en un nouveau pour utiliser l'autorité",
"on": "activé",
"only on {0}:": "seulement sur {0} :",
"open it once to accept its certificate": "ouvrez-le une fois pour accepter son certificat",
"operator": "opérateur",
"or pick dates": "ou choisir des dates",
"passed {0}": "réussi {0}",
"queued": "en attente",
"rclone remote, as set up with rclone config": "remote rclone, tel que configuré avec rclone config",
"receives from {0} through nebula-sync": "reçoit de {0} via nebula-sync",
"refused": "refusé",
"removed": "supprimé",
"restart needed": "redémarrage nécessaire",
"restarting": "redémarrage",
"restored version {0}": "version {0} restaurée",
"running {0}": "en cours {0}",
"runs an older version, update it": "utilise une ancienne version, mettez-le à jour",
"save first, then test": "enregistrez d'abord, puis testez",
"saved": "enregistré",
"saved with the new password": "enregistré avec le nouveau mot de passe",
"sends everything to {0}, {1}": "envoie tout à {0}, {1}",
"sends the chosen parts to {0}, {1}": "envoie les parties choisies à {0}, {1}",
"sent": "envoyé",
"serving": "sert",
"set up the other Pi first, these tasks need it to answer DNS meanwhile": "configurez d'abord l'autre Pi, ces tâches en ont besoin pour répondre au DNS entre-temps",
"settings: {0}": "paramètres : {0}",
"show what": "voir quoi",
"showing today since midnight, as counted at {0}": "affiche aujourd'hui depuis minuit, compté à {0}",
"sign in to see": "connectez-vous pour voir",
"sign in to see this Pi": "connectez-vous pour voir ce Pi",
"signed in": "connecté",
"skipped": "sauté",
"skipped {0}": "sauté {0}",
"so far this month": "jusqu'ici ce mois-ci",
"ssh port": "port ssh",
"ssh user on that machine": "utilisateur ssh sur cette machine",
"still the old PIN": "encore l'ancien PIN",
"switch off Private Relay for this Wi-Fi on the iPhone or Mac, or ignore it": "désactivez le Relais privé pour ce Wi-Fi sur l'iPhone ou le Mac, ou ignorez-le",
"synced {0}": "synchronisé {0}",
"telemetry or usage reporting": "télémétrie ou rapports d'utilisation",
"test passed {0}": "test réussi {0}",
"that version": "cette version",
"the Netflix app sending its logs": "l'application Netflix envoie ses journaux",
"the Pis cannot read the query database yet": "les Pi ne peuvent pas encore lire la base de requêtes",
"the UGREEN NAS cloud service": "le service cloud du NAS UGREEN",
"the code does not match, check the time on your phone and try the next code": "le code ne correspond pas, vérifiez l'heure de votre téléphone et essayez le code suivant",
"the device looking for an encrypted DNS server on your network (DDR), blocked on purpose": "l'appareil cherche un serveur DNS chiffré sur votre réseau (DDR), bloqué exprès",
"the line was changed, removed or put in": "la ligne a été modifiée, supprimée ou insérée",
"the port, not the drive, sets this limit": "c'est le port, pas le disque, qui fixe cette limite",
"this Pi cannot read the query database yet, run the installer once more": "ce Pi ne peut pas encore lire la base de requêtes, relancez l'installateur",
"this page is version {0}, update this Pi": "cette page est en version {0}, mettez ce Pi à jour",
"to": "au",
"turn off Share Analytics in the device's privacy settings": "désactivez Partager les analyses dans les réglages de confidentialité de l'appareil",
"turn off UGREENlink in UGOS if you do not use remote access": "désactivez UGREENlink dans UGOS si vous n'utilisez pas l'accès à distance",
"turn off diagnostics or crash reporting on that device, then restart it": "désactivez les diagnostics ou les rapports de plantage sur cet appareil, puis redémarrez-le",
"two factor switched off": "deux facteurs désactivés",
"unreachable": "injoignable",
"up to date": "à jour",
"up {0}": "actif depuis {0}",
"updating since {0}": "mise à jour depuis {0}",
"upgrade available": "mise à niveau disponible",
"valid until {0}": "valable jusqu'au {0}",
"version {0} is out": "la version {0} est sortie",
"version {0}, {1}": "version {0}, {1}",
"viewer": "lecteur",
"waiting for both Pis": "en attente des deux Pi",
"waiting for the other Pi to finish": "en attente de la fin de l'autre Pi",
"what is new": "nouveautés",
"with the metrics token as a Bearer token": "avec le jeton de métriques comme jeton Bearer",
"you are a viewer, an operator or admin can run these": "vous êtes lecteur, un opérateur ou un admin peut les lancer",
"your own certificate": "votre propre certificat",
"{0} ({1} ago)": "{0} (il y a {1})",
"{0} GB a day on average": "{0} Go par jour en moyenne",
"{0} GB since {1}": "{0} Go depuis le {1}",
"{0} GB today": "{0} Go aujourd'hui",
"{0} TB written in total": "{0} To écrits au total",
"{0} Wh (average {1} W)": "{0} Wh (moyenne {1} W)",
"{0} addresses looked up by name": "{0} adresses recherchées par nom",
"{0} alarm": "{0} alarme",
"{0} days powered on": "{0} jours sous tension",
"{0} differ": "{0} diffèrent",
"{0} downloads the latest release from GitHub and installs it, keeping your settings, users, audit trail and history. It installs only a release signed with the DNS Pair Watch release key. DNS is not affected. Update the other Pi afterwards too.": "{0} télécharge la dernière version depuis GitHub et l'installe, en gardant paramètres, utilisateurs, journal d'audit et historique. Il n'installe qu'une version signée avec la clé de DNS Pair Watch. Le DNS n'est pas affecté. Mettez ensuite aussi l'autre Pi à jour.",
"{0} entries, none changed, removed or put in. Last hash {1}": "{0} entrées, aucune modifiée, supprimée ou insérée. Dernier hachage {1}",
"{0} holds {1}": "{0} détient {1}",
"{0} in {1} outages, longest {2}, mean time to recover {3}": "{0} en {1} pannes, la plus longue {2}, temps moyen de rétablissement {3}",
"{0} is not an IPv4 address like 192.168.1.10.": "{0} n'est pas une adresse IPv4 comme 192.168.1.10.",
"{0} latest {1}, average {2}, highest {3}": "{0} dernier {1}, moyenne {2}, maximum {3}",
"{0} match": "{0} correspondent",
"{0} media errors": "{0} erreurs de support",
"{0} power cuts while running": "{0} coupures de courant en fonctionnement",
"{0} queries, {1} blocked": "{0} requêtes, {1} bloquées",
"{0} queries, {1} blocked ({2}%)": "{0} requêtes, {1} bloquées ({2} %)",
"{0} queries, {1} blocked ({2}%), per day, both Pis together": "{0} requêtes, {1} bloquées ({2} %), par jour, les deux Pi ensemble",
"{0} queries, {1} blocked ({2}%), per hour, both Pis together": "{0} requêtes, {1} bloquées ({2} %), par heure, les deux Pi ensemble",
"{0} recovery codes left.": "{0} codes de récupération restants.",
"{0} to {1}": "{0} au {1}",
"{0} waiting": "{0} en attente",
"{0} warning": "{0} avertissement",
"{0}% of rated life used": "{0} % de la durée de vie nominale utilisée",
"{0}% of the period": "{0} % de la période",
"{0}% spare blocks left": "{0} % de blocs de réserve restants",
"{0}, done {1}": "{0}, terminé {1}",
"{0}, failed {1}": "{0}, échec {1}",
"{0}, handover on average in {1}": "{0}, bascule en moyenne en {1}",
"{0}, last good copy {1}": "{0}, dernière copie réussie {1}",
"{0}, no data": "{0}, aucune donnée",
"{0}, not started {1}": "{0}, non démarré {1}",
"{0}, refreshes every 15 seconds": "{0}, actualisé toutes les 15 secondes",
"{0}, restarting since {1}": "{0}, redémarrage depuis {1}",
"{0}, running since {1}": "{0}, en cours depuis {1}",
"{0}, {1} kept": "{0}, {1} conservées",
"{0}: rclone is not installed": "{0} : rclone n'est pas installé",
"{0}: rclone remotes {1}": "{0} : remotes rclone {1}",
"{0}: {1}": "{0} : {1}",
"© {0} John Zeppos, released under the MIT licence": "© {0} John Zeppos, publié sous licence MIT"
},
"it": {
", with the metrics token as a Bearer token.": ", con il token delle metriche come token Bearer.",
"A Pi runs hotter than the alarm line": "Un Pi supera la linea di allarme",
"A day": "Al giorno",
"Access token, if your topic needs one": "Token di accesso, se l'argomento lo richiede",
"Add": "Aggiungi",
"Add or change": "Aggiungi o modifica",
"Address on your network": "Indirizzo nella tua rete",
"Administration": "Amministrazione",
"Alarm line on the chart": "Linea di allarme nel grafico",
"Alerts": "Avvisi",
"An HTTPS certificate runs out within three weeks": "Un certificato HTTPS scade entro tre settimane",
"Another machine": "Altra macchina",
"Anyone on your network can read it until you make a token": "Chiunque nella tua rete può leggerle finché non crei un token",
"Apple usage reporting": "rapporti di utilizzo Apple",
"Apply": "Applica",
"Apply the settings from {0} to both Pis? Each Pi keeps its current settings as a version first.": "Applicare le impostazioni di {0} a entrambi i Pi? Ogni Pi conserva prima le impostazioni attuali come versione.",
"At least {0} characters. It changes on both Pis, then you sign in again.": "Almeno {0} caratteri. Cambia su entrambi i Pi, poi accedi di nuovo.",
"At most this many messages an hour": "Al massimo questi messaggi all'ora",
"Audit trail": "Registro di audit",
"Audit trails": "Registri di audit",
"Availability report": "Rapporto di disponibilità",
"Back up now": "Esegui backup ora",
"Backup destination test": "Prova della destinazione di backup",
"Backup destinations": "Destinazioni dei backup",
"Backups": "Backup",
"Blocked": "Bloccate",
"Blocklists": "Liste di blocco",
"Bluetooth": "Bluetooth",
"Board": "Scheda",
"Boot firmware": "Firmware di avvio",
"Boot firmware update": "Aggiornamento del firmware di avvio",
"Boot firmware, restarts the Pi when there is one": "Firmware di avvio, riavvia il Pi se presente",
"Bot token, from @BotFather": "Token del bot, da @BotFather",
"Busiest devices": "Dispositivi più attivi",
"By": "Da",
"CallMeBot API key": "Chiave API CallMeBot",
"Cameras": "Fotocamere",
"Cancel": "Annulla",
"Cannot reach {0}.": "{0} non è raggiungibile.",
"Cannot read the history.": "Impossibile leggere la cronologia.",
"Cannot read the users, sign in as admin.": "Impossibile leggere gli utenti, accedi come admin.",
"Chain broken at entry {0}": "Catena interrotta alla voce {0}",
"Chain intact": "Catena integra",
"Change password": "Cambia password",
"Chat id": "ID chat",
"Check for system updates on {0}?": "Cercare aggiornamenti di sistema su {0}?",
"Check for updates": "Cerca aggiornamenti",
"Close": "Chiudi",
"Cloud": "Cloud",
"Code from your authenticator app": "Codice dalla tua app di autenticazione",
"Colour theme": "Tema colori",
"Compare with now": "Confronta con ora",
"Configuration backup": "Backup della configurazione",
"Connection": "Connessione",
"Container update": "Aggiornamento dei container",
"Copies elsewhere": "Copie altrove",
"Copy these now, they are shown only once:": "Copiali ora, vengono mostrati una sola volta:",
"Could not read the alert settings.": "Impossibile leggere le impostazioni degli avvisi.",
"Counted": "Contato",
"Current password": "Password attuale",
"DNS": "DNS",
"DNS Pair Watch for Pi-hole, version {0}, released {1}": "DNS Pair Watch per Pi-hole, versione {0}, pubblicata il {1}",
"DNS Pair Watch itself, signed releases only": "DNS Pair Watch stesso, solo versioni firmate",
"DNS answered": "DNS risposto",
"DNS answering": "Risposte DNS",
"DNS availability": "Disponibilità DNS",
"DNS availability of the pair, outages and the time to recover, failovers, failover drills and every maintenance task, with a fingerprint written to the audit trail. Both Pis must be reachable for a complete report.": "Disponibilità DNS della coppia, interruzioni e tempo di ripristino, failover, prove di failover e ogni attività di manutenzione, con un'impronta scritta nel registro di audit. Per un rapporto completo entrambi i Pi devono essere raggiungibili.",
"DNS not answering": "DNS non risponde",
"DNS servers": "server DNS",
"DNS stops answering on a Pi": "Il DNS smette di rispondere su un Pi",
"Dark": "Scuro",
"Dashboard": "Panoramica",
"Dashboard update": "Aggiornamento del pannello",
"Dashboard version": "Versione del pannello",
"Day": "Giorno",
"Detail": "Dettaglio",
"Device": "Dispositivo",
"Device {0}": "Dispositivo {0}",
"Displays": "Schermi",
"Docker containers": "Container Docker",
"Domains blocked": "Domini bloccati",
"Download": "Scarica",
"Download PDF": "Scarica PDF",
"Download refused.": "Download rifiutato.",
"Download the certificate authority of {0}": "Scarica l'autorità di certificazione di {0}",
"Downtime": "Tempo di inattività",
"Duration": "Durata",
"Each Pi has its own certificate authority, which may only vouch for addresses on your home network. Download it from each Pi with the link above and trust it once on each Mac, iPhone or PC, and the browser never warns again, renewals included. The Help page shows the steps. Changing the port or HTTPS restarts the dashboard on the Pis you save to, and this page then moves to the new address.": "Ogni Pi ha la propria autorità di certificazione, che può garantire solo indirizzi della tua rete domestica. Scaricala da ogni Pi con il link sopra e rendila attendibile una volta su ogni Mac, iPhone o PC, e il browser non avviserà più, rinnovi compresi. La guida mostra i passaggi. Cambiare la porta o HTTPS riavvia il pannello sui Pi salvati, e questa pagina passa al nuovo indirizzo.",
"Each Pi watches itself and the other one, so an alert still comes when one Pi is down. Every problem gets a back to normal message. Secrets stay on the Pis and show as stars here.": "Ogni Pi controlla sé stesso e l'altro, così un avviso arriva anche quando un Pi è spento. Ogni problema riceve un messaggio di ritorno alla normalità. I segreti restano sui Pi e qui appaiono come asterischi.",
"Each one signs you in once in place of a code, if you lose your phone. They are shown only now.": "Ognuno ti fa accedere una volta al posto di un codice, se perdi il telefono. Vengono mostrati solo ora.",
"Edit": "Modifica",
"Email": "Email",
"Encrypt before it leaves the Pi": "Cifra prima che lasci il Pi",
"Encrypted proxy": "Proxy cifrato",
"Energy last {0} h": "Energia ultime {0} h",
"Energy today": "Energia oggi",
"Enter the code from your authenticator app": "Inserisci il codice dalla tua app di autenticazione",
"Ethernet link": "Collegamento Ethernet",
"Event": "Evento",
"Every configuration backup, the nightly one at {0} and Back up now, is copied to each destination that is on, and every copy is checked after it arrives. Use at least one destination that is not this Pi's own disk.": "Ogni backup della configurazione, quello notturno alle {0} e Esegui backup ora, viene copiato su ogni destinazione attiva, e ogni copia viene verificata all'arrivo. Usa almeno una destinazione che non sia il disco di questo Pi.",
"Every saved change keeps a version, the last {0} on each Pi. Secrets never leave the Pi: an exported file has stars instead, and a restore or import keeps the secrets that are set now. Users are not part of it.": "Ogni modifica salvata conserva una versione, le ultime {0} su ogni Pi. I segreti non lasciano mai il Pi: un file esportato contiene asterischi al loro posto, e un ripristino o un'importazione mantiene i segreti attuali. Gli utenti non ne fanno parte.",
"Everyone must sign in before seeing the dashboard": "Tutti devono accedere prima di vedere il pannello",
"Everything from that entry on cannot be trusted.": "Da quella voce in poi nulla è affidabile.",
"Export CSV": "Esporta CSV",
"Export JSON lines": "Esporta righe JSON",
"Export the settings": "Esporta le impostazioni",
"Failover": "Failover",
"Failover drill": "Prova di failover",
"Failover drills": "Prove di failover",
"Failovers": "Failover",
"Fan": "Ventola",
"First Pi": "Primo Pi",
"Folder in the cloud": "Cartella nel cloud",
"Folder in the share": "Cartella nella condivisione",
"Folder on that machine": "Cartella su quella macchina",
"Folder on this Pi": "Cartella su questo Pi",
"Folder on this Pi, under /mnt, /media, /srv, /home or /var/backups": "Cartella su questo Pi, sotto /mnt, /media, /srv, /home o /var/backups",
"For rsync, add this line to": "Per rsync, aggiungi questa riga a",
"Free for personal use. Send \"I allow callmebot to send me messages\" to the CallMeBot number on WhatsApp first, it answers with your API key. The Help page has the steps.": "Gratuito per uso personale. Invia prima \"I allow callmebot to send me messages\" al numero CallMeBot su WhatsApp, risponde con la tua chiave API. La guida mostra i passaggi.",
"Friday": "Venerdì",
"From": "Da",
"Gravity status": "Stato di gravity",
"Gravity was updated less than 5 minutes ago": "Gravity è stato aggiornato meno di 5 minuti fa",
"HAT board": "Scheda HAT",
"Hardware": "Hardware",
"Help": "Guida",
"Import a file": "Importa un file",
"Input voltage": "Tensione in ingresso",
"Install all system updates on {0} now?": "Installare tutti gli aggiornamenti di sistema su {0} ora?",
"Install system updates": "Installa aggiornamenti di sistema",
"Integrations": "Integrazioni",
"It is also copied to every backup destination that is on.": "Viene copiato anche su ogni destinazione di backup attiva.",
"It is off the network for about a minute while {0} answers DNS. It only restarts if {1} is answering DNS. Restart the other Pi only after this one is back.": "Resta fuori rete per circa un minuto mentre {0} risponde al DNS. Si riavvia solo se {1} risponde al DNS. Riavvia l'altro Pi solo dopo che questo è tornato.",
"It pulls newer images for every container managed by Docker Compose and restarts the ones that changed. If Pi-hole runs in a container, its DNS stops for a moment while {0} answers. It only starts if {1} is answering DNS.": "Scarica immagini più recenti per ogni container gestito da Docker Compose e riavvia quelli cambiati. Se Pi-hole gira in un container, il suo DNS si ferma un attimo mentre risponde {0}. Parte solo se {1} risponde al DNS.",
"It restarts the nebula-sync container, which copies the settings, lists and local DNS records from {0} to {1} at once instead of waiting for its schedule. Pi-hole on {2} may pause for a few seconds while the copy is applied. It only starts if {3} is answering DNS.": "Riavvia il container nebula-sync, che copia subito impostazioni, liste e record DNS locali da {0} a {1} invece di aspettare la pianificazione. Pi-hole su {2} può fermarsi qualche secondo durante la copia. Parte solo se {3} risponde al DNS.",
"It restarts the proxy, which takes a few seconds, and checks that DNS answers. If it does not, the previous servers are put back. It only starts if {0} is answering DNS.": "Riavvia il proxy, ci vogliono pochi secondi, e controlla che il DNS risponda. Altrimenti rimette i server precedenti. Parte solo se {0} risponde al DNS.",
"It writes the new firmware during a restart, so {0} is off the network for about a minute while {1} answers DNS. Do not cut its power during that restart. It only starts if {2} is answering DNS.": "Il nuovo firmware viene scritto durante un riavvio, quindi {0} resta fuori rete per circa un minuto mentre {1} risponde al DNS. Non togliere corrente durante il riavvio. Parte solo se {2} risponde al DNS.",
"Its DNS stops for a minute or two while {0} answers. It only starts if {1} is answering DNS. Upgrade the other Pi only after this one shows done.": "Il suo DNS si ferma per un paio di minuti mentre risponde {0}. Parte solo se {1} risponde al DNS. Aggiorna l'altro Pi solo dopo che questo mostra completato.",
"Keep the newest, per Pi": "Conserva i più recenti, per Pi",
"Keep these recovery codes somewhere safe.": "Conserva questi codici di recupero in un posto sicuro.",
"Keeps asking for": "Continua a chiedere",
"Key": "Chiave",
"Language": "Lingua",
"Last changed": "Ultima modifica",
"Last configuration backup": "Ultimo backup della configurazione",
"Last gravity update": "Ultimo aggiornamento di gravity",
"Last lookup time": "Ultimo tempo di risoluzione",
"Last sample": "Ultima misura",
"Last task": "Ultima attività",
"Let the encrypted proxy on {0} use only {1}?": "Far usare al proxy cifrato di {0} solo {1}?",
"Light": "Chiaro",
"Lists on both Pis": "Liste su entrambi i Pi",
"Loading…": "Caricamento…",
"Locked after wrong passwords:": "Bloccato dopo password errate:",
"Long periods show hourly averages. The highest value in the legend is the true peak.": "I periodi lunghi mostrano medie orarie. Il valore più alto nella legenda è il vero picco.",
"Looking…": "Ricerca…",
"Lookup time for a new name, {0} (ms)": "Tempo di risoluzione di un nuovo nome, {0} (ms)",
"Machine": "Macchina",
"Maintenance": "Manutenzione",
"Maintenance and changes": "Manutenzione e modifiche",
"Maintenance window": "Finestra di manutenzione",
"Make a configuration backup of {0} now?": "Fare ora un backup della configurazione di {0}?",
"Make a new certificate on the ticked Pis? Do this after their addresses change. A certificate you installed yourself is replaced, and your browser will ask you once again to accept each Pi.": "Creare un nuovo certificato sui Pi selezionati? Fallo dopo un cambio di indirizzo. Un certificato installato da te viene sostituito, e il browser chiederà di nuovo di accettare ogni Pi.",
"Make a new metrics token": "Crea un nuovo token per le metriche",
"Make a new metrics token on both Pis? A token made earlier stops working.": "Creare un nuovo token delle metriche su entrambi i Pi? Un token creato prima smette di funzionare.",
"Make new certificates": "Crea nuovi certificati",
"Measured": "Misurato",
"Memory": "Memoria",
"Memory type and speed": "Tipo e velocità della memoria",
"Menu": "Menu",
"Model": "Modello",
"Monday": "Lunedì",
"Month": "Mese",
"My account": "Il mio account",
"NAS address": "Indirizzo del NAS",
"NAS password": "Password del NAS",
"NAS share": "Condivisione NAS",
"NAS share (SMB)": "Condivisione NAS (SMB)",
"NAS user": "Utente del NAS",
"NOT answering": "NON risponde",
"Name": "Nome",
"Name it asks for": "Nome richiesto",
"Network": "Rete",
"Network ports": "Porte di rete",
"New password": "Nuova password",
"New password again": "Ripeti la nuova password",
"No answer from the Pis.": "Nessuna risposta dai Pi.",
"No channel is switched on and saved yet.": "Nessun canale è ancora attivo e salvato.",
"No data in this period.": "Nessun dato in questo periodo.",
"No destinations yet. Add one below.": "Nessuna destinazione. Aggiungine una qui sotto.",
"No device keeps hammering a blocked name in this period.": "Nessun dispositivo insiste su un nome bloccato in questo periodo.",
"No differences.": "Nessuna differenza.",
"No outages or restarts in this period.": "Nessuna interruzione o riavvio in questo periodo.",
"No query counts for this period.": "Nessun conteggio di query per questo periodo.",
"No saved versions yet. The next change in Settings, Alerts, Backups, Maintenance or Integrations makes the first.": "Nessuna versione salvata. La prossima modifica in Impostazioni, Avvisi, Backup, Manutenzione o Integrazioni crea la prima.",
"No tests in this period yet.": "Ancora nessun test in questo periodo.",
"Noisy devices in this period": "Dispositivi rumorosi in questo periodo",
"Not affiliated with or endorsed by Pi-hole LLC. Pi-hole is a registered trademark of Pi-hole LLC.": "Non affiliato né approvato da Pi-hole LLC. Pi-hole è un marchio registrato di Pi-hole LLC.",
"OS": "Sistema operativo",
"Off. Add a code from Microsoft Authenticator, or any authenticator app, to your password.": "Disattivato. Aggiungi alla password un codice di Microsoft Authenticator o di un'altra app di autenticazione.",
"On": "Attivo",
"On.": "Attivo.",
"Open Microsoft Authenticator, choose Add account, Other account, and scan this code. Or choose Enter code manually and type the key below it.": "Apri Microsoft Authenticator, scegli Aggiungi account, Altro account, e scansiona questo codice. Oppure scegli Immetti codice manualmente e digita la chiave sotto.",
"Opens the Pi-hole web interface of {0}": "Apre l'interfaccia web Pi-hole di {0}",
"Opens your computer's own terminal with ssh {0}": "Apre il terminale del tuo computer con ssh {0}",
"Outages and restarts in this period": "Interruzioni e riavvii in questo periodo",
"Outages, restarts and failovers in this period": "Interruzioni, riavvii e failover in questo periodo",
"Outages, restarts and failovers in this period ({0}, DNS down {1} in total)": "Interruzioni, riavvii e failover in questo periodo ({0}, DNS giù per {1} in totale)",
"PCIe devices": "Dispositivi PCIe",
"Passphrase, at least {0} characters, keep it somewhere safe": "Passphrase, almeno {0} caratteri, conservala in un posto sicuro",
"Password": "Password",
"Password, empty keeps the current one": "Password, vuota mantiene quella attuale",
"Password, to switch it off": "Password, per disattivarlo",
"Peripherals": "Periferiche",
"Pi": "Pi",
"Pi-hole": "Pi-hole",
"Pi-hole forwards to": "Pi-hole inoltra a",
"Pi-hole keeps queries since {0}, so the count starts there": "Pi-hole conserva le query dal {0}, quindi il conteggio parte da lì",
"Pi-hole runs in Docker, update it by pulling a new image": "Pi-hole gira in Docker, aggiornalo scaricando una nuova immagine",
"Pi-hole sync": "Sincronizzazione Pi-hole",
"Pi-hole upgrade": "Aggiornamento di Pi-hole",
"Pi-hole versions": "Versioni di Pi-hole",
"Port": "Porta",
"Power and cooling": "Alimentazione e raffreddamento",
"Power draw now": "Assorbimento ora",
"Power source": "Fonte di alimentazione",
"Processor": "Processore",
"Protocol": "Protocollo",
"Proxy servers": "Server proxy",
"Proxy servers change": "Modifica dei server proxy",
"Public DNS services seen from your line, encrypted (what the Pis use)": "Servizi DNS pubblici visti dalla tua linea, cifrati (quelli usati dai Pi)",
"Public DNS services seen from your line, ordinary DNS on port {0} (for comparison)": "Servizi DNS pubblici visti dalla tua linea, DNS ordinario sulla porta {0} (per confronto)",
"QR code for your authenticator app": "Codice QR per la tua app di autenticazione",
"Queries": "Query",
"Queries over time": "Query nel tempo",
"Queries, {0}": "Query, {0}",
"Quiet period between alerts of the same kind, minutes": "Pausa tra avvisi dello stesso tipo, minuti",
"Reading the settings of both Pis…": "Lettura delle impostazioni di entrambi i Pi…",
"Reading…": "Lettura…",
"Receiver, for example Wazuh, Splunk or Graylog": "Ricevitore, per esempio Wazuh, Splunk o Graylog",
"Red marks along the bottom are tests that got no answer. Encrypted answering while ordinary DNS fails means something on the line is blocking DNS, not that the service is down.": "I segni rossi in basso sono test senza risposta. Se quello cifrato risponde mentre il DNS ordinario fallisce, qualcosa sulla linea blocca il DNS, il servizio non è giù.",
"Refresh": "Aggiorna",
"Refreshing…": "Aggiornamento…",
"Refused.": "Rifiutato.",
"Remind about a problem that lasts, every so many hours": "Ricorda un problema che persiste, ogni tante ore",
"Remove": "Rimuovi",
"Remove the user {0} from both Pis?": "Rimuovere l'utente {0} da entrambi i Pi?",
"Report": "Rapporto",
"Reset": "Reimposta",
"Restart": "Riavvia",
"Restart when the updates need it": "Riavvia quando gli aggiornamenti lo richiedono",
"Restart {0} now?": "Riavviare {0} ora?",
"Restore": "Ripristina",
"Restore the same on the other Pi, or import an exported file there, so both stay alike.": "Ripristina lo stesso sull'altro Pi, o importa lì un file esportato, così restano uguali.",
"Restore the settings saved then on {0}? The current settings are kept as a version first, so you can go back.": "Ripristinare le impostazioni salvate allora su {0}? Quelle attuali vengono prima conservate come versione, quindi puoi tornare indietro.",
"Restored {0} on {1}.": "{0} ripristinato su {1}.",
"Result": "Esito",
"Role": "Ruolo",
"Role, shown in short labels": "Ruolo, mostrato nelle etichette brevi",
"Run a failover drill on {0} now?": "Eseguire una prova di failover su {0} ora?",
"SD card": "Scheda SD",
"SD card condition": "Condizione scheda SD",
"SD card details": "Dettagli scheda SD",
"SD card writes": "Scritture scheda SD",
"SMTP server": "Server SMTP",
"SSD": "SSD",
"SSD details": "Dettagli SSD",
"SSD errors": "Errori SSD",
"SSD wear": "Usura SSD",
"SSD writes": "Scritture SSD",
"SSH user, for the Terminal button": "Utente SSH, per il pulsante Terminale",
"Saturday": "Sabato",
"Save": "Salva",
"Save settings": "Salva impostazioni",
"Save to": "Salva su",
"Save to both Pis": "Salva su entrambi i Pi",
"Saved": "Salvato",
"Saved on both Pis, so the same users work everywhere. Viewers see the dashboard, operators also run tasks, admins also change settings and users and read the audit trail. Five wrong passwords lock a user for 15 minutes.": "Salvato su entrambi i Pi, così gli stessi utenti valgono ovunque. I lettori vedono il pannello, gli operatori eseguono anche le attività, gli admin cambiano anche impostazioni e utenti e leggono il registro di audit. Cinque password errate bloccano un utente per 15 minuti.",
"Saving needs an admin. Save to both Pis so they show the same dashboard.": "Il salvataggio richiede un admin. Salva su entrambi i Pi perché mostrino lo stesso pannello.",
"Saving…": "Salvataggio…",
"Scrape": "Raccogli",
"Second Pi": "Secondo Pi",
"Security": "Sicurezza",
"Send a test": "Invia un test",
"Send alerts": "Invia avvisi",
"Send every audit entry by syslog (RFC {0})": "Invia ogni voce di audit via syslog (RFC {0})",
"Sending a test from {0}…": "Invio di un test da {0}…",
"Server": "Server",
"Serving the network": "Serve la rete",
"Set up two factor sign in": "Configura l'accesso a due fattori",
"Setting": "Impostazione",
"Settings": "Impostazioni",
"Settings history": "Cronologia impostazioni",
"Settings on both Pis": "Impostazioni su entrambi i Pi",
"Share": "Condivisione",
"Shared address (keepalived), leave empty if you do not use one": "Indirizzo condiviso (keepalived), lascia vuoto se non lo usi",
"Show": "Mostra",
"Sign in": "Accedi",
"Sign in as admin first.": "Accedi prima come admin.",
"Sign in as admin to make new certificates.": "Accedi come admin per creare nuovi certificati.",
"Sign in as admin to save the settings.": "Accedi come admin per salvare le impostazioni.",
"Sign in to continue on {0}.": "Accedi per continuare su {0}.",
"Sign out": "Esci",
"Signed in as": "Accesso come",
"Signing in asks for the code from your authenticator app.": "L'accesso chiede il codice dalla tua app di autenticazione.",
"Signing in…": "Accesso…",
"Signs you in on both Pis for 12 hours.": "Ti collega a entrambi i Pi per 12 ore.",
"Signs you in on both Pis for {0} hours.": "Ti collega a entrambi i Pi per {0} ore.",
"Signs you in on both Pis for {0} hours. After the update from the shared PIN, sign in as admin with the old PIN and choose a password.": "Ti collega a entrambi i Pi per {0} ore. Dopo l'aggiornamento dal PIN condiviso, accedi come admin con il vecchio PIN e scegli una password.",
"Start, local time of the Pis": "Inizio, ora locale dei Pi",
"Status": "Stato",
"Storage health": "Stato dell'archiviazione",
"Sunday": "Domenica",
"Switch off": "Disattiva",
"Switch off two factor sign in for {0} on both Pis? Do this when they lost their phone and their recovery codes. They can set it up again after signing in.": "Disattivare l'accesso a due fattori per {0} su entrambi i Pi? Fallo se ha perso telefono e codici di recupero. Potrà configurarlo di nuovo dopo l'accesso.",
"Switch on": "Attiva",
"Sync now": "Sincronizza ora",
"Sync tool (nebula-sync)": "Strumento di sincronizzazione (nebula-sync)",
"Sync with nebula-sync": "Sincronizzazione con nebula-sync",
"Sync {0} to its replicas with nebula-sync now?": "Sincronizzare {0} sulle sue repliche con nebula-sync ora?",
"Syslog to a SIEM": "Syslog verso un SIEM",
"System": "Sistema",
"System disk used": "Disco di sistema usato",
"System packages": "Pacchetti di sistema",
"System update": "Aggiornamento di sistema",
"System updates": "Aggiornamenti di sistema",
"Temperature": "Temperatura",
"Temperatures": "Temperature",
"Temperatures (°C)": "Temperature (°C)",
"Terminal": "Terminale",
"Test from {0}": "Prova da {0}",
"Test the backup destination {0} from {1}?\n\nA small test file is copied there, checked and removed again.": "Provare la destinazione di backup {0} da {1}?\n\nUn piccolo file di prova viene copiato, verificato e rimosso.",
"That code is not right, wait for the next one": "Il codice non è corretto, attendi il prossimo",
"That file is not a settings file.": "Questo file non è un file di impostazioni.",
"That version compared with now": "Quella versione confrontata con ora",
"The Help page shows how to set up a NAS share, rsync and a cloud remote such as SharePoint.": "La guida mostra come configurare una condivisione NAS, rsync e un remote cloud come SharePoint.",
"The Pi refused the request.": "Il Pi ha rifiutato la richiesta.",
"The Pi that does not serve the network goes first. The other starts later and only if the first finished in good health and answers DNS, otherwise it skips this window and an alert says why. Every task keeps the usual safeguards.": "Il Pi che non serve la rete parte per primo. L'altro inizia dopo e solo se il primo ha finito in buona salute e risponde al DNS, altrimenti salta questa finestra e un avviso spiega perché. Ogni attività mantiene le solite protezioni.",
"The Pi that serves the network starts this many minutes later": "Il Pi che serve la rete inizia questi minuti dopo",
"The SSD or SD card shows wear or errors": "L'SSD o la scheda SD mostra usura o errori",
"The address your router hands out as DNS server and that moves to the other Pi when one fails. The dashboard shows which Pi holds it.": "L'indirizzo che il router distribuisce come server DNS e che passa all'altro Pi quando uno si guasta. Il pannello mostra quale Pi lo detiene.",
"The alarm temperature must be higher than the warning.": "La temperatura di allarme deve essere più alta dell'avviso.",
"The current password is wrong": "La password attuale è errata",
"The dashboard restarts with the new connection settings. This page moves to {0} in 10 seconds.": "Il pannello si riavvia con le nuove impostazioni di connessione. Questa pagina passa a {0} tra 10 secondi.",
"The details are not available yet. They arrive with the next reading of both Pis, at most 5 minutes after the update.": "I dettagli non sono ancora disponibili. Arrivano con la prossima lettura di entrambi i Pi, al massimo 5 minuti dopo l'aggiornamento.",
"The maintenance window finished, failed or was skipped": "La finestra di manutenzione è terminata, fallita o saltata",
"The other Pi stops answering DNS": "L'altro Pi smette di rispondere al DNS",
"The shared address moves to another Pi": "L'indirizzo condiviso passa a un altro Pi",
"The test uses the settings saved on {0}, so save first.": "Il test usa le impostazioni salvate su {0}, quindi salva prima.",
"The two Pis have different settings. These are the settings of the Pi this page came from. Saving to both makes them the same.": "I due Pi hanno impostazioni diverse. Queste sono quelle del Pi da cui proviene la pagina. Salvare su entrambi le rende uguali.",
"The two Pis have different users. Saving a user writes it to both.": "I due Pi hanno utenti diversi. Salvare un utente lo scrive su entrambi.",
"The two new passwords do not match.": "Le due nuove password non coincidono.",
"The {0} digit code the app now shows": "Il codice a {0} cifre che l'app mostra ora",
"This Pi is busy with another task right now": "Questo Pi è occupato con un'altra attività",
"This dashboard asks everyone to sign in first.": "Questo pannello chiede a tutti di accedere prima.",
"This only refreshes the package lists, nothing is installed.": "Aggiorna solo gli elenchi dei pacchetti, non installa nulla.",
"This runs apt full-upgrade and can take several minutes. It only starts if {0} is answering DNS. Some updates need a restart afterwards, the card will say so.": "Esegue apt full-upgrade e può richiedere diversi minuti. Parte solo se {0} risponde al DNS. Alcuni aggiornamenti richiedono poi un riavvio, la scheda lo indicherà.",
"Throttling now": "Limitazione ora",
"Thursday": "Giovedì",
"Tick at least one Pi that has an address.": "Seleziona almeno un Pi con un indirizzo.",
"Time": "Ora",
"To, several separated by commas": "A, più indirizzi separati da virgole",
"Too many wrong attempts, try again in 15 minutes": "Troppi tentativi errati, riprova tra 15 minuti",
"Top blocked domains": "Domini più bloccati",
"Topic, hard to guess": "Argomento, difficile da indovinare",
"Tuesday": "Martedì",
"Two factor": "Due fattori",
"Two factor sign in": "Accesso a due fattori",
"USB devices": "Dispositivi USB",
"Unlock now": "Sblocca ora",
"Until": "Fino a",
"Up for": "Attivo da",
"Update DNS Pair Watch on {0} to version {1}?": "Aggiornare DNS Pair Watch su {0} alla versione {1}?",
"Update automatically in this window": "Aggiorna automaticamente in questa finestra",
"Update boot firmware": "Aggiorna il firmware di avvio",
"Update containers": "Aggiorna i container",
"Update dashboard": "Aggiorna il pannello",
"Update gravity now": "Aggiorna gravity ora",
"Update gravity on {0} now? It takes a few minutes and DNS keeps working meanwhile.": "Aggiornare gravity su {0} ora? Richiede alcuni minuti e il DNS continua a funzionare.",
"Update the Docker containers on {0} now?": "Aggiornare i container Docker su {0} ora?",
"Update the boot firmware of {0} now?": "Aggiornare il firmware di avvio di {0} ora?",
"Updated {0} · cannot reach {1} · refreshes every minute": "Aggiornato {0} · {1} non raggiungibile · si aggiorna ogni minuto",
"Updated {0} · refreshes every minute": "Aggiornato {0} · si aggiorna ogni minuto",
"Updates": "Aggiornamenti",
"Updating…": "Aggiornamento…",
"Upgrade Pi-hole": "Aggiorna Pi-hole",
"Upgrade Pi-hole on {0} now?": "Aggiornare Pi-hole su {0} ora?",
"Use HTTPS (encrypted)": "Usa HTTPS (cifrato)",
"Use Telegram": "Usa Telegram",
"Use WhatsApp": "Usa WhatsApp",
"Use email": "Usa email",
"Use ntfy": "Usa ntfy",
"User": "Utente",
"User name": "Nome utente",
"Users": "Utenti",
"Version {0}, {1}": "Versione {0}, {1}",
"Warning, shown red and bold from": "Avviso, in rosso e grassetto da",
"Wednesday": "Mercoledì",
"What": "Cosa",
"What differs between the two Pis": "Cosa differisce tra i due Pi",
"What to do": "Cosa fare",
"What usually causes it": "Cosa lo causa di solito",
"What, after a configuration backup": "Cosa, dopo un backup della configurazione",
"WhatsApp, through CallMeBot": "WhatsApp, tramite CallMeBot",
"When": "Quando",
"When to send": "Quando inviare",
"Wi-Fi": "Wi-Fi",
"Working it out…": "Calcolo in corso…",
"Wrong user name or password": "Nome utente o password errati",
"You signed in with the old shared PIN. Choose a proper password now, at least 8 characters.": "Hai effettuato l'accesso con il vecchio PIN condiviso. Scegli ora una vera password di almeno 8 caratteri.",
"Your browser will ask you once per Pi to accept its certificate.": "Il browser chiederà una volta per Pi di accettarne il certificato.",
"Your number with country code": "Il tuo numero con prefisso internazionale",
"Your password changed. Sign in with the new one.": "La password è cambiata. Accedi con quella nuova.",
"Your session on {0} ended, sign in again.": "La sessione su {0} è scaduta, accedi di nuovo.",
"a Pi 4 cannot measure it": "un Pi 4 non può misurarlo",
"a connectivity check or an encrypted DNS server, blocked by a DNS bypass list": "un controllo di connettività o un server DNS cifrato, bloccato da una lista anti-aggiramento DNS",
"a destination…": "una destinazione…",
"a folder on this Pi (USB stick, second disk)": "una cartella su questo Pi (chiavetta USB, secondo disco)",
"a network scanner sweeping every address, for example Home Assistant's Nmap Tracker": "uno scanner di rete che passa ogni indirizzo, per esempio il Nmap Tracker di Home Assistant",
"admin": "admin",
"ads inside an app, a smart TV or a game": "pubblicità in un'app, una smart TV o un gioco",
"alerts": "avvisi",
"all steps done": "tutti i passaggi completati",
"allow and deny rules": "regole di consenso e blocco",
"allowed": "consentito",
"an app keeps retrying an address that is blocked": "un'app continua a riprovare un indirizzo bloccato",
"an older version, update this Pi": "una versione precedente, aggiorna questo Pi",
"and {0} more": "e altri {0}",
"another machine (rsync over ssh)": "altra macchina (rsync via ssh)",
"answering": "risponde",
"applied {0}": "applicato {0}",
"backup destinations": "destinazioni dei backup",
"blocked": "bloccato",
"blocklist sizes differ until the next gravity run": "le dimensioni delle liste differiscono fino al prossimo gravity",
"blocklists": "liste di blocco",
"both Pis claim {0}": "entrambi i Pi rivendicano {0}",
"cannot reach": "non raggiungibile",
"certificate from its own CA": "certificato della propria autorità",
"changed": "modificato",
"cloud (rclone: SharePoint, OneDrive, Google Drive, S{0}…)": "cloud (rclone: SharePoint, OneDrive, Google Drive, S{0}…)",
"copied {0}": "copiato {0}",
"counting…": "conteggio…",
"crash reports retried after the block, often Home Assistant diagnostics or an app's crash reporting": "rapporti di arresto riprovati dopo il blocco, spesso la diagnostica di Home Assistant o i rapporti di un'app",
"done": "completato",
"done {0}": "completato {0}",
"done, restarted and answering DNS": "completato, riavviato e risponde al DNS",
"down for part of the hour": "giù per parte dell'ora",
"drifted": "divergenti",
"drifted since {0}": "divergenti da {0}",
"error {0}: {1}": "errore {0}: {1}",
"every day": "ogni giorno",
"every day at {0}": "ogni giorno alle {0}",
"every hour at minute {0}": "ogni ora al minuto {0}",
"every {0} hours": "ogni {0} ore",
"every {0} minutes": "ogni {0} minuti",
"failed": "non riuscito",
"failed {0}": "non riuscito {0}",
"fastest": "il più veloce",
"find which app it is and switch off its reporting, or allow the name if something stops working": "trova l'app e disattiva i suoi rapporti, o consenti il nome se qualcosa smette di funzionare",
"firmware updates come only from the drive's maker": "gli aggiornamenti del firmware arrivano solo dal produttore dell'unità",
"for Pi-hole": "per Pi-hole",
"groups": "gruppi",
"handover in {0}, back on this Pi {1} after keepalived resumed": "passaggio in {0}, di nuovo su questo Pi {1} dopo la ripresa di keepalived",
"handover in {0}, {1} stays on the other Pi (keepalived without preemption), DNS answers": "passaggio in {0}, {1} resta sull'altro Pi (keepalived senza preemption), il DNS risponde",
"harmless, nothing to do": "innocuo, nulla da fare",
"harmless, the ad stays blank": "innocuo, la pubblicità resta vuota",
"harmless, the app works without it": "innocuo, l'app funziona senza",
"holds {0}": "detiene {0}",
"iCloud Private Relay, which Pi-hole blocks so it can keep filtering": "Relay privato iCloud, che Pi-hole blocca per poter continuare a filtrare",
"idle": "inattivo",
"if the device thinks it is offline, allow just this name, which does not let it get round Pi-hole": "se il dispositivo si crede offline, consenti solo questo nome, non permette di aggirare Pi-hole",
"imported from a file": "importato da un file",
"in step": "allineate",
"intact": "integro",
"integrations": "integrazioni",
"keepalived pauses here, so {0} should take over {1} within seconds. The drill times how long until DNS answers there, then resumes keepalived here. DNS keeps answering throughout, except for those seconds. It only starts if {2} is answering DNS.": "keepalived si mette in pausa qui, quindi {0} dovrebbe prendere {1} in pochi secondi. La prova misura quanto passa prima che il DNS risponda lì, poi riprende keepalived qui. Il DNS risponde per tutto il tempo, tranne quei secondi. Parte solo se {2} risponde al DNS.",
"last 12 hours": "ultime 12 ore",
"last 14 days": "ultimi 14 giorni",
"last 24 hours": "ultime 24 ore",
"last 3 days": "ultimi 3 giorni",
"last 3 months": "ultimi 3 mesi",
"last 6 hours": "ultime 6 ore",
"last 6 months": "ultimi 6 mesi",
"last 7 days": "ultimi 7 giorni",
"last good run {0}": "ultima esecuzione riuscita {0}",
"last month": "ultimo mese",
"last sync failed {0} ({1} ago)": "ultima sincronizzazione fallita {0} ({1} fa)",
"last sync {0} ({1} ago)": "ultima sincronizzazione {0} ({1} fa)",
"last update failed": "ultimo aggiornamento non riuscito",
"last year": "ultimo anno",
"local DNS records": "record DNS locali",
"look for an analytics or usage data switch in that device or app": "cerca un'opzione per analisi o dati di utilizzo in quel dispositivo o app",
"made by {0}": "prodotto da {0}",
"maintenance window": "finestra di manutenzione",
"narrow the scan to the devices you track, or add -n to nmap's options so it skips the names": "limita la scansione ai dispositivi seguiti, o aggiungi -n alle opzioni di nmap per saltare i nomi",
"nebula-sync": "nebula-sync",
"nebula-sync copies the master to the backup. If something stays different after a sync, it is usually set on the backup by hand, or nebula-sync does not copy that part.": "nebula-sync copia il master sul backup. Se qualcosa resta diverso dopo una sincronizzazione, di solito è stato impostato a mano sul backup, oppure nebula-sync non copia quella parte.",
"nebula-sync fails": "nebula-sync fallisce",
"nebula-sync is not running": "nebula-sync non è in esecuzione",
"new certificate made": "nuovo certificato creato",
"no Pi holds {0}": "nessun Pi detiene {0}",
"no SD card": "nessuna scheda SD",
"no SSD": "nessun SSD",
"no answer from the Pis, or they run an older version": "nessuna risposta dai Pi, o usano una versione precedente",
"no certificate yet, one is made when you switch HTTPS on": "nessun certificato ancora, viene creato quando attivi HTTPS",
"no data (Pi off, restarting or unreachable)": "nessun dato (Pi spento, in riavvio o non raggiungibile)",
"no data yet": "ancora nessun dato",
"no good run in the last 2 days": "nessuna esecuzione riuscita negli ultimi 2 giorni",
"no live counts from this Pi": "nessun conteggio in tempo reale da questo Pi",
"no nebula-sync seen": "nessun nebula-sync trovato",
"no reading": "nessuna lettura",
"no recent data": "nessun dato recente",
"no run yet": "nessuna esecuzione",
"no schedule, syncs only when started": "nessuna pianificazione, sincronizza solo all'avvio",
"no shared address set, see Settings": "nessun indirizzo condiviso impostato, vedi Impostazioni",
"no sync in its recent log": "nessuna sincronizzazione nel log recente",
"no sync log found": "nessun log di sincronizzazione",
"none": "nessuno",
"none connected": "nessuno collegato",
"none reported": "nessuno segnalato",
"none set, see Backups": "nessuna impostata, vedi Backup",
"none yet": "non ancora",
"not answering": "non risponde",
"not managed by Compose": "non gestito da Compose",
"not measured": "non misurato",
"not measured on this machine": "non misurato su questa macchina",
"not readable": "non leggibile",
"not reported on this machine": "non riportato su questa macchina",
"not seen": "non trovato",
"not set": "non impostato",
"not set up": "non configurato",
"not set up, add its address in Settings": "non configurato, aggiungi il suo indirizzo in Impostazioni",
"not signed in as admin here": "non connesso come admin qui",
"not signed in here": "non connesso qui",
"nothing plugged in": "niente collegato",
"now": "ora",
"of checks, {0}": "dei controlli, {0}",
"of the ssh user on that machine:": "dell'utente ssh su quella macchina:",
"off": "disattivato",
"ok": "ok",
"older self made certificate, make a new one to use the CA": "vecchio certificato autoprodotto, creane uno nuovo per usare l'autorità",
"on": "attivo",
"only on {0}:": "solo su {0}:",
"open it once to accept its certificate": "aprilo una volta per accettarne il certificato",
"operator": "operatore",
"or pick dates": "o scegli le date",
"passed {0}": "superata {0}",
"queued": "in coda",
"rclone remote, as set up with rclone config": "remote rclone, come configurato con rclone config",
"receives from {0} through nebula-sync": "riceve da {0} tramite nebula-sync",
"refused": "rifiutato",
"removed": "rimosso",
"restart needed": "riavvio necessario",
"restarting": "riavvio",
"restored version {0}": "versione {0} ripristinata",
"running {0}": "in corso {0}",
"runs an older version, update it": "usa una versione precedente, aggiornalo",
"save first, then test": "salva prima, poi prova",
"saved": "salvato",
"saved with the new password": "salvato con la nuova password",
"sends everything to {0}, {1}": "invia tutto a {0}, {1}",
"sends the chosen parts to {0}, {1}": "invia le parti scelte a {0}, {1}",
"sent": "inviato",
"serving": "serve",
"set up the other Pi first, these tasks need it to answer DNS meanwhile": "configura prima l'altro Pi, queste attività ne hanno bisogno per rispondere al DNS nel frattempo",
"settings: {0}": "impostazioni: {0}",
"show what": "mostra cosa",
"showing today since midnight, as counted at {0}": "mostra oggi dalla mezzanotte, contato alle {0}",
"sign in to see": "accedi per vedere",
"sign in to see this Pi": "accedi per vedere questo Pi",
"signed in": "connesso",
"skipped": "saltato",
"skipped {0}": "saltato {0}",
"so far this month": "finora questo mese",
"ssh port": "porta ssh",
"ssh user on that machine": "utente ssh su quella macchina",
"still the old PIN": "ancora il vecchio PIN",
"switch off Private Relay for this Wi-Fi on the iPhone or Mac, or ignore it": "disattiva il Relay privato per questa Wi-Fi su iPhone o Mac, oppure ignoralo",
"synced {0}": "sincronizzato {0}",
"telemetry or usage reporting": "telemetria o rapporti di utilizzo",
"test passed {0}": "test superato {0}",
"that version": "quella versione",
"the Netflix app sending its logs": "l'app Netflix invia i suoi log",
"the Pis cannot read the query database yet": "i Pi non riescono ancora a leggere il database delle query",
"the UGREEN NAS cloud service": "il servizio cloud del NAS UGREEN",
"the code does not match, check the time on your phone and try the next code": "il codice non corrisponde, controlla l'ora del telefono e prova il codice successivo",
"the device looking for an encrypted DNS server on your network (DDR), blocked on purpose": "il dispositivo cerca un server DNS cifrato nella rete (DDR), bloccato di proposito",
"the line was changed, removed or put in": "la riga è stata modificata, rimossa o inserita",
"the port, not the drive, sets this limit": "è la porta, non l'unità, a fissare questo limite",
"this Pi cannot read the query database yet, run the installer once more": "questo Pi non riesce ancora a leggere il database delle query, esegui di nuovo l'installer",
"this page is version {0}, update this Pi": "questa pagina è la versione {0}, aggiorna questo Pi",
"to": "al",
"turn off Share Analytics in the device's privacy settings": "disattiva Condividi analisi nelle impostazioni privacy del dispositivo",
"turn off UGREENlink in UGOS if you do not use remote access": "disattiva UGREENlink in UGOS se non usi l'accesso remoto",
"turn off diagnostics or crash reporting on that device, then restart it": "disattiva diagnostica o rapporti di arresto su quel dispositivo, poi riavvialo",
"two factor switched off": "due fattori disattivati",
"unreachable": "non raggiungibile",
"up to date": "aggiornato",
"up {0}": "attivo da {0}",
"updating since {0}": "in aggiornamento dalle {0}",
"upgrade available": "aggiornamento disponibile",
"valid until {0}": "valido fino al {0}",
"version {0} is out": "è uscita la versione {0}",
"version {0}, {1}": "versione {0}, {1}",
"viewer": "lettore",
"waiting for both Pis": "in attesa di entrambi i Pi",
"waiting for the other Pi to finish": "in attesa che l'altro Pi finisca",
"what is new": "novità",
"with the metrics token as a Bearer token": "con il token delle metriche come token Bearer",
"you are a viewer, an operator or admin can run these": "sei un lettore, un operatore o un admin può eseguirle",
"your own certificate": "il tuo certificato",
"{0} ({1} ago)": "{0} ({1} fa)",
"{0} GB a day on average": "{0} GB al giorno in media",
"{0} GB since {1}": "{0} GB dal {1}",
"{0} GB today": "{0} GB oggi",
"{0} TB written in total": "{0} TB scritti in totale",
"{0} Wh (average {1} W)": "{0} Wh (media {1} W)",
"{0} addresses looked up by name": "{0} indirizzi cercati per nome",
"{0} alarm": "{0} allarme",
"{0} days powered on": "{0} giorni acceso",
"{0} differ": "{0} differiscono",
"{0} downloads the latest release from GitHub and installs it, keeping your settings, users, audit trail and history. It installs only a release signed with the DNS Pair Watch release key. DNS is not affected. Update the other Pi afterwards too.": "{0} scarica l'ultima versione da GitHub e la installa, mantenendo impostazioni, utenti, registro di audit e cronologia. Installa solo una versione firmata con la chiave di DNS Pair Watch. Il DNS non ne risente. Aggiorna poi anche l'altro Pi.",
"{0} entries, none changed, removed or put in. Last hash {1}": "{0} voci, nessuna modificata, rimossa o inserita. Ultimo hash {1}",
"{0} holds {1}": "{0} detiene {1}",
"{0} in {1} outages, longest {2}, mean time to recover {3}": "{0} in {1} interruzioni, la più lunga {2}, tempo medio di ripristino {3}",
"{0} is not an IPv4 address like 192.168.1.10.": "{0} non è un indirizzo IPv4 come 192.168.1.10.",
"{0} latest {1}, average {2}, highest {3}": "{0} ultimo {1}, media {2}, massimo {3}",
"{0} match": "{0} coincidono",
"{0} media errors": "{0} errori del supporto",
"{0} power cuts while running": "{0} interruzioni di corrente durante il funzionamento",
"{0} queries, {1} blocked": "{0} query, {1} bloccate",
"{0} queries, {1} blocked ({2}%)": "{0} query, {1} bloccate ({2}%)",
"{0} queries, {1} blocked ({2}%), per day, both Pis together": "{0} query, {1} bloccate ({2}%), al giorno, entrambi i Pi insieme",
"{0} queries, {1} blocked ({2}%), per hour, both Pis together": "{0} query, {1} bloccate ({2}%), all'ora, entrambi i Pi insieme",
"{0} recovery codes left.": "{0} codici di recupero rimasti.",
"{0} to {1}": "dal {0} al {1}",
"{0} waiting": "{0} in attesa",
"{0} warning": "{0} avviso",
"{0}% of rated life used": "{0}% della durata nominale usata",
"{0}% of the period": "{0}% del periodo",
"{0}% spare blocks left": "{0}% di blocchi di riserva rimasti",
"{0}, done {1}": "{0}, completato {1}",
"{0}, failed {1}": "{0}, non riuscito {1}",
"{0}, handover on average in {1}": "{0}, passaggio in media in {1}",
"{0}, last good copy {1}": "{0}, ultima copia riuscita {1}",
"{0}, no data": "{0}, nessun dato",
"{0}, not started {1}": "{0}, non avviato {1}",
"{0}, refreshes every 15 seconds": "{0}, si aggiorna ogni 15 secondi",
"{0}, restarting since {1}": "{0}, riavvio dalle {1}",
"{0}, running since {1}": "{0}, in corso dalle {1}",
"{0}, {1} kept": "{0}, {1} conservati",
"{0}: rclone is not installed": "{0}: rclone non è installato",
"{0}: rclone remotes {1}": "{0}: remote rclone {1}",
"{0}: {1}": "{0}: {1}",
"© {0} John Zeppos, released under the MIT licence": "© {0} John Zeppos, rilasciato con licenza MIT"
}
};

// The page is written in English. This engine shows it in German, French or Italian: every text the page puts on
// screen is matched against the list above, exactly or as a template where {0}, {1} stand for names, times and
// numbers. Anything not in the list stays in English. Dates and numbers follow the chosen language.
(function () {
  const LOCALES = { en: "en-GB", de: "de-DE", fr: "fr-FR", it: "it-IT", es: "es-ES" };
  let lang = "en", exact = new Map(), temps = [];
  const esc = s => s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  function compile() {
    exact = new Map(); temps = [];
    if (lang === "en") return;
    for (const [en, t] of Object.entries(I18N_DATA[lang])) {
      if (!/\{\d\}/.test(en)) { exact.set(en, t); continue; }
      const order = [];
      const re = "^" + en.split(/(\{\d\})/).map(p => { const m = /^\{(\d)\}$/.exec(p); if (m) { order.push(+m[1]); return "([\\s\\S]+?)"; } return esc(p); }).join("") + "$";
      temps.push({ re: new RegExp(re), order, out: t, w: en.replace(/\{\d\}/g, "").length });
    }
    temps.sort((a, b) => b.w - a.w);
  }
  // a list such as "blocklists, groups, DNS servers" made of known words
  function list(x) {
    const parts = x.split(", ");
    return parts.length > 1 && parts.every(p => exact.has(p)) ? parts.map(p => exact.get(p)).join(", ") : null;
  }
  function core(s, depth = 0) {
    if (exact.has(s)) return exact.get(s);
    for (const t of temps) {
      const m = t.re.exec(s);
      if (!m) continue;
      // a template with almost no words of its own, such as "{0} to {1}", only fits short values, never a whole sentence
      if (t.w <= 6 && m.slice(1).some(x => x.length > 28 && !list(x))) continue;
      const v = {};
      t.order.forEach((k, i) => { const x = m[i + 1]; v[k] = exact.has(x) ? exact.get(x) : list(x) || (depth < 2 ? (core(x, depth + 1) ?? x) : x); });
      return t.out.replace(/\{(\d)\}/g, (_, k) => v[k] ?? "");
    }
    return null;
  }
  function tr(s) {
    if (lang === "en" || !s || !/[A-Za-z]/.test(s)) return s;
    const t = s.trim();
    let r = core(t);
    if (r != null) return s.replace(t, r);
    const m = /^([\s,.·:(]*)([\s\S]*?)([\s,.:;·)!?…]*)$/.exec(s);
    if (!m || !m[2]) return s;
    r = core(m[2]);
    return r == null ? s : m[1] + r + m[3];
  }
  function trMsg(msg) {
    msg = String(msg);
    if (lang === "en") return msg;
    if (exact.has(msg)) return exact.get(msg);
    if (!msg.includes("\n\n")) return tr(msg);
    const whole = core(msg);
    return whole != null && whole !== msg ? whole : msg.split("\n\n").map(tr).join("\n\n");
  }
  const memo = new WeakMap(), amemo = new WeakMap(), ATTRS = ["placeholder", "title", "aria-label", "alt"];
  const SKIP = "script,style,code,pre,textarea,.notr";
  function walk(root) {
    const w = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
    let n;
    while ((n = w.nextNode())) {
      const p = n.parentElement;
      if (!p || p.closest(SKIP)) continue;
      let st = memo.get(n);
      const en = !st || n.nodeValue !== st.shown ? n.nodeValue : st.en;
      const shown = tr(en);
      if (shown !== n.nodeValue) n.nodeValue = shown;
      memo.set(n, { en, shown });
    }
    root.querySelectorAll("[placeholder],[title],[aria-label],[alt]").forEach(el => {
      if (el.closest(SKIP)) return;
      const m = amemo.get(el) || {};
      ATTRS.forEach(a => {
        const cur = el.getAttribute(a);
        if (cur == null) return;
        const en = !m[a] || cur !== m[a].shown ? cur : m[a].en;
        const shown = tr(en);
        if (shown !== cur) el.setAttribute(a, shown);
        m[a] = { en, shown };
      });
      amemo.set(el, m);
    });
  }
  let queued = false;
  function schedule() { if (queued) return; queued = true; requestAnimationFrame(() => { queued = false; walk(document.body); }); }
  const oc = window.confirm.bind(window), oa = window.alert.bind(window), op = window.prompt.bind(window);
  window.confirm = m => oc(trMsg(m));
  window.alert = m => oa(trMsg(m));
  window.prompt = (m, d) => op(trMsg(m), d);
  const UNITS = {"de": {"d": "T"}, "fr": {"d": "j"}, "it": {"d": "g"}, "es": {"d": "d"}};
  window.DPW_I18N = {
    set(l) {
      lang = I18N_DATA[l] ? l : "en";
      try { localStorage.setItem("dpw-lang", lang); } catch (e) {}
      document.documentElement.lang = lang;
      compile();
      walk(document.body);
    },
    get: () => lang,
    tr,
    unit: u => (UNITS[lang] || {})[u] || u,
    start() {
      this.set(lang);
      new MutationObserver(schedule).observe(document.body, { subtree: true, childList: true, characterData: true, attributes: true, attributeFilter: ATTRS });
    }
  };
  window.DPW_LOC = () => LOCALES[lang] || "en-GB";
  {
    let l = null;
    try { l = localStorage.getItem("dpw-lang"); } catch (e) {}
    if (!l) l = (navigator.language || "en").slice(0, 2);
    lang = I18N_DATA[l] ? l : "en";
    compile();
  }
})();
DPW_WWW
cat > "$D/www/favicon.svg" <<'DPW_WWW'
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64">
  <rect width="64" height="64" rx="14" fill="#1d2330"/>
  <path d="M32 9 L50 16 V30 C50 42 42 51 32 55 C22 51 14 42 14 30 V16 Z" fill="none" stroke="#ffffff" stroke-width="4" stroke-linejoin="round"/>
  <circle cx="26" cy="31" r="5" fill="#2f6fdf"/>
  <circle cx="38" cy="31" r="5" fill="#3fbf7f"/>
</svg>
DPW_WWW
cat > "$D/www/manifest.json" <<'DPW_WWW'
{
 "id": "./",
 "name": "DNS Pair Watch for Pi-hole",
 "short_name": "DNS Pair Watch",
 "description": "Watches two Pi-hole DNS servers side by side",
 "start_url": "./",
 "scope": "./",
 "display": "standalone",
 "background_color": "#12151b",
 "theme_color": "#1d2330",
 "icons": [
  {
   "src": "icon-192.png",
   "sizes": "192x192",
   "type": "image/png"
  },
  {
   "src": "icon-512.png",
   "sizes": "512x512",
   "type": "image/png"
  }
 ]
}
DPW_WWW
base64 -d > "$D/www/apple-touch-icon.png" <<'DPW_B64'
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
oRm4vOEAAAAASUVORK5CYII=
DPW_B64
base64 -d > "$D/www/icon-192.png" <<'DPW_B64'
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
DPW_B64
base64 -d > "$D/www/icon-512.png" <<'DPW_B64'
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
DPW_B64
base64 -d > "$D/www/favicon.ico" <<'DPW_B64'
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
PSddqjL/CwgiVWMakDNtAAAAAElFTkSuQmCC
DPW_B64
base64 -d > "$D/www/favicon-32.png" <<'DPW_B64'
iVBORw0KGgoAAAANSUhEUgAAACAAAAAgCAYAAABzenr0AAAEY0lEQVR4Xu1XbWxTVRh+TluTuSkb
DOVr67p2A4fOdv4RIy7BMEfHgG3sw4lTY0wcERMQiSHGjxEJ4Bf+MCQa8Q+JMMaGkwGtBWE4iTNK
N7YZcetsu42FCWQb0q5z7THnLa2D9bb3DhP++CQ35+Tc93nf57z33HPewzAJSTpT0j0qvokBSzhg
YozdP/n9dME5H2JAGwd+/CvAdg8724ZDvliok2LINjOovwAwf7qBZOIih/+lfkfHcWFPAlJ1xnyo
mUWmg/8EHP4CIYJptdkzuUbdBYZ5SjwnJs5AyZqVRGloPIqRkVEldIGL3DeezRboTRtVDLvlsBlj
yH3iMZSVrELBiuXQaDREm5iYwDHLCdQ1HEHzmbNyXBECHJtYqsF4AGAV0Vjz581FZUUxni4rxpw5
94VNe/9wUV+fnhYeGxy8hIP1jfiqtoH60cFrWYre5GQM/3q4ATG7/LxlqCwvxtLHH4VKpaI31697
cOSoFQfqvsY5+3kaeyTnYbIrLHgKCQnxwdkFAmj5oRX7Dx6G1XaKsnQrOIeLpRpMPJLKk5Z6ZGbo
w6/sbR00KxHc4/FGnFh8/N1YXbiCxOSYssM2F7odyDOXRuRICnD32Glhie+6v7YB3T29MdJ5M4T4
yooSWi9iwWozcpQLEJAiyoWYSDQ/wQ97B/G/gOBOIhNxhhLE6QrI2uu2wNd9iPqJ5kwkLkun/sgZ
J0aafpfpEfIFaJKNiM+qCjtOWLQO/mEHNLP7kbx2cXg8uSgLPucwxjqHZImQXAOhvT1xxr3kSDMr
a4pDTdIixGXOmjIep58ZzMwNbrRzQlKAq6+fnKRpU6n1j/RMCeS/5qbZ3orxgWtBbpqWWpe7TzIb
kgLc7gEiabULqB3/044xlw0B7xV6xtw2jF9qhbdzCKPNTkxc9dIz+r0THvsgcXRpQfFOl7QAyUUY
Uh3KAON+eDr2wDNpLlRMcODyvvaIMwwJcLmC2YwEyQycOt1C9ivNeZLkWBBHtoD1xGnlAn762Y6u
Xy/goQcfoFNRKYTwxVkL8cu5dpzv6FIuQGDPZ19Su+W1DYrii8Jl88b1xPl8776o3KhbcdMxGxUV
CzP12F6zVbaIj3bVIMOQDnffACzffjd9AZxzVL+6hYqQqnXl+GDHOzFFfPz+NpSWrCJO9YbXyUc0
xDyMRCHyzPPV8HrHUFFWRCJEiiPh0092UHBhW/ncy+js+i2mYBU4j1W4kYiqF1+Bz+cjEdamWhSt
NkOtVtOztrgQtuOHqBoSwZ99YT3a2jtjBhexWYrBaGFg+bGtxcaixdtvbsbyJ3PJ/PKVq9TOTg5u
x7aTzdi2/UO43NL//WRwcCtL0Rt3MsbekCMghNylS/BezVYSJODodeKtd3ei5WyrEjdifexic3Um
3V0q2MGQpIQtUl9euoaq37r6b6hVBI7hvwPIodWUYjAWM7AGRQ5uF34U9TnbGukv6He0HxZ3NXFd
ul2/MiAupwUiuLC96X+6E9fzfwDY87P3qD+JhwAAAABJRU5ErkJggg==
DPW_B64
echo '{"version": "29", "date": "2026-12-13"}' > "$D/www/version.json"
chmod 644 "$D/www/"*

# settings: asked the first time, kept on later runs, and changed by any DPW_ option given
CFG="$D/conf/config.json"
ME=$(hostname -I 2>/dev/null | awk '{print $1}')
TTY=
if [ ! -s "$CFG" ] && [ -z "$DPW_PI1_IP$DPW_PI2_IP" ] && ( : </dev/tty ) 2>/dev/null; then exec 3</dev/tty; TTY=1; fi
valid_ip() { [ -z "$1" ] || python3 -c 'import ipaddress, sys; ipaddress.ip_address(sys.argv[1].strip("[]"))' "$1" 2>/dev/null; }
ask() {
  # ask "question" default [ip]: prints the answer, or the default when Enter is pressed
  local a
  while true; do
    printf '%s [%s]: ' "$1" "$2" > /dev/tty
    read -r a <&3 || a=
    a=${a:-$2}
    if [ "$3" = ip ] && [ "$a" = - ]; then a=; fi
    if [ "$3" != ip ] || valid_ip "$a"; then echo "$a"; return; fi
    echo "  That is not an IP address like 192.168.1.10 or fd00::10" > /dev/tty
  done
}
if [ -n "$TTY" ]; then
  echo
  echo "Setting up DNS Pair Watch. Give the same answers on both Pis. Press Enter to accept the value in brackets."
  slot=$(ask "Is this the first (main) Pi or the second (backup) Pi? Type 1 or 2" 1)
  [ "$slot" = 2 ] || slot=1
  host=$(hostname)
  if [ "$slot" = 1 ]; then d1n=$host; d1i=$ME; d2n="Pi 2"; d2i=; else d1n="Pi 1"; d1i=; d2n=$host; d2i=$ME; fi
  DPW_PI1_NAME=$(ask "Name of the first Pi" "$d1n")
  DPW_PI1_ROLE=$(ask "Short role of the first Pi" "Master")
  DPW_PI1_IP=$(ask "Address of the first Pi" "$d1i" ip)
  DPW_PI2_NAME=$(ask "Name of the second Pi" "$d2n")
  DPW_PI2_ROLE=$(ask "Short role of the second Pi" "Backup")
  DPW_PI2_IP=$(ask "Address of the second Pi" "$d2i" ip)
  DPW_SHARED_IP=$(ask "Shared failover address (keepalived), or - for none" "-" ip)
  [ -n "$DPW_SHARED_IP" ] || DPW_SHARED_IP=-
  echo
fi
[ -s "$CFG" ] || [ -n "$TTY" ] || [ -n "$DPW_PI1_IP$DPW_PI2_IP" ] || DPW_PI1_IP=$ME
export DPW_PI1_NAME DPW_PI1_ROLE DPW_PI1_IP DPW_PI2_NAME DPW_PI2_ROLE DPW_PI2_IP DPW_SHARED_IP DPW_PORT DPW_HTTPS
python3 - "$CFG" <<'DPW_PY'
# merges the DPW_ options into the settings and checks them with the same rules the dashboard uses
import importlib.machinery, json, os, sys
web = importlib.machinery.SourceFileLoader("dpwweb", "/usr/local/bin/dnspairwatch-web").load_module()
path = sys.argv[1]
try:
    c = json.load(open(path))
except (OSError, ValueError):
    c = json.loads(json.dumps(web.DEFAULTS))
e = os.environ.get
while len(c.get("pis", [])) < 2:
    c.setdefault("pis", []).append({"name": f"Pi {len(c['pis']) + 1}", "role": "", "ip": ""})
for i in (0, 1):
    for k in ("name", "role", "ip"):
        v = e(f"DPW_PI{i + 1}_{k.upper()}")
        if v is not None and v != "":
            c["pis"][i][k] = v
if e("DPW_SHARED_IP"):
    c["shared_ip"] = "" if e("DPW_SHARED_IP") == "-" else e("DPW_SHARED_IP")
    if c.get("sites"):
        c["sites"][0]["shared_ip"] = c["shared_ip"]
if e("DPW_PORT"):
    c["port"] = int(e("DPW_PORT"))
if e("DPW_HTTPS") in ("0", "1"):
    c["https"] = e("DPW_HTTPS") == "1"
try:
    c = web.clean_config(c)
except (ValueError, TypeError) as err:
    sys.exit(f"The settings are not valid: {err}")
web.CONFIG = path
web.save_config(c)
vips = [f"{x['name']} {x['shared_ip']}" for x in c["sites"] if x["shared_ip"]]
print("Settings: " + ", ".join(f"{p['name']} {p['ip'] or '(no address yet)'}" for p in c["pis"]) +
      (f", shared address {', '.join(vips)}" if vips else ", no shared address") +
      f", port {c['port']}, " + ("HTTPS" if c["https"] else "HTTP"))
DPW_PY
chown nobody:nogroup "$CFG"
# HTTPS certificate: yours, or one this Pi makes for itself when HTTPS is on and none exists yet
if [ -n "$DPW_CERT" ] || [ -n "$DPW_KEY" ]; then
  [ -r "$DPW_CERT" ] && [ -r "$DPW_KEY" ] || { echo "DPW_CERT and DPW_KEY must both point to readable files"; exit 1; }
  openssl x509 -in "$DPW_CERT" -noout >/dev/null 2>&1 || { echo "$DPW_CERT is not a PEM certificate"; exit 1; }
  install -o nobody -g nogroup -m 644 "$DPW_CERT" "$D/tls/cert.pem"
  install -o nobody -g nogroup -m 600 "$DPW_KEY" "$D/tls/key.pem"
  echo "Your certificate is installed."
fi
if python3 -c 'import json, sys; sys.exit(0 if json.load(open(sys.argv[1]))["https"] else 1)' "$CFG" && [ ! -s "$D/tls/cert.pem" ]; then
  command -v openssl >/dev/null 2>&1 || apt-get install -y openssl >/dev/null 2>&1 || true
  DPW_WWW="$D/www" python3 -c 'import importlib.machinery; w = importlib.machinery.SourceFileLoader("dpwweb", "/usr/local/bin/dnspairwatch-web").load_module(); w.make_cert(w.load_config())' \
    && echo "This Pi made its own HTTPS certificate." || echo "Note: making a certificate failed, the dashboard stays on HTTP until it works"
fi
chown -R nobody:nogroup "$D/tls"
# users: the first admin, the old PIN carried over, or a question on first install
SEC=/usr/local/lib/dnspairwatch/dpw_sec.py
if [ -n "$DPW_PASSWORD" ]; then
  DPW_BASE="$D" DPW_PASSWORD="$DPW_PASSWORD" python3 "$SEC" set-user "$DPW_ADMIN" admin || exit 1
  echo "Admin user $DPW_ADMIN is set."
elif [ ! -s "$D/auth/users.json" ] && [ -f "$D/auth/token" ]; then
  echo "Your PIN from the earlier version becomes the password of the user admin. Choose a proper password after you sign in."
elif [ ! -s "$D/auth/users.json" ] && ( : </dev/tty ) 2>/dev/null; then
  while :; do
    printf 'Choose a password for the dashboard user %s (at least 8 characters): ' "$DPW_ADMIN" > /dev/tty
    read -rs p1 < /dev/tty; echo > /dev/tty
    printf 'Type it again: ' > /dev/tty
    read -rs p2 < /dev/tty; echo > /dev/tty
    [ "$p1" = "$p2" ] || { echo "The two do not match." > /dev/tty; continue; }
    DPW_BASE="$D" DPW_PASSWORD="$p1" python3 "$SEC" set-user "$DPW_ADMIN" admin && break
  done
  unset p1 p2
  echo "Use the same user and password on the other Pi."
elif [ ! -s "$D/auth/users.json" ]; then
  echo "Note: no admin user yet, so the buttons and the settings stay locked. Rerun with DPW_PASSWORD='a-strong-password'."
fi
for f in users.json sessions.json lockout.json token; do [ -f "$D/auth/$f" ] && chown nobody:nogroup "$D/auth/$f" && chmod 600 "$D/auth/$f"; done
mkdir -p "$D/conf/history" && chown nobody:nogroup "$D/conf/history" && chmod 700 "$D/conf/history"
for f in alerts.json alert_state.json backup_targets.json integrations.json peer_ca.pem maintenance.json; do [ -f "$D/conf/$f" ] && chown nobody:nogroup "$D/conf/$f" && chmod 600 "$D/conf/$f"; done
chown nobody:nogroup "$D/audit/audit.jsonl"
DPW_BASE="$D" python3 "$SEC" audit install ok installer "version $VERSION installed" || true

systemctl daemon-reload
systemctl enable dnspairwatch-web $PATHS >/dev/null 2>&1
systemctl restart dnspairwatch-web $PATHS
echo "Taking the first readings and the first configuration backup, this takes about a minute..."
/usr/bin/python3 /usr/local/bin/dnspairwatch-info || true
/usr/local/bin/dnspairwatch-collect || true
/usr/local/bin/dnspairwatch-backup >/dev/null 2>&1 || echo "Note: the first Teleporter backup failed, the nightly one will try again"
if [ "$DPW_LOG2RAM" = 1 ]; then
  if ! command -v log2ram >/dev/null 2>&1; then
    t=$(mktemp -d)
    curl -fsSL https://github.com/azlux/log2ram/archive/master.tar.gz | tar xz -C "$t"
    (cd "$t/log2ram-master" && chmod +x install.sh && ./install.sh)
    rm -rf "$t"
  fi
  sed -i 's/^SIZE=.*/SIZE=128M/' /etc/log2ram.conf
  mkdir -p /etc/systemd/journald.conf.d
  printf '[Journal]\nSystemMaxUse=60M\n' > /etc/systemd/journald.conf.d/dnspairwatch.conf
  echo "log2ram is installed. Restart this Pi to switch it on: sudo reboot"
fi
url=$(python3 -c 'import json, sys
c = json.load(open(sys.argv[1]))
print(("https" if c["https"] else "http") + "://" + sys.argv[2] + ":" + str(c["port"]) + "/")' "$D/conf/config.json" "${ME:-this-pi}")
echo
echo "DNS Pair Watch version $VERSION is installed."
echo "Latest reading: $(tail -1 "$D/www/data.csv" 2>/dev/null)"
echo "Open the dashboard at $url"
echo "Run this installer on the other Pi as well, with the same answers and the same admin password."
if [ "$DPW_FAILOVER" = 1 ]; then
  echo
  echo "Setting up failover with keepalived..."
  python3 /usr/local/lib/dnspairwatch/dpw_failover.py setup || echo "The dashboard is installed, failover was left as it was."
fi
