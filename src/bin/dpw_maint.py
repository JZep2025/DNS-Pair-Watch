#!/usr/bin/env python3
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
# Maintenance window with rolling updates. Every 5 minutes cron calls this as root on both Pis. In the window,
# the Pi that does not serve the network goes first: backup, then the chosen updates, then a restart when one
# is needed. The Pi that serves the network starts later, and only when the first came back healthy.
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
    return _load(os.path.join(BASE, "conf", "config.json"), {"pis": [{}, {}], "shared_ip": "", "port": 8099, "https": False})


def holds_vip(vip):
    if not vip:
        return None
    out = subprocess.run(["ip", "-o", "-4", "addr", "show"], capture_output=True, text=True).stdout
    return re.search(r"inet " + re.escape(vip) + r"/", out) is not None


def me_and_peer(c):
    mine = set(subprocess.run(["hostname", "-I"], capture_output=True, text=True).stdout.split())
    me = next((i for i, p in enumerate(c["pis"]) if p.get("ip") in mine), 0)
    return me, c["pis"][1 - me]


def dns_alive(ip):
    q = struct.pack(">HHHHHH", random.randint(0, 65535), 0x0100, 1, 0, 0, 0) + b"\x02pi\x04hole\x00" + struct.pack(">HH", 1, 1)
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        s.settimeout(3)
        for _ in range(3):
            try:
                s.sendto(q, (ip, 53))
                s.recvfrom(512)
                return True
            except OSError:
                time.sleep(1)
    return False


def peer_state(c, peer):
    import ssl
    url = f"{'https' if c['https'] else 'http'}://{peer['ip']}:{peer.get('port') or c['port']}/maint.json"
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
    me, peer = me_and_peer(g)
    serving = holds_vip(g.get("shared_ip"))
    first = (not serving) if serving is not None else me == 1
    if first:
        return run(c, start, peer.get("ip", ""), state)
    # the Pi that serves the network waits, then goes only when the first one is healthy again
    if now < start + c["offset_min"] * 60:
        return
    ps = peer_state(g, peer) if peer.get("ip") else None
    ok = ps and ps.get("window") == start and ps.get("state") == "done" and dns_alive(peer["ip"])
    if not ok:
        if now < start + c["offset_min"] * 60 + 3600 and (ps or {}).get("state") in ("running", "restarting", None):
            return
        why = "the other Pi did not finish its maintenance in good health" if ps else "the other Pi could not be asked"
        state.update(window=start, state="skipped", finished=int(now), note=why, steps=[])
        _save(STATE, state)
        audit("maint.end", "skipped", why)
        return
    run(c, start, peer["ip"], state)


if __name__ == "__main__":
    if len(sys.argv) == 2 and sys.argv[1] == "tick":
        tick()
    else:
        print("usage: dpw_maint.py tick")
