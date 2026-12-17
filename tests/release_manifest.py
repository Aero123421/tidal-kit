"""Offline release catalog tests. Run with python3 tests/release_manifest.py."""
from hashlib import sha256
import json
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

TOOLS = Path(__file__).resolve().parents[1] / "tools"
sys.path.insert(0, str(TOOLS))
from release_manifest import verify_download, verify_manifest, write_manifest

PACKAGES = {
    "TidalKit-1.0.0.zip": None,
    "tidal-kit-1.0.0.tgz": None,
    "tidal-kit-c-1.0.0-linux-x64.tar.gz": "linux-x64",
    "tidal_kit-1.0.0-py3-none-win_amd64.whl": "windows-x64",
    "tidal_kit-1.0.0-py3-none-manylinux2014_aarch64.manylinux_2_17_aarch64.whl": "linux-arm64",
    "tidal_kit-1.0.0-py3-none-manylinux2014_x86_64.manylinux_2_17_x86_64.whl": "linux-x64",
    "tidal_kit-1.0.0-py3-none-macosx_14_0_arm64.whl": "macos-arm64",
}


def stage(directory, packages, data=b"release"):
    directory.mkdir()
    for name in packages:
        (directory / name).write_bytes(data)
        checksum = f"{sha256(data).hexdigest()}  {name}\n"
        (directory / (name + ".sha256")).write_bytes(checksum.encode())
    return write_manifest(directory, "1.0.0", "123abcd")


class ReleaseManifest(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.kit = self.root / "release kit"
        self.index = stage(self.kit, PACKAGES)
        self.sums = (self.kit / "SHA256SUMS").read_bytes()
        self.pin = sha256(self.sums).hexdigest()

    def test_catalog(self):
        self.assertEqual(verify_manifest(self.kit, sha256=self.pin), self.index)
        self.assertEqual({a["name"]: a["platform"] for a in self.index["artifacts"]}, PACKAGES)
        sbom = json.loads((self.kit / "sbom.cdx.json").read_bytes())
        self.assertEqual(sbom["bomFormat"], "CycloneDX")
        inventory = {c["name"]: c["hashes"][0]["content"] for c in sbom["components"] if "hashes" in c}
        self.assertEqual(inventory, {a["name"]: a["sha256"] for a in self.index["artifacts"]})
        expected = "".join(f"{sha256(p.read_bytes()).hexdigest()}  {p.name}\n"
                           for p in sorted(self.kit.iterdir(), key=lambda item: item.name) if p.name != "SHA256SUMS")
        self.assertEqual(self.sums, expected.encode())
        other = self.root / "other"
        stage(other, reversed(PACKAGES))
        self.assertEqual((other / "SHA256SUMS").read_bytes(), self.sums)
        with self.assertRaises(ValueError):
            write_manifest(self.kit, "1.0.0", "123abcd")

    def test_one_download(self):
        archive = self.root / "海 view-node.zip"
        archive.write_bytes(b"demo")
        pin = sha256(b"demo").hexdigest()
        self.assertIn("digest pinned", verify_download(archive, sha256=pin))
        with self.assertRaisesRegex(ValueError, "Supply"):
            verify_download(archive)
        sidecar = self.root / (archive.name + ".sha256")
        sidecar.write_bytes(f"{pin}  {archive.name}\n".encode())
        self.assertIn("consistency only", verify_download(archive))
        archive.write_bytes(b"dE mo")
        with self.assertRaisesRegex(ValueError, "mismatch"):
            verify_download(archive)
        with self.assertRaisesRegex(ValueError, "trusted digest"):
            verify_download(archive, sha256=pin)

    def test_missing_and_changed_files(self):
        for path in list(self.kit.iterdir()):
            with self.subTest(path=path.name):
                data = path.read_bytes()
                path.unlink()
                with self.assertRaises(ValueError):
                    verify_manifest(self.kit)
                path.write_bytes(b"!" + data[1:])
                with self.assertRaises(ValueError):
                    verify_manifest(self.kit)
                path.write_bytes(data + b" ")
                with self.assertRaises(ValueError):
                    verify_manifest(self.kit)
                path.write_bytes(data)

    def test_unexpected_entries(self):
        for name in [".hidden", "extra.zip", "extra.zip.sha256", "extra", "bad name"]:
            with self.subTest(name=name):
                path = self.kit / name
                path.touch()
                with self.assertRaises(ValueError):
                    verify_manifest(self.kit)
                path.unlink()
        (self.kit / "directory").mkdir()
        with self.assertRaises(ValueError):
            verify_manifest(self.kit)

    def test_case_collision(self):
        # Case-insensitive filesystems alias both spellings to the same file.
        # Feed the verifier two separate directory entries on every host.
        alias = self.root / "release.JSON"
        alias.write_bytes((self.kit / "release.json").read_bytes())
        entries = [*self.kit.iterdir(), alias]
        with patch.object(Path, "iterdir", return_value=iter(entries)):
            with self.assertRaisesRegex(ValueError, "case collision"):
                verify_manifest(self.kit)
        # A catalog with only the wrong spelling must also be rejected.
        (self.kit / "release.json").unlink()
        alias.rename(self.kit / alias.name)
        with self.assertRaisesRegex(ValueError, "missing release metadata"):
            verify_manifest(self.kit)

    def test_only_sidecars_updated(self):
        for name in ["extra.zip", next(iter(PACKAGES))]:
            with self.subTest(name=name):
                path = self.kit / name
                sidecar = self.kit / (name + ".sha256")
                path.write_bytes(b"new")
                sidecar.write_bytes(f"{sha256(b'new').hexdigest()}  {name}\n".encode())
                with self.assertRaisesRegex(ValueError, "release.json"):
                    verify_manifest(self.kit)
                path.unlink()
                sidecar.unlink()

    def test_symlink(self):
        path = self.kit / "release.json"
        real = path.rename(self.root / "real")
        try:
            path.symlink_to(real)
        except (OSError, NotImplementedError):
            self.skipTest("symlink creation unavailable")
        with self.assertRaises(ValueError):
            verify_manifest(self.kit)

    def test_replacement(self):
        other = self.root / "other"
        stage(other, PACKAGES, data=b"replace")
        verify_manifest(other)
        with self.assertRaises(ValueError):
            verify_manifest(other, sha256=self.pin)
        for kit, status in [(self.kit, 0), (other, 1)]:
            proc = subprocess.run([sys.executable, TOOLS / "release_manifest.py", kit,
                                   "--sha256", self.pin], capture_output=True)
            self.assertEqual(proc.returncode, status, proc.stderr)


if __name__ == "__main__":
    unittest.main()
