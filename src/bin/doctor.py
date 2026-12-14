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
            f.seek(max(0, os.fstat(f.fileno()).st_size - 200))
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
    guard = load(os.path.join(BASE, "guard.json"), {}) or {}
    a = time.time() - (guard.get("ts") or 0)
    add(OK if a < 600 else WARN, "Pi watch every 2 minutes", f"last {age(a)} ago" if guard else "not run yet",
        "" if a < 600 else "sudo python3 /usr/local/lib/dnspairwatch/dpw_guard.py tick shows the error")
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
