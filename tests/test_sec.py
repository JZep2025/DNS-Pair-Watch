# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos. MIT licence.
# The security module on its own: audit chain, private CA with name constraints, release signature.
import importlib.util
import json
import os
import shutil
import subprocess
import tempfile
import unittest

SRC = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "src")


class Sec(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        os.makedirs(os.path.join(self.dir, "auth"))
        os.environ["DPW_BASE"] = self.dir
        spec = importlib.util.spec_from_file_location("dpw_sec", os.path.join(SRC, "bin", "dpw_sec.py"))
        self.s = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.s)

    def tearDown(self):
        shutil.rmtree(self.dir)

    def test_chain_catches_edits(self):
        for i in range(4):
            self.s.audit("test", "ok", "u", "", f"entry {i}")
        self.assertTrue(self.s.audit_verify()["ok"])
        lines = open(self.s.AUDIT).read().splitlines()
        lines[2] = lines[2].replace("entry 2", "entry X")
        open(self.s.AUDIT, "w").write("\n".join(lines) + "\n")
        v = self.s.audit_verify()
        self.assertFalse(v["ok"])
        self.assertEqual(v["broken_at"], 3)

    def test_sealed_archives_keep_the_chain(self):
        import gzip
        self.s.AUDIT_ROTATE = 2000
        for i in range(60):
            self.s.audit("test", "ok", "u", "", f"entry {i}")
        anc = json.load(open(self.s.ANCHOR))
        self.assertGreaterEqual(len(anc["archives"]), 3)
        self.assertLess(os.path.getsize(self.s.AUDIT), 2600)
        v = self.s.audit_verify()
        self.assertTrue(v["ok"], v)
        self.assertEqual(v["entries"], 60)
        self.assertTrue(self.s.audit_verify(full=True)["ok"])
        # every entry is still readable, in order, from the archives and the live file
        seqs = [e["seq"] for e in self.s.audit_read()]
        self.assertEqual(seqs, list(range(1, 61)))
        self.assertEqual(self.s.audit_read(limit=5)[-1]["detail"], "entry 59")
        # a cached answer is reused only for the metrics scrape, never for a real check
        self.assertTrue(self.s.audit_verify(cached=True)["ok"])
        lines = open(self.s.AUDIT).read().splitlines()
        lines[0] = lines[0].replace('"u"', '"x"')
        open(self.s.AUDIT, "w").write("\n".join(lines) + "\n")
        self.assertFalse(self.s.audit_verify()["ok"])
        open(self.s.AUDIT, "w").write("\n".join(lines).replace('"x"', '"u"') + "\n")
        self.assertTrue(self.s.audit_verify()["ok"])
        # an archive rewritten with an edited line: the fingerprint catches it, and so does the full walk
        p = os.path.join(self.s.AUDIT_DIR, anc["archives"][1]["name"])
        body = gzip.open(p, "rt").read().replace("entry 2", "entry Z", 1)
        with gzip.open(p, "wt") as z:
            z.write(body)
        v = self.s.audit_verify()
        self.assertFalse(v["ok"])
        self.assertEqual(v["archive"], anc["archives"][1]["name"])
        self.assertFalse(self.s.audit_verify(full=True)["ok"])
        # an archive deleted
        os.remove(p)
        self.assertFalse(self.s.audit_verify()["ok"])

    def test_users_copy_between_pis(self):
        s = self.s
        self.assertIsNone(s.set_user("john", "admin", "John-Admin-2026"))
        self.assertIsNone(s.set_user("eva", "viewer", "Eva-Viewer-2026"))
        d1, exported = s.users_digest(), s.export_users()
        self.assertEqual(set(exported), {"john", "eva"})
        self.assertIn("hash", exported["john"])
        # the other Pi: only its own admin, with a different password
        shutil.rmtree(os.path.join(self.dir, "auth")); os.makedirs(os.path.join(self.dir, "auth"))
        self.assertIsNone(s.set_user("john", "admin", "Other-Pass-2026"))
        self.assertNotEqual(s.users_digest(), d1)
        tok = s.login("john", "Other-Pass-2026", "10.0.0.5")[0]
        # refused: no admin, losing your own admin role, broken records
        self.assertIn("no admin", s.import_users({"eva": exported["eva"]}, "john"))
        self.assertIn("your own admin", s.import_users({"x1": exported["john"], "eva": exported["eva"]}, "john"))
        bad = json.loads(json.dumps(exported)); bad["eva"]["hash"] = "zz"
        self.assertIn("eva", s.import_users(bad, "john"))
        bad = json.loads(json.dumps(exported)); bad["eva"]["role"] = "root"
        self.assertIn("eva", s.import_users(bad, "john"))
        self.assertEqual(s.users_digest(), s.users_digest())
        # accepted: the same users, the same fingerprint, the old password stops working and its session ends
        self.assertIsNone(s.import_users(exported, "john"))
        self.assertEqual(s.users_digest(), d1)
        self.assertIsNone(s.session(tok))
        self.assertTrue(s.login("eva", "Eva-Viewer-2026", "10.0.0.5")[0])
        self.assertFalse(s.login("john", "Other-Pass-2026", "10.0.0.6")[0])

    def test_last_admin_is_kept(self):
        os.environ["DPW_PASSWORD"] = "First-Admin-1"
        self.assertEqual(self.s.main(["x", "set-user", "boss", "admin"]), 0)
        self.assertIsNotNone(self.s.delete_user("boss"))
        self.assertIsNotNone(self.s.set_user("boss", "viewer"))

    def test_ca_refuses_outside_names(self):
        self.s.ensure_ca(["192.168.2.250"])
        cert, key = os.path.join(self.dir, "tls", "c.pem"), os.path.join(self.dir, "tls", "k.pem")
        self.s.issue_cert(["192.168.2.250"], cert, key)
        ca = self.s.ca_paths()[0]
        self.assertEqual(subprocess.run(["openssl", "verify", "-CAfile", ca, cert], capture_output=True).returncode, 0)
        ext = os.path.join(self.dir, "e.ext")
        open(ext, "w").write("subjectAltName=DNS:www.google.com\n")
        subprocess.run(f"openssl req -new -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout {self.dir}/e.key "
                       f"-out {self.dir}/e.csr -subj /CN=x && openssl x509 -req -in {self.dir}/e.csr -CA {ca} -CAkey {self.s.ca_paths()[1]} "
                       f"-CAcreateserial -days 5 -extfile {ext} -out {self.dir}/e.pem", shell=True, capture_output=True, check=True)
        self.assertNotEqual(subprocess.run(["openssl", "verify", "-CAfile", ca, f"{self.dir}/e.pem"], capture_output=True).returncode, 0)

    @unittest.skipUnless(shutil.which("ssh-keygen"), "needs ssh-keygen")
    def test_signature(self):
        d = self.dir
        subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", f"{d}/k"], check=True)
        open(f"{d}/f", "w").write("payload\n")
        subprocess.run(["ssh-keygen", "-q", "-Y", "sign", "-f", f"{d}/k", "-n", "dpw-release", f"{d}/f"], check=True)
        pub = open(f"{d}/k.pub").read().split()
        open(f"{d}/as", "w").write(f'dpw-release namespaces="dpw-release" {pub[0]} {pub[1]}\n')
        ok = lambda p: subprocess.run(["ssh-keygen", "-Y", "verify", "-f", f"{d}/as", "-I", "dpw-release", "-n", "dpw-release",
                                       "-s", f"{d}/f.sig"], stdin=open(p), capture_output=True).returncode == 0
        self.assertTrue(ok(f"{d}/f"))
        open(f"{d}/g", "w").write("payload plus more\n")
        self.assertFalse(ok(f"{d}/g"))

    def test_mfa(self):
        import time as _t
        os.environ["DPW_PASSWORD"] = "First-Admin-1"
        self.s.main(["x", "set-user", "boss", "admin"])
        secret = "JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP"
        rec = [f"{i:04x}-abcd" for i in range(8)]
        self.assertIsNotNone(self.s.set_mfa("boss", secret, "000000", rec))
        now = _t.time()
        self.assertIsNone(self.s.set_mfa("boss", secret, self.s.totp(secret, int(now // 30)), rec))
        self.assertEqual(self.s.login("boss", "First-Admin-1", "1.1.1.1")[2], "mfa")
        self.assertEqual(self.s.login("boss", "First-Admin-1", "1.1.1.1", "123456")[2], "mfa_wrong")
        used = self.s.totp(secret, int(now // 30))
        self.assertEqual(self.s.login("boss", "First-Admin-1", "1.1.1.1", used)[2], "mfa_wrong", "a code is never accepted twice")
        nxt = self.s.totp(secret, int(now // 30) + 1)
        self.assertIsNotNone(self.s.login("boss", "First-Admin-1", "1.1.1.2", nxt)[0])
        self.assertIsNotNone(self.s.login("boss", "First-Admin-1", "1.1.1.3", rec[3])[0])
        self.assertEqual(self.s.login("boss", "First-Admin-1", "1.1.1.4", rec[3])[2], "mfa_wrong", "a recovery code works once")
        self.assertIsNotNone(self.s.login("boss", "First-Admin-1", "1.1.1.5", mfa=False)[0])
        self.s.mfa_off("boss")
        self.assertIsNotNone(self.s.login("boss", "First-Admin-1", "1.1.1.6")[0])

    def test_totp_rfc6238(self):
        self.assertEqual(self.s.totp("GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ", 1111111109 // 30), "081804")

    def test_qr_scans(self):
        try:
            import cv2
            import numpy as np
        except ImportError:
            self.skipTest("needs opencv")
        spec = importlib.util.spec_from_file_location("dpw_qr", os.path.join(SRC, "bin", "dpw_qr.py"))
        q = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(q)
        uri = self.s.otpauth("john", "JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP")
        m = np.array(q.qr_matrix(uri), dtype=np.uint8)
        img = np.pad((1 - m) * 255, 4, constant_values=255).repeat(8, 0).repeat(8, 1).astype(np.uint8)
        self.assertEqual(cv2.QRCodeDetector().detectAndDecode(img)[0], uri)

    def test_backup_targets(self):
        spec = importlib.util.spec_from_file_location("dpw_backup", os.path.join(SRC, "bin", "dpw_backup.py"))
        b = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(b)
        os.makedirs(os.path.join(self.dir, "conf"), exist_ok=True)
        os.makedirs(os.path.join(self.dir, "www"), exist_ok=True)
        for bad in [{"type": "local", "path": "/etc/cron.d"}, {"type": "rsync", "user": "x", "host": "h;id", "path": "/a"},
                    {"type": "smb", "host": "n", "share": "s", "user": "u", "path": 'a"; !id'}, {"type": "rclone", "remote": "x y"}]:
            with self.assertRaises(ValueError):
                b.clean_targets({"targets": [bad]})
        dest = os.path.join(self.dir, "home", "usb")
        b.LOCAL_ROOTS = (self.dir + "/",)
        t = b.clean_targets({"targets": [{"id": "abcd1234", "type": "local", "name": "usb", "path": dest, "keep": 2,
                                          "encrypt": True, "passphrase": "a-long-passphrase"}]})
        b.save_targets(t)
        self.assertEqual(b.masked(t)["targets"][0]["passphrase"], b.SECRET)
        for d in range(1, 5):
            f = os.path.join(self.dir, f"pi-hole_pi_teleporter_2026-12-0{d}_03-00-00.zip")
            open(f, "wb").write(os.urandom(999))
            r = b.push(f)
        self.assertTrue(r["abcd1234"]["ok"], r)
        self.assertEqual(sorted(os.listdir(dest)), ["pi-hole_pi_teleporter_2026-12-03_03-00-00.zip.enc", "pi-hole_pi_teleporter_2026-12-04_03-00-00.zip.enc"])


if __name__ == "__main__":
    unittest.main()
