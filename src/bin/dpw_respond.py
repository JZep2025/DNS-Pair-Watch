#!/usr/bin/env python3
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
"""Changes Pi-hole on the dashboard's request, as root, from action.sh:

* quarantine: puts one device into a Pi-hole group of its own where every name is blocked except a short allow list,
  and takes it out again, back into exactly the groups it was in before;
* blocklists: adds or removes the curated threat intelligence and encrypted DNS lists, then updates gravity;
* special-domains: switches on Pi-hole's own answers that stop Firefox, iCloud Private Relay and Windows or Android
  from quietly using another resolver.

Every change is written to Pi-hole's gravity database the way Pi-hole's own web interface does it, followed by
pihole reloadlists, so DNS keeps answering throughout."""
import json
import os
import re
import sqlite3
import subprocess
import sys
import time

BASE = os.environ.get("DPW_BASE") or "/var/lib/dnspairwatch"
QFILE = os.path.join(BASE, "quarantine.json")
GROUP = "dpw_quarantine"
TAG = "DNS Pair Watch quarantine"
LIST_TAG = "DNS Pair Watch: "
MAC_RE = re.compile(r"([0-9a-f]{2}:){5}[0-9a-f]{2}")
IP_RE = re.compile(r"[0-9a-fA-F.:]{3,45}")

# the lists offered on the Security page. HaGeZi's Threat Intelligence Feeds gather abuse.ch, phishing, scam and
# malware feeds into one maintained list; mini suits a Pi 3 or Zero 2 W, medium is the usual choice.
BLOCKLISTS = {
    "tif-mini": ("HaGeZi Threat Intelligence Feeds, mini", "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/adblock/tif.mini.txt"),
    "tif-medium": ("HaGeZi Threat Intelligence Feeds, medium", "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/adblock/tif.medium.txt"),
    "tif": ("HaGeZi Threat Intelligence Feeds, full", "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/adblock/tif.txt"),
    "doh": ("HaGeZi encrypted DNS servers (DoH, DoT, DoQ)", "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/adblock/doh.txt"),
}
SPECIAL = ("mozillaCanary", "iCloudPrivateRelay", "designatedResolver")


def local():
    try:
        return json.load(open(os.path.join(BASE, "local.json")))
    except (OSError, ValueError):
        return {}


def container():
    c = local().get("pihole_container") or ""
    return c if re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,62}", c) else ""


def pihole_dir():
    phc = container()
    if phc:
        d = subprocess.run(["docker", "inspect", "-f", '{{range .Mounts}}{{if eq .Destination "/etc/pihole"}}{{.Source}}{{end}}{{end}}', phc],
                           capture_output=True, text=True).stdout.strip()
        if d:
            return d
    return os.environ.get("DPW_PIHOLE_DIR") or "/etc/pihole"


def pihole(*args, timeout=900):
    phc = container()
    cmd = (["docker", "exec", phc] if phc else []) + ["pihole", *args]
    if os.environ.get("DPW_NO_PIHOLE"):
        return 0, ""
    r = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
    return r.returncode, (r.stdout + r.stderr)[-2000:]


def ftl_config(key, value):
    phc = container()
    cmd = (["docker", "exec", phc] if phc else []) + ["pihole-FTL", "--config", key, value]
    if os.environ.get("DPW_NO_PIHOLE"):
        return 0, ""
    r = subprocess.run(cmd, capture_output=True, text=True, timeout=60)
    return r.returncode, (r.stdout + r.stderr)[-500:]


def db():
    con = sqlite3.connect(os.path.join(pihole_dir(), "gravity.db"), timeout=30)
    con.execute("pragma foreign_keys = on")
    return con


def load_q():
    try:
        with open(QFILE) as f:
            v = json.load(f)
        return v if isinstance(v, dict) else {}
    except (OSError, ValueError):
        return {}


def save_q(q):
    tmp = QFILE + ".tmp"
    with open(tmp, "w") as f:
        json.dump(q, f)
    os.chmod(tmp, 0o644)
    os.replace(tmp, QFILE)


def _group(con):
    r = con.execute('select id from "group" where name = ?', (GROUP,)).fetchone()
    if r:
        con.execute('update "group" set enabled = 1 where id = ?', (r[0],))
        return r[0]
    con.execute('insert into "group" (enabled, name, description) values (1, ?, ?)', (GROUP, TAG + ": every name blocked except the allow list"))
    return con.execute('select id from "group" where name = ?', (GROUP,)).fetchone()[0]


def _entry(con, gid, kind, domain, added):
    """One allow or block entry that belongs to the quarantine group. An entry that already exists keeps its other
    groups, and only the link to the quarantine group is recorded for undoing."""
    r = con.execute("select id from domainlist where domain = ? and type = ?", (domain, kind)).fetchone()
    if r:
        eid = r[0]
        if not con.execute("select 1 from domainlist_by_group where domainlist_id = ? and group_id = ?", (eid, gid)).fetchone():
            con.execute("insert into domainlist_by_group (domainlist_id, group_id) values (?, ?)", (eid, gid))
            added.append(["link", eid])
        return eid
    con.execute("insert into domainlist (type, domain, enabled, comment) values (?, ?, 1, ?)", (kind, domain, TAG))
    eid = con.execute("select id from domainlist where domain = ? and type = ?", (domain, kind)).fetchone()[0]
    # Pi-hole links every new entry to the Default group by itself, which would block that group too
    con.execute("delete from domainlist_by_group where domainlist_id = ?", (eid,))
    con.execute("insert into domainlist_by_group (domainlist_id, group_id) values (?, ?)", (eid, gid))
    added.append(["entry", eid])
    return eid


def allow_pattern(name):
    """(type, domain) for one allow entry: an exact name, or for *.example.com a regex that matches the name and every
    name below it, such as (^|\\.)example\\.com$, as Pi-hole's own regex allow list writes it."""
    if name.startswith("*."):
        return 2, "(^|\\.)" + re.escape(name[2:]).replace("\\-", "-") + "$"
    return 0, name


def _client_row(con, gid, ident, undo):
    """Puts one client entry (a MAC or an IP address) into the quarantine group alone, noting what to restore."""
    r = con.execute("select id from client where lower(ip) = ?", (ident,)).fetchone()
    if r:
        cid, new = r[0], False
        groups = [g for (g,) in con.execute("select group_id from client_by_group where client_id = ?", (cid,))]
    else:
        con.execute("insert into client (ip, comment) values (?, ?)", (ident, TAG))
        cid, new, groups = con.execute("select id from client where ip = ?", (ident,)).fetchone()[0], True, []
    con.execute("delete from client_by_group where client_id = ?", (cid,))
    con.execute("insert into client_by_group (client_id, group_id) values (?, ?)", (cid, gid))
    undo["clients"].append({"ident": ident, "id": cid, "new": new, "groups": groups})


def _restore_client(con, c):
    """Undoes _client_row for one entry: a client the quarantine added goes, any other gets its groups back."""
    if c.get("new"):
        con.execute("delete from client where id = ? and comment = ?", (c["id"], TAG))
    else:
        con.execute("delete from client_by_group where client_id = ?", (c["id"],))
        for g in c.get("groups") or [0]:
            con.execute("insert or ignore into client_by_group (client_id, group_id) values (?, ?)", (c["id"], g))


def _clients_of(undo):
    """The client entries of an undo record. Records written before version 35 hold one client_id."""
    if "clients" in undo:
        return undo["clients"]
    if undo.get("client_id") is not None:
        return [{"ident": None, "id": undo["client_id"], "new": undo.get("client_new"), "groups": undo.get("groups")}]
    return []


def quarantine_add(client, label, allow, user, ips=None, meta=None):
    """client is a MAC address or an IP address. For a MAC address, ips are the addresses this Pi knows for it: each gets
    an entry of its own too, because Pi-hole matches an IP address entry before a MAC address entry."""
    client = client.lower()
    if not (MAC_RE.fullmatch(client) or IP_RE.fullmatch(client)):
        return False, "not a MAC or IP address"
    idents = [client] + sorted({a.lower() for a in ips or [] if IP_RE.fullmatch(a or "") and a.lower() != client})[:16]
    q = load_q()
    if client in q:
        return True, f"{label or client} is already in quarantine"
    con = db()
    try:
        with con:
            gid = _group(con)
            undo = {"entries": [], "clients": []}
            _entry(con, gid, 3, ".*", undo["entries"])                     # block every name (a regex)
            for d in allow:
                kind, dom = allow_pattern(d)
                _entry(con, gid, kind, dom, undo["entries"])              # an allow entry wins over a block, regex or not
            for ident in idents:
                _client_row(con, gid, ident, undo)
    finally:
        con.close()
    q[client] = dict({"label": label, "since": int(time.time()), "by": user, "allow": allow, "undo": undo}, **(meta or {}))
    save_q(q)
    rc, out = pihole("reloadlists", timeout=120)
    return rc == 0, f"{label or client} is in quarantine, every name it asks for is blocked" + ("" if rc == 0 else ", but pihole reloadlists failed: " + out[-200:])


def quarantine_remove(client):
    client = client.lower()
    q = load_q()
    item = q.get(client)
    if not item:
        return True, f"{client} is not in quarantine"
    undo = item.get("undo", {})
    con = db()
    try:
        with con:
            gid = con.execute('select id from "group" where name = ?', (GROUP,)).fetchone()
            gid = gid[0] if gid else None
            for c in _clients_of(undo):
                _restore_client(con, c)
            # the shared block and allow entries stay while another device is still in quarantine
            if len(q) == 1 and gid is not None:
                for kind, eid in sorted({tuple(e) for d in q.values() for e in d.get("undo", {}).get("entries", [])}):
                    if kind == "entry":
                        con.execute("delete from domainlist where id = ? and comment = ?", (eid, TAG))
                    else:
                        con.execute("delete from domainlist_by_group where domainlist_id = ? and group_id = ?", (eid, gid))
                con.execute('delete from "group" where id = ?', (gid,))
    finally:
        con.close()
    del q[client]
    if q:
        # entries the device that just left had created now belong to a device still inside
        first = next(iter(q))
        q[first].setdefault("undo", {}).setdefault("entries", [])
        known = {tuple(e) for e in q[first]["undo"]["entries"]}
        for e in undo.get("entries", []):
            if tuple(e) not in known:
                q[first]["undo"]["entries"].append(e)
    save_q(q)
    rc, out = pihole("reloadlists", timeout=120)
    return rc == 0, f"{item.get('label') or client} is out of quarantine and back in its groups" + ("" if rc == 0 else ", but pihole reloadlists failed")


def quarantine_follow(current):
    """Keeps a device that is in quarantine by its MAC address in quarantine when its IP addresses change. current is
    {mac: [the IP addresses this Pi knows for it now]}. An address it no longer holds gets back what it had before."""
    q = load_q()
    changed = []
    con = None
    try:
        for mac, item in q.items():
            if not MAC_RE.fullmatch(mac) or mac not in current:
                continue
            undo = item.setdefault("undo", {})
            if "clients" not in undo:
                continue                 # a record from before version 35 follows the MAC address entry alone
            now_ips = {a.lower() for a in current[mac] if IP_RE.fullmatch(a or "")}
            have = {c["ident"] for c in undo["clients"] if c.get("ident") and c["ident"] != mac}
            add, gone = sorted(now_ips - have)[:16], have - now_ips
            if not add and not gone:
                continue
            if con is None:
                con = db()
            gid = con.execute('select id from "group" where name = ?', (GROUP,)).fetchone()
            if not gid:
                continue
            with con:
                for c in [c for c in undo["clients"] if c.get("ident") in gone]:
                    _restore_client(con, c)
                    undo["clients"].remove(c)
                for a in add:
                    _client_row(con, gid[0], a, undo)
            changed.append(f"{item.get('label') or mac}: " + ", ".join([f"+{a}" for a in add] + [f"-{a}" for a in sorted(gone)]))
    finally:
        if con is not None:
            con.close()
    if not changed:
        return True, ""
    save_q(q)
    rc, _ = pihole("reloadlists", timeout=120)
    return rc == 0, "quarantine follows new addresses: " + "; ".join(changed)


def blocklist(op, lid):
    if lid not in BLOCKLISTS:
        return False, "unknown list"
    name, url = BLOCKLISTS[lid]
    con = db()
    try:
        with con:
            have = con.execute("select id from adlist where address = ?", (url,)).fetchone()
            if op == "add":
                if have:
                    con.execute("update adlist set enabled = 1 where id = ?", (have[0],))
                elif "type" in {r[1] for r in con.execute("pragma table_info(adlist)")}:
                    con.execute("insert into adlist (address, enabled, comment, type) values (?, 1, ?, 0)", (url, LIST_TAG + name))
                else:
                    con.execute("insert into adlist (address, enabled, comment) values (?, 1, ?)", (url, LIST_TAG + name))
            elif have:
                # gravity's own tables point at the list without cascading, so their rows go first, as Pi-hole does
                tables = {r[0] for r in con.execute("select name from sqlite_master where type = 'table'")}
                for t in ("adlist_by_group", "gravity", "antigravity"):
                    if t in tables:
                        con.execute(f"delete from {t} where adlist_id = ?", (have[0],))
                con.execute("delete from adlist where id = ?", (have[0],))
    finally:
        con.close()
    rc, out = pihole("-g", timeout=1800)
    verb = "added" if op == "add" else "removed"
    return rc == 0, f"{name} {verb}" + (", gravity updated" if rc == 0 else ", but the gravity update failed: " + out[-200:])


def blocklist_state():
    try:
        con = sqlite3.connect(f"file:{os.path.join(pihole_dir(), 'gravity.db')}?mode=ro", uri=True, timeout=10)
        try:
            rows = {a: (e, n) for a, e, n in con.execute("select address, enabled, number from adlist")}
        finally:
            con.close()
    except sqlite3.Error:
        return {}
    return {k: {"on": bool(rows[u][0]), "domains": rows[u][1]} for k, (_, u) in BLOCKLISTS.items() if u in rows}


def special(name):
    if name not in SPECIAL:
        return False, "unknown setting"
    rc, out = ftl_config(f"dns.specialDomains.{name}", "true")
    return rc == 0, f"dns.specialDomains.{name} switched on" + ("" if rc == 0 else ": " + out)


def run(raw, only=None):
    """Carries out one request given as JSON text and answers {"ok": ..., "note": ...} as JSON text. only limits the
    operations accepted, for requests that come from the link queue."""
    try:
        req = json.loads(raw)
    except ValueError:
        req = {}
    if not isinstance(req, dict) or (only and req.get("op") not in only):
        return json.dumps({"ok": False, "note": "unknown request"})
    op = req.get("op", "")
    try:
        if op == "q-add":
            allow = [d for d in req.get("allow", []) if isinstance(d, str) and re.fullmatch(r"(\*\.)?[a-z0-9_-][a-z0-9._-]{0,252}", d)][:100]
            ips = [a for a in req.get("ips") or [] if isinstance(a, str)]
            meta = {k: str(req[k])[:200] for k in ("reason", "ref", "via") if isinstance(req.get(k), str) and req[k]}
            ok, note = quarantine_add(req.get("client", ""), str(req.get("label", ""))[:80], allow, str(req.get("by") or req.get("user", ""))[:60],
                                      ips, meta)
        elif op == "q-remove":
            ok, note = quarantine_remove(req.get("client", ""))
        elif op == "q-release-all":
            res = [quarantine_remove(k) for k in list(load_q())]
            ok, note = all(r[0] for r in res), f"{len(res)} device{'' if len(res) == 1 else 's'} out of quarantine"
        elif op in ("list-add", "list-remove"):
            ok, note = blocklist(op[5:], req.get("list", ""))
        elif op == "special":
            ok, note = special(req.get("name", ""))
        elif op == "state":
            return json.dumps({"lists": blocklist_state(), "quarantine": load_q()})
        else:
            ok, note = False, "unknown request"
    except (sqlite3.Error, OSError, subprocess.SubprocessError) as e:
        ok, note = False, f"Pi-hole's database could not be changed: {e}"[:300]
    return json.dumps({"ok": ok, "note": note})


def main(argv):
    out = run(argv[1] if len(argv) > 1 else "{}")
    print(out)
    return 0 if json.loads(out).get("ok", True) else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
