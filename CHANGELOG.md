# Changes

## Version 35, 14 December 2026

* **Link to ResSec Control.** A link API under `/api/link/v1` for Resilience Guard's security posture product: `GET /info`, `GET /devices`, `GET /findings` with a cursor, `GET /evidence`, `GET` and `POST /quarantine`, and `POST /names`. It answers only over HTTPS, on the dashboard's own port and certificate, and gives no answer at all over plain HTTP. Errors are JSON with 400, 401, 403, 404, 413, 429 or 500.
* **Link tokens** on the Security page, under **Linked systems**: `dpwl_` and 40 random characters, shown once and kept only as their SHA-256, with a name, the scopes `read`, `names`, `evidence` and `quarantine`, an optional end date and an optional list of source addresses or networks. Compared in constant time, limited to 60 requests a minute each, never valid anywhere outside the link API. Making, using for quarantine, refused requests and withdrawing are written to the audit trail with the token's name. With the Pis linked, a token is copied to the other Pi so one token works on both. The block shows the certificate's SHA-256 fingerprint with a copy button, or says that HTTPS comes first.
* **Quarantine by MAC address.** A device is caught on every IPv4 and IPv6 address the Pis know for its MAC address, because Pi-hole matches an address entry before a MAC address entry, and the Pi watch moves the quarantine along when the device gets a new address. **Let out** gives every address back what it had. The dashboard's own Quarantine button works the same way now.
* **Names below a domain in the allow list.** `*.push.apple.com` lets through the name and every name below it, stored as a Pi-hole regex allow entry linked only to the quarantine group and removed on **Let out**. ResSec's allow list is added to the one in the settings, and the quarantine list shows who asked and why, for example by john (ResSec).
* **Names from ResSec** are shown next to the address in the device lists, the quarantine list, canary hits and suspicious traffic, with a managed by ResSec mark and its level. They never change Pi-hole.
* **Findings kept for 35 days** with the same key as the syslog JSON, so a linked system stores each once. Findings are now worked out even when sending them to a SIEM is switched off.
* The Pi watch reads the neighbour tables (ARP and IPv6) on every tick and Pi-hole's DHCP leases, so the device list knows more addresses.
* Fixed: the installer now creates the folder for the SIEM's JSON lines file, which the web service could not create by itself, so that file stayed empty on a real Pi.

## Version 34, 14 December 2026

* **New release signing key.** The previous private key was lost before any release was signed with it, so releases are now signed with a new key, fingerprint `SHA256:43mBndPgU/3X15CVIcLjbdW6zb6eeeQwJjqHNK3bWoI`. A Pi running version 33 or older still trusts the old key, so install this version once by hand with `sudo bash install.sh` on each Pi. The Update dashboard button works again from then on.
* **Security page.** A new admin page that gathers the checks below, with a note on what DNS can and cannot see.
* **Pi watch.** Each Pi checks itself as root every two minutes and alerts on an SSH sign in from a new address, a burst of failed SSH sign ins, a new sudo user or changed sudo rules, an SSH key added to any account, a changed Pi-hole admin or app password or two factor secret, and adlists or upstream DNS servers changed without the dashboard asking. The baseline is kept where only root can change it.
* **Rogue DHCP and IPv6 checks.** Every 30 minutes each Pi asks the DHCP servers what they hand out, with a made up address that never takes a lease, and reads the router's IPv6 DNS advertisements (rdisc6, from ndisc6, is installed for that). Pi-hole's own special domains for Firefox, iCloud Private Relay and designated resolvers are shown and can be switched on.
* **Devices.** A presence sweep over ARP finds devices that stopped asking the Pis, devices that never asked them, and new devices. **Link the Pis** gives them a shared key so they compare what each one sees.
* **Quarantine** of a device through a Pi-hole group of its own, with a short allow list, on every Pi, and back into exactly its old groups. Uninstalling lets every device out.
* **Canary names**, **newly registered domains** (a daily list kept as short fingerprints) and **regular check ins** (beacons, shown only). Every finding carries its MITRE ATT&CK technique.
* **Threat Intelligence blocklists** from HaGeZi and its encrypted DNS list, added or removed on every Pi with one press.
* **Domain reputation** in Lookup from URLhaus, ThreatFox and VirusTotal, with your own free keys.
* **Evidence export** of one device's queries as a zip whose SHA-256 is written into the audit trail.
* **Vulnerability scan** of your own private networks with nmap, after you confirm you own them or have written permission, with an optional CVE lookup through nmap's vulners script.
* **SIEM feeds.** Alerts and findings as well as audit entries, as JSON or CEF over syslog, to Splunk HEC, or to a JSON lines file for a Wazuh or Elastic agent. Wazuh decoder, rules and steps in `contrib/wazuh`. The audit entries sent by syslog now use the same JSON shape as every other event.
* **Technical terms stay in English** in every language of the dashboard and the help, and a test keeps it that way.
* The install test now runs the quarantine, the threat list, canary names, the evidence export and a scan against a real Pi-hole.

## Version 33, 14 December 2026

* Fixed: pressing a task button such as **Install system updates** while not signed in opened the sign in, then the password panel, and gave no sign that the task had started. Sign in now says which task waits, the task starts right after it, and a message at the top confirms it.
* **Greek.** The dashboard and a complete help page in Greek. Every language now has its own help page.
* **The same users on every Pi.** The Users panel compares a fingerprint of the users on every Pi and copies users, passwords, roles and two factor sign in to Pis that differ, such as a new or replaced Pi.
* **Home Assistant over MQTT.** Each Pi appears as a device with its sensors through MQTT discovery, and alerts can arrive on an MQTT topic. No library to install.
* **More alert channels:** Viber, Slack, Microsoft Teams, Discord, Gotify, Pushover, PagerDuty (incidents open and resolve), any webhook, and Home Assistant.
* **Heartbeat** to healthchecks.io or an Uptime Kuma push monitor while DNS answers.
* **Suspicious traffic.** Devices that ask for many random names that do not exist, or send long streams of random names under one domain, are listed and can raise an alert. Known antivirus, mail filter and CDN lookups are left out, and admins can ignore a domain.
* **Central view** of several installations, with read only tokens, certificates pinned on first contact, and an alert when one cannot be reached.
* **Let's Encrypt** certificates for Pis reached under a DNS name of their own, through Cloudflare DNS and certbot, with renewal alerts. The Pis then reach each other by those names.
* **Debian package and signed apt repository.** The package carries exactly the signed installer, and the Update dashboard button uses apt when installed that way. A workflow publishes the repository when a release is published.
* **Accessibility.** WCAG 2.1 and 2.2 level AA: darker text colours in the light theme, labelled date fields, focus rings, a skip link, keyboard folding on phones, chart descriptions, reduced motion, and an axe-core check of the dashboard and every help page in CI.
* A ready Grafana dashboard and Prometheus alert rules in `contrib/`.
* Minimum and recommended hardware in the README and in every help page.

## Version 32, 13 December 2026

* Fixed: **Upgrade Pi-hole** has failed every time since version 16, and allowing or blocking a name failed in version 31, because the time limit around Pi-hole's command could not start it. Both work now. Found by the new install test.
* Fixed: the self check reported no readings on a freshly installed Pi that had only its first reading.
* An install test on every change: GitHub installs Pi-hole 6 and DNS Pair Watch on fresh Ubuntu machines, on x86 and on ARM, and checks readings, the self check, look ups, allow and block, tasks and their safeguards, the audit trail, a second install over the first, a real keepalived failover with Pi-hole stopped and started, and the uninstall. It also runs every Monday against the newest Pi-hole.
* The audit trail no longer grows without end. Past 10 MB it is sealed into a compressed archive whose fingerprint is kept and checked, and the chain carries on in a fresh file. Exports and the report still include the archives. dpw_sec.py verify --full walks every archive line by line.
* /api/health for uptime monitors such as Uptime Kuma: 200 while the Pi answers DNS and has a fresh reading, 503 when not.
* Help: a new section on replacing a Pi after a failure, in every language.
* SECURITY.md says how to report a vulnerability privately, and RELEASING.md how a release is built, tested on real Pis, signed and checked.

## Version 31, 13 December 2026

* Look up a name: every Pi says whether it blocks or answers a name, how long it took, and which of its blocklists, allowlists and own rules hold it, regex rules included, so a difference between the Pis shows at once. Noisy devices has a look up link next to each blocked name.
* Allow or block a name on every Pi from the same panel, or remove that rule again, with Pi-hole's own pihole allow and pihole deny commands. It needs an operator, does not stop DNS and is written to the audit trail.
* An alert when Pi-hole's blocklists were not updated for over a week, which usually means its weekly update fails.
* An optional weekly summary every Monday morning through the alert channels, in which each Pi says how its week went.

## Version 30, 13 December 2026

* More than two Pis and more than one place: up to eight Pis, each at a site such as Home or Office. Pis at the same site cover for each other, and each site may have its own shared address. The cards are grouped by site, the top panel shows who serves each site, and the report counts availability per site. Settings has Add a Pi and Remove this Pi. Two Pi setups work as before.
* The Pis that keep DNS going while a task runs are now taken from the settings on the Pi itself, never from the page. Only the first Pi that still answers reports another Pi as down, so one outage gives one message.
* The maintenance window rolls through each site one Pi after the other, the Pi serving the network last.
* IPv6: Pis and shared addresses may have IPv6 addresses, the dashboard listens on IPv6 and IPv4, and certificates cover IPv6 addresses. Closes #2.
* Optional failover setup: run the installer with DPW_FAILOVER=1 and it installs keepalived and writes its configuration from the settings, with a health check that hands the shared address on when Pi-hole stops answering. It refuses to run when the shared address is already used by another device, never overwrites a keepalived setup it did not write, and the uninstaller puts back what was there. Each card shows the keepalived state. Issue #4 stays open until this is tested on two real Pis.
* A compact view for phones: one line per Pi at the top, card sections that fold and stay as you left them, and the period buttons in one row that scrolls sideways. Closes #14.
* The self check, sudo dnspairwatch-doctor, goes through everything DNS Pair Watch relies on and says what to do about anything wrong.
* Spanish, as the fifth language of the dashboard. The help is rewritten as a full manual in English, German, French, Italian and Spanish, with contents, search and a print layout, and opens in the language chosen on the dashboard. Closes #1.

## Version 29, 13 December 2026

* The dashboard speaks German, French and Italian as well as English. Choose the language at the bottom of the left menu, and each browser remembers its choice. The first time, it follows the browser's own language.
* Every menu, panel, card row, message, warning and confirmation question is translated, and dates, numbers and durations follow the chosen language. Names, domains and addresses that come from the Pis stay as they are.
* The translations live in one list, i18n/strings.py, so a missing text or a fourth language is a single line to add. A text not in the list stays in English rather than breaking anything.
* The help page is still in English.

## Version 28, 13 December 2026

* A Pi-hole button on each card opens that Pi's own Pi-hole web interface, on the port and protocol Pi-hole uses, also in Docker.
* Queries over time: a chart of the queries of both Pis per hour or per day, with the blocked part shown.
* Alerts warn three weeks before an HTTPS certificate runs out, and say whether to renew it or why the automatic renewal fails.

## Version 27, 13 December 2026

* Maintenance window with rolling updates: a configuration backup, then the chosen updates and a restart when needed. The Pi that does not serve the network goes first, the other only when the first came back healthy and answers DNS, otherwise it skips and says why.
* Settings history: every saved change keeps a version, which can be compared with now and restored. Export the settings to a file, or import one on both Pis, with secrets always left on the Pis.
* Alerts also report a maintenance window that failed or was skipped, and one that finished.

## Version 26, 13 December 2026

* A left menu with the name, version and date, both Pis' uptime and whether their lists and nebula-sync are in step, then every function. On a phone it folds into a Menu button.
* Failover drill: pauses keepalived on the Pi that holds the shared address, times the handover and the way back, and always resumes keepalived.
* Monthly availability report, on screen and as a PDF with a fingerprint in the audit trail.
* Each card shows the share of DNS checks answered in the chosen period and the last failover drill.
* Prometheus metrics at /metrics, with an optional token, and syslog of every audit entry to a SIEM.

## Version 25, 13 December 2026

* Optional two factor sign in with Microsoft Authenticator or any app that shows six digit codes. The page shows a QR code drawn on the Pi itself, eight one time recovery codes, and admins can reset it for someone who lost their phone.
* Backups in more than one place: up to six destinations, a NAS share over SMB, another machine over rsync and ssh, cloud storage through rclone including SharePoint and OneDrive, or a folder on a USB disk. Every copy is checked after it arrives, can be encrypted before it leaves the Pi, and the newest copies of each Pi are kept. A Test button per destination, and a row on each card showing where the last copy went.

## Version 24, 13 December 2026

* Alerts to ntfy, Telegram, email and WhatsApp (through CallMeBot) when DNS stops answering on either Pi, the shared address moves, nebula-sync fails, a Pi runs hot or the SSD or SD card shows wear. Each Pi watches itself and the other, sends a back to normal message, reminds while a problem lasts, and keeps a quiet period and an hourly cap. Secrets stay on the Pis.
* Noisy devices: any device that keeps asking for a blocked name, or scans every address by name, with the likely cause and what to do. Click a device to see the names it asks for most.
* The check of both Pis now covers local DNS records too, and shows exactly which entries only one Pi has.
* The nebula-sync error in the top panel shows again.

## Version 23, 13 December 2026

* Named users with the roles viewer, operator and admin replace the shared PIN. Five wrong passwords lock a user for 15 minutes. The old PIN becomes the password of the user admin, who is asked to choose a proper one at the first sign in.
* A hash chained audit trail records every sign in, task, change, certificate, backup download and update with who, when and the result, checks itself for edits and exports as CSV or JSON lines.
* Signed releases: the Update dashboard button installs a release only when its signature matches the release key the Pi already holds.
* HTTPS from each Pi's own certificate authority, limited to your home networks, trusted once per device and renewed automatically.
* A strict Content Security Policy and other security headers, and an option to require sign in before anyone sees the dashboard.
* An automatic test run on GitHub for every change: shell checks, the build, the security module and the web service end to end.

## Version 22, 13 December 2026

* A Sync now button on the Pi that runs nebula-sync copies its settings, lists and local DNS records to the other Pi at once, waits for nebula-sync to confirm the sync and checks that the other Pi still answers DNS.
* A Pi-hole sync row on both cards: when the last sync worked or failed, which Pi sends to which, and the schedule in words. Passwords from the nebula-sync settings are never read out.

## Version 21, 13 December 2026

* The query counts follow the period you pick at the top. Queries, blocked queries, the top blocked domains and the busiest devices are counted live from Pi-hole's own query database on each Pi, refresh every 15 seconds, and roll over to the new number with a short highlight when they change.
* When Pi-hole keeps fewer days than the period you picked, the card says from when the count starts.

## Version 20, 13 December 2026

* The version number and its release date sit beside the title at the top left, so you can see at a glance which version the page you are looking at runs.

## Version 19, 13 December 2026

* Proxy servers: a tick box for every encrypted server dnscrypt-proxy knows, with its answer time from your line and the fastest one marked. Apply changes the list on that Pi, checks that DNS still answers and puts the previous list back if it does not.

## Version 18, 12 December 2026

* SSD details: maker, model, NVMe version, the PCIe link the drive was built for and the link it runs at, each with its top data rate, and the firmware version.
* SD card details: maker and production date, SDHC or SDXC, speed classes with the write speed they promise, and the bus mode the Pi runs the card at.

## Version 17, 12 December 2026

* Boot firmware: the card says when a Pi 4 or Pi 5 has newer boot firmware available, and Update boot firmware installs it during a restart, with the usual safeguards.
* Update containers pulls newer images for every Docker Compose project on that machine, such as nebula-sync or Pi-hole itself, and restarts what changed.
* Update dashboard installs the latest DNS Pair Watch release from GitHub on that Pi. The page checks GitHub for a newer release and says when one is out.
* A Docker containers row lists the containers running on each machine.

## Version 16, 12 December 2026

* A Restart button on each card, with the same safeguards as the other tasks: PIN, the other Pi must answer DNS, one Pi at a time.
* A Terminal button on each card that opens your own terminal with ssh to that Pi. The SSH user is a new setting.
* The board revision and its maker, the memory type and speed, and the boot firmware date in the Hardware section.
* A Peripherals section: USB, PCIe, HAT, displays, cameras, Wi-Fi, Bluetooth and network ports with their details.
* Pi-hole in a Docker container is supported. The installer finds the container by itself. Upgrading Pi-hole is then left to the container image.
* Any Debian or Ubuntu machine works, not only a Raspberry Pi. Readings only a Pi has show that they are not measured there.

## Version 15, 10 December 2026

The first public version, renamed from Pi-hole watch to DNS Pair Watch.

* The addresses of both Pis, the shared failover address, the port and the temperature limits are now settings. The installer asks for them, and a Settings panel on the dashboard changes them on both Pis at once.
* HTTPS, with a certificate each Pi makes for itself, or your own.
* A help page that explains the objectives, every reading, every button and every setting.
* `install.sh --uninstall` removes the dashboard and keeps your history.
* An existing Pi-hole watch installation is moved across with its history, PIN and backups.
* MIT licence.
