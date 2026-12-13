"""Run the Zig, Rust and Go pipeline examples from an isolated SDK copy."""
import argparse
import fcntl
import os
from pathlib import Path
import pty
import select
import signal
import shutil
import struct
import subprocess
import sys
import tempfile
import termios
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]
LINES = "alpha\r\n 東京 \r\nalpha\ncharlie".encode()
TIMEOUT = 6


def setUpModule():
    global env, clients, sdk
    work = tempfile.TemporaryDirectory(prefix="choose sdk ")
    unittest.addModuleCleanup(work.cleanup)
    sdk = Path(work.name)
    lib = "libtidal.dylib" if sys.platform == "darwin" else "libtidal.so"
    for pattern in ("include/tidal.h", "bindings/go/*.go", "bindings/go/go.mod",
                    "bindings/go/cmd/choose/main.go", "bindings/rust/Cargo.*",
                    "bindings/rust/build.rs", "bindings/rust/src/*.rs", "bindings/rust/examples/choose.rs"):
        for source in ROOT.glob(pattern):
            target = sdk / source.relative_to(ROOT)
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(source, target)
    native = sdk / "zig-out/lib"
    native.mkdir(parents=True)
    shutil.copyfile(prefix / "lib" / lib, native / lib)
    shutil.copy2(prefix / "bin/choose", sdk / "zig-choose")

    env = dict(os.environ, CARGO_TARGET_DIR=str(sdk / "target"), CGO_ENABLED="1",
               GOWORK="off", GOPROXY="off", GOTOOLCHAIN="local", NO_COLOR="1")
    for key in ("CGO_CFLAGS", "CGO_LDFLAGS", "TIDAL_LIB_DIR", "LIBRARY_PATH"):
        env.pop(key, None)
    subprocess.run(["cargo", "build", "--offline", "--example", "choose"],
                   cwd=sdk / "bindings/rust", env=env, check=True, timeout=180)
    subprocess.run(["go", "build", "-buildvcs=false", "-o", sdk / "go-choose", "./cmd/choose"],
                   cwd=sdk / "bindings/go", env=env, check=True, timeout=180)
    env["DYLD_LIBRARY_PATH" if sys.platform == "darwin" else "LD_LIBRARY_PATH"] = str(native)
    clients = {"zig": sdk / "zig-choose", "rust": sdk / "target/debug/examples/choose", "go": sdk / "go-choose"}


# Attach a controlling PTY while keeping both application streams redirected.
ATTACH = """
import os, sys, fcntl, termios
fd = int(sys.argv[1])
fcntl.ioctl(fd, termios.TIOCSCTTY, 0)
os.close(fd)
os.execv(sys.argv[2], sys.argv[2:])
"""


class Choose(unittest.TestCase):
    def exercise(self, exe, data, keys=None, expected=b"", *, repaint=False, rejected=None):
        master, slave = pty.openpty()
        try:
            fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 16, 52, 0, 0))
            before = termios.tcgetattr(slave)
            cmd = [sys.executable, "-c", ATTACH, str(slave), exe]
            with subprocess.Popen(cmd, env=env, cwd=sdk, start_new_session=True, pass_fds=(slave,),
                                  stdin=slave if data is None else subprocess.PIPE,
                                  stdout=subprocess.PIPE, stderr=subprocess.PIPE) as child:
                raw = bytearray()
                try:
                    if keys is not None:
                        child.stdin.write(data)
                        child.stdin.close()
                        child.stdin = None
                        end = time.monotonic() + TIMEOUT
                        while b"\x1b[5A" not in raw:
                            wait = end - time.monotonic()
                            if child.poll() is not None:
                                self.fail(child.stderr.read())
                            if wait <= 0:
                                self.fail(f"missing six-row picker in {raw[-160:]!r}")
                            if select.select([master], [], [], min(.1, wait))[0]:
                                raw.extend(os.read(master, 65536))
                        if repaint:
                            # A rapid round trip can leave geometry unchanged
                            # and the previous screen contents destroyed.
                            self.assertFalse(select.select([master], [], [], .25)[0])
                            child.send_signal(signal.SIGWINCH)
                            frame = bytearray()
                            start = raw.index(b"\r\x1b[0m\x1b[J")
                            while len(frame) < len(raw) - start:
                                self.assertTrue(select.select([master], [], [], TIMEOUT)[0])
                                frame.extend(os.read(master, 65536))
                            self.assertEqual(frame, raw[start:])
                            self.assertFalse(select.select([master], [], [], .25)[0])
                        if rejected is not None:
                            os.write(master, b"\x1b[200~" + rejected + b"\x1b[201~\r")
                            end = time.monotonic() + TIMEOUT
                            while b"Input rejected" not in raw:
                                wait = end - time.monotonic()
                                self.assertIsNone(child.poll(), "Enter accepted the old selection")
                                self.assertGreater(wait, 0, raw[-128:])
                                if select.select([master], [], [], min(.1, wait))[0]:
                                    raw.extend(os.read(master, 65536))
                        sent = 0
                        while sent < len(keys):
                            sent += os.write(master, keys[sent:])
                    out, err = child.communicate(data if keys is None else None, timeout=TIMEOUT)
                finally:
                    if child.poll() is None:
                        child.kill()
                while select.select([master], [], [], 0)[0]:
                    raw.extend(os.read(master, 65536))
                self.assertEqual(out, expected)
                self.assertEqual(termios.tcgetattr(slave), before)
                if keys is None:
                    self.assertNotEqual(child.returncode, 0)
                    self.assertTrue(err.startswith(b"choose:"), err)
                    self.assertFalse(raw)
                else:
                    self.assertEqual((child.returncode, err), (0, b""))
                    self.assertIn(data.splitlines()[0][:8], raw)
                    self.assertNotIn(b"\x1b[?1049", raw)
                    self.assertTrue(raw.endswith(b"\x1b[?25h"))
        finally:
            os.close(master)
            os.close(slave)

    def test_interactive(self):
        for name, exe in clients.items():
            for keys, expected in [("京\r".encode(), " 東京 \n".encode()), (b"\x1b[B" * 2 + b"\r", b"alpha\n"),
                                   (b"char\r", b"charlie\n"), (b"\x1b", b""), (b"\x03", b"")]:
                with self.subTest(client=name, keys=keys):
                    self.exercise(exe, LINES, keys, expected)

    def test_clipboard_lines(self):
        # Exactly 4096 bytes plus the copied CRLF must still fit.
        long = b"z" * 4093 + "波".encode()
        for name, exe in clients.items():
            for label, ending in [(b"second", b"\n"), (b"second", b"\r"), (long, b"\r\n")]:
                with self.subTest(client=name, size=len(label), ending=ending):
                    keys = b"\x1b[200~" + label + ending + b"\x1b[201~\r"
                    self.exercise(exe, b"first\n" + label + b"\n", keys, label + b"\n")

    def test_failed_paste_blocks_enter_until_recovery(self):
        for name, exe in clients.items():
            for bad in (b"second\nthird", b"x" * 4097, b"\xc0"):
                with self.subTest(client=name, size=len(bad)):
                    self.exercise(exe, b"first\nsecond\n", b"\x1b[B\r", b"second\n", rejected=bad)

    def test_standalone_repaint_then_idle(self):
        self.exercise(clients["zig"], LINES, b"\r", b"alpha\n", repaint=True)

    def test_limits(self):
        # Exact total, label size, and count limits in one input.
        data = b"x" * 4096 + b"\n" + (b"a" * 62 + b"\n") * 4094
        data += b"z" * (256 * 1024 - len(data) - 1) + b"\n"
        for name, exe in clients.items():
            with self.subTest(client=name):
                self.exercise(exe, data, b"\r", b"x" * 4096 + b"\n")

    def test_invalid_input_before_terminal_setup(self):
        bad = [None, b"", b"a\n\nb", b"x\x00", b"\xff", b"x\x1b[2J", b"\xc2\x9b",
               b"x\r", b"x" * 4097, b"a\n" * 4097, (b"x" * 4095 + b"\n") * 64 + b"x"]
        for name, exe in clients.items():
            for i, data in enumerate(bad):
                with self.subTest(client=name, case=i):
                    self.exercise(exe, data)

    def test_headless(self):
        for name, exe in clients.items():
            with self.subTest(client=name):
                p = subprocess.run([exe], input=LINES, env=env, cwd=sdk, start_new_session=True,
                                   capture_output=True, timeout=TIMEOUT)
                self.assertNotEqual(p.returncode, 0)
                self.assertEqual(p.stdout, b"")
                self.assertTrue(p.stderr.startswith(b"choose:"), p.stderr)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prefix", type=Path, default=ROOT / "zig-out")
    options, remaining = parser.parse_known_args()
    prefix = options.prefix.resolve()
    unittest.main(argv=[sys.argv[0], *remaining])
