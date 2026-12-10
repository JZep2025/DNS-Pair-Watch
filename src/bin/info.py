#!/usr/bin/env python3
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
# Writes this Pi's details to /var/lib/dnspairwatch/www/info.json (run as root every 5 minutes by cron).
# Also probes the public DNS services and appends the results to /var/lib/dnspairwatch/upstreams.csv.
import base64
import datetime
import hashlib
import json
import os
import re
import socket
import sqlite3
import struct
import subprocess
import time

BASE = os.environ.get("DPW_BASE") or os.environ.get("PIWATCH_BASE") or "/var/lib/dnspairwatch"
WWW = os.path.join(BASE, "www")
NOW = int(time.time())


def rd(p):
    try:
        with open(p, "rb") as f:
            return f.read().decode(errors="ignore").strip("\x00\n ")
    except OSError:
        return ""


def sh(cmd, timeout=20):
    try:
        return subprocess.run(cmd, shell=True, capture_output=True, text=True, timeout=timeout).stdout.strip()
    except Exception:
        return ""


def size(b):
    b = int(b or 0)
    if b >= 1e12:
        return f"{b / 1e12:.1f} TB"
    return f"{b / 1e9:.0f} GB"


def db(path):
    """Opens a Pi-hole database read only, so nothing here can change it."""
    return sqlite3.connect(f"file:{path}?mode=ro", uri=True, timeout=10)


def load(name, default):
    try:
        return json.load(open(os.path.join(BASE, name)))
    except (OSError, ValueError):
        return default


def save(name, obj):
    tmp = os.path.join(BASE, name + ".tmp")
    with open(tmp, "w") as f:
        json.dump(obj, f)
    os.replace(tmp, os.path.join(BASE, name))


info = {"host": socket.gethostname(), "generated": NOW}
ips = sh("hostname -I").split()
info["ip"] = ips[0] if ips else ""
info["model"] = rd("/proc/device-tree/model")

# ---- hardware
compat = rd("/proc/device-tree/compatible").split("\x00")
soc = next((c.split(",", 1)[1].upper() for c in compat if c.startswith("brcm,bcm")), "")
m = re.search(r"Model name:\s*(.+)", sh("LC_ALL=C lscpu"))
core = m.group(1).strip() if m else ""
khz = rd("/sys/devices/system/cpu/cpu0/cpufreq/cpuinfo_max_freq")
ghz = f"{int(khz) / 1e6:.1f} GHz" if khz.isdigit() else ""
cores = os.cpu_count() or 0
info["cpu"] = ", ".join(x for x in [soc, f"{cores} x {core}" if core else f"{cores} cores", ghz] if x)

m = re.search(r"MemTotal:\s+(\d+)", rd("/proc/meminfo"))
gib = int(m.group(1)) / 1024 / 1024 if m else 0
nominal = next((x for x in (1, 2, 4, 8, 16, 32) if x >= gib), round(gib))
info["memory"] = f"{nominal} GB ({gib:.1f} GiB usable)" if gib else ""

root_src = sh("findmnt -no SOURCE /")
try:
    disks = json.loads(sh("lsblk -J -b -d -o NAME,SIZE,TRAN,MODEL,TYPE") or "{}").get("blockdevices", [])
except ValueError:
    disks = []


def describe(d):
    label = size(d.get("size"))
    if d.get("model"):
        label += f", {d['model'].strip()}"
    if root_src.startswith("/dev/" + d["name"]):
        label += " (system disk)"
    return label


sd_disks = [d for d in disks if d["name"].startswith("mmcblk") and d.get("type") == "disk"]
ssd_disks = [d for d in disks if d.get("type") == "disk" and (d["name"].startswith("nvme") or d["name"].startswith("sd"))]
nvme = any(d["name"].startswith("nvme") for d in disks)
info["sd"] = "; ".join(describe(d) for d in sd_disks) if sd_disks else "none"
info["ssd"] = ("; ".join(("NVMe " if nvme else "USB ") + describe(d) for d in ssd_disks)) if ssd_disks else "none"

df = sh("df -B1 --output=size,used / | tail -1").split()
if len(df) == 2 and int(df[0]):
    info["disk_used"] = f"{100 * int(df[1]) / int(df[0]):.0f}% of {size(df[0])}"

m = re.search(r'^PRETTY_NAME="?([^"\n]+)', rd("/etc/os-release"), re.M)
info["os"] = m.group(1) if m else ""
info["kernel"] = sh("uname -r")
info["reboot_required"] = os.path.exists("/var/run/reboot-required")

# ---- Pi-hole versions
ver, vers = {}, []
for line in sh("pihole -v").splitlines():
    m = re.match(r"\s*(\w+) version is (\S+)(?:\s*\(Latest:\s*([^)]+)\))?", line)
    if m:
        ver[m.group(1)] = m.group(2)
        latest = (m.group(3) or "").strip()
        vers.append({"name": m.group(1), "cur": m.group(2), "latest": latest if latest not in ("", "null") else None})
info["pihole"] = " · ".join(f"{k} {v}" for k, v in ver.items())
info["pihole_versions"] = vers

# ---- DNS servers and the encrypted proxy
KNOWN = {"127.0.0.1#5053": "encrypted proxy", "1.1.1.1": "Cloudflare", "1.0.0.1": "Cloudflare",
         "8.8.8.8": "Google", "8.8.4.4": "Google", "9.9.9.9": "Quad9", "149.112.112.112": "Quad9"}
ups = [x.strip() for x in sh("pihole-FTL --config dns.upstreams").strip("[] ").split(",") if x.strip()]
info["upstreams"] = ", ".join(f"{u} ({KNOWN[u]})" if u in KNOWN else u for u in ups)

# Each public service is tested twice every 5 minutes: over encrypted DNS (port 443, what the proxy uses)
# and over ordinary DNS (port 53). The pair shows when a provider fails versus when the line blocks DNS.
PROVIDERS = [
    ("Quad9", "dns.quad9.net", "149.112.112.112", "9.9.9.9"),
    ("Google", "dns.google", "8.8.8.8", "8.8.8.8"),
    ("Cloudflare", "cloudflare-dns.com", "1.1.1.1", "1.1.1.1"),
]
q = struct.pack(">HHHHHH", 0, 0x0100, 1, 0, 0, 0) + b"".join(bytes([len(p)]) + p for p in (b"example", b"com")) + b"\0" + struct.pack(">HH", 1, 1)
qs = base64.urlsafe_b64encode(q).decode().rstrip("=")


def doh_ms(host, addr):
    url = f"https://{host}/dns-query?dns={qs}"
    # three questions over one connection: the first sets it up, the next two show the real answer time
    out = sh(f"curl -s --max-time 6 --resolve {host}:443:{addr} -H 'accept: application/dns-message' "
             f"-w '%{{http_code}} %{{time_total}} %{{time_appconnect}}\\n' -o /dev/null '{url}' -o /dev/null '{url}' -o /dev/null '{url}'")
    times = [float(p[1]) - float(p[2]) for p in (l.split() for l in out.splitlines()) if len(p) == 3 and p[0] == "200"]
    if len(times) >= 2:
        warm = sorted(times[1:])
        return round(warm[len(warm) // 2] * 1000, 1)
    return round(times[0] * 1000, 1) if times else None


def dns53_ms(addr):
    out = sh(f"dig +time=2 +tries=1 @{addr} example.com A")
    if not re.search(r"status: (NOERROR|NXDOMAIN)", out):
        return None
    m = re.search(r"Query time: (\d+)", out)
    return float(m.group(1)) if m else None


probe = {}
upath = os.path.join(BASE, "upstreams.csv")
new_file = not os.path.exists(upath)
with open(upath, "a") as f:
    if new_file:
        f.write("ts,provider,doh_ms,dns53_ms\n")
    for name, host, doh_addr, plain_addr in PROVIDERS:
        d, n = doh_ms(host, doh_addr), dns53_ms(plain_addr)
        probe[name] = (d, n)
        f.write(f"{NOW},{name},{'' if d is None else d},{'' if n is None else n}\n")
# keep about 400 days (3 lines every 5 minutes)
try:
    with open(upath) as f:
        lines = f.readlines()
    if len(lines) > 360000:
        with open(upath + ".tmp", "w") as f:
            f.writelines([lines[0]] + lines[-345000:])
        os.replace(upath + ".tmp", upath)
except OSError:
    pass
info["probe"] = {k: {"doh": v[0], "dns53": v[1]} for k, v in probe.items()}
info["probe_time"] = NOW

TOML = "/etc/dnscrypt-proxy/dnscrypt-proxy.toml"
if any(u.startswith("127.0.0.1#") for u in ups) or os.path.exists(TOML):
    info["proxy_state"] = sh("systemctl is-active dnscrypt-proxy") or "unknown"
    names = re.search(r"^server_names\s*=\s*\[(.*?)\]", rd(TOML), re.M)
    names = re.findall(r"'([^']+)'", names.group(1)) if names else []
    pretty = {"quad9-ip": "Quad9", "google-ip": "Google", "cloudflare-ip": "Cloudflare"}
    res = []
    for n in names:
        label = pretty.get(n, n)
        d = probe.get(label, (None, None))[0]
        res.append(f"{label} {d:.0f} ms" if d is not None else f"{label}: no answer")
    info["proxy_servers"] = ", ".join(res)
    info["proxy_measured"] = NOW

# ---- blocklists and the sync fingerprint
GRAVITY = "/etc/pihole/gravity.db"
parts = {}
try:
    con = db(GRAVITY)
    info["gravity_domains"] = con.execute("select count(*) from gravity").fetchone()[0]
    for key, sql in (("lists", "select address, enabled from adlist order by address"),
                     ("rules", "select type, domain, enabled from domainlist order by type, domain"),
                     ("groups", 'select name, enabled from "group" order by name')):
        parts[key] = hashlib.sha256(repr(con.execute(sql).fetchall()).encode()).hexdigest()[:10]
    con.close()
except sqlite3.Error:
    info["gravity_domains"] = None
parts["upstreams"] = hashlib.sha256(info["upstreams"].encode()).hexdigest()[:10]
try:
    info["gravity_updated"] = int(os.path.getmtime(GRAVITY))
except OSError:
    info["gravity_updated"] = None
fp = load("fp_state.json", {})
if fp.get("parts") != parts:
    fp = {"parts": parts, "since": NOW}
    save("fp_state.json", fp)
info["fp"] = parts
info["fp_since"] = fp["since"]

# nebula-sync runs on the master in Docker; its log shows the last good run and the last error
log = sh("docker logs --since 50h nebula-sync 2>&1 | tail -n 3000", timeout=30)
if log:
    log = re.sub(r"\x1b\[[0-9;]*m", "", log)

    def stamp(line):
        try:
            return int(datetime.datetime.fromisoformat(line.split()[0]).timestamp())
        except (ValueError, IndexError):
            return None
    ok = [stamp(l) for l in log.splitlines() if "Sync completed" in l]
    err = [(stamp(l), l.split(None, 2)[-1][:160]) for l in log.splitlines() if re.search(r"\b(ERR|ERROR|FTL)\b", l)]
    ok = [t for t in ok if t]
    err = [e for e in err if e[0]]
    info["nebula"] = {"last_ok": ok[-1] if ok else None, "last_err": err[-1][0] if err else None,
                      "last_err_text": err[-1][1] if err else None}

# ---- storage health
# SD card: how much is written to it. The counter resets at each boot, so it is added up across boots here.
if sd_disks:
    dev = sd_disks[0]["name"]
    stat = rd(f"/sys/block/{dev}/stat").split()
    sectors = int(stat[6]) if len(stat) > 6 else 0
    boot = rd("/proc/sys/kernel/random/boot_id")
    w = load("sd_writes.json", {"boot": None, "last": 0, "total": 0, "since": NOW, "days": {}})
    delta = sectors - w["last"] if w["boot"] == boot and sectors >= w["last"] else sectors
    w.update(boot=boot, last=sectors)
    w["total"] += delta * 512
    day = time.strftime("%Y-%m-%d", time.localtime(NOW))
    w["days"][day] = w["days"].get(day, 0) + delta * 512
    w["days"] = dict(sorted(w["days"].items())[-31:])
    save("sd_writes.json", w)
    week = [v for k, v in w["days"].items() if k != day][-7:]
    errors = sh(f"dmesg 2>/dev/null | grep -ciE '{dev}.*(error|timeout|fail)|mmc[0-9].*(error|timeout)'")
    info["sd_health"] = {"today_gb": round(w["days"].get(day, 0) / 1e9, 2),
                         "avg_day_gb": round(sum(week) / len(week) / 1e9, 2) if week else None,
                         "total_gb": round(w["total"] / 1e9, 1), "since": w["since"],
                         "errors": int(errors) if errors.isdigit() else None,
                         "log2ram": "log2ram" in sh("mount | grep ' /var/log '")}

# NVMe: the drive reports its own wear, errors and lifetime writes
if nvme:
    try:
        s = json.loads(sh("nvme smart-log /dev/nvme0 -o json") or "{}")
    except ValueError:
        s = {}
    if s:
        used = s.get("percent_used", s.get("percentage_used"))
        units = s.get("data_units_written")
        info["ssd_health"] = {
            "used_pct": used, "spare_pct": s.get("avail_spare"), "media_errors": s.get("media_errors"),
            "critical_warning": s.get("critical_warning"), "unsafe_shutdowns": s.get("unsafe_shutdowns"),
            "power_on_hours": s.get("power_on_hours"),
            "written_tb": round(units * 512000 / 1e12, 2) if isinstance(units, (int, float)) else None,
        }
    else:
        info["ssd_health"] = {"missing_tool": True}

# ---- what Pi-hole did today, read from its own query database
BLOCKED = (1, 4, 5, 6, 7, 8, 9, 10, 11, 15, 16, 18)
lt = time.localtime(NOW)
midnight = int(time.mktime((lt.tm_year, lt.tm_mon, lt.tm_mday, 0, 0, 0, 0, 0, -1)))
try:
    con = db("/etc/pihole/pihole-FTL.db")
    inb = ",".join(map(str, BLOCKED))
    total, blocked = con.execute(
        f"select count(*), sum(status in ({inb})) from queries where timestamp >= ?", (midnight,)).fetchone()
    top_blocked = con.execute(
        f"select domain, count(*) c from queries where timestamp >= ? and status in ({inb}) group by domain order by c desc limit 5",
        (midnight,)).fetchall()
    top_clients = con.execute(
        "select client, count(*) c from queries where timestamp >= ? group by client order by c desc limit 5",
        (midnight,)).fetchall()
    names = {}
    try:
        for ip, name in con.execute("select ip, name from network_addresses where name is not null and name != ''"):
            names[ip] = name
    except sqlite3.Error:
        pass
    con.close()
    info["stats"] = {
        "total": total or 0, "blocked": blocked or 0,
        "top_blocked": [[d, c] for d, c in top_blocked],
        "top_clients": [[names.get(ip, ip), ip, c] for ip, c in top_clients],
    }
except sqlite3.Error as e:
    info["stats"] = {"error": str(e)[:120]}

# ---- cooling, network link and power source
fan = "none detected"
for cd in sorted(os.listdir("/sys/class/thermal")) if os.path.isdir("/sys/class/thermal") else []:
    if cd.startswith("cooling_device"):
        t = rd(f"/sys/class/thermal/{cd}/type")
        if "fan" in t:
            cur, mx = rd(f"/sys/class/thermal/{cd}/cur_state"), rd(f"/sys/class/thermal/{cd}/max_state")
            fan = ("Active Cooler" if t == "pwm-fan" and "Raspberry Pi 5" in info["model"] else t) + (f", level {cur} of {mx}" if cur and mx else "")
            break
info["fan"] = fan
speed, duplex = rd("/sys/class/net/eth0/speed"), rd("/sys/class/net/eth0/duplex")
if speed.lstrip("-").isdigit() and int(speed) > 0:
    info["link"] = f"{int(speed)} Mb/s, {duplex} duplex"
else:
    info["link"] = "not connected" if rd("/sys/class/net/eth0/operstate") != "up" else "up"
hat, vendor = rd("/proc/device-tree/hat/product"), rd("/proc/device-tree/hat/vendor")
info["power_source"] = f"{vendor} {hat}".strip() if hat else "not reported (the HAT has no ID chip)"

tmp = os.path.join(WWW, "info.json.tmp")
with open(tmp, "w") as f:
    json.dump(info, f)
os.chmod(tmp, 0o644)
os.replace(tmp, os.path.join(WWW, "info.json"))
