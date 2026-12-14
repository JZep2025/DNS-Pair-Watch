#!/usr/bin/env python3
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
"""The web service's side of the security checks: reads what dpw_guard.py found as root, combines the view of every
Pi of the installation, and decides what is worth an alert.

* rogue DHCP: an answer that hands out a DNS server that is not one of the Pis, or a second DHCP server;
* IPv6 router advertisements naming a DNS server that is not one of the Pis;
* new devices: a MAC address Pi-hole has not seen before starts asking questions;
* bypass: a device that is present on the network and used to ask the Pis, but has asked none of them for hours;
* canary names: any question for a name nothing legitimate asks for.

The Pis compare devices with each other through a shared pair key, set once from the Security page, so a device that
asks only the other Pi does not look quiet."""
import hashlib
import hmac
import ipaddress
import json
import os
import re
import secrets
import time

BASE = os.environ.get("DPW_BASE") or "/var/lib/dnspairwatch"
GUARD = os.path.join(BASE, "guard.json")
SETTINGS = os.path.join(BASE, "conf", "guard.json")
KNOWN = os.path.join(BASE, "conf", "known_devices.json")
PAIR = os.path.join(BASE, "conf", "pair.json")
DEFAULT = {"dhcp": True, "sweep": True, "nrd": True, "nrd_days": 14, "trusted_dns": [], "fail_limit": 10, "canaries": [],
           "quarantine_allow": [], "bypass_hours": 12, "bypass_ignore": []}
NAME_RE = re.compile(r"(?=.{1,253}$)([a-z0-9_]([a-z0-9_-]{0,61}[a-z0-9_])?\.)*[a-z0-9_]([a-z0-9_-]{0,61}[a-z0-9_])?")
MAC_RE = re.compile(r"([0-9a-f]{2}:){5}[0-9a-f]{2}")


def _load(path, default):
    try:
        with open(path) as f:
            v = json.load(f)
        return v if isinstance(v, type(default)) else default
    except (OSError, ValueError):
        return default


def _save(path, obj, mode=0o600):
    tmp = path + ".tmp"
    with open(tmp, "w") as f:
        json.dump(obj, f)
    os.chmod(tmp, mode)
    os.replace(tmp, path)


def guard():
    return _load(GUARD, {})


def settings():
    s = json.loads(json.dumps(DEFAULT))
    s.update({k: v for k, v in _load(SETTINGS, {}).items() if k in DEFAULT and isinstance(v, type(DEFAULT[k]))})
    return s


def _addrs(items, what):
    out = []
    for a in items or []:
        a = str(a).strip()
        if not a:
            continue
        try:
            out.append(str(ipaddress.ip_address(a)))
        except ValueError:
            raise ValueError(f"{a} is not an address, in {what}")
    return sorted(set(out))[:20]


def _names(items, what, most=20, wild=False):
    """Names, one per entry. With wild, *.example.com stands for the name and every name below it."""
    out = []
    for d in items or []:
        d = str(d).strip().lower().rstrip(".")
        if not d:
            continue
        star = wild and d.startswith("*.")
        n = d[2:] if star else d
        if not NAME_RE.fullmatch(n) or "." not in n and (what == "canary names" or star):
            raise ValueError(f"{d} is not a name like backup-nas.home{' or *.example.com' if wild else ''}, in {what}")
        out.append(d)
    return sorted(set(out))[:most]


def clean_settings(new):
    s = settings()
    for k in ("dhcp", "sweep", "nrd"):
        if k in new:
            s[k] = bool(new[k])
    if "nrd_days" in new:
        s["nrd_days"] = int(new["nrd_days"]) if int(new["nrd_days"]) in (7, 14, 21, 28) else 14
    if "fail_limit" in new:
        s["fail_limit"] = max(3, min(100, int(new["fail_limit"])))
    if "bypass_hours" in new:
        s["bypass_hours"] = max(2, min(72, int(new["bypass_hours"])))
    if "trusted_dns" in new:
        s["trusted_dns"] = _addrs(new["trusted_dns"], "other DNS servers that are fine")
    if "canaries" in new:
        s["canaries"] = _names(new["canaries"], "canary names")
    if "quarantine_allow" in new:
        s["quarantine_allow"] = _names(new["quarantine_allow"], "the quarantine allow list", 50, wild=True)
    if "bypass_ignore" in new:
        s["bypass_ignore"] = sorted({m.lower() for m in new["bypass_ignore"] if isinstance(m, str) and MAC_RE.fullmatch(m.lower())})[:200]
    return s


def save_settings(s):
    _save(SETTINGS, s, 0o644)     # the root side reads it too


# ---- the pair key: lets the Pis of one installation compare devices without a person signed in

def pair_key(create=False):
    k = _load(PAIR, {}).get("key", "")
    if not k and create:
        k = secrets.token_hex(32)
        _save(PAIR, {"key": k, "set": int(time.time())})
    return k


def set_pair_key(k):
    if not re.fullmatch(r"[0-9a-f]{64}", k or ""):
        raise ValueError("that is not a pair key")
    _save(PAIR, {"key": k, "set": int(time.time())})


def pair_fp():
    k = pair_key()
    return hashlib.sha256(k.encode()).hexdigest()[:8] if k else ""


def pair_ok(given):
    k = pair_key()
    return bool(k) and bool(given) and hmac.compare_digest(k, given)


def view():
    """What this Pi shares with the other Pis: Pi-hole's device table and what the presence sweep found."""
    g = guard()
    return {"ts": g.get("ts"), "devices": g.get("devices", {}), "present": g.get("present", {}), "net": g.get("net", {}),
            "neigh": g.get("neigh", {}), "leases": g.get("leases", {})}


# ---- verdicts

def allowed_dns(c, s):
    a = set(s.get("trusted_dns", []))
    for p in c.get("pis", []):
        if p.get("ip"):
            a.add(p["ip"])
    for site in c.get("sites", []):
        if site.get("shared_ip"):
            a.add(site["shared_ip"])
    return a


def dhcp_verdict(net, allowed, pihole_dhcp=False):
    d = (net or {}).get("dhcp") or {}
    offers = d.get("offers") or []
    if not d.get("ok") and not offers:
        return None
    if not offers:
        return (False, "No DHCP server answered the check", {"offers": 0})
    problems = []
    servers = sorted({o.get("server") or o.get("from") for o in offers})
    if len(servers) > 1:
        problems.append(f"{len(servers)} DHCP servers answer on this network ({', '.join(servers)}), so devices get their settings from "
                        "whichever answers first")
    for o in offers:
        foreign = [x for x in o.get("dns") or [] if x not in allowed]
        if foreign:
            problems.append(f"the DHCP server {o.get('server')} hands out {', '.join(foreign)} as DNS server, which is not one of your Pis, "
                            "so devices that use it skip Pi-hole")
        if not o.get("dns"):
            problems.append(f"the DHCP server {o.get('server')} hands out no DNS server at all")
    if problems:
        return (True, "DHCP: " + ", and ".join(problems), {"offers": len(offers), "mitre": ["T1557.003"]})
    return (False, "DHCP hands out only your Pis as DNS servers", {"offers": len(offers)})


def ra_verdict(net, allowed):
    ra = (net or {}).get("ra") or {}
    if not ra.get("ok") or not ra.get("seen"):
        return None
    foreign = [x for x in ra.get("dns") or [] if x not in allowed]
    if foreign:
        return (True, f"IPv6: the router advertises {', '.join(foreign)} as DNS server, so devices with IPv6 can skip Pi-hole. "
                      "Switch off the DNS server option (RDNSS) for IPv6 on the router, or add the Pis' IPv6 addresses to the trusted list",
                {"mitre": ["T1557"]})
    return (False, "IPv6 router advertisements name no other DNS server", {})


def merge(views):
    """One entry per MAC address across every Pi."""
    out = {}
    for v in views:
        if not v:
            continue
        for mac, d in (v.get("devices") or {}).items():
            if not MAC_RE.fullmatch(mac or ""):
                continue
            m = out.setdefault(mac, {"mac": mac, "name": "", "vendor": "", "ips": [], "queries": 0, "last_query": 0, "first": None,
                                     "present_last": 0, "present_first": None, "sweeps": 0})
            m["queries"] += d.get("queries") or 0
            m["last_query"] = max(m["last_query"], d.get("last_query") or 0)
            if d.get("first"):
                m["first"] = min(m["first"] or d["first"], d["first"])
            m["name"] = m["name"] or d.get("name") or ""
            m["vendor"] = m["vendor"] or d.get("vendor") or ""
            m["ips"] = (m["ips"] + [a for a in d.get("ips") or [] if a not in m["ips"]])[:8]
        for mac, p in (v.get("present") or {}).items():
            if not MAC_RE.fullmatch(mac or ""):
                continue
            m = out.setdefault(mac, {"mac": mac, "name": "", "vendor": "", "ips": [], "queries": 0, "last_query": 0, "first": None,
                                     "present_last": 0, "present_first": None, "sweeps": 0})
            m["present_last"] = max(m["present_last"], p.get("last") or 0)
            pf = p.get("first")
            if pf:
                m["present_first"] = min(m["present_first"], pf) if m["present_first"] else pf
            m["sweeps"] = max(m["sweeps"], p.get("sweeps") or 0)
            if p.get("ip") and p["ip"] not in m["ips"]:
                m["ips"] = (m["ips"] + [p["ip"]])[:8]
        # the neighbour tables and DHCP leases only add addresses and names, they say nothing about questions asked
        for mac, ips in (v.get("neigh") or {}).items():
            if not MAC_RE.fullmatch(mac or "") or not isinstance(ips, list):
                continue
            m = out.setdefault(mac, {"mac": mac, "name": "", "vendor": "", "ips": [], "queries": 0, "last_query": 0, "first": None,
                                     "present_last": 0, "present_first": None, "sweeps": 0})
            m["neigh"] = max(m.get("neigh") or 0, v.get("ts") or 0)
            m["ips"] = (m["ips"] + [a for a in ips if isinstance(a, str) and a not in m["ips"]])[:8]
        for mac, le in (v.get("leases") or {}).items():
            if not MAC_RE.fullmatch(mac or "") or not isinstance(le, dict):
                continue
            m = out.setdefault(mac, {"mac": mac, "name": "", "vendor": "", "ips": [], "queries": 0, "last_query": 0, "first": None,
                                     "present_last": 0, "present_first": None, "sweeps": 0})
            m["name"] = m["name"] or le.get("name") or ""
            if le.get("ip") and le["ip"] not in m["ips"]:
                m["ips"] = (m["ips"] + [le["ip"]])[:8]
    for m in out.values():
        m["ips"] = sorted(m["ips"], key=lambda a: ":" in a)      # IPv4 first, the order of each family kept
    return out


def new_devices(merged, now, path=KNOWN):
    """Devices that started asking the Pis since the last look. The first look only learns what is there."""
    st = _load(path, {})
    first = not st.get("macs")
    known = st.get("macs", {})
    found = []
    for mac, d in merged.items():
        if d["queries"] <= 0 or mac in known:
            continue
        known[mac] = int(now)
        if not first:
            found.append(d)
    _save(path, {"since": st.get("since", int(now)), "macs": known}, 0o600)
    return found


def bypass(merged, s, exclude_ips, now):
    """(suspects, never): devices present now that used to ask the Pis and have stopped, and devices present for a while
    that never asked them at all."""
    hours = s.get("bypass_hours", 12)
    ignore = set(s.get("bypass_ignore", []))
    suspects, never = [], []
    for mac, d in merged.items():
        if mac in ignore or set(d["ips"]) & exclude_ips:
            continue
        here = d["present_last"] and now - d["present_last"] < 45 * 60
        settled = d["sweeps"] >= 4 and d["present_first"] and now - d["present_first"] >= hours * 3600
        if not (here and settled):
            continue
        if d["queries"] >= 50 and d["last_query"] and hours * 3600 <= now - d["last_query"] <= 30 * 86400:
            suspects.append(d)
        elif d["queries"] == 0:
            never.append(d)
    return sorted(suspects, key=lambda d: d["last_query"]), sorted(never, key=lambda d: d["ips"])


def label(d):
    n = d.get("name") or d.get("vendor") or "a device"
    ip = (d.get("ips") or [""])[0]
    return f"{n} ({ip}, {d['mac']})" if ip else f"{n} ({d['mac']})"


def conditions(c, me_name, views, s, now, reporter, guard_events):
    """The alert engine's extra conditions and events. reporter is True on the one Pi that reports network wide
    findings, so one problem gives one message."""
    cond, events = {}, []
    g = views[0] if views else {}
    allowed = allowed_dns(c, s)
    pihole_dhcp = bool(((guard().get("pihole") or {}).get("dhcp_active")))
    if reporter:
        v = dhcp_verdict((g or {}).get("net"), allowed, pihole_dhcp)
        if v:
            cond["dhcp"] = (v[0], v[1], False, v[2])
        v = ra_verdict((g or {}).get("net"), allowed)
        if v:
            cond["dhcp:ra"] = (v[0], v[1], False, v[2])
        merged = merge(views)
        for d in new_devices(merged, now):
            events.append(("device", f"A device not seen here before started using the Pis: {label(d)}"
                                     + (f", made by {d['vendor']}" if d.get("vendor") and d["vendor"] != d.get("name") else ""),
                           d["mac"], {"mitre": ["T1200"], "mac": d["mac"], "ip": (d["ips"] or [""])[0]}))
        exclude = set(allowed)
        gw = ((g or {}).get("net") or {}).get("gateway")
        if gw:
            exclude.add(gw)
        sus, _never = bypass(merged, s, exclude, now)
        if sus:
            text = (f"{len(sus)} device{'s' if len(sus) > 1 else ''} on the network stopped asking the Pis: "
                    + ", ".join(f"{label(d)}, last question {int((now - d['last_query']) // 3600)} hours ago" for d in sus[:5])
                    + ". They probably use another DNS server or DNS over HTTPS now")
            if cond.get("dhcp", (False,))[0]:
                text += ", and DHCP hands out another DNS server, see the DHCP alert"
            cond["bypass"] = (True, text, False, {"mitre": ["T1572"]})
        else:
            cond["bypass"] = (False, "Every device present asks the Pis again", False, {})
    for e in guard_events:
        if not e.get("alert") or now - e.get("ts", 0) > 86400:
            continue
        mit = e.get("mitre") or []
        events.append(("host", f"{me_name}: {e['text']}" + (f" (MITRE ATT&CK {', '.join(mit)})" if mit else ""), e.get("key") or e.get("id"),
                       {"mitre": mit}))
    return cond, events


def canary_events(me_name, hits):
    out = []
    for ts, client, domain in hits:
        out.append(("canary", f"{me_name}: the device {client} asked for the canary name {domain} at "
                              f"{time.strftime('%H:%M', time.localtime(ts))}. Nothing legitimate asks for it, so something on that "
                              "device is looking around your network (MITRE ATT&CK T1018)",
                    f"{client}:{domain}:{int(ts) // 3600}", {"mitre": ["T1018"], "ip": client, "domain": domain}))
    return out
