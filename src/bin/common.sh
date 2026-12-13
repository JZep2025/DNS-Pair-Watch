# shellcheck shell=bash
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
# Shared by the root scripts: reaches Pi-hole whether it is installed directly or runs in a Docker container.
# The container name lives in local.json, which only the installer writes (root owned, never editable from the page).
DPW_DIR=/var/lib/dnspairwatch
PH_CONTAINER=$(python3 -c 'import json, re, sys
try:
    v = json.load(open(sys.argv[1])).get("pihole_container") or ""
    print(v if re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,62}", v) else "")
except Exception:
    pass' "$DPW_DIR/local.json" 2>/dev/null)
ph() { if [ -n "$PH_CONTAINER" ]; then docker exec "$PH_CONTAINER" pihole "$@"; else pihole "$@"; fi; }
# timeout runs programs, not shell functions, so a time limit on a Pi-hole command goes through this
pht() { local t=$1; shift; if [ -n "$PH_CONTAINER" ]; then timeout "$t" docker exec "$PH_CONTAINER" pihole "$@"; else timeout "$t" pihole "$@"; fi; }
ftl() { if [ -n "$PH_CONTAINER" ]; then docker exec "$PH_CONTAINER" pihole-FTL "$@"; else pihole-FTL "$@"; fi; }
