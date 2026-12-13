#!/bin/bash
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
# keepalived runs this every 5 seconds. This Pi counts as healthy only while pihole-FTL runs and answers a DNS
# question here, so a Pi whose DNS stopped hands the shared address on even when the Pi itself is still up.
pidof pihole-FTL >/dev/null 2>&1 || exit 1
dig +time=1 +tries=1 @127.0.0.1 pi.hole A 2>/dev/null | grep -qE 'status: (NOERROR|NXDOMAIN)' || exit 1
exit 0
