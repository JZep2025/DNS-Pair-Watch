#!/bin/bash
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
# Takes one sample (cron, every 2 minutes) and appends it to the history file, kept for about 13 months
. /usr/local/lib/dnspairwatch/common.sh
D=/var/lib/dnspairwatch
F=$D/www/data.csv
# the shared address that moves between the Pis on failover (keepalived), from the settings file
SHARED=$(python3 -c 'import json, ipaddress, sys
try:
    v = json.load(open(sys.argv[1])).get("shared_ip") or ""
    print(ipaddress.IPv4Address(v) if v else "")
except Exception:
    pass' "$D/conf/config.json" 2>/dev/null)
H="ts,temp,dns_ok,dns_ms,throttled,ph_updates,os_updates,uptime,fan_rpm,volts,watts,nvme_temp,vip"
if [ -s "$F" ]; then
  cur=$(head -1 "$F")
  if [ "$cur" != "$H" ]; then
    case "$H" in
      "$cur",*) sed -i "1s/.*/$H/" "$F" ;;   # older file with fewer columns: keep its history
      *) mv "$F" "$F.old" ;;
    esac
  fi
fi
[ -s "$F" ] || echo "$H" > "$F"
ts=$(date +%s)
temp=$(vcgencmd measure_temp 2>/dev/null | grep -oE '[0-9]+(\.[0-9]+)?' | head -1)
if [ -z "$temp" ]; then
  # not a Raspberry Pi: the processor's own thermal zone, or the first one there is
  for z in /sys/class/thermal/thermal_zone*; do
    case "$(cat "$z/type" 2>/dev/null)" in *cpu*|*x86_pkg*|*soc*|*core*) temp=$(awk '{ printf "%.1f", $1/1000 }' "$z/temp" 2>/dev/null); break ;; esac
  done
  [ -z "$temp" ] && temp=$(awk '{ printf "%.1f", $1/1000 }' /sys/class/thermal/thermal_zone0/temp 2>/dev/null)
fi
out=$(dig +time=3 +tries=1 @127.0.0.1 "chk$RANDOM$RANDOM.google.com" 2>/dev/null)
if echo "$out" | grep -qE 'status: (NXDOMAIN|NOERROR)'; then
  ok=1
  ms=$(echo "$out" | grep -oE 'Query time: [0-9]+' | grep -oE '[0-9]+')
else
  ok=0
  ms=
fi
up=$(cut -d. -f1 /proc/uptime)
thr=$(vcgencmd get_throttled 2>/dev/null | cut -d= -f2)
ph=$(ph -v 2>/dev/null | awk '/version is/ { v=$4; l=$6; gsub(/[()]/,"",l); if (l != "" && l != "null" && v != l) n++ } END { print n+0 }')
# packages waiting: counted like "apt full-upgrade" would see them, recounted every 30 minutes
# and straight after any apt update or install
C=$D/os_updates
if [ ! -f "$C" ] || [ -n "$(find "$C" -mmin +30 2>/dev/null)" ] || [ /var/lib/dpkg/status -nt "$C" ] || [ /var/lib/apt/lists -nt "$C" ]; then
  apt-get -s dist-upgrade 2>/dev/null | grep -c '^Inst ' > "$C" || true
fi
os=$(cat "$C" 2>/dev/null || echo 0)
# fan speed (Pi 5 Active Cooler or any fan with a tachometer)
fan=$(cat /sys/devices/platform/cooling_fan/hwmon/hwmon*/fan1_input 2>/dev/null | head -1)
[ -z "$fan" ] && fan=$(cat /sys/class/hwmon/hwmon*/fan1_input 2>/dev/null | awk '$1 > 0' | head -1)
# input voltage and power estimate from the Pi 5 power chip (a Pi 4 has no such chip)
volts=
watts=
pm=$(vcgencmd pmic_read_adc 2>/dev/null)
if [ -n "$pm" ]; then
  volts=$(echo "$pm" | awk -F= '/EXT5V_V/ { gsub(/V/,"",$2); printf "%.2f", $2 }')
  watts=$(echo "$pm" | awk '{ n=$1; split($2,a,"="); v=a[2]; if (n ~ /_A$/) { gsub(/A/,"",v); I[substr(n,1,length(n)-2)]=v } else if (n ~ /_V$/) { gsub(/V/,"",v); V[substr(n,1,length(n)-2)]=v } } END { for (k in I) if (k in V) p += I[k]*V[k]; if (p > 0) printf "%.2f", p }')
fi
# NVMe drive temperature
nvt=
for h in /sys/class/hwmon/hwmon*; do
  if [ "$(cat "$h/name" 2>/dev/null)" = nvme ] && [ -r "$h/temp1_input" ]; then
    nvt=$(awk '{ printf "%.1f", $1/1000 }' "$h/temp1_input"); break
  fi
done
# does this Pi hold the shared address right now
vip=
[ -n "$SHARED" ] && vip=$(ip -4 -o addr show 2>/dev/null | grep -cF " $SHARED/")
echo "$ts,$temp,$ok,$ms,$thr,$ph,${os:-0},$up,$fan,$volts,$watts,$nvt,$vip" >> "$F"
# keep about 400 days (720 samples a day), trimmed in one go when it grows past that
if [ "$(wc -l < "$F")" -gt 295000 ]; then
  { head -1 "$F"; tail -n 288000 "$F"; } > "$F.tmp" && chmod 644 "$F.tmp" && mv "$F.tmp" "$F"
fi
chmod 644 "$F"
