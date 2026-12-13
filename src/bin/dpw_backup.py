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
