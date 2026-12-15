"""Signal shutdown and standard-stream handling in the POSIX Python examples."""
import argparse
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import unittest

if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parent))  # python -I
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
    for name in ("tidal", "proof", "proof_board", "proof_view", "demo", *EXAMPLES):
        shutil.copyfile(ROOT / "bindings/python" / f"{name}.py", sdk / f"{name}.py")
    ext = ".dylib" if sys.platform == "darwin" else ".so"
    for lib in ("libtidal", "libtidal_pixels"):
        shutil.copyfile(PREFIX / "lib" / (lib + ext), sdk / (lib + ext))
    (sdk / "pixel.png").write_bytes(png(1, 1, b"abc"))
    env = dict(os.environ, TERM="xterm-256color", NO_COLOR="1", PYTHONUTF8="1")


class Streams(unittest.TestCase):
    def without(self, fd, name, *args):
        # CPython sets the corresponding stream to None only if the descriptor
        # is already missing at startup. /dev/null would still be a normal file.
        return subprocess.run([sys.executable, sdk / f"{name}.py", *args], cwd=sdk, env=env,
                              stdin=subprocess.DEVNULL, capture_output=True, start_new_session=True,
                              preexec_fn=lambda: os.close(fd), timeout=TIMEOUT)

    def test_example_imports_leave_streams_alone(self):
        script = """
import sys
streams = sys.stdin, sys.stdout, sys.stderr
import counter, snippets, proof, preview, sample_color, async_dashboard, demo
print(streams == (sys.stdin, sys.stdout, sys.stderr) and sys.stderr is None)
"""
        p = subprocess.run([sys.executable, "-c", script], cwd=sdk, env=env,
                           stdin=subprocess.DEVNULL, capture_output=True, start_new_session=True,
                           preexec_fn=lambda: os.close(2), timeout=TIMEOUT)
        self.assertEqual((p.returncode, p.stdout), (0, b"True\n"))

    def test_no_stdin_keeps_noninteractive_output(self):
        for name, args, marker in (("counter", [], "カウント   0"), ("snippets", ["--snapshot"], "DRAFT"),
                                   ("async_dashboard", [], "GiB free"), ("preview", [], "Tide level")):
            with self.subTest(name=name):
                p = self.without(0, name, *args)
                self.assertEqual((p.returncode, p.stderr), (0, b""))
                self.assertIn(marker.encode(), p.stdout)
                self.assertNotIn(b"\x1b", p.stdout)

    def test_missing_result_stream_fails_before_interaction(self):
        for name, args in (("counter", ["--snapshot"]), ("snippets", ["-i"]), ("async_dashboard", []),
                           ("preview", ["--ppm"]), ("proof", ["--check", "A"]),
                           ("sample_color", ["pixel.png", "--at", "0", "0"]), ("demo", [])):
            with self.subTest(name=name):
                p = self.without(1, name, *args)
                self.assertEqual((p.returncode, p.stdout), (1, b""))
                self.assertEqual(p.stderr, f"{name}: stdout is unavailable\n".encode())

    def test_missing_stderr_never_puts_errors_into_png(self):
        for args, code in ((["--png"], 2), (["--png", "--width", "10", "Overflow"], 1)):
            p = self.without(2, "proof", *args)
            self.assertEqual((p.returncode, p.stdout, p.stderr), (code, b"", b""))
        p = self.without(2, "proof", "--png", "A")
        self.assertEqual(p.returncode, 0)
        self.assertTrue(p.stdout.startswith(b"\x89PNG\r\n\x1a\n"))

    def test_closed_pipe_at_write_and_at_flush(self):
        for name, flag in (("preview", "--ppm"), ("counter", "--snapshot")):
            reader, writer = os.pipe()
            os.close(reader)
            with os.fdopen(writer, "wb") as pipe:
                p = subprocess.run([sys.executable, sdk / f"{name}.py", flag], env=env,
                                   stdin=subprocess.DEVNULL, stdout=pipe, stderr=subprocess.PIPE,
                                   timeout=TIMEOUT)
            self.assertEqual((p.returncode, p.stderr), (1, b""))

    def test_pipe_closes_during_raw_write(self):
        import select

        # Force a partial write even on hosts with 64 KiB pages and 1 MiB pipes.
        image = sdk / "large.png"
        image.write_bytes(png(1024, 512, bytes(1024 * 512 * 3)))
        cmd = [sys.executable, "-u", sdk / "preview.py", "--ppm", image]
        with subprocess.Popen(cmd, env=env, stdin=subprocess.DEVNULL,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE) as p:
            try:
                self.assertTrue(select.select([p.stdout], [], [], TIMEOUT)[0])
                self.assertEqual(p.stdout.read(3), b"P6\n")
                p.stdout.close()
                self.assertEqual((p.wait(timeout=TIMEOUT), p.stderr.read()), (1, b""))
            finally:
                if p.poll() is None:
                    p.kill()

    @unittest.skipUnless(Path("/dev/full").exists(), "Requires /dev/full")
    def test_other_write_error_explains_failure(self):
        with open("/dev/full", "wb") as full:
            p = subprocess.run([sys.executable, sdk / "counter.py", "--snapshot"], env=env,
                               stdout=full, stderr=subprocess.PIPE, timeout=TIMEOUT)
        self.assertEqual(p.returncode, 1)
        self.assertTrue(p.stderr.startswith(b"counter: "), p.stderr)
        self.assertEqual(len(p.stderr.splitlines()), 1)


class Shutdown(TerminalTest):
    def attached_without(self, fd, name, ready, quit_key):
        from tty_session import attached

        command = [sys.executable, sdk / f"{name}.py", "-i"]
        with subprocess.Popen(attached(command, self.slave), stdin=subprocess.DEVNULL,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env,
                              start_new_session=True, pass_fds=(self.slave,),
                              preexec_fn=lambda: os.close(fd)) as proc:
            self.proc = proc
            try:
                self.expect(ready)
                if name == "snippets":
                    self.command(b"\r", "Completed:")
                os.write(self.master, quit_key)
                self.expect("\x1b[?1049l")
                out, err = proc.communicate(timeout=TIMEOUT)
                self.assertEqual((proc.returncode, err), (0, b""))
                return out
            finally:
                self.reap()

    def test_attached_editor_without_stdin(self):
        out = self.attached_without(0, "snippets", "Enter insert", b"\x13")
        self.assertEqual(out, b"Completed:\nNext steps:\nBlockers:\n\n")

    def test_attached_viewer_without_stdout(self):
        self.assertEqual(self.attached_without(1, "preview", "q quit", b"q"), b"")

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
