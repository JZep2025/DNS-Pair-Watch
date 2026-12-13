# Security policy

DNS Pair Watch runs on the machines that answer DNS for a whole household or office, and its operators can restart them and change what they block. A flaw in it matters, so reports are welcome and are handled before anything else.

## Reporting a vulnerability

Please do not open a public issue for a security problem. Use **Report a vulnerability** on the repository's Security tab, which sends a private advisory to the maintainer only. Include the version (shown at the top left of the dashboard), what an attacker needs to begin with (for example a viewer account, or only access to the home network), what they can do afterwards, and the steps to reproduce it.

You will get a first answer within seven days. A confirmed problem is fixed in a new signed release, and the advisory is published with credit to you, unless you prefer to stay unnamed, once most installations could have updated through the dashboard's own update button.

## Which versions are supported

Only the latest release receives fixes. The dashboard shows when a newer one is out, and installs it after checking its signature.

## What is in scope

* The web service and its sign in, roles, sessions, two factor sign in and lockout
* The request files that pass tasks from the web service to the root services, and everything those services run
* The audit chain and its archives, the private certificate authority and its name constraints, and the release signature check
* The installer, including what it changes in keepalived, systemd and file permissions

Pi-hole, keepalived, nebula-sync, dnscrypt-proxy and the operating system are separate projects. Report flaws in them to those projects. A finding that needs root on the Pi, or physical access to it, is out of scope, because whoever has that already controls DNS.

## How the design limits damage

The web service runs as the unprivileged user `nobody` and cannot run commands. It only drops a request file that a root service checks against a fixed list of tasks. Every task is recorded in an audit trail in which each entry carries the hash of the one before it. Releases are signed with an Ed25519 key held offline by the maintainer, and the update button refuses any file whose signature does not match the public key in `keys/release-signing.pub`.
