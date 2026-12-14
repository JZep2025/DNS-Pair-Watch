#!/bin/bash
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
# certbot runs this after every new Let's Encrypt certificate for this Pi, the first one and every renewal:
# the certificate and its key go where the dashboard reads them, owned by the user it runs as, then it restarts.
set -e
L=${RENEWED_LINEAGE:-/etc/letsencrypt/live/dnspairwatch}
T=/var/lib/dnspairwatch/tls
install -d -m 700 -o nobody -g nogroup "$T"
install -m 600 -o nobody -g nogroup "$L/fullchain.pem" "$T/cert.pem.new"
install -m 600 -o nobody -g nogroup "$L/privkey.pem" "$T/key.pem.new"
mv -f "$T/cert.pem.new" "$T/cert.pem"
mv -f "$T/key.pem.new" "$T/key.pem"
python3 /usr/local/lib/dnspairwatch/dpw_sec.py audit cert.acme ok system "Let's Encrypt certificate put in place" || true
systemctl restart dnspairwatch-web || true
