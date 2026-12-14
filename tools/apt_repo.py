#!/usr/bin/env python3
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos. MIT licence.
"""Builds a flat apt repository in a folder from the .deb files in it, and signs it with gpg.

    python3 tools/apt_repo.py <folder> <gpg key id>

apt then reads it with:
    deb [signed-by=/usr/share/keyrings/dnspairwatch.gpg] https://raw.githubusercontent.com/JZep2025/DNS-Pair-Watch/apt ./"""
import gzip
import hashlib
import os
import subprocess
import sys
import time


def control(deb):
    out = subprocess.run(["dpkg-deb", "-f", deb], capture_output=True, text=True, check=True).stdout
    return out.rstrip("\n")


def digests(path):
    data = open(path, "rb").read()
    return len(data), hashlib.md5(data).hexdigest(), hashlib.sha256(data).hexdigest()


def main(folder, key):
    debs = sorted(f for f in os.listdir(folder) if f.endswith(".deb"))
    if not debs:
        sys.exit("no .deb files in " + folder)
    stanzas = []
    for f in debs:
        size, md5, sha = digests(os.path.join(folder, f))
        stanzas.append(control(os.path.join(folder, f)) + f"\nFilename: ./{f}\nSize: {size}\nMD5sum: {md5}\nSHA256: {sha}\n")
    packages = "\n".join(stanzas)
    open(os.path.join(folder, "Packages"), "w").write(packages)
    with open(os.path.join(folder, "Packages.gz"), "wb") as raw, gzip.GzipFile(fileobj=raw, mode="wb", mtime=0) as z:
        z.write(packages.encode())
    lines = ["Origin: DNS Pair Watch", "Label: DNS Pair Watch", "Suite: stable", "Codename: stable", "Architectures: all",
             "Date: " + time.strftime("%a, %d %b %Y %H:%M:%S UTC", time.gmtime()), "Description: DNS Pair Watch for Pi-hole"]
    for algo, name in (("md5", "MD5Sum"), ("sha256", "SHA256")):
        lines.append(name + ":")
        for f in ("Packages", "Packages.gz"):
            data = open(os.path.join(folder, f), "rb").read()
            lines.append(f" {getattr(hashlib, algo)(data).hexdigest()} {len(data)} {f}")
    open(os.path.join(folder, "Release"), "w").write("\n".join(lines) + "\n")
    for args in (["--clearsign", "-o", "InRelease"], ["-abs", "-o", "Release.gpg"]):
        if os.path.exists(os.path.join(folder, args[-1])):
            os.remove(os.path.join(folder, args[-1]))
        subprocess.run(["gpg", "--batch", "--yes", "--local-user", key, "--digest-algo", "SHA256"] + args + ["Release"], cwd=folder, check=True)
    print(f"{len(debs)} package(s) in {folder}, signed with {key}")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(sys.argv[1], sys.argv[2])
