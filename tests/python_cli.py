"""Signal shutdown of the live Python examples on POSIX terminals."""
import argparse
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import unittest

from integration import ROOT, TIMEOUT, TerminalTest
from inspect_cli import png

PREFIX = ROOT / "zig-out"
EXAMPLES = {
    "counter": ([], "Esc  quit"),
    "snippets": ([], "Enter insert"),
    "preview": (["-i"], "q quit"),
    "sample_color": (["pixel.png"], "Enter pick"),
    "async_dashboard": ([], "GiB"),
}


def setUpModule():
    global sdk, env
    if sys.platform not in ("linux", "darwin"):
        raise unittest.SkipTest("Requires a POSIX PTY")
    tmp = tempfile.TemporaryDirectory(prefix="tidal python CLI ")
    unittest.addModuleCleanup(tmp.cleanup)
    sdk = Path(tmp.name)
    for name in ("tidal", *EXAMPLES):
        shutil.copyfile(ROOT / "bindings/python" / f"{name}.py", sdk / f"{name}.py")
    ext = ".dylib" if sys.platform == "darwin" else ".so"
    for lib in ("libtidal", "libtidal_pixels"):
        shutil.copyfile(PREFIX / "lib" / (lib + ext), sdk / (lib + ext))
    (sdk / "pixel.png").write_bytes(png(1, 1, b"abc"))
    env = dict(os.environ, TERM="xterm-256color", NO_COLOR="1", PYTHONUTF8="1")


class Shutdown(TerminalTest):
    def interrupt(self, name, sig, *, redirected=False):
        import termios
        from tty_session import attached

        self.resize(76, 10)
        args, ready = EXAMPLES[name]
        command = [sys.executable, sdk / f"{name}.py", *args]
        if redirected:
            if name == "snippets":
                command.append("-i")
            command = attached(command, self.slave)
        self.proc = subprocess.Popen(
            command, cwd=sdk, env=env, stderr=subprocess.PIPE,
            stdin=subprocess.DEVNULL if redirected else self.slave,
            stdout=subprocess.PIPE if redirected else self.slave,
            start_new_session=redirected, pass_fds=(self.slave,) if redirected else ())
        try:
            self.expect(ready)
            self.assertFalse(termios.tcgetattr(self.slave)[3] & (termios.ECHO | termios.ICANON))
            if name == "snippets":
                self.command(b"\r", "Completed:")  # A draft must not become a result.
            self.proc.send_signal(sig)
            self.expect("\033[?25h")
            self.expect("\033[?1049l")
            out, err = self.proc.communicate(timeout=TIMEOUT)
            self.assertEqual(self.proc.returncode, 128 + sig, err)
            self.assertEqual(err, b"")
            if redirected:
                # tty_session verifies termios before the leader exits on Darwin.
                self.assertEqual(out, b"")
            else:
                self.assertEqual(termios.tcgetattr(self.slave), self.before)
        finally:
            self.reap()
            self.proc.stderr.close()
            if redirected:
                self.proc.stdout.close()

    def test_attached(self):
        for name in EXAMPLES:
            for sig in (signal.SIGTERM, signal.SIGHUP):
                with self.subTest(name=name, signal=sig.name):
                    self.interrupt(name, sig)

    def test_draft_pipeline(self):
        self.interrupt("snippets", signal.SIGTERM, redirected=True)

    def test_color_pipeline(self):
        self.interrupt("sample_color", signal.SIGTERM, redirected=True)

    def test_preview_pipeline(self):
        self.interrupt("preview", signal.SIGTERM, redirected=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument("--prefix", type=Path, default=PREFIX)
    args, remaining = parser.parse_known_args()
    PREFIX = args.prefix
    unittest.main(argv=[sys.argv[0], *remaining])
