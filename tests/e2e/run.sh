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

step "Security checks"
G=/var/lib/dnspairwatch/guard.json
check "the Pi watch runs as root" python3 /usr/local/lib/dnspairwatch/dpw_guard.py tick
check "it writes its findings for the web service" python3 -c "import json; d=json.load(open('$G')); assert 'net' in d and 'devices' in d and 'events' in d, d.keys()"
check "its baseline can be read by root only" sh -c "[ \"\$(stat -c %a /var/lib/dnspairwatch/guard_state.json)\" = 600 ]"
check "the DHCP check ran" python3 -c "import json; d=json.load(open('$G')); print(d['net'].get('dhcp')); assert 'dhcp' in d['net']"
check "Pi-hole's special domains are read" python3 -c "import json; d=json.load(open('$G')); assert d['pihole']['special'].get('mozillaCanary') is True, d['pihole']"
mkdir -p /root/.ssh; touch /root/.ssh/authorized_keys; cp /root/.ssh/authorized_keys /tmp/ak.bak
ssh-keygen -q -t ed25519 -N '' -C e2e-test-key -f /tmp/e2ekey && cat /tmp/e2ekey.pub >> /root/.ssh/authorized_keys
python3 /usr/local/lib/dnspairwatch/dpw_guard.py tick > /dev/null
check "an SSH key added to root is noticed" sh -c "grep -q 'e2e-test-key' $G && grep -q T1098.004 $G"
cp /tmp/ak.bak /root/.ssh/authorized_keys
check "the Security page answers" sh -c "curl -fsS -H '$A' $URL/api/security | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d[\"guard\"][\"ts\"] and \"devices\" in d, d'"
gsnap() { pihole-FTL sqlite3 /etc/pihole/gravity.db "select count(*) from client; select count(*) from domainlist; select count(*) from \"group\"; select count(*) from client_by_group; select count(*) from domainlist_by_group" | tr '\n' ' '; }
before=$(gsnap)
# this runner (127.0.0.1) stands in for a device on the network
check "quarantine a device" python3 /usr/local/lib/dnspairwatch/dpw_respond.py '{"op": "q-add", "client": "127.0.0.1", "label": "e2e", "allow": ["example.com"]}'
sleep 4
check "in quarantine every name is blocked" sh -c "dig +time=3 @127.0.0.1 www.wikipedia.org | tee /dev/stderr | grep -q '0\.0\.0\.0'"
check "except the names on its allow list" sh -c "dig +short +time=3 @127.0.0.1 example.com | tee /dev/stderr | grep -qvE '^0\.0\.0\.0$'"
check "out of quarantine" python3 /usr/local/lib/dnspairwatch/dpw_respond.py '{"op": "q-remove", "client": "127.0.0.1"}'
sleep 4
check "names are answered again" sh -c "dig +short +time=3 @127.0.0.1 en.wikipedia.org | tee /dev/stderr | grep -qvE '^0\.0\.0\.0$'"
after=$(gsnap)
check "Pi-hole's groups, clients and rules are exactly as before" test "$before" = "$after"
TIF=https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/adblock/tif.mini.txt
check "add the threat intelligence list from the dashboard" task '{"action":"blocklists","op":"add","list":"tif-mini"}'
check "Pi-hole downloaded it" sh -c "[ \"\$(pihole-FTL sqlite3 /etc/pihole/gravity.db \"select number from adlist where address = '$TIF'\")\" -gt 1000 ]"
check "the change is not reported as made behind the dashboard's back" sh -c "python3 /usr/local/lib/dnspairwatch/dpw_guard.py tick > /dev/null; python3 -c \"import json; e=[x for x in json.load(open('$G'))['events'] if x['sub']=='adlists']; assert e and not e[-1]['alert'], e\""
check "remove it again" task '{"action":"blocklists","op":"remove","list":"tif-mini"}'
check "switch on a special domain" task '{"action":"special-domains","name":"designatedResolver"}'
curl -fsS -X POST -H 'Content-Type: application/json' -H "$A" -d '{"op":"settings","settings":{"canaries":["e2e-canary.home"]}}' "$URL/api/security" > /dev/null
dig +time=2 @127.0.0.1 e2e-canary.home > /dev/null 2>&1
for _ in $(seq 1 18); do sleep 10; curl -fsS -H "$A" "$URL/api/security" | grep -q 'e2e-canary.home",' && break; done
check "a canary name asked for is found" sh -c "curl -fsS -H '$A' $URL/api/security | python3 -c 'import json,sys; d=json.load(sys.stdin); assert any(h[\"domain\"] == \"e2e-canary.home\" for h in d[\"canary_hits\"]), d[\"canary_hits\"]'"
now=$(date +%s)
curl -fsS -X POST -H 'Content-Type: application/json' -H "$A" -d "{\"ip\":\"127.0.0.1\",\"from\":$((now - 3600)),\"to\":$((now + 60))}" -o /tmp/evidence.zip "$URL/api/evidence"
check "an evidence export with its fingerprint" python3 -c "import zipfile, json, hashlib; z=zipfile.ZipFile('/tmp/evidence.zip'); m=json.loads(z.read('manifest.json')); assert m['rows'] > 0 and hashlib.sha256(z.read('queries.csv')).hexdigest() == m['sha256'], m"
check "the scan refuses without the ownership box" sh -c "curl -sS -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' -H '$A' -d '{\"targets\":[\"$ME/32\"]}' $URL/api/scan | grep -q 400"
curl -fsS -X POST -H 'Content-Type: application/json' -H "$A" -d "{\"targets\":[\"$ME/32\"],\"consent\":true,\"ports\":100}" "$URL/api/scan" > /dev/null
check "start a vulnerability scan of this runner" task '{"action":"lan-scan"}'
for _ in $(seq 1 90); do sleep 10; grep -qE '"state": "(done|failed|refused)"' /var/lib/dnspairwatch/scan/state.json 2>/dev/null && break; done
cat /var/lib/dnspairwatch/scan/state.json; echo
check "the scan finds Pi-hole's own ports" python3 -c "import json; r=json.load(open('/var/lib/dnspairwatch/scan/result.json')); h=[x for x in r['hosts'] if x['ip']=='$ME']; ports={p['port'] for p in h[0]['ports']}; print(ports); assert 53 in ports or 80 in ports, r"

step "Linking ResSec Control"
# the link API gives no answer at all over plain HTTP: curl sees an empty reply
check "no answer from the link API over plain HTTP" sh -c "curl -sS -m 5 -o /dev/null $URL/api/link/v1/info 2>/dev/null; [ \$? -eq 52 ]"
curl -fsS -H "$A" "$URL/api/config" | python3 -c 'import json,sys; c=json.load(sys.stdin); c.pop("tls",None); c.pop("serving",None); c["https"]=True; print(json.dumps(c))' > /tmp/cfg-https.json
curl -fsS -X POST -H 'Content-Type: application/json' -H "$A" --data @/tmp/cfg-https.json "$URL/api/config" > /dev/null
HURL="https://127.0.0.1:8099"
for _ in $(seq 1 30); do sleep 2; curl -fsSk "$HURL/version.json" > /dev/null 2>&1 && break; done
check "the dashboard now answers over HTTPS" curl -fsSk "$HURL/version.json"
hj() { curl -sSk -H "Content-Type: application/json" "$@"; }
FPR=$(hj -H "$A" "$HURL/api/security" | j 'd["link"]["fingerprint"]')
REAL=$(openssl s_client -connect 127.0.0.1:8099 </dev/null 2>/dev/null | openssl x509 -outform DER | sha256sum | cut -d' ' -f1)
check "the Security page shows the served certificate's SHA-256 fingerprint ($FPR)" test "$FPR" = "$REAL"
LT=$(hj -X POST -H "$A" -d '{"op":"link-create","name":"ResSec e2e","scopes":["read","names","evidence","quarantine"],"sources":["127.0.0.1"]}' "$HURL/api/security" | j 'd["token"]')
check "a link token is made and shown once" sh -c "echo '$LT' | grep -qE '^dpwl_[A-Za-z0-9_-]{40}$' && ! grep -q '$LT' /var/lib/dnspairwatch/auth/link_tokens.json"
L="Authorization: Bearer $LT"
check "GET /info with the token" sh -c "curl -fsSk -H '$L' $HURL/api/link/v1/info | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d[\"product\"] == \"DNS Pair Watch\" and d[\"api\"] == 1 and d[\"token\"] == \"ResSec e2e\", d'"
check "a session does not open the link API" sh -c "[ \"\$(curl -sSk -o /dev/null -w '%{http_code}' -H '$A' $HURL/api/link/v1/info)\" = 401 ]"
check "the token opens nothing else" sh -c "[ \"\$(curl -sSk -o /dev/null -w '%{http_code}' -H '$L' $HURL/api/security)\" = 401 ]"
# a device of its own: a network namespace behind a veth pair, with a MAC address we know
DMAC=02:00:00:e2:e2:02
ip netns add dpwdev
ip link add dpwh type veth peer name dpwd
ip link set dpwd netns dpwdev
ip addr add 10.200.0.1/24 dev dpwh && ip link set dpwh up
DEV="ip netns exec dpwdev"
$DEV ip link set dpwd address $DMAC
$DEV ip addr add 10.200.0.2/24 dev dpwd
$DEV ip link set dpwd up
$DEV ip link set lo up
check "the test device reaches Pi-hole" sh -c "$DEV dig +time=3 @10.200.0.1 example.com | grep -q 'status: NOERROR'"
python3 /usr/local/lib/dnspairwatch/dpw_guard.py tick > /dev/null
check "the Pi watch knows the device's address from the neighbour table" python3 -c "import json; d=json.load(open('$G')); assert '10.200.0.2' in d['neigh'].get('$DMAC', []), d['neigh']"
check "POST /names" sh -c "curl -sSk -H 'Content-Type: application/json' -X POST -H '$L' -d '{\"devices\":[{\"macs\":[\"$DMAC\"],\"ips\":[],\"name\":\"e2e-laptop\",\"managed\":true,\"level\":\"enhanced\"}]}' $HURL/api/link/v1/names | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d == {\"ok\": True, \"matched\": 1}, d'"
check "GET /devices lists it with its state and the name from ResSec" sh -c "curl -fsSk -H '$L' $HURL/api/link/v1/devices | python3 -c 'import json,sys; d=[x for x in json.load(sys.stdin)[\"devices\"] if x[\"mac\"] == \"$DMAC\"]; assert d and d[0][\"ip\"] == \"10.200.0.2\" and d[0][\"label\"] == \"e2e-laptop\" and d[0][\"state\"] in (\"ok\", \"new\", \"never\"), d'"
before=$(gsnap)
code=$(hj -o /tmp/lq.json -w '%{http_code}' -X POST -H "$L" -d "{\"op\":\"add\",\"client\":\"$DMAC\",\"label\":\"e2e-laptop\",\"allow\":[\"*.example.com\"],\"by\":\"e2e\",\"reason\":\"end to end test\",\"ref\":\"e2e:1\"}" "$HURL/api/link/v1/quarantine")
cat /tmp/lq.json; echo
check "POST /quarantine by MAC address is accepted" test "$code" = 202
for _ in $(seq 1 30); do sleep 2; curl -fsSk -H "$L" "$HURL/api/link/v1/quarantine" | grep -q "$DMAC" && break; done
check "GET /quarantine lists it, put in by e2e (ResSec)" sh -c "curl -fsSk -H '$L' $HURL/api/link/v1/quarantine | python3 -c 'import json,sys; c=json.load(sys.stdin)[\"clients\"]; assert c and c[0][\"client\"] == \"$DMAC\" and c[0][\"by\"] == \"e2e (ResSec)\" and c[0][\"reason\"] == \"end to end test\", c'"
check "its address and its MAC address both have an entry in the quarantine group" sh -c "pihole-FTL sqlite3 /etc/pihole/gravity.db \"select c.ip from client c join client_by_group b on b.client_id = c.id join \\\"group\\\" g on g.id = b.group_id where g.name = 'dpw_quarantine'\" | tee /dev/stderr | grep -q '10.200.0.2' && pihole-FTL sqlite3 /etc/pihole/gravity.db \"select ip from client\" | grep -q '$DMAC'"
check "*.example.com is a regex allow entry" sh -c "pihole-FTL sqlite3 /etc/pihole/gravity.db \"select domain from domainlist where type = 2\" | tee /dev/stderr | grep -qF '(^|\\.)example\\.com\$'"
sleep 3
check "in quarantine, www.example.com is still answered" sh -c "$DEV dig +short +time=3 @10.200.0.1 www.example.com | tee /dev/stderr | grep -E '^[0-9]' | grep -qvE '^0\.0\.0\.0$'"
check "and so is example.com itself" sh -c "$DEV dig +short +time=3 @10.200.0.1 example.com | grep -E '^[0-9]' | grep -qvE '^0\.0\.0\.0$'"
check "another name is blocked" sh -c "$DEV dig +short +time=3 @10.200.0.1 en.wikipedia.org | tee /dev/stderr | grep -q '^0\.0\.0\.0$'"
check "this Pi itself is not affected" sh -c "dig +short +time=3 @127.0.0.1 en.wikipedia.org | grep -E '^[0-9]' | grep -qvE '^0\.0\.0\.0$'"
check "the audit trail names the token and the reason" sh -c "grep '\"link.quarantine\"' /var/lib/dnspairwatch/audit/audit.jsonl | grep 'link:ResSec e2e' | grep -q 'e2e:1'"
# the device moves to another address: the Pi watch follows it
# flushed and set again: deleting the first address of a subnet would take a second one in it along
$DEV ip addr flush dev dpwd
$DEV ip addr add 10.200.0.3/24 dev dpwd
$DEV dig +time=2 @10.200.0.1 example.org > /dev/null 2>&1
python3 /usr/local/lib/dnspairwatch/dpw_guard.py tick > /dev/null
check "the quarantine follows the device to its new address" sh -c "pihole-FTL sqlite3 /etc/pihole/gravity.db \"select ip from client\" | grep -q '10.200.0.3'"
sleep 3
check "and blocks it there" sh -c "$DEV dig +short +time=3 @10.200.0.1 en.wikipedia.org | grep -q '^0\.0\.0\.0$'"
now=$(date +%s)
code=$(curl -sSk -o /tmp/lev.zip -D /tmp/lev.h -w '%{http_code}' -H "$L" "$HURL/api/link/v1/evidence?client=$DMAC&from=$((now - 3600))&to=$((now + 60))")
check "GET /evidence by MAC address, with the zip's SHA-256 in its header" sh -c "[ $code = 200 ] && grep -i '^x-evidence-sha256:' /tmp/lev.h | tr -d '\r' | grep -qi \"\$(sha256sum < /tmp/lev.zip | cut -d' ' -f1)\" && python3 -c 'import zipfile; z=zipfile.ZipFile(\"/tmp/lev.zip\"); assert {\"queries.csv\", \"manifest.json\"} <= set(z.namelist())'"
for _ in $(seq 1 12); do curl -fsSk -H "$L" "$HURL/api/link/v1/findings?since=0" | grep -q '"canary"' && break; sleep 10; done
check "GET /findings holds the canary alert with its syslog key" sh -c "curl -fsSk -H '$L' '$HURL/api/link/v1/findings?since=0&limit=1000' | python3 -c 'import json,sys; d=json.load(sys.stdin); f=[x for x in d[\"findings\"] if x[\"kind\"] == \"canary\"]; assert f and f[0][\"key\"].startswith(\"canary:\") and f[0][\"client_ip\"] and isinstance(d[\"next\"], int), d'"
code=$(hj -o /tmp/lq.json -w '%{http_code}' -X POST -H "$L" -d "{\"op\":\"remove\",\"client\":\"$DMAC\"}" "$HURL/api/link/v1/quarantine")
check "POST /quarantine remove is accepted" test "$code" = 202
for _ in $(seq 1 30); do sleep 2; curl -fsSk -H "$L" "$HURL/api/link/v1/quarantine" | grep -q "$DMAC" || break; done
sleep 3
check "let out, names are answered again" sh -c "$DEV dig +short +time=3 @10.200.0.1 en.wikipedia.org | tee /dev/stderr | grep -E '^[0-9]' | grep -qvE '^0\.0\.0\.0$'"
after=$(gsnap)
check "Pi-hole's groups, clients and rules are exactly as before the link quarantine" test "$before" = "$after"
TID=$(hj -H "$A" "$HURL/api/security" | j '[t["id"] for t in d["link"]["tokens"] if t["name"] == "ResSec e2e"][0]')
hj -X POST -H "$A" -d "{\"op\":\"link-withdraw\",\"id\":\"$TID\"}" "$HURL/api/security" > /dev/null
check "a withdrawn token is refused" sh -c "[ \"\$(curl -sSk -o /dev/null -w '%{http_code}' -H '$L' $HURL/api/link/v1/info)\" = 401 ]"
ip netns del dpwdev 2>/dev/null; ip link del dpwh 2>/dev/null
# back to plain HTTP for the steps that follow
hj -H "$A" "$HURL/api/config" | python3 -c 'import json,sys; c=json.load(sys.stdin); c.pop("tls",None); c.pop("serving",None); c["https"]=False; print(json.dumps(c))' > /tmp/cfg-http.json
hj -X POST -H "$A" --data @/tmp/cfg-http.json "$HURL/api/config" > /dev/null
for _ in $(seq 1 30); do sleep 2; curl -fsS "$URL/version.json" > /dev/null 2>&1 && break; done
check "plain HTTP again" curl -fsS "$URL/version.json"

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
