# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos. MIT licence.
# The committed installer must be exactly what build.py makes from src, and every script must parse.
import glob
import os
import py_compile
import re
import subprocess
import sys
import tempfile
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


class Build(unittest.TestCase):
    def test_installer_is_current(self):
        committed = open(os.path.join(ROOT, "install.sh")).read()
        subprocess.run([sys.executable, os.path.join(ROOT, "build.py")], check=True, capture_output=True)
        self.assertEqual(open(os.path.join(ROOT, "install.sh")).read(), committed, "install.sh is not the output of build.py, run it and commit")

    def test_shell_parses(self):
        for f in glob.glob(os.path.join(ROOT, "src", "bin", "*.sh")) + [os.path.join(ROOT, "install.sh")]:
            self.assertEqual(subprocess.run(["bash", "-n", f]).returncode, 0, f)

    def test_python_compiles(self):
        for f in glob.glob(os.path.join(ROOT, "src", "bin", "*.py")) + [os.path.join(ROOT, "build.py")]:
            py_compile.compile(f, cfile=os.path.join(tempfile.gettempdir(), "x.pyc"), doraise=True)

    def test_release_key_present(self):
        k = open(os.path.join(ROOT, "keys", "release-signing.pub")).read().split()
        self.assertEqual(k[0], "ssh-ed25519")
        self.assertIn(k[1], open(os.path.join(ROOT, "install.sh")).read())

    def test_no_dashes_in_user_text(self):
        # house style: no em dash anywhere, and no en dash joining words in a sentence
        # (an en dash standing alone marks an empty cell, which is fine)
        joined = re.compile("[A-Za-z] \u2013 [A-Za-z]|[A-Za-z]\u2013[A-Za-z]")
        for f in glob.glob(os.path.join(ROOT, "src", "www", "*.html")) + glob.glob(os.path.join(ROOT, "*.md")):
            txt = open(f, encoding="utf-8").read()
            self.assertFalse("\u2014" in txt, f + " has an em dash")
            self.assertIsNone(joined.search(txt), f + " has an en dash between words")

class NoTimeoutOnFunctions(unittest.TestCase):
    def test_timeout_only_runs_programs(self):
        """timeout cannot run a shell function, it fails with No such file or directory. Found by the install test."""
        import glob
        import re
        b = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "src", "bin")
        funcs = set()
        for p in glob.glob(os.path.join(b, "*.sh")):
            funcs |= set(re.findall(r"^\s*([a-z_][a-z0-9_]*)\(\)\s*\{", open(p).read(), re.M))
        self.assertIn("ph", funcs)
        for p in glob.glob(os.path.join(b, "*.sh")):
            for n, line in enumerate(open(p).read().splitlines(), 1):
                for f in re.findall(r"\btimeout\s+(?:-\S+\s+)*\d+[smh]?\s+([a-z_][a-z0-9_]*)", line):
                    self.assertNotIn(f, funcs, f"{os.path.basename(p)} line {n}")


if __name__ == "__main__":
    unittest.main()
