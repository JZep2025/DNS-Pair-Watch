#!/bin/bash
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
# Takes a fresh reading when the dashboard asks for one (started by dnspairwatch-refresh.path as root)
rm -f /var/lib/dnspairwatch/spool/refresh.request
/usr/local/bin/dnspairwatch-collect
/usr/bin/python3 /usr/local/bin/dnspairwatch-info
