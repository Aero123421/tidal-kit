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
        scripts = {"tools/verify.py", "tools/host_check.py", "tools/zig_command.py"}
        for name in sorted(verify.required_files()):
            content = (ROOT / name).read_bytes() if name in scripts else name.encode()
            lines.append(f"{sha256(content).hexdigest()}  {name}\n")
            for root in (self.sdk, self.other):
                file = root / name
                file.parent.mkdir(exist_ok=True, parents=True)
                file.write_bytes(content)
        self.manifest.write_text("".join(lines), encoding="utf-8")
        for target in verify.STATIC_TARGETS:
            (self.other / "dist" / target / "lib/pixel.wasm").write_bytes(b"bindings/js/pixel.wasm")

    def run_tool(self, script, *args, status):
        result = subprocess.run([sys.executable, "-I", "-X", "utf8", script, *args], cwd=self.sdk.parent,
                                capture_output=True, encoding="utf-8", timeout=20)
        self.assertEqual(result.returncode, status, result)
        self.assertNotIn("Traceback", result.stderr)
        return result

    def check(self, *args, status=1):
        result = self.run_tool(self.script, *args, status=status)
        return result.stderr if status else result.stdout

    def compare(self, *args, status=0):
        result = self.run_tool(self.sdk / "tools/host_check.py", "--compare", *args, status=status)
        if status == 2:
            self.assertEqual(result.stdout, "")
            return result.stderr
        return json.loads(result.stdout)

    def reports(self):
        hosts = {"linux-x64": ("linux", "x86_64"), "linux-arm64": ("linux", "aarch64"),
                 "macos-arm64": ("darwin", "arm64"), "windows-x64": ("win32", "amd64")}
        checks = {name: {"status": "pass"} for name in ("manifest", "native", "console", "compat", "session")}
        paths = []
        for target, (system, arch) in hosts.items():
            report = {"schema": 1, "status": "pass", "target": target, "os": system, "arch": arch,
                      "manifest_sha256": sha256(self.manifest.read_bytes()).hexdigest(), "checks": checks}
            path = self.sdk.parent / f"照合 {target}.json"
            path.write_bytes(json.dumps(report).encode())
            paths.append(path)
        return paths

    def test_host_coverage(self):
        paths = self.reports()
        complete = self.compare(*paths, "--require-all")
        self.assertEqual(complete["status"], "pass")
        self.assertEqual(complete["targets"], dict.fromkeys(verify.STATIC_TARGETS, "pass"))
        self.assertEqual(complete["manifest_sha256"], sha256(self.manifest.read_bytes()).hexdigest())
        one = self.compare(paths[0])
        self.assertEqual(one["status"], "partial")
        self.assertEqual(one["targets"]["windows-x64"], "missing")
        self.assertEqual(one, self.compare(paths[0], "--require-all", status=1))

    def test_partial_or_failed_host(self):
        paths = self.reports()
        report = json.loads(paths[0].read_bytes())
        for outcome, state, code in [("skipped", "partial", 0), ("fail", "fail", 1)]:
            report["status"] = state
            report["checks"]["compat"]["status"] = outcome
            paths[0].write_bytes(json.dumps(report).encode())
            result = self.compare(*paths, status=code)
            self.assertEqual(result["status"], state)
            self.assertEqual(result["targets"]["linux-x64"], state)
            self.assertEqual(result, self.compare(*paths, "--require-all", status=1))

    def test_mixed_or_duplicate_host_reports(self):
        path = self.reports()[0]
        self.assertIn("only one report", self.compare(path, path, status=2))
        self.assertIn("only one report", self.compare(path, "--compare", path, status=2))
        report = json.loads(path.read_bytes())
        for key, value, text in [("target", "macos-arm64", "OS and architecture"),
                                 ("manifest_sha256", "0" * 64, "different SDK manifest"),
                                 ("schema", 5, "schema 1"), ("checks", {}, "five check results"),
                                 ("status", "partial", "disagrees")]:
            path.write_bytes(json.dumps({**report, key: value}).encode())
            self.assertIn(text, self.compare(path, status=2))
        path.write_bytes(b"{")
        self.assertIn(path.name, self.compare(path, status=2))

    def test_compare_rechecks_installed_bytes(self):
        paths = self.reports()
        (self.sdk / "dist/windows-x64/bin/tidal.dll").write_bytes(b"changed")
        self.assertIn("Checksum mismatch", self.compare(*paths, status=2))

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
