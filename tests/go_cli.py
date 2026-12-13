"""Go CLI signal scope and shell I/O on private Linux PTYs.

Run python3 tests/go_cli.py -v after zig build native-static.
"""
import os
from pathlib import Path
import select
import signal
import subprocess
import sys
import tempfile
import unittest

from integration import ROOT, TIMEOUT, TerminalTest

if sys.platform == "linux":
    import fcntl
    import termios


@unittest.skipUnless(sys.platform == "linux", "requires Linux PTY and pipe controls")
class GoCLI(TerminalTest):
    @classmethod
    def setUpClass(cls):
        tmp = tempfile.TemporaryDirectory(prefix="tidal go cli ")
        cls.addClassCleanup(tmp.cleanup)
        cls.bin = Path(tmp.name)
        commands = ("jobs", "projects", "pick", "worker", "choose")
        subprocess.run(["go", "build", "-tags", "tidal_static", "-o", str(cls.bin),
                        *(f"./cmd/{name}" for name in commands)],
                       cwd=ROOT / "bindings/go", check=True, timeout=180,
                       env=dict(os.environ, CGO_ENABLED="1", GOWORK="off", GOPROXY="off"))

    def prompt(self, name, ready, *args, data=b"", attached=False):
        def own_terminal():
            os.setsid()
            fcntl.ioctl(self.slave, termios.TIOCSCTTY, 0)

        source = self.cwd / "input"
        source.write_bytes(data)
        with source.open("rb") as stream:
            self.proc = subprocess.Popen(
                [self.bin / name, *args], cwd=self.cwd,
                stdin=self.slave if attached else stream,
                stdout=self.slave if attached else subprocess.PIPE,
                stderr=subprocess.PIPE, pass_fds=(self.slave,), preexec_fn=own_terminal,
                env=dict(os.environ, TERM="xterm-256color", NO_COLOR="1"),
            )
        self.addCleanup(self.proc.stderr.close)
        if self.proc.stdout:
            self.addCleanup(self.proc.stdout.close)
        self.addCleanup(self.reap)
        self.expect(ready)
        self.assertFalse(termios.tcgetattr(self.slave)[3] & (termios.ICANON | termios.ECHO | termios.ISIG))

    def result(self, code=0, output=b""):
        self.expect("\033[?25h")
        self.assertEqual(self.proc.wait(timeout=TIMEOUT), code)
        self.assertEqual(termios.tcgetattr(self.slave), self.before)
        if self.proc.stdout:
            self.assertEqual(self.proc.stdout.read(), output)
        err = self.proc.stderr.read()
        if code:
            self.assertIn(b"context canceled", err)
        else:
            self.assertEqual(err, b"")

    def test_projects_attached_sigterm(self):
        self.prompt("projects", "Esc Quit", attached=True)
        self.proc.terminate()
        self.result(1)
        self.expect("\033[?1049l")

    def test_jobs_redirected_interrupt(self):
        self.prompt("jobs", "Enter Print", "--tsv", data=b"ci\tBuild\tready\n")
        self.proc.send_signal(signal.SIGINT)
        self.result(1)
        self.expect("\033[?1049l")

    def test_worker_sigterm(self):
        self.prompt("worker", "Enter hash")
        self.proc.terminate()
        self.result(1)

    def test_projects_selection(self):
        self.prompt("projects", "Esc Quit")
        os.write(self.master, b"\x1b[B\r")
        self.result(output="日本語ガイド\n".encode())

    def test_pick_selection(self):
        self.prompt("pick", "本番")
        os.write(self.master, b"\r")
        self.result(output="開発\n".encode())

    def test_projects_typed_ctrl_c(self):
        self.prompt("projects", "Esc Quit")
        os.write(self.master, b"\x03")
        self.result()

    def test_choose_blocked_stdout(self):
        # Stop reading after the first result. The prompt must already have
        # removed its signal subscription before writing to this small pipe.
        self.prompt("choose", "sample", "--multi", data=(b"sample" * 10 + b"\n") * 4000)
        fcntl.fcntl(self.proc.stdout, fcntl.F_SETPIPE_SZ, 4096)
        os.write(self.master, b"\x14\r")  # Ctrl+T checks all, Enter prints.
        self.expect("\033[?25h")
        self.assertTrue(select.select([self.proc.stdout], [], [], TIMEOUT)[0])
        self.assertEqual(termios.tcgetattr(self.slave), self.before)
        self.assertIsNone(self.proc.poll())
        self.proc.terminate()
        self.assertEqual(self.proc.wait(timeout=TIMEOUT), -signal.SIGTERM)
        self.assertTrue(self.proc.stdout.read().startswith(b"sample"))


if __name__ == "__main__":
    unittest.main()
