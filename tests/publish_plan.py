"""Offline fixtures for clean releases, partial uploads and conflicting registries."""
from base64 import b64encode
from hashlib import sha512
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from publish_plan import NPM, TARGETS, candidate, pending, sdk_version
from release_manifest import digest_file, write_manifest

REV = "ef" * 20
VERSION = sdk_version()


class Registry(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.directory = Path(tmp.name)
        self.node = [f"{name}-{VERSION}.tgz" for name in NPM]
        self.wheels = [f"tidal_kit-{VERSION}-py3-none-{tag}.whl" for tag in (
            "manylinux2014_x86_64.manylinux_2_17_x86_64", "manylinux2014_aarch64.manylinux_2_17_aarch64",
            "macosx_13_0_arm64", "win_amd64")]
        names = [*self.node, *self.wheels, "tidal-kit.zip", "install-tidal.py",
                 f"TidalKit-{VERSION}.zip", f"tidal-{VERSION}.tar.gz"]
        names += [f"tidal-kit-{k}-{VERSION}.tar.gz" for k in ("site", "channels")]
        names += [f"tidal-kit-{k}-{VERSION}-{t}.tar.gz" for k in ("rust", "go", "c")
                  for t in TARGETS | ({"portable"} if k != "c" else set())]
        for name in names:
            entry = self.directory / name
            entry.write_bytes(name.encode())
            (self.directory / (name + ".sha256")).write_bytes(f"{digest_file(entry)}  {name}\n".encode())
        self.index = write_manifest(self.directory, VERSION, REV)
        self.assertEqual(self.index, candidate(self.directory, REV))

    def test_wrong_revision_and_pin(self):
        with self.assertRaises(ValueError):
            candidate(self.directory, "8" * 40)
        with self.assertRaises(ValueError):
            candidate(self.directory, REV, "2" * 64)

    def test_partial_npm(self):
        self.assertEqual(pending("npm", self.directory, self.index, lambda _: None), self.node)
        digest = "sha512-" + b64encode(sha512(self.node[0].encode()).digest()).decode()
        existing = {"dist": {"integrity": digest}}
        def lookup(url):
            return existing if "/tidal-kit/" in url else None
        self.assertEqual(pending("npm", self.directory, self.index, lookup), self.node[1:])
        with self.assertRaises(ValueError):
            pending("npm", self.directory, self.index, lambda _: existing)

    def test_partial_pypi(self):
        urls = [dict(filename=name, yanked=False, digests=dict(sha256=digest_file(self.directory / name)))
                for name in self.wheels]
        def plan():
            return pending("pypi", self.directory, self.index, lambda _: {"urls": urls})
        self.assertEqual(plan(), [])
        urls.pop()
        self.assertEqual(plan(), [self.wheels[-1]])
        urls[0]["yanked"] = True
        with self.assertRaises(ValueError):
            plan()
        urls[0]["yanked"] = False
        urls[0]["digests"]["sha256"] = "9" * 64
        with self.assertRaises(ValueError):
            plan()


if __name__ == "__main__":
    unittest.main()
