#!/bin/bash
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
# Runs a maintenance task the dashboard asked for (started by dnspairwatch-action.path as root):
# pihole-up, apt-update, apt-upgrade, eeprom-update, docker-update, dpw-update, nebula-sync, reboot or backup.
# Every task that can interrupt DNS only starts when the other Pi answers DNS, so the network is never left without one.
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
user=$(field user | tr -dc 'a-z0-9._-')
SEC=/usr/local/lib/dnspairwatch/dpw_sec.py
# every task ends with its result in the audit trail, whichever way the script leaves
audit_result() {
  python3 - "$S" "$SEC" "$user" <<'PY' 2>/dev/null || true
import json, subprocess, sys
try:
    d = json.load(open(sys.argv[1]))
except (OSError, ValueError):
    sys.exit(0)
if d.get("state") in ("done", "failed", "refused", "restarting"):
    subprocess.run(["python3", sys.argv[2], "audit", "task.result", d["state"], sys.argv[3], d.get("note", ""), d.get("action", "")])
PY
}
trap audit_result EXIT
servers=$(echo "$req" | python3 -c 'import json, re, sys
s = json.load(sys.stdin).get("servers") or []
print(",".join(x for x in s if isinstance(x, str) and re.fullmatch(r"[A-Za-z0-9._-]{1,40}", x)))' 2>/dev/null)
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
case "$action" in pihole-up|apt-update|apt-upgrade|eeprom-update|docker-update|dpw-update|proxy-servers|nebula-sync|reboot|backup|backup-test) ;; *) exit 0 ;; esac
dest=$(field dest | tr -dc 'a-z0-9' | cut -c1-8)
start=$(date +%s)
if [ "$action" != backup ] && [ "$action" != backup-test ] && [ "$action" != dpw-update ] && { [ -z "$peer" ] || ! probe "$peer"; }; then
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
if [ "$action" = dpw-update ]; then
  # download the latest release, check that it is our installer, then hand over to a runner so this file can be replaced
  state action=$action state=running started=$start
  U=$D/update-install.sh
  if ! curl -fsSL --max-time 180 -o "$U" https://github.com/JZep2025/DNS-Pair-Watch/releases/latest/download/install.sh; then
    state action=$action state=failed started=$start finished=$(date +%s) "note=could not download the latest release from GitHub"; exit 0
  fi
  if ! head -n 3 "$U" | grep -q "DNS Pair Watch for Pi-hole, installer version" || ! bash -n "$U"; then
    rm -f "$U"; state action=$action state=failed started=$start finished=$(date +%s) "note=the downloaded file is not a DNS Pair Watch installer"; exit 0
  fi
  # the signature must come from the release key that was installed with this version, not from the download
  AS=/usr/local/lib/dnspairwatch/allowed_signers
  if ! curl -fsSL --max-time 60 -o "$U.sig" https://github.com/JZep2025/DNS-Pair-Watch/releases/latest/download/install.sh.sig; then
    rm -f "$U"; state action=$action state=failed started=$start finished=$(date +%s) "note=the latest release has no signature file, so it was not installed"; exit 0
  fi
  if ! ssh-keygen -Y verify -f "$AS" -I dpw-release -n dpw-release -s "$U.sig" < "$U" >> "$LOG" 2>&1; then
    rm -f "$U" "$U.sig"; state action=$action state=failed started=$start finished=$(date +%s) "note=the signature of the latest release does not match the release key, so it was not installed"; exit 0
  fi
  rm -f "$U.sig"
  new=$(head -n 3 "$U" | grep -oE 'installer version [0-9]+' | grep -oE '[0-9]+')
  old=$(python3 -c 'import json; print(json.load(open("/var/lib/dnspairwatch/www/version.json"))["version"])' 2>/dev/null)
  cat > "$D/update-run.sh" <<RUN
#!/bin/bash
if bash "$U" > "$LOG" 2>&1 < /dev/null; then st=done; note="updated from version $old to $new, signature verified"; else st=failed; note="the installer failed, see $LOG"; fi
python3 /usr/local/lib/dnspairwatch/dpw_sec.py audit task.result "\$st" "$user" "\$note" dpw-update || true
python3 - "$S" "\$st" "\$note" <<'PY'
import json, os, sys, time
json.dump({"action": "dpw-update", "state": sys.argv[2], "started": $start, "finished": int(time.time()), "note": sys.argv[3]}, open(sys.argv[1] + ".tmp", "w"))
os.chmod(sys.argv[1] + ".tmp", 0o644)
os.replace(sys.argv[1] + ".tmp", sys.argv[1])
PY
rm -f "$U" "$D/update-run.sh"
RUN
  trap - EXIT
  exec bash "$D/update-run.sh"
fi
if [ "$action" = eeprom-update ] && ! command -v rpi-eeprom-update >/dev/null 2>&1; then
  state action=$action state=refused started=$start finished=$(date +%s) "note=this machine has no boot firmware chip that rpi-eeprom-update can update"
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
  eeprom-update)
    if timeout 300 rpi-eeprom-update -a > "$LOG" 2>&1; then
      if grep -q "pending" "$LOG"; then
        # the new firmware is written to the chip during the restart, the next details run reports the new date
        state action=$action state=restarting started=$start "note=writing the new boot firmware during a restart"
        sync
        systemctl reboot
        exit 0
      fi
      st=done; note="the boot firmware was already up to date"
    else
      st=failed
    fi
    ;;
  docker-update)
    # every Docker Compose project with a running container: pull newer images and recreate what changed
    : > "$LOG"
    n=0
    st=done
    while IFS='|' read -r dir files; do
      [ -n "$dir" ] && [ -d "$dir" ] || continue
      args=()
      IFS=, read -ra fl <<< "$files"
      for f in "${fl[@]}"; do [ -n "$f" ] && args+=(-f "$f"); done
      if docker compose version >/dev/null 2>&1; then dc=(docker compose); else dc=(docker-compose); fi
      echo "== $dir" >> "$LOG"
      (cd "$dir" && timeout 900 "${dc[@]}" "${args[@]}" pull && timeout 600 "${dc[@]}" "${args[@]}" up -d) >> "$LOG" 2>&1 || st=failed
      n=$((n + 1))
    done < <(docker ps --format '{{.Label "com.docker.compose.project.working_dir"}}|{{.Label "com.docker.compose.project.config_files"}}' 2>/dev/null | sort -u)
    if [ "$n" = 0 ]; then
      st=failed; note="no container here is managed by Docker Compose, so there is nothing it can update"
    else
      docker image prune -f >> "$LOG" 2>&1 || true
      sleep 15
      probe 127.0.0.1 || { st=failed; note="DNS is not answering after the container update, see $LOG"; }
      [ "$st" = done ] && note="$n Docker Compose project(s) updated"
    fi
    ;;
  nebula-sync)
    # nebula-sync syncs once every time it starts, before its schedule begins, so a restart is a sync now.
    # "Sync completed" in its log means it worked. A failed first sync stops the program with an error.
    : > "$LOG"
    NC=$(docker ps -a --format '{{.Names}} {{.Image}}' 2>/dev/null | awk 'tolower($2) ~ /nebula-sync/ { print $1; exit }')
    if [ -z "$NC" ]; then
      st=failed; note="there is no nebula-sync container on this machine"
    else
      since=$(date -u +%Y-%m-%dT%H:%M:%SZ)
      docker restart "$NC" >> "$LOG" 2>&1
      st=failed; note="nebula-sync did not report a finished sync within 3 minutes, see $LOG"
      for k in $(seq 1 90); do
        sleep 2
        out=$(docker logs --since "$since" "$NC" 2>&1)
        if grep -q "Sync completed" <<< "$out"; then st=done; note="sync from this Pi to its replicas completed"; break; fi
        err=$(grep -E ' (ERR|FTL) |"level":"(error|fatal)"|Sync failed' <<< "$out" | tail -n 1 | sed -E 's/\|[^ ,"]+/|***/g' | cut -c 1-160)
        if [ -n "$err" ]; then note="nebula-sync failed: $err"; break; fi
        if [ "$(grep -c 'Starting nebula-sync' <<< "$out")" -gt 1 ] || [ "$(docker inspect -f '{{.State.Status}}' "$NC" 2>/dev/null)" = exited ]; then
          note="nebula-sync stopped before finishing the sync, see $LOG"; break
        fi
      done
      docker logs --since "$since" "$NC" 2>&1 | sed -E 's/\|[^ ,"]+/|***/g' >> "$LOG"
      if [ "$st" = done ] && [ -n "$peer" ]; then
        # a full sync restarts Pi-hole on the replica, so wait until it answers again
        ok=
        for k in $(seq 1 15); do probe "$peer" && { ok=1; break; }; sleep 2; done
        [ -n "$ok" ] || { st=failed; note="the sync completed, but the other Pi ($peer) is not answering DNS 30 seconds later"; }
      fi
    fi
    ;;
  proxy-servers)
    # choose which encrypted servers dnscrypt-proxy uses, from those its configuration already defines
    T=/etc/dnscrypt-proxy/dnscrypt-proxy.toml
    avail=$(sed -nE "s/^[[:space:]]*\[static\.'([^']+)'\].*/\1/p; s/^[[:space:]]*\[static\.\"([^\"]+)\"\].*/\1/p" "$T" 2>/dev/null)
    bad=
    for s in ${servers//,/ }; do printf '%s\n' "$avail" | grep -qxF "$s" || bad="$bad $s"; done
    if [ ! -f "$T" ] || ! grep -qE '^server_names[[:space:]]*=' "$T"; then
      st=failed; note="no dnscrypt-proxy configuration with a server_names line was found"
    elif [ -z "$servers" ] || [ -n "$bad" ]; then
      st=failed; note="not servers this proxy knows:${bad:- none ticked}"
    else
      cp "$T" "$D/dnscrypt-proxy.toml.before"
      list=$(printf '%s' "$servers" | sed "s/[^,][^,]*/'&'/g; s/,/, /g")
      sed -i -E "s/^server_names[[:space:]]*=.*/server_names = [$list]/" "$T"
      systemctl restart dnscrypt-proxy >> "$LOG" 2>&1
      sleep 4
      if dig +time=3 +tries=3 -p 5053 @127.0.0.1 example.com A 2>/dev/null | grep -q "status: NOERROR" && probe 127.0.0.1; then
        st=done; note="the encrypted proxy now uses ${servers//,/, }"
      else
        cp "$D/dnscrypt-proxy.toml.before" "$T"
        systemctl restart dnscrypt-proxy >> "$LOG" 2>&1
        st=failed; note="DNS did not answer with the new servers, so the previous list was put back"
      fi
    fi
    ;;
  backup)
    if DPW_USER="$user" /usr/local/bin/dnspairwatch-backup > "$LOG" 2>&1; then st=done; else st=failed; fi
    note=$(grep -m1 '^copied to' "$LOG" || true)
    ;;
  backup-test)
    if out=$(DPW_USER="$user" python3 /usr/local/lib/dnspairwatch/dpw_backup.py test "$dest" 2>&1); then st=done; else st=failed; fi
    note=$(printf '%s' "$out" | tail -n 1 | tr -d '"\\' | cut -c1-180)
    ;;
esac
[ "$st" = failed ] && [ -z "$note" ] && note="$(tail -n 1 "$LOG" | tr -d '"\\' | cut -c1-150)"
state action=$action state=$st started=$start finished=$(date +%s) "before=$before" "after=$after" "note=$note"
/usr/local/bin/dnspairwatch-collect || true
/usr/bin/python3 /usr/local/bin/dnspairwatch-info || true
