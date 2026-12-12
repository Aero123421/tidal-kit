"""Linux x86-64 release smoke tests. Run with python3 tests/integration.py -v."""

import os
from pathlib import Path
import platform
import re
import select
import subprocess
import sys
import tempfile
import time
import unittest

if sys.platform == "linux":
    import fcntl
    import pty
    import struct
    import termios


ROOT = Path(__file__).resolve().parents[1]
BIN = ROOT / "dist/linux-x64/bin"
TIMEOUT = 5


def paste(text):
    return b"\033[200~" + text.encode() + b"\033[201~"


@unittest.skipUnless(sys.platform == "linux" and platform.machine() == "x86_64",
                     "requires the Linux x86-64 release")
class ReleaseTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix="tidal integration ")
        self.addCleanup(tmp.cleanup)
        self.cwd = Path(tmp.name)
        self.master, self.slave = pty.openpty()
        self.addCleanup(os.close, self.master)
        self.addCleanup(os.close, self.slave)
        self.resize(120, 36)
        self.before = termios.tcgetattr(self.slave)
        self.output = bytearray()
        self.cursor = 0

    def resize(self, cols, rows):
        fcntl.ioctl(self.slave, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))

    def start(self, name, first, minimum, *args, color=False):
        # Fail on missing release files instead of testing a fallback executable.
        binary = BIN / name
        self.assertTrue(binary.is_file() and os.access(binary, os.X_OK), str(binary))
        self.color = color
        env = dict(os.environ, TERM="xterm-256color", COLORTERM="truecolor",
                   NO_COLOR="" if color else "1", REDUCE_MOTION="0",
                   TIDAL_REDUCED_MOTION="0" if name == "demo" else "1")
        self.proc = subprocess.Popen(
            ["sh", str(ROOT / "demo.sh"), name, *args], cwd=self.cwd, env=env,
            stdin=self.slave, stdout=self.slave, stderr=self.slave,
        )
        self.addCleanup(self.reap)
        self.expect(first)
        flags = termios.tcgetattr(self.slave)[3]
        self.assertFalse(flags & (termios.ECHO | termios.ICANON | termios.ISIG))
        self.resize(26, 6)
        self.expect(minimum)
        self.resize(120, 36)
        self.expect(first)

    def reap(self):
        if self.proc.poll() is None:
            self.proc.kill()
        self.proc.wait(timeout=TIMEOUT)

    def expect(self, text):
        """Drain output while waiting, including across split PTY reads."""
        token = text.encode()
        deadline = time.monotonic() + TIMEOUT
        while True:
            index = self.output.find(token, self.cursor)
            if index >= 0:
                self.cursor = index + len(token)
                return
            left = deadline - time.monotonic()
            if left <= 0 or not select.select([self.master], [], [], min(left, 0.1))[0]:
                if left > 0 and self.proc.poll() is None:
                    continue
                self.fail(f"Waiting for {text!r}, exit={self.proc.poll()}, "
                          f"output tail={bytes(self.output[-320:])!r}")
            self.output.extend(os.read(self.master, 65536))
            self.assertLess(len(self.output), 4 * 1024 * 1024, "excessive PTY output")

    def command(self, keys, expected):
        # A focus-in report requests a full repaint, so a label can be matched
        # even when a diff would have omitted some unchanged letters.
        packet = keys + b"\033[I"
        self.assertEqual(os.write(self.master, packet), len(packet))
        self.expect(expected)

    def finish(self, keys=b"q"):
        self.assertEqual(os.write(self.master, keys), len(keys))
        self.expect("\033[?1049l")
        self.assertEqual(self.proc.wait(timeout=TIMEOUT), 0)
        self.assertEqual(termios.tcgetattr(self.slave), self.before)
        for mode, on, off in [(1049, "h", "l"), (25, "l", "h"), (7, "l", "h"),
                              (2004, "h", "l"), (1004, "h", "l"),
                              (1006, "h", "l"), (1002, "h", "l")]:
            start = self.output.find(f"\033[?{mode}{on}".encode())
            stop = self.output.find(f"\033[?{mode}{off}".encode())
            self.assertTrue(0 <= start < stop, f"unpaired terminal mode {mode}")
        sgr = re.findall(rb"\033\[([0-9;]*)m", self.output)
        self.assertTrue(sgr)
        if self.color:
            self.assertTrue(any(b"38;2;" in codes for codes in sgr))
            self.assertTrue(any(b"48;2;" in codes for codes in sgr))
        else:
            # NO_COLOR allows emphasis. Check basic, bright, indexed and RGB.
            for codes in set(sgr):
                for value in codes.split(b";"):
                    n = int(value or 0)
                    self.assertFalse(30 <= n <= 49 or 90 <= n <= 107, codes)

    def test_demo(self):
        self.start("demo", "Swell", "54 × 17", color=True)
        # In RGB mode each frame ends with a single standalone SGR reset.
        self.expect("\033[0m")
        self.expect("\033[0m")
        self.command(b" ", "HOLD")
        self.command(paste("q\x03") + b"2", "Trefoil knot")
        self.command(b"\t", "Text playground")
        self.command(b"\x15" + paste("波と風"), "波と風")
        self.finish(b"\x03")

    def test_gallery(self):
        self.start("gallery", "Twilight lake", "52 × 16")
        self.command(b"\t", "Rosette study")
        self.command(b"3", "Beacon settings")
        self.command(b"\r\x15" + paste("灯台"), "灯台")
        self.command(b"\r4", "glow.zig")
        self.command(b"\033[C", "glow.py")
        self.command(b"5", "Virtual log")
        self.command(b"\033[F", "1000000 / 1,000,000")
        self.command(b"?", "Keyboard guide")
        self.command(b"\r1", "Twilight lake")
        self.finish()

    def test_monitor(self):
        self.start("monitor", "CPU busy", "42 × 14")
        # At this width the core list is only present in the expanded view.
        self.resize(60, 18)
        self.expect("tab view  ↑↓ page")
        self.command(b" ", "HOLD")
        self.command(b"\t", "Logical CPUs")
        self.command(b"+", "0.5s")
        self.command(b"\t", "RAM used")
        self.command(b" ", "LIVE")
        self.finish()

    def test_momus(self):
        log = self.cwd / "agents stream.jsonl"
        log.write_bytes(b'{"agent":"Planner","state":"running","text":"Opening"}\n')
        self.start("momus", "Opening", "44 × 14", log.name)
        # Leave the first UTF-8 code point incomplete for one real poll.
        event = '{"agent":"Planner","state":"done","text":"\\n完成"}\n'.encode()
        split = event.index("完".encode()) + 1
        with log.open("ab", buffering=0) as stream:
            stream.write(event[:split])
            self.expect("B pending")
            stream.write(event[split:])
            self.expect("完成")
            stream.write(b'{"agent":"Reviewer","text":"Checked","tokens":738}\n')
            self.expect("Reviewer")
        # Hide the overview's timeline so only a successful T can show it.
        self.resize(90, 18)
        self.expect("tab agent   ↑↓ scroll")
        self.command(b"\t", "738 tokens")
        self.command(b"m", "Source")
        self.command(b"t", "FOLLOW")
        self.command(b"m", "Markdown")
        self.finish()

    def test_editor(self):
        path = self.cwd / "下書き draft.txt"
        original = "\ufeff先頭\r\nOriginalText\r\n".encode()
        path.write_bytes(original)
        self.start("editor", "OriginalText", "28 x 7", path.name)
        self.command(paste("春の海\r\n"), "春の海")
        self.command(b"\x03", "Unsaved changes")
        self.assertEqual(path.read_bytes(), original)
        self.command(b"\x13", "Saved")
        self.finish(b"\x11")
        self.assertEqual(path.read_bytes(), "\ufeff春の海\r\n先頭\r\nOriginalText\r\n".encode())
        self.assertEqual(list(self.cwd.iterdir()), [path])


if __name__ == "__main__":
    unittest.main()
