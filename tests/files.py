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
        for flag in ("--snapshot", "--theme", "--hidden", "--filter", "--print0"):
            self.assertIn(flag, usage)
        for flags in ("--unknown", "--snapshot", "--snapshot 80", "--snapshot 0 12",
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
