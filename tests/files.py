"""Files snapshots on all hosts and redirected selection on a Linux controlling PTY."""
import argparse
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
from integration import ROOT, TIMEOUT, paste

if sys.platform == "linux":
    import termios
    from cli_examples import Pipeline
else:
    Pipeline = unittest.TestCase

NAME = "files.exe" if os.name == "nt" else "files"
binary = ROOT / "zig-out/bin" / NAME


class Snapshots(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory(prefix="Files test ")
        self.addCleanup(work.cleanup)
        self.cwd = Path(work.name)
        (self.cwd / "zebra").mkdir()
        (self.cwd / "alpha.txt").write_bytes(b"Preview marker\n")
        (self.cwd / ".private").touch()

    def cli(self, *args, status=0):
        p = subprocess.run([binary, *args], cwd=self.cwd, input=b"", capture_output=True,
                           timeout=TIMEOUT, start_new_session=os.name == "posix")
        self.assertEqual(p.returncode, status, (args, p.stderr[:200]))
        output, other = (p.stderr, p.stdout) if status else (p.stdout, p.stderr)
        self.assertEqual(other, b"")
        self.assertTrue(output.strip())
        text = output.decode("utf-8")
        self.assertNotRegex(text, r"[\x00-\x09\x0b-\x1f\x7f-\x9f]")
        return text

    def test_help_and_errors(self):
        usage = self.cli("--help")
        self.assertEqual(usage, self.cli("-h"))
        for flag in ("--multi", "--snapshot", "--theme", "--hidden", "--filter", "--print0", "--inspect-layout"):
            self.assertIn(flag, usage)
        for flags in ("--unknown", "--snapshot", "--snapshot 80", "--snapshot 0 12",
                      "--inspect-layout 20", "--inspect-layout 0 2", "--inspect-layout 8192 129",
                      "--inspect-layout 10 24 --inspect-layout 10 25",
                      "--snapshot 80 bad", "--theme unknown", "--filter", "zebra zebra"):
            with self.subTest(flags=flags):
                self.cli(*flags.split(), status=2)
        for path in ("missing", "alpha.txt"):
            with self.subTest(path=path):
                self.cli("--snapshot", "80", "12", path, status=1)

    def test_directory_first_and_hidden(self):
        frame = self.cli("--snapshot", "80", "12")
        self.assertLess(frame.index("zebra/"), frame.index("alpha.txt"))
        self.assertNotIn(".private", frame)
        self.assertIn(".private", self.cli("--snapshot", "80", "12", "--hidden"))

    def test_layout_viewer_preserves_the_source_size_and_reports_real_clipping(self):
        name = "station-hourly-observations-2025-09-14-corrected-latitudes.csv"
        (self.cwd / name).write_bytes(b"x" * 8600)
        opts = ("--filter", "station", "--theme", "paper")
        frame = self.cli("--snapshot", "56", "16", *opts)
        inspected = self.cli("--snapshot", "96", "24", "--inspect-layout", "56", "16", *opts)
        for y, line in enumerate(frame.splitlines()):
            self.assertEqual(line, inspected.splitlines()[y][:56].rstrip())
        self.assertIn("62 cells in 45", inspected)
        self.assertIn("Text clipped", inspected)
        self.assertIn("Focus         filter", inspected)
        self.assertIn("Pointer       files", inspected)
        self.assertIn("U+2026", inspected)
        for width, height in ((56, 16), (36, 8)):
            resized = self.cli("--snapshot", str(width), str(height), "--inspect-layout", "56", "16", *opts)
            self.assertEqual(len(resized.splitlines()), height)
            self.assertIn("62 in 45", resized)
            self.assertIn("Esc Close", resized)

    def test_partial_folder_preview(self):
        folder = self.cwd / "zebra"
        for index in range(129):
            (folder / f".hidden{index}").touch()
        frame = self.cli("--snapshot", "96", "6")
        self.assertIn("Partial", frame)
        self.assertIn("No visible entries in sample", frame)
        self.assertNotIn("Empty directory", frame)

    def test_filter_selects_preview(self):
        for theme in ("harbor", "paper", "dark", "light"):
            with self.subTest(theme=theme):
                frame = self.cli("--snapshot", "96", "16", "--theme", theme, "--filter", "alpha")
                self.assertIn("alpha.txt", frame)
                self.assertIn("Preview marker", frame)
                self.assertNotIn("zebra/", frame)

    def test_dash_path_and_narrow_view(self):
        folder = self.cwd / "-dash"
        folder.mkdir()
        (folder / "東京.txt").touch()
        for width, height in ((16, 4), (40, 10), (96, 16)):
            with self.subTest(width=width):
                frame = self.cli("--snapshot", str(width), str(height), "--", folder.name)
                self.assertEqual(len(frame.splitlines()), height)
                self.assertIn("-dash/", frame)
                self.assertNotIn("alpha.txt", frame)
                if width >= 40:
                    self.assertIn("東京.txt", frame)

    @unittest.skipUnless(os.name == "posix", "POSIX filenames")
    def test_blank_and_escaped_labels(self):
        folder = self.cwd / "zebra"
        for name in ("   ", "ab\ncd", "ab?cd", r"ab\ncd"):
            (folder / name).touch()
        frame = self.cli("--snapshot", "80", "8", folder)
        for label in (r"\x20 \x20", r"ab\ncd", "ab?cd", r"ab\\ncd"):
            self.assertIn(label, frame)

    @unittest.skipUnless(os.name == "posix", "POSIX filenames")
    def test_control_bytes_in_names_and_content(self):
        folder = self.cwd / "zebra"
        (folder / "a\n\x1b]9;name\x07").write_bytes(b"before\x1b]9;line\x07after\n")
        frame = self.cli("--snapshot", "96", "16", folder)
        self.assertEqual(len(frame.splitlines()), 16)
        self.assertIn("name", frame)


@unittest.skipUnless(sys.platform == "linux", "Linux controlling terminal")
class Selection(Pipeline):
    mouse_mode = 1003

    def launch(self, *args):
        env = dict(os.environ, TERM="xterm-256color", NO_COLOR="1", TIDAL_REDUCED_MOTION="1")
        self.start_client(binary, env, "/", 96, 16, args=args)

    def select_path(self, keys, path=None, *, delimiter=b"\n"):
        expected = b"" if path is None else os.fsencode(path.resolve()) + delimiter
        self.assertEqual(self.finish_attached(keys), expected)
        self.assertEqual(termios.tcgetattr(self.slave), self.before)

    def test_multi_across_directories_and_filters(self):
        child = self.cwd / "folder"
        child.mkdir()
        first = child / "same name"
        second = self.cwd / "same name"
        first.write_bytes(b"Nested preview")
        second.touch()
        self.launch("--multi", "--print0")
        self.command(b"\r", "Nested preview")
        self.command(b" ", "Review 1")
        self.command(b"\x7f", "folder/")
        self.command(b"/same name\r", "Review 2")
        self.command(b"\x12", "[x]")
        # A buffered Enter before the first review frame cannot confirm.
        self.command(b"\x1bOR\r", "Review paths")
        self.command(b"\x1b[A", "1/2")
        self.command(b"\x1b", "same name")
        self.command(b"\x1bOR", "Review paths")
        self.assertEqual(self.finish_attached(b"\r"), os.fsencode(first) + b"\0" + os.fsencode(second) + b"\0")

    def test_multi_gone_or_replaced(self):
        first, second = self.cwd / "a", self.cwd / "b"
        first.touch()
        second.touch()
        self.launch("--multi")
        self.command(b" \x1b[B ", "Review 2")
        self.command(b"\x1bOR", "Review paths")
        second.unlink()
        self.command(b"\r", "Unavailable")
        second.mkdir()
        self.command(b"\r", "Unavailable")
        self.command(b" \r", "1/1")
        self.select_path(b"\r", first)

    def test_multi_remove_waits_for_visible_selection_and_keeps_mouse_actions(self):
        for name in ("a", "b", "c"):
            (self.cwd / name).touch()
        self.launch("--multi")
        self.command(b" \x1b[B \x1b[B ", "Review 3")
        self.command(b"\x1bOR", "3/3")
        # Navigation can repeat, but Space must not remove an unseen choice.
        self.command(b"\x1b[A\x1b[A ", "1/3")
        self.command(b"  ", "1/2")  # The replacement at index zero is new.
        self.command(b"\x1b[<0;4;3M\x1b[<0;4;3m", "2/2")
        self.command(b"\x1b[<0;16;16M\x1b[<0;16;16m", "1/1")
        self.select_path(b"\r", self.cwd / "b")

    def test_multi_remove_keeps_unavailable_status_on_the_same_path(self):
        for name in ("a", "b", "c"):
            (self.cwd / name).touch()
        self.launch("--multi")
        self.command(b" \x1b[B \x1b[B ", "Review 3")
        self.command(b"\x1bOR", "3/3")
        (self.cwd / "b").unlink()
        self.command(b"\r", "Unavailable")
        self.expect("Retry")
        for move, position, remaining in [(b"\x1b[B", "3/3", "2/2"), (b"\x1b[A", "1/2", "1/1")]:
            self.command(move, position)
            self.command(b" ", remaining)
            self.expect("Unavailable")
            self.expect("Retry")
        (self.cwd / "b").touch()
        self.select_path(b"\r", self.cwd / "b")

    def test_multi_invalid_bytes_and_resize(self):
        first = self.cwd / os.fsdecode(b"a\n\xff\x1b]9;bad\x07")
        second = self.cwd / r"a\n"
        first.touch()
        second.touch()
        self.launch("--multi", "--print0")
        self.command(b" \x1b[B ", "Review 2")
        self.resize(36, 8)
        self.command(b"\x1bOR", "Review paths")
        self.command(b"\x1b[A", r"\xff")
        self.resize(24, 4)
        self.expect("Grow to")
        self.command(b"\r", "Grow to")
        self.resize(96, 16)
        self.expect("Review paths")
        self.assertEqual(self.finish_attached(b"\r"), os.fsencode(first) + b"\0" + os.fsencode(second) + b"\0")
        self.assertNotIn(b"\x1b]9;", self.output)
        self.assertNotIn(b"\xff", self.output)

    def test_multi_failed_reload_keeps_previous_marks(self):
        child = self.cwd / "folder"
        child.mkdir()
        path = self.cwd / "outside"
        path.touch()
        self.launch("--multi")
        self.command(b"\x1b[B ", "Review 1")
        self.command(b"\x1b[A\r", "Empty directory")
        child.rmdir()
        self.command(b"\x12", "Entry gone")
        self.command(b"\x1bOR", "Review paths")
        self.select_path(b"\r", path)

    def test_multi_mouse_and_line_output(self):
        safe = self.cwd / "a"
        safe.touch()
        (self.cwd / "b\n").touch()
        self.launch("--multi")
        self.command(b"\x1b[<0;2;2M\x1b[<0;2;2m", "Review 1")
        self.command(b"\x1b[B ", "Redirect --print0")
        self.command(b"\x1bOR", "Review paths")
        self.select_path(b"\r", safe)

    def test_multi_cancel(self):
        (self.cwd / "item").touch()
        self.launch("--multi")
        self.command(b" ", "Review 1")
        self.command(b"\x1bOR", "Review paths")
        self.select_path(b"q")

    def test_enter_parent_and_reenter(self):
        folder = self.cwd / "new folder"
        folder.mkdir()
        picked = folder / "child.txt"
        picked.write_bytes(b"Inside folder\n")
        (self.cwd / "alpha.txt").touch()
        self.launch()
        self.expect("alpha.txt")
        self.command(b"\r", "Inside folder")
        self.command(b"\x7f", "alpha.txt")
        self.command(b"\r", "Inside folder")
        self.select_path(b"\r", picked)

    def test_layout_viewer_keeps_input_out_of_the_live_picker(self):
        picked = self.cwd / "a-very-long-filename-to-inspect-in-a-tiny-pane.txt"
        picked.write_bytes(b"Selected document\n")
        (self.cwd / "b.txt").touch()
        self.launch("--inspect-layout", "27", "8")
        self.expect("Text clipped")
        self.command(b"\r" + paste("b.txt") + b"q\t", "Back")
        self.command(b"\t", "Close")
        self.command(b"\x1b[24~", "Selected document")
        self.command(b"\x1b[24~", "Text clipped")
        self.command(b"\x1b", "Selected document")
        self.select_path(b"\r", picked)

    def test_paste_and_move_with_filter_active(self):
        (self.cwd / "a.txt").touch()
        (self.cwd / "b-note").write_bytes(b"First match\n")
        picked = self.cwd / "c-note"
        picked.write_bytes(b"Second match\n")
        self.launch()
        self.command(b"/" + paste("note"), "First match")
        self.command(b"\x1b[B", "Second match")
        self.select_path(b"\r", picked)

    def test_show_hidden_and_type(self):
        picked = self.cwd / ".private"
        picked.touch()
        (self.cwd / "visible").touch()
        self.launch()
        self.expect("visible")
        self.assertNotIn(b".private", self.output)
        self.command(b".", ".private")
        self.select_path(b"/priv\r", picked)

    def test_cancel_after_filter(self):
        (self.cwd / "a.txt").touch()
        (self.cwd / "b.txt").write_bytes(b"Second entry\n")
        self.launch()
        self.command(b"/b", "Second entry")
        os.write(self.master, b"\x1b")
        self.expect("a.txt")
        self.select_path(b"q")

    def test_help_and_preview_toggles(self):
        (self.cwd / "a.txt").write_bytes(b"First preview\n" + b"more\n" * 24)
        (self.cwd / "b.txt").write_bytes(b"Next preview\n")
        self.launch()
        self.expect("First preview")
        self.command(b"?", "Files help")
        os.write(self.master, b"\x1b")
        self.command(b"", "First preview")
        self.command(b"\t\x1b[B", "Scroll")
        self.command(b"", "b.txt")
        self.assertNotIn(b"Next preview", self.output)
        self.command(b"\t\x1b[B", "Next preview")
        self.select_path(b"q")

    def test_context_help_preserves_literal_filter_and_preview(self):
        (self.cwd / "other").touch()
        target = self.cwd / "q?.txt"
        target.write_bytes(b"Selected text\n")
        self.launch()
        self.command(b"/q?", "Selected text")
        self.command(b"\x1bOP", "Filter keys")
        self.command(b"\x1bOP", "q?.txt")
        self.command(b"\t\x1bOP", "Return to filter")
        self.command(b"\x1bOP", "Filter")
        self.command(b"\t", "q?.txt")
        self.select_path(b"\r", target)

    def test_deleted_or_changed_entry_needs_reload(self):
        picked = self.cwd / "changed"
        picked.write_text("before")
        self.launch()
        self.expect("before")
        picked.unlink()
        self.command(b"\r", "Entry gone")
        picked.mkdir()
        self.command(b"\r", "Entry changed")
        self.command(b"\x12", "changed/")
        self.select_path(b"q")

    def test_reload_waits_for_replacement_to_be_shown(self):
        old = self.cwd / "old.log"
        old.touch()
        self.launch()
        self.expect("old.log")
        old.unlink()
        replacement = self.cwd / "replacement.log"
        replacement.touch()
        self.command(b"\x12\r", "replacement.log")
        self.select_path(b"\r", replacement)

    def test_reload_preserves_same_path_after_reordering(self):
        picked = self.cwd / "picked.log"
        picked.touch()
        self.launch()
        self.expect("picked.log")
        picked.write_text("new content")
        (self.cwd / "another.log").touch()
        self.select_path(b"\x12\r", picked)

    def test_exact_path_from_filter_and_ambiguous_labels(self):
        (self.cwd / "ab?cd").touch()
        picked = self.cwd / "ab\ncd"
        picked.touch()
        self.launch("--filter", "ab", "--print0")
        self.expect("ab\\ncd")
        self.expect("?cd")  # The filter highlight ends after ab.
        self.command(b"\x1bOQ", 'ab\\ncd"')
        self.select_path(b"\r", picked, delimiter=b"\0")

    def test_rejected_paste_cannot_accept_previous_match(self):
        (self.cwd / "a.txt").touch()
        picked = self.cwd / "b.txt"
        picked.touch()
        self.launch()
        self.expect("a.txt")
        self.command(b"/" + paste("b\r") + b"\r", "Check filter")
        self.select_path(b"b\r", picked)

    def test_raw_name_stays_off_terminal(self):
        picked = self.cwd / os.fsdecode(b"file\n\xff\x1b]9;unsafe\x07")
        picked.touch()
        self.launch("--print0")
        self.expect("unsafe")
        self.select_path(b"\r", picked, delimiter=b"\0")
        self.assertNotIn(b"\x1b]9;", self.output)
        self.assertNotIn(b"\xff", self.output)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--prefix", type=Path, default=ROOT / "zig-out")
    options, rest = parser.parse_known_args()
    binary = options.prefix.resolve() / "bin" / NAME
    unittest.main(argv=[sys.argv[0], *rest])
