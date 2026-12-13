#!/bin/bash
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
# keepalived calls this on every change of state (MASTER, BACKUP or FAULT), which the dashboard then shows.
exec /usr/bin/python3 /usr/local/lib/dnspairwatch/dpw_failover.py notify "$@"
