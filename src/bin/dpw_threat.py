#!/usr/bin/env python3
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
"""Suspicious DNS traffic, read from Pi-hole's own query database.

Two patterns are looked for, both per device:

* machine generated names: malware that cannot hard code its control server tries many random looking
  names a day (a domain generation algorithm), most of which do not exist, so they come back NXDOMAIN;
* tunnelling: data carried out inside DNS questions, seen as a stream of long, random, ever different
  names under one domain, often asking for TXT records.

Both can be innocent: antivirus products and mail filters look things up with hashes in the name, CDNs use
random looking host names. Those known cases are left out, and anything else can be ignored from the page.
The aim is a short list worth a look, never a verdict."""
import json
import math
import os
import re
import sqlite3
from collections import Counter, defaultdict

BASE = os.environ.get("DPW_BASE") or "/var/lib/dnspairwatch"
IGNORE = os.path.join(BASE, "conf", "threat_ignore.json")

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


def analyse(path, frm, to, ignore=None):
    """Returns {"items": [...], "checked": number of distinct names}. Each item names the device, the pattern,
    the domain, how many names and a few examples."""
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
    finally:
        con.close()
    gen = defaultdict(list)        # client -> [(domain, score, nx)]
    tun = defaultdict(lambda: {"subs": set(), "len": 0, "txt": 0, "n": 0, "longest": 0, "ent": 0.0})
    for client, domain, n, txt, nx in rows:
        if not domain or known(domain, ignore):
            continue
        base = registrable(domain)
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
    items.sort(key=lambda x: -x["count"])
    return {"items": items[:30], "checked": len(rows)}
