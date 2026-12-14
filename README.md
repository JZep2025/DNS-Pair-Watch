# DNS Pair Watch for Pi-hole

*A tool to help you fully monitor and manage your dual pi-hole raspberries you may be using from a single web interface.*

A dashboard for people who run **two Pi-hole DNS servers** side by side, a main one and a backup. It runs on both Raspberry Pis and shows them as mirrored cards, so you see at a glance whether both answer, whether they block the same things, how hot they run and whether they need updates.

![DNS Pair Watch in light mode](docs/screenshot-light.png)

> DNS Pair Watch is an independent project. It is not affiliated with, endorsed by or supported by Pi-hole LLC. Pi-hole is a registered trademark of Pi-hole LLC.

## What it shows

* Whether DNS answers on each Pi, with every outage, restart and failover of the last 13 months
* Which Pi currently serves your network when you use a keepalived failover address
* Whether both Pis have the same blocklists, rules, groups and DNS servers, and when nebula-sync last ran
* Temperature, throttling, fan speed, and on a Pi 5 the input voltage, power draw and daily energy
* SD card wear and errors, SSD wear, errors and temperature
* Pi-hole versions and waiting system updates, today's queries, the most blocked domains and the busiest devices
* Which encrypted servers dnscrypt-proxy uses, chosen with tick boxes, with the fastest one from your line marked
* Tests of Quad9, Google and Cloudflare from your line, encrypted and on ordinary port 53, so a line that blocks DNS stands out from a service that is down
* Nightly Teleporter backups of the Pi-hole configuration, ready to download

* SSD and SD card details: maker, type and speed class, the link speed they run at and their top data rate, the SD card's production date and the SSD's firmware
* Board revision and maker, memory type and speed, boot firmware date, and every connected peripheral: USB, PCIe, HAT, displays, cameras, Wi-Fi, Bluetooth and network ports

From the page you can update gravity, upgrade Pi-hole, install system updates, update the boot firmware of a Pi 4 or Pi 5, update Docker containers, update DNS Pair Watch itself from the latest release, restart a Pi and take backups, and a Terminal button opens your own terminal with ssh to that Pi. Every one of these needs a signed in operator or admin, is recorded in a tamper evident audit trail, runs one Pi at a time, and only starts when the other Pi answers DNS, so your network is never left without it.

The full user guide is built in: open **Help** at the top of the dashboard, or read [src/www/help.html](src/www/help.html).

## Looking after the network for you

* **Alerts** to ntfy, Telegram, email, WhatsApp, Viber, Slack, Microsoft Teams, Discord, Gotify, Pushover, PagerDuty, any webhook or Home Assistant, when DNS stops answering on a Pi, the shared address moves, nebula-sync fails, a Pi runs hot, storage shows wear or a device shows suspicious traffic. Each Pi also watches the others, every problem gets a back to normal message, and a quiet period stops floods.
* **Home Assistant over MQTT.** Every Pi appears in Home Assistant by itself, with DNS, the shared address, problems, temperature, queries, updates, suspicious names and the last alert as sensors.
* **Heartbeat** to healthchecks.io or an Uptime Kuma push monitor every two minutes while DNS answers, so a power cut or a dead line is noticed too.
* **Suspicious traffic.** Flags devices that ask for many random names that do not exist, as malware does when it hunts for its control server, long streams of random names under one domain, which is how data leaves through DNS tunnelling, domains registered in the last few weeks, and unusual names asked for on a strict timer. Each finding names its MITRE ATT&CK technique.

## Security checks at the DNS level

DNS Pair Watch is not an EDR or a SIEM: it cannot look inside a device. It catches what DNS and the Pis themselves give away, answers at the DNS level, and hands everything to your SIEM.

* **Pi watch.** Alerts on an SSH sign in from a new address, bursts of failed sign ins, a new sudo user or SSH key, a changed Pi-hole password, and adlists or upstream DNS servers changed behind the dashboard's back.
* **Rogue DHCP and IPv6 checks.** Warns when DHCP or the router's IPv6 advertisements hand out a DNS server that is not one of the Pis, which a router firmware update can do without telling you.
* **Devices.** New devices, devices that stopped asking the Pis (most likely DNS over HTTPS or a hardcoded resolver), and devices that never asked, with the Pis comparing notes through a shared key.
* **Quarantine.** One button puts a device into a Pi-hole group where every name is blocked except a short allow list, on every Pi, and lets it out again into exactly its old groups. A device is caught on every address the Pis know for its MAC address and followed to a new one, and `*.example.com` in the allow list lets through a name and every name below it.
* **Canary names.** Made up names nothing legitimate asks for. Any query for one is an alert.
* **Threat Intelligence blocklists** and the encrypted DNS blocklist from HaGeZi, one press to add or remove on every Pi.
* **Domain reputation** from URLhaus, ThreatFox and VirusTotal in Lookup, with your own free keys.
* **Evidence export.** Every query of one device over up to 31 days, as a zip whose SHA-256 is written into the audit trail.
* **Vulnerability scan** of your own networks with nmap, private ranges only and only after you confirm you own them or have written permission, with optional CVE lookup.
* **Link to ResSec Control.** Resilience Guard's security posture product reads the devices and findings, sends names for the devices, downloads evidence and puts a device in quarantine, through a link API under `/api/link/v1` that answers only over HTTPS and only to a link token. Tokens are made on the Security page with their own scopes, end date and allowed source addresses, kept only as a SHA-256 fingerprint, limited to 60 requests a minute, and every use that changes something is in the audit trail.
* **SIEM feeds.** Every audit entry, alert and finding as JSON or CEF over syslog, to Splunk's HTTP Event Collector, or to a JSON lines file for a Wazuh or Elastic agent. A Wazuh decoder and rules are in `contrib/wazuh`.
* **Central view.** Watch several homes or offices from one dashboard with read only tokens, with an alert when one cannot be reached.
* **The same users on every Pi**, compared by fingerprint, with one button to copy users, passwords and two factor sign in to a new or replaced Pi.
* **Noisy device finder.** Spots a device asking for the same blocked name hundreds of times a day, or scanning every address, names the likely cause in plain words and says what to do. Click any device to see what it asks for.
* **Backups in more than one place.** Each nightly backup also goes to a NAS share, another machine over rsync, cloud storage through rclone (SharePoint, OneDrive, Google Drive, S3 and more) or a USB disk, up to six at once, each copy checked after it arrives and optionally encrypted.
* **Failover drill.** One button pauses keepalived on the Pi that serves the network, times the handover to the other Pi and the way back, and records the result.
* **Monthly availability report** as a PDF: DNS availability of the pair, outages and time to recover, failovers, drills and every maintenance task, with a fingerprint in the audit trail.
* **Prometheus metrics** at `/metrics`, a ready Grafana dashboard and Prometheus alert rules in `contrib/`, `/api/health` for uptime monitors, and **syslog** of every audit entry to a SIEM such as Wazuh or Splunk.
* **Maintenance window with rolling updates.** Pick a day and time. The Pi that does not serve the network updates first, the other follows only when the first came back healthy.
* **Settings as files.** Every change keeps a version you can compare and restore, and the settings export to a file and import on another pair, secrets left out.
* **Drift check.** Compares blocklists, allow and deny rules, groups, local DNS records and DNS servers on both Pis, and lists exactly what only one of them has.

## What you need

* Two or more machines with Pi-hole 6, up to eight, on Raspberry Pi OS, Debian or Ubuntu with systemd and Python 3.9 or newer. One works too, but then nothing covers for it.
* Pi-hole installed directly or in a Docker container, which the installer finds by itself.
* A fixed address for each Pi on your network.
* Optional, and shown when present: keepalived, nebula-sync, dnscrypt-proxy, an NVMe SSD and a fan.

### Hardware

| Part | Minimum | Recommended |
|---|---|---|
| Board | Raspberry Pi 3 B or Zero 2 W, or any 64 bit machine with Debian or Ubuntu | Raspberry Pi 4 with 2 GB or more, or Raspberry Pi 5 |
| Memory | 1 GB | 2 GB, and 4 GB for an office network or a Central view of many installations |
| Storage | an 8 GB SD card with 4 GB free | an NVMe or USB SSD, or a high endurance A2 SD card of 32 GB |
| Network | Wi-Fi | wired Ethernet |
| Power | the official power supply | the official power supply, each Pi on its own socket, and a small UPS for the router and one Pi |

DNS Pair Watch itself uses about 30 MB of memory, a few seconds of processor time every two minutes, and well under 300 MB of disk a year. Pi-hole on its own asks for 512 MB of memory and 2 GB of free space. The heaviest part is the suspicious traffic check, which reads a day of queries every ten minutes: with 200,000 queries a day it took about 4 seconds on a small x86 machine, so prefer a Pi 4 or Pi 5 for a busy network.

## Installing

Run this on **each** Pi, with the same answers and the same admin password on both:

```bash
curl -fsSL https://github.com/JZep2025/DNS-Pair-Watch/releases/latest/download/install.sh -o install.sh
curl -fsSL https://github.com/JZep2025/DNS-Pair-Watch/releases/latest/download/install.sh.sig -o install.sh.sig
echo 'dpw-release namespaces="dpw-release" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHd05FG0/NP9ELBqe5Dh+iasHjUNvSbMQCBj3oT2/SjN' > allowed_signers
ssh-keygen -Y verify -f allowed_signers -I dpw-release -n dpw-release -s install.sh.sig < install.sh
sudo DPW_PASSWORD='a-strong-password' bash install.sh
```

The `ssh-keygen` line checks that the installer was signed with the DNS Pair Watch release key and must answer `Good "dpw-release" signature`. The key fingerprint is `SHA256:43mBndPgU/3X15CVIcLjbdW6zb6eeeQwJjqHNK3bWoI`.

The installer asks for the names and addresses of both Pis and for the shared failover address, if you have one. When it finishes it prints the address of the dashboard, normally `http://<address of the Pi>:8099`.

Everything can also be given up front, which suits scripts:

```bash
sudo DPW_PASSWORD='a-strong-password' \
     DPW_PI1_NAME='pi-hole'   DPW_PI1_ROLE='Master' DPW_PI1_IP='192.168.1.10' \
     DPW_PI2_NAME='pi-backup' DPW_PI2_ROLE='Backup' DPW_PI2_IP='192.168.1.11' \
     DPW_SHARED_IP='192.168.1.12' bash install.sh
```

| Option | Meaning |
|---|---|
| `DPW_ADMIN` | User name of the first admin, `admin` by default |
| `DPW_PASSWORD` | Password of that admin, at least 8 characters. The first install asks for one when it is left out |
| `DPW_PIN` | The shared PIN of versions up to 22, still accepted as the admin password |
| `DPW_PI1_NAME`, `DPW_PI1_ROLE`, `DPW_PI1_IP` | Name, short role and address of the first Pi |
| `DPW_PI2_NAME`, `DPW_PI2_ROLE`, `DPW_PI2_IP` | The same for the second Pi |
| `DPW_SHARED_IP` | The keepalived failover address, or `-` for none |
| `DPW_PORT` | Port of the dashboard, 8099 by default |
| `DPW_HTTPS=1` | Serve the dashboard over HTTPS |
| `DPW_CERT`, `DPW_KEY` | Your own certificate and key for HTTPS |
| `DPW_LOG2RAM=1` | Keep the system logs in memory to spare an SD card |
| `DPW_PIHOLE_CONTAINER` | The Docker container Pi-hole runs in, if the installer should not find it by itself |

Running the installer again updates the dashboard and keeps your settings, users, audit trail, history and backups. To remove it, run `sudo bash install.sh --uninstall`. Your history stays in `/var/lib/dnspairwatch` until you delete it.

### From the apt repository

```bash
curl -fsSL https://raw.githubusercontent.com/JZep2025/DNS-Pair-Watch/apt/dnspairwatch-archive-keyring.gpg | sudo tee /usr/share/keyrings/dnspairwatch.gpg > /dev/null
echo "deb [signed-by=/usr/share/keyrings/dnspairwatch.gpg] https://raw.githubusercontent.com/JZep2025/DNS-Pair-Watch/apt ./" | sudo tee /etc/apt/sources.list.d/dnspairwatch.list
sudo apt update && sudo apt install dnspairwatch
sudo dnspairwatch-setup
```

The package carries exactly the installer the release key signed, and updates then come with `sudo apt upgrade`. The repository key's fingerprint is `6E89 E5BE F971 7272 274E  D12A 4296 8A32 D87F 2F7C`.

## Settings

Everything that differs from one home to the next is a setting, changed from the **Settings** panel on the dashboard and saved to both Pis at once: names and addresses of the Pis, the shared address, the temperature limits, the port and HTTPS.

![The Settings panel](docs/settings.png)

## Languages

The dashboard and its help are in English, German, French, Italian, Spanish and Greek, and every language has a help page of its own. The language switch sits at the bottom of the left menu and each browser remembers its own choice, so one person can read it in German while another reads it in Italian. Dates, numbers and durations follow the language, and the Help link opens the manual in the same language.

## More Pis, more places, and failover

Up to eight Pis can be watched together, each at a site such as Home or Office. Pis at the same site cover for each other during maintenance, and each site may have its own shared address. Pis and shared addresses may use IPv6. Run the installer with `DPW_FAILOVER=1` to have it set up keepalived for the shared address, with a health check on Pi-hole itself. It never touches a keepalived setup it did not write.

## Look up, allow and block a name

**Look up a name** asks every Pi at once whether it blocks a name and which list or rule holds it. Operators can allow or block the name on every Pi from there, with Pi-hole's own commands, and every change is in the audit trail.

## Self check

`sudo dnspairwatch-doctor` checks everything DNS Pair Watch relies on, on this Pi and towards the others, and says what to do about anything wrong. Run it after installing and after every update.

For an uptime monitor such as Uptime Kuma, `/api/health` answers 200 while the Pi answers DNS and has a fresh reading, and 503 when not.

## How it is tested

Every change runs the unit tests, and a second workflow installs Pi-hole 6 and DNS Pair Watch for real on fresh Ubuntu machines, on x86 and on ARM like a Raspberry Pi. It checks the readings, the self check, look ups, Pi-hole's own allow and deny commands, tasks and their safeguards, the audit trail, an install over an existing one, a real keepalived failover with Pi-hole stopped and started again, and the uninstall. It runs again every Monday, so a new Pi-hole release that changes something DNS Pair Watch relies on shows up within a week. Releases are additionally tried on a real pair of Raspberry Pis before they are signed, see [RELEASING.md](RELEASING.md). Security problems are reported privately, see [SECURITY.md](SECURITY.md).

## Security

DNS Pair Watch is built for a private home network.

* **Never forward its port on your router.** To see it away from home, use a private network link such as Tailscale with a subnet route, or a WireGuard VPN.
* **Named users with roles.** Viewers see the dashboard, operators also run tasks, admins also change settings and users and read the audit trail. Passwords are stored as salted PBKDF2 hashes, five wrong attempts lock a user for 15 minutes, and sessions travel as a header, never as a cookie. Settings can require sign in before anyone sees the dashboard.
* **Optional two factor sign in** with Microsoft Authenticator or any app that shows six digit codes, with one time recovery codes.
* **Tamper evident audit trail.** Every sign in, task, change and download is recorded with who, when, from where and the result. Each entry carries the hash of the one before, so an edited, removed or inserted entry is detected. Past 10 MB it is sealed into compressed archives whose fingerprints are checked too, so it never fills the card. Export it as CSV or JSON lines.
* **Signed releases.** The Update dashboard button installs only a release signed with the release key the Pi already holds.
* **Link tokens open the link API and nothing else**, and a signed in session never opens the link API. The link API is never served over plain HTTP, and the Security page shows the certificate's SHA-256 fingerprint for the linked system to pin.
* **Web hardening.** A strict Content Security Policy lets only the page's own script run and only talk to your Pis and GitHub. The page cannot be framed, and no referrer leaves it.
* The web server runs as the unprivileged user `nobody`. Tasks that need administrator rights are run by separate system services, which only accept a fixed list of tasks.
* **Let's Encrypt** for Pis reached under a name of your own, proven through Cloudflare DNS so no port is opened, and renewed by certbot.
* **Accessible.** The dashboard and help aim at WCAG 2.1 and 2.2 level AA and are checked with axe-core on every change, in light and dark and in every language.
* **HTTPS from a private certificate authority.** Switch HTTPS on in Settings and each Pi creates its own authority, limited by name constraints to your home networks and its own names, so a stolen authority cannot fake other websites. Trust each Pi's authority once on each device and the browser never warns again. The Pi renews its certificate by itself.
* Nothing is sent to the author or any other service. The Pis create outside traffic only for a test lookup every 2 minutes, the tests of three public DNS services every 5 minutes, the daily list of newly registered domains when that check is on, the integrations you switch on, and the updates you start. Your browser asks GitHub whether a newer release exists.

## Opening it as an app

Browsers do not let a page install itself, so this takes one step. In Safari on a Mac choose **File › Add to Dock**. In Chrome choose **Cast, save and share › Create shortcut** and tick **Open as window**. On an iPhone choose **Share › Add to Home Screen**. The dashboard then opens in its own window with its own icon. The help page lists the steps for every browser.

## Building from source

`install.sh` is generated. Change the files in `src/`, then run:

```bash
python3 build.py
```

| Folder | Contents |
|---|---|
| `src/bin` | The sampler, the details collector, the web server and the task runners |
| `src/systemd` | The web service and the services that carry out the tasks |
| `src/www` | The dashboard, the help page and the icons |
| `i18n` | The German, French, Italian (`strings.py`), Spanish (`es.py`) and Greek (`el.py`) texts of the dashboard, turned into `src/www/i18n.js` by the build |
| `help` | The manual in six languages (`en.md`, `de.md`, `fr.md`, `it.md`, `es.md`, `el.md`), turned into the help pages by the build |

## Contributing

Bug reports, ideas and pull requests are welcome. Please read [CONTRIBUTING.md](CONTRIBUTING.md) first.

## Support the project

DNS Pair Watch is free. If it saves you time and you would like to support further work on it, you can do so here:

[![Buy me a coffee](https://img.shields.io/badge/Buy%20me%20a%20coffee-jzeppos-FFDD00?logo=buymeacoffee&logoColor=black)](https://buymeacoffee.com/jzeppos)

[buymeacoffee.com/jzeppos](https://buymeacoffee.com/jzeppos)

<a href="https://buymeacoffee.com/jzeppos"><img src="docs/buymeacoffee-qr.png" alt="QR code for buymeacoffee.com/jzeppos" width="160"></a>

Please consider supporting [Pi-hole](https://pi-hole.net/donate/) as well. Without it there would be nothing to watch.

## Licence

Copyright © 2026 John Zeppos. Released under the [MIT licence](LICENSE). You may use, copy, change and share it, also commercially, as long as the copyright notice and the licence stay with it. It comes without any warranty.

DNS Pair Watch was written with AI assistance under the design and direction of John Zeppos.
