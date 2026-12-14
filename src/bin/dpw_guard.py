#!/usr/bin/env python3
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
"""Watches this Pi itself and the network around it. Runs as root from cron every two minutes.

What it looks at on the Pi: SSH sign ins from addresses never seen before, bursts of failed sign ins, new members of
the sudo groups or a changed sudoers file, SSH keys added to any account, a changed Pi-hole admin or app password, and
adlists or upstream servers that changed without the dashboard asking for it.
What it looks at around the Pi, every 30 minutes: which DHCP servers answer and which DNS servers they hand out, which
DNS servers the router advertises for IPv6, and which devices are present on the local networks.

The baseline lives in guard_state.json, readable by root only, so the web service cannot rewrite what counts as
known. The findings go to guard.json, which the web service reads and turns into alerts."""
import glob
import grp
import hashlib
import ipaddress
import json
import os
import pwd
import random
import re
import shutil
import socket
import sqlite3
import struct
import subprocess
import sys
import time

BASE = os.environ.get("DPW_BASE") or "/var/lib/dnspairwatch"
OUT = os.path.join(BASE, "guard.json")
STATE = os.path.join(BASE, "guard_state.json")
SETTINGS = os.path.join(BASE, "conf", "guard.json")
NRD_DIR = os.path.join(BASE, "nrd")
KEEP_EVENTS = 300
NET_EVERY = 1800            # DHCP, router advertisements and the presence sweep, every half hour
FAIL_WINDOW = 600

DEFAULT_SETTINGS = {"dhcp": True, "sweep": True, "nrd": True, "nrd_days": 14, "trusted_dns": [], "fail_limit": 10,
                    "canaries": [], "quarantine_allow": [], "bypass_hours": 12}

MITRE = {
    "ssh-new": ["T1021.004", "T1078"], "ssh-fail": ["T1110"], "sudo": ["T1098"], "sudoers": ["T1548.003"],
    "key": ["T1098.004"], "pihole-pw": ["T1098"], "adlists": ["T1562.001"], "upstreams": ["T1557"],
}


def sh(cmd, timeout=30):
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, shell=isinstance(cmd, str)).stdout
    except (OSError, subprocess.SubprocessError):
        return ""


def load(path, default):
    try:
        with open(path) as f:
            v = json.load(f)
        return v if isinstance(v, type(default)) else default
    except (OSError, ValueError):
        return default


def save(path, obj, mode=0o600):
    tmp = path + ".tmp"
    with open(tmp, "w") as f:
        json.dump(obj, f)
    os.chmod(tmp, mode)
    os.replace(tmp, path)


def settings():
    s = dict(DEFAULT_SETTINGS)
    s.update({k: v for k, v in load(SETTINGS, {}).items() if k in DEFAULT_SETTINGS and isinstance(v, type(DEFAULT_SETTINGS[k]))})
    return s


def fp(obj):
    return hashlib.sha256(json.dumps(obj, sort_keys=True).encode()).hexdigest()[:16]


def pihole_dir():
    try:
        phc = json.load(open(os.path.join(BASE, "local.json"))).get("pihole_container") or ""
    except (OSError, ValueError):
        phc = ""
    if phc and re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,62}", phc):
        d = sh(["docker", "inspect", "-f", '{{range .Mounts}}{{if eq .Destination "/etc/pihole"}}{{.Source}}{{end}}{{end}}', phc]).strip()
        if d:
            return d
    return "/etc/pihole"


# ---- SSH sign ins, from the journal (or auth.log where there is no journal)

ACCEPT = re.compile(r"Accepted (\S+) for (\S+) from (\S+) port \d+")
FAIL = re.compile(r"Failed (?:password|publickey|keyboard-interactive/pam|none) for (invalid user )?(\S*) from (\S+) port \d+")
INVALID = re.compile(r"Invalid user (\S*) from (\S+) port \d+")


def ssh_lines(st, now):
    """New sshd log lines since the last run, as (timestamp, message)."""
    out = []
    if shutil.which("journalctl"):
        cmd = ["journalctl", "-o", "json", "--no-pager", "-q", "SYSLOG_IDENTIFIER=sshd", "+", "SYSLOG_IDENTIFIER=sshd-session"]
        cmd += ["--after-cursor", st["cursor"]] if st.get("cursor") else ["--since", "@%d" % int(now - 30 * 86400)]
        for line in sh(cmd, timeout=60).splitlines():
            try:
                e = json.loads(line)
            except ValueError:
                continue
            msg = e.get("MESSAGE")
            if isinstance(msg, list):
                msg = bytes(x & 255 for x in msg).decode("utf-8", "replace")
            try:
                ts = int(e.get("__REALTIME_TIMESTAMP", 0)) / 1e6
            except ValueError:
                ts = now
            if isinstance(msg, str):
                out.append((ts, msg))
            if e.get("__CURSOR"):
                st["cursor"] = e["__CURSOR"]
        if out or st.get("cursor"):
            return out
    path = "/var/log/auth.log"
    try:
        ino, size = os.stat(path).st_ino, os.path.getsize(path)
    except OSError:
        return out
    pos = st.get("auth_pos", 0) if st.get("auth_ino") == ino and st.get("auth_pos", 0) <= size else 0
    with open(path, "rb") as f:
        f.seek(pos)
        for raw in f:
            line = raw.decode("utf-8", "replace")
            if "sshd" in line:
                out.append((now, line))
        st["auth_pos"], st["auth_ino"] = f.tell(), ino
    return out


def check_ssh(st, events, now, limit, first):
    known = set(st.get("ssh_known", []))
    fails = [f for f in st.get("ssh_fails", []) if now - f[0] < 3600]
    for ts, msg in ssh_lines(st, now):
        m = ACCEPT.search(msg)
        if m:
            how, user, addr = m.groups()
            if addr not in known:
                known.add(addr)
                if not first and now - ts < 3 * 86400:
                    events.append(ev("host", "ssh-new", f"{user} signed in over SSH from {addr}, an address this Pi has not seen before "
                                     f"({'a key' if how == 'publickey' else how})", key=f"ssh-new:{addr}", ts=ts,
                                     detail={"user": user, "from": addr, "method": how}))
            continue
        m = FAIL.search(msg)
        if m and not m.group(1):
            fails.append([ts, m.group(3), m.group(2)])
            continue
        m = INVALID.search(msg)
        if m:
            fails.append([ts, m.group(2), "invalid:" + m.group(1)])
    recent = [f for f in fails if now - f[0] < FAIL_WINDOW]
    if not first and len(recent) >= limit and now - st.get("ssh_fail_said", 0) > 1800:
        st["ssh_fail_said"] = now
        by = {}
        for _, a, _u in recent:
            by[a] = by.get(a, 0) + 1
        top = sorted(by.items(), key=lambda x: -x[1])[:3]
        users = sorted({u.replace("invalid:", "") or "(empty)" for _, _, u in recent})[:6]
        events.append(ev("host", "ssh-fail", f"{len(recent)} failed SSH sign ins in the last 10 minutes, from "
                         + ", ".join(f"{a} ({n})" for a, n in top) + ". User names tried: " + ", ".join(users),
                         key=f"ssh-fail:{int(now // 1800)}", detail={"count": len(recent), "from": dict(top), "users": users}))
    st["ssh_known"] = sorted(known)[-2000:]
    st["ssh_fails"] = fails[-500:]


# ---- accounts: who may use sudo, and which SSH keys open which account

def sudo_members():
    members = set()
    for g in ("sudo", "admin", "wheel"):
        try:
            members.update(grp.getgrnam(g).gr_mem)
        except KeyError:
            pass
    for p in pwd.getpwall():
        if p.pw_uid == 0 and p.pw_name != "root":
            members.add(p.pw_name + " (uid 0)")
    return sorted(members)


def sudoers_fp():
    h = hashlib.sha256()
    for path in ["/etc/sudoers"] + sorted(glob.glob("/etc/sudoers.d/*")):
        try:
            with open(path, "rb") as f:
                h.update(path.encode() + b"\0" + f.read())
        except OSError:
            pass
    return h.hexdigest()[:16]


def ssh_keys():
    keys = {}
    for p in pwd.getpwall():
        if p.pw_uid != 0 and (p.pw_uid < 1000 or p.pw_shell.endswith(("nologin", "false"))):
            continue
        for name in ("authorized_keys", "authorized_keys2"):
            path = os.path.join(p.pw_dir, ".ssh", name)
            if not os.path.isfile(path):
                continue
            found = []
            out = sh(["ssh-keygen", "-lf", path]) if shutil.which("ssh-keygen") else ""
            for line in out.splitlines():
                parts = line.split()
                if len(parts) >= 2 and parts[1].startswith("SHA256:"):
                    found.append(" ".join(parts[1:]))
            if not found:
                try:
                    found = ["line " + hashlib.sha256(l.strip().encode()).hexdigest()[:12] for l in open(path, errors="replace")
                             if l.strip() and not l.startswith("#")]
                except OSError:
                    pass
            keys.setdefault(p.pw_name, []).extend(found)
    return {u: sorted(set(v)) for u, v in keys.items()}


# ---- Pi-hole: its passwords, adlists and upstream servers

def pihole_state(phdir):
    s = {"pw": None, "app_pw": None, "totp": None, "upstreams": None, "adlists": None, "dhcp_active": None, "special": {}}
    toml = os.path.join(phdir, "pihole.toml")
    try:
        with open(toml, "rb") as f:
            raw = f.read()
    except OSError:
        raw = b""
    data = None
    if raw:
        try:
            import tomllib
            data = tomllib.loads(raw.decode("utf-8", "replace"))
        except (ImportError, ValueError):
            data = None
    if data is not None:
        api = data.get("webserver", {}).get("api", {})
        s["pw"] = hashlib.sha256(str(api.get("pwhash", "")).encode()).hexdigest()[:16]
        s["app_pw"] = hashlib.sha256(str(api.get("app_pwhash", "")).encode()).hexdigest()[:16]
        s["totp"] = hashlib.sha256(str(api.get("totp_secret", "")).encode()).hexdigest()[:16]
        s["upstreams"] = [str(u) for u in data.get("dns", {}).get("upstreams", [])]
        s["dhcp_active"] = bool(data.get("dhcp", {}).get("active"))
        s["special"] = {k: bool(v) for k, v in (data.get("dns", {}).get("specialDomains", {}) or {}).items() if isinstance(v, bool)}
    elif raw:
        txt = raw.decode("utf-8", "replace")
        for k, name in (("pw", "pwhash"), ("app_pw", "app_pwhash"), ("totp", "totp_secret")):
            m = re.search(rf'^\s*{name}\s*=\s*"([^"]*)"', txt, re.M)
            s[k] = hashlib.sha256((m.group(1) if m else "").encode()).hexdigest()[:16]
        m = re.search(r"^\s*upstreams\s*=\s*\[(.*?)\]", txt, re.M | re.S)
        s["upstreams"] = re.findall(r'"([^"]+)"', m.group(1)) if m else []
        m = re.search(r"^\[dhcp\][^\[]*?^\s*active\s*=\s*(true|false)", txt, re.M | re.S)
        s["dhcp_active"] = bool(m and m.group(1) == "true")
        for name in ("mozillaCanary", "iCloudPrivateRelay", "designatedResolver"):
            m = re.search(rf"^\s*{name}\s*=\s*(true|false)", txt, re.M)
            if m:
                s["special"][name] = m.group(1) == "true"
    try:
        con = sqlite3.connect(f"file:{os.path.join(phdir, 'gravity.db')}?mode=ro", uri=True, timeout=10)
        try:
            s["adlists"] = [f"{a}{'' if e else ' (off)'}" for a, e in con.execute("select address, enabled from adlist order by address")]
        finally:
            con.close()
    except sqlite3.Error:
        pass
    return s


def dashboard_did(actions, within, now):
    """True when the audit trail shows the dashboard asking for one of these tasks in the last `within` seconds."""
    try:
        sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
        import dpw_sec
        for e in dpw_sec.audit_read(now - within, now + 60):
            if e.get("event") == "task.request" and e.get("target") in actions:
                return True
    except Exception:
        pass
    return False


def check_accounts(st, events, now, first, phdir):
    prev = st.get("acct", {})
    cur = {"sudo": sudo_members(), "sudoers": sudoers_fp(), "keys": ssh_keys()}
    ph = pihole_state(phdir)
    cur.update({"pw": ph["pw"], "app_pw": ph["app_pw"], "totp": ph["totp"], "upstreams": ph["upstreams"], "adlists": ph["adlists"]})
    if not first and prev:
        added = sorted(set(cur["sudo"]) - set(prev.get("sudo", [])))
        for u in added:
            events.append(ev("host", "sudo", f"{u} can now use sudo, which gives full control of this Pi", key=f"sudo:{u}", detail={"user": u}))
        removed = sorted(set(prev.get("sudo", [])) - set(cur["sudo"]))
        for u in removed:
            events.append(ev("host", "sudo", f"{u} can no longer use sudo", key=f"sudo-off:{u}:{int(now)}", alert=False, detail={"user": u}))
        if cur["sudoers"] != prev.get("sudoers") and not added and not removed:
            events.append(ev("host", "sudoers", "The sudo rules in /etc/sudoers or /etc/sudoers.d changed", key=f"sudoers:{cur['sudoers']}"))
        for user, ks in cur["keys"].items():
            for k in sorted(set(ks) - set(prev.get("keys", {}).get(user, []))):
                events.append(ev("host", "key", f"A new SSH key now opens the account {user}: {k}", key=f"key:{user}:{k[:60]}",
                                 detail={"user": user, "key": k}))
        for user, ks in prev.get("keys", {}).items():
            for k in sorted(set(ks) - set(cur["keys"].get(user, []))):
                events.append(ev("host", "key", f"An SSH key was taken off the account {user}: {k}", key=f"key-off:{user}:{k[:60]}:{int(now)}",
                                 alert=False, detail={"user": user, "key": k}))
        for k, what in (("pw", "Pi-hole's admin password"), ("app_pw", "Pi-hole's app password"), ("totp", "Pi-hole's two factor secret")):
            if cur[k] and prev.get(k) and cur[k] != prev[k]:
                events.append(ev("host", "pihole-pw", f"{what} changed. If nobody here changed it, someone else can now sign in to Pi-hole",
                                 key=f"{k}:{cur[k]}"))
        for k, tasks, what in (("adlists", {"blocklists"}, "adlists"), ("upstreams", {"proxy-servers", "failover-drill"}, "upstream DNS servers")):
            if cur[k] is None or prev.get(k) is None or cur[k] == prev[k]:
                continue
            plus = sorted(set(cur[k]) - set(prev[k]))[:6]
            minus = sorted(set(prev[k]) - set(cur[k]))[:6]
            by = "dashboard" if dashboard_did(tasks, 1800, now) else ""
            text = (f"Pi-hole's {what} changed" + (": added " + ", ".join(plus) if plus else "")
                    + ("; " if plus and minus else ": " if minus else "") + ("removed " + ", ".join(minus) if minus else ""))
            events.append(ev("host", k, text.replace(";", ","), key=f"{k}:{fp(cur[k])}", alert=not by,
                             detail={"added": plus, "removed": minus, "by": by, "fp": fp(cur[k])}))
    st["acct"] = cur
    return ph


# ---- DHCP: ask every DHCP server on the network what it would hand out

def _dhcp_packet(xid, mac):
    pkt = struct.pack("!BBBBIHHIIII", 1, 1, 6, 0, xid, 0, 0x8000, 0, 0, 0, 0) + mac + b"\0" * 10 + b"\0" * 192
    pkt += struct.pack("!I", 0x63825363) + b"\x35\x01\x01" + b"\x37\x05\x01\x03\x06\x0f\x36" + b"\x3d\x07\x01" + mac + b"\xff"
    return pkt


def _dhcp_parse(data, xid):
    if len(data) < 240 or data[0] != 2 or struct.unpack("!I", data[4:8])[0] != xid or data[236:240] != b"\x63\x82\x53\x63":
        return None
    opts, i = {}, 240
    while i < len(data):
        t = data[i]
        if t == 255:
            break
        if t == 0:
            i += 1
            continue
        if i + 1 >= len(data):
            break
        n = data[i + 1]
        opts[t] = data[i + 2:i + 2 + n]
        i += 2 + n

    def addrs(b):
        return [socket.inet_ntoa(b[j:j + 4]) for j in range(0, len(b) - 3, 4)]
    return {"offered": socket.inet_ntoa(data[16:20]), "server": addrs(opts.get(54, b""))[0] if opts.get(54) else socket.inet_ntoa(data[20:24]),
            "router": addrs(opts.get(3, b"")), "dns": addrs(opts.get(6, b"")),
            "domain": opts.get(15, b"").decode("ascii", "replace").strip("\0"), "type": opts.get(53, b"\0")[0]}


def dhcp_probe(iface=None, timeout=4.0, server=("255.255.255.255", 67), bind=("", 68)):
    """Sends one DHCPDISCOVER from a made up MAC address and lists every offer. No address is ever taken, because
    the probe never asks for the offer it gets."""
    xid = random.getrandbits(32)
    mac = bytes([0x02] + [random.getrandbits(8) for _ in range(5)])
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        if hasattr(socket, "SO_REUSEPORT"):
            try:
                s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEPORT, 1)
            except OSError:
                pass
        s.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
        if iface:
            s.setsockopt(socket.SOL_SOCKET, 25, iface.encode() + b"\0")    # SO_BINDTODEVICE
        s.bind(bind)
        s.settimeout(0.5)
        s.sendto(_dhcp_packet(xid, mac), server)
        offers, end = {}, time.time() + timeout
        while time.time() < end:
            try:
                data, frm = s.recvfrom(2048)
            except socket.timeout:
                continue
            o = _dhcp_parse(data, xid)
            if o and o["type"] == 2:
                o["from"] = frm[0]
                offers[o["server"]] = o
        return {"ok": True, "method": "probe", "offers": list(offers.values())}
    except OSError as e:
        return {"ok": False, "method": "probe", "error": str(e)[:120], "offers": []}
    finally:
        s.close()


def dhcp_via_ftl():
    """Pi-hole's own scanner, when port 68 is taken by something else on this Pi."""
    try:
        phc = json.load(open(os.path.join(BASE, "local.json"))).get("pihole_container") or ""
    except (OSError, ValueError):
        phc = ""
    cmd = (["docker", "exec", phc] if phc else []) + ["pihole-FTL", "dhcp-discover"]
    out = sh(cmd, timeout=40)
    offers, cur = [], None
    for line in out.splitlines():
        m = re.search(r"Received \d+ bytes from ([0-9.]+)", line)
        if m:
            cur = {"server": m.group(1), "from": m.group(1), "router": [], "dns": [], "offered": "", "domain": "", "type": 2}
            offers.append(cur)
            continue
        if cur is None:
            continue
        m = re.search(r"(dns-server|router|server-identifier|Offered IP address|domain-name)\s*:\s*(\S+)", line, re.I)
        if m:
            k, v = m.group(1).lower(), m.group(2)
            if k == "dns-server":
                cur["dns"].append(v)
            elif k == "router":
                cur["router"].append(v)
            elif k == "server-identifier":
                cur["server"] = v
            elif k.startswith("offered"):
                cur["offered"] = v
            else:
                cur["domain"] = v
    return {"ok": bool(out), "method": "pihole-FTL dhcp-discover", "offers": offers, "error": "" if out else "pihole-FTL gave no answer"}


def default_route():
    try:
        r = json.loads(sh(["ip", "-j", "-4", "route", "show", "default"]) or "[]")
        if r:
            return r[0].get("dev"), r[0].get("gateway")
    except ValueError:
        pass
    return None, None


def router_adverts(iface):
    """The DNS servers the router advertises for IPv6 (RDNSS), when rdisc6 is installed."""
    if not iface or not shutil.which("rdisc6"):
        return {"ok": False, "why": "rdisc6 is not installed" if iface else "no default route", "dns": [], "routers": []}
    out = sh(["rdisc6", "-1", "-r", "2", "-w", "1500", iface], timeout=15)
    dns = re.findall(r"Recursive DNS server\s*:\s*(\S+)", out)
    routers = re.findall(r"from\s+(\S+)", out)
    return {"ok": True, "dns": sorted(set(dns)), "routers": sorted(set(routers)), "seen": bool(out.strip())}


# ---- which devices are present on the local networks, found through ARP so a device that never uses the Pis shows too

def local_nets():
    nets = []
    try:
        for a in json.loads(sh(["ip", "-j", "-4", "addr", "show", "up"]) or "[]"):
            name = a.get("ifname", "")
            if name == "lo" or name.startswith(("docker", "br-", "veth", "virbr", "tun", "wg", "tailscale", "zt")):
                continue
            for info in a.get("addr_info", []):
                try:
                    n = ipaddress.ip_interface(f"{info['local']}/{info['prefixlen']}")
                except (KeyError, ValueError):
                    continue
                if n.network.is_private and n.network.prefixlen >= 22:
                    nets.append((name, n))
    except ValueError:
        pass
    return nets


def sweep(nets, wait=3.0):
    """Touches every address once (a UDP packet to the discard port), which makes this Pi ask over ARP who has it,
    then reads the neighbour table. Devices that drop every packet still answer ARP."""
    mine = {str(n.ip) for _, n in nets}
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        count = 0
        for _, n in nets:
            for h in n.network.hosts():
                if count >= 2048:
                    break
                if str(h) in mine:
                    continue
                try:
                    s.sendto(b"", (str(h), 9))
                except OSError:
                    pass
                count += 1
    finally:
        s.close()
    time.sleep(wait)
    present = {}
    try:
        for e in json.loads(sh(["ip", "-j", "-4", "neigh", "show"]) or "[]"):
            mac = (e.get("lladdr") or "").lower()
            states = e.get("state") or []
            if mac and not set(states) & {"FAILED", "INCOMPLETE"} and mac != "00:00:00:00:00:00":
                present[mac] = e.get("dst")
    except ValueError:
        pass
    return present


def pihole_devices(phdir):
    """Pi-hole's own network table: every device it has seen, with its first sighting and its last query here."""
    out = {}
    try:
        con = sqlite3.connect(f"file:{os.path.join(phdir, 'pihole-FTL.db')}?mode=ro", uri=True, timeout=10)
        try:
            for nid, hw, first, lastq, numq, vendor in con.execute(
                    "select id, hwaddr, firstSeen, lastQuery, numQueries, macVendor from network"):
                addrs = con.execute("select ip, name from network_addresses where network_id = ? order by lastSeen desc limit 4", (nid,)).fetchall()
                out[(hw or "").lower()] = {"first": first, "last_query": lastq, "queries": numq, "vendor": vendor or "",
                                           "ips": [a for a, _ in addrs], "name": next((n for _, n in addrs if n), "")}
        finally:
            con.close()
    except sqlite3.Error:
        pass
    return out


def neighbours():
    """Every MAC address in this Pi's neighbour tables (ARP for IPv4, NDP for IPv6) with its addresses. Read on every
    tick, which costs nothing: it is the table the kernel already keeps."""
    out = {}
    try:
        for e in json.loads(sh(["ip", "-j", "neigh", "show"]) or "[]"):
            mac, ip = (e.get("lladdr") or "").lower(), e.get("dst") or ""
            if not re.fullmatch(r"([0-9a-f]{2}:){5}[0-9a-f]{2}", mac) or mac == "00:00:00:00:00:00":
                continue
            if set(e.get("state") or []) & {"FAILED", "INCOMPLETE"}:
                continue
            try:
                a = ipaddress.ip_address(ip)
            except ValueError:
                continue
            if a.is_link_local or a.is_multicast:
                continue
            out.setdefault(mac, [])
            if ip not in out[mac] and len(out[mac]) < 8:
                out[mac].append(ip)
    except ValueError:
        pass
    return out


def leases(phdir):
    """Pi-hole's DHCP leases, when Pi-hole is the DHCP server: {mac: {ip, name, expires}}."""
    out = {}
    try:
        with open(os.path.join(phdir, "dhcp.leases")) as f:
            for line in f:
                p = line.split()
                if len(p) < 4 or not re.fullmatch(r"([0-9a-f]{2}:){5}[0-9a-f]{2}", p[1].lower()):
                    continue
                try:
                    ipaddress.ip_address(p[2])
                except ValueError:
                    continue
                out[p[1].lower()] = {"ip": p[2], "name": "" if p[3] == "*" else p[3][:64], "expires": int(p[0]) if p[0].isdigit() else 0}
    except OSError:
        pass
    return out


def addresses_by_mac(res):
    """Every IP address this Pi knows for each MAC address, from Pi-hole's network table, the sweep, the neighbour
    tables and the DHCP leases."""
    out = {}
    for mac, d in (res.get("devices") or {}).items():
        out.setdefault(mac, set()).update(d.get("ips") or [])
    for mac, p in (res.get("present") or {}).items():
        if p.get("ip"):
            out.setdefault(mac, set()).add(p["ip"])
    for mac, ips in (res.get("neigh") or {}).items():
        out.setdefault(mac, set()).update(ips)
    for mac, le in (res.get("leases") or {}).items():
        out.setdefault(mac, set()).add(le["ip"])
    return {m: sorted(v) for m, v in out.items()}


def _busy(now):
    for name in ("www/action.json", "www/gravity.json"):
        s = load(os.path.join(BASE, name), {})
        if s.get("state") in ("running", "queued") and now - s.get("started", 0) < 2700:
            return True
    return os.path.exists(os.path.join(BASE, "spool", "action.request")) or os.path.exists(os.path.join(BASE, "spool", "gravity.request"))


def quarantine_work(res, now):
    """Quarantine requests from a linked system that arrived while the Pi was busy, then keeps every device that is in
    quarantine by its MAC address in quarantine on whatever addresses it has now. Never while gravity or a task runs,
    because gravity rebuilds the database those changes go into."""
    if _busy(now):
        return []
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    import dpw_respond
    notes = []
    qdir = os.path.join(BASE, "spool", "link-q")
    for p in sorted(glob.glob(os.path.join(qdir, "*.json")))[:20]:
        try:
            with open(p) as f:
                raw = f.read(200000)
            os.remove(p)
            r = json.loads(dpw_respond.run(raw, only=("q-add", "q-remove")))
            notes.append(("from the link queue: " + str(r.get("note", "")), bool(r.get("ok"))))
        except (OSError, ValueError, KeyError):
            try:
                os.remove(p)
            except OSError:
                pass
    if load(os.path.join(BASE, "quarantine.json"), {}):
        ok, note = dpw_respond.quarantine_follow(addresses_by_mac(res))
        if note:
            notes.append((note, ok))
    return notes


def ev(kind, sub, text, key="", ts=None, alert=True, detail=None):
    return {"kind": kind, "sub": sub, "text": text, "key": key or f"{sub}:{text[:60]}", "ts": int(ts or time.time()),
            "mitre": MITRE.get(sub, []), "alert": alert, "detail": detail or {}}


def tick(now=None):
    now = now or time.time()
    s = settings()
    st = load(STATE, {})
    first = not st
    out = load(OUT, {"events": [], "seq": 0})
    events = []
    phdir = pihole_dir()
    check_ssh(st, events, now, max(3, int(s["fail_limit"])), first)
    ph = check_accounts(st, events, now, first, phdir)
    net = out.get("net", {})
    if now - st.get("net_ts", 0) >= NET_EVERY:
        st["net_ts"] = now
        iface, gw = default_route()
        net = {"ts": int(now), "iface": iface, "gateway": gw}
        if s["dhcp"]:
            d = dhcp_probe(iface)
            if not d["ok"] and "in use" in d.get("error", ""):
                d = dhcp_via_ftl()
            net["dhcp"] = d
            net["ra"] = router_adverts(iface)
        if s["sweep"]:
            nets = local_nets()
            net["nets"] = [str(n.network) for _, n in nets]
            pres = sweep(nets)
            seen = st.get("present", {})
            for mac, ip in pres.items():
                p = seen.get(mac) or {"first": int(now), "sweeps": 0}
                p.update(ip=ip, last=int(now), sweeps=p["sweeps"] + 1)
                seen[mac] = p
            st["present"] = {m: p for m, p in seen.items() if now - p["last"] < 30 * 86400}
    seq = out.get("seq", 0)
    for e in events:
        seq += 1
        e["id"] = seq
    keep = (out.get("events", []) + events)[-KEEP_EVENTS:]
    res = {"ts": int(now), "seq": seq, "events": keep, "net": net, "baseline": st.get("baseline", int(now)),
           "present": st.get("present", {}), "devices": pihole_devices(phdir),
           "pihole": {"dhcp_active": ph["dhcp_active"], "special": ph["special"], "upstreams": ph["upstreams"],
                      "adlists_fp": fp(ph["adlists"]) if ph["adlists"] is not None else None},
           "ssh_sources": len(st.get("ssh_known", [])), "neigh": neighbours(), "leases": leases(phdir)}
    st.setdefault("baseline", int(now))
    save(STATE, st, 0o600)
    save(OUT, res, 0o644)
    try:
        for note, ok in quarantine_work(res, now):
            subprocess.run([sys.executable, os.path.join(os.path.dirname(os.path.abspath(__file__)), "dpw_sec.py"), "audit",
                            "quarantine.follow", "ok" if ok else "failed", "system", note[:280]], timeout=30)
    except Exception:
        pass                       # the watch itself must never stop because of the quarantine
    return res


# ---- newly registered domains: a sorted file of short fingerprints, so one lookup reads a few bytes only

NRD_SOURCES = {7: ["nrd7"], 14: ["nrd7", "nrd14-8"], 21: ["nrd7", "nrd14-8", "nrd21-15"], 28: ["nrd7", "nrd14-8", "nrd21-15", "nrd28-22"]}
NRD_URL = "https://raw.githubusercontent.com/hagezi/nrd/main/domains/{}.txt"
NRD_LINE = 17


def nrd_key(domain):
    return hashlib.blake2b(domain.strip().lower().encode(), digest_size=8).hexdigest()


def nrd_refresh(days=14, fetch=None):
    """Downloads the lists, keeps one 16 character fingerprint per domain, sorts them with the system's sort (which
    works in small pieces, so memory stays low) and swaps the result in. About 60 MB for 14 days."""
    import urllib.request
    os.makedirs(NRD_DIR, mode=0o755, exist_ok=True)
    raw = os.path.join(NRD_DIR, "keys.tmp")
    count = 0
    with open(raw, "w") as out:
        for name in NRD_SOURCES.get(days, NRD_SOURCES[14]):
            src = fetch(name) if fetch else urllib.request.urlopen(urllib.request.Request(NRD_URL.format(name), headers={"User-Agent": "DNS Pair Watch"}), timeout=120)
            for line in src:
                d = (line.decode("utf-8", "replace") if isinstance(line, bytes) else line).strip()
                if d and not d.startswith(("#", "!")):
                    out.write(nrd_key(d) + "\n")
                    count += 1
    if count < 1000:
        os.remove(raw)
        raise RuntimeError(f"only {count} domains came in, the old list stays")
    srt = os.path.join(NRD_DIR, "keys.sorted.tmp")
    r = subprocess.run(["sort", "-u", "-S", "32M", "-T", NRD_DIR, "-o", srt, raw], env=dict(os.environ, LC_ALL="C"), capture_output=True, timeout=1800)
    os.remove(raw)
    if r.returncode:
        raise RuntimeError("sort failed: " + r.stderr.decode()[:200])
    os.chmod(srt, 0o644)
    os.replace(srt, os.path.join(NRD_DIR, "keys"))
    meta = {"updated": int(time.time()), "days": days, "count": os.path.getsize(os.path.join(NRD_DIR, "keys")) // NRD_LINE,
            "source": "hagezi/nrd, based on Stamus Labs data"}
    save(os.path.join(NRD_DIR, "meta.json"), meta, 0o644)
    return meta


def main(argv):
    cmd = argv[1] if len(argv) > 1 else "tick"
    if cmd == "tick":
        import fcntl
        with open(os.path.join(BASE, "guard.lock"), "w") as lk:
            fcntl.flock(lk, fcntl.LOCK_EX)
            r = tick()
        print(f"{len(r['events'])} events kept, last id {r['seq']}")
    elif cmd == "nrd":
        s = settings()
        if not s["nrd"]:
            return 0
        meta = load(os.path.join(NRD_DIR, "meta.json"), {})
        if len(argv) < 3 and time.time() - meta.get("updated", 0) < 20 * 3600 and meta.get("days") == s["nrd_days"]:
            return 0
        print(nrd_refresh(int(s["nrd_days"])))
    elif cmd == "dhcp":
        print(json.dumps(dhcp_probe(default_route()[0]), indent=1))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
