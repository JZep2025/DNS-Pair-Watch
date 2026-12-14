#!/bin/bash
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos. MIT licence.
# The end to end test, run by GitHub Actions on a fresh Ubuntu machine as root: installs Pi-hole for real,
# then DNS Pair Watch from install.sh, and checks that every part works together. A second "Pi" at 127.0.0.2
# reaches the same Pi-hole, which is enough for the checks that need another Pi of the site to answer DNS.
set -u
cd "$(dirname "$0")/../.."
PASS=0; FAIL=0
ok() { echo "  ok    $1"; PASS=$((PASS + 1)); }
bad() { echo "  FAIL  $1"; FAIL=$((FAIL + 1)); }
check() {  # runs a check quietly, and shows what it said only when it fails
  local what=$1; shift
  if "$@" > /tmp/check.out 2>&1; then ok "$what"; else bad "$what"; sed 's/^/        /' /tmp/check.out | tail -15; fi
}
step() { echo; echo "== $1 ($(date +%T))"; }
j() { python3 -c "import json,sys; d=json.load(sys.stdin); print(eval(sys.argv[1], {}, {'d': d}))" "$1"; }
ME=$(hostname -I | awk '{print $1}')
PW='E2e-Admin-Pass-2026'
URL="http://127.0.0.1:8099"

step "Pi-hole"
# a name that is on the default blocklist, taken from the list itself rather than guessed
DOM=$(pihole-FTL sqlite3 /etc/pihole/gravity.db "SELECT domain FROM gravity WHERE domain NOT LIKE '%*%' ORDER BY domain LIMIT 1 OFFSET 500" 2>/dev/null)
[ -n "$DOM" ] || DOM=doubleclick.net
echo "  test name: $DOM"
check "Pi-hole answers DNS" sh -c "dig +time=3 @127.0.0.1 pi.hole | grep -q 'status: NOERROR'"
check "the test name is blocked" sh -c "dig +time=3 @127.0.0.1 $DOM | grep -qE '0\.0\.0\.0|status: NXDOMAIN'"

step "Install DNS Pair Watch"
if DPW_PASSWORD="$PW" DPW_PI1_NAME=e2e DPW_PI1_ROLE=Master DPW_PI1_IP="$ME" DPW_PI2_NAME=loop DPW_PI2_ROLE=Backup DPW_PI2_IP=127.0.0.2 \
   timeout 900 bash install.sh > /tmp/install1.log 2>&1; then ok "install.sh finishes"; else bad "install.sh finishes"; cat /tmp/install1.log; fi
tail -5 /tmp/install1.log
sleep 5
check "the web service runs" systemctl is-active --quiet dnspairwatch-web
check "the dashboard answers" curl -fsS "$URL/version.json"
check "the help pages are served" sh -c "curl -fsS $URL/help.de.html | grep -q 'Hilfe und Anleitung'"
check "the translations are served before sign in" curl -fsS "$URL/i18n.js"
check "a reading was taken" sh -c "tail -1 /var/lib/dnspairwatch/www/data.csv | grep -qE '^[0-9]+,'"
check "the details were collected" sh -c "python3 -c 'import json; d=json.load(open(\"/var/lib/dnspairwatch/www/info.json\")); assert d[\"gravity_domains\"] > 1000'"
check "a first configuration backup exists" sh -c "ls /var/lib/dnspairwatch/backups/ | grep -q ."

step "Self check"
timeout 300 dnspairwatch-doctor > /tmp/doctor.txt; code=$?
cat /tmp/doctor.txt
if [ $code -eq 0 ]; then ok "the self check finds nothing broken"; else bad "the self check finds nothing broken"; fi

step "Sign in and read"
TOK=$(curl -fsS -X POST -H 'Content-Type: application/json' -d "{\"user\":\"admin\",\"password\":\"$PW\"}" "$URL/api/login" | j 'd["token"]')
check "sign in" test -n "$TOK"
A="Authorization: Bearer $TOK"
for i in 1 2 3 4 5; do dig +time=2 @127.0.0.1 "e2e$i.example.com" >/dev/null 2>&1; done
# Pi-hole writes its queries to the database about once a minute, so wait up to three minutes for them
for _ in $(seq 1 18); do
  sleep 10; now=$(date +%s)
  curl -fsS "$URL/api/stats?from=$((now - 3600))&to=$((now + 60))&t=$now" | python3 -c 'import json,sys; sys.exit(0 if json.load(sys.stdin).get("total", 0) > 0 else 1)' 2>/dev/null && break
done
check "live query counts are read from Pi-hole's database" sh -c "curl -fsS '$URL/api/stats?from=$((now - 3600))&to=$((now + 60))&t=x' | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d.get(\"total\", 0) > 0, d'"
curl -fsS "$URL/api/lookup?name=$DOM" -H "$A" > /tmp/lookup1.json; cat /tmp/lookup1.json; echo
check "lookup: blocked" python3 -c 'import json; d=json.load(open("/tmp/lookup1.json")); assert d["blocked"], d'
check "lookup: the blocklist that holds it" sh -c "python3 -c 'import json; d=json.load(open(\"/tmp/lookup1.json\")); assert d[\"lists\"] and d[\"lists\"][0][\"kind\"] == \"block\"'"

step "Allow and remove a name with Pi-hole's own commands"
task() {  # posts a task, then waits for that task's own result
  local t0; t0=$(date +%s)
  curl -sS -X POST -H 'Content-Type: application/json' -H "$A" -d "$1" -o /tmp/task.out -w '%{http_code}' "$URL/api/action" | grep -q '^202$' || { echo "refused: $(cat /tmp/task.out)"; return 1; }
  for _ in $(seq 1 90); do
    s=$(python3 -c 'import json,sys; d=json.load(open("/var/lib/dnspairwatch/www/action.json")); print(d.get("state","") if d.get("started", 0) >= int(sys.argv[1]) else "")' "$t0" 2>/dev/null)
    case "$s" in done) return 0 ;; failed|refused) cat /var/lib/dnspairwatch/www/action.json; echo; tail -20 /var/lib/dnspairwatch/action.log; return 1 ;; esac
    sleep 2
  done
  echo "no result after 3 minutes"; return 1
}
check "allow the test name" task "{\"action\":\"domain-rule\",\"domain\":\"$DOM\",\"op\":\"allow\"}"
sleep 2
curl -fsS "$URL/api/lookup?name=$DOM" -H "$A" > /tmp/lookup2.json; cat /tmp/lookup2.json; echo
check "now answered, with an allow rule" python3 -c 'import json; d=json.load(open("/tmp/lookup2.json")); assert not d["blocked"] and any(r["kind"] == "allow" for r in d["rules"]), d'
check "remove the allow rule" task "{\"action\":\"domain-rule\",\"domain\":\"$DOM\",\"op\":\"allow-remove\"}"
sleep 2
curl -fsS "$URL/api/lookup?name=$DOM" -H "$A" > /tmp/lookup3.json
check "blocked again" python3 -c 'import json; d=json.load(open("/tmp/lookup3.json")); assert d["blocked"] and not d["rules"], d'
check "a backup on request" task '{"action":"backup"}'
check "a task that interrupts DNS waits for another Pi that answers" task '{"action":"apt-update"}'
sleep 3   # the result goes to the audit trail just after the task's state
n=$(grep -c '"task.result"' /var/lib/dnspairwatch/audit/audit.jsonl)
check "every task is in the audit trail ($n results)" test "$n" -ge 4
check "the audit chain is intact" sh -c "curl -fsS -H '$A' '$URL/api/audit?limit=5' | python3 -c 'import json,sys; assert json.load(sys.stdin)[\"verify\"][\"ok\"]'"
check "health for uptime monitors" sh -c "curl -fsS $URL/api/health | python3 -c 'import json,sys; assert json.load(sys.stdin)[\"ok\"]'"
check "Prometheus metrics" sh -c "curl -fsS $URL/metrics | grep -q '^dpw_dns_up'"

step "Install again: everything stays"
users_before=$(md5sum < /var/lib/dnspairwatch/auth/users.json)
DPW_PI1_IP="$ME" timeout 900 bash install.sh > /tmp/install2.log 2>&1; code=$?
tail -3 /tmp/install2.log | sed 's/^/        /'
check "the second install finishes" sh -c "[ $code -eq 0 ] && grep -q 'DNS Pair Watch version [0-9]* is installed' /tmp/install2.log"
check "users kept" sh -c "[ \"\$(md5sum < /var/lib/dnspairwatch/auth/users.json)\" = '$users_before' ]"
check "the audit chain is still intact" sh -c "python3 /usr/local/lib/dnspairwatch/dpw_sec.py verify 2>/dev/null | grep -q '\"ok\": true' || python3 -c 'import sys; sys.path.insert(0,\"/usr/local/lib/dnspairwatch\"); import dpw_sec; assert dpw_sec.audit_verify()[\"ok\"]'"

step "Failover with keepalived"
VIP=10.123.45.67
python3 - "$VIP" <<'PY'
import json, sys
p = "/var/lib/dnspairwatch/conf/config.json"
c = json.load(open(p))
c["sites"] = [{"name": "Home", "shared_ip": sys.argv[1]}]
c["shared_ip"] = sys.argv[1]
json.dump(c, open(p, "w"))
PY
DEBIAN_FRONTEND=noninteractive timeout 600 apt-get install -y keepalived >/dev/null 2>&1 || echo "  note: keepalived did not install"
check "the failover plan" sh -c "python3 /usr/local/lib/dnspairwatch/dpw_failover.py check | tee /dev/stderr | grep -q 'would be the main Pi for $VIP'"
timeout 300 python3 /usr/local/lib/dnspairwatch/dpw_failover.py setup; code=$?
[ $code -eq 0 ] && ok "keepalived is set up" || bad "keepalived is set up"
sleep 12
check "keepalived runs" systemctl is-active --quiet keepalived
check "this Pi took the shared address" sh -c "ip -o addr show | grep -qF ' $VIP/'"
check "keepalived reported its state" sh -c "grep -q MASTER /var/lib/dnspairwatch/www/keepalived.json"
check "the health check passes" /usr/local/lib/dnspairwatch/keepalived-check.sh
check "DNS answers on the shared address" sh -c "dig +time=3 @$VIP pi.hole | grep -q 'status: NOERROR'"
systemctl stop pihole-FTL; sleep 15
check "with Pi-hole stopped, the health check fails" sh -c "! /usr/local/lib/dnspairwatch/keepalived-check.sh"
check "and keepalived lets the address go" sh -c "! ip -o addr show | grep -qF ' $VIP/'"
systemctl start pihole-FTL; sleep 75
check "Pi-hole back, the main Pi takes the address back after its delay" sh -c "ip -o addr show | grep -qF ' $VIP/'"

step "Uninstall"
timeout 300 bash install.sh --uninstall > /tmp/uninstall.log 2>&1 && ok "uninstall finishes" || bad "uninstall finishes"
check "the web service is gone" sh -c "! systemctl is-active --quiet dnspairwatch-web"
check "the keepalived setup it wrote is gone" test ! -f /etc/keepalived/keepalived.conf
check "the history stays" test -s /var/lib/dnspairwatch/www/data.csv
check "Pi-hole still answers" sh -c "dig +time=3 @127.0.0.1 pi.hole | grep -q 'status: NOERROR'"

step "The Debian package from a signed apt repository"
# a throwaway key stands in for the real repository key, which only the release workflow holds
export GNUPGHOME=$(mktemp -d)
printf '%%no-protection\nKey-Type: eddsa\nKey-Curve: ed25519\nName-Real: e2e\nExpire-Date: 0\n%%commit\n' | gpg --batch --gen-key 2>/dev/null
FP=$(gpg --list-keys --with-colons | awk -F: '/^fpr/{print $10; exit}')
REPO=$(mktemp -d); chmod 755 "$REPO"
python3 tools/build_deb.py install.sh > /tmp/deb.out 2>&1 && cp dist/dnspairwatch_*_all.deb "$REPO/" && ok "the package builds" || { bad "the package builds"; cat /tmp/deb.out; }
python3 tools/apt_repo.py "$REPO" "$FP" > /dev/null 2>&1 && ok "the repository is signed" || bad "the repository is signed"
gpg --export "$FP" > /usr/share/keyrings/dnspairwatch-e2e.gpg
echo "deb [signed-by=/usr/share/keyrings/dnspairwatch-e2e.gpg] file://$REPO ./" > /etc/apt/sources.list.d/dnspairwatch-e2e.list
apt-get update > /tmp/apt-update.log 2>&1
check "apt trusts the repository" sh -c "grep -q 'file:$REPO' /tmp/apt-update.log && ! grep -qE 'NO_PUBKEY|not signed|is not signed|Err:.*file:' /tmp/apt-update.log"
DEBIAN_FRONTEND=noninteractive timeout 900 apt-get install -y dnspairwatch > /tmp/apt.log 2>&1 && ok "apt installs the package, which updates the existing setup" || { bad "apt installs the package, which updates the existing setup"; tail -20 /tmp/apt.log; }
sleep 5
check "the web service runs again" systemctl is-active --quiet dnspairwatch-web
check "updates now come through apt" sh -c "[ \"\$(cat /var/lib/dnspairwatch/conf/installed_by)\" = apt ]"
check "users were kept" sh -c "[ \"\$(md5sum < /var/lib/dnspairwatch/auth/users.json)\" = '$users_before' ]"
check "dnspairwatch-setup is there" test -x /usr/sbin/dnspairwatch-setup
DEBIAN_FRONTEND=noninteractive timeout 300 apt-get remove -y dnspairwatch > /tmp/apt-rm.log 2>&1 && ok "apt removes it" || bad "apt removes it"
check "the web service is gone again" sh -c "! systemctl is-active --quiet dnspairwatch-web"
check "the history stays after removing" test -s /var/lib/dnspairwatch/www/data.csv
rm -f /etc/apt/sources.list.d/dnspairwatch-e2e.list

echo
echo "$PASS passed, $FAIL failed"
[ $FAIL -eq 0 ]
