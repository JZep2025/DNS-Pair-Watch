#!/usr/bin/env python3
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
# Watching on your behalf: alerts to ntfy, Telegram, email and WhatsApp with a back to normal
# message and a quiet period, the noisy device finder and the per device drill down.
import email.message
import json
import os
import random
import re
import smtplib
import socket
import sqlite3
import ssl
import struct
import time
import urllib.parse
import urllib.request

BASE = os.environ.get("DPW_BASE") or "/var/lib/dnspairwatch"
ALERTS = os.path.join(BASE, "conf", "alerts.json")
STATE = os.path.join(BASE, "conf", "alert_state.json")
SECRET = "********"
BLOCKED = (1, 4, 5, 6, 7, 8, 9, 10, 11, 15, 16, 18)

DEFAULT_ALERTS = {
    "enabled": False, "quiet_min": 30, "reminder_h": 6, "max_per_hour": 12,
    "channels": {
        "ntfy": {"on": False, "url": "https://ntfy.sh", "topic": "", "token": ""},
        "telegram": {"on": False, "token": "", "chat": ""},
        "email": {"on": False, "host": "", "port": 587, "security": "starttls", "user": "", "password": "", "from": "", "to": ""},
        "whatsapp": {"on": False, "phone": "", "apikey": ""},
        "viber": {"on": False, "token": "", "receiver": ""},
        "slack": {"on": False, "url": ""},
        "teams": {"on": False, "url": ""},
        "discord": {"on": False, "url": ""},
        "gotify": {"on": False, "url": "", "token": ""},
        "pushover": {"on": False, "user": "", "token": ""},
        "pagerduty": {"on": False, "key": ""},
        "webhook": {"on": False, "url": "", "token": ""},
        "mqtt": {"on": False},
    },
    "events": {"dns": True, "peer": True, "vip": True, "hot": True, "sync": True, "storage": True, "maint": True, "cert": True, "gravity": True, "threat": True, "fleet": True,
               "host": True, "dhcp": True, "device": True, "bypass": True, "canary": True, "nrd": False, "scan": True},
    "summary": False,
}
SECRETS = {("ntfy", "token"), ("telegram", "token"), ("email", "password"), ("whatsapp", "apikey"), ("viber", "token"), ("slack", "url"), ("teams", "url"),
           ("discord", "url"), ("gotify", "token"), ("pushover", "user"), ("pushover", "token"), ("pagerduty", "key"), ("webhook", "token")}


def _load(path, default):
    try:
        with open(path) as f:
            return json.load(f)
    except (OSError, ValueError):
        return json.loads(json.dumps(default))


def _save(path, obj, mode=0o600):
    tmp = path + ".tmp"
    with open(tmp, "w") as f:
        json.dump(obj, f, indent=1)
    os.chmod(tmp, mode)
    os.replace(tmp, path)


# ---- alert settings: kept apart from the public settings, secrets never leave the Pi

def load_alerts():
    a = _load(ALERTS, DEFAULT_ALERTS)
    out = json.loads(json.dumps(DEFAULT_ALERTS))
    out.update({k: a.get(k, v) for k, v in DEFAULT_ALERTS.items() if k not in ("channels", "events")})
    for ch, d in DEFAULT_ALERTS["channels"].items():
        out["channels"][ch].update({k: a.get("channels", {}).get(ch, {}).get(k, v) for k, v in d.items()})
    out["events"].update({k: bool(a.get("events", {}).get(k, v)) for k, v in DEFAULT_ALERTS["events"].items()})
    return out


def masked(a):
    a = json.loads(json.dumps(a))
    for ch, k in SECRETS:
        if a["channels"][ch][k]:
            a["channels"][ch][k] = SECRET
    return a


def _txt(v, most, what, pattern=None):
    if not isinstance(v, str) or len(v) > most or any(ord(c) < 32 for c in v):
        raise ValueError(f"{what} must be text of at most {most} characters")
    v = v.strip()
    if v and pattern and not re.fullmatch(pattern, v):
        raise ValueError(f"{what} does not look right")
    return v


def clean_alerts(new):
    """Checks alert settings from the page. A secret sent back as ******** keeps the stored value."""
    if not isinstance(new, dict):
        raise ValueError("alert settings must be an object")
    old = load_alerts()
    out = json.loads(json.dumps(DEFAULT_ALERTS))
    out["enabled"] = bool(new.get("enabled"))
    out["summary"] = bool(new.get("summary"))
    for k, lo, hi in (("quiet_min", 5, 1440), ("reminder_h", 1, 72), ("max_per_hour", 1, 60)):
        try:
            out[k] = max(lo, min(hi, int(new.get(k, DEFAULT_ALERTS[k]))))
        except (TypeError, ValueError):
            raise ValueError(f"{k} must be a whole number") from None
    ch = new.get("channels") or {}
    rules = {
        "ntfy": {"url": (200, r"https?://[^\s]+"), "topic": (64, r"[A-Za-z0-9_-]+"), "token": (200, None)},
        "telegram": {"token": (100, r"\d+:[A-Za-z0-9_-]+"), "chat": (40, r"-?\d+|@[A-Za-z0-9_]{4,}")},
        "email": {"host": (200, r"[A-Za-z0-9.-]+"), "security": (10, r"starttls|ssl|none"), "user": (200, None),
                  "password": (200, None), "from": (200, r"[^@\s]+@[^@\s]+"), "to": (500, r"[^@\s,]+@[^@\s,]+(,\s*[^@\s,]+@[^@\s,]+)*")},
        "whatsapp": {"phone": (20, r"\+?\d{6,16}"), "apikey": (40, r"[A-Za-z0-9]+")},
        "viber": {"token": (100, r"[A-Za-z0-9-]{20,100}"), "receiver": (100, r"[A-Za-z0-9+/=]{10,100}")},
        "slack": {"url": (300, r"https://hooks\.slack\.com/[^\s]+")},
        "teams": {"url": (1000, r"https://[^\s]+")},
        "discord": {"url": (300, r"https://(discord|discordapp)\.com/api/webhooks/[^\s]+")},
        "gotify": {"url": (200, r"https?://[^\s]+"), "token": (100, r"[A-Za-z0-9._-]+")},
        "pushover": {"user": (40, r"[A-Za-z0-9]{20,40}"), "token": (40, r"[A-Za-z0-9]{20,40}")},
        "pagerduty": {"key": (64, r"[A-Za-z0-9]{20,64}")},
        "webhook": {"url": (300, r"https?://[^\s]+"), "token": (300, None)},
        "mqtt": {},
    }
    for name, fields in rules.items():
        src = ch.get(name) or {}
        out["channels"][name]["on"] = bool(src.get("on"))
        for f, (most, pat) in fields.items():
            v = src.get(f, "")
            if (name, f) in SECRETS and v == SECRET:
                out["channels"][name][f] = old["channels"][name][f]
                continue
            out["channels"][name][f] = _txt(v, most, f"{name} {f}", pat)
        if name == "email":
            try:
                out["channels"]["email"]["port"] = int(src.get("port", 587))
            except (TypeError, ValueError):
                raise ValueError("the email port must be a whole number") from None
    for k in DEFAULT_ALERTS["events"]:
        out["events"][k] = bool((new.get("events") or {}).get(k, DEFAULT_ALERTS["events"][k]))
    need = {"ntfy": ("topic",), "telegram": ("token", "chat"), "email": ("host", "from", "to"), "whatsapp": ("phone", "apikey"),
            "viber": ("token", "receiver"), "slack": ("url",), "teams": ("url",), "discord": ("url",), "gotify": ("url", "token"), "pushover": ("user", "token"),
            "pagerduty": ("key",), "webhook": ("url",)}
    for name, keys in need.items():
        if out["channels"][name]["on"] and not all(out["channels"][name][k] for k in keys):
            raise ValueError(f"{name} is switched on but " + ", ".join(keys) + " must be filled in")
    return out


def save_alerts(a):
    _save(ALERTS, a)


# ---- the four ways a message leaves

def _http(url, data=None, headers=None, method=None):
    req = urllib.request.Request(url, data=data, headers=headers or {}, method=method)
    with urllib.request.urlopen(req, timeout=15, context=ssl.create_default_context()) as r:
        return r.status, r.read(2000).decode(errors="replace")


def send_ntfy(c, title, text, urgent):
    h = {"Title": title, "Priority": "high" if urgent else "default", "Tags": "warning" if urgent else "white_check_mark"}
    if c.get("token"):
        h["Authorization"] = "Bearer " + c["token"]
    _http(c["url"].rstrip("/") + "/" + c["topic"], text.encode(), h, "POST")


def send_telegram(c, title, text, urgent):
    body = json.dumps({"chat_id": c["chat"], "text": f"{title}\n{text}", "disable_web_page_preview": True}).encode()
    code, out = _http(f"https://api.telegram.org/bot{c['token']}/sendMessage", body, {"Content-Type": "application/json"}, "POST")
    if '"ok":true' not in out.replace(" ", ""):
        raise RuntimeError(out[:200])


def send_email(c, title, text, urgent):
    m = email.message.EmailMessage()
    m["Subject"], m["From"], m["To"] = title, c["from"], c["to"]
    m.set_content(text + "\n\nSent by DNS Pair Watch for Pi-hole.")
    ctx = ssl.create_default_context()
    if c["security"] == "ssl":
        s = smtplib.SMTP_SSL(c["host"], c["port"], timeout=20, context=ctx)
    else:
        s = smtplib.SMTP(c["host"], c["port"], timeout=20)
        if c["security"] == "starttls":
            s.starttls(context=ctx)
    try:
        if c.get("user"):
            s.login(c["user"], c["password"])
        s.send_message(m)
    finally:
        s.quit()


def send_whatsapp(c, title, text, urgent):
    # CallMeBot: a free gateway for personal use that sends WhatsApp messages to your own number
    q = urllib.parse.urlencode({"phone": c["phone"], "text": f"*{title}*\n{text}", "apikey": c["apikey"], "source": "dnspairwatch"})
    code, out = _http("https://api.callmebot.com/whatsapp.php?" + q)
    if "error" in out.lower() and "queued" not in out.lower():
        raise RuntimeError(re.sub(r"<[^>]+>", " ", out)[:200].strip())


def _json_post(url, obj, headers=None):
    h = {"Content-Type": "application/json", "User-Agent": "DNS Pair Watch"}
    h.update(headers or {})
    return _http(url, json.dumps(obj).encode(), h, "POST")


def send_viber(c, title, text, urgent):
    # Viber's bot API: the bot sends to a user who subscribed to it, the receiver id is that user's Viber id
    code, out = _json_post("https://chatapi.viber.com/pa/send_message", {"receiver": c["receiver"], "type": "text",
                           "sender": {"name": "DNS Pair Watch"}, "text": f"{title}\n{text}"}, {"X-Viber-Auth-Token": c["token"]})
    try:
        r = json.loads(out)
    except ValueError:
        r = {}
    if r.get("status") != 0:
        raise RuntimeError(r.get("status_message") or out[:200])


def send_slack(c, title, text, urgent):
    _json_post(c["url"], {"text": f"*{title}*\n{text}"})


def send_teams(c, title, text, urgent):
    # a Teams Workflows webhook ("Post to a channel when a webhook request is received") takes an Adaptive Card
    card = {"type": "AdaptiveCard", "version": "1.2", "$schema": "http://adaptivecards.io/schemas/adaptive-card.json",
            "body": [{"type": "TextBlock", "text": title, "weight": "Bolder", "size": "Medium", "color": "Attention" if urgent else "Good"},
                     {"type": "TextBlock", "text": text, "wrap": True}]}
    _json_post(c["url"], {"type": "message", "attachments": [{"contentType": "application/vnd.microsoft.card.adaptive", "content": card}]})


def send_discord(c, title, text, urgent):
    _json_post(c["url"], {"username": "DNS Pair Watch", "content": f"**{title}**\n{text}"[:1900]})


def send_gotify(c, title, text, urgent):
    _json_post(c["url"].rstrip("/") + "/message", {"title": title, "message": text, "priority": 8 if urgent else 4},
               {"X-Gotify-Key": c["token"]})


def send_pushover(c, title, text, urgent):
    body = urllib.parse.urlencode({"token": c["token"], "user": c["user"], "title": title, "message": text, "priority": 1 if urgent else 0}).encode()
    _http("https://api.pushover.net/1/messages.json", body, {"Content-Type": "application/x-www-form-urlencoded"}, "POST")


def send_pagerduty(c, title, text, urgent, key=""):
    # Events API v2: a problem opens an incident, its back to normal message resolves the same one
    resolve = title.endswith("back to normal")
    ev = {"routing_key": c["key"], "event_action": "resolve" if resolve else "trigger",
          "dedup_key": ("dpw-" + socket.gethostname() + "-" + (key or text))[:255]}
    if not resolve:
        ev["payload"] = {"summary": f"{title}: {text}"[:1024], "source": socket.gethostname(), "severity": "critical" if urgent else "info"}
    _json_post("https://events.pagerduty.com/v2/enqueue", ev)


def send_webhook(c, title, text, urgent, key=""):
    h = {"Authorization": "Bearer " + c["token"]} if c.get("token") else {}
    _json_post(c["url"], {"source": "dns-pair-watch", "host": socket.gethostname(), "title": title, "text": text,
                          "urgent": bool(urgent), "kind": key.split(":")[0] if key else "", "key": key, "ts": int(time.time())}, h)


def send_mqtt(c, title, text, urgent, key=""):
    import dpw_mqtt
    dpw_mqtt.alert(title, text, urgent, key)


SENDERS = {"ntfy": send_ntfy, "telegram": send_telegram, "email": send_email, "whatsapp": send_whatsapp, "viber": send_viber, "slack": send_slack,
           "teams": send_teams, "discord": send_discord, "gotify": send_gotify, "pushover": send_pushover, "pagerduty": send_pagerduty,
           "webhook": send_webhook, "mqtt": send_mqtt}
KEYED = {"pagerduty", "webhook", "mqtt"}


def send_all(a, title, text, urgent=True, only=None, key=""):
    """Sends to every channel that is on. Returns {channel: "sent" or the error}."""
    res = {}
    for name, fn in SENDERS.items():
        c = a["channels"][name]
        if not c["on"] or (only and name not in only):
            continue
        try:
            if name in KEYED:
                fn(c, title, text, urgent, key)
            else:
                fn(c, title, text, urgent)
            res[name] = "sent"
        except Exception as e:
            res[name] = str(e)[:200] or type(e).__name__
    return res


# ---- is DNS answering? A question for pi.hole, which Pi-hole answers itself, so nothing leaves the network

def dns_alive(ip, timeout=3):
    qid = random.randint(0, 65535)
    q = struct.pack(">HHHHHH", qid, 0x0100, 1, 0, 0, 0) + b"\x02pi\x04hole\x00" + struct.pack(">HH", 1, 1)
    s = socket.socket(socket.AF_INET6 if ":" in ip else socket.AF_INET, socket.SOCK_DGRAM)
    s.settimeout(timeout)
    try:
        for _ in range(2):
            try:
                s.sendto(q, (ip, 53))
                data, _ = s.recvfrom(512)
                if len(data) >= 12 and struct.unpack(">H", data[:2])[0] == qid:
                    return True
            except OSError:
                continue
        return False
    finally:
        s.close()


# ---- the alert engine: called once a minute by the web service

def evaluate(name, rows, info, cfg, peer, now=None):
    """Works out which conditions hold now. Returns a dict condition -> (bad, text, quiet) for the stateful
    ones and a list of one off events. peer is one Pi or a list of the other Pis, each {ip, name, down, quiet},
    where quiet means another Pi reports that one, so this Pi only keeps track."""
    now = now or time.time()
    cond, events = {}, []
    fresh = [r for r in rows[-3:] if now - r[0] < 600]
    if len(fresh) >= 2:
        cond["dns"] = (all(r[2] == 0 for r in fresh[-2:]), f"{name}: DNS is not answering on this Pi")
        temps = [r[1] for r in fresh[-2:] if r[1] is not None]
        if temps:
            cond["hot"] = (min(temps) >= cfg["alert"] or (temps[-1] >= cfg["hot"] and _was_bad("hot")),
                           f"{name}: processor at {temps[-1]:.0f} °C, the alarm line is {cfg['alert']} °C")
    peers = [peer] if isinstance(peer, dict) else list(peer or [])
    for p in peers:
        if p.get("ip"):
            k = "peer" if len(peers) == 1 and isinstance(peer, dict) else "peer:" + p["ip"]
            cond[k] = (p.get("down", 0) >= 3, f"{p['name']} ({p['ip']}) does not answer DNS, checked from {name}", bool(p.get("quiet")))
    if rows and len(rows) >= 2 and rows[-1][12] == 1 and rows[-2][12] == 0 and now - rows[-1][0] < 600:
        events.append(("vip", f"{name} took over the shared address {cfg.get('shared_ip') or ''} and now serves the network"))
    neb = info.get("nebula") or {}
    if neb.get("last_fail") and neb["last_fail"] > (neb.get("last_ok") or 0):
        events.append(("sync", f"{name}: nebula-sync failed at {time.strftime('%H:%M', time.localtime(neb['last_fail']))}. "
                               + (neb.get("last_error") or ""), neb["last_fail"]))
    ssd = info.get("ssd_health") or {}
    if ssd.get("critical_warning"):
        events.append(("storage", f"{name}: the SSD reports a critical warning ({ssd['critical_warning']})", "crit"))
    if isinstance(ssd.get("used_pct"), (int, float)) and ssd["used_pct"] >= 80:
        events.append(("storage", f"{name}: the SSD has used {ssd['used_pct']}% of its rated life", f"used{ssd['used_pct'] // 5}"))
    if isinstance(ssd.get("media_errors"), int) and ssd["media_errors"] > 0:
        events.append(("storage", f"{name}: the SSD reports {ssd['media_errors']} media errors", f"media{ssd['media_errors']}"))
    cert = info.get("cert") or {}
    if cert.get("expires"):
        days = int((cert["expires"] - now) // 86400)
        if days < 21:
            how = ("this Pi renews it by itself, so the renewal is failing, see the audit trail" if cert.get("by_ca")
                   else "certbot renews it by itself, so the renewal is failing: run sudo certbot renew --dry-run on the Pi to see why" if cert.get("acme")
                   else "press Make new certificates in Settings, or install a new certificate of your own")
            events.append(("cert", f"{name}: the HTTPS certificate " + (f"runs out in {days} days" if days >= 0 else "has run out") + f", {how}", f"cert{max(days, -1) // 7}"))
    built = info.get("gravity_built") or info.get("gravity_updated")
    if isinstance(built, (int, float)) and now - built > 8 * 86400:
        days = int((now - built) // 86400)
        events.append(("gravity", f"{name}: Pi-hole's blocklists were last updated {days} days ago, so its weekly update is probably failing. "
                                  "Press Update gravity now on its card and look at the result.", f"g{int(built)}"))
    mt = info.get("maint") or {}
    if mt.get("state") in ("failed", "skipped") and mt.get("finished"):
        events.append(("maint", f"{name}: the maintenance window {mt['state']}. {mt.get('note', '')}", mt["finished"]))
    if mt.get("state") == "done" and mt.get("finished") and now - mt["finished"] < 3600:
        events.append(("maint", f"{name}: maintenance done. " + ", ".join(f"{s_['task']} {s_['result']}" for s_ in mt.get("steps", [])), f"ok{mt['finished']}"))
    if info.get("fleet"):
        import dpw_fleet
        for k, v in dpw_fleet.problems(info["fleet"]).items():
            cond[k] = v
    for t in info.get("threats") or []:
        mitre = t.get("mitre") or []
        tag = f" (MITRE ATT&CK {', '.join(mitre)})" if mitre else ""
        meta = {"mitre": mitre, "ip": t.get("ip"), "domain": t.get("domain") or ""}
        if t.get("kind") in ("generated", "tunnel"):
            what = ("asks for many random looking names, as malware does when it searches for its control server" if t.get("kind") == "generated"
                    else f"sends a stream of long, random names to {t.get('domain')}, which looks like data leaving through DNS")
            events.append(("threat", f"{name}: the device {t.get('name')} ({t.get('ip')}) {what}. {t.get('why', '')}. "
                                     f"Examples: {', '.join((t.get('examples') or [])[:2])}{tag}", f"{t.get('kind')}:{t.get('ip')}:{t.get('domain')}", meta))
        elif t.get("kind") == "nrd":
            events.append(("nrd", f"{name}: the device {t.get('name')} ({t.get('ip')}) uses {t.get('domain')}, a domain registered in the last "
                                  f"few weeks. Phishing and malware live mostly on fresh domains, so look it up{tag}", f"nrd:{t.get('ip')}:{t.get('domain')}", meta))
    # the Pi watch, rogue DHCP, new devices, bypass and canary names, worked out by the web service
    for k, v in (info.get("sec_cond") or {}).items():
        cond[k] = v
    events.extend(info.get("sec_events") or [])
    sd = info.get("sd_health") or {}
    if isinstance(sd.get("errors"), int) and sd["errors"] > 0:
        events.append(("storage", f"{name}: the SD card logged {sd['errors']} errors since the last restart", f"sd{sd['errors']}"))
    return cond, events


_state_cache = {}


def _was_bad(k):
    return bool(_state_cache.get(k, {}).get("bad"))


def run_once(name, rows, info, cfg, peer, audit, now=None):
    """Compares with the last state, sends what changed, honours the quiet period and the hourly cap."""
    global _state_cache
    now = now or time.time()
    a = load_alerts()
    st = _load(STATE, {"cond": {}, "seen": {}, "sent": []})
    _state_cache = st["cond"]
    if not a["enabled"] or not any(c["on"] for c in a["channels"].values()):
        return []
    cond, events = evaluate(name, rows, info, cfg, peer, now)
    st["sent"] = [t for t in st["sent"] if now - t < 3600]
    out = []

    def send(kind, title, text, urgent, key=""):
        if len(st["sent"]) >= a["max_per_hour"]:
            audit("alert.sent", "held", "system", "", f"hourly cap of {a['max_per_hour']} reached: {text[:120]}", kind)
            return
        res = send_all(a, title, text, urgent, key=key or kind)
        st["sent"].append(now)
        ok = [k for k, v in res.items() if v == "sent"]
        audit("alert.sent", "ok" if ok else "failed", "system", "",
              text[:150] + " | " + ", ".join(f"{k} {v}" for k, v in res.items()), kind)
        out.append((kind, text, res))

    for k, v in cond.items():
        bad, text = v[0], v[1]
        quiet = len(v) > 2 and v[2]
        kind = k.split(":")[0]
        if not a["events"].get(kind, True):
            continue
        say = (lambda *x: None) if quiet else (lambda title, t, urgent: send(kind, title, t, urgent, k))
        s = st["cond"].get(k, {"bad": False})
        if bad and not s["bad"]:
            s = {"bad": True, "since": now, "last": now}
            say("DNS Pair Watch: problem", text, True)
        elif bad and now - s.get("last", 0) > a["reminder_h"] * 3600:
            s["last"] = now
            say("DNS Pair Watch: still a problem", text + f", since {time.strftime('%H:%M', time.localtime(s['since']))}", True)
        elif not bad and s["bad"]:
            mins = int((now - s.get("since", now)) / 60)
            say("DNS Pair Watch: back to normal", re.sub(r" (is not answering|does not answer DNS).*", " answers DNS again", text)
                .replace(" processor at", " processor back down from") + f", after {mins} min", False)
            s = {"bad": False}
        st["cond"][k] = s
    for ev in events:
        kind, text = ev[0], ev[1]
        key = f"{kind}:{ev[2] if len(ev) > 2 else text}"
        if not a["events"].get(kind, True) or key in st["seen"]:
            continue
        last = max([t for kk, t in st["seen"].items() if kk.startswith(kind + ":")] or [0])
        if now - last < a["quiet_min"] * 60:
            continue
        st["seen"][key] = now
        send(kind, "DNS Pair Watch", text, kind != "vip")
    st["seen"] = {k: t for k, t in st["seen"].items() if now - t < 30 * 86400}
    _save(STATE, st)
    return out


# ---- the weekly summary: on Monday morning each Pi says how its week went, when the summary is switched on

def maybe_summary(text_fn, audit, now=None):
    now = now or time.time()
    a = load_alerts()
    if not (a["enabled"] and a.get("summary") and any(c["on"] for c in a["channels"].values())):
        return None
    t = time.localtime(now)
    if t.tm_wday != 0 or not 8 <= t.tm_hour < 10:
        return None
    week = time.strftime("%G-%V", t)
    st = _load(STATE, {"cond": {}, "seen": {}, "sent": []})
    if st.get("summary_week") == week:
        return None
    text = text_fn()
    res = send_all(a, "DNS Pair Watch weekly summary", text, False)
    st = _load(STATE, {"cond": {}, "seen": {}, "sent": []})
    st["summary_week"] = week
    _save(STATE, st)
    audit("alert.summary", "ok" if any(v == "sent" for v in res.values()) else "failed", "system", "",
          text[:150] + " | " + ", ".join(f"{k} {v}" for k, v in res.items()))
    return res


# ---- noisy devices: a device asking for the same blocked name again and again, and what usually causes it

CAUSES = [
    (r"sentry\.io$|sentry-cdn|bugsnag|crashlytics|crash", "crash reports retried after the block, often Home Assistant diagnostics or an app's crash reporting",
     "turn off diagnostics or crash reporting on that device, then restart it"),
    (r"^one\.one\.one\.one$|^dns\.google$|cloudflare-dns\.com$|dns\.quad9\.net$|^doh\.|^dot\.|dns\.adguard|nextdns",
     "a connectivity check or an encrypted DNS server, blocked by a DNS bypass list",
     "if the device thinks it is offline, allow just this name, which does not let it get round Pi-hole"),
    (r"_dns\.resolver\.arpa$", "the device looking for an encrypted DNS server on your network (DDR), blocked on purpose",
     "harmless, nothing to do"),
    (r"mask(-h2)?\.icloud\.com$|mask-api\.icloud\.com$", "iCloud Private Relay, which Pi-hole blocks so it can keep filtering",
     "switch off Private Relay for this Wi-Fi on the iPhone or Mac, or ignore it"),
    (r"logs\.netflix\.com$|nrdp", "the Netflix app sending its logs", "harmless, the app works without it"),
    (r"telemetry|metrics|analytics|stats\.|tracking|events\.|collector|beacon|log(s|ging)?\.", "telemetry or usage reporting",
     "look for an analytics or usage data switch in that device or app"),
    (r"doubleclick|googlesyndication|googleads|adservice|ads\.|adnxs|amazon-adsystem", "ads inside an app, a smart TV or a game",
     "harmless, the ad stays blank"),
    (r"xp\.apple\.com$|iadsdk\.apple\.com$", "Apple usage reporting", "turn off Share Analytics in the device's privacy settings"),
    (r"ugnas|ugreen", "the UGREEN NAS cloud service", "turn off UGREENlink in UGOS if you do not use remote access"),
]
GENERIC = ("an app keeps retrying an address that is blocked", "find which app it is and switch off its reporting, or allow the name if something stops working")


def explain(domain):
    for pat, cause, fix in CAUSES:
        if re.search(pat, domain, re.I):
            return cause, fix
    return GENERIC


def _open(path):
    try:
        con = sqlite3.connect(f"file:{path}?mode=ro", uri=True, timeout=10)
        con.execute("select 1 from query_storage limit 1").fetchone()
    except sqlite3.OperationalError:
        con = sqlite3.connect(f"file:{path}?mode=ro&immutable=1", uri=True, timeout=10)
    return con


def _names(con):
    names = {}
    try:
        for ip, n in con.execute("select ip, name from network_addresses where name is not null and name != ''"):
            names[ip] = n
    except sqlite3.Error:
        pass
    return names


def noisy(path, frm, to):
    days = max((to - frm) / 86400, 1 / 24)
    need = max(30, int(200 * days))
    con = _open(path)
    try:
        inb = ",".join(map(str, BLOCKED))
        names = _names(con)
        out = []
        for ip, dom, c in con.execute(
                f"select client, domain, count(*) c from queries where timestamp >= ? and timestamp < ? and status in ({inb}) "
                "group by client, domain having c >= ? order by c desc limit 20", (frm, to, need)):
            cause, fix = explain(dom)
            out.append({"kind": "blocked", "ip": ip, "name": names.get(ip, ip), "domain": dom, "count": c,
                        "per_day": round(c / days), "cause": cause, "fix": fix})
        for ip, n, c in con.execute(
                "select client, count(distinct domain) n, count(*) c from queries where timestamp >= ? and timestamp < ? "
                "and domain like '%.in-addr.arpa' group by client having n >= 50 order by c desc limit 5", (frm, to)):
            out.append({"kind": "scan", "ip": ip, "name": names.get(ip, ip), "domain": f"{n} addresses looked up by name",
                        "count": c, "per_day": round(c / days),
                        "cause": "a network scanner sweeping every address, for example Home Assistant's Nmap Tracker",
                        "fix": "narrow the scan to the devices you track, or add -n to nmap's options so it skips the names"})
        return {"need": need, "items": out}
    finally:
        con.close()


def device(path, ip, frm, to):
    con = _open(path)
    try:
        inb = ",".join(map(str, BLOCKED))
        total, blocked = con.execute(f"select count(*), sum(status in ({inb})) from queries where client = ? and timestamp >= ? and timestamp < ?",
                                     (ip, frm, to)).fetchone()
        rows = con.execute(f"select domain, count(*) c, sum(status in ({inb})) b from queries where client = ? and timestamp >= ? "
                           "and timestamp < ? group by domain order by c desc limit 25", (ip, frm, to)).fetchall()
        return {"ip": ip, "name": _names(con).get(ip, ip), "total": total or 0, "blocked": blocked or 0,
                "domains": [{"domain": d, "count": c, "blocked": b or 0} for d, c, b in rows]}
    finally:
        con.close()
