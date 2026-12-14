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
        dn = _text(p.get("dns_name", ""), 253, f"the DNS name of Pi {n}").lower().rstrip(".")
        if dn:
            if not re.fullmatch(r"(?=.{4,253}$)([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}", dn):
                raise ValueError(f"the DNS name of Pi {n} must be a full name such as pihole.example.org")
            q["dns_name"] = dn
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
    """With HTTPS and a DNS name, the Pi is reached by that name, which its public certificate is made for."""
    p = c["pis"][j]
    h = p["dns_name"] if c["https"] and p.get("dns_name") else host(p["ip"])
    return f"{'https' if c['https'] else 'http'}://{h}:{p.get('port') or c['port']}{path}"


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
