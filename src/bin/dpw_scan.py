#!/usr/bin/env python3
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
"""Vulnerability scan of your own local networks with nmap, started from the Security page and run as root.

Limits that cannot be switched off: only private IPv4 ranges (10/8, 172.16/12, 192.168/16), no range wider than a /20,
at most 4096 addresses in one scan, a gentle pace, and nothing at all without the owner's recorded statement that they
own every device there or have written permission to scan them. Scanning networks or devices you do not own or
manage is against the law in many countries."""
import ipaddress
import json
import os
import pwd
import re
import shutil
import subprocess
import sys
import time
import xml.etree.ElementTree as ET

BASE = os.environ.get("DPW_BASE") or "/var/lib/dnspairwatch"
DIR = os.path.join(BASE, "scan")
CONF = os.path.join(BASE, "conf", "scan.json")
STATE = os.path.join(DIR, "state.json")
RESULT = os.path.join(DIR, "result.json")
PRIVATE = [ipaddress.ip_network(n) for n in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16")]
MAX_ADDRESSES = 4096

# open ports worth a look on a home or small office network, and why
RISKY = {
    21: "FTP sends passwords in clear text", 23: "Telnet sends passwords in clear text and is a favourite of botnets",
    53: "answers DNS itself, so devices pointed at it go around Pi-hole", 69: "TFTP has no passwords at all",
    111: "RPC portmapper, rarely needed and often abused", 135: "Windows RPC open to the network", 139: "old NetBIOS file sharing",
    445: "Windows file sharing (SMB) open to the network", 512: "rexec, a remote shell without encryption",
    513: "rlogin, a remote login without encryption", 514: "rsh, a remote shell without encryption",
    1433: "Microsoft SQL Server open to the network", 1883: "MQTT without TLS, messages and passwords travel in clear text",
    2049: "NFS file sharing open to the network", 2375: "Docker API without TLS gives full control of the machine",
    3306: "MySQL or MariaDB open to the network", 3389: "Remote Desktop open to the network", 5432: "PostgreSQL open to the network",
    5555: "Android debug bridge, full control of the device", 5900: "VNC remote control, often without a strong password",
    6379: "Redis, usually without a password", 8291: "MikroTik Winbox management", 9200: "Elasticsearch, often without a password",
    11211: "memcached, often abused for attacks", 27017: "MongoDB, often without a password",
}


def load(path, default):
    try:
        with open(path) as f:
            v = json.load(f)
        return v if isinstance(v, type(default)) else default
    except (OSError, ValueError):
        return default


def save(path, obj, owner="nobody"):
    tmp = path + ".tmp"
    with open(tmp, "w") as f:
        json.dump(obj, f)
    os.chmod(tmp, 0o640)
    try:
        u = pwd.getpwnam(owner)
        os.chown(tmp, 0, u.pw_gid)
    except (KeyError, OSError):
        os.chmod(tmp, 0o644)
    os.replace(tmp, path)


def check_targets(nets):
    """Returns (list of networks, None) or (None, why not)."""
    out, total = [], 0
    for n in nets:
        try:
            net = ipaddress.ip_network(str(n).strip(), strict=False)
        except ValueError:
            return None, f"{n} is not a network like 192.168.2.0/24"
        if net.version != 4 or not any(net.subnet_of(p) for p in PRIVATE):
            return None, f"{net} is not a private IPv4 range, only 10.0.0.0/8, 172.16.0.0/12 and 192.168.0.0/16 can be scanned"
        if net.prefixlen < 20:
            return None, f"{net} is wider than a /20, split it into the networks you really use"
        if net not in out:
            out.append(net)
            total += net.num_addresses
    if not out:
        return None, "no network to scan"
    if total > MAX_ADDRESSES:
        return None, f"{total} addresses is more than the {MAX_ADDRESSES} one scan may cover"
    return out, None


def auto_targets():
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    import dpw_guard
    return [str(n.network) for _, n in dpw_guard.local_nets()]


def parse(xml_text, pis=()):
    hosts = []
    root = ET.fromstring(xml_text)
    for h in root.findall("host"):
        if (h.find("status") is not None and h.find("status").get("state") != "up"):
            continue
        addr = mac = vendor = ""
        for a in h.findall("address"):
            if a.get("addrtype") == "ipv4":
                addr = a.get("addr", "")
            elif a.get("addrtype") == "mac":
                mac, vendor = a.get("addr", "").lower(), a.get("vendor", "")
        name = next((n.get("name", "") for n in h.findall("hostnames/hostname")), "")
        ports = []
        for p in h.findall("ports/port"):
            st = p.find("state")
            if st is None or st.get("state") != "open":
                continue
            num = int(p.get("portid", 0))
            svc = p.find("service")
            item = {"port": num, "proto": p.get("protocol", "tcp"), "service": svc.get("name", "") if svc is not None else "",
                    "product": " ".join(x for x in ((svc.get("product", ""), svc.get("version", "")) if svc is not None else ()) if x).strip(),
                    "risk": "", "cves": []}
            if num in RISKY and not (num == 53 and addr in pis):
                item["risk"] = RISKY[num]
            for sc in p.findall("script"):
                if sc.get("id") != "vulners":
                    continue
                for t in sc.iter("table"):
                    e = {x.get("key"): (x.text or "") for x in t.findall("elem")}
                    if e.get("type") == "cve" and e.get("id"):
                        try:
                            cvss = float(e.get("cvss") or 0)
                        except ValueError:
                            cvss = 0.0
                        item["cves"].append({"id": e["id"], "cvss": cvss, "exploit": e.get("is_exploit") == "true"})
            item["cves"] = sorted({c["id"]: c for c in item["cves"]}.values(), key=lambda c: -c["cvss"])[:10]
            ports.append(item)
        hosts.append({"ip": addr, "mac": mac, "vendor": vendor, "name": name, "ports": ports,
                      "findings": sum(1 for p in ports if p["risk"]) + sum(1 for p in ports for c in p["cves"] if c["cvss"] >= 7)})
    hosts.sort(key=lambda x: tuple(int(p) for p in x["ip"].split(".")) if re.fullmatch(r"[\d.]+", x["ip"]) else (999,))
    return hosts


def run():
    conf = load(CONF, {})
    os.makedirs(DIR, mode=0o755, exist_ok=True)
    start = int(time.time())

    def state(**kw):
        save(STATE, dict({"state": "running", "started": start}, **kw))
    if not (conf.get("consent") or {}).get("user"):
        state(state="refused", finished=int(time.time()), note="nobody has confirmed owning these networks yet")
        return 1
    nets, why = check_targets(conf.get("targets") or auto_targets())
    if why:
        state(state="refused", finished=int(time.time()), note=why)
        return 1
    if not shutil.which("nmap"):
        state(note="installing nmap")
        subprocess.run(["apt-get", "install", "-y", "nmap"], capture_output=True, timeout=900)
        if not shutil.which("nmap"):
            state(state="failed", finished=int(time.time()), note="nmap could not be installed")
            return 1
    xml = os.path.join(DIR, "nmap.xml")
    cmd = ["nice", "-n", "10", "nmap", "-sS", "-sV", "--version-light", "-T3", "--top-ports", str(int(conf.get("ports", 300))),
           "--max-retries", "2", "--max-rate", "300", "--host-timeout", "15m", "--dns-servers", "127.0.0.1", "--stats-every", "20s",
           "-oX", xml]
    if conf.get("vulners"):
        cmd += ["--script", "vulners", "--script-args", "mincvss=7.0"]
    cmd += [str(n) for n in nets]
    state(note="scanning " + ", ".join(map(str, nets)), targets=[str(n) for n in nets], pct=0)
    p = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    pct = 0
    for line in p.stdout:
        m = re.search(r"About ([\d.]+)% done", line)
        if m and float(m.group(1)) >= pct + 5:
            pct = float(m.group(1))
            state(note="scanning " + ", ".join(map(str, nets)), targets=[str(n) for n in nets], pct=round(pct))
    rc = p.wait()
    try:
        pis = set(conf.get("pis") or [])
        hosts = parse(open(xml).read(), pis)
    except (OSError, ET.ParseError) as e:
        state(state="failed", finished=int(time.time()), note=f"nmap ended with code {rc} and no readable result: {e}"[:300])
        return 1
    finally:
        try:
            os.remove(xml)
        except OSError:
            pass
    findings = sum(h["findings"] for h in hosts)
    save(RESULT, {"started": start, "finished": int(time.time()), "targets": [str(n) for n in nets], "vulners": bool(conf.get("vulners")),
                  "hosts": hosts, "findings": findings, "by": conf["consent"]["user"]})
    state(state="done", finished=int(time.time()), note=f"{len(hosts)} device{'' if len(hosts) == 1 else 's'} answered, {findings} finding{'' if findings == 1 else 's'}", findings=findings)
    return 0


if __name__ == "__main__":
    sys.exit(run())
