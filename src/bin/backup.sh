#!/bin/bash
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
# Nightly Pi-hole configuration backup (Teleporter). Keeps the newest 14, and never more than 2 GB.
. /usr/local/lib/dnspairwatch/common.sh
B=/var/lib/dnspairwatch/backups
mkdir -p "$B"
chown root:nogroup "$B"
chmod 750 "$B"
cd "$B" || exit 1
if [ -n "$PH_CONTAINER" ]; then
  # in a container Teleporter writes inside it, so the archive is copied out and removed there
  f=$(docker exec -w /tmp "$PH_CONTAINER" sh -c 'pihole-FTL --teleporter >/dev/null 2>&1; ls -t /tmp/pi-hole_*_teleporter_*.zip 2>/dev/null | head -n 1')
  [ -n "$f" ] && docker cp "$PH_CONTAINER:$f" . >/dev/null && docker exec "$PH_CONTAINER" rm -f "$f" || { echo "Teleporter export failed in container $PH_CONTAINER"; exit 1; }
else
  pihole-FTL --teleporter || { echo "Teleporter export failed"; exit 1; }
fi
ls pi-hole_*_teleporter_*.zip >/dev/null 2>&1 || { echo "Teleporter wrote no file"; exit 1; }
chown root:nogroup pi-hole_*_teleporter_*.zip
chmod 640 pi-hole_*_teleporter_*.zip
ls -t pi-hole_*_teleporter_*.zip | tail -n +15 | xargs -r rm -f
while [ "$(ls pi-hole_*_teleporter_*.zip | wc -l)" -gt 1 ] && [ "$(du -cb pi-hole_*_teleporter_*.zip | tail -1 | cut -f1)" -gt 2000000000 ]; do
  ls -t pi-hole_*_teleporter_*.zip | tail -n 1 | xargs -r rm -f
done
newest=$(ls -t pi-hole_*_teleporter_*.zip | head -n 1)
echo "$newest"
# then a copy to every destination set under Backups, each checked after it arrives
T=/var/lib/dnspairwatch/conf/backup_targets.json
if [ -s "$T" ] && grep -q '"id"' "$T"; then
  python3 /usr/local/lib/dnspairwatch/dpw_backup.py push "$B/$newest" || true
fi
