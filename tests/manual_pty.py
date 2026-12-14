"""Check the installed help command with a terminal separate from the output pipe."""
import os
from pathlib import Path
import signal
import subprocess
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
from integration import ROOT, TIMEOUT, TerminalTest, paste

COMMAND = ["node", str(ROOT / "tools/help.mjs")]


@unittest.skipUnless(sys.platform in ("linux", "darwin"), "requires a PTY")
class Help(TerminalTest):
    def start_reader(self, *args):
        self.color = False
        self.resize(96, 24)
        env = dict(os.environ, TERM="xterm-256color", NO_COLOR="1")
        self.proc = subprocess.Popen(
            [*COMMAND, "--pick", *args], cwd=self.cwd, env=env,
            stdin=self.slave, stdout=subprocess.PIPE, stderr=self.slave,
        )
        self.addCleanup(self.proc.stdout.close)
        self.addCleanup(self.reap)
        self.expect("Tidal Kit")

    def test_select_and_print(self):
        self.start_reader()
        self.expect("docs/README.md")
        os.write(self.master, paste("python pick_many") + b"\r")
        self.expect("from tidal import ")
        self.resize(42, 12)
        self.proc.send_signal(signal.SIGWINCH)
        self.expect("bindings/python/README.md")
        self.finish(b"p")
        result = self.proc.stdout.read()
        expected = subprocess.check_output(
            [*COMMAND, "--print", "python", "pick_many"], timeout=TIMEOUT, cwd=self.cwd)
        self.assertEqual(result, expected)
        self.assertIn(b"from tidal import pick_many", result)
        self.assertNotIn(b"\x1b", result)

    def test_cancel_after_search(self):
        self.start_reader("画像")
        self.expect("画像")
        self.finish(b"q")
        self.assertEqual(self.proc.stdout.read(), b"")


if __name__ == "__main__":
    unittest.main()
