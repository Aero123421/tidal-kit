"""Portable log summaries and exports, plus POSIX foreground terminal checks."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET

sys.path.insert(0, str(Path(__file__).resolve().parent))
from integration import ROOT, TIMEOUT, TerminalTest, paste

NAME = "logs.exe" if os.name == "nt" else "logs"
binary = ROOT / "zig-out" / "bin" / NAME


class Files(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory(prefix="logs example ")
        self.addCleanup(directory.cleanup)
        self.folder = Path(directory.name)

    def cli(self, *args, status=0):
        p = subprocess.run([binary, *args], cwd=self.folder, input=b"ignored",
                           capture_output=True, timeout=TIMEOUT)
        self.assertEqual(p.returncode, status, p.stderr)
        if status:
            self.assertEqual(p.stdout, b"")
            self.assertIn(b"logs: ", p.stderr)
        else:
            self.assertEqual(p.stderr, b"")
        return p.stdout

    def test_samples_select_order(self):
        self.assertEqual(self.cli(), self.cli("--once"))
        self.assertEqual(self.cli(),
                         b"file=1 lines=43 error_lines=4 warn_lines=6 first_error=20\n"
                         b"file=2 lines=3 error_lines=1 warn_lines=1 first_error=3\n"
                         b"file=3 lines=2 error_lines=1 warn_lines=0 first_error=2\n")

    def test_escaped_contents_unusual_paths_and_missing_name(self):
        path = self.folder / "-private 海&.log"
        path.write_bytes(b"\nwaRN\tERRor WARN\r\n"
                         b"\x1b]8;;hidden-error\x07site\x1b]8;;\x1b\\\n"
                         b"er\x1b[1mror\xff\x00")
        self.assertEqual(self.cli("--", path.name, "absent"),
                         b"file=1 lines=4 error_lines=2 warn_lines=1 first_error=2\n"
                         b"file=2 failure=FileNotFound\n")
        svg = self.cli("--svg", "--", path.name)
        self.assertNotIn(b"\x1b", svg)
        self.assertNotIn(b"hidden-error", svg)
        # SVG positions runs separately at cell boundaries, including CJK.
        text = "".join(ET.fromstring(svg).itertext())
        self.assertIn("-private海&.log", "".join(text.split()))
        self.assertIn(path.name.encode(), self.cli("--snapshot", "--", path.name))

    def test_file_limit_and_empty(self):
        path = self.folder / "data.log"
        path.touch()
        self.assertIn(b"lines=0 error_lines=0", self.cli(path))
        self.assertIn(b"Empty file", self.cli("--snapshot", path))
        with path.open("wb") as f:
            f.seek(4 * 1024 * 1024 - 5)
            f.write(b"error")
        self.assertIn(b"lines=1 error_lines=1", self.cli(path))
        with path.open("ab") as f:
            f.write(b"!")
        self.assertEqual(self.cli(path), b"file=1 failure=FileTooBig\n")
        self.assertEqual(len(self.cli(*["missing"] * 64).splitlines()), 64)
        self.cli(*["missing"] * 65, status=2)

    def test_explicit_styling_and_no_terminal_commands(self):
        path = self.folder / "ansi.log"
        path.write_bytes(b"ERROR example\n\x1b[2J\x1b[38;2;1;2;3mGood\x1b[m\n"
                         b"\x1b]52;c;hidden\x07value\n")
        plain = self.cli("--snapshot", path)
        self.assertNotIn(b"\x1b", plain)
        self.assertNotIn(b"hidden", plain)
        self.assertIn(b"Good", plain)
        self.assertIn(b"value", plain)
        self.assertEqual(plain, self.cli("--snapshot", "--ansi", path))
        self.assertNotIn(b"#010203", self.cli("--svg", path))
        self.assertIn(b"#010203", self.cli("--svg", "--ansi", path))
        self.assertNotIn(b"#010203", self.cli("--svg", "--ansi", "--mono", path))

    def test_pick_requires_paths_and_its_own_output_mode(self):
        self.cli("--pick", status=2)
        self.cli("--pick", "", status=2)
        if os.name == "posix":
            self.cli("--pick", b"\xff", status=2)
        for flag in ("--once", "--tty", "--svg", "--snapshot"):
            self.cli("--pick", flag, "build.log", status=2)
        self.cli("--pick", "--height", "5", "build.log", status=2)

    @unittest.skipUnless(os.name == "posix", "requires setsid")
    def test_pick_never_falls_back_to_summaries(self):
        result = subprocess.run([binary, "--pick", "missing.log"], cwd=self.folder,
                                start_new_session=True, input=b"", capture_output=True, timeout=TIMEOUT)
        self.assertEqual((result.returncode, result.stdout), (2, b""))
        self.assertIn(b"logs: ", result.stderr)

    def test_cli_validation_and_small_viewports(self):
        for args in (("--unknown",), ("--once", "--tty"), ("--width", "2"),
                     ("--svg", "--snapshot"), ("--snapshot", "--width", "0"),
                     ("--svg", "--height"), ("--svg", "--height", "8192", "--width", "8192")):
            with self.subTest(args=args):
                self.cli(*args, status=2)
        for w, h in [(1, 1), (25, 13), (42, 5), (57, 16), (96, 24)]:
            args = ("--width", str(w), "--height", str(h))
            content = self.cli("--snapshot", *args)
            self.assertEqual(len(content.split(b"\n")), h)
            if (w, h) == (25, 13):
                self.assertIn(b"build.log", content)
                self.assertIn(b"Tab", content)
            svg = ET.fromstring(self.cli("--svg", *args))
            self.assertEqual(svg.get("viewBox"), f"0 0 {w * 10} {h * 20}")


@unittest.skipUnless(sys.platform in ("linux", "darwin"), "requires POSIX PTY")
class Browse(TerminalTest):
    def launch(self, *args, color=False):
        self.color = color
        self.proc = subprocess.Popen(
            [binary, *args], cwd=self.cwd, stdin=self.slave, stdout=self.slave, stderr=self.slave,
            env=dict(os.environ, TERM="xterm-256color", COLORTERM="truecolor",
                     NO_COLOR="" if color else "1"))
        self.addCleanup(self.reap)
        self.expect("\033[?1002h")

    def test_search_and_reflow(self):
        self.launch(color=True)
        # Async load can paint a diff that skips spaces already on screen.
        # After the document arrives, ask for a full repaint via focus-in.
        self.expect("Ferry")
        self.command(b"", "Ferry Road")
        self.command(b"\x06" + paste("S19") + b"\r", "2/6")
        self.command(b"n", "3/6")
        self.resize(26, 6)
        self.expect("3/6")
        self.resize(96, 24)
        self.expect("Next")
        self.command(b"N", "2/6")
        self.command(b"/" + paste("wrong\nrow") + b"\r", "Single line")
        self.command(b"\x1b", "2/6")
        self.finish(b"\r")
        self.expect("file=1 lines=43 error_lines=4 warn_lines=6 first_error=20")

    def test_narrow_search_can_switch_panes_and_print_from_lines(self):
        self.resize(56, 16)
        self.launch()
        self.command(b"\x06S19\r", "2/6")
        self.command(b"", "stop_times.txt:1282")
        for width in (62, 79, 78):
            self.resize(width, 16)
            self.expect("stop_times.txt:1282")
            self.expect("2/6")
        self.resize(36, 8)
        self.expect("2/6")
        self.expect("Next")
        self.command(b"\t", "review.log")
        self.expect("Clear search")
        self.resize(56, 16)
        self.expect("review.log")
        self.command(b"\t", "stop_times.txt:1282")
        self.finish(b"\r")
        self.expect("file=1 lines=43 error_lines=4 warn_lines=6 first_error=20")

    def test_search_follows_the_open_file_without_stealing_focus(self):
        self.resize(56, 16)
        for name, line in (("alpha", 19), ("beta", 20)):
            rows = ["ordinary"] * 26
            # The unique suffix is visible only after panning to the match.
            rows[line - 1] = "x" * 90 + " Unicode suite-" + name
            (self.cwd / (name + ".log")).write_text("\n".join(rows) + "\n")
        self.launch("alpha.log", "beta.log")

        def result(keys, line, name):
            self.command(keys, "suite-" + name)
            # Once the async search has finished, check the entire heading
            # and footer on a full repaint, not just the changed digits.
            self.command(b"", f"L{line} +")
            self.expect("1/1")
            self.expect("unicode")

        result(b"\x06unicode\r", 19, "alpha")
        self.command(b"\t", "Results")
        self.command(b"\x1b[B", "beta.log")
        self.expect("Results")
        self.expect("Clear")
        result(b"\t", 20, "beta")
        self.command(b"/other", "other")
        self.command(b"\x1b", "1/1")
        self.expect("unicode")
        self.resize(36, 8)
        self.expect("1/1")
        self.command(b"\t\x1b[A", "alpha.log")
        self.expect("Results")
        self.expect("Clear")
        self.resize(56, 16)
        result(b"\t", 19, "alpha")
        self.command(b"\x1b", "Quit")
        self.finish(b"\x1b")

    def test_reload_repeats_search_on_the_new_contents(self):
        path = self.cwd / "build.log"
        path.write_bytes(b"Unicode first\nafter\n")
        self.resize(96, 24)
        self.launch(path)
        self.command(b"\x06unicode\r", "1/1")
        path.write_bytes(b"before\n" * 18 + b"Unicode RELOADED\n")
        self.command(b"\x1b[15~", "RELOADED")
        self.command(b"", "L19/19")
        self.expect("1/1")
        self.expect("unicode")
        self.finish(b"\r")
        self.expect("file=1 lines=19 error_lines=0 warn_lines=0 first_error=0")

    def test_search_survives_empty_filter_and_unreadable_file(self):
        self.resize(96, 24)
        (self.cwd / "a.log").write_bytes(b"start\nUnicode original\n")
        self.launch("a.log", "b.log")
        self.command(b"\x06unicode\r", "1/1")
        self.command(b"\tzzz", "No matching file")
        self.command(b"\x15", "Results")  # Ctrl+U clears only the file filter.
        self.command(b"\t", "1/1")
        # Wheel over Files without taking keyboard focus away from Lines.
        self.command(b"\x1b[<65;2;4M", "FileNotFound")
        self.command(b"", "Retry")
        (self.cwd / "b.log").write_bytes(b"before\nUnicode RECOVERED\n")
        self.command(b"\x1b[15~", "RECOVERED")
        self.expect("1/1")
        # Cancel the next queued search before the reload finishes.
        (self.cwd / "b.log").write_bytes(b"Unicode UPDATED\nafter\n")
        self.command(b"\x1b[15~\x1b", "UPDATED")
        self.command(b"", "Quit")
        self.finish(b"\x1b")

    def test_replace_work_reload_and_only_the_selected_record(self):
        paths = [self.cwd / name for name in ("a.log", "b.log", "c.log")]
        paths[0].write_bytes(b"warn\n" * 100_000 + b"error bottom\n")
        paths[1].write_bytes(b"not selected\n")
        paths[2].write_bytes(b"ERROR TARGET\n")
        self.launch(*paths)
        self.expect("bottom")
        self.command(b"\x06warn\r\t\x1b[B\x1b[B", "TARGET")
        self.command(b"\t", "No matches")
        self.command(b"", "No matches")
        footer = self.cursor
        self.expect("warn")
        self.expect("Clear")
        for hint in (b"Next", b"Prev"):
            self.assertNotIn(hint, self.output[footer:self.cursor])
        paths[2].write_bytes(b"warn UPDATED\nerror\n")
        self.command(b"\x1b[15~", "UPDATED")
        self.command(b"", "1/1")
        self.expect("warn")
        self.finish(b"\r")
        self.expect("file=3 lines=2 error_lines=1 warn_lines=1 first_error=2")

    def launch_attached(self, *args):
        self.color = False
        from tty_session import attached
        self.proc = subprocess.Popen(
            attached([binary, *args], self.slave), cwd=self.cwd, start_new_session=True,
            pass_fds=(self.slave,), stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
            stderr=subprocess.PIPE, env=dict(os.environ, NO_COLOR="1", TERM="xterm-256color"))
        self.addCleanup(self.reap)
        self.expect("\x1b[?1002h")

    def test_pick_follows_search_and_returns_only_the_source_location(self):
        self.resize(36, 8)
        name = '-test "海"\n.log'
        (self.cwd / "a.log").write_text("ERROR alpha\n")
        (self.cwd / name).write_bytes(b"one\r\nERROR old\r\n\r\nerr\x1b[33mor SECRET\xff\n")
        self.launch_attached("--pick", "--", "a.log", name)
        self.expect("alpha")
        self.command(b"\ttest\r", "SECRET")  # Filter Files, then open Lines
        self.command(b"/error\r", "1/2")
        self.command(b"n\r", "2/2")  # Same read, no intervening paint.
        self.command(b"", "L4/4")
        self.expect("Pick")
        out = self.finish_attached(b"\r")
        self.assertEqual(out.splitlines(keepends=True), [out])
        self.assertTrue(out.endswith(b"\n") and out.isascii())
        self.assertEqual(json.loads(out), {"file": 2, "path": name, "line": 4})

    def test_pick_disambiguates_identical_names_after_filtering_at_minimum_size(self):
        self.resize(24, 4)
        names = ["east/release-stage.log", "west/release-stage.log"]
        for name in names:
            path = self.cwd / name
            path.parent.mkdir()
            path.write_text("ERROR same\n")
        self.launch_attached("--pick", *names)
        self.expect("#1")
        self.expect("Pick")
        self.command(b"\twest\r", "#2")
        self.expect("Pick")
        out = self.finish_attached(b"\r")
        self.assertEqual(json.loads(out), {"file": 2, "path": names[1], "line": 1})

    def test_pick_retry_empty_replacement_and_click(self):
        self.resize(36, 8)
        self.launch_attached("--pick", "later.log")
        self.expect("FileNotFound")
        self.command(b"\r", "Retry")
        path = self.cwd / "later.log"
        path.touch()
        self.command(b"\x1b[15~\r", "Empty file")
        path.write_bytes(b"one\nERROR here\n")
        self.command(b"\x1b[15~\r", "here")
        self.command(b"", "Pick")
        self.resize(23, 5)
        self.expect("Grow to 24")
        self.command(b"\r", "Grow to 24")
        self.resize(36, 8)
        self.expect("Pick")
        out = self.finish_attached(b"\x1b[<0;3;8M\x1b[<0;3;8m")
        self.assertEqual(json.loads(out), {"file": 1, "path": "later.log", "line": 2})

    def test_pick_cancel_after_miss(self):
        (self.cwd / "a.log").write_bytes(b"ERROR hidden\n")
        self.launch_attached("--pick", "a.log")
        self.expect("hidden")
        self.command(b"/absent\r", "No matches")
        self.command(b"\r", "No matches")
        self.command(b"\x1b", "Pick")
        self.assertEqual(self.finish_attached(b"\x1b"), b"")

    def test_pick_ctrl_c_during_find_cancels_without_output(self):
        (self.cwd / "a.log").write_bytes(b"ERROR private\n")
        self.launch_attached("--pick", "a.log")
        self.expect("private")
        self.command(b"/partial", "partial")
        self.assertEqual(self.finish_attached(b"\x03"), b"")

    def test_controlling_terminal_and_clean_pipe(self):
        import termios
        self.launch_attached("--tty")
        self.expect("build.log")
        self.command(paste("テスト"), "期待した値")
        os.write(self.master, b"\r")
        self.expect("\x1b[?1049l")
        stdout, stderr = self.proc.communicate(timeout=TIMEOUT)
        self.assertEqual((self.proc.returncode, stderr), (0, b""))
        self.assertEqual(stdout, b"file=3 lines=2 error_lines=1 warn_lines=0 first_error=2\n")
        if sys.platform != "darwin":
            self.assertEqual(termios.tcgetattr(self.slave), self.before)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--prefix", type=Path, default=ROOT / "zig-out")
    options, rest = parser.parse_known_args()
    binary = options.prefix.resolve() / "bin" / NAME
    unittest.main(argv=[sys.argv[0], *rest])
