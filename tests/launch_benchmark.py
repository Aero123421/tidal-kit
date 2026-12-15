"""Check the launch experiment without asserting machine-specific timing limits."""
from importlib.util import module_from_spec, spec_from_file_location
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
SPEC = spec_from_file_location("launch", ROOT / "bench/launch.py")
bench = module_from_spec(SPEC)
SPEC.loader.exec_module(bench)


class LaunchBenchmark(unittest.TestCase):
    def setUp(self):
        work = TemporaryDirectory()
        self.addCleanup(work.cleanup)
        root = Path(work.name)
        self.current, self.old = root / "new", root / "old"
        for build in (self.current, self.old):
            (build / "bin").mkdir(parents=True)
            for name in ("a", "b"):
                (build / "bin" / name).write_text(build.name, encoding="ascii")
        self.calls = []

    def launch(self, exe, args, expected=None):
        build = exe.parent.parent.name
        frame = b"\x1b[?1049hDemo\x1b[0m" + (build.encode() if exe.name == "b" else b"")
        if expected is None:
            return frame, (0, 0)  # Calibration must stay out of the samples.
        self.assertEqual(expected, frame)
        self.calls.append(build + "/" + exe.name)
        return frame, (1_000_000 if build == "new" else 2_000_000, 256)

    def measure(self, baseline=None):
        apps = {"a": ([], b"Demo"), "b": ([], b"Demo")}
        with patch.object(bench, "APPS", apps), patch.object(bench, "launch", self.launch):
            return bench.measure(self.current, 2, baseline)

    def test_paired_launches_alternate_and_keep_separate_expected_frames(self):
        result = self.measure(self.old)
        self.assertEqual(self.calls, ["new/a", "old/a", "new/b", "old/b",
                                      "old/b", "new/b", "old/a", "new/a"])
        self.assertEqual(result["sameFirstFrame"], {"a": True, "b": False})
        for name in ("a", "b"):
            self.assertEqual(result["apps"][name]["trials"], [(1_000_000, 256)] * 2)
            self.assertEqual(result["baseline"][name]["p50ms"], 2)

    def test_single_build_keeps_the_original_report(self):
        result = self.measure()
        self.assertEqual(self.calls, ["new/a", "new/b", "new/b", "new/a"])
        self.assertNotIn("baseline", result)
        self.assertNotIn("sameFirstFrame", result)
        self.assertEqual(result["apps"]["a"]["p95ms"], 1)


if __name__ == "__main__":
    unittest.main()
