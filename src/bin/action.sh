#!/bin/bash
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
# Runs a maintenance task the dashboard asked for (started by dnspairwatch-action.path as root):
# pihole-up, apt-update, apt-upgrade, reboot or backup. Every task except backup only starts when the
# other Pi answers DNS, so the network is never left without one.
. /usr/local/lib/dnspairwatch/common.sh
D=/var/lib/dnspairwatch
S=$D/www/action.json
R=$D/spool/action.request
LOG=$D/action.log
req=$(cat "$R" 2>/dev/null)
rm -f "$R"
field() { echo "$req" | python3 -c "import json,sys; print(json.load(sys.stdin).get('$1',''))" 2>/dev/null; }
action=$(field action)
peer=$(field peer | tr -dc '0-9.')
state() {
  python3 - "$S" "$@" <<'PY'
import json, os, sys
d = {}
for a in sys.argv[2:]:
    k, v = a.split("=", 1)
    d[k] = int(v) if v.isdigit() else v
json.dump(d, open(sys.argv[1] + ".tmp", "w"))
os.chmod(sys.argv[1] + ".tmp", 0o644)
os.replace(sys.argv[1] + ".tmp", sys.argv[1])
PY
}
probe() { dig +time=3 +tries=2 @"$1" "chk$RANDOM$RANDOM.google.com" 2>/dev/null | grep -qE 'status: (NXDOMAIN|NOERROR)'; }
versions() { ph -v 2>/dev/null | awk '/version is/ {printf "%s %s, ", $1, $4}' | sed 's/, $//'; }
case "$action" in pihole-up|apt-update|apt-upgrade|reboot|backup) ;; *) exit 0 ;; esac
start=$(date +%s)
if [ "$action" != backup ] && { [ -z "$peer" ] || ! probe "$peer"; }; then
  state action=$action state=refused started=$start finished=$(date +%s) "note=the other Pi ($peer) is not answering DNS, so nothing was changed"
  exit 0
fi
if [ "$action" = pihole-up ] && [ -n "$PH_CONTAINER" ]; then
  state action=$action state=refused started=$start finished=$(date +%s) "note=Pi-hole runs in the Docker container $PH_CONTAINER, which is updated by pulling a new image, not with pihole -up"
  exit 0
fi
if [ "$action" = reboot ]; then
  # the state is written first, the next details run after the restart marks it done with the time it took
  state action=reboot state=restarting started=$start
  sync
  systemctl reboot
  exit 0
fi
state action=$action state=running started=$start
note=
before=
after=
case "$action" in
  pihole-up)
    before=$(versions)
    if timeout 1800 ph -up > "$LOG" 2>&1; then st=done; else st=failed; fi
    sleep 20
    after=$(versions)
    probe 127.0.0.1 || { st=failed; note="DNS is not answering after the upgrade, see $LOG"; }
    ;;
  apt-update)
    if timeout 900 apt-get update > "$LOG" 2>&1; then st=done; else st=failed; fi
    ;;
  apt-upgrade)
    export DEBIAN_FRONTEND=noninteractive
    if timeout 900 apt-get update > "$LOG" 2>&1 && timeout 2700 apt-get -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold full-upgrade >> "$LOG" 2>&1; then st=done; else st=failed; fi
    probe 127.0.0.1 || { st=failed; note="DNS is not answering after the update, see $LOG"; }
    [ -f /var/run/reboot-required ] && note="${note:+$note. }a restart is needed to finish (sudo reboot)"
    ;;
  backup)
    if /usr/local/bin/dnspairwatch-backup > "$LOG" 2>&1; then st=done; else st=failed; fi
    ;;
esac
[ "$st" = failed ] && [ -z "$note" ] && note="$(tail -n 1 "$LOG" | tr -d '"\\' | cut -c1-150)"
state action=$action state=$st started=$start finished=$(date +%s) "before=$before" "after=$after" "note=$note"
/usr/local/bin/dnspairwatch-collect || true
/usr/bin/python3 /usr/local/bin/dnspairwatch-info || true
