"""Exercise the standalone SDK verifier with two tiny, non-executable trees."""
from hashlib import sha256
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
import verify


class Rebuild(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="Tidal builds ")
        self.addCleanup(temp.cleanup)
        self.sdk = Path(temp.name) / "sdk"
        self.other = Path(temp.name) / "build"
        self.script = self.sdk / "tools/verify.py"
        self.manifest = self.sdk / "SHA256SUMS"
        lines = []
        for name in sorted(verify.required_files()):
            content = (ROOT / name).read_bytes() if name == "tools/verify.py" else name.encode()
            lines.append(f"{sha256(content).hexdigest()}  {name}\n")
            for root in (self.sdk, self.other):
                file = root / name
                file.parent.mkdir(exist_ok=True, parents=True)
                file.write_bytes(content)
        self.manifest.write_text("".join(lines), encoding="utf-8")
        for target in verify.STATIC_TARGETS:
            (self.other / "dist" / target / "lib/pixel.wasm").write_bytes(b"bindings/js/pixel.wasm")

    def check(self, *args, status=1):
        result = subprocess.run([sys.executable, "-I", self.script, *args], cwd=self.sdk.parent,
                                capture_output=True, encoding="utf-8", timeout=20)
        self.assertEqual(result.returncode, status, result)
        self.assertNotIn("Traceback", result.stderr)
        return result.stderr if status else result.stdout

    def test_valid(self):
        self.assertIn("PASS SHA256", self.check("--files-only", status=0))
        self.assertIn("outputs match", self.check("--compare-build", self.other, status=0))

    def test_report_covers_all_outputs_without_overwriting(self):
        report = self.sdk.parent / "照合 results.json"
        args = ("--compare-build", self.other, "--report", report)
        self.check(*args, status=0)
        raw = report.read_bytes()
        data = json.loads(raw)
        self.assertEqual((data["schema"], data["status"]), (1, "pass"))
        self.assertEqual(data["manifest_sha256"], sha256(self.manifest.read_bytes()).hexdigest())
        names = set(verify.native_outputs()) | set(verify.WEB_OUTPUTS)
        copies = {f"dist/{target}/lib/pixel.wasm" for target in verify.STATIC_TARGETS}
        self.assertEqual(set(data["outputs"]), names | copies)
        for name, item in data["outputs"].items():
            self.assertEqual(item["sdk_path"], "bindings/js/pixel.wasm" if name in copies else name)
            self.assertEqual(item["sha256"], sha256((self.other / name).read_bytes()).hexdigest())
        report.write_bytes(b"existing data")
        self.check(*args)
        self.assertEqual(report.read_bytes(), b"existing data")
        self.assertIn("--report requires", self.check("--report", report, status=2))

    def test_missing_library_in_manifest(self):
        name = "dist/windows-x64/bin/tidal_pixels.dll"
        lines = self.manifest.read_text(encoding="utf-8").splitlines(True)
        self.manifest.write_text("".join(line for line in lines if name not in line), encoding="utf-8")
        self.assertIn("Incomplete release manifest: " + name, self.check("--files-only"))

    def test_different_outputs(self):
        (self.other / "dist/macos-arm64/lib/libtidal.dylib").unlink()
        (self.other / "TidalKit.html").write_bytes(b"old")
        (self.other / "bindings/js/tidal.wasm").write_bytes(b"old")
        (self.other / "dist/linux-x64/lib/pixel.wasm").write_bytes(b"old")
        report = self.sdk.parent / "mismatch.json"
        errors = self.check("--compare-build", self.other, "--report", report)
        self.assertFalse(report.exists())
        self.assertIn("libtidal.dylib (missing", errors)
        self.assertIn("TidalKit.html (different bytes)", errors)
        self.assertIn("tidal.wasm (different bytes)", errors)
        self.assertIn("linux-x64/lib/pixel.wasm (different bytes)", errors)

    def test_self_comparison_and_incompatible_options(self):
        self.assertIn("separate build", self.check("--compare-build", self.sdk))
        self.assertIn("require native tests", self.check("--compare-build", self.other, "--terminal", status=2))

    def test_changed_sdk(self):
        (self.sdk / "dist/linux-arm64/include/tidal.h").write_bytes(b"old")
        self.assertIn("Checksum mismatch", self.check("--compare-build", self.other))


if __name__ == "__main__":
    unittest.main()
