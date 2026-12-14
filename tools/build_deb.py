#!/usr/bin/env python3
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos. MIT licence.
"""Wraps install.sh into a Debian package, dist/dnspairwatch_<version>_all.deb.

The package carries the installer itself, so what apt installs is byte for byte the signed release.
    python3 tools/build_deb.py [install.sh]"""
import os
import re
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def main(argv):
    inst = argv[1] if len(argv) > 1 else os.path.join(HERE, "install.sh")
    head = open(inst, encoding="utf-8").read(400)
    m = re.search(r"installer version (\d+) \((\d{4}-\d{2}-\d{2})\)", head)
    if not m:
        sys.exit(f"{inst} is not a DNS Pair Watch installer")
    version = m.group(1)
    root = tempfile.mkdtemp()
    try:
        deb = os.path.join(root, "pkg")
        for d in ("DEBIAN", "usr/share/dnspairwatch", "usr/sbin", "usr/share/doc/dnspairwatch"):
            os.makedirs(os.path.join(deb, d))
        shutil.copy(inst, os.path.join(deb, "usr/share/dnspairwatch/install.sh"))
        os.chmod(os.path.join(deb, "usr/share/dnspairwatch/install.sh"), 0o644)
        src = os.path.join(HERE, "packaging", "debian")
        shutil.copy(os.path.join(src, "dnspairwatch-setup"), os.path.join(deb, "usr/sbin/dnspairwatch-setup"))
        os.chmod(os.path.join(deb, "usr/sbin/dnspairwatch-setup"), 0o755)
        for s in ("postinst", "prerm", "postrm"):
            shutil.copy(os.path.join(src, s), os.path.join(deb, "DEBIAN", s))
            os.chmod(os.path.join(deb, "DEBIAN", s), 0o755)
        shutil.copy(os.path.join(HERE, "LICENSE"), os.path.join(deb, "usr/share/doc/dnspairwatch/copyright"))
        size = sum(os.path.getsize(os.path.join(dp, f)) for dp, _, fs in os.walk(deb) for f in fs if "DEBIAN" not in dp) // 1024 + 1
        open(os.path.join(deb, "DEBIAN", "control"), "w").write(f"""Package: dnspairwatch
Version: {version}
Architecture: all
Maintainer: John Zeppos <251149407+JZep2025@users.noreply.github.com>
Installed-Size: {size}
Depends: bash, python3 (>= 3.9), curl, openssl, sqlite3, acl, iproute2, dnsutils | bind9-dnsutils, openssh-client
Suggests: keepalived, certbot, python3-certbot-dns-cloudflare
Section: net
Priority: optional
Homepage: https://github.com/JZep2025/DNS-Pair-Watch
Description: dashboard and failover watch for two or more Pi-hole servers
 DNS Pair Watch shows whether every Pi-hole answers DNS, which one serves the
 network, whether their lists and settings match, and how the hardware holds up.
 It runs updates one Pi at a time, keeps an audit trail, sends alerts and
 backs up the configuration. After installing, run sudo dnspairwatch-setup.
""")
        os.makedirs(os.path.join(HERE, "dist"), exist_ok=True)
        out = os.path.join(HERE, "dist", f"dnspairwatch_{version}_all.deb")
        subprocess.run(["dpkg-deb", "--root-owner-group", "-Zxz", "--build", deb, out], check=True, stdout=subprocess.DEVNULL)
        print(out)
    finally:
        shutil.rmtree(root)


if __name__ == "__main__":
    main(sys.argv)
