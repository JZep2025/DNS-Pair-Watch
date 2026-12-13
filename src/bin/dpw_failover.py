#!/usr/bin/env python3
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
# Optional failover with keepalived, set up by the installer with DPW_FAILOVER=1. The Pis of a site share one
# address. The first Pi of the site in the settings is the main one and takes the address back 60 seconds after
# it is healthy again. A Pi only counts as healthy while pihole-FTL runs and answers a DNS question, so a Pi whose
# DNS stopped hands the address on even though the Pi itself is still up.
#
#   dpw_failover.py check     what setup would do, changes nothing
#   dpw_failover.py setup     writes /etc/keepalived/keepalived.conf and starts keepalived
#   dpw_failover.py remove    removes a configuration this script wrote, leaves any other one alone
#   dpw_failover.py notify    called by keepalived on every change of state
import hashlib
import ipaddress
import json
import os
import re
import shutil
import subprocess
import sys
import time
import urllib.request

sys.path.insert(0, os.environ.get("DPW_LIB") or os.path.dirname(os.path.abspath(__file__)))
import dpw_cfg as cfgm  # noqa: E402

KA_DIR = os.environ.get("DPW_KA_DIR") or "/etc/keepalived"
KA_CONF = os.path.join(KA_DIR, "keepalived.conf")
LIB = os.environ.get("DPW_LIB") or "/usr/local/lib/dnspairwatch"
CHECK = os.path.join(LIB, "keepalived-check.sh")
STATE = os.path.join(cfgm.BASE, "www", "keepalived.json")
MARK = "# Written by DNS Pair Watch."


def ours(path=KA_CONF):
    try:
        with open(path) as f:
            return MARK in f.read(4000)
    except OSError:
        return False


def iface_of(addr):
    """The network interface that carries this Pi's own address, and that address's prefix length."""
    out = subprocess.run(["ip", "-o", "addr", "show"], capture_output=True, text=True).stdout
    for line in out.splitlines():
        m = re.search(r"^\d+:\s+(\S+)\s+inet6?\s+([0-9a-fA-F.:]+)/(\d+)", line)
        if m and str(ipaddress.ip_address(m.group(2))) == addr:
            return m.group(1).split("@")[0], int(m.group(3))
    return None, None


def vrid(vip):
    """The VRRP router id: the same on every Pi of a site, worked out from the shared address."""
    return int(hashlib.sha256(vip.encode()).hexdigest(), 16) % 254 + 1


def in_use_by_stranger(c, vip):
    """True when some device answers on the shared address and it is not one of our Pis. A Pi of this site that
    already holds it (set up first) answers with its DNS Pair Watch page, which is fine."""
    fam = "-6" if ":" in vip else "-4"
    answered = subprocess.run(["ping", fam, "-c", "2", "-W", "1", vip], capture_output=True).returncode == 0
    if not answered or vip in cfgm.local_addrs():
        return False
    try:
        with urllib.request.urlopen(f"http://{cfgm.host(vip)}:{c['port']}/version.json", timeout=4) as r:
            return "version" not in json.load(r)
    except Exception:
        pass
    try:
        import ssl
        ctx = ssl.create_default_context()
        ctx.check_hostname, ctx.verify_mode = False, ssl.CERT_NONE
        with urllib.request.urlopen(f"https://{cfgm.host(vip)}:{c['port']}/version.json", timeout=4, context=ctx) as r:
            return "version" not in json.load(r)
    except Exception:
        return True


def plan(c=None):
    """Works out the keepalived configuration for this Pi, or raises ValueError with the reason it cannot."""
    c = c or cfgm.load()
    me = cfgm.whoami(c)
    my_ip = c["pis"][me]["ip"]
    vip = cfgm.shared_of(c, me)
    site = cfgm.site_of(c, me)
    if not my_ip:
        raise ValueError("this Pi has no address in the settings yet")
    if not vip:
        raise ValueError(f"the site {site} has no shared address, set DPW_SHARED_IP or set it in Settings")
    members = [me] + cfgm.mates(c, me)
    members.sort()
    peers = [c["pis"][j]["ip"] for j in members if j != me]
    if not peers:
        raise ValueError(f"no other Pi of the site {site} has an address yet, failover needs at least two Pis")
    fam = ":" in vip
    if any((":" in a) != fam for a in [my_ip] + peers):
        raise ValueError("the shared address and the addresses of the Pis must all be IPv4 or all IPv6")
    dev, plen = iface_of(my_ip)
    if not dev:
        raise ValueError(f"{my_ip} is not an address of this machine, check the settings")
    rank = members.index(me)
    return {"me": c["pis"][me]["name"], "site": site, "ip": my_ip, "vip": vip, "dev": dev, "prefix": plen,
            "peers": peers, "priority": 150 - 10 * rank, "main": rank == 0, "vrid": vrid(vip),
            "pass": hashlib.sha256(("dpw" + vip + site).encode()).hexdigest()[:8]}


def render(p):
    return f"""{MARK} install.sh --uninstall removes it again.
# Site {p['site']}: {p['me']} is the {'main' if p['main'] else 'backup'} Pi for {p['vip']}.
global_defs {{
    router_id dpw_{re.sub(r'[^A-Za-z0-9]', '_', p['me'])}
    enable_script_security
    script_user root
}}

vrrp_script dpw_dns {{
    script "{CHECK}"
    interval 5
    timeout 4
    fall 2
    rise 2
}}

vrrp_instance DPW_DNS {{
    state BACKUP
    interface {p['dev']}
    virtual_router_id {p['vrid']}
    priority {p['priority']}
    advert_int 1
    preempt_delay 60
    unicast_src_ip {p['ip']}
    unicast_peer {{
{chr(10).join('        ' + a for a in p['peers'])}
    }}
    authentication {{
        auth_type PASS
        auth_pass {p['pass']}
    }}
    virtual_ipaddress {{
        {p['vip']}/{p['prefix']} dev {p['dev']}
    }}
    track_script {{
        dpw_dns
    }}
    notify "{os.path.join(LIB, 'keepalived-notify.sh')}"
}}
"""


def setup(replace=False):
    c = cfgm.load()
    p = plan(c)
    if shutil.which("keepalived") is None:
        subprocess.run(["apt-get", "install", "-y", "keepalived"], check=True)
    if os.path.exists(KA_CONF) and not ours() and not replace:
        raise ValueError(f"{KA_CONF} exists and was not written by DNS Pair Watch. It stays as it is. "
                         "Set DPW_FAILOVER_REPLACE=1 to replace it, a copy of it is kept")
    if in_use_by_stranger(c, p["vip"]):
        raise ValueError(f"{p['vip']} already answers on the network and it is not one of your Pis. "
                         "Choose a free address for the shared address")
    os.makedirs(KA_DIR, exist_ok=True)
    if os.path.exists(KA_CONF) and not ours():
        keep = f"{KA_CONF}.before-dns-pair-watch-{time.strftime('%Y%m%d-%H%M%S')}"
        shutil.copy2(KA_CONF, keep)
        print(f"Your keepalived configuration is kept as {keep}")
    tmp = KA_CONF + ".tmp"
    with open(tmp, "w") as f:
        f.write(render(p))
    os.chmod(tmp, 0o640)
    test = subprocess.run(["keepalived", "-t", "-f", tmp], capture_output=True, text=True)
    if test.returncode not in (0,) and "unknown" not in (test.stderr or "").lower():
        os.remove(tmp)
        raise ValueError("keepalived does not accept the configuration: " + (test.stderr.strip().splitlines() or ["?"])[-1])
    os.replace(tmp, KA_CONF)
    subprocess.run(["systemctl", "enable", "keepalived"], capture_output=True)
    subprocess.run(["systemctl", "restart", "keepalived"], check=True)
    return p


def remove():
    if not ours():
        return "keepalived was not set up by DNS Pair Watch, nothing changed"
    subprocess.run(["systemctl", "stop", "keepalived"], capture_output=True)
    subprocess.run(["systemctl", "disable", "keepalived"], capture_output=True)
    keep = sorted(f for f in os.listdir(KA_DIR) if f.startswith("keepalived.conf.before-dns-pair-watch-"))
    os.remove(KA_CONF)
    if keep:
        shutil.copy2(os.path.join(KA_DIR, keep[-1]), KA_CONF)
        subprocess.run(["systemctl", "enable", "--now", "keepalived"], capture_output=True)
        return f"the keepalived configuration from before DNS Pair Watch is back, from {keep[-1]}"
    return "keepalived is stopped and its DNS Pair Watch configuration removed"


def notify(args):
    """keepalived calls: notify TYPE NAME STATE PRIORITY. The state goes to the dashboard."""
    state = (args[2] if len(args) > 2 else "").upper()
    os.makedirs(os.path.dirname(STATE), exist_ok=True)
    tmp = STATE + ".tmp"
    with open(tmp, "w") as f:
        json.dump({"state": state, "since": int(time.time()), "ours": ours()}, f)
    os.chmod(tmp, 0o644)
    os.replace(tmp, STATE)


if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else ""
    try:
        if cmd == "check":
            p = plan()
            print(f"{p['me']} would be the {'main' if p['main'] else 'backup'} Pi for {p['vip']} at the site {p['site']}, "
                  f"priority {p['priority']}, on {p['dev']}, with {', '.join(p['peers'])}")
        elif cmd == "setup":
            p = setup(os.environ.get("DPW_FAILOVER_REPLACE") == "1")
            print(f"Failover set up: {p['me']} is the {'main' if p['main'] else 'backup'} Pi for {p['vip']}. "
                  "Run the installer with DPW_FAILOVER=1 on every Pi of the site.")
        elif cmd == "remove":
            print(remove())
        elif cmd == "notify":
            notify(sys.argv[2:])
        else:
            print("usage: dpw_failover.py check | setup | remove")
    except ValueError as e:
        print(f"Failover not set up: {e}.")
        sys.exit(2)
