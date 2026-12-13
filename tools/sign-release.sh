#!/bin/bash
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos. MIT licence.
# Signs install.sh for a release, on the computer that holds the private release key.
#   ./sign-release.sh path/to/install.sh            (key in ~/.ssh/dpw-release)
#   DPW_SIGNING_KEY=/other/path ./sign-release.sh path/to/install.sh
# Attach both install.sh and install.sh.sig to the GitHub release.
set -e
F=${1:?give the path to install.sh}
KEY=${DPW_SIGNING_KEY:-$HOME/.ssh/dpw-release}
[ -f "$KEY" ] || { echo "No private key at $KEY"; exit 1; }
head -n 3 "$F" | grep -q "DNS Pair Watch for Pi-hole, installer version" || { echo "$F is not a DNS Pair Watch installer"; exit 1; }
rm -f "$F.sig"
ssh-keygen -q -Y sign -f "$KEY" -n dpw-release "$F"
AS=$(mktemp)
echo 'dpw-release namespaces="dpw-release" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICSRm37IbHMNzboOloPXCrnoA+6EruNUqrazcMBeDTli' > "$AS"
ssh-keygen -Y verify -f "$AS" -I dpw-release -n dpw-release -s "$F.sig" < "$F"
rm -f "$AS"
echo "Signed $(grep -m1 -oE 'installer version [0-9]+' "$F"). Attach $F and $F.sig to the release."
