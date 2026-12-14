"""Check SDK compiler selection without running Zig or installing a wheel."""
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
from zig_command import zig_command


class ZigSelector(unittest.TestCase):
    def test_path_precedes_installed_wheel(self):
        # Keep the selected binary when a test changes its working directory.
        binary = Path("local tools/zig")
        with patch("shutil.which", return_value=str(binary)), patch("zig_command.find_spec") as wheel:
            self.assertEqual(zig_command(), [str(binary.absolute())])
            self.assertEqual(zig_command(optional=True), [str(binary.absolute())])
            wheel.assert_not_called()

    def test_wheel_preserves_host_check_isolation(self):
        python = [sys.executable, "-I", "-B", "-X", "utf8"]
        with patch("shutil.which", return_value=None), patch("zig_command.find_spec", return_value=object()):
            self.assertEqual(zig_command(python=python, optional=True), [*python, "-m", "ziglang"])
            self.assertEqual("-I" in zig_command(), bool(sys.flags.isolated))

    def test_no_compiler(self):
        with patch("shutil.which", return_value=None), patch("zig_command.find_spec", return_value=None):
            self.assertIsNone(zig_command(optional=True))
            with self.assertRaisesRegex(SystemExit, "Zig 0.14.1"):
                zig_command()


if __name__ == "__main__":
    unittest.main()
