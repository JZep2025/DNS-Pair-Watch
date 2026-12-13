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


if __name__ == "__main__":
    unittest.main()
