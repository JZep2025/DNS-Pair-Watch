#!/usr/bin/env python3
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos. MIT licence.
"""Checks the dashboard and every help page against WCAG 2.1 level A and AA with axe-core, in light and
dark, with every panel opened once. Needs: pip install playwright, playwright install chromium,
npm install axe-core (its folder given as AXE, default ./node_modules/axe-core).
Exit code 1 when anything is found, with each finding and where it is."""
import asyncio
import json
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(os.path.dirname(os.path.dirname(HERE)), "src")
AXE = os.path.join(os.environ.get("AXE", "node_modules/axe-core"), "axe.min.js")
TAGS = ["wcag2a", "wcag2aa", "wcag21a", "wcag21aa", "wcag22aa"]
PANELS = ["setopen", "usersopen", "alertsopen", "bkopen", "mtopen", "hiopen", "repopen", "auditopen", "intopen", "secopen", "fleetopen", "pwopen"]


def free_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    p = s.getsockname()[1]
    s.close()
    return p


def seed_security(base, now):
    """Enough for the Security page to show every kind of table."""
    json.dump({"ts": now - 60, "seq": 3, "baseline": now - 9 * 86400, "ssh_sources": 2,
               "events": [{"id": 1, "ts": now - 3600, "kind": "host", "sub": "key", "text": "A new SSH key now opens the account john: SHA256:abc john@mac (ED25519)",
                           "key": "k", "mitre": ["T1098.004"], "alert": True, "detail": {}},
                          {"id": 2, "ts": now - 600, "kind": "host", "sub": "adlists", "text": "Pi-hole's adlists changed: added https://example.com/list.txt",
                           "key": "a", "mitre": ["T1562.001"], "alert": False, "detail": {"by": "dashboard"}}],
               "net": {"ts": now - 300, "gateway": "192.168.2.1", "dhcp": {"ok": True, "offers": [{"server": "192.168.2.1", "dns": ["192.168.2.1"]}]},
                       "ra": {"ok": True, "seen": True, "dns": ["fe80::1"]}},
               "present": {"aa:bb:cc:00:00:02": {"first": now - 3 * 86400, "last": now - 300, "sweeps": 40, "ip": "192.168.2.11"},
                           "aa:bb:cc:00:00:03": {"first": now - 3 * 86400, "last": now - 300, "sweeps": 40, "ip": "192.168.2.12"}},
               "devices": {"aa:bb:cc:00:00:02": {"first": now - 9e5, "last_query": now - 20 * 3600, "queries": 900, "ips": ["192.168.2.11"], "name": "living-room-tv", "vendor": "Samsung"}},
               "pihole": {"dhcp_active": False, "special": {"mozillaCanary": True, "iCloudPrivateRelay": True, "designatedResolver": False}}},
              open(os.path.join(base, "guard.json"), "w"))
    json.dump({"aa:bb:cc:00:00:09": {"label": "old-laptop (192.168.2.40)", "since": now - 7200, "by": "john", "allow": []}},
              open(os.path.join(base, "quarantine.json"), "w"))
    json.dump({"canaries": ["backup-nas.home"]}, open(os.path.join(base, "conf", "guard.json"), "w"))
    # a link token and the names a linked ResSec Control sent, so the Linked systems block and the name marks show
    json.dump({"0a1b2c3d": {"name": "ResSec on NAS", "scopes": ["read", "names", "evidence", "quarantine"], "expires": None,
                            "sources": ["192.168.2.10/32"], "hash": "ab" * 32, "created": now - 86400, "by": "admin",
                            "last_used": now - 120, "last_ip": "192.168.2.10"}}, open(os.path.join(base, "auth", "link_tokens.json"), "w"))
    json.dump({"ts": now, "by": "ResSec on NAS", "devices": [{"macs": ["aa:bb:cc:00:00:02"], "ips": [], "name": "living room TV",
                                                             "owner": "John", "platform": "tvos", "managed": True, "level": "enhanced",
                                                             "target_met": True}]}, open(os.path.join(base, "conf", "ressec_names.json"), "w"))
    os.makedirs(os.path.join(base, "scan"))
    json.dump({"state": "done", "started": now - 900, "finished": now - 300, "note": "12 devices answered, 2 findings", "findings": 2},
              open(os.path.join(base, "scan", "state.json"), "w"))
    json.dump({"started": now - 900, "finished": now - 300, "findings": 2, "targets": ["192.168.2.0/24"], "hosts": [
        {"ip": "192.168.2.30", "mac": "aa:bb:cc:00:00:30", "vendor": "Hikvision", "name": "camera.home", "findings": 2,
         "ports": [{"port": 23, "proto": "tcp", "service": "telnet", "product": "BusyBox telnetd", "risk": "Telnet sends passwords in clear text", "cves": []},
                   {"port": 80, "proto": "tcp", "service": "http", "product": "lighttpd 1.4.35", "risk": "", "cves": [{"id": "CVE-2018-19052", "cvss": 7.5, "exploit": False}]}]}]},
              open(os.path.join(base, "scan", "result.json"), "w"))


def start():
    base = tempfile.mkdtemp()
    for d in ("www", "conf", "auth", "spool", "audit", "tls", "backups"):
        os.makedirs(os.path.join(base, d))
    for f in os.listdir(os.path.join(SRC, "www")):
        shutil.copy(os.path.join(SRC, "www", f), os.path.join(base, "www", f))
    port = free_port()
    json.dump({"pis": [{"name": "pi-hole", "role": "Master", "ip": "127.0.0.1"}, {"name": "pi-backup", "role": "Backup", "ip": "127.0.0.2"}],
               "shared_ip": "", "port": port, "https": False, "hot": 70, "alert": 80}, open(os.path.join(base, "conf", "config.json"), "w"))
    json.dump({"ip": "127.0.0.1"}, open(os.path.join(base, "www", "info.json"), "w"))
    now = int(time.time())
    with open(os.path.join(base, "www", "data.csv"), "w") as f:
        for i in range(60):
            f.write(f"{now - (60 - i) * 120},{45 + i % 5},1,{5 + i % 3},0x0,0,2,350000,3000,5.1,4.2,,1\n")
    seed_security(base, now)
    env = dict(os.environ, DPW_WWW=os.path.join(base, "www"), DPW_BASE=base, DPW_LIB=os.path.join(SRC, "bin"))
    subprocess.run([sys.executable, os.path.join(SRC, "bin", "dpw_sec.py"), "set-user", "john", "admin"], env=dict(env, DPW_PASSWORD="John-Admin-2026"), check=True)
    proc = subprocess.Popen([sys.executable, os.path.join(SRC, "bin", "server.py")], env=env, stderr=subprocess.DEVNULL)
    time.sleep(1.5)
    return proc, port, base


async def audit(page, where, found):
    await page.add_script_tag(path=AXE)
    r = await page.evaluate("""async tags => { const r = await axe.run(document, { runOnly: { type: 'tag', values: tags } });
        return r.violations.map(v => ({ id: v.id, impact: v.impact, help: v.help, nodes: v.nodes.slice(0, 4).map(n => n.target.join(' ') + ' | ' + (n.failureSummary || '').split('\\n')[1]) })) }""", TAGS)
    for v in r:
        key = (v["id"], tuple(v["nodes"]))
        if key not in found:
            found[key] = (where, v)


async def main():
    from playwright.async_api import async_playwright
    proc, port, base = start()
    found = {}
    try:
        async with async_playwright() as p:
            br = await p.chromium.launch()
            b = await br.new_context(bypass_csp=True)
            for theme in ("light", "dark"):
                for lang in sys.argv[1:] or ["en"]:
                    ctx = await br.new_context(bypass_csp=True)
                    pg = await ctx.new_page()
                    pg.on("pageerror", lambda e, lang=lang: found.setdefault(("pageerror", (str(e)[:200],)), (f"script, {lang}", {"impact": "critical", "help": "JavaScript error: " + str(e)[:300], "nodes": []})))
                    await pg.set_viewport_size({"width": 1366, "height": 900})
                    await pg.add_init_script(f"localStorage.setItem('dpw-theme','{theme}'); localStorage.setItem('dpw-lang','{lang}')")
                    await pg.route(f"http://127.0.0.2:{port}/**", lambda r: r.abort())
                    await pg.route("https://api.github.com/**", lambda r: r.fulfill(json={"tag_name": "v1"}))
                    await pg.goto(f"http://127.0.0.1:{port}/index.html")
                    await pg.wait_for_timeout(1500)
                    await audit(pg, f"dashboard, {theme}, {lang}", found)
                    await pg.click("#signbtn")
                    await pg.wait_for_selector("#su", state="visible")
                    await audit(pg, f"sign in, {theme}, {lang}", found)
                    if not await pg.locator("#su").is_visible():
                        await pg.click("#signbtn")
                    await pg.fill("#su", "john")
                    await pg.fill("#sp", "John-Admin-2026")
                    await pg.click("#signform button[type=submit]")
                    await pg.wait_for_timeout(1500)
                    for pid in PANELS:
                        if await pg.locator("#" + pid).is_visible():
                            await pg.click("#" + pid)
                            await pg.wait_for_timeout(500)
                            await audit(pg, f"{pid}, {theme}, {lang}", found)
                    await pg.set_viewport_size({"width": 390, "height": 844})
                    await pg.click("#homebtn") if await pg.locator("#homebtn").is_visible() else None
                    await pg.wait_for_timeout(500)
                    await audit(pg, f"phone, {theme}, {lang}", found)
                    await ctx.close()
                    for h in ["help.html?stay"] + [f"help.{x}.html" for x in ("de", "fr", "it", "es", "el") if os.path.exists(os.path.join(SRC, "www", f"help.{x}.html"))]:
                        pg = await b.new_page()
                        await pg.add_init_script(f"localStorage.setItem('dpw-theme','{theme}')")
                        await pg.goto(f"http://127.0.0.1:{port}/{h}")
                        await pg.wait_for_timeout(600)
                        await audit(pg, f"{h}, {theme}", found)
                        await pg.close()
            await br.close()
    finally:
        proc.terminate()
        shutil.rmtree(base, ignore_errors=True)
    for (vid, _), (where, v) in sorted(found.items(), key=lambda x: x[0][0]):
        print(f"[{v['impact']}] {vid}: {v['help']}  ({where})")
        for n in v["nodes"]:
            print("    " + n)
    print(f"{len(found)} finding(s)")
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(asyncio.run(main()))
