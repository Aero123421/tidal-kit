"""Check SDK tool selection without running Zig or installing a wheel."""
import os
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
import host_check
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

    def test_temporary_host_checks_keep_relative_tool_directories(self):
        relative = os.path.join(".", "SDK tools")
        with TemporaryDirectory() as temp, patch.dict(os.environ, PATH=relative):
            with patch("host_check.subprocess.run") as run:
                run.return_value.stdout = b""
                host_check.inspect_release(Path(temp))
            self.assertEqual(os.environ["PATH"], relative)
            run.assert_called()
            for call in run.call_args_list:
                self.assertEqual(call.kwargs["cwd"], Path(temp))
                self.assertEqual(call.kwargs["env"]["PATH"], os.path.abspath(relative))


if __name__ == "__main__":
    unittest.main()
