"""Drive three ordinary applications with no ticks, including loss of focus."""
import argparse
from hashlib import sha256
import os
from pathlib import Path
import select
import signal
import subprocess
import sys
import termios
import unittest

from choose import ATTACH
from cli_examples import build
from integration import ROOT, TIMEOUT, TerminalTest, paste
from native_apps import TARGET

prefix = ROOT / "dist" / (TARGET or "linux-x64")
static = False
PAYLOAD = bytes(range(256)) * 16_385 + "日本語".encode()


def setUpModule():
    global env, clients
    env, clients = build("worker", prefix, static)


class Hash:
    def launch(self, data, *, size=0):
        path = self.cwd / "資料.bin"
        with path.open("wb") as sink:
            sink.write(data)
            if size:
                sink.truncate(size)
        self.resize(67, 5)
        with path.open("rb") as src:
            self.proc = subprocess.Popen(
                [sys.executable, "-c", ATTACH, str(self.slave), clients[self.name]],
                cwd=self.cwd, env=env, stdin=src, stdout=subprocess.PIPE,
                stderr=subprocess.PIPE, pass_fds=(self.slave,), start_new_session=True)
        self.addCleanup(self.reap)
        self.expect("Ready")
        self.assertFalse(termios.tcgetattr(self.slave)[3] & (termios.ECHO | termios.ICANON))

    def collect(self, key=b"", status=0):
        if key:
            self.assertEqual(os.write(self.master, key), len(key))
        self.expect("\033[?25h")
        out, err = self.proc.communicate(timeout=TIMEOUT)
        self.assertEqual(self.proc.returncode, status, err)
        self.assertEqual(termios.tcgetattr(self.slave), self.before)
        self.assertNotIn(b"\033[?1049h", self.output, "inline mode opened the alternate screen")
        self.assertIn(b"\033[?2004l", self.output)
        if status == 0:
            self.assertFalse(err)
        return out, err

    def test_snapshot(self):
        frame = subprocess.run([clients[self.name], "--snapshot"], env=env, stdin=subprocess.DEVNULL,
                               capture_output=True, start_new_session=True, check=True, timeout=TIMEOUT)
        self.assertEqual((frame.stdout, frame.stderr), (b"Ready   Enter hash   Esc cancel".ljust(60), b""))

    def test_completion_while_unfocused(self):
        self.launch(PAYLOAD)
        self.assertEqual(self.collect(b"\033[O\r")[0], sha256(PAYLOAD).hexdigest().encode() + b"\n")

    def test_empty_file(self):
        self.launch(b"")
        self.assertEqual(self.collect(b"\r")[0], sha256(b"").hexdigest().encode() + b"\n")

    def test_cancel_before_start(self):
        self.launch(b"never start")
        os.write(self.master, paste("\r"))
        self.assertFalse(select.select([self.proc.stdout], [], [], 0.05)[0])
        self.assertEqual(self.collect(b"\033")[0], b"")

    def test_cancel_after_producer_starts(self):
        # A sparse regular file keeps hashing in progress until the first
        # progress frame even on hosts with hardware SHA acceleration.
        self.launch(b"", size=512 * 1024 * 1024)
        os.write(self.master, b"\033[O\r")
        self.expect("SHA-256")
        self.assertEqual(self.collect(b"\003")[0], b"")

    def test_cancel_queued_after_enter(self):
        self.launch(PAYLOAD)
        self.assertEqual(self.collect(b"\033[O\r\003")[0], b"")


class Zig(Hash, TerminalTest):
    name = "zig"


class Go(Hash, TerminalTest):
    name = "go"

    def test_cancel_idle_context_after_blur(self):
        self.launch(b"never start")
        os.write(self.master, b"\033[O")
        self.assertFalse(select.select([self.proc.stdout], [], [], 0.05)[0])
        self.proc.send_signal(signal.SIGTERM)
        out, err = self.collect(status=1)
        self.assertFalse(out)
        self.assertIn(b"context canceled", err)


class Rust(TerminalTest):
    def launch(self):
        self.resize(60, 5)
        self.proc = subprocess.Popen(
            [clients["rust"], "--exit-on-done"], cwd=self.cwd, env=env,
            stdin=self.slave, stdout=self.slave, stderr=self.slave)
        self.addCleanup(self.reap)
        self.expect("Ready")

    def verify_restore(self):
        self.expect("\033[?1049l")
        self.assertEqual(self.proc.wait(timeout=TIMEOUT), 0)
        self.assertEqual(termios.tcgetattr(self.slave), self.before)

    def test_completion_while_unfocused(self):
        self.launch()
        os.write(self.master, b"\033[O\r")
        self.verify_restore()
        self.expect("Done   9592 primes through 100000")

    def test_cancel_before_start(self):
        self.launch()
        os.write(self.master, b"\033[Oq")
        self.verify_restore()
        self.assertNotIn(b"Done", self.output)

    def test_cancel_queued_after_enter(self):
        self.launch()
        os.write(self.master, b"\033[O\r\003")
        self.verify_restore()
        self.assertNotIn(b"Done", self.output)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prefix", type=Path, default=prefix)
    parser.add_argument("--static", action="store_true", help="link against the SDK archive")
    options, remaining = parser.parse_known_args()
    prefix = options.prefix.resolve()
    static = options.static
    unittest.main(argv=[sys.argv[0], *remaining])
