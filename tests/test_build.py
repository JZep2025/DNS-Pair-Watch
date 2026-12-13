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

if __name__ == "__main__":
    unittest.main()
