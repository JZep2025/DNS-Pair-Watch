#!/usr/bin/env python3
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
"""One central view across several installations, for example the homes of a family or the offices of a
small firm, or the clients of whoever looks after them.

Each installation makes a read only token for the central view. The central dashboard keeps a list of
installations with their address and token, asks each one for its summary every two minutes from the Pi
itself (so the browser never needs to reach them), and shows them side by side.

The certificate an installation shows the first time is remembered, like ssh does, so a token is never sent
to a machine that only pretends to be that installation."""
import concurrent.futures
import hashlib
import json
import os
import re
import socket
import ssl
import time
import urllib.parse
import urllib.request

BASE = os.environ.get("DPW_BASE") or "/var/lib/dnspairwatch"
FLEET = os.path.join(BASE, "conf", "fleet.json")
SECRET = "********"
_last = {"at": 0, "items": []}


def _load():
    try:
        with open(FLEET) as f:
            v = json.load(f)
        return v if isinstance(v, list) else []
    except (OSError, ValueError):
        return []


def _save(items):
    tmp = FLEET + ".tmp"
    with open(tmp, "w") as f:
        json.dump(items, f, indent=1)
    os.chmod(tmp, 0o600)
    os.replace(tmp, FLEET)


def masked():
    return [{"name": x["name"], "url": x["url"], "token": SECRET if x.get("token") else "", "pin": x.get("pin", "")} for x in _load()]


def clean(new):
    """Checks the list from the page. A token sent back as ******** keeps the stored one, and the
    remembered certificate is kept while the address stays the same."""
    if not isinstance(new, list) or len(new) > 50:
        raise ValueError("the list of installations is not valid or longer than 50")
    old = {x["name"]: x for x in _load()}
    out, names = [], set()
    for x in new:
        if not isinstance(x, dict):
            raise ValueError("an installation is not valid")
        name = str(x.get("name", "")).strip()
        url = str(x.get("url", "")).strip().rstrip("/")
        tok = x.get("token", "")
        if not re.fullmatch(r"[\w .'-]{1,40}", name):
            raise ValueError("a name has 1 to 40 letters, digits, spaces, dots or dashes")
        if name in names:
            raise ValueError(f"{name} is in the list twice")
        names.add(name)
        if not re.fullmatch(r"https?://[A-Za-z0-9.\-\[\]:]+(:\d+)?", url):
            raise ValueError(f"the address of {name} must look like https://192.168.5.10:8099")
        o = old.get(name, {})
        if tok == SECRET:
            tok = o.get("token", "")
        if not isinstance(tok, str) or not re.fullmatch(r"[0-9a-f]{48}", tok):
            raise ValueError(f"the token of {name} is the 48 characters shown when it was made there")
        pin = o.get("pin", "") if o.get("url") == url and x.get("pin") != "" else ""
        out.append({"name": name, "url": url, "token": tok, "pin": pin})
    return out


def save(items):
    _save(items)
    _last["at"] = 0


def _fetch(x, timeout=8):
    """The summary of one installation. HTTPS certificates are pinned on first use."""
    u = urllib.parse.urlparse(x["url"])
    started = time.time()
    if u.scheme == "https":
        port = u.port or 443
        ctx = ssl.create_default_context()
        ctx.check_hostname, ctx.verify_mode = False, ssl.CERT_NONE
        with socket.create_connection((u.hostname, port), timeout=timeout) as raw:
            with ctx.wrap_socket(raw, server_hostname=u.hostname) as s:
                pin = hashlib.sha256(s.getpeercert(binary_form=True)).hexdigest()
        if x.get("pin") and x["pin"] != pin:
            raise ssl.SSLError("its certificate changed since it was first seen. If that is expected, remove the remembered certificate in the list")
    else:
        pin = ""
    req = urllib.request.Request(x["url"] + "/api/summary", headers={"Authorization": "Bearer " + x["token"], "User-Agent": "DNS Pair Watch central view"})
    ctx = None
    if u.scheme == "https":
        ctx = ssl.create_default_context()
        ctx.check_hostname, ctx.verify_mode = False, ssl.CERT_NONE   # the pin above is the check
    with urllib.request.urlopen(req, timeout=timeout, context=ctx) as r:
        body = json.loads(r.read(200000))
    return body, pin, int((time.time() - started) * 1000)


def poll(force=False):
    """Asks every installation, at most once a minute unless forced. Returns a list for the page."""
    if not force and time.time() - _last["at"] < 60:
        return _last["items"]
    items = _load()
    pins_changed = False

    def one(x):
        try:
            body, pin, ms = _fetch(x)
            return {"name": x["name"], "url": x["url"], "ok": True, "ms": ms, "summary": body, "pin_new": pin if pin and not x.get("pin") else ""}
        except Exception as e:
            msg = str(getattr(e, "reason", "") or e)[:160] or type(e).__name__
            if getattr(e, "code", None) == 401:
                msg = "the token was refused, make a new one there"
            return {"name": x["name"], "url": x["url"], "ok": False, "error": msg}

    with concurrent.futures.ThreadPoolExecutor(max_workers=8) as ex:
        out = list(ex.map(one, items))
    for x, r in zip(items, out):
        pin = r.pop("pin_new", "")
        if pin:
            x["pin"] = pin          # remembered on first contact, checked from then on
            pins_changed = True
    if pins_changed:
        _save(items)
    _last.update(at=time.time(), items=out)
    return out


def problems(items):
    """For alerts: each installation that cannot be reached or reports a Pi whose DNS is down."""
    cond = {}
    for r in items:
        if not r["ok"]:
            cond["fleet:" + r["name"]] = (True, f"Central view: {r['name']} cannot be reached ({r.get('error', '')})")
            continue
        down = [p["name"] for p in r["summary"].get("pis", []) if p.get("dns") is False]
        cond["fleet:" + r["name"]] = (bool(down), f"Central view: {r['name']}: " + (", ".join(down) + " not answering DNS" if down else "every Pi answers DNS"))
    return cond
