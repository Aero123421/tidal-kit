"""The picker uses stderr for its UI when a shell captures stdout."""
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
from integration import ROOT, TerminalTest, paste


@unittest.skipUnless(sys.platform in ("linux", "darwin"), "requires a PTY")
class QuietHours(TerminalTest):
    def launch(self, color=True):
        self.color = color
        self.resize(96, 24)
        env = dict(os.environ, TERM="xterm-kitty", COLORTERM="truecolor")
        env.pop("NO_COLOR", None)
        if not color:
            env["NO_COLOR"] = "1"
        self.proc = subprocess.Popen(
            ["node", str(ROOT / "examples/quiet-hours.mjs")], cwd=self.cwd, env=env,
            stdin=self.slave, stdout=subprocess.PIPE, stderr=self.slave,
        )
        self.addCleanup(self.proc.stdout.close)
        self.addCleanup(self.reap)
        self.expect("Quiet hours")

    def test_clipboard_and_arrow_stream(self):
        self.launch()
        self.finish(paste("23:58-07:20") + b"\t\x1b[1;2C\r")
        self.assertNotIn(b"\x1b_G", self.output)
        self.assertNotIn(b"\x1b[?1016h", self.output)
        self.assertEqual(self.proc.stdout.read(), json.dumps({
            "start": "23:58", "end": "07:21", "durationMinutes": 443, "overnight": True,
        }, separators=(",", ":")).encode() + b"\n")

    def test_invalid_then_resize_then_edit(self):
        self.launch(color=False)
        os.write(self.master, paste("23:45-26:00") + b"\r")
        self.expect("Invalid paste")
        self.resize(13, 4)
        self.proc.send_signal(signal.SIGWINCH)
        self.expect("18 x 5")
        os.write(self.master, b"r\r\x1b[I")
        self.expect("18 x 5")
        self.resize(18, 5)
        self.proc.send_signal(signal.SIGWINCH)
        self.expect("Quiet hours")
        self.finish(b"r0110\t0620\r")
        self.assertEqual(json.load(self.proc.stdout), {
            "start": "01:10", "end": "06:20", "durationMinutes": 310, "overnight": False,
        })

    def test_cancel(self):
        self.launch()
        self.finish(b"\x1b")
        self.assertEqual(self.proc.stdout.read(), b"")

    def test_interrupt(self):
        self.launch()
        self.finish(b"\x03")
        self.assertEqual(self.proc.stdout.read(), b"")


if __name__ == "__main__":
    unittest.main()
