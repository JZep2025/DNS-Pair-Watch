#!/usr/bin/env python3
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
#
# Builds install.sh, a single file installer that carries every program, page and icon from src/.
# Run it from the folder this file is in:  python3 build.py
import base64
import json
import os

VERSION, DATE = "35", "2026-12-14"
HERE = os.path.dirname(os.path.abspath(__file__))
# the translations are made from i18n/strings.py first
import subprocess as _sp  # noqa: E402
_sp.run(["python3", os.path.join(HERE, "i18n", "build_i18n.py")], check=True)
_sp.run(["python3", os.path.join(HERE, "help", "build_help.py")], check=True)
SRC = os.path.join(HERE, "src")


def src(path, mode="r"):
    with open(os.path.join(SRC, path), mode) as f:
        return f.read()


def block(path, content, tag):
    assert tag not in content, tag
    return f"cat > {path} <<'{tag}'\n{content.rstrip(chr(10))}\n{tag}\n"


BINS = {"collect": "collect.sh", "web": "server.py", "info": "info.py", "gravity": "gravity.sh",
        "refresh": "refresh.sh", "action": "action.sh", "backup": "backup.sh", "doctor": "doctor.py"}
UNITS = ["dnspairwatch-web.service", "dnspairwatch-gravity.path", "dnspairwatch-gravity.service",
         "dnspairwatch-refresh.path", "dnspairwatch-refresh.service", "dnspairwatch-action.path",
         "dnspairwatch-action.service"]
TEXT_WWW = ["index.html", "help.html", "help.de.html", "help.fr.html", "help.it.html", "help.es.html", "help.el.html", "help.js", "i18n.js", "favicon.svg", "manifest.json"]
BIN_WWW = ["apple-touch-icon.png", "icon-192.png", "icon-512.png", "favicon.ico", "favicon-32.png"]

head = f'''#!/bin/bash
# DNS Pair Watch for Pi-hole, installer version {VERSION} ({DATE}).
# Copyright (c) 2026 John Zeppos. Released under the MIT licence, see the LICENSE file.
# Not affiliated with or endorsed by Pi-hole LLC. Pi-hole is a registered trademark of Pi-hole LLC.
#
# Run it on each of your two Pi-hole servers:
#   sudo DPW_PASSWORD='a-strong-password' bash install.sh
# It asks for the addresses of both Pis the first time. Every option can also be given up front:
#   DPW_ADMIN          user name of the first admin, admin by default
#   DPW_PASSWORD       password of that admin, at least 8 characters, the same on both Pis.
#                      Add more users, operators and viewers on the dashboard under Users.
#   DPW_PIN            the shared PIN of versions up to 22, still accepted as the admin password
#   DPW_PI1_NAME, DPW_PI1_ROLE, DPW_PI1_IP    name, short role (e.g. Master) and address of the first Pi
#   DPW_PI2_NAME, DPW_PI2_ROLE, DPW_PI2_IP    the same for the second Pi
#   DPW_SHARED_IP      the keepalived failover address, if you use one
#   DPW_PORT           port of the dashboard, 8099 by default
#   DPW_HTTPS=1        serve the dashboard over HTTPS (0 switches it off again)
#   DPW_CERT, DPW_KEY  your own certificate and key for HTTPS, instead of one the Pi makes itself
#   DPW_LOG2RAM=1      keep /var/log in memory to spare an SD card (needs a restart afterwards)
#   DPW_PIHOLE_CONTAINER  name of the Docker container Pi-hole runs in (found by itself when there is one)
# Works on a Raspberry Pi or any other Debian or Ubuntu machine, with Pi-hole installed directly or in Docker.
# Remove it with:  sudo bash install.sh --uninstall
set -e
if [ "$(id -u)" != 0 ]; then echo "Please run with sudo"; exit 1; fi
VERSION={VERSION}
D=/var/lib/dnspairwatch
OLD=/var/lib/piwatch
BINS="{' '.join('dnspairwatch-' + b for b in BINS)}"
UNITS="{' '.join(UNITS)}"
PATHS="dnspairwatch-gravity.path dnspairwatch-refresh.path dnspairwatch-action.path"

remove_old_dashboard() {{
  # the earlier Pi-hole watch dashboard (versions up to 14); the separate alert scripts are left alone
  for u in piwatch-web.service piwatch-gravity.path piwatch-gravity.service piwatch-refresh.path piwatch-refresh.service \\
           piwatch-action.path piwatch-action.service piwatch-upgrade.path piwatch-upgrade.service; do
    if [ -e "/etc/systemd/system/$u" ]; then
      systemctl disable --now "$u" >/dev/null 2>&1 || true
      rm -f "/etc/systemd/system/$u"
    fi
  done
  for b in collect web info gravity refresh action backup upgrade; do rm -f "/usr/local/bin/piwatch-$b"; done
  rm -f /etc/cron.d/piwatch-dash
  if [ -f /etc/systemd/journald.conf.d/piwatch.conf ]; then
    mv /etc/systemd/journald.conf.d/piwatch.conf /etc/systemd/journald.conf.d/dnspairwatch.conf
  fi
}}

if [ "$1" = "--uninstall" ]; then
  # a keepalived setup this installer wrote goes; one it did not write stays untouched
  [ -f /usr/local/lib/dnspairwatch/dpw_failover.py ] && python3 /usr/local/lib/dnspairwatch/dpw_failover.py remove
  # a Let's Encrypt certificate made for the dashboard would otherwise keep renewing with a hook that is gone
  if [ -d /etc/letsencrypt/renewal ] && [ -f /etc/letsencrypt/renewal/dnspairwatch.conf ] && command -v certbot >/dev/null 2>&1; then
    certbot delete -n --cert-name dnspairwatch >/dev/null 2>&1 || true
  fi
  rm -f /etc/letsencrypt/dnspairwatch-cloudflare.ini
  # devices left in quarantine would stay blocked with nothing to let them out, so they all come out first
  [ -f "$D/quarantine.json" ] && python3 /usr/local/lib/dnspairwatch/dpw_respond.py '{{"op": "q-release-all"}}' >/dev/null 2>&1 || true
  systemctl stop dnspairwatch-scan >/dev/null 2>&1 || true
  for u in $PATHS dnspairwatch-web.service; do systemctl disable --now "$u" >/dev/null 2>&1 || true; done
  for u in $UNITS; do rm -f "/etc/systemd/system/$u"; done
  for b in $BINS; do rm -f "/usr/local/bin/$b"; done
  rm -f /etc/cron.d/dnspairwatch /etc/systemd/journald.conf.d/dnspairwatch.conf
  rm -rf /usr/local/lib/dnspairwatch
  systemctl daemon-reload
  echo "DNS Pair Watch is removed. Pi-hole itself is untouched."
  echo "Your history, settings and backups are still in $D. Delete them with:  sudo rm -rf $D"
  command -v log2ram >/dev/null 2>&1 && echo "log2ram stays installed. Its own uninstaller is /usr/local/bin/uninstall-log2ram.sh"
  exit 0
fi

DPW_PIN=${{DPW_PIN:-$PIWATCH_PIN}}
DPW_ADMIN=${{DPW_ADMIN:-admin}}
DPW_PASSWORD=${{DPW_PASSWORD:-$DPW_PIN}}
DPW_LOG2RAM=${{DPW_LOG2RAM:-$PIWATCH_LOG2RAM}}
if [ -n "$DPW_PASSWORD" ] && [ ${{#DPW_PASSWORD}} -lt 8 ]; then echo "The admin password must have at least 8 characters"; exit 1; fi
command -v ssh-keygen >/dev/null 2>&1 || apt-get install -y openssh-client >/dev/null 2>&1 || echo "Note: could not install ssh-keygen, the Update dashboard button will refuse updates it cannot verify"
command -v apt-get >/dev/null 2>&1 || {{ echo "DNS Pair Watch needs a Debian based system (Raspberry Pi OS, Debian or Ubuntu)"; exit 1; }}
command -v python3 >/dev/null 2>&1 || {{ echo "python3 is needed, install it with: sudo apt install python3"; exit 1; }}
command -v dig >/dev/null 2>&1 || apt-get install -y dnsutils >/dev/null 2>&1 || echo "Note: could not install dig (dnsutils), DNS tests will fail"
command -v setfacl >/dev/null 2>&1 || apt-get install -y acl >/dev/null 2>&1 || echo "Note: could not install acl, the live query counts may stay empty"
# backups to a NAS or another machine
for t in smbclient rsync; do command -v $t >/dev/null 2>&1 || apt-get install -y $t >/dev/null 2>&1 || echo "Note: could not install $t"; done
# the IPv6 part of the rogue DNS check reads router advertisements with rdisc6
command -v rdisc6 >/dev/null 2>&1 || apt-get install -y ndisc6 >/dev/null 2>&1 || echo "Note: could not install ndisc6, the IPv6 router advertisement check stays off"
# where Pi-hole runs: installed directly, or in a Docker container
PHC=${{DPW_PIHOLE_CONTAINER:-}}
if [ -z "$PHC" ] && ! command -v pihole >/dev/null 2>&1 && command -v docker >/dev/null 2>&1; then
  PHC=$(docker ps --format '{{{{.Names}}}} {{{{.Image}}}}' 2>/dev/null | awk 'tolower($2) ~ /pihole/ {{ print $1; exit }}')
fi
if [ -n "$PHC" ]; then
  echo "$PHC" | grep -qE '^[A-Za-z0-9][A-Za-z0-9_.-]{{0,62}}$' || {{ echo "DPW_PIHOLE_CONTAINER is not a valid container name"; exit 1; }}
  docker exec "$PHC" pihole -v >/dev/null 2>&1 || echo "Note: the container $PHC does not answer pihole -v, check its name"
  echo "Pi-hole runs in the Docker container $PHC."
elif ! command -v pihole >/dev/null 2>&1; then
  echo "Note: Pi-hole was not found on this machine or in a Docker container. The dashboard installs anyway, but most readings need Pi-hole."
fi
# memory type and speed on machines that are not a Raspberry Pi
if [ ! -e /proc/device-tree/model ] && ! command -v dmidecode >/dev/null 2>&1; then
  apt-get install -y dmidecode >/dev/null 2>&1 || true
fi

# move the history of the earlier Pi-hole watch dashboard across
if [ -d "$OLD" ] && [ ! -e "$D" ]; then
  echo "Moving the history, PIN and backups of Pi-hole watch to DNS Pair Watch..."
  remove_old_dashboard
  mv "$OLD" "$D"
elif [ -d "$OLD" ]; then
  echo "Note: $OLD from Pi-hole watch is still there next to $D. It is no longer used, delete it when you no longer need it."
fi
remove_old_dashboard

mkdir -p "$D/www" "$D/spool" "$D/auth" "$D/backups" "$D/conf" "$D/tls"
chown root:nogroup "$D/backups"
chmod 750 "$D/backups"
chown nobody:nogroup "$D/spool" "$D/auth" "$D/conf" "$D/tls"
chmod 700 "$D/spool" "$D/auth" "$D/tls"
chmod 755 "$D/conf"
# NVMe health needs nvme-cli
if ls /dev/nvme0 >/dev/null 2>&1 && ! command -v nvme >/dev/null 2>&1; then
  apt-get install -y nvme-cli >/dev/null 2>&1 || echo "Note: could not install nvme-cli, SSD health will stay empty"
fi
# the PIN of versions up to 22 moves to the auth folder, users are set up once the programs are in place
if [ -f "$D/token" ] && [ ! -f "$D/auth/token" ]; then mv "$D/token" "$D/auth/token"; fi
[ -f "$D/auth/token" ] && chown nobody:nogroup "$D/auth/token" && chmod 600 "$D/auth/token"
mkdir -p "$D/audit"
touch "$D/audit/audit.jsonl"
chown nobody:nogroup "$D/audit" "$D/audit/audit.jsonl"
chmod 700 "$D/audit"
chmod 600 "$D/audit/audit.jsonl"
# the SIEM's JSON lines file and the findings a linked system reads, both written by the web service
mkdir -p "$D/events" "$D/findings"
chown nobody:nogroup "$D/events" "$D/findings"
chmod 755 "$D/events"
chmod 750 "$D/findings"
# machine specific settings that only the installer may change (never the web page)
printf '{{"pihole_container": "%s"}}\\n' "$PHC" > "$D/local.json"
chown root:root "$D/local.json"
chmod 644 "$D/local.json"
mkdir -p /usr/local/lib/dnspairwatch

'''

files = block("/usr/local/lib/dnspairwatch/common.sh", src("bin/common.sh"), "DPW_COMMON")
files += block("/usr/local/lib/dnspairwatch/dpw_sec.py", src("bin/dpw_sec.py"), "DPW_SEC")
# the Python modules the services share, each written from its own heredoc
MODULES = ["dpw_watch", "dpw_backup", "dpw_qr", "dpw_pdf", "dpw_report", "dpw_maint", "dpw_cfg", "dpw_mqtt", "dpw_threat", "dpw_fleet", "dpw_acme",
           "dpw_guard", "dpw_secview", "dpw_siem", "dpw_respond", "dpw_scan", "dpw_link"]
for m in MODULES:
    if os.path.exists(os.path.join(SRC, "bin", m + ".py")):
        files += block(f"/usr/local/lib/dnspairwatch/{m}.py", src(f"bin/{m}.py"), m.upper() + "_PY_EOF")
files += block("/usr/local/lib/dnspairwatch/dpw_failover.py", src("bin/dpw_failover.py"), "DPW_FAILOVER_PY_EOF")
files += block("/usr/local/lib/dnspairwatch/keepalived-check.sh", src("bin/keepalived-check.sh"), "DPW_KACHECK")
files += block("/usr/local/lib/dnspairwatch/keepalived-notify.sh", src("bin/keepalived-notify.sh"), "DPW_KANOTIFY")
files += block("/usr/local/lib/dnspairwatch/acme-deploy.sh", src("bin/acme-deploy.sh"), "DPW_ACMEDEPLOY")
files += "chown root:root /usr/local/lib/dnspairwatch/keepalived-check.sh /usr/local/lib/dnspairwatch/keepalived-notify.sh /usr/local/lib/dnspairwatch/acme-deploy.sh\n"
files += "chmod 755 /usr/local/lib/dnspairwatch/keepalived-check.sh /usr/local/lib/dnspairwatch/keepalived-notify.sh /usr/local/lib/dnspairwatch/acme-deploy.sh\n"
# the release key: the Update dashboard button installs only what this key signed
pub = open(os.path.join(HERE, "keys", "release-signing.pub")).read().split()
files += f"echo 'dpw-release namespaces=\"dpw-release\" {pub[0]} {pub[1]}' > /usr/local/lib/dnspairwatch/allowed_signers\n"
files += "chmod 644 /usr/local/lib/dnspairwatch/common.sh /usr/local/lib/dnspairwatch/*.py /usr/local/lib/dnspairwatch/allowed_signers\n"
for name, f in BINS.items():
    files += block(f"/usr/local/bin/dnspairwatch-{name}", src("bin/" + f), "DPW_" + name.upper())
files += "chmod 755 " + " ".join(f"/usr/local/bin/dnspairwatch-{b}" for b in BINS) + "\n\n"
for u in UNITS:
    files += block(f"/etc/systemd/system/{u}", src("systemd/" + u), "DPW_UNIT")
files += block("/etc/cron.d/dnspairwatch", src("cron"), "DPW_CRON")
for w in TEXT_WWW:
    files += block(f'"$D/www/{w}"', src("www/" + w), "DPW_WWW")
for w in BIN_WWW:
    files += f"base64 -d > \"$D/www/{w}\" <<'DPW_B64'\n" + base64.encodebytes(src("www/" + w, "rb")).decode() + "DPW_B64\n"
files += f"echo '{json.dumps({'version': VERSION, 'date': DATE})}' > \"$D/www/version.json\"\n"
files += 'chmod 644 "$D/www/"*\n'

config = r'''
# settings: asked the first time, kept on later runs, and changed by any DPW_ option given
CFG="$D/conf/config.json"
ME=$(hostname -I 2>/dev/null | awk '{print $1}')
TTY=
if [ ! -s "$CFG" ] && [ -z "$DPW_PI1_IP$DPW_PI2_IP" ] && ( : </dev/tty ) 2>/dev/null; then exec 3</dev/tty; TTY=1; fi
valid_ip() { [ -z "$1" ] || python3 -c 'import ipaddress, sys; ipaddress.ip_address(sys.argv[1].strip("[]"))' "$1" 2>/dev/null; }
ask() {
  # ask "question" default [ip]: prints the answer, or the default when Enter is pressed
  local a
  while true; do
    printf '%s [%s]: ' "$1" "$2" > /dev/tty
    read -r a <&3 || a=
    a=${a:-$2}
    if [ "$3" = ip ] && [ "$a" = - ]; then a=; fi
    if [ "$3" != ip ] || valid_ip "$a"; then echo "$a"; return; fi
    echo "  That is not an IP address like 192.168.1.10 or fd00::10" > /dev/tty
  done
}
if [ -n "$TTY" ]; then
  echo
  echo "Setting up DNS Pair Watch. Give the same answers on both Pis. Press Enter to accept the value in brackets."
  slot=$(ask "Is this the first (main) Pi or the second (backup) Pi? Type 1 or 2" 1)
  [ "$slot" = 2 ] || slot=1
  host=$(hostname)
  if [ "$slot" = 1 ]; then d1n=$host; d1i=$ME; d2n="Pi 2"; d2i=; else d1n="Pi 1"; d1i=; d2n=$host; d2i=$ME; fi
  DPW_PI1_NAME=$(ask "Name of the first Pi" "$d1n")
  DPW_PI1_ROLE=$(ask "Short role of the first Pi" "Master")
  DPW_PI1_IP=$(ask "Address of the first Pi" "$d1i" ip)
  DPW_PI2_NAME=$(ask "Name of the second Pi" "$d2n")
  DPW_PI2_ROLE=$(ask "Short role of the second Pi" "Backup")
  DPW_PI2_IP=$(ask "Address of the second Pi" "$d2i" ip)
  DPW_SHARED_IP=$(ask "Shared failover address (keepalived), or - for none" "-" ip)
  [ -n "$DPW_SHARED_IP" ] || DPW_SHARED_IP=-
  echo
fi
[ -s "$CFG" ] || [ -n "$TTY" ] || [ -n "$DPW_PI1_IP$DPW_PI2_IP" ] || DPW_PI1_IP=$ME
export DPW_PI1_NAME DPW_PI1_ROLE DPW_PI1_IP DPW_PI2_NAME DPW_PI2_ROLE DPW_PI2_IP DPW_SHARED_IP DPW_PORT DPW_HTTPS
python3 - "$CFG" <<'DPW_PY'
# merges the DPW_ options into the settings and checks them with the same rules the dashboard uses
import importlib.machinery, json, os, sys
web = importlib.machinery.SourceFileLoader("dpwweb", "/usr/local/bin/dnspairwatch-web").load_module()
path = sys.argv[1]
try:
    c = json.load(open(path))
except (OSError, ValueError):
    c = json.loads(json.dumps(web.DEFAULTS))
e = os.environ.get
while len(c.get("pis", [])) < 2:
    c.setdefault("pis", []).append({"name": f"Pi {len(c['pis']) + 1}", "role": "", "ip": ""})
for i in (0, 1):
    for k in ("name", "role", "ip"):
        v = e(f"DPW_PI{i + 1}_{k.upper()}")
        if v is not None and v != "":
            c["pis"][i][k] = v
if e("DPW_SHARED_IP"):
    c["shared_ip"] = "" if e("DPW_SHARED_IP") == "-" else e("DPW_SHARED_IP")
    if c.get("sites"):
        c["sites"][0]["shared_ip"] = c["shared_ip"]
if e("DPW_PORT"):
    c["port"] = int(e("DPW_PORT"))
if e("DPW_HTTPS") in ("0", "1"):
    c["https"] = e("DPW_HTTPS") == "1"
try:
    c = web.clean_config(c)
except (ValueError, TypeError) as err:
    sys.exit(f"The settings are not valid: {err}")
web.CONFIG = path
web.save_config(c)
vips = [f"{x['name']} {x['shared_ip']}" for x in c["sites"] if x["shared_ip"]]
print("Settings: " + ", ".join(f"{p['name']} {p['ip'] or '(no address yet)'}" for p in c["pis"]) +
      (f", shared address {', '.join(vips)}" if vips else ", no shared address") +
      f", port {c['port']}, " + ("HTTPS" if c["https"] else "HTTP"))
DPW_PY
chown nobody:nogroup "$CFG"
# HTTPS certificate: yours, or one this Pi makes for itself when HTTPS is on and none exists yet
if [ -n "$DPW_CERT" ] || [ -n "$DPW_KEY" ]; then
  [ -r "$DPW_CERT" ] && [ -r "$DPW_KEY" ] || { echo "DPW_CERT and DPW_KEY must both point to readable files"; exit 1; }
  openssl x509 -in "$DPW_CERT" -noout >/dev/null 2>&1 || { echo "$DPW_CERT is not a PEM certificate"; exit 1; }
  install -o nobody -g nogroup -m 644 "$DPW_CERT" "$D/tls/cert.pem"
  install -o nobody -g nogroup -m 600 "$DPW_KEY" "$D/tls/key.pem"
  echo "Your certificate is installed."
fi
if python3 -c 'import json, sys; sys.exit(0 if json.load(open(sys.argv[1]))["https"] else 1)' "$CFG" && [ ! -s "$D/tls/cert.pem" ]; then
  command -v openssl >/dev/null 2>&1 || apt-get install -y openssl >/dev/null 2>&1 || true
  DPW_WWW="$D/www" python3 -c 'import importlib.machinery; w = importlib.machinery.SourceFileLoader("dpwweb", "/usr/local/bin/dnspairwatch-web").load_module(); w.make_cert(w.load_config())' \
    && echo "This Pi made its own HTTPS certificate." || echo "Note: making a certificate failed, the dashboard stays on HTTP until it works"
fi
chown -R nobody:nogroup "$D/tls"
# users: the first admin, the old PIN carried over, or a question on first install
SEC=/usr/local/lib/dnspairwatch/dpw_sec.py
if [ -n "$DPW_PASSWORD" ]; then
  DPW_BASE="$D" DPW_PASSWORD="$DPW_PASSWORD" python3 "$SEC" set-user "$DPW_ADMIN" admin || exit 1
  echo "Admin user $DPW_ADMIN is set."
elif [ ! -s "$D/auth/users.json" ] && [ -f "$D/auth/token" ]; then
  echo "Your PIN from the earlier version becomes the password of the user admin. Choose a proper password after you sign in."
elif [ ! -s "$D/auth/users.json" ] && ( : </dev/tty ) 2>/dev/null; then
  while :; do
    printf 'Choose a password for the dashboard user %s (at least 8 characters): ' "$DPW_ADMIN" > /dev/tty
    read -rs p1 < /dev/tty; echo > /dev/tty
    printf 'Type it again: ' > /dev/tty
    read -rs p2 < /dev/tty; echo > /dev/tty
    [ "$p1" = "$p2" ] || { echo "The two do not match." > /dev/tty; continue; }
    DPW_BASE="$D" DPW_PASSWORD="$p1" python3 "$SEC" set-user "$DPW_ADMIN" admin && break
  done
  unset p1 p2
  echo "Use the same user and password on the other Pi."
elif [ ! -s "$D/auth/users.json" ]; then
  echo "Note: no admin user yet, so the buttons and the settings stay locked. Rerun with DPW_PASSWORD='a-strong-password'."
fi
for f in users.json sessions.json lockout.json token; do [ -f "$D/auth/$f" ] && chown nobody:nogroup "$D/auth/$f" && chmod 600 "$D/auth/$f"; done
mkdir -p "$D/conf/history" && chown nobody:nogroup "$D/conf/history" && chmod 700 "$D/conf/history"
for f in alerts.json alert_state.json backup_targets.json integrations.json peer_ca.pem maintenance.json; do [ -f "$D/conf/$f" ] && chown nobody:nogroup "$D/conf/$f" && chmod 600 "$D/conf/$f"; done
chown nobody:nogroup "$D/audit/audit.jsonl"
DPW_BASE="$D" python3 "$SEC" audit install ok installer "version $VERSION installed" || true
'''

tail = r'''
systemctl daemon-reload
systemctl enable dnspairwatch-web $PATHS >/dev/null 2>&1
systemctl restart dnspairwatch-web $PATHS
echo "Taking the first readings and the first configuration backup, this takes about a minute..."
/usr/bin/python3 /usr/local/bin/dnspairwatch-info || true
/usr/local/bin/dnspairwatch-collect || true
# the Pi watch learns what is on this Pi now, so the first change it reports is a real one
/usr/bin/python3 /usr/local/lib/dnspairwatch/dpw_guard.py tick >/dev/null 2>&1 || true
/usr/local/bin/dnspairwatch-backup >/dev/null 2>&1 || echo "Note: the first Teleporter backup failed, the nightly one will try again"
if [ "$DPW_LOG2RAM" = 1 ]; then
  if ! command -v log2ram >/dev/null 2>&1; then
    t=$(mktemp -d)
    curl -fsSL https://github.com/azlux/log2ram/archive/master.tar.gz | tar xz -C "$t"
    (cd "$t/log2ram-master" && chmod +x install.sh && ./install.sh)
    rm -rf "$t"
  fi
  sed -i 's/^SIZE=.*/SIZE=128M/' /etc/log2ram.conf
  mkdir -p /etc/systemd/journald.conf.d
  printf '[Journal]\nSystemMaxUse=60M\n' > /etc/systemd/journald.conf.d/dnspairwatch.conf
  echo "log2ram is installed. Restart this Pi to switch it on: sudo reboot"
fi
url=$(python3 -c 'import json, sys
c = json.load(open(sys.argv[1]))
h = sys.argv[2]
print(("https" if c["https"] else "http") + "://" + ("[" + h + "]" if ":" in h else h) + ":" + str(c["port"]) + "/")' "$D/conf/config.json" "${ME:-this-pi}")
echo
# how updates arrive: through apt for the Debian package, otherwise through the signed release on GitHub
if [ "$DPW_FROM_APT" = 1 ]; then echo apt > "$D/conf/installed_by"; else rm -f "$D/conf/installed_by"; fi
echo "DNS Pair Watch version $VERSION is installed."
echo "Latest reading: $(tail -1 "$D/www/data.csv" 2>/dev/null)"
echo "Open the dashboard at $url"
echo "Run this installer on the other Pi as well, with the same answers and the same admin password."
if [ "$DPW_FAILOVER" = 1 ]; then
  echo
  echo "Setting up failover with keepalived..."
  python3 /usr/local/lib/dnspairwatch/dpw_failover.py setup || echo "The dashboard is installed, failover was left as it was."
fi
'''

out = head + files + config + tail
with open(os.path.join(HERE, "install.sh"), "w") as f:
    f.write(out)
os.chmod(os.path.join(HERE, "install.sh"), 0o755)
print(f"install.sh version {VERSION}, {len(out):,} bytes")
