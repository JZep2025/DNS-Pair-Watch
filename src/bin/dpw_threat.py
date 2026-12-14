#!/usr/bin/env python3
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
"""Suspicious DNS traffic, read from Pi-hole's own query database.

Four patterns are looked for, all per device:

* machine generated names: malware that cannot hard code its control server tries many random looking
  names a day (a domain generation algorithm), most of which do not exist, so they come back NXDOMAIN;
* tunnelling: data carried out inside DNS questions, seen as a stream of long, random, ever different
  names under one domain, often asking for TXT records.

* newly registered domains: names under a domain registered in the last few weeks, from a public list, because
  phishing and malware live mostly on fresh domains;
* beacons: the same unusual name asked for at very regular intervals, the way malware checks in with its server.
  Updaters and clocks do the same, so beacons are only ever shown, never alerted on.

Canary names, picked by the owner, are checked separately: nothing legitimate asks for them, so any query counts.

All of these can be innocent: antivirus products and mail filters look things up with hashes in the name, CDNs use
random looking host names. Those known cases are left out, and anything else can be ignored from the page.
The aim is a short list worth a look, never a verdict."""
import hashlib
import json
import math
import mmap
import os
import re
import sqlite3
from collections import Counter, defaultdict

BASE = os.environ.get("DPW_BASE") or "/var/lib/dnspairwatch"
IGNORE = os.path.join(BASE, "conf", "threat_ignore.json")
NRD_KEYS = os.path.join(BASE, "nrd", "keys")
NRD_LINE = 17
LOCAL = ("127.0.0.1", "::1")
# MITRE ATT&CK techniques each finding points to, so a SIEM files it under the right heading
MITRE = {"generated": ["T1568.002"], "tunnel": ["T1071.004", "T1048"], "nrd": ["T1583.001"], "beacon": ["T1071.004"], "canary": ["T1018"]}
# asked for on a timer by design: clocks, connectivity checks, push services
BEACON_KNOWN = ("ntp.org", "time.windows.com", "time.apple.com", "time.google.com", "time.cloudflare.com", "gstatic.com", "msftconnecttest.com",
                "msftncsi.com", "captive.apple.com", "push.apple.com", "mtalk.google.com", "detectportal.firefox.com", "pi.hole",
                "connectivitycheck.android.com", "nmcheck.gnome.org", "connectivity-check.ubuntu.com", "networkcheck.kde.org")

# second level labels under these suffixes, so example.co.uk counts as one domain
TWO_PART = {"co.uk", "org.uk", "ac.uk", "gov.uk", "com.au", "net.au", "org.au", "co.nz", "co.jp", "com.br", "com.cn", "com.gr",
            "gov.gr", "edu.gr", "org.gr", "co.za", "com.tr", "com.mx", "co.in", "com.sg", "com.hk", "co.kr", "com.tw", "co.il"}
# known to look random on purpose: reputation lookups, CDNs, telemetry, reverse lookups
KNOWN = ("in-addr.arpa", "ip6.arpa", "googlevideo.com", "gvt1.com", "gvt2.com", "1e100.net", "akamaiedge.net", "akamaihd.net",
         "akadns.net", "edgekey.net", "edgesuite.net", "cloudfront.net", "amazonaws.com", "azureedge.net", "azurefd.net",
         "trafficmanager.net", "msedge.net", "apple-dns.net", "aaplimg.com", "icloud.com", "cdn77.org", "fastly.net",
         "sophosxl.net", "sophosxl.com", "mcafee.com", "avts.mcafee.com", "e5.sk", "eset.com", "kaspersky.com", "avast.com",
         "trendmicro.com", "bitdefender.net", "spamhaus.org", "spamhaus.net", "surbl.org", "uribl.com", "barracudacentral.org",
         "dnswl.org", "mailspike.net", "senderscore.com", "spamcop.net", "abuseat.org", "sorbs.net", "dnsbl.info",
         "cymru.com", "team-cymru.org", "local", "lan", "home.arpa", "internal", "plex.direct", "tailscale.net", "ts.net",
         "duckdns.org", "nip.io", "sslip.io", "doubleclick.net", "googlesyndication.com", "spotify.com", "nflxso.net",
         "steamcontent.com", "xboxlive.com", "playstation.net", "ntp.org")
VOWELS = set("aeiouy")


def registrable(domain):
    parts = domain.lower().rstrip(".").split(".")
    if len(parts) >= 3 and ".".join(parts[-2:]) in TWO_PART:
        return ".".join(parts[-3:])
    return ".".join(parts[-2:])


def known(domain, extra=()):
    d = domain.lower().rstrip(".")
    return any(d == k or d.endswith("." + k) for k in tuple(KNOWN) + tuple(extra))


def entropy(s):
    if not s:
        return 0.0
    n = len(s)
    return -sum(c / n * math.log2(c / n) for c in Counter(s).values())


def randomness(label):
    """0 to 1: how much a single label looks typed by a machine rather than a person."""
    label = label.lower()
    letters = [c for c in label if c.isalpha()]
    if len(label) < 8 or not letters or label.startswith("xn--"):   # names in Greek or other scripts are written as xn--

        return 0.0
    vowel_share = sum(c in VOWELS for c in letters) / len(letters)
    run = max((len(m) for m in re.findall(r"[bcdfghjklmnpqrstvwxz]+", label)), default=0)
    digits = sum(c.isdigit() for c in label) / len(label)
    score = 0.0
    score += min(1.0, max(0.0, (entropy(label) - 2.8) / 1.2)) * 0.45
    score += (0.25 if vowel_share < 0.22 else 0.12 if vowel_share < 0.3 else 0)
    score += (0.2 if run >= 5 else 0.1 if run >= 4 else 0)
    score += (0.1 if 0.1 < digits < 0.6 else 0)
    score += (0.1 if len(label) >= 14 else 0)
    return round(min(score, 1.0), 2)


def nrd_key(domain):
    return hashlib.blake2b(domain.strip().lower().encode(), digest_size=8).hexdigest()


class NRD:
    """The sorted fingerprint file made by dpw_guard.py nrd. A lookup is a binary search over fixed width lines."""
    def __init__(self, path=NRD_KEYS):
        self.f = open(path, "rb")
        try:
            self.mm = mmap.mmap(self.f.fileno(), 0, access=mmap.ACCESS_READ)
        except ValueError:
            self.f.close()
            raise OSError("empty list")
        self.n = len(self.mm) // NRD_LINE

    def __contains__(self, domain):
        k = nrd_key(domain).encode()
        lo, hi = 0, self.n
        while lo < hi:
            mid = (lo + hi) // 2
            v = self.mm[mid * NRD_LINE: mid * NRD_LINE + 16]
            if v == k:
                return True
            if v < k:
                lo = mid + 1
            else:
                hi = mid
        return False

    def close(self):
        self.mm.close()
        self.f.close()


def open_nrd():
    try:
        return NRD()
    except OSError:
        return None


def beacon_of(stamps):
    """How regular a series of query times is. Returns (median gap in seconds, share of gaps within 15% of it) or None.
    Queries within two seconds of each other count once, since a device asks for A and AAAA together."""
    t = []
    for x in sorted(stamps):
        if not t or x - t[-1] > 2:
            t.append(x)
    if len(t) < 25 or t[-1] - t[0] < 4 * 3600:
        return None
    gaps = sorted(b - a for a, b in zip(t, t[1:]))
    med = gaps[len(gaps) // 2]
    if not 20 <= med <= 7200:
        return None
    share = sum(1 for g in gaps if abs(g - med) <= 0.15 * med) / len(gaps)
    return med, share, len(t)


def load_ignore():
    try:
        with open(IGNORE) as f:
            v = json.load(f)
        return [d for d in v if isinstance(d, str)] if isinstance(v, list) else []
    except (OSError, ValueError):
        return []


def save_ignore(items):
    clean = sorted({d.strip().lower().rstrip(".") for d in items if isinstance(d, str) and re.fullmatch(r"[A-Za-z0-9._-]{2,253}", d.strip())})[:500]
    tmp = IGNORE + ".tmp"
    with open(tmp, "w") as f:
        json.dump(clean, f)
    os.chmod(tmp, 0o644)
    os.replace(tmp, IGNORE)
    return clean


def _open(path):
    try:
        con = sqlite3.connect(f"file:{path}?mode=ro", uri=True, timeout=10)
        con.execute("select 1 from query_storage limit 1").fetchone()
    except sqlite3.OperationalError:
        con = sqlite3.connect(f"file:{path}?mode=ro&immutable=1", uri=True, timeout=10)
    return con


def analyse(path, frm, to, ignore=None, nrd=None, beacons=True):
    """Returns {"items": [...], "checked": number of distinct names}. Each item names the device, the pattern,
    the domain, how many names and a few examples. nrd is an open NRD list or None."""
    ignore = load_ignore() if ignore is None else ignore
    days = max((to - frm) / 86400, 1 / 24)
    con = _open(path)
    try:
        names = {}
        try:
            names = dict(con.execute("select ip, name from network_addresses where name is not null and name != ''").fetchall())
        except sqlite3.Error:
            pass
        have_nx = True
        try:
            rows = con.execute("select client, domain, count(*), sum(type = 7), sum(reply_type = 2) from queries "
                               "where timestamp >= ? and timestamp < ? group by client, domain", (frm, to)).fetchall()
        except sqlite3.OperationalError:
            have_nx = False
            rows = [(c, d, n, 0, 0) for c, d, n in con.execute(
                "select client, domain, count(*) from queries where timestamp >= ? and timestamp < ? group by client, domain", (frm, to))]
        stamps = {}
        if beacons:
            per_dom = defaultdict(set)
            for client, domain, n, _t, _x in rows:
                if domain:
                    per_dom[domain].add(client)
            cand = sorted(((n, c, d) for c, d, n, _t, _x in rows
                           if d and c not in LOCAL and 25 <= n <= 20000 and len(per_dom[d]) <= 2
                           and not known(d, tuple(ignore) + BEACON_KNOWN)), reverse=True)[:200]
            want = {(c, d) for _, c, d in cand}
            doms = sorted({d for _, _, d in cand})
            for i in range(0, len(doms), 200):
                part = doms[i:i + 200]
                # blocked names are left out: a device retrying blocked telemetry on a timer is a noisy device, shown there
                q = ("select client, domain, timestamp from queries where timestamp >= ? and timestamp < ? and status not in "
                     "(1, 4, 5, 6, 7, 8, 9, 10, 11, 15, 16, 18) and domain in (" + ",".join("?" * len(part)) + ")")
                for c, d, ts in con.execute(q, (frm, to, *part)):
                    if (c, d) in want:
                        stamps.setdefault((c, d), []).append(ts)
    finally:
        con.close()
    gen = defaultdict(list)        # client -> [(domain, score, nx)]
    fresh = defaultdict(lambda: {"n": 0, "names": set()})   # (client, registrable domain) -> queries
    tun = defaultdict(lambda: {"subs": set(), "len": 0, "txt": 0, "n": 0, "longest": 0, "ent": 0.0})
    for client, domain, n, txt, nx in rows:
        if not domain or known(domain, ignore):
            continue
        base = registrable(domain)
        if nrd is not None and client not in LOCAL and "." in base:
            f = fresh[(client, base)]
            if f["n"] or base in nrd:
                f["n"] += n
                if len(f["names"]) < 5:
                    f["names"].add(domain)
            else:
                del fresh[(client, base)]
        sld = base.split(".")[0]
        sub = domain[: -len(base)].rstrip(".") if domain.endswith(base) and domain != base else ""
        sc = randomness(sld)
        if sc >= 0.6:
            gen[client].append((domain, sc, (nx or 0) > 0))
        if sub:
            t = tun[(client, base)]
            if len(t["subs"]) < 5000:
                t["subs"].add(sub)
            t["n"] += n
            t["txt"] += txt or 0
            t["len"] += len(sub)
            lab = max(sub.split("."), key=len)
            t["longest"] = max(t["longest"], len(lab))
            t["ent"] += entropy(lab)
    items = []
    for client, found in gen.items():
        distinct = {d for d, _, _ in found}
        nx = sum(1 for _, _, x in found if x)
        # most generated names do not exist, which is what tells them from odd but real names. Without the answer
        # codes (an older database) only a very large number of them counts.
        if (have_nx and nx >= 10 * min(days, 1) and nx >= 0.5 * len(found)) or (not have_nx and len(distinct) >= 100 * min(days, 1)):
            ex = [d for d, _, _ in sorted(found, key=lambda x: -x[1])[:5]]
            items.append({"kind": "generated", "ip": client, "name": names.get(client, client), "domain": "", "count": len(distinct),
                          "nxdomain": nx, "examples": ex, "per_day": round(len(distinct) / days),
                          "why": f"{len(distinct)} random looking names, {nx} of which do not exist"})
    for (client, base), t in tun.items():
        k = len(t["subs"])
        if k < 50 * min(days, 1):
            continue
        mean_len = t["len"] / k
        mean_ent = t["ent"] / k
        txt_share = t["txt"] / max(t["n"], 1)
        strong = (mean_len >= 30 and mean_ent >= 3.5) or (t["longest"] >= 52 and mean_ent >= 3.3) or (txt_share >= 0.5 and mean_len >= 20)
        if not strong or k < 150 * min(days, 1) and txt_share < 0.5:
            continue
        ex = sorted(t["subs"], key=len, reverse=True)[:3]
        items.append({"kind": "tunnel", "ip": client, "name": names.get(client, client), "domain": base, "count": k,
                      "examples": [f"{e}.{base}" for e in ex], "per_day": round(k / days),
                      "why": f"{k} different names under {base}, {mean_len:.0f} characters on average"
                             + (f", {round(100 * txt_share)}% asking for TXT records" if txt_share >= 0.2 else "")})
    nrd_items = [{"kind": "nrd", "ip": c, "name": names.get(c, c), "domain": b, "count": f["n"], "examples": sorted(f["names"]),
                  "per_day": round(f["n"] / days), "why": f"{f['n']} queries under {b}, a domain registered in the last few weeks"}
                 for (c, b), f in fresh.items() if f["n"]]
    nrd_items.sort(key=lambda x: -x["count"])
    beacon_items = []
    for (c, d), ts in stamps.items():
        b = beacon_of(ts)
        if b and b[1] >= 0.75:
            med, share, n = b
            every = f"{med / 60:.0f} minutes" if med >= 120 else f"{med:.0f} seconds"
            beacon_items.append({"kind": "beacon", "ip": c, "name": names.get(c, c), "domain": d, "count": n, "examples": [d],
                                 "per_day": round(n / days), "every": round(med),
                                 "why": f"asks for {d} every {every}, {n} times, {round(100 * share)}% of the gaps within 15% of that"})
    beacon_items.sort(key=lambda x: -x["count"])
    items.sort(key=lambda x: -x["count"])
    items = items[:30] + nrd_items[:30] + beacon_items[:20]
    for it in items:
        it["mitre"] = MITRE.get(it["kind"], [])
    return {"items": items, "checked": len(rows)}


def canary_hits(path, canaries, frm, to):
    """Every query for a canary name or a name under it, as [(timestamp, client, domain)]."""
    names = [c.strip().lower().rstrip(".") for c in canaries if isinstance(c, str) and c.strip()]
    if not names:
        return []
    con = _open(path)
    try:
        where = " or ".join(["domain = ? or domain like ?"] * len(names))
        args = [x for n in names for x in (n, "%." + n)]
        return [tuple(r) for r in con.execute(f"select timestamp, client, domain from queries where timestamp >= ? and timestamp < ? and ({where}) "
                                              "order by timestamp limit 200", (frm, to, *args))]
    finally:
        con.close()
