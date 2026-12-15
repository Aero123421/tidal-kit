"""Exercise tidal-review against temporary local Git repositories and a PTY."""
import argparse
import fcntl
import os
from pathlib import Path
import pty
import re
import select
import struct
import subprocess
import sys
import tempfile
import termios
import time
import unittest
from xml.etree import ElementTree

sys.path.insert(0, str(Path(__file__).resolve().parent))
from tty_session import attached

TIMEOUT = 8
LITERAL = "docs/海 [x]*.txt"
DECOY = "docs/海 x1.txt"


class GitReview(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix="tidal review ")
        self.addCleanup(tmp.cleanup)
        home = Path(tmp.name).resolve()
        self.repo = home / "試作 repo"
        self.repo.mkdir()
        # Keep inherited hooks, signing settings and alternate indexes out of the fixture.
        self.env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
        self.env.update(HOME=str(home), XDG_CONFIG_HOME=str(home), GIT_CONFIG_NOSYSTEM="1",
                        GIT_CEILING_DIRECTORIES=str(home), TERM="xterm-256color", NO_COLOR="1")
        self.git("init", "-q")
        self.git("config", "user.name", "Review Test")
        self.git("config", "user.email", "review@example.invalid")

    def git(self, *args):
        return subprocess.check_output(["git", *args], cwd=self.repo, env=self.env, timeout=TIMEOUT)

    def write(self, path, text):
        file = self.repo / path
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(text, encoding="utf-8")

    def commit(self, message):
        self.git("add", "-A")
        self.git("commit", "-qm", message)

    def state(self):
        files = {p.relative_to(self.repo): p.read_bytes() for p in self.repo.rglob("*")
                 if ".git" not in p.parts and p.is_file()}
        return self.git("rev-parse", "HEAD"), (self.repo / ".git/index").read_bytes(), files

    def review(self, *args, cwd=None, reject=False):
        p = subprocess.run([binary, *args], cwd=cwd or self.repo, env=self.env, input=b"",
                           capture_output=True, start_new_session=True, timeout=TIMEOUT)
        if reject:
            self.assertEqual(p.returncode, 1, p)
            self.assertEqual(p.stdout, b"", p)
            self.assertTrue(p.stderr.startswith((b"usage:", b"tidal-review:")), p)
            return p.stderr
        self.assertEqual((p.returncode, p.stderr), (0, b""), p)
        self.assertNotIn(b"\x1b", p.stdout)
        return p.stdout.decode()

    def test_comparisons(self):
        self.write("mixed.txt", "committed line\n")
        self.write("gone.txt", "deleted line\n")
        self.commit("initial")
        self.assertEqual(self.review(), "")
        self.assertIn("No tracked changes", self.review("--snapshot"))

        self.write("mixed.txt", "staged line\n")
        self.write("new.txt", "new addition\n")
        self.git("add", "-A")
        self.write("mixed.txt", "working line\n")
        (self.repo / "gone.txt").unlink()
        self.write("untracked.txt", "untracked line\n")
        before = self.state()
        self.assertEqual(self.review(), "gone.txt\nmixed.txt\nnew.txt\n")
        self.assertEqual(self.review("--staged", "--list"), "mixed.txt\nnew.txt\n")
        self.assertEqual(self.review("--unstaged"), "gone.txt\nmixed.txt\n")
        for flags, old, new, excluded in [
            ([], "committed", "working", "staged"),
            (["--staged"], "committed", "staged", "working"),
            (["--unstaged"], "staged", "working", "committed"),
        ]:
            with self.subTest(flags=flags):
                view = self.review("--snapshot", "--file", "mixed.txt", *flags)
                self.assertIn(old + " line", view)
                self.assertIn(new + " line", view)
                self.assertNotIn(excluded + " line", view)
        self.assertIn("deleted line", self.review("--snapshot", "--file", "gone.txt"))
        self.assertEqual(self.state(), before)

    def test_base(self):
        self.write("common", "root\n")
        self.commit("common ancestor")
        self.write("upstream-only", "other branch\n")
        self.commit("upstream change")
        self.git("branch", "upstream")
        self.git("checkout", "-qb", "topic", "HEAD~")
        self.write("topic-only", "committed topic\n")
        self.commit("topic change")
        self.write("common", "staged\n")
        self.git("add", "common")
        self.write("topic-only", "uncommitted edit\n")
        self.assertEqual(self.review("--base", "upstream"), "topic-only\n")
        view = self.review("--base", "upstream", "--snapshot")
        self.assertIn("committed topic", view)
        self.assertNotIn("uncommitted edit", view)

    def test_paths_and_exports(self):
        for path in (LITERAL, DECOY, "root.txt"):
            self.write(path, "old value\n")
        self.commit("initial")
        self.write(LITERAL, "東京<&>\n")
        self.write(DECOY, "wrong patch\n")
        self.write("root.txt", "root edit\n")
        subdir = self.repo / "docs"
        expected = f"{LITERAL}\n{DECOY}\nroot.txt\n"
        self.assertEqual(self.review(cwd=subdir), expected)
        self.assertEqual(self.review("--repo", subdir, "--list", cwd=self.repo.parent), expected)
        view = self.review("--file", LITERAL, "--snapshot", cwd=subdir)
        self.assertEqual(len(view.splitlines()), 24)
        self.assertIn("Split", view)
        self.assertIn(LITERAL, view)
        self.assertIn("東京<&>", view)
        self.assertNotIn("wrong patch", view)
        unified = self.review("--file", LITERAL, "--unified", "--snapshot", "--height", "14")
        self.assertEqual(len(unified.splitlines()), 14)
        self.assertIn("Unified", unified)
        svg = ElementTree.fromstring(self.review("--file", LITERAL, "--svg", "--width", "60", "--height", "15"))
        self.assertEqual(svg.tag, "{http://www.w3.org/2000/svg}svg")
        self.assertEqual(svg.get("viewBox"), "0 0 600 300")
        self.assertIn("東京<&>", "".join(node.text or "" for node in svg.iterfind(".//{*}text")))

    def test_non_text_and_escaped_paths(self):
        self.write("keep", "unchanged\n")
        self.commit("initial")
        self.write("empty", "")
        (self.repo / "image").write_bytes(b"\x00binary payload")
        odd = "odd\tname\nwith\\slash"
        self.write(odd, "odd path\n")
        self.git("add", "-A")
        self.assertEqual(self.review("--list"), "empty\nimage\nodd\\tname\\nwith\\\\slash\n")
        self.assertEqual(self.review("--list", "-z"), f"empty\0image\0{odd}\0")
        self.assertIn("Metadata only", self.review("--file", "empty", "--snapshot"))
        binary_view = self.review("--file", "image", "--snapshot")
        self.assertIn("Binary file", binary_view)
        self.assertNotIn("binary payload", binary_view)

    def test_raw_listing_requires_redirection(self):
        self.write("keep", "first\n")
        self.commit("initial")
        self.write("keep", "second\n")
        master, slave = pty.openpty()
        try:
            p = subprocess.run([binary, "--list", "-z"], cwd=self.repo, env=self.env,
                               input=b"", stdout=slave, stderr=subprocess.PIPE,
                               start_new_session=True, timeout=TIMEOUT)
            self.assertEqual(p.returncode, 1, p)
            self.assertIn(b"requires redirected stdout", p.stderr)
            self.assertFalse(select.select([master], [], [], 0)[0])
        finally:
            os.close(master)
            os.close(slave)

    @unittest.skipUnless(sys.platform == "linux", "raw Linux filename bytes")
    def test_text_in_a_non_utf8_path(self):
        path = b"raw-\xff.txt"
        name = os.fsdecode(path)
        self.write(name, "first\n")
        self.commit("initial")
        self.write(name, "second\n")
        self.assertEqual(self.review("--list"), "raw-\\xff.txt\n")
        self.assertIn("second", self.review("--snapshot", "--file", name))

    def test_executable_bit_and_content(self):
        self.git("config", "core.fileMode", "true")
        self.write("script", "first\n")
        self.commit("initial")
        self.write("script", "second\n")
        (self.repo / "script").chmod(0o755)
        frame = self.review("--snapshot")
        self.assertIn("Mode 100644 -> 100755", frame)
        self.assertIn("second", frame)

    def test_file_map(self):
        for i in range(57):
            self.write(f"src/海{i:02d}.zig", "before\n")
        self.commit("initial")
        self.assertIn("No tracked changes", self.review("--map", "--snapshot"))
        for i in range(57):
            self.write(f"src/海{i:02d}.zig", "after\n" * (i + 1))
        bad = "src/海42.zig"
        (self.repo / bad).write_bytes(b"private \xff\n")
        before = self.state()
        args = ["--map", "--file", bad]
        # Reading this patch as text fails. The map only needs the listing.
        self.assertIn(b"UTF-8", self.review("--snapshot", "--file", bad, reject=True))
        wide = self.review(*args, "--snapshot", "--width", "120", "--height", "29")
        self.assertIn("File map   57 files", wide)
        self.assertIn("↑ additions", wide)
        self.assertIn("> M " + bad, wide)
        self.assertIn("Enter open", wide)
        self.assertNotIn("private", wide)
        narrow = self.review(*args, "--snapshot", "--width", "48", "--height", "15")
        self.assertIn("File map   15 groups", narrow)
        self.assertIn("Enter zoom", narrow)
        self.assertIn("src/", narrow)
        self.assertIn("◆", narrow)
        frame = self.review(*args, "--svg", "--width", "48", "--height", "15")
        self.assertEqual(ElementTree.fromstring(frame).get("viewBox"), "0 0 480 300")
        self.assertEqual(self.state(), before)

    def test_binary_map(self):
        self.write("readme", "main\n")
        self.commit("initial")
        for i in range(32):
            (self.repo / f"image{i:02d}").write_bytes(b"\0image")
        self.git("add", "-A")
        view = self.review("--staged", "--map", "--width", "28", "--height", "16", "--snapshot")
        self.assertIn("groups", view)
        self.assertIn("binary", view)
        self.assertNotIn("+0 -0", view)
        self.assertNotIn("scale", view)

    def test_errors(self):
        self.write("keep", "unchanged\n")
        self.commit("initial")
        for args in (["--wrong"], ["--map"], ["--map", "--list"], ["--map", "--map", "--svg"],
                     ["--base"], ["--repo"], ["--file"], ["--staged", "--unstaged"],
                     ["--base", "HEAD", "--staged"], ["--list", "--svg"], ["--svg", "--snapshot"],
                     ["--width", "0", "--snapshot"], ["--svg", "--height", "x"],
                     ["--snapshot", "--width", "8192", "--height", "129"],
                     ["--list", "--file", "keep"], ["--snapshot", "-z"],
                     ["--base", "missing-ref"], ["--base", "--help"],
                     ["--snapshot", "--file", "missing"], ["--repo", self.repo.parent]):
            with self.subTest(args=args):
                self.review(*args, reject=True)

    def test_interactive(self):
        gap = "context\n" * 24
        self.write("first", "old top\n" + gap + "old bottom\n")
        self.write("second", "old second\n")
        self.write("third", "original\n")
        self.commit("initial")
        self.write("first", "new top\n" + gap + "needle\n")
        self.write("second", "new second\n")
        (self.repo / "third").write_bytes(b"private \xff\n")
        head, index, files = self.state()
        error = self.review("--snapshot", "--file", "third", reject=True)
        self.assertIn(b"UTF-8", error)
        self.assertNotIn(b"private", error)
        master, slave = pty.openpty()
        self.addCleanup(os.close, master)
        self.addCleanup(os.close, slave)
        pending = bytearray()

        def resize(cols, rows):
            fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))

        def expect(text, *, repaint=False):
            token = text.encode()
            end = time.monotonic() + TIMEOUT
            while token not in pending:
                left = end - time.monotonic()
                if left <= 0:
                    self.fail(f"waiting for {text!r}, exit={child.poll()}, output={pending[-400:]!r}")
                # Git can finish after the focus event. Its incremental frame
                # may skip unchanged cells in the middle of the expected text.
                # Ask for a complete frame after a quiet interval, only during
                # commands. Startup, resize and terminal restore must work unaided.
                if not select.select([master], [], [], min(left, 0.15) if repaint else left)[0]:
                    if repaint:
                        os.write(master, b"\x1b[I")
                    continue
                pending.extend(os.read(master, 65536))
                self.assertLess(len(pending), 1024 * 1024)
                # Inline changes can switch bold on and off inside a word.
                # Remove only monochrome SGR. Keep cursor motion, mode
                # changes and the final restoration sequences observable.
                self.assertNotRegex(bytes(pending), rb"\x1b\[[0-9;]*(?:38|48);[25];")
                pending[:] = re.sub(rb"\x1b\[[0-9;]*m", b"", pending)
            del pending[:pending.index(token) + len(token)]

        def command(keys, text):
            # Focus-in requests a full repaint even for a one-digit hunk change.
            os.write(master, keys + b"\x1b[I")
            expect(text, repaint=True)

        resize(120, 20)
        # The session leader checks the restored termios before Darwin revokes the slave.
        with subprocess.Popen(attached([binary]), start_new_session=True, cwd=self.repo, env=self.env,
                              stdin=slave, stdout=slave, stderr=slave) as child:
            try:
                expect("\x1b[?1049h")
                expect("Hunk 1/2")
                expect("new top")
                self.assertFalse(termios.tcgetattr(slave)[3] & (termios.ECHO | termios.ICANON))
                command(b"j", "t New")
                command(b"t", "t Old")
                command(b"t", "t New")
                command(b"m", "File map   3 files")
                command(b"s", "linear")
                command(b"G\r", "This patch is not UTF-8.")
                command(b"mg\r", "new top")
                command(b"n", "Hunk 2/2")
                command(b"p", "Hunk 1/2")
                command(b"/needle\r", "Hunk 2/2")
                # The search prompt must capture the q even if Git is still busy.
                command(b"]/query\r", "No match in this file")
                command(b"]", "This patch is not UTF-8.")
                command(b"/quit\r", "No text to search")
                command(b"[", "new second")
                resize(60, 14)
                expect("Unified")
                expect("new second")
                resize(120, 20)
                expect("Split")
                expect("new second")
                command(b"[", "Hunk 2/2")  # Restore the last selected row in the first file.
                command(b" ", "1/3 viewed")
                expect("new second", repaint=True)
                command(b"\tk\r", "Hunk 2/2")
                command(b"fsecond\r", "new second")
                self.write("second", "refreshed second\n")
                files[Path("second")] = b"refreshed second\n"
                command(b"r", "refreshed second")
                command(b"", "0/3 viewed")  # The updated file must clear the review progress.
                expect("refreshed second")
                command(b"i", "No staged changes")
                command(b"l", "needs its parent")
                command(b"u", "new top")
                command(b"s", "Unified")
                os.write(master, b"q")
                expect("\x1b[?1002l")
                expect("\x1b[?1006l")
                expect("\x1b[?25h")
                expect("\x1b[?1049l")
                self.assertEqual(child.wait(timeout=TIMEOUT), 0)
            finally:
                if child.poll() is None:
                    child.kill()
        self.assertEqual(self.state(), (head, index, files))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path, nargs="?", default=Path("zig-out/bin/tidal-review"))
    args, remaining = parser.parse_known_args()
    binary = args.binary.resolve()
    unittest.main(argv=[sys.argv[0], *remaining])
