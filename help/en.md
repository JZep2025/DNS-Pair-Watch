# Help, DNS Pair Watch

@ Getting started

## What DNS Pair Watch is {#what}

DNS Pair Watch is a dashboard for people who run Pi-hole on more than one machine so that DNS keeps working when one of them fails. Most people run a pair, a main Pi and a backup, at home. Some run three or more, or Pis at several places such as a home and an office. DNS Pair Watch runs on every one of them and shows them side by side, so you see at a glance whether each one answers, whether they all block the same things, how hot they run and whether they need updates.

It also does the routine work for you, one Pi at a time and only while another Pi answers DNS: updating blocklists, upgrading Pi-hole, installing system updates, restarting, making backups and copying them elsewhere. And it gives you the evidence that your DNS is resilient: a failover drill that measures the handover, a monthly availability report, and an audit trail that shows who did what.

It is an independent project. It is not made, endorsed or supported by Pi-hole LLC, and it works alongside Pi-hole without changing how Pi-hole works.

### How it works

Every Pi runs its own copy, and every copy only measures itself. The page you open asks every Pi for its readings and puts them together. That is why you can open the dashboard from any Pi, or from the shared address, and still see all of them.

| Part | What it does |
|---|---|
| Sampler | Every 2 minutes records temperature, a test lookup, throttling, waiting updates, fan, power and whether the Pi holds the shared address. |
| Details | Every 5 minutes records the hardware, versions, DNS servers, blocklists, storage health, keepalived and nebula-sync, and tests three public DNS services (Quad9, Google and Cloudflare). |
| Web server | Serves the page and the history on port 8099, over IPv4 and IPv6. It runs as the unprivileged user `nobody`. |
| Task runners | Small system services that carry out the tasks you start from the page, after the web server has checked that you may. |
| Nightly backup | A Teleporter backup of Pi-hole's configuration at 03:30, kept on the Pi and copied to the destinations you choose. |

The web server never runs anything as administrator. It leaves a request in a folder, and a system service started for that one purpose picks it up. The part that faces the network stays as small and as powerless as possible.

## What you need {#need}

- Two or more machines running Pi-hole version 6, up to eight. One machine works as well, but then nothing can cover for it.
- Raspberry Pi OS, Debian or Ubuntu in a version that still gets updates, with systemd and Python 3.9 or newer. Pi-hole also runs on systems such as Fedora or Alpine, which DNS Pair Watch does not support.
- Pi-hole installed directly or in a Docker container. The installer finds the container, or you name it with `DPW_PIHOLE_CONTAINER`.
- A fixed address for every Pi, IPv4 or IPv6.
- Optional extras the dashboard shows when it finds them: a shared address with keepalived, nebula-sync to copy settings between the Pis, dnscrypt-proxy for encrypted DNS, an NVMe SSD and a fan. A row for something you do not have shows a dash.

### Hardware

| Part | Minimum | Recommended |
|---|---|---|
| Board | Raspberry Pi 3 B or Zero 2 W, or any 64 bit machine with Debian or Ubuntu | Raspberry Pi 4 with 2 GB or more, or Raspberry Pi 5 |
| Memory | 1 GB | 2 GB, and 4 GB for an office network or a Central view of many installations |
| Storage | an 8 GB SD card with 4 GB free | an NVMe or USB SSD, or a high endurance A2 SD card of 32 GB |
| Network | Wi-Fi | wired Ethernet |
| Power | the official power supply | the official power supply, each Pi on its own socket, and a small UPS for the router and one Pi |

DNS Pair Watch itself is light: its web service uses about 30 MB of memory, a reading takes a few seconds of processor time every two minutes, and history, backups and the audit trail stay well under 300 MB in a year. Pi-hole asks for 512 MB of memory and 2 GB of free space on its own. The heaviest part is the check for suspicious traffic, which reads a day of queries every ten minutes. With 200,000 queries a day it took about 4 seconds on a small x86 machine, so expect it to take several times longer on a Pi 3 and prefer a Pi 4 or Pi 5 for a busy network.

Some readings exist only on some hardware. A Pi 5 measures its input voltage and power draw, a Pi 4 cannot. SD cards have no temperature sensor.

## Installing {#install}

Copy `install.sh` to each Pi and run it there. It asks for the addresses of the first two Pis and the shared address. Give the same answers and the same admin password on every Pi.

```
sudo DPW_PASSWORD='a-strong-password' bash install.sh
```

You can answer everything up front, which suits a script or a second run:

```
sudo DPW_PASSWORD='a-strong-password' \
     DPW_PI1_NAME='pi-hole' DPW_PI1_ROLE='Master' DPW_PI1_IP='192.168.1.10' \
     DPW_PI2_NAME='pi-backup' DPW_PI2_ROLE='Backup' DPW_PI2_IP='192.168.1.11' \
     DPW_SHARED_IP='192.168.1.12' bash install.sh
```

| Option | Meaning |
|---|---|
| `DPW_ADMIN` | The user name of the first admin, admin unless you choose another. |
| `DPW_PASSWORD` | That admin's password, at least 8 characters. Without it, the first install asks for one. |
| `DPW_PI1_*`, `DPW_PI2_*` | Name, role and address of the first and second Pi. Add further Pis later in Settings. |
| `DPW_SHARED_IP` | The shared address of the first site, or leave it out if you do not use one. |
| `DPW_PORT` | The port, 8099 unless you choose another. |
| `DPW_HTTPS=1` | Starts with HTTPS switched on. |
| `DPW_CERT`, `DPW_KEY` | Your own certificate and key, used instead of one the Pi makes. |
| `DPW_FAILOVER=1` | Also sets up failover with keepalived, see [Failover with keepalived](#failover). |
| `DPW_FAILOVER_REPLACE=1` | Replaces a keepalived setup you made yourself. A copy of it is kept. |
| `DPW_LOG2RAM=1` | Keeps the system logs in memory to spare an SD card. Needs a restart afterwards. |
| `DPW_PIHOLE_CONTAINER` | The Docker container Pi-hole runs in, when the installer should not look for it. |
| `DPW_PIN` | The shared PIN of version 22 and earlier, still accepted as the admin password. |

When the installer finishes, it prints the address of the dashboard, for example `http://192.168.1.10:8099`. Running it again keeps your settings, users, audit trail, history and backups.

### More than two Pis, and more than one place

Install DNS Pair Watch on every Pi with the same admin password. Then open **Settings**, press **Add a Pi** for each further Pi, give it its address and its site, and save to every Pi. Sign out and in again so you are signed in on the new Pis too, and save once more so they get the same settings.

A site is a place whose Pis serve the same devices, usually one home or one office. Pis at the same site cover for each other: a task that interrupts DNS on one of them only starts while another Pi of that site answers. Each site may have its own shared address.

### Installing from the apt repository

DNS Pair Watch is also a Debian package in a signed apt repository. Updates then arrive with your normal system updates, and apt checks the signature of every package.

```
curl -fsSL https://raw.githubusercontent.com/JZep2025/DNS-Pair-Watch/apt/dnspairwatch-archive-keyring.gpg | sudo tee /usr/share/keyrings/dnspairwatch.gpg > /dev/null
echo "deb [signed-by=/usr/share/keyrings/dnspairwatch.gpg] https://raw.githubusercontent.com/JZep2025/DNS-Pair-Watch/apt ./" | sudo tee /etc/apt/sources.list.d/dnspairwatch.list
sudo apt update && sudo apt install dnspairwatch
sudo dnspairwatch-setup
```

`dnspairwatch-setup` asks the same questions as `install.sh` and takes the same options. A Pi that already runs DNS Pair Watch is updated in place when the package arrives. The repository carries exactly the installer the release key signed, so both ways install the same thing. `sudo apt remove dnspairwatch` removes it and keeps your history, `sudo apt purge dnspairwatch` deletes that too.

## First steps after installing {#first}

1. Open the dashboard and press **Sign in** in the menu on the left. After an update from version 22 or earlier, sign in as admin with your old PIN and choose a password.
2. Open **Settings**, check the names, roles, addresses and sites, and save to every Pi.
3. Under **My account**, switch on two factor sign in.
4. If you use HTTPS, trust each Pi's certificate authority once on each device, see [HTTPS](#https).
5. Under **Alerts**, set up at least one channel and send a test.
6. Under **Backups**, add a destination that is not the Pi's own disk.
7. On each Pi, run the self check: `sudo dnspairwatch-doctor`. It should end with nothing broken.

@ Everyday use

## Reading the dashboard {#read}

### The menu on the left

At the top: the name, the version and its date, then every Pi with its uptime, whether their lists are in step and when nebula-sync last ran. Below that, the functions, the language and the colour theme. On a phone the menu folds into the **Menu** button.

### The top panel

**Serving the network** shows, for each site, which Pi holds the shared address. It warns when several Pis claim it or when none does. **Settings on every Pi** compares the blocklists, allow and deny rules, groups, local DNS records and DNS servers of all Pis. When they differ, **show what** lists every entry that only some Pis have. **Sync tool** shows when nebula-sync last copied the settings.

### The cards

Every Pi has a card, and all cards show the same rows in the same order, so you can read across. With more than one site, the cards are grouped under the name of their site. The dot next to the name is green when DNS answers, red when it does not and grey when the Pi cannot be reached or has sent nothing for 5 minutes.

| Section | What you see |
|---|---|
| Status | DNS answering, and the share of checks answered in the period § The last failover drill and the state of keepalived § Lookup time, uptime and the last reading |
| Updates | Pi-hole versions and waiting upgrades § nebula-sync, system packages and Docker containers § The maintenance window, the last task and the task buttons |
| Temperatures, Power and cooling | Processor and SSD temperature, throttling § Fan, input voltage and power draw on a Pi 5, energy used |
| Network, DNS servers | Ethernet link and power source § Where Pi-hole sends its questions § dnscrypt-proxy with each encrypted server, its answer time and the fastest one |
| Blocklists, Queries | Blocked domains and the last gravity update § Queries and the share blocked in the period, counted live every 15 seconds § Most blocked domains and busiest devices |
| Storage health, Backups | SD card writes and errors, SSD wear and errors § The last configuration backup, where it was copied, download and back up now |
| Hardware, Peripherals | Model, board, processor, memory, firmware, storage and operating system § USB and PCIe devices, HAT, displays, cameras, Wi-Fi, Bluetooth and network ports |

### On a phone

On a narrow screen the page starts with one line per Pi: the dot, whether DNS answers, the temperature and whether updates wait. Tap a line to jump to its card. The sections of the cards are folded under their titles, tap a title to open or close it. The page remembers which sections you opened. The period buttons sit in one row that scrolls sideways.

### Charts

Choose a period at the top, from 6 hours to a year, or pick your own dates. Periods longer than 8 days show hourly averages, and the highest value in each legend is still the true peak. Move the pointer over a chart to read exact values.

- **Queries over time** shows the queries of all Pis together per hour, or per day for longer periods, with the blocked part.
- **Temperature** shows every Pi with the warning and alarm lines.
- **DNS answering** shows a green, red or grey strip per Pi. Grey means no data, usually because the Pi was off or restarting.
- **Lookup time** shows, for each Pi, how long it takes to resolve a name it has never seen.
- **Public DNS services** shows Quad9, Google and Cloudflare tested from your line, encrypted and on ordinary port 53. Red marks along the bottom are tests without an answer. When encrypted tests answer and port 53 tests fail, something on your line blocks ordinary DNS.

### Noisy devices, events and the tab icon

**Noisy devices in this period** lists any device that asks for the same blocked name hundreds of times a day, and any device that looks up every address of your network by name, as a network scanner does. Each line says what usually causes it and what to do. Click a device to see the names it asked for most.

The table at the bottom lists outages, gaps, restarts and failovers in the period. The browser tab shows a dot per Pi in the colours of the cards, and its title counts the Pis that need attention.

## Tasks and their safeguards {#tasks}

Every task that can interrupt DNS starts only when another Pi of the same site answers DNS, and only one task runs at a time on a site. The covering Pis are taken from the settings on the Pi itself, so a web page cannot point the check elsewhere. Operators and admins may start tasks, viewers may not.

| Button | What happens | Safeguards |
|---|---|---|
| Refresh | A fresh reading of that Pi. | No sign in needed § At most once every 15 seconds |
| Update gravity now | Downloads the blocklists again. DNS keeps working. | Not within 5 minutes of the last update § Not while another task runs |
| Upgrade Pi-hole | Runs `pihole -up`. DNS on that Pi stops for a minute or two. | Another Pi of the site answers DNS § Checks DNS again afterwards |
| Check for updates | Refreshes the package lists, installs nothing. | Same checks |
| Install system updates | A full system upgrade that keeps your configuration files. | Another Pi of the site answers DNS § Says when a restart is needed |
| Update boot firmware | On a Pi 4 or Pi 5, writes newer boot firmware during a restart. Shown only when an update exists. | Another Pi of the site answers DNS § Do not cut the power during that restart |
| Update containers | Pulls newer images for every Docker Compose container and restarts the changed ones. | Another Pi of the site answers DNS § Checks DNS again afterwards |
| Sync now | On the Pi that runs nebula-sync, copies settings, lists and local DNS records to the other Pis at once. | Waits for nebula-sync to report success § Checks that every other Pi of the site answers afterwards |
| Failover drill | On the Pi that holds the shared address, times the handover, see [Proving resilience](#proof). | keepalived is always resumed |
| Update dashboard | Installs the latest DNS Pair Watch release from GitHub, keeping everything you set. | Installs only a release signed with the release key § DNS is not affected |
| Proxy servers, Apply | Chooses which encrypted servers dnscrypt-proxy may use. | Puts the previous list back if DNS does not answer afterwards |
| Restart | Restarts the Pi. It is off the network for about a minute. | Another Pi of the site answers DNS |
| Back up now, Download | Makes a Teleporter backup, or downloads one of the last 14. | Backups stay readable only by the dashboard |

Update one Pi, wait until its card says done, and only then update the next. The page refuses a second task while one runs. A Pi that is alone at its site can still make backups and update the dashboard, but tasks that interrupt DNS wait until it has a partner. The **Pi-hole** button in each card opens that Pi's own Pi-hole web interface. **Terminal** opens your computer's own terminal with `ssh` to that Pi, using the SSH user from Settings.

If you are not signed in when you press a task button, Sign in opens and says which task is waiting. The task starts as soon as you are signed in, and a message at the top of the page confirms that it started.

## Looking up, allowing and blocking a name {#lookup}

Under **Look up a name**, type a name such as example.com and press **Look up**. Every Pi then answers for itself: whether it blocks the name or answers it, how long that took, and which of its blocklists, allowlists and own rules hold the name, regex rules included. A difference between the Pis shows at once, for example when only one of them has a rule.

An operator or admin sees buttons under the answer. **Allow on every Pi** and **Block on every Pi** add the name with Pi-hole's own commands, `pihole allow` and `pihole deny`, on every Pi. When a Pi already has such a rule, a button removes it again on every Pi. Pi-hole reloads its lists without stopping DNS, so this works on a Pi that is alone at its site too, and every change is in the audit trail. In **Noisy devices**, **look up** next to a blocked name fills in the name for you.

## Suspicious traffic {#threats}

Below the noisy devices, **Suspicious traffic in this period** lists devices whose DNS questions look like one of four patterns.

- **Machine generated names.** Malware that searches for its control server tries many random looking names a day, most of which do not exist. A device is listed when it asked for at least ten such names in a day and most of them came back as not existing.
- **Possible DNS tunnelling.** Data can leave a network hidden in DNS questions, as a stream of long, random and ever different names under one domain, often asking for TXT records. A device is listed when it sent many such names under one domain.
- **Newly Registered Domain.** A domain registered in the last few weeks. See [Security](#security).
- **Regular check in.** The same unusual name asked for on a strict timer. Only shown, never alerted on.

Antivirus products, mail filters, content delivery networks and reverse lookups do similar things on purpose and are left out. A finding is worth a look, not a verdict: open the device to see everything it asked for, and look the name up. When you know a domain is harmless, an admin presses **Ignore** and every Pi leaves it out from then on. **watch again** undoes that.

An alert can be sent when a device shows suspicious traffic, once per device and pattern a month. In Home Assistant the number of findings of the last day is a sensor.

Each finding shows its MITRE ATT&CK technique. **Quarantine** next to a finding puts that device in quarantine on every Pi.

## Language and colours {#language}

The dashboard and this help are in English, German, French, Italian, Spanish and Greek, and every language has a help page of its own. Choose the language at the bottom of the menu, and each browser remembers its choice. The first time, the page follows your browser's language. Dates, numbers and durations follow the language. Names, domains and addresses that come from the Pis stay as they are. Light, Dark or System sets the colours.

@ Administration

## Settings {#settings}

Open **Settings** in the menu. Saving needs an admin. Each Pi keeps its own copy of the settings, so save to every Pi.

| Setting | What it is for |
|---|---|
| Name | How the Pi is called on its card and in the charts. |
| Role | A short label such as Master or Backup, used in legends, buttons and the events table. |
| Address | The fixed IPv4 or IPv6 address of the Pi. IPv6 addresses are written as usual, for example `fd00::10`. |
| DNS name | Only for a Let's Encrypt certificate: a full name such as pihole.example.org, see [HTTPS](#https). |
| SSH user | The user for the Terminal button, for example `pi`. |
| Site | The place the Pi belongs to. Pis at the same site cover for each other. |
| Shared address | One per site: the keepalived address your router hands out as DNS server, which moves to another Pi of the site when one fails. Leave it empty if you do not use one. |
| Warning and alarm temperature | From the warning temperature readings show in red. The alarm is a line on the chart and the level for alerts. A Pi slows itself down at 80 °C. |
| Port and HTTPS | Where the dashboard listens and whether it encrypts. Changing them restarts the dashboard and the page moves to the new address. |
| Everyone must sign in | Hides the dashboard from anyone who is not signed in. |

**Add a Pi** adds a Pi, up to eight, and **Remove this Pi** removes one. A new site name gets its own shared address field at once.

## Users, roles and two factor sign in {#users}

Everyone who changes anything signs in with their own name, so the audit trail shows who did what. **Sign in** signs you in on every Pi for 12 hours. The session is kept in this browser and sent with each request, never as a cookie, so another website cannot act in your name.

| Role | May |
|---|---|
| viewer | See the dashboard |
| operator | Everything a viewer may § Run tasks, restart a Pi, sync, take and download backups |
| admin | Everything an operator may § Change settings and certificates § Manage users and alerts, backups, maintenance and integrations § Read and export the audit trail |

An admin manages users under **Users**. Every change is saved on every Pi. There is always at least one admin, and nobody can remove themselves. Passwords need at least 8 characters and are stored only as salted PBKDF2 hashes. Five wrong passwords lock that user for 15 minutes, and ten from one address lock that address. An admin can lift a lock under **Users**.

### Two factor sign in

Under **My account** anyone can add a code from an authenticator app to their password: Microsoft Authenticator, Google Authenticator, 1Password and any app that shows six digit codes. Press **Set up two factor sign in**, then in Microsoft Authenticator choose **Add account**, **Other account** and scan the code, or choose **Enter code manually** and type the key. Type the code the app shows to switch it on.

The page then shows eight recovery codes, once. Keep them safe: each one signs you in once in place of a code if you lose your phone. A code from the app is accepted once and for about a minute, so the clocks of the Pis must be right. An admin can switch two factor sign in off for someone under **Users**.

### Forgotten password or locked out

On the Pi, set a new admin password and lift every lock, then do the same on the other Pis:

```
sudo DPW_PASSWORD='a-new-password' python3 /usr/local/lib/dnspairwatch/dpw_sec.py set-user admin admin
sudo python3 /usr/local/lib/dnspairwatch/dpw_sec.py unlock
sudo python3 /usr/local/lib/dnspairwatch/dpw_sec.py mfa-off admin
```

### The same users on every Pi

Every change to a user is sent to every Pi you are signed in on. The **Users** panel also compares a fingerprint of the users, passwords, roles and two factor settings of every Pi. When they differ, for example after a new or replaced Pi was installed with its own admin password, the panel says so and offers **Copy the users of** the first Pi **to every other Pi**. Sign in on the new Pi first with the password given at its installation, then press it. The copy includes the password hashes and two factor secrets, so everyone signs in everywhere as before. Users that existed only on the other Pi are removed there and signed out. The copy is refused if it would leave a Pi without an admin or take your own admin role away.

## Alerts {#alerts}

An admin sets alerts under **Alerts** and saves them to every Pi. Each Pi checks once a minute whether DNS answers on itself and on every other Pi, whether it runs hotter than the alarm line, whether the shared address moved to it, whether nebula-sync failed, whether its storage reports wear or errors, whether a maintenance window failed and whether a certificate runs out within three weeks. Because each Pi watches the others, an alert still comes when a Pi is down completely, and only one Pi sends it: the first one in the list that still answers.

A problem gets one message, a reminder every few hours while it lasts, and a back to normal message when it ends. A quiet period and an hourly cap stop a bad hour from flooding your phone. **Send a test** checks the channels you saved.

Two further options: an alert when Pi-hole's blocklists were not updated for over a week, which usually means its weekly update fails, and a summary every Monday morning in which each Pi says how its week went: DNS answered, queries and the share blocked, the warmest moment, waiting updates, its last backup, its audit trail and whether the other Pis answer.

The Security checks add their own alerts, each with its own switch: something changes on a Pi itself, DHCP or the router hands out another DNS server, a new device starts using the Pis, a device stops asking the Pis, a canary name is asked for, a newly registered domain is used (off by default) and a vulnerability scan finished. See [Security](#security).

| Channel | How to set it up |
|---|---|
| ntfy | Install the ntfy app and subscribe to a topic that is hard to guess § Enter the same topic here, the server stays https://ntfy.sh unless you run your own |
| Telegram | Talk to @BotFather, send /newbot and copy the token § Send any message to your bot, open https://api.telegram.org/bot<token>/getUpdates and copy the chat id |
| Email | Any mailbox that allows SMTP, for example smtp.office365.com, port 587 with STARTTLS § Many providers need an app password |
| WhatsApp | Uses CallMeBot, a free gateway for personal use § Add +34 644 66 32 62 to your contacts and send it: I allow callmebot to send me messages § Enter the API key it answers with and your number with the country code |

Tokens, passwords and keys stay on the Pis and show as stars on the page. Every alert sent, and every failure to send one, is in the audit trail.

### More channels

| Channel | How to set it up |
|---|---|
| Viber | Viber's bot API needs a bot of your own, which Viber approves on request § Viber charges a monthly fee for bots made since February 2024 § Enter the bot's token and your Viber user id, which the bot receives when you first message it |
| Slack | In Slack, create an app with Incoming Webhooks for the channel § Paste the webhook address, which starts with https://hooks.slack.com |
| Microsoft Teams | In the channel, open Workflows and add the template Post to a channel when a webhook request is received § Paste the address it gives you § The alert arrives as a card |
| Discord | Channel settings, Integrations, Webhooks, New Webhook § Paste its address |
| Gotify | Make an application on your Gotify server § Enter the server address and the application token |
| Pushover | Enter your user key and the token of an application you made at pushover.net |
| PagerDuty | Add an Events API v2 integration to a service § Enter its integration key § A problem opens an incident and its back to normal message resolves the same incident |
| Webhook | Anything that takes a JSON POST, such as n8n, Node-RED or your own script § The message carries the title, the text, whether it is urgent, the kind of problem and the time § A bearer token can be added |
| Home Assistant | Sends each alert over MQTT as well, see [Home Assistant and other systems](#integrations) |

## Home Assistant and other systems {#integrations}

An admin sets these under **Integrations** and saves them to every Pi.

### Home Assistant over MQTT

Fill in the broker, usually the Mosquitto add-on of Home Assistant, with its user and password, and press **Test the broker**. Every Pi then appears in Home Assistant by itself as a device, through MQTT discovery, with these sensors: DNS answering, holds the shared address, problem (with the current problems as attributes), processor temperature, DNS answer time, queries and blocked today, blocked share, system updates waiting, up since, suspicious names today and the last alert. Each Pi reports every two minutes, and its sensors become unavailable ten minutes after it stops, which is how a Pi that died shows up there.

Tick **Send alerts over MQTT too** under **Alerts**, and each alert also arrives on the topic `dnspairwatch/<Pi>/alert` as JSON, ready for an automation, for example to flash a light or speak on a speaker.

### Heartbeat

A Pi that lost its power or its line cannot send an alert. **Heartbeat** covers that: every two minutes, while DNS answers, each Pi calls an address you give it, for example a check at healthchecks.io or a push monitor in Uptime Kuma. When the calls stop, that service warns you. Give each Pi its own check, so you know which one stopped.

### Uptime monitors, Prometheus and Grafana

`/api/health` on each Pi answers 200 while the Pi answers DNS and its last reading is fresh, and 503 otherwise, with no sign in needed. `/metrics` gives the readings in Prometheus format. The repository holds a ready dashboard for Grafana, `contrib/grafana-dashboard.json`, and alert rules for Prometheus, `contrib/prometheus-rules.yml`. Syslog to a SIEM is described under [The audit trail](#audit).

### Alerts and findings to a SIEM

Syslog under **Integrations** sends every audit entry. Tick **Send every alert and finding too** and alerts, back to normal messages and findings follow, each as one JSON object with the kind, a severity from 0 to 10, the text and its MITRE ATT&CK techniques. Choose the format JSON or CEF, which ArcSight, QRadar and Microsoft Sentinel read. Splunk takes the same events from its HTTP Event Collector (HEC): give its address and token and press **Send a test event**. For a Wazuh or Elastic agent installed on the Pis, tick the JSON lines file, which goes to `/var/lib/dnspairwatch/events/events.jsonl` and is rotated at 10 MB. The repository holds a Wazuh decoder, rules and the steps in `contrib/wazuh`.

### Domain reputation

With a free abuse.ch Auth-Key (from auth.abuse.ch) or a free VirusTotal API key, **Check its reputation** under a looked up name asks URLhaus, ThreatFox and VirusTotal what they know about it. Only the name you look up is sent.

## Backups in more than one place {#backups}

Each Pi keeps its last 14 configuration backups on its own disk. That copy dies with the disk, so an admin can add up to six destinations under **Backups**. Every backup, the nightly one and **Back up now**, is copied to each destination that is on, and every copy is checked after it arrives. **Test** sends a small file, checks it and removes it. Each destination keeps the newest copies of each Pi, 30 unless you choose otherwise, so all Pis can share one folder.

| Destination | How to set it up |
|---|---|
| NAS share (SMB) | Make a shared folder on the NAS and a user that may write to it § Enter the NAS address, share, folder, user and password |
| Another machine (rsync over ssh) | Save the destination once, then open Backups again: it shows each Pi's own key § Add that line to `~/.ssh/authorized_keys` of the user on that machine, then press Test |
| Cloud (rclone) | On the Pi: `sudo apt install rclone`, then `sudo rclone config` and create a remote § For SharePoint or OneDrive choose onedrive, answer No to auto config, run `rclone authorize "onedrive"` on your computer and paste the result back § Google Drive, Dropbox, S3, Backblaze and many more work the same way |
| A folder on this Pi | A USB stick or second disk under /mnt or /media § Protects against a damaged file, not against losing the Pi |

Tick **Encrypt before it leaves the Pi** for any destination you do not fully control. The copy is then encrypted with AES 256 and your passphrase, and only that passphrase opens it:

```
openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -in backup.zip.enc -out backup.zip
```

Keep the passphrase somewhere other than the Pis.

## Maintenance window {#maint}

Under **Maintenance** an admin picks a day and a time, and which updates run then: system updates, Pi-hole, Docker containers, boot firmware and DNS Pair Watch itself. Each run starts with a configuration backup and ends with a restart when the updates need one.

At each site the Pis go one after the other. The Pis that do not serve the network go first, the one holding the shared address last. Each next Pi starts after the wait you set, 45 minutes by default, and only when every Pi before it finished in good health and answers DNS. Otherwise it skips this window and an alert says why. A failed step stops that Pi's run. Sites do not wait for each other. Each card shows how its last window went, and every step is in the audit trail.

## Settings history {#history}

Every saved change in Settings, Alerts, Backups, Maintenance and Integrations keeps a version, the last 60 on each Pi. Under **Settings history** you see who changed what and when, compare any version with now, and restore it. Restoring first keeps the current settings as a version, so you can always go back. **Export the settings** downloads them as a file, and **Import a file** applies such a file to every Pi, which is also the quickest way to set up new Pis the same way. Passwords, tokens and keys never leave the Pis: an exported file has stars instead, and a restore or import keeps the ones set now. Users are not part of it.

## Central view {#central}

The **Central view** shows several installations side by side, for example the homes of your family or the offices you look after, each with its Pis, whether they answer DNS, their problems, queries a day and version.

1. On each installation you want to watch, sign in as admin, open **Integrations** and press **Make a token for a central view**. Copy the address and the token it shows. The token only reads a summary and can do nothing else.
2. On your own installation, open **Central view**, press **Add an installation**, give it a name, the address and the token, and press **Save on this Pi**.
3. Press **Ask them now** to see them at once. From then on this Pi asks each one every two minutes.

This Pi asks, not your browser, so the page works from anywhere you can reach your own dashboard. The first time it reaches an installation over HTTPS it remembers that installation's certificate, and it refuses to send the token to a machine that shows a different one later. After you change certificates there on purpose, press **Forget its certificate**. Reach installations elsewhere through a VPN such as WireGuard or Tailscale, never by opening a port to the internet. An alert can be sent when an installation cannot be reached or one of its Pis stops answering DNS.

@ Resilience and evidence

## Failover with keepalived {#failover}

With a shared address, your router hands out one DNS address, and keepalived moves it to another Pi when the one holding it fails. DNS Pair Watch can set this up for you. Run the installer with `DPW_FAILOVER=1` on every Pi of the site:

```
sudo DPW_FAILOVER=1 DPW_PASSWORD='...' bash install.sh
```

It installs keepalived and writes `/etc/keepalived/keepalived.conf` from the settings. The first Pi of the site in the settings is the main one. The others are backups in the order they are listed. The Pis talk to each other directly, without multicast. Every few seconds keepalived runs a health check that only counts a Pi as healthy while `pihole-FTL` runs and answers a DNS question, so a Pi whose DNS stopped hands the address on even when the Pi itself is still up. The main Pi takes the address back 60 seconds after it is healthy again, so it does not flap.

> Safety comes first, because a mistake takes DNS down for the whole house. The setup refuses to run when the shared address already answers on the network and it is not one of your Pis. It never overwrites a keepalived configuration it did not write, unless you set `DPW_FAILOVER_REPLACE=1`, and then it keeps a copy next to it. Test it on your Pis, then run a failover drill.

The **keepalived** row on each card shows whether the Pi holds the shared address, stands by or is in fault, and whether keepalived was set up by DNS Pair Watch or by you. `install.sh --uninstall` removes a configuration it wrote and puts back the one you had before, and leaves alone a setup it did not create. To see what the setup would do without changing anything:

```
sudo python3 /usr/local/lib/dnspairwatch/dpw_failover.py check
```

DHCP failover is not part of it. nebula-sync copies the Pi-hole settings between the Pis.

## Proving resilience {#proof}

### Failover drill

On the Pi that holds the shared address, **Failover drill** pauses keepalived there and times how long another Pi takes to answer DNS on the shared address. It waits five seconds to confirm DNS stays up, resumes keepalived and times the way back. keepalived is always resumed, whatever happens. The card shows the last drill. Run it once a month: it turns "it should fail over" into a measured result.

### Availability report

Under **Report** an admin picks a month and sees, or downloads as a PDF, the DNS availability, every outage with its duration, the mean time to recover, every move of a shared address, every failover drill and every maintenance task and change from all audit trails. A site counts as up in a 2 minute slot when at least one of its Pis answered its DNS check. With several sites, the service counts as up only when every site that reported was up, and the report also shows each site. A SHA-256 fingerprint of the figures is written to the audit trail when the PDF is made, so a copy can be checked later. Every Pi must be reachable, and you signed in on each, for a complete report.

### Monitoring and SIEM

Each Pi serves Prometheus metrics at `/metrics`: DNS up, lookup time, temperature, the shared address, queries in the last 24 hours, backups, nebula-sync and whether the audit trail is intact. Under **Integrations** an admin makes a metrics token, which Prometheus sends as a Bearer token. There every audit entry can also go by syslog (RFC 5424, UDP or TCP) to Wazuh, Splunk, Graylog or another SIEM, which also keeps a copy of the audit trail away from the Pis.

For an uptime monitor such as Uptime Kuma, `/api/health` answers 200 while the Pi answers DNS and its last reading is under ten minutes old, and 503 otherwise. It needs no sign in and tells nothing else.

## The audit trail {#audit}

Each Pi records every sign in, failed sign in and lock, every task with who asked for it and how it ended, every change of settings, users and certificates, every backup download and every update. Each entry carries the hash of the one before it, so changing, removing or inserting an entry breaks the chain from that point. **Audit trail** shows the newest entries with the result of that check, and exports the whole record as CSV or JSON lines. Keep regular exports elsewhere: someone with full rights on a Pi could rewrite its chain, but not the copies you already hold.

When the trail on a Pi passes 10 MB, it is compressed into a sealed archive beside it and the chain carries on in a fresh file. The fingerprint of every archive and the last link of the chain are kept in `anchor.json`, so the check notices an archive that was changed or removed. Exports and the PDF report still read the archives, and `sudo python3 /usr/local/lib/dnspairwatch/dpw_sec.py verify --full` walks every archive line by line as well.

@ Security

## Security {#security}

An admin opens **Security** in the sidebar. The Pis see every name a device asks for and what happens on the Pis themselves. That is not an EDR or a SIEM: nothing here can look inside a laptop or a phone. It catches what DNS gives away, answers at the DNS level, and hands everything to your SIEM if you have one. Every finding names its MITRE ATT&CK technique, so a SIEM files it under the right heading.

### Pi watch

Every two minutes each Pi checks itself as root and keeps what it knew last time where only root can change it. An alert comes when:

- someone signs in over SSH from an address this Pi has not seen before, or there are many failed SSH sign ins in ten minutes (ten by default),
- a user is added to the sudo groups, the sudo rules change, or an SSH key is added to any account,
- Pi-hole's admin password, app password or two factor secret changes,
- Pi-hole's adlists or upstream DNS servers change without the dashboard asking for it. A change made from the dashboard is recorded but not alerted. A change copied by nebula-sync shows on the backup too.

The first run only learns what is there, so installing never raises alerts.

### Network

Every 30 minutes each Pi asks the DHCP servers on the network what they would hand out, with a made up address that never takes a lease, and reads which DNS servers the router advertises for IPv6. An alert comes when DHCP hands out a DNS server that is not one of the Pis, when a second DHCP server answers, or when IPv6 router advertisements name another DNS server. Router firmware updates are known to reset this without telling you, and the whole house then skips Pi-hole. Addresses that are fine, such as the IPv6 addresses of the Pis, go into the settings.

The same table shows Pi-hole's own protections against devices that quietly switch to another resolver: Firefox's canary domain, iCloud Private Relay and designated resolvers. **Switch on** sets one that is off on every Pi.

### Devices

Each Pi looks every 30 minutes which devices are present on its local networks, through ARP, so a device that never uses the Pis shows too. Three lists follow:

- **Stopped asking the Pis**: a device present for hours that used to ask the Pis and has asked none of them for 12 hours (the setting). It most likely uses another DNS server or DNS over HTTPS now. A TV in standby can show here too, so **Ignore** it once you know.
- **New devices**: a MAC address Pi-hole has not seen before starts asking questions.
- **Present but never asked the Pis**: often a switch, an access point or a printer. A phone or laptop here uses another DNS server.

Press **Link the Pis** once. The Pis then share a key that only they know and compare devices with each other, so a device that asks only one Pi does not look quiet on the other. The detection can only ever be partial, because the Pis never see traffic that goes around them.

### Quarantine

**Quarantine**, next to a device in these lists, next to a suspicious finding, or for any address you type, puts the device into a Pi-hole group of its own on every Pi. Every name it asks for is then blocked, except a short allow list in the settings, for example the update server of your antivirus. **Let out** puts it back into exactly the groups it was in before. Quarantine stops a device finding its servers by name. It does not stop a device that uses addresses directly or another DNS server, so pull its plug or block it on the router too when it matters. The Pis, the shared address and the router cannot be put in quarantine, and uninstalling lets every device out first.

An allow entry that starts with `*.`, such as `*.push.apple.com`, lets through the name and every name below it. A device put in quarantine is caught on every address the Pis know for its MAC address, and stays caught when it gets a new address, because each Pi checks every two minutes.

### Threat Intelligence blocklists

One press adds a maintained list to every Pi and updates gravity. HaGeZi's Threat Intelligence Feeds gather abuse.ch, phishing, scam and malware feeds into one list: mini suits a Pi 3 or Zero 2 W, medium is the usual choice, full needs a Pi 4 or 5. Pick one, they include each other. The list of encrypted DNS servers (DoH, DoT, DoQ) stops devices going around Pi-hole with their own encrypted DNS. Pi-hole keeps answering while gravity is rebuilt.

### Canary names

Make up two or three names that sound worth a look to an intruder, such as `backup-nas.home` or `vpn-admin.home`, and add them in the settings. Nothing legitimate ever asks for them, so any query for one of them, or a name under it, raises an alert at once with the device that asked. It costs nothing and almost never gives a false alarm.

### Newly Registered Domains and regular check ins

Under **Suspicious traffic** two more patterns show. A device that uses a domain registered in the last few weeks (14 days by default), from a public list renewed every day, is listed, because phishing and malware live mostly on fresh domains. That alert is off by default. A device that asks for the same unusual name at very regular intervals is shown as a **Regular check in**, the way malware checks in with its server. Updaters and clocks do the same, so it is only ever shown, never alerted on.

### Evidence export

Choose a device and up to 31 days and press **Download the evidence**. The zip holds every query of that device from the Pi holding the page, a manifest and their SHA-256 fingerprint. The same fingerprint goes into the audit trail, whose hash chain shows later that the export was not changed. Other addresses of the same device (the same MAC address) are included.

### Vulnerability scan

For your own networks only. Give the networks to scan, or leave them empty for the networks the Pi sits on, choose how many ports, and tick the box that you own these networks and every device on them, or have the owner's written permission. In an office, get that permission in writing first. Scanning networks or devices you do not own or manage is against the law in many countries. The scan uses nmap, installs it the first time, and is limited to private ranges, nothing wider than a /20 and 4096 addresses at a time, at a gentle pace. It lists open ports that are risky on a home or office network, such as Telnet, SMB, RDP, VNC, an open Docker API or a device that answers DNS itself. With the CVE box ticked, nmap's vulners script also looks up known vulnerabilities of the versions found, which sends product names and versions to vulners.com.

## Linking ResSec Control {#ressec}

ResSec Control, Resilience Guard's security posture product, can read what the Pis see and act on it through the link API. It reads the devices and the findings, sends names for the devices, downloads the evidence export of one device, and puts a device in quarantine or lets it out. The link API answers only over HTTPS, on the dashboard's own port and certificate, and only to a link token. A link token opens nothing else on the Pi, and a signed in user cannot use the link API.

1. Switch on HTTPS under **Settings**, see [HTTPS](#https). Without it the link API does not answer at all.
2. In **Security**, under **Linked systems**, give the token a name such as `ResSec on NAS`, keep the four scopes ticked, and enter the address of the NAS that runs ResSec Control, for example `192.168.2.10`, so the token works from that address only. An end date is optional.
3. Press **Make the token** and copy it. It is shown only this once, and the Pi keeps only its fingerprint. If it is lost, withdraw it and make a new one.
4. Give ResSec Control the address of the Pi, the token and the certificate fingerprint shown next to the Pi's name. ResSec compares that fingerprint with the certificate it reads and sends nothing if they differ.
5. With the Pis linked, press **Copy to** next to the token, so the same token works on the other Pi too.

What each scope allows:

- `read`: the devices with their state, the findings and alerts, and the devices in quarantine.
- `names`: send the names, owners and protection levels ResSec keeps for the devices. The Pis show the name next to the address with a **managed by ResSec** mark and never change Pi-hole because of it.
- `evidence`: download the evidence export of one device for up to 31 days, the same zip as **Download the evidence**. The audit trail names the token.
- `quarantine`: put a device in quarantine and let it out. ResSec's allow list is added to the one in the settings, and the quarantine list shows who asked and why, for example by john (ResSec).

**Withdraw** stops a token at once. Every token made, every quarantine through a token, every refused request and every withdrawal goes into the audit trail with the token's name. A token may make 60 requests a minute.

## HTTPS and the private certificate authority {#https}

Without HTTPS the dashboard and your password travel unencrypted across your network. That is acceptable on a private network you trust, and HTTPS is better as soon as other people or guest devices share it.

Tick **Use HTTPS** in Settings and save to every Pi. Each Pi then creates its own small certificate authority and signs a certificate for its own addresses and its site's shared address. The authority may only vouch for addresses on your home networks and for that Pi's own names, so even someone who stole it could not fake any other website. The Pi renews its certificate a month before it runs out, and devices that trust the authority accept the new one without a warning.

### Trusting each Pi once

Open each Pi once over HTTPS and accept the warning. Then in Settings, use **Download the certificate authority** for each Pi, and trust that file on every device. Check that the SHA-256 fingerprint shown matches the one your device shows.

| Device | Steps |
|---|---|
| Mac | Double click the file, Keychain Access adds it § Double click DNS Pair Watch CA, open Trust, set When using this certificate to Always Trust § Quit the browser and open the dashboard again |
| iPhone or iPad | Open the link in Safari and allow the download § Settings, General, VPN and Device Management, install the profile § Settings, General, About, Certificate Trust Settings, switch on full trust |
| Windows | Double click the file, Install Certificate, Current User § Place it in Trusted Root Certification Authorities § Restart the browser |

After you change a Pi's address, press **Make new certificates**. An address on the same home network keeps the same authority. A certificate only names addresses its authority may vouch for. To cover IPv6 addresses with an authority made before version 30, remove `/var/lib/dnspairwatch/tls/ca.pem` and `ca.key` on that Pi, press **Make new certificates** and trust the new authority once more.

To use your own certificate, install it with `DPW_CERT` and `DPW_KEY`. A Pi that cannot load its certificate falls back to plain HTTP, so you can always reach it.

### Let's Encrypt for a name of your own

When you reach the dashboard under a name of your own, such as pihole.example.org, a certificate from Let's Encrypt is trusted by every browser with nothing to install. DNS Pair Watch gets it through a DNS record, so no port has to be opened to the internet. The name's zone must be at Cloudflare.

1. In Cloudflare, make an API token with the permission to edit DNS of that zone.
2. In **Settings**, give each Pi its **DNS name**, switch on **Use HTTPS** and save to every Pi.
3. Under **Let's Encrypt**, enter the token and, if you like, an email address for expiry notices, tick the Subscriber Agreement after reading it, and press **Get Let's Encrypt certificates**. Try the test service first if you want to check the setup without using up Let's Encrypt's limits.

Each Pi installs certbot if needed, proves its name and restarts its dashboard. Open it under its name from then on. certbot renews the certificate by itself, and an alert comes when a renewal fails. The Pis reach each other by those names too and check the certificates like any website.

## Signed releases {#signed}

Every release carries a signature, `install.sh.sig`, made with the DNS Pair Watch release key. Each Pi keeps the public half of that key, and **Update dashboard** and the maintenance window install a download only when its signature matches. To check a downloaded installer by hand:

```
echo 'dpw-release namespaces="dpw-release" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHd05FG0/NP9ELBqe5Dh+iasHjUNvSbMQCBj3oT2/SjN' > allowed_signers
ssh-keygen -Y verify -f allowed_signers -I dpw-release -n dpw-release -s install.sh.sig < install.sh
```

It must answer Good "dpw-release" signature. The key fingerprint is `SHA256:43mBndPgU/3X15CVIcLjbdW6zb6eeeQwJjqHNK3bWoI`.

## Seeing it away from home {#remote}

Never open the dashboard's port on your router to the internet. Use a private network link instead. Tailscale works well: install it on one Pi, advertise your home network as a subnet route, approve it, and install Tailscale on your laptop or phone. A WireGuard VPN on your router does the same. Pis at different sites need such a link between them too, so that they can see and watch each other.

To open the dashboard as an app: in Safari on a Mac **File**, **Add to Dock**, in Chrome **Cast, save and share**, **Create shortcut**, **Open as window**, in Edge **Apps**, **Install this site as an app**, and on an iPhone **Share**, **Add to Home Screen**.

## Your data {#data}

- Everything stays on your Pis, in `/var/lib/dnspairwatch`. Nothing is sent to the author or any other service, apart from what you switch on yourself: alerts, backup copies elsewhere, syslog, MQTT, the heartbeat and the Central view.
- Readings are kept for about 13 months, under 20 MB per Pi.
- Query counts are read from Pi-hole's own database without changing it. The web service may read that one file, Pi-hole's blocklists for the lookups, and nothing else of Pi-hole.
- The only traffic the Pis create outside your network is a test lookup every 2 minutes and the tests of three public DNS services every 5 minutes. They contact GitHub only when you update the dashboard.
- Your browser asks GitHub once per page load whether a newer release exists, with no information about you or your Pis.
- With the Security checks on, each Pi downloads the list of newly registered domains from GitHub once a day, about 60 MB for 14 days, and keeps only short fingerprints of it. The DHCP check and the presence sweep stay on your own network. Domain reputation and the CVE lookup of the scan send a name, or product names and versions, only when you use them.

@ Reference

## The self check {#doctor}

On any Pi, run:

```
sudo dnspairwatch-doctor
```

It goes through everything DNS Pair Watch relies on and says for each check ok, WARN or FAIL, with what to do. It checks the settings and whether this Pi is in them, Pi-hole and local DNS, the dashboard's services, that the dashboard answers on IPv4 and IPv6, the readings and details, access to the query database, the clock, the certificate, the release key, the admins and the audit trail, disk space, every other Pi's DNS and version, keepalived, nebula-sync and the backup copies. It changes nothing. `--json` gives the same for a script, and the exit code is 1 when something is broken. Run it after installing, after an update and whenever something looks wrong.

## Troubleshooting {#trouble}

### A card says it cannot reach a Pi

Check that the Pi is on and its address in Settings is right. Over HTTPS, open the link on the card and accept the certificate. On the Pi, `sudo dnspairwatch-doctor` shows what is wrong.

### A task says no other Pi at this site answers

Tasks that interrupt DNS need another Pi of the same site that answers DNS. Check that the other Pi is up and that both have the same site in Settings.

### The Pis show different settings or versions

Run the same installer on every Pi, then save the settings to every Pi from one page.

### Readings are old or missing

`sudo /usr/local/bin/dnspairwatch-collect` takes a reading by hand and shows any error.

### Two factor codes are refused

The Pi's clock is probably wrong. `timedatectl` shows it, and `sudo timedatectl set-ntp true` switches on time synchronisation.

### Chrome does not open the dashboard

Type the address in full with `https://`. With HTTPS on, the Pis no longer answer plain HTTP.

### An IPv6 address does not open

Write it in square brackets in the browser, for example `http://[fd00::10]:8099`. A link local address, starting with fe80, cannot be used.

## Updating and removing {#update}

To update, press **Update dashboard** on each card when a new version is out, or run the new `install.sh` on each Pi, one after the other. Everything you set stays. To remove it, run `sudo bash install.sh --uninstall`. It removes the services and programs, and a keepalived setup it created. Your history and backups stay in `/var/lib/dnspairwatch` until you delete that folder.

When DNS Pair Watch came from the apt repository, **Update dashboard** updates it through apt, and so does your usual `sudo apt upgrade`.

## Replacing a Pi {#replace}

When a Pi dies or its SD card or SSD fails, the other Pis of its site keep answering DNS and the dashboard shows it as down. To put a replacement in its place:

1. Install Raspberry Pi OS on the new hardware and give it the old Pi's address, with a reservation in the router or a fixed address. If it gets a new address, change it in **Settings** on the other Pis afterwards.
2. Install Pi-hole. If nebula-sync runs on the main Pi, it brings the lists, rules and settings across at its next run. Otherwise restore the latest Teleporter backup, which is in `/var/lib/dnspairwatch/backups` on the other Pis and in every place listed under **Backups**.
3. Run the installer with the same answers and the same admin password as on the other Pis. Then sign in, open **Users** and press **Copy the users of** another Pi **to every other Pi**, so the new Pi gets the users, passwords and two factor sign in of the others.
4. If HTTPS is on, the new Pi has made a new certificate authority. Trust it on your devices, see [HTTPS](#https), and on each other Pi run `sudo rm /var/lib/dnspairwatch/conf/peer_ca*.pem` so they learn the new one at their next reading.
5. If DNS Pair Watch set up keepalived, run the installer with `DPW_FAILOVER=1` so the new Pi takes its old place in the order.
6. Run `sudo dnspairwatch-doctor` on every Pi of the site, then the **Failover drill**.

The old Pi's history goes with its card unless you kept a copy of `/var/lib/dnspairwatch`. Its audit trail goes the same way unless it was sent to a SIEM by syslog, which is a good reason to switch syslog on.

## Accessibility {#a11y}

The dashboard and this help aim at WCAG 2.1 and 2.2 level AA, the level European public bodies are asked for. Every change is checked automatically with axe-core, in light and dark and in every language, and the check fails on any finding. Text has enough contrast in both themes, every field has a label, a visible ring shows where the keyboard is, a link at the very top skips to the dashboard, the folding sections on a phone work with the keyboard and a screen reader, the language of the page follows your choice, and movement stops when your system asks for reduced motion. Charts carry a short description, and their values are written out in the legend.

An automatic check does not find everything. If something stands in your way, please open an issue on GitHub and say what you used, for example VoiceOver on an iPhone.

## Command reference {#commands}

| Command | What it does |
|---|---|
| `sudo dnspairwatch-doctor` | The self check |
| `sudo bash install.sh` | Installs or updates |
| `sudo bash install.sh --uninstall` | Removes DNS Pair Watch |
| `sudo /usr/local/bin/dnspairwatch-collect` | Takes a reading now |
| `sudo python3 /usr/local/lib/dnspairwatch/dpw_failover.py check` | Shows what the failover setup would do |
| `sudo python3 /usr/local/lib/dnspairwatch/dpw_sec.py verify --full` | Checks the whole audit trail, archives included |
| `sudo python3 /usr/local/lib/dnspairwatch/dpw_sec.py unlock` | Lifts every sign in lock |
| `systemctl status dnspairwatch-web` | Shows whether the dashboard runs |
| `sudo python3 /usr/local/lib/dnspairwatch/dpw_guard.py tick` | Runs the Pi watch and the network checks now |
| `sudo python3 /usr/local/lib/dnspairwatch/dpw_guard.py nrd force` | Downloads the list of newly registered domains now |

## Glossary {#glossary}

| Word | Meaning |
|---|---|
| Site | A place whose Pis serve the same devices and cover for each other. |
| Shared address | The address the router hands out as DNS server, held by one Pi of the site at a time. |
| keepalived | The program that moves the shared address between the Pis. |
| Failover | The move of the shared address to another Pi when the one holding it fails. |
| nebula-sync | A separate tool that copies Pi-hole settings from one Pi to the others. |
| Gravity | Pi-hole's database of blocked domains, rebuilt from the blocklists. |
| Teleporter | Pi-hole's own backup of its configuration. |
| Audit trail | The record of everything done on a Pi, each entry tied to the one before it. |
| Canary name | A name nothing legitimate asks for, so any query for it shows someone looking around. |
| Quarantine | A Pi-hole group where a device gets every name blocked except a short allow list. |
| Newly Registered Domains | Domains registered in the last few weeks, where phishing and malware mostly live. |
| MITRE ATT&CK | A public catalogue of attack techniques, used by SIEMs to sort findings. |
| SIEM | A system that collects security events from many sources, such as Wazuh, Splunk or Sentinel. |

## Licence and support {#licence}

DNS Pair Watch is © 2026 John Zeppos and released under the MIT licence. You may use, copy, change and share it, also commercially, as long as the copyright notice and the licence stay with it. It comes without any warranty. It was written with AI assistance under the design and direction of John Zeppos.

Pi-hole is a registered trademark of Pi-hole LLC. This project is not affiliated with or endorsed by Pi-hole LLC. If DNS Pair Watch is useful to you, consider supporting Pi-hole itself too.

Questions, ideas and bug reports are welcome on the [project page on GitHub](https://github.com/JZep2025/DNS-Pair-Watch). You can support the further work at [buymeacoffee.com/jzeppos](https://buymeacoffee.com/jzeppos).
