"""Linux x86-64 release smoke tests. Add --prefix zig-out to exercise a local build."""

import argparse
import json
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

if sys.platform in ("linux", "darwin"):
    import fcntl
    import pty
    import struct
    import termios
    if __name__ == "__main__":
        sys.path.insert(0, str(Path(__file__).resolve().parent))  # python -I


ROOT = Path(__file__).resolve().parents[1]
BIN = ROOT / "dist/linux-x64/bin"
TIMEOUT = 5


def paste(text):
    return b"\033[200~" + text.encode() + b"\033[201~"


class TerminalTest(unittest.TestCase):
    bin_dir = BIN
    launcher = ROOT / "demo.sh"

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

    def present_frame(self, ctx):
        """Discard a frame while the in-process client writes it to the PTY."""
        from concurrent.futures import ThreadPoolExecutor

        # Darwin's PTY cannot hold a full frame. Wake the reader as soon as
        # present returns. A timer-based join can use up the parser's 35 ms
        # budget for distinguishing Escape from a split control sequence.
        def drain(stop):
            while self.master in select.select([self.master, stop], [], [])[0]:
                if not os.read(self.master, 65536):
                    raise EOFError("PTY closed during presentation")

        read_fd, write_fd = os.pipe()
        with os.fdopen(read_fd, "rb") as stop, ThreadPoolExecutor(max_workers=1) as reader:
            with os.fdopen(write_fd, "wb"):
                drained = reader.submit(drain, stop)
                self.assertEqual(self.lib.tidal_app_present(self.app, ctx), 1)
            # Closing the write end signals EOF. Drain any queued bytes first.
            drained.result(timeout=TIMEOUT)

    def start(self, name, first, minimum, *args, color=False):
        # Fail on missing release files instead of testing a fallback executable.
        binary = self.bin_dir / name
        self.assertTrue(binary.is_file() and os.access(binary, os.X_OK), str(binary))
        self.color = color
        env = dict(os.environ, TERM="xterm-256color", COLORTERM="truecolor",
                   NO_COLOR="" if color else "1", REDUCE_MOTION="0",
                   TIDAL_REDUCED_MOTION="0" if name == "demo" else "1")
        if self.launcher:
            self.assertEqual(self.bin_dir, BIN, "demo.sh runs the distribution. Use --prefix for a local build.")
        command = ["sh", self.launcher, name] if self.launcher else [binary]
        self.proc = subprocess.Popen(
            [*command, *args], cwd=self.cwd, env=env,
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
        self.assert_terminal_modes()

    def finish_attached(self, keys):
        """tty_session.attached verifies termios before Darwin revokes the slave."""
        self.assertEqual(os.write(self.master, keys), len(keys))
        self.expect("\033[?1049l")
        out, err = self.proc.communicate(timeout=TIMEOUT)
        self.assertEqual(self.proc.returncode, 0, err or bytes(self.output[-320:]))
        self.assertFalse(err)
        self.assert_terminal_modes()
        return out

    def assert_terminal_modes(self):
        for mode, on, off in [(1049, "h", "l"), (25, "l", "h"), (7, "l", "h"),
                              (2004, "h", "l"), (1004, "h", "l"),
                              (1006, "h", "l"), (getattr(self, "mouse_mode", 1002), "h", "l")]:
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


@unittest.skipUnless(sys.platform == "linux" and platform.machine() == "x86_64",
                     "requires the Linux x86-64 release")
class ReleaseTests(TerminalTest):
    def test_launcher_help_does_not_need_binaries(self):
        script = self.cwd / "demo.sh"
        script.write_bytes((ROOT / "demo.sh").read_bytes())
        for flag in ("help", "--help", "-h"):
            result = subprocess.run(["sh", script, flag], cwd=self.cwd, input=b"",
                                    capture_output=True, timeout=TIMEOUT, check=True)
            self.assertEqual(result.stderr, b"")
            self.assertIn(b"Apps: projects", result.stdout)
            self.assertIn(b"gallery", result.stdout)
            self.assertIn(b"<app> --help", result.stdout)

    def test_missing_execute_permission(self):
        # Some ZIP extractors silently drop the execute bit. Run from a path
        # with spaces and make sure the user gets the correct remedy.
        script = self.cwd / "demo.sh"
        script.write_bytes((ROOT / "demo.sh").read_bytes())
        binary = self.cwd / "dist/linux-x64/bin/projects"
        binary.parent.mkdir(parents=True)
        binary.write_text("example", encoding="utf-8")
        binary.chmod(0o600)
        result = subprocess.run(["sh", script, "projects"], cwd=ROOT, capture_output=True, timeout=TIMEOUT)
        self.assertEqual(result.returncode, 126)
        self.assertEqual(result.stdout, b"")
        self.assertIn(b"unzip", result.stderr)
        self.assertIn(os.fsencode(binary), result.stderr)
        self.assertFalse(os.access(binary, os.X_OK))

    def test_launcher_local_selection(self):
        script = self.cwd / "demo.sh"
        script.write_bytes((ROOT / "demo.sh").read_bytes())
        sdk = self.cwd / "dist/linux-x64/bin/tidal-review"
        local = self.cwd / "zig-out/bin/tidal-review"

        def run(*args):
            return subprocess.run(["sh", script, *args], cwd=ROOT, input=b"",
                                  capture_output=True, timeout=TIMEOUT)

        def install(path, label):
            path.parent.mkdir(parents=True)
            path.write_text(f'#!/bin/sh\nprintf "{label} %s\\n" "$@"\nexit 7\n', encoding="ascii")
            path.chmod(0o700)

        install(sdk, "sdk")
        missing = run("--local", "review")
        self.assertEqual((missing.returncode, missing.stdout), (1, b""))
        self.assertIn(b"zig build apps -Dapp=review", missing.stderr)
        self.assertIn(os.fsencode(local), missing.stderr)
        install(local, "local")
        self.assertEqual(run("review", "--help").stdout, b"sdk --help\n")
        actual = run("--local", "review", "--repo", "with spaces", "--local")
        self.assertEqual(actual.returncode, 7)
        self.assertEqual(actual.stdout, b"local --repo\nlocal with spaces\nlocal --local\n")
        self.assertEqual(actual.stderr, b"")
        local.chmod(0o600)
        blocked = run("--local", "review")
        self.assertEqual((blocked.returncode, blocked.stdout), (126, b""))
        self.assertNotIn(b"unzip", blocked.stderr)
        self.assertEqual(run("--local").returncode, 1)  # no Node fallback

    def test_demo(self):
        self.start("demo", "Wave probe", "36 × 12", color=True)
        # In RGB mode each frame ends with a single standalone SGR reset.
        self.expect("\033[0m")
        self.expect("\033[0m")
        self.command(b" ", "HOLD")
        self.command(b"d", "Column 040")
        self.command(b"a", "Column 039")
        self.command(b"t", "Glacier")
        self.command(b"]", "HOLD")

        def orbit(keys):
            self.command(keys, "Trefoil knot")
            start = self.cursor
            self.expect("WASD")
            values = re.findall(rb"(\d{1,3})\xc2\xb0", self.output[start:self.cursor])
            self.assertEqual(len(values), 2)
            self.expect("HOLD")
            return tuple(map(int, values))

        turn, tilt = orbit(paste("q\x03") + b"2")
        # The body is 116×30. Drag right a quarter turn and down 48 degrees.
        rotated = orbit(b"\033[<0;23;12M\033[<32;52;20M\033[<0;52;20m")
        self.assertEqual(rotated, ((turn + 90) % 360, (tilt - 48) % 360))
        self.assertEqual(orbit(b"r"), (turn, tilt))
        self.command(b"\t", "Glyph inspector")
        self.command(b"\x15" + paste("波と風"), "波と風")
        self.resize(36, 12)
        self.expect("Glyph inspector")
        self.expect("U+98A8")
        self.command(b"\t", "Wave ")
        self.command(b"2", "Trefoil knot")
        self.resize(120, 36)
        self.expect("Trefoil knot")
        self.finish(b"\x03")

    def test_hybrid_cell_controls(self):
        self.start("hybrid", "60%", "Paper Tide", "--cells")
        self.command(b"\033[C", "65%")
        self.resize(92, 18)
        self.expect("65%")
        self.finish()
        self.assertNotIn(b"\033_G", self.output)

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

    def start_form(self, cols, rows, name, *args):
        # Keep stdout separate so a successful save must be pure JSON.
        from tty_session import attached
        self.resize(cols, rows)
        self.color = False
        self.mouse_mode = 1003 if name == "preferences" else 1002
        self.proc = subprocess.Popen(
            attached([self.bin_dir / name, *args], fd=2), cwd=self.cwd, start_new_session=True,
            env=dict(os.environ, TERM="xterm-256color", NO_COLOR="1"),
            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=self.slave,
        )
        self.addCleanup(self.proc.stdout.close)
        self.addCleanup(self.reap)

    def test_preferences_review_help_and_return_to_the_chosen_action(self):
        source = self.cwd / "profile.json"
        original = b'{"name":"Mia","daily_digest":false}\n'
        source.write_bytes(original)
        self.start_form(56, 12, "preferences", "--from", source.name)
        self.expect("Mia")
        self.command(b"\x15" + paste("結衣?") + b"\t ", "[x] Daily")
        self.command(b"\x13", "Print JSON?")
        self.resize(24, 6)
        self.expect("Print JSON?")
        self.command(b"\033[C\033[C\033OP", "Confirmation keys")
        self.command(b"\r\x13", "Confirmation keys")
        self.command(b"\033OP", "Print JSON?")
        self.assertEqual(self.finish_attached(b"\r"), '{"name":"結衣?","daily_digest":true}\n'.encode())
        self.assertEqual(source.read_bytes(), original)

    def test_preferences_discard_is_silent_even_when_the_profile_changed(self):
        self.start_form(24, 6, "preferences", "--ja")
        self.expect("通知設定")
        self.command(b"\t ", "[ ] 日次メール")
        os.write(self.master, b"\033")
        self.expect("変更を破棄？")
        self.command(b"\033OP", "確認の操作")
        self.command(b"\033OP", "変更を破棄？")
        self.assertEqual(self.finish_attached(b"\033[C\033[C\r"), b"")

    def test_preferences_bad_input_never_starts_a_session(self):
        for data in [b'{"name":[65],"daily_digest":true}', b"\xf0\x9f", b" " * (16 * 1024 + 1)]:
            run = subprocess.run([self.bin_dir / "preferences", "--from", "-"], cwd=self.cwd,
                                 input=data, capture_output=True, timeout=TIMEOUT)
            self.assertEqual((run.returncode, run.stdout), (1, b""))
            self.assertTrue(run.stderr.startswith(b"preferences: "))
            self.assertNotIn(b"\x1b", run.stderr)
            self.assertNotIn(b"terminal", run.stderr)

    def test_scroll_form_resize_and_save(self):
        self.start_form(30, 3, "scroll-form")
        self.expect("1-2/6")
        self.command(b"\t" * 5 + b" ", "[x] Weekly digest")
        self.expect("5-6/6")
        self.resize(24, 1)
        self.expect("[x] Weekly digest")
        self.command(b"\033[Z", "New releases")
        self.resize(44, 5)
        self.expect("Notifications")
        self.expect("[x] Weekly digest")
        self.expect("4-6/6")
        self.finish(b"\x13")  # Ctrl+S
        self.assertEqual(json.loads(self.proc.stdout.read()), {
            "mentions": True, "assignments": True, "reviews": False,
            "failures": True, "releases": False, "digest": True,
        })

    def test_scroll_form_cancel_without_stdout(self):
        self.start_form(24, 1, "scroll-form")
        self.expect("[x] Direct mentions")
        self.command(b" ", "[ ] Direct mentions")
        self.finish(b"\033")
        self.assertEqual(self.proc.stdout.read(), b"")

    def test_scroll_form_abandons_mouse_presses_without_saving_or_cancelling(self):
        self.start_form(44, 5, "scroll-form")
        self.expect("Notifications")
        for x in (11, 33):
            down = f"\033[<0;{x};5M".encode()
            self.command(down + b"\033[<32;5;1M\033[<0;5;1m", "Notifications")
            self.assertIsNone(self.proc.poll())
        self.finish(b"\033[<0;11;5M\033[<0;11;5m")
        self.assertTrue(json.loads(self.proc.stdout.read())["mentions"])

    def test_projects(self):
        self.start("projects", "Project review", "Resize to 30×9")
        self.command(paste("日本"), "日本語ガイド")
        self.expect("Editing  60%")
        self.command(b"\r", "Mark complete?")
        self.resize(24, 6)
        self.expect("Resize to 30×9")
        self.resize(31, 16)
        self.expect("Mark complete?")
        self.command(b"\t\r", "Editing  60%")
        self.command(b"\r", "Mark complete?")
        self.command(b"\r", "Complete  100%")
        self.command(b"Q", "No matches")
        self.finish(b"\x11")

    def test_logs(self):
        self.start("logs", "All files", "L20/43")
        self.command(paste("テスト"), "テスト.log")
        self.expect("期待した値")
        self.finish(b"\r")
        self.expect("file=3 lines=2 error_lines=1 warn_lines=0 first_error=2")

    def test_logs_pipe(self):
        log = self.cwd / "job.log"
        log.write_bytes(b"WARNING\r\n\x1b[31merror private text\r\n")
        output = subprocess.check_output([self.bin_dir / "logs", log, self.cwd / "absent"], timeout=TIMEOUT)
        self.assertEqual(output, b"file=1 lines=2 error_lines=1 warn_lines=1 first_error=2\n"
                                 b"file=2 failure=FileNotFound\n")

    def test_editor_option_like_path(self):
        path = self.cwd / "--help"
        path.write_bytes(b"LiteralFile")
        for args in (["--unknown"], ["a", "b"], ["--", "a", "b"]):
            result = subprocess.run([self.bin_dir / "editor", *args], cwd=self.cwd,
                                    stdin=subprocess.DEVNULL, capture_output=True, timeout=TIMEOUT)
            self.assertEqual(result.returncode, 2)
            self.assertFalse(result.stdout)
            self.assertIn(b"Usage: editor", result.stderr)
        self.start("editor", path.name, "28 x 7", "--", path.name)
        self.command(b"X\x13", "Saved")
        self.finish(b"\x11")
        self.assertEqual(path.read_bytes(), b"XLiteralFile")
        self.assertEqual(list(self.cwd.iterdir()), [path])

    def test_editor_hidden_discard(self):
        self.start("editor", "UTF-8", "28 x 7")
        self.command(b"x\x11", "D  discard and exit")
        self.resize(25, 2)
        self.expect("Esc cancel")
        self.command(b"D", "Esc cancel")
        self.resize(80, 20)
        self.expect("D  discard and exit")
        self.finish(b"D")

    def test_editor_save_as_rejected_suffix(self):
        source = self.cwd / "source.txt"
        source.write_bytes(b"OriginalText")
        self.start("editor", source.name, "28 x 7", source.name)
        self.command(b"\033OQreport", "Save as")  # F2
        self.command(paste(".txt\n") + b"\r", "Edit the value or Esc")
        self.command(b"\033[D\033[C\r", "Edit the value or Esc")
        self.assertFalse((self.cwd / "report").exists())
        self.command(paste(".txt") + b"\r", "Saved")
        self.finish(b"\x11")
        self.assertEqual((self.cwd / "report.txt").read_bytes(), source.read_bytes())
        self.assertFalse((self.cwd / "report").exists())

    def test_editor_wrap(self):
        path = self.cwd / "wrapped.txt"
        source = ("one two three " * 10 + "東京\r\n").encode()
        path.write_bytes(source)
        self.start("editor", path.name, "28 x 7", path.name)
        self.resize(28, 12)
        self.expect(path.name)
        self.command(b"\033OP", "F5  Cycle wrap")
        self.command(b"\033OP", "Ln 1")
        f5 = b"\033[15~"
        self.command(f5, "Wrap at words")
        self.command(b"\033[B", "Ln 1   Col 19")
        self.resize(52, 15)
        self.expect("Ln 1   Col 19")
        self.command(f5, "Wrap at graphemes")
        self.command(b"!", "Col 20")
        self.command(f5, "Horizontal scroll")
        self.command(b"\x13", "Saved")
        self.finish(b"\x11")
        self.assertEqual(path.read_bytes(), source[:18] + b"!" + source[18:])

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
    parser = argparse.ArgumentParser(add_help=False, allow_abbrev=False)
    parser.add_argument("--prefix", type=Path)
    options, args = parser.parse_known_args()
    if options.prefix is not None:
        ReleaseTests.bin_dir = options.prefix.resolve() / "bin"
        ReleaseTests.launcher = None
    unittest.main(argv=[sys.argv[0], *args])
