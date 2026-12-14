#!/bin/bash
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
# Runs a maintenance task the dashboard asked for (started by dnspairwatch-action.path as root):
# pihole-up, apt-update, apt-upgrade, eeprom-update, docker-update, dpw-update, nebula-sync, reboot or backup.
# Every task that can interrupt DNS only starts when another Pi of the same site answers DNS, so the network is never
# left without one. The server fills in those Pis from the settings, as a comma separated list.
. /usr/local/lib/dnspairwatch/common.sh
D=/var/lib/dnspairwatch
S=$D/www/action.json
R=$D/spool/action.request
LOG=$D/action.log
req=$(cat "$R" 2>/dev/null)
rm -f "$R"
field() { echo "$req" | python3 -c "import json,sys; print(json.load(sys.stdin).get('$1',''))" 2>/dev/null; }
action=$(field action)
peer=$(field peer | tr -dc '0-9a-fA-F.:,')
shared=$(field shared_ip | tr -dc '0-9a-fA-F.:')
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
# true when at least one of the Pis in the comma separated list answers DNS
probe_any() { local a; for a in ${1//,/ }; do probe "$a" && return 0; done; return 1; }
# true when every Pi in the list answers DNS
probe_all() { local a; for a in ${1//,/ }; do probe "$a" || return 1; done; return 0; }
versions() { ph -v 2>/dev/null | awk '/version is/ {printf "%s %s, ", $1, $4}' | sed 's/, $//'; }
case "$action" in pihole-up|apt-update|apt-upgrade|eeprom-update|docker-update|dpw-update|proxy-servers|nebula-sync|reboot|backup|backup-test|failover-drill|domain-rule|acme-issue|quarantine|blocklists|special-domains|lan-scan) ;; *) exit 0 ;; esac
dest=$(field dest | tr -dc 'a-z0-9' | cut -c1-8)
start=$(date +%s)
case "$action" in backup|backup-test|dpw-update|domain-rule|acme-issue|quarantine|blocklists|special-domains|lan-scan) needpeer= ;; *) needpeer=1 ;; esac
if [ -n "$needpeer" ] && { [ -z "$peer" ] || ! probe_any "$peer"; }; then
  state action=$action state=refused started=$start finished=$(date +%s) "note=no other Pi at this site (${peer:-none set up}) is answering DNS, so nothing was changed"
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
if [ "$action" = dpw-update ] && [ "$(cat "$D/conf/installed_by" 2>/dev/null)" = apt ]; then
  # installed from the apt repository: apt checks the repository signature, and the package's own script
  # runs the installer. Handed over to a runner, because the update replaces this file.
  state action=$action state=running started=$start
  old=$(python3 -c 'import json; print(json.load(open("/var/lib/dnspairwatch/www/version.json"))["version"])' 2>/dev/null)
  cat > "$D/update-run.sh" <<RUN
#!/bin/bash
export DEBIAN_FRONTEND=noninteractive
if timeout 600 apt-get update > "$LOG" 2>&1 && timeout 900 apt-get install -y --only-upgrade dnspairwatch >> "$LOG" 2>&1; then
  new=\$(python3 -c 'import json; print(json.load(open("/var/lib/dnspairwatch/www/version.json"))["version"])' 2>/dev/null)
  st=done; note="updated through apt from version $old to \$new"
else st=failed; note="apt could not update the package, see $LOG"; fi
python3 /usr/local/lib/dnspairwatch/dpw_sec.py audit task.result "\$st" "$user" "\$note" dpw-update || true
python3 - "$S" "\$st" "\$note" <<'PY'
import json, os, sys, time
json.dump({"action": "dpw-update", "state": sys.argv[2], "started": $start, "finished": int(time.time()), "note": sys.argv[3]}, open(sys.argv[1] + ".tmp", "w"))
os.chmod(sys.argv[1] + ".tmp", 0o644)
os.replace(sys.argv[1] + ".tmp", sys.argv[1])
PY
rm -f "$D/update-run.sh"
RUN
  trap - EXIT
  exec bash "$D/update-run.sh"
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
    if pht 1800 -up > "$LOG" 2>&1; then st=done; else st=failed; fi
    sleep 20
    after=$(versions)
    probe 127.0.0.1 || { st=failed; note="DNS is not answering after the upgrade, see $LOG"; }
    ;;
  acme-issue)
    # a Let's Encrypt certificate for this Pi's DNS name, proven through a TXT record that certbot sets at
    # Cloudflare, so no port has to be open to the internet. certbot's own timer renews it, and the hook
    # puts every new certificate in place and restarts the dashboard.
    A=$D/conf/acme.json
    read -r dn email staging < <(python3 - "$A" <<'PY' 2>/dev/null
import json, sys
sys.path.insert(0, "/usr/local/lib/dnspairwatch")
import dpw_cfg
a = json.load(open(sys.argv[1]))
c = dpw_cfg.load()
print(c["pis"][dpw_cfg.whoami(c)].get("dns_name", "") or "-", a.get("email", "-") or "-", "1" if a.get("staging") else "0")
PY
)
    tok=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("token",""))' "$A" 2>/dev/null)
    export DEBIAN_FRONTEND=noninteractive
    if [ -z "$dn" ] || [ "$dn" = - ] || [ -z "$tok" ]; then st=failed; note="this Pi has no DNS name or no Cloudflare token in its settings"
    elif ! { dpkg -s certbot python3-certbot-dns-cloudflare >/dev/null 2>&1 || { timeout 600 apt-get update && timeout 900 apt-get install -y certbot python3-certbot-dns-cloudflare; } > "$LOG" 2>&1; }; then
      st=failed; note="certbot could not be installed, see $LOG"
    else
      install -d -m 700 /etc/letsencrypt
      ( umask 077; printf 'dns_cloudflare_api_token = %s\n' "$tok" > /etc/letsencrypt/dnspairwatch-cloudflare.ini )
      extra=(); [ "$staging" = 1 ] && extra+=(--test-cert)
      if [ "$email" = - ]; then extra+=(--register-unsafely-without-email); else extra+=(-m "$email"); fi
      if timeout 900 certbot certonly -n --agree-tos --dns-cloudflare --dns-cloudflare-credentials /etc/letsencrypt/dnspairwatch-cloudflare.ini \
           --dns-cloudflare-propagation-seconds 30 --cert-name dnspairwatch -d "$dn" --key-type ecdsa --force-renewal "${extra[@]}" \
           --deploy-hook /usr/local/lib/dnspairwatch/acme-deploy.sh >> "$LOG" 2>&1; then
        st=done; note="Let's Encrypt certificate for $dn installed$([ "$staging" = 1 ] && echo ', from the test service, so browsers will not trust it yet')"
      else st=failed; note="certbot could not get a certificate for $dn, see $LOG"; fi
    fi
    ;;
  quarantine|blocklists|special-domains)
    # quarantine a device, add or remove a curated block list, or switch on one of Pi-hole's special domains.
    # The request comes from the web service, which checked every field; dpw_respond.py checks them again.
    if out=$(timeout 1900 python3 /usr/local/lib/dnspairwatch/dpw_respond.py "$req" 2> "$LOG"); then st=done; else st=failed; fi
    note=$(echo "$out" | python3 -c 'import json,sys
try:
    print(json.load(sys.stdin).get("note", "")[:300])
except ValueError:
    print("no answer from dpw_respond.py")' 2>/dev/null)
    [ -n "$note" ] || note="see $LOG"
    sleep 2
    probe 127.0.0.1 || { st=failed; note="${note}, but DNS is not answering afterwards, see $LOG"; }
    ;;
  lan-scan)
    # the scan can take a while, so it runs on its own and reports in scan/state.json; this task only starts it
    if systemctl is-active --quiet dnspairwatch-scan 2>/dev/null; then st=refused; note="a scan is already running"
    elif command -v systemd-run >/dev/null 2>&1 && systemd-run --quiet --unit dnspairwatch-scan --collect -p Nice=10 /usr/bin/python3 /usr/local/lib/dnspairwatch/dpw_scan.py > "$LOG" 2>&1; then
      st=done; note="the scan started, its progress shows under Security"
    else
      setsid nohup /usr/bin/python3 /usr/local/lib/dnspairwatch/dpw_scan.py > "$LOG" 2>&1 < /dev/null &
      st=done; note="the scan started, its progress shows under Security"
    fi
    ;;
  domain-rule)
    # allow or block one name with Pi-hole's own command, or take that rule away again. Pi-hole reloads its
    # lists without stopping DNS, so this needs no other Pi to cover.
    domain=$(field domain | tr -dc 'a-z0-9._-' | cut -c1-253)
    op=$(field op | tr -dc 'a-z-')
    case "$op" in
      allow) args=(allow "$domain"); what="allowed" ;;
      deny) args=(deny "$domain"); what="blocked" ;;
      allow-remove) args=(allow remove "$domain"); what="no longer on the allow list" ;;
      deny-remove) args=(deny remove "$domain"); what="no longer on the block list" ;;
      *) args=() ;;
    esac
    if [ -z "$domain" ] || [ ${#args[@]} -eq 0 ]; then st=failed; note="no name or no rule given"
    elif pht 120 "${args[@]}" > "$LOG" 2>&1; then st=done; note="$domain $what"
    else st=failed; note="pihole ${args[*]} failed, see $LOG"; fi
    sleep 2
    probe 127.0.0.1 || { st=failed; note="${note}, but DNS is not answering afterwards, see $LOG"; }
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
  failover-drill)
    # proves the handover: pause keepalived here, time how long until the other Pi answers on the shared
    # address, then resume keepalived and time the way back. keepalived is always resumed, whatever happens.
    VIP=$shared
    [ -n "$VIP" ] || VIP=$(python3 /usr/local/lib/dnspairwatch/dpw_cfg.py me 2>/dev/null | python3 -c 'import json, sys; print(json.load(sys.stdin).get("shared_ip") or "")' 2>/dev/null)
    has_vip() { ip -o addr show 2>/dev/null | grep -qF " $VIP/"; }
    answers() { dig +time=1 +tries=1 @"$VIP" pi.hole A 2>/dev/null | grep -qE 'status: (NOERROR|NXDOMAIN)'; }
    ms() { date +%s%3N; }
    : > "$LOG"
    if [ -z "$VIP" ]; then st=failed; note="no shared address is set, so there is no failover to test"
    elif ! systemctl is-active --quiet keepalived; then st=failed; note="keepalived is not running on this Pi"
    elif ! has_vip; then st=failed; note="this Pi does not hold $VIP right now, run the drill on the Pi that does"
    else
      trap 'systemctl start keepalived >/dev/null 2>&1; audit_result' EXIT
      t0=$(ms); systemctl stop keepalived >> "$LOG" 2>&1
      gone=; took=
      for k in $(seq 1 120); do
        has_vip || gone=1
        if [ -n "$gone" ] && answers; then took=$(( $(ms) - t0 )); break; fi
        sleep 0.5
      done
      sleep 5
      ok_later=; answers && ok_later=1
      t1=$(ms); systemctl start keepalived >> "$LOG" 2>&1
      back=
      for k in $(seq 1 120); do
        if has_vip && answers; then back=$(( $(ms) - t1 )); break; fi
        sleep 0.5
      done
      if [ -z "$took" ]; then st=failed; note="the other Pi did not answer on $VIP within 60 seconds of the pause, keepalived is running here again"
      elif [ -z "$ok_later" ]; then st=failed; note="the other Pi took $VIP after $((took / 1000)).$(( took % 1000 / 100 )) s but stopped answering"
      else
        st=done
        note="handover in $((took / 1000)).$(( took % 1000 / 100 )) s, "
        if [ -n "$back" ]; then note="${note}back on this Pi $((back / 1000)).$(( back % 1000 / 100 )) s after keepalived resumed"
        else note="${note}$VIP stays on the other Pi (keepalived without preemption), DNS answers"; fi
      fi
      python3 - "$D/www/drills.json" "$st" "$start" "${took:-}" "${back:-}" "$note" "$user" <<'PY'
import json, os, sys
p = sys.argv[1]
try:
    d = json.load(open(p))
except (OSError, ValueError):
    d = []
num = lambda v: int(v) if v.isdigit() else None
d.append({"when": int(sys.argv[3]), "ok": sys.argv[2] == "done", "handover_ms": num(sys.argv[4]), "back_ms": num(sys.argv[5]),
          "note": sys.argv[6], "user": sys.argv[7]})
json.dump(d[-60:], open(p + ".tmp", "w"))
os.chmod(p + ".tmp", 0o644)
os.replace(p + ".tmp", p)
PY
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
        for k in $(seq 1 15); do probe_all "$peer" && { ok=1; break; }; sleep 2; done
        [ -n "$ok" ] || { st=failed; note="the sync completed, but not every other Pi of this site ($peer) is answering DNS 30 seconds later"; }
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
