"""Exercise the command palette in an isolated POSIX terminal."""
import os
from pathlib import Path
import subprocess
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
from integration import ROOT, TerminalTest, paste

binary = ROOT / "zig-out/bin/commands"


class Commands(TerminalTest):
    def setUp(self):
        super().setUp()
        self.color = False
        self.resize(60, 12)
        self.proc = subprocess.Popen([binary], cwd=self.cwd, stdin=self.slave,
                                     stdout=self.slave, stderr=self.slave,
                                     env=dict(os.environ, NO_COLOR="1", TERM="xterm-256color"))
        self.addCleanup(self.reap)
        self.expect("Ctrl+P Commands")
        self.command(b"\x10", "Search commands")

    def test_disabled_alias_and_paste(self):
        self.command(paste("export") + b"\r", "Connect a workspace to export")
        self.command(b"\x15" + paste("show log"), "Show activity")
        self.command(paste("\r\x1b\x03") + b"\r", "Input rejected")
        self.command(b"\x7f\r", "Activity  /  Build passed")
        self.finish(b"\x1b")

    def test_narrow_resize_and_dismiss(self):
        self.resize(16, 4)
        self.expect("Search comm")
        self.command(b"log\r", "Activity")
        self.resize(60, 12)
        self.expect("Ctrl+P Commands")
        self.command(b"\x10", "Search commands")
        os.write(self.master, b"\x1b")
        self.expect("Ctrl+P Commands")
        self.finish(b"\x1b")


if __name__ == "__main__":
    if len(sys.argv) > 1 and not sys.argv[1].startswith("-"):
        binary = Path(sys.argv.pop(1)).resolve()
    unittest.main()
