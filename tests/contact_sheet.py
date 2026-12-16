"""PNG browser snapshots and redirected selection under a private controlling PTY."""
import argparse
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import unittest
import zlib

sys.path.insert(0, str(Path(__file__).resolve().parent))
from integration import ROOT, TIMEOUT, TerminalTest, paste

NAME = "contact-sheet.exe" if os.name == "nt" else "contact-sheet"
binary = ROOT / "zig-out" / "bin" / NAME
SPECIAL = "東京 beach\n\t\x1b]9;x\x07.png"
ESCAPED = r"東京 beach\n\t\x1b]9;x\x07.png"
ENV = dict(os.environ, TERM="xterm-256color", NO_COLOR="1")


def png(path, width, height=5):
    """Tiny RGB image. Vary dimensions to identify the loaded selection in a live frame."""
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    header = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    row = b"\x00" + bytes((13, 145, 212)) * width
    path.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) +
                     chunk(b"IDAT", zlib.compress(row * height)) + chunk(b"IEND", b""))


def cli(cwd, *args, data=b""):
    return subprocess.run([binary, *args], cwd=cwd, env=ENV, input=data, capture_output=True,
                          timeout=TIMEOUT, start_new_session=os.name == "posix",
                          creationflags=subprocess.DETACHED_PROCESS if os.name == "nt" else 0)


class Offline(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory(prefix="PNG sheet ")
        self.addCleanup(work.cleanup)
        self.cwd = Path(work.name)
        png(self.cwd / "-photo.png", 13)

    def run_cli(self, *args, data=b"", status=0):
        p = cli(self.cwd, *args, data=data)
        self.assertEqual(p.returncode, status, (args, p.stderr))
        self.assertNotIn(b"\x1b", p.stdout + p.stderr)
        if status:
            self.assertEqual(p.stdout, b"")
            self.assertTrue(p.stderr.startswith(b"contact-sheet: "), p.stderr)
        else:
            self.assertEqual(p.stderr, b"")
        return p.stdout.decode()

    def test_snapshot_from_paths_or_stream(self):
        self.assertIn("--read0", self.run_cli("--help"))
        for mode in ((), ("--mono",)):
            args = ("--snapshot", "90", "18", *mode, "--start", "2")
            frame = self.run_cli(*args, "--", "absent.png", "-photo.png")
            self.assertEqual(frame, self.run_cli(*args, "--read0", data=b"absent.png\0-photo.png\0"))
            self.assertIn("File not found", frame)
            self.assertIn("13×5", frame)
            preview = self.run_cli(*args, "--preview", "--", "absent.png", "-photo.png")
            self.assertNotIn("absent.png", preview)
            self.assertIn("-photo.png", preview)
            self.assertIn("13×5", preview)
        tiny = self.run_cli("--snapshot", "19", "5", "--", "-photo.png")
        self.assertIn("Resize", tiny)
        self.assertNotIn("-photo.png", tiny)

    @unittest.skipUnless(os.name == "posix", "requires a FIFO")
    def test_badge_for_malformed_and_nonregular_files(self):
        (self.cwd / "broken.png").write_bytes(b"\x89PNG\r\n\x1a\n")
        os.mkfifo(self.cwd / "pipe.png")
        for path, message in (("broken.png", "Invalid PNG"), ("pipe.png", "Not a file"),
                              (".", "Not a file")):
            with self.subTest(path=path):
                frame = self.run_cli("--snapshot", "60", "12", path)
                self.assertIn(message, frame)
                self.assertNotIn("Space", frame)
                self.assertNotIn("Enter", frame)

    def test_reject_before_opening_terminal_or_writing_output(self):
        for args in ((), ("--tty", "a"), ("--read0", "a"), ("--start", "2", "a"),
                     ("--start", "0", "a"), ("--images=bad", "a"),
                     ("--images=kitty", "--tty", "a"), ("--images=kitty", "--mono", "a"),
                     ("--snapshot", "0", "1", "a"), ("--snapshot", "8192", "8192", "a"),
                     ("--snapshot", "12", "6", "--print0", "a")):
            with self.subTest(args=args):
                self.run_cli(*args, status=2)
        for data in (b"", b"a\0\0b", b"a" * 4097, b"a\0" * 4097, b"a" * (256 * 1024 + 1)):
            with self.subTest(size=len(data)):
                self.run_cli("--snapshot", "60", "12", "--read0", data=data, status=2)


@unittest.skipUnless(sys.platform in ("linux", "darwin"), "requires a POSIX PTY")
class Browser(TerminalTest):
    def snapshot(self, *paths):
        """Locate visible cards and shortcuts without depending on fixed column widths."""
        frame = cli(self.cwd, "--snapshot", "96", "20", "--mono", *paths)
        self.assertEqual(frame.returncode, 0, frame.stderr)
        return frame.stdout.decode()

    def launch(self, *args, paths=None, size=(96, 20)):
        from tty_session import attached
        self.resize(*size)
        source = subprocess.DEVNULL if paths is None else subprocess.PIPE
        # The session leader compares termios before and after the browser,
        # before Darwin revokes the slave on session exit.
        cmd = [binary, "--tty" if paths is None else "--read0", *args]
        self.proc = subprocess.Popen(
            attached(cmd, self.slave), cwd=self.cwd, env=ENV, start_new_session=True,
            pass_fds=(self.slave,), stdin=source, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.addCleanup(self.proc.stdout.close)
        self.addCleanup(self.proc.stderr.close)
        self.addCleanup(self.reap)
        if paths is not None:
            with self.proc.stdin as stream:
                stream.write(b"".join(os.fsencode(path) + b"\0" for path in paths))
            self.proc.stdin = None
        self.expect("\x1b[?1049h")

    def result(self, keys, expected=b""):
        self.assertEqual(os.write(self.master, keys), len(keys))
        self.expect("\x1b[?1049l")
        out, err = self.proc.communicate(timeout=TIMEOUT)
        self.assertEqual((self.proc.returncode, err), (0, b""))
        self.assertEqual(out, expected)
        self.assertNotIn(b"\x1b_G", self.output)
        self.assertNotIn(b"\x1b]9;", self.output)
        for mode in (1002, 1004, 1006, 2004):
            self.assertIn(f"\x1b[?{mode}h".encode(), self.output)
            self.assertIn(f"\x1b[?{mode}l".encode(), self.output)

    def test_nul_pipeline_returns_marks_in_input_order(self):
        names = ["first choice.png", "not selected.png", SPECIAL]
        for width, name in enumerate(names, 10):
            png(self.cwd / name, width)
        self.launch("--print0", "--start", "3", paths=names)
        self.expect("12×5")
        self.command(b" ", "1 marked")
        self.command(b"\x1b[H", "10×5")
        self.command(b" ", "2 marked")
        self.result(b"\r", os.fsencode(names[0]) + b"\0" + os.fsencode(SPECIAL) + b"\0")

    def test_move_and_mark_in_one_packet_use_a_visible_thumbnail(self):
        names = ["first.png", "mark.png", "last.png"]
        for width, name in enumerate(names, 10):
            png(self.cwd / name, width)
        self.launch(*names)
        self.expect("10×5")
        self.command(b"\x1b[C", "11×5")  # Wait for the second decoder result.
        self.command(b"\x1b[D", "10×5")
        self.command(b"\x1b[C ", "1 marked")
        self.command(b"\x1b[C", "12×5")
        self.result(b"\r", b"mark.png\n")

    def test_mark_last_thumbnail_when_page_finishes_with_an_error(self):
        names = [f"card-{i}.png" for i in range(7)]
        for width, name in enumerate(names, 10):
            png(self.cwd / name, width)
        self.launch(*names, "missing.png", size=(120, 32))
        # This final result can share a frame with several earlier images.
        self.expect("File not found")
        self.command(b"\x1b[F\x1b[D ", "1 marked")
        self.command(b"\x1b[H", "10×5")
        self.result(b"\r", b"card-6.png\n")

    def test_skipped_mark_requires_review_on_a_single_card_page(self):
        names = ["first.png", "review.png", "last.png"]
        for width, name in enumerate(names, 10):
            png(self.cwd / name, width)
        self.launch(*names, size=(40, 10))
        self.expect("10×5")
        self.command(b"\x1b[C ", "Mark skipped  #2")
        self.command(b"\x1b[C", "12×5")
        self.command(b"\r", "11×5")
        self.command(b" ", "1 marked")
        self.result(b"\r", b"review.png\n")

    def test_default_line_escapes_controls(self):
        png(self.cwd / SPECIAL, 16)
        self.launch(SPECIAL)
        self.expect("16×5")
        self.result(b"\r", ESCAPED.encode() + b"\n")

    def test_unreadable_item_cannot_be_marked_or_accepted(self):
        (self.cwd / "bad.png").write_bytes(b"not a PNG")
        png(self.cwd / "ok.png", 19)
        self.launch("bad.png", "ok.png")
        self.expect("Invalid PNG")
        self.command(b" \r\x1b[C", "19×5")
        self.result(b"\r", b"ok.png\n")

    def test_page_preview_resize_and_cancel(self):
        names = [f"card-{n}.png" for n in range(10, 22)]
        for width, name in enumerate(names, 10):
            png(self.cwd / name, width)
        frame = self.snapshot(*names)
        page_size = sum(name in frame for name in names)
        self.assertTrue(0 < page_size < len(names) - 1)
        self.launch(*names)
        self.expect("10×5")
        self.command(b"\x1b[6~", f"{10 + page_size}×5")
        self.command(b"\t", "Grid")  # Preview's toggle back to the grid.
        self.command(b"\x1b[C", f"{11 + page_size}×5")
        self.command(b" ", "1 marked")
        self.resize(19, 5)
        self.expect("Resize")
        self.command(b"\r", "Resize")
        self.resize(96, 20)
        self.expect(f"{11 + page_size}×5")
        self.command(b"\t", "Preview")
        self.command(paste("q\r"), "1 marked")
        self.result(b"q")

    def test_click_card_then_accept(self):
        png(self.cwd / "left.png", 13)
        png(self.cwd / "right.png", 27)
        rows = self.snapshot("left.png", "right.png").splitlines()
        x, y = next((row.index("right.png") + 1, y) for y, row in enumerate(rows, 1) if "right.png" in row)
        button = f"\x1b[<0;{x};{y}".encode()
        self.launch("left.png", "right.png")
        self.expect("13×5")
        self.command(button + b"M" + button + b"m", "27×5")
        self.result(b"\r", b"right.png\n")

    def test_print_hint_requires_release_inside(self):
        png(self.cwd / "one.png", 15)
        column = self.snapshot("one.png").splitlines()[-1].index("Enter") + 1
        button = f"\x1b[<0;{column};20".encode()
        self.launch("one.png")
        self.expect("Enter")
        self.command(button + b"M\x1b[<0;1;1m ", "1 marked")
        self.command(b" ", "0 marked")
        self.result(button + b"M" + button + b"m", b"one.png\n")

    def test_print0_refuses_terminal(self):
        p = subprocess.run([binary, "--print0", "unused.png"], cwd=self.cwd, stdin=subprocess.DEVNULL,
                           stdout=self.slave, stderr=subprocess.PIPE, start_new_session=True, timeout=TIMEOUT)
        self.assertEqual(p.returncode, 2)
        self.assertIn(b"RawTerminalOutput", p.stderr)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--prefix", type=Path, default=ROOT / "zig-out")
    options, rest = parser.parse_known_args()
    binary = options.prefix.resolve() / "bin" / NAME
    unittest.main(argv=[sys.argv[0], *rest])
