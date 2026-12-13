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
import shlex
import shutil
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


# ---- where Pi-hole runs: installed directly, or in a Docker container named in local.json (written by the installer)
try:
    PHC = json.load(open(os.path.join(BASE, "local.json"))).get("pihole_container") or ""
except (OSError, ValueError):
    PHC = ""
if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,62}", PHC):
    PHC = ""
PH = f"docker exec {PHC} " if PHC else ""
PIHOLE_DIR = "/etc/pihole"
if PHC:
    PIHOLE_DIR = sh("docker inspect -f '{{range .Mounts}}{{if eq .Destination \"/etc/pihole\"}}{{.Source}}{{end}}{{end}}' " + PHC) or "/etc/pihole"

info = {"host": socket.gethostname(), "generated": NOW}
info["pihole_runtime"] = f"Docker container {PHC}" if PHC else "installed on the system"
ips = sh("hostname -I").split()
info["ip"] = ips[0] if ips else ""
info["model"] = rd("/proc/device-tree/model")
IS_PI = info["model"].startswith("Raspberry Pi")
if not info["model"]:
    # any other Linux machine: the maker and product name its firmware reports
    vendor, product = rd("/sys/class/dmi/id/sys_vendor"), rd("/sys/class/dmi/id/product_name")
    info["model"] = " ".join(x for x in (vendor, product) if x and "O.E.M" not in x and "Default string" not in x) or sh("uname -m")
info["is_pi"] = IS_PI

# ---- a restart started from the dashboard is finished once this runs again after the boot
try:
    act = json.load(open(os.path.join(WWW, "action.json")))
except (OSError, ValueError):
    act = {}
if act.get("state") == "restarting":
    m = re.search(r"^btime (\d+)", rd("/proc/stat"), re.M)
    btime = int(m.group(1)) if m else 0
    if btime > act.get("started", 0):
        note = f"back up {NOW - act['started']} s after the restart was asked for"
        if act.get("action") == "eeprom-update":
            m = re.search(r"^(\d{4}/\d{2}/\d{2})", sh("vcgencmd bootloader_version"), re.M)
            note = (f"boot firmware now dated {m.group(1)}, " if m else "") + note
        act.update(state="done", finished=NOW, note=note)
    elif NOW - act.get("started", 0) > 900:
        act.update(state="failed", finished=NOW, note="the Pi did not restart, try again or restart it by hand")
    if act["state"] != "restarting":
        with open(os.path.join(WWW, "action.json.tmp"), "w") as f:
            json.dump(act, f)
        os.chmod(os.path.join(WWW, "action.json.tmp"), 0o644)
        os.replace(os.path.join(WWW, "action.json.tmp"), os.path.join(WWW, "action.json"))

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
BUS = {"nvme": "NVMe", "usb": "USB", "sata": "SATA", "ata": "SATA", "sas": "SAS"}
info["ssd"] = "; ".join(f"{BUS.get(d.get('tran') or '', 'NVMe' if d['name'].startswith('nvme') else 'Disk')} {describe(d)}"
                        for d in ssd_disks) if ssd_disks else "none"

df = sh("df -B1 --output=size,used / | tail -1").split()
if len(df) == 2 and int(df[0]):
    info["disk_used"] = f"{100 * int(df[1]) / int(df[0]):.0f}% of {size(df[0])}"

m = re.search(r'^PRETTY_NAME="?([^"\n]+)', rd("/etc/os-release"), re.M)
info["os"] = m.group(1) if m else ""
info["kernel"] = sh("uname -r")
info["reboot_required"] = os.path.exists("/var/run/reboot-required")

# ---- Pi-hole versions
ver, vers = {}, []
for line in sh(PH + "pihole -v").splitlines():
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
ups = [x.strip() for x in sh(PH + "pihole-FTL --config dns.upstreams").strip("[] ").split(",") if x.strip()]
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
    toml = rd(TOML)
    names = re.search(r"^server_names\s*=\s*\[(.*?)\]", toml, re.M)
    names = re.findall(r"""['"]([^'"]+)['"]""", names.group(1)) if names else []
    pretty = {"quad9-ip": "Quad9", "google-ip": "Google", "cloudflare-ip": "Cloudflare"}
    avail = re.findall(r"""^\s*\[static\.['"]([^'"]+)['"]\]""", toml, re.M)
    lb = re.search(r"""^lb_strategy\s*=\s*['"]([^'"]+)['"]""", toml, re.M)
    info["proxy_choice"] = {"available": [{"name": n, "label": pretty.get(n, n), "ms": probe.get(pretty.get(n, n), (None, None))[0],
                                           "used": n in names} for n in avail],
                            "strategy": lb.group(1) if lb else "p2"}
    res = []
    for n in names:
        label = pretty.get(n, n)
        d = probe.get(label, (None, None))[0]
        res.append(f"{label} {d:.0f} ms" if d is not None else f"{label}: no answer")
    info["proxy_servers"] = ", ".join(res)
    info["proxy_measured"] = NOW

# ---- blocklists and the sync fingerprint
GRAVITY = os.path.join(PIHOLE_DIR, "gravity.db")
parts, detail = {}, {}
try:
    con = db(GRAVITY)
    info["gravity_domains"] = con.execute("select count(*) from gravity").fetchone()[0]
    try:
        info["gravity_built"] = int(con.execute("select value from info where property = 'updated'").fetchone()[0])
    except (sqlite3.Error, TypeError, ValueError):
        info["gravity_built"] = None
    for key, sql in (("lists", "select address, enabled from adlist order by address"),
                     ("rules", "select type, domain, enabled from domainlist order by type, domain"),
                     ("groups", 'select name, enabled from "group" order by name')):
        rows = con.execute(sql).fetchall()
        parts[key] = hashlib.sha256(repr(rows).encode()).hexdigest()[:10]
        # the entries themselves, so the page can say exactly what differs between the two Pis
        TYPES = {0: "allow", 1: "deny", 2: "allow regex", 3: "deny regex"}
        if key == "lists":
            detail[key] = [f"{a}{'' if e else ' (off)'}" for a, e in rows][:400]
        elif key == "rules":
            detail[key] = [f"{TYPES.get(t, t)} {d}{'' if e else ' (off)'}" for t, d, e in rows][:1000]
        else:
            detail[key] = [f"{n}{'' if e else ' (off)'}" for n, e in rows][:200]
    con.close()
except sqlite3.Error:
    info["gravity_domains"] = None
parts["upstreams"] = hashlib.sha256(info["upstreams"].encode()).hexdigest()[:10]
detail["upstreams"] = [u.strip() for u in info["upstreams"].split(",") if u.strip()]
# local DNS records and CNAMEs live in pihole.toml
try:
    import tomllib
    with open(os.path.join(PIHOLE_DIR, "pihole.toml"), "rb") as f:
        toml_all = tomllib.load(f)
    dns = toml_all.get("dns", {})
    # where Pi-hole's own web interface listens, for the link on each card: "80o,443os,[::]:80o" and the like
    ports = [p.strip() for p in str(toml_all.get("webserver", {}).get("port", "80")).split(",") if p.strip() and not p.strip().startswith("[")]
    web = next(((("https" if "s" in p.split(":")[-1].lstrip("0123456789") else "http"), int(re.match(r"(?:[\d.]+:)?(\d+)", p).group(1)))
                for p in sorted(ports, key=lambda p: "s" not in p.split(":")[-1].lstrip("0123456789")) if re.match(r"(?:[\d.]+:)?\d+", p)), ("http", 80))
    if PHC:
        # in Docker the port inside the container is published on another port of the host
        try:
            pub = json.loads(sh(f"docker inspect -f '{{{{json .NetworkSettings.Ports}}}}' {shlex.quote(PHC)}") or "{}") or {}
            host = (pub.get(f"{web[1]}/tcp") or [{}])[0].get("HostPort")
            if host:
                web = (web[0], int(host))
        except (ValueError, IndexError, AttributeError):
            pass
    info["pihole_web"] = {"scheme": web[0], "port": web[1]}
    detail["records"] = sorted(" ".join(str(h).split()) for h in dns.get("hosts", []))
    detail["records"] += sorted("CNAME " + str(c) for c in dns.get("cnameRecords", []))
    parts["records"] = hashlib.sha256(repr(detail["records"]).encode()).hexdigest()[:10]
except (ImportError, OSError, ValueError):
    pass
info["lists_detail"] = detail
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

# ---- the web service runs as nobody and counts queries for any period straight from the query
# database. Say where that database is, and give nobody read access to that one file only.
FTLDB = os.path.join(PIHOLE_DIR, "pihole-FTL.db")
try:
    with open(os.path.join(BASE, "ftl_db"), "w") as f:
        f.write(FTLDB + "\n")
    os.chmod(os.path.join(BASE, "ftl_db"), 0o644)
except OSError:
    pass
if os.path.exists(FTLDB) and shutil.which("setfacl"):
    dmode = os.stat(PIHOLE_DIR).st_mode
    if not dmode & 0o001:
        sh(f"setfacl -m u:nobody:x {shlex.quote(PIHOLE_DIR)}")
    # the blocklist database too, so the page can say which list or rule holds a name. Pi-hole replaces this
    # file at every gravity update, so the grant is renewed with every details run
    GDB = os.path.join(PIHOLE_DIR, "gravity.db")
    for f in (FTLDB, FTLDB + "-wal", FTLDB + "-shm", GDB, GDB + "-wal", GDB + "-shm"):
        if os.path.exists(f) and not os.stat(f).st_mode & 0o004 and "user:nobody:r" not in sh(f"getfacl -p {shlex.quote(f)}"):
            sh(f"setfacl -m u:nobody:r {shlex.quote(f)}")

# ---- what Pi-hole did today, read from its own query database
BLOCKED = (1, 4, 5, 6, 7, 8, 9, 10, 11, 15, 16, 18)
lt = time.localtime(NOW)
midnight = int(time.mktime((lt.tm_year, lt.tm_mon, lt.tm_mday, 0, 0, 0, 0, 0, -1)))
try:
    con = db(os.path.join(PIHOLE_DIR, "pihole-FTL.db"))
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
# the network port the default route uses (eth0 on a Pi, enp1s0 and the like elsewhere)
m = re.search(r"\bdev (\S+)", sh("ip route show default"))
nic = m.group(1) if m else "eth0"
speed, duplex = rd(f"/sys/class/net/{nic}/speed"), rd(f"/sys/class/net/{nic}/duplex")
if os.path.isdir(f"/sys/class/net/{nic}/wireless"):
    info["link"] = f"Wi-Fi ({nic})"
elif speed.lstrip("-").isdigit() and int(speed) > 0:
    info["link"] = f"{int(speed)} Mb/s, {duplex} duplex" + ("" if nic == "eth0" else f" ({nic})")
else:
    info["link"] = "not connected" if rd(f"/sys/class/net/{nic}/operstate") != "up" else "up"
hat, vendor = rd("/proc/device-tree/hat/product"), rd("/proc/device-tree/hat/vendor")
if IS_PI:
    info["power_source"] = f"{vendor} {hat}".strip() if hat else "not reported (no HAT with an ID chip)"
else:
    info["power_source"] = "mains" if not os.path.isdir("/sys/class/power_supply/BAT0") else "battery or mains"

# ---- board, memory and boot firmware
cpuinfo = rd("/proc/cpuinfo")
MAKERS = {0: "Sony UK", 1: "Egoman", 2: "Embest", 3: "Sony Japan", 4: "Embest", 5: "Stadium"}
PROCS = {0: "BCM2835", 1: "BCM2836", 2: "BCM2837", 3: "BCM2711", 4: "BCM2712"}
RAM = {"BCM2712": ("LPDDR4X", "4267 MT/s"), "BCM2711": ("LPDDR4", "3200 MT/s"), "BCM2837": ("LPDDR2", None),
       "BCM2836": ("LPDDR2", None), "BCM2835": ("SDRAM", None)}
m = re.search(r"^Revision\s*:\s*([0-9a-fA-F]+)", cpuinfo, re.M)
if IS_PI and m and int(m.group(1), 16) & (1 << 23):
    code = int(m.group(1), 16)
    proc = PROCS.get((code >> 12) & 0xF, "")
    info["board"] = f"revision 1.{code & 0xF}, made by {MAKERS.get((code >> 16) & 0xF, 'an unknown factory')} (code {m.group(1).lower()})"
    kind, rated = RAM.get(proc, ("", None))
    cfg = re.search(r"=(\d+)", sh("vcgencmd get_config sdram_freq"))
    parts_ = [kind] if kind else []
    if rated:
        parts_.append(f"rated {rated}")
    if cfg and int(cfg.group(1)) > 0:
        parts_.append(f"clock set to {cfg.group(1)} MHz")
    info["ram"] = ", ".join(parts_)
    boot = sh("vcgencmd bootloader_version").splitlines()
    if boot and re.match(r"\d{4}/\d{2}/\d{2}", boot[0]):
        try:
            info["bootloader"] = datetime.datetime.strptime(boot[0][:10], "%Y/%m/%d").strftime("%-d %b %Y")
        except ValueError:
            pass
    info["board_year_note"] = "the Pi does not record when it was made"
    # boot firmware updates (Pi 4 and Pi 5 keep it on a chip on the board)
    if shutil.which("rpi-eeprom-update"):
        out = sh("rpi-eeprom-update", timeout=60)
        cur = re.search(r"CURRENT:.*\((\d+)\)", out)
        new = re.search(r"LATEST:.*\((\d+)\)", out)
        state = "update available" if "update available" in out else "up to date" if "up to date" in out else ""
        if state:
            info["eeprom"] = {"state": state, "current": int(cur.group(1)) if cur else None,
                              "latest": int(new.group(1)) if new else None}
elif not IS_PI:
    bv, bn = rd("/sys/class/dmi/id/board_vendor"), rd("/sys/class/dmi/id/board_name")
    bios = rd("/sys/class/dmi/id/bios_date")
    info["board"] = " ".join(x for x in (bv, bn) if x and "Default string" not in x) or "not reported"
    if bios:
        info["bootloader"] = f"firmware dated {bios}"
    dmi = sh("dmidecode -t memory 2>/dev/null")
    for block in dmi.split("\n\n"):
        if "Memory Device" in block and not re.search(r"Size:\s*No Module", block):
            t = re.search(r"^\s*Type:\s*(\S+)", block, re.M)
            s = re.search(r"^\s*Configured Memory Speed:\s*(\d+ MT/s)", block, re.M) or re.search(r"^\s*Speed:\s*(\d+ MT/s)", block, re.M)
            mk = re.search(r"^\s*Manufacturer:\s*(.+)", block, re.M)
            info["ram"] = ", ".join(x for x in [t.group(1) if t else "", f"running at {s.group(1)}" if s else "",
                                                mk.group(1).strip() if mk and "Unknown" not in mk.group(1) else ""] if x)
            break
    if "ram" not in info and not shutil.which("dmidecode"):
        info["ram"] = "install dmidecode to see the memory type"

# ---- SSD and SD card: who made them, what kind they are, how fast they are connected
GEN = {"2.5": 1, "5.0": 2, "8.0": 3, "16.0": 4, "32.0": 5, "64.0": 6}
LANE_MBS = {1: 250, 2: 500, 3: 985, 4: 1969, 5: 3938, 6: 7563}     # usable MB/s per PCIe lane


def pcie_link(dev, which):
    m = re.match(r"([\d.]+) GT/s", rd(f"{dev}/{which}_link_speed"))
    w = rd(f"{dev}/{which}_link_width")
    if not m or not w.isdigit() or m.group(1) not in GEN:
        return None
    g = GEN[m.group(1)]
    return {"gen": g, "lanes": int(w), "mbs": LANE_MBS[g] * int(w)}


if os.path.isdir("/sys/class/nvme/nvme0"):
    dev = os.path.realpath("/sys/class/nvme/nvme0/device")
    try:
        idc = json.loads(sh("nvme id-ctrl /dev/nvme0 -o json") or "{}")
    except ValueError:
        idc = {}
    slot = os.path.basename(dev)
    maker = ""
    try:
        f_ = shlex.split(sh(f"lspci -mm -s {slot}"))
        maker = f_[2] if len(f_) > 2 else ""
    except ValueError:
        pass
    v = idc.get("ver") or 0
    frmw = idc.get("frmw") or 0
    info["ssd_detail"] = {
        "maker": maker, "model": (idc.get("mn") or rd("/sys/class/nvme/nvme0/model")).strip(),
        "firmware": (idc.get("fr") or rd("/sys/class/nvme/nvme0/firmware_rev")).strip(),
        "fw_slots": (frmw >> 1) & 0x7 or None, "nvme": f"{v >> 16}.{(v >> 8) & 0xFF}" if v else "",
        "now": pcie_link(dev, "current"), "max": pcie_link(dev, "max"),
    }

SD_MAKERS = {0x01: "Panasonic", 0x02: "Toshiba (Kioxia)", 0x03: "SanDisk", 0x1b: "Samsung", 0x1d: "ADATA", 0x27: "Phison",
             0x28: "Lexar", 0x31: "Silicon Power", 0x41: "Kingston", 0x74: "Transcend", 0x76: "Patriot", 0x82: "Sony"}
SD_MODES = [("sdr104", "UHS-I SDR104", 104), ("ddr50", "UHS-I DDR50", 50), ("sdr50", "UHS-I SDR50", 50),
            ("sdr25", "UHS-I SDR25", 25), ("sdr12", "UHS-I SDR12", 12.5), ("high-speed", "High Speed", 25), ("legacy", "Default Speed", 12.5)]
if sd_disks:
    dev = sd_disks[0]["name"]
    cd = os.path.realpath(f"/sys/block/{dev}/device")
    if rd(f"{cd}/type") == "SD":
        sd = {"product": rd(f"{cd}/name"), "date": rd(f"{cd}/date"), "oem": ""}
        try:
            mid = int(rd(f"{cd}/manfid"), 16)
            sd["maker"] = SD_MAKERS.get(mid, f"maker code 0x{mid:02x}")
        except ValueError:
            pass
        try:
            oem = bytes.fromhex(rd(f"{cd}/oemid")[2:].rjust(4, "0")).decode("ascii")
            sd["oem"] = oem if oem.isalnum() else ""
        except ValueError:
            pass
        gb = int(sd_disks[0].get("size") or 0) / 1e9
        sd["kind"] = "SDXC" if gb > 33 else "SDHC" if gb > 2.1 else "SD"
        # the card's status register holds its speed class, UHS speed grade, video class and app performance class
        ssr = rd(f"{cd}/ssr")
        if len(ssr) >= 64:
            b = bytes.fromhex(ssr[:64])
            cls = {0: None, 1: 2, 2: 4, 3: 6, 4: 10}.get(b[8])
            uhs, vid, app = b[14] >> 4, b[15], b[21] & 0x0F
            sd["classes"] = [x for x in [f"Class {cls}" if cls else "", f"U{uhs}" if uhs else "", f"V{vid}" if vid else "", f"A{app}" if app else ""] if x]
            sd["min_write"] = max([cls or 0, 10 if uhs == 1 else 30 if uhs == 3 else 0, vid or 0]) or None
        # how the Pi runs the card right now (debugfs, readable by root)
        host = os.path.basename(os.path.dirname(cd))
        ios = rd(f"/sys/kernel/debug/{host}/ios").lower()
        m = re.search(r"timing spec:\s*\d+\s*\(([^)]*)\)", ios)
        if m:
            sd["mode"] = next(({"name": n, "mbs": s} for k, n, s in SD_MODES if k in m.group(1)), {"name": m.group(1), "mbs": None})
        info["sd_detail"] = sd

# ---- peripherals
USB_SPEED = {"1.5": "USB 1 low speed", "12": "USB 1.1 (12 Mb/s)", "480": "USB 2.0 (480 Mb/s)", "5000": "USB 3 (5 Gb/s)",
             "10000": "USB 3 (10 Gb/s)", "20000": "USB 3 (20 Gb/s)"}
USB_KIND = {"01": "audio", "02": "communications", "03": "keyboard, mouse or other input", "06": "camera or scanner",
            "07": "printer", "08": "storage", "0a": "communications", "0b": "smart card reader", "0e": "video",
            "e0": "wireless (Bluetooth or Wi-Fi)", "ef": "multi function", "ff": "vendor specific"}
periph = {}
usb = []
ub = "/sys/bus/usb/devices"
for d in sorted(os.listdir(ub)) if os.path.isdir(ub) else []:
    p_ = f"{ub}/{d}"
    if ":" in d or d.startswith("usb") or rd(f"{p_}/bDeviceClass") == "09":
        continue                                   # interfaces, root hubs and hubs are not devices you plugged in
    vid, pid = rd(f"{p_}/idVendor"), rd(f"{p_}/idProduct")
    name = " ".join(x for x in (rd(f"{p_}/manufacturer"), rd(f"{p_}/product")) if x)
    if not name:
        m = re.search(r"ID \S+ (.+)", sh(f"lsusb -d {vid}:{pid}"))
        name = m.group(1).strip() if m else f"USB device {vid}:{pid}"
    kinds = sorted({USB_KIND.get(rd(f"{ub}/{i}/bInterfaceClass"), "") for i in os.listdir(ub) if i.startswith(d + ":")} - {""})
    detail = [USB_SPEED.get(rd(f"{p_}/speed"), rd(f"{p_}/speed") + " Mb/s")]
    if kinds:
        detail.append(", ".join(kinds))
    if rd(f"{p_}/bMaxPower"):
        detail.append(f"draws up to {rd(f'{p_}/bMaxPower')}")
    detail.append(f"id {vid}:{pid}")
    usb.append({"name": name, "detail": ", ".join(detail)})
periph["usb"] = usb
pcie = []
for line in sh("lspci -mm").splitlines():
    try:
        f_ = shlex.split(line)
    except ValueError:
        continue
    if len(f_) >= 4 and "bridge" not in f_[1].lower():
        pcie.append({"name": f"{f_[2]} {f_[3]}", "detail": f_[1]})
periph["pcie"] = pcie
if hat:
    periph["hat"] = [{"name": f"{vendor} {hat}".strip(), "detail": f"version {rd('/proc/device-tree/hat/product_ver')}" if rd("/proc/device-tree/hat/product_ver") else ""}]
else:
    periph["hat"] = []


def edid_name(path):
    try:
        e = open(path, "rb").read()
    except OSError:
        return ""
    for o in (54, 72, 90, 108):
        if len(e) >= o + 18 and e[o:o + 3] == b"\0\0\0" and e[o + 3] == 0xFC:
            return e[o + 5:o + 18].split(b"\n")[0].decode(errors="ignore").strip()
    return ""


displays = []
drm = "/sys/class/drm"
for c_ in sorted(os.listdir(drm)) if os.path.isdir(drm) else []:
    if "-" in c_ and rd(f"{drm}/{c_}/status") == "connected":
        mode = (rd(f"{drm}/{c_}/modes").splitlines() or [""])[0]
        displays.append({"name": edid_name(f"{drm}/{c_}/edid") or "display", "detail": ", ".join(x for x in (c_.split("-", 1)[1], mode) if x)})
periph["displays"] = displays
cams = []
tool = shutil.which("rpicam-hello") or shutil.which("libcamera-hello")
if tool:
    for line in sh(f"{tool} --list-cameras -n -t 1", timeout=10).splitlines():
        m = re.match(r"\s*(\d+)\s*:\s*(\S+)\s*\[([^\]]+)\]", line)
        if m:
            cams.append({"name": m.group(2), "detail": m.group(3).split(" (")[0]})
periph["cameras"] = cams


def blocked(kind):
    for r_ in os.listdir("/sys/class/rfkill") if os.path.isdir("/sys/class/rfkill") else []:
        if rd(f"/sys/class/rfkill/{r_}/type") == kind:
            return rd(f"/sys/class/rfkill/{r_}/soft") == "1" or rd(f"/sys/class/rfkill/{r_}/hard") == "1"
    return None


wifi = []
for n_ in sorted(os.listdir("/sys/class/net")):
    if os.path.isdir(f"/sys/class/net/{n_}/wireless"):
        state = "switched off" if blocked("wlan") else ("connected" if rd(f"/sys/class/net/{n_}/operstate") == "up" else "on, not connected")
        m = re.search(rf"^\s*{re.escape(n_)}:\s*\S+\s+\S+\s+(-?\d+)", rd("/proc/net/wireless"), re.M)
        wifi.append({"name": n_, "detail": state + (f", signal {m.group(1)} dBm" if m and state == "connected" else "")})
periph["wifi"] = wifi
bt = []
if os.path.isdir("/sys/class/bluetooth"):
    for h_ in sorted(os.listdir("/sys/class/bluetooth")):
        if ":" not in h_:
            bt.append({"name": h_, "detail": "switched off" if blocked("bluetooth") else "on"})
periph["bluetooth"] = bt
nics = []
for n_ in sorted(os.listdir("/sys/class/net")):
    if os.path.exists(f"/sys/class/net/{n_}/device") and not os.path.isdir(f"/sys/class/net/{n_}/wireless"):
        sp = rd(f"/sys/class/net/{n_}/speed")
        up_ = rd(f"/sys/class/net/{n_}/operstate") == "up"
        nics.append({"name": n_, "detail": (f"{int(sp)} Mb/s" if up_ and sp.lstrip("-").isdigit() and int(sp) > 0 else "up" if up_ else "not connected")})
periph["network"] = nics
info["peripherals"] = periph

# ---- Docker containers on this machine, and whether Docker Compose manages them (then they can be updated)
cont = []
if shutil.which("docker"):
    fmt = '{{.Names}}|{{.Image}}|{{.Status}}|{{.Label "com.docker.compose.project"}}'
    for line in sh(f"docker ps --format '{fmt}'", timeout=20).splitlines():
        f_ = line.split("|")
        if len(f_) == 4:
            cont.append({"name": f_[0], "image": f_[1], "status": f_[2], "compose": f_[3]})
info["containers"] = cont

# ---- nebula-sync: where it sends to, how often, and how its last sync went. Passwords are never read out.
neb = None
for c in cont:
    if "nebula-sync" in c["image"].lower():
        neb = {"name": c["name"], "status": c["status"]}
        break
if neb is None and shutil.which("docker"):
    for line in sh("docker ps -a --format '{{.Names}}|{{.Image}}|{{.Status}}'", timeout=20).splitlines():
        f_ = line.split("|")
        if len(f_) == 3 and "nebula-sync" in f_[1].lower():
            neb = {"name": f_[0], "status": f_[2]}
            break
if neb:
    env = {}
    try:
        for kv in json.loads(sh(f"docker inspect -f '{{{{json .Config.Env}}}}' {shlex.quote(neb['name'])}") or "[]"):
            k, _, v = kv.partition("=")
            env[k] = v
    except ValueError:
        pass
    hosts = lambda v: [x.split("|")[0].strip() for x in v.split(",") if x.strip()]
    neb["running"] = neb["status"].startswith("Up")
    neb["cron"] = env.get("CRON", "")
    neb["full"] = env.get("FULL_SYNC", "").lower() == "true"
    neb["primary"] = (hosts(env.get("PRIMARY", "")) or [""])[0]
    neb["replicas"] = hosts(env.get("REPLICAS", ""))
    stamp = lambda l: int(datetime.datetime.fromisoformat(l.split()[0][:19] + "+00:00").timestamp())
    for line in sh(f"docker logs -t --tail 500 {shlex.quote(neb['name'])} 2>&1", timeout=20).splitlines():
        try:
            if "Sync completed" in line:
                neb["last_ok"] = stamp(line)
            elif "Sync failed" in line or re.search(r' (ERR|FTL) |"level":"(error|fatal)"', line):
                neb["last_fail"] = stamp(line)
                neb["last_error"] = re.sub(r'\|[^ ,"]+', "|***", line.split(" ", 1)[-1])[:160]
        except ValueError:
            pass
info["nebula"] = neb

# ---- keepalived: running or not, and the state it reported last (main, backup or fault)
if shutil.which("keepalived") or os.path.exists("/etc/keepalived/keepalived.conf"):
    ka = {"active": sh("systemctl is-active keepalived") == "active", "ours": False, "state": None, "since": None}
    try:
        ka["ours"] = "# Written by DNS Pair Watch." in open("/etc/keepalived/keepalived.conf").read(4000)
    except OSError:
        pass
    try:
        k = json.load(open(os.path.join(WWW, "keepalived.json")))
        ka["state"], ka["since"] = k.get("state"), k.get("since")
    except (OSError, ValueError):
        pass
    info["keepalived"] = ka
else:
    info["keepalived"] = None

# ---- backup destinations: the public half of the key rsync uses, and the cloud remotes rclone knows
try:
    targets = json.load(open(os.path.join(BASE, "conf", "backup_targets.json"))).get("targets", [])
except (OSError, ValueError):
    targets = []
key = os.path.join(BASE, "ssh", "id_ed25519")
if any(t.get("type") == "rsync" for t in targets) and not os.path.exists(key):
    os.makedirs(os.path.dirname(key), mode=0o700, exist_ok=True)
    sh(f"ssh-keygen -q -t ed25519 -N '' -C 'dns-pair-watch backup {socket.gethostname()}' -f {key}")
info["backup_ssh_pub"] = rd(key + ".pub") if os.path.exists(key + ".pub") else ""
info["rclone_remotes"] = [r.rstrip(":") for r in sh("rclone listremotes 2>/dev/null").split()] if shutil.which("rclone") else None
info["smbclient"] = bool(shutil.which("smbclient"))

tmp = os.path.join(WWW, "info.json.tmp")
with open(tmp, "w") as f:
    json.dump(info, f)
os.chmod(tmp, 0o644)
os.replace(tmp, os.path.join(WWW, "info.json"))
