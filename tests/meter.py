"""Check a binary pipeline with independent file, pipe and PTY diagnostics."""
import argparse
import os
from pathlib import Path
import subprocess
import sys
import time
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
from integration import ROOT, TIMEOUT, TerminalTest

if sys.platform in ("linux", "darwin"):
    import termios

DATA = bytes(range(256)) * 263 + b"\x1b[2J\r\n\0"
# Keep timed writes within PIPE_BUF. Large writes can be sampled halfway through.
CHUNK = DATA[:512]
BINARY = "meter.exe" if sys.platform == "win32" else "meter"
EXE = ROOT / "zig-out/bin" / BINARY


class Copy(unittest.TestCase):
    def check_pipe(self, source, *args):
        result = subprocess.run([EXE, *args], input=source, capture_output=True, timeout=TIMEOUT)
        self.assertEqual(result.stdout, source)
        self.assertNotIn(b"\x1b", result.stderr)
        return result

    def test_raw_bytes_and_plain_summary(self):
        for data in (b"", b"\0", DATA, DATA * 17):
            result = self.check_pipe(data, "--label", "海辺", "--total", str(len(data)))
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stderr, f"海辺  {len(data)} bytes\n".encode())

    def test_wrong_total_never_stops_copying(self):
        for expected in (0, len(DATA) - 1, len(DATA) + 1, 2**64 - 1):
            result = self.check_pipe(DATA, "--total", str(expected))
            self.assertEqual(result.returncode, 1)
            self.assertEqual(result.stderr, f"Transfer  {len(DATA)} bytes  expected {expected}\n".encode())

    def test_label_keeps_the_summary_on_one_line(self):
        result = self.check_pipe(DATA, "--label", "\x1b[2J\nok\r")
        self.assertEqual(result.returncode, 0)
        self.assertEqual(result.stderr, f"�[2J�ok�  {len(DATA)} bytes\n".encode())

    def test_help_and_bad_arguments_do_not_consume_the_pipeline(self):
        result = subprocess.run([EXE, "-h"], input=DATA, capture_output=True, timeout=TIMEOUT, check=True)
        self.assertTrue(result.stdout.startswith(b"Usage: meter"))
        self.assertEqual(result.stderr, b"")
        for args in (("--label", "x" * 129), ("--total", "-1"), ("--total", "1_0"),
                     ("--total", str(2**64)), ("--label", ""), ("--total", "1", "--total", "2")):
            result = subprocess.run([EXE, *args], input=DATA, capture_output=True, timeout=TIMEOUT)
            self.assertEqual(result.returncode, 2, args)
            self.assertEqual(result.stdout, b"")

    @unittest.skipUnless(sys.platform == "linux", "requires /dev/full")
    def test_failed_output_is_not_success(self):
        with open("/dev/full", "wb") as full:
            result = subprocess.run([EXE], input=DATA, stdout=full, stderr=subprocess.PIPE, timeout=TIMEOUT)
            self.assertEqual(result.returncode, 1)
            self.assertNotIn(b"bytes", result.stderr)
            result = subprocess.run([EXE], input=DATA, stdout=subprocess.PIPE, stderr=full, timeout=TIMEOUT)
            self.assertEqual(result.returncode, 1)
            self.assertEqual(result.stdout, DATA)


@unittest.skipUnless(sys.platform in ("linux", "darwin"), "requires a PTY")
class Status(TerminalTest):
    def test_no_raw_copy_from_or_into_terminal(self):
        for source, dest in ((self.slave, subprocess.PIPE), (subprocess.DEVNULL, self.slave)):
            result = subprocess.run([EXE], stdin=source, stdout=dest, stderr=subprocess.PIPE, timeout=TIMEOUT)
            self.assertEqual(result.returncode, 2)
            self.assertIn(b"redirect both", result.stderr)
            self.assertEqual(termios.tcgetattr(self.slave), self.before)

    def launch(self, *args, term="xterm-256color"):
        self.resize(86, 6)
        dest = self.cwd / "dest"
        env = dict(os.environ, TERM=term, COLORTERM="truecolor", TIDAL_REDUCED_MOTION="0", REDUCE_MOTION="0")
        with dest.open("wb") as file:
            self.proc = subprocess.Popen([EXE, *args], stdin=subprocess.PIPE, stdout=file, stderr=self.slave,
                                         cwd=self.cwd, env=env)
        self.addCleanup(self.proc.stdin.close)
        self.addCleanup(self.reap)
        self.copied = bytearray()

    def chunk(self):
        # Wait past the 100 ms sample interval before releasing each chunk.
        time.sleep(.15 if self.copied else .35)
        self.proc.stdin.write(CHUNK)
        self.proc.stdin.flush()
        self.copied.extend(CHUNK)
        self.assertEqual(termios.tcgetattr(self.slave), self.before)

    def complete(self):
        self.proc.stdin.close()
        self.expect(f"Transfer  {len(self.copied)} bytes")
        self.assertEqual(self.proc.wait(timeout=TIMEOUT), 0)
        self.assertEqual(termios.tcgetattr(self.slave), self.before)
        self.assertEqual((self.cwd / "dest").read_bytes(), self.copied)
        self.assertNotIn(b"\x1b[?", self.output)  # no alternate screen, mouse, cursor hide or queries

    def test_resize_while_copying_preserves_the_binary_output(self):
        self.launch("--total", str(len(CHUNK) * 4))
        self.chunk()
        self.expect("25%")
        self.resize(8, 1)
        self.chunk()
        self.expect("\x1b[J")
        self.resize(40, 1)
        self.chunk()
        self.expect("Transfer")
        self.resize(84, 8)
        self.chunk()
        self.expect("100%")
        self.complete()

    def test_plain_and_dumb_skip_intermediate_frames(self):
        for args, term in ((("--plain",), "xterm"), ((), "dumb")):
            self.output.clear()
            self.cursor = 0
            self.launch(*args, term=term)
            self.chunk()
            self.complete()
            self.assertNotIn(b"\x1b", self.output)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument("--prefix", type=Path, default=ROOT / "zig-out")
    opts, rest = parser.parse_known_args()
    EXE = opts.prefix.resolve() / "bin" / BINARY
    unittest.main(argv=[__file__, *rest])
