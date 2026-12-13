#!/bin/bash
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
# Runs a gravity update when the dashboard asks for one (started by dnspairwatch-gravity.path as root)
. /usr/local/lib/dnspairwatch/common.sh
D=/var/lib/dnspairwatch
S=$D/www/gravity.json
rm -f "$D/spool/gravity.request"
start=$(date +%s)
echo "{\"state\":\"running\",\"started\":$start}" > "$S.tmp" && mv "$S.tmp" "$S" && chmod 644 "$S"
if ph -g > "$D/gravity.log" 2>&1; then st=done; else st=failed; fi
n=$(ftl sqlite3 /etc/pihole/gravity.db "select count(*) from gravity;" 2>/dev/null | tr -dc 0-9)
echo "{\"state\":\"$st\",\"started\":$start,\"finished\":$(date +%s),\"domains\":${n:-0}}" > "$S.tmp" && mv "$S.tmp" "$S" && chmod 644 "$S"
python3 /usr/local/lib/dnspairwatch/dpw_sec.py audit task.result "$st" "" "gravity has ${n:-0} domains" gravity || true
/usr/bin/python3 /usr/local/bin/dnspairwatch-info || true
