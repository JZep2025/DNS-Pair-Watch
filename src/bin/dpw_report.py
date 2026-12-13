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
