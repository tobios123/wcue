"""python -m unittest tools/test_release_sign.py (in firmware/wcue_box)"""
import os
import sys
import tempfile
import unittest
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import release_sign as rs
from cryptography.hazmat.primitives.asymmetric import ec

FW = b"\xe9" + b"firmware" * 100


class ReleaseSign(unittest.TestCase):
    def setUp(self):
        self.t = tempfile.TemporaryDirectory()
        self.key = ec.generate_private_key(ec.SECP256R1())
        self.out = os.path.join(self.t.name, "out")

    def tearDown(self):
        self.t.cleanup()

    def web(self, *names):
        self.zips = getattr(self, "zips", 0) + 1  # each its own file
        p = os.path.join(self.t.name, f"web{self.zips}.zip")
        with zipfile.ZipFile(p, "w") as z:
            for n in names:
                z.writestr(n, "content of " + n)
        return p

    def make(self, **k):
        return rs.make(self.key, k.get("version", "2.1.0"), k.get("fw", FW),
                       k.get("web") or self.web("index.html", "main.dart.js.gz"), self.out, k.get("channel", "stable"), one_file=k.get("one_file", False))

    def test_made_and_checked(self):
        self.make()
        m = rs.check(self.key.public_key(), self.out)
        self.assertEqual("2.1.0", m["version"])
        self.assertEqual(2, len(m["www"]))

    def test_one_file(self):
        self.make(one_file=True)
        self.assertEqual({rs.PACK, rs.NAME}, set(os.listdir(self.out)))
        m = rs.check(self.key.public_key(), self.out)
        self.assertNotIn("file", m["fw"])  # what an older box refuses it by
        pack = rs.read(os.path.join(self.out, rs.PACK))
        w = {w["path"]: pack[w["at"]:w["at"] + w["size"]] for w in m["www"]}
        self.assertEqual({"/index.html": b"content of index.html", "/main.dart.js.gz": b"content of main.dart.js.gz"}, w)
        self.assertEqual(FW, pack[:m["fw"]["size"]])
        with open(os.path.join(self.out, rs.PACK), "r+b") as f:
            f.seek(m["www"][1]["at"])
            f.write(b"x")
        with self.assertRaisesRegex(ValueError, rs.PACK):
            rs.check(self.key.public_key(), self.out)

    def test_another_key(self):
        self.make()
        with self.assertRaisesRegex(ValueError, "signature"):
            rs.check(ec.generate_private_key(ec.SECP256R1()).public_key(), self.out)

    def test_changed_manifest_or_file(self):
        self.make()
        with open(os.path.join(self.out, "firmware.bin"), "ab") as f:
            f.write(b"x")
        with self.assertRaisesRegex(ValueError, "firmware.bin"):
            rs.check(self.key.public_key(), self.out)
        p = os.path.join(self.out, rs.NAME)
        with open(p, "rb") as f:
            raw = f.read()
        with open(p, "wb") as f:
            f.write(raw.replace(b"2.1.0", b"2.9.0"))
        with self.assertRaisesRegex(ValueError, "signature"):
            rs.check(self.key.public_key(), self.out)

    def test_private_library_refused(self):
        with self.assertRaisesRegex(ValueError, "private"):
            self.make(web=self.web("index.html", "assets/assets/library/library.local.json.gz.gz"))
        self.assertFalse(os.path.exists(self.out))

    def test_refused(self):
        for k in ({"version": "2.1"}, {"version": "2.1.0-test.1"}, {"channel": "test"}, {"fw": b"no app"}, {"web": self.web("main.dart.js.gz")}):
            with self.assertRaises(ValueError):
                self.make(**k)

    def test_key_not_in_git(self):
        os.mkdir(os.path.join(self.t.name, ".git"))
        with self.assertRaises(SystemExit):
            rs.keygen(os.path.join(self.t.name, "k.pem"), "x")


if __name__ == "__main__":
    unittest.main()
