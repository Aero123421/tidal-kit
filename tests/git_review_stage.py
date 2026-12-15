"""Exercise the Python hunk picker in disposable Git worktrees on Linux/macOS."""
from contextlib import ExitStack, contextmanager
import fcntl
import os
from pathlib import Path
import pty
import struct
import subprocess
import sys
import tempfile
import termios
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
from changes import terminal_reader
from tty_session import attached

APP = Path(__file__).resolve().parents[1] / "examples/git_review_stage.py"
CMD = [sys.executable, "-I", str(APP)]
ODD = "dir/:(glob)* [x]\t海\nfile"


class StageTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.repo = Path(tmp.name) / "project"
        self.repo.mkdir()
        self.env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
        self.env.update(HOME=tmp.name, XDG_CONFIG_HOME=tmp.name, GIT_CONFIG_NOSYSTEM="1",
                        GIT_CEILING_DIRECTORIES=tmp.name, TERM="xterm-256color", NO_COLOR="1")
        self.git("init", "-q")
        self.write(ODD, b"before\n")
        self.write("solo", b"before\n")
        self.git("add", ".")
        self.git("-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-qm", "initial")
        self.base = b"already staged\n" + b"context\n" * 20 + b"end"
        self.write(ODD, self.base)
        self.git("add", ODD)
        self.write(ODD, b"unstaged\n" + self.base + b"!")
        self.write("solo", b"after\n")

    def git(self, *args):
        return subprocess.check_output(["git", *args], cwd=self.repo, env=self.env, timeout=8)

    def write(self, name, data):
        path = self.repo / name
        path.parent.mkdir(exist_ok=True)
        path.write_bytes(data)

    def state(self):
        files = {p: p.read_bytes() for p in self.repo.rglob("*")
                 if ".git" not in p.parts and p.is_file()}
        return self.git("rev-parse", "HEAD"), files, (self.repo / ".git/index").read_bytes()

    @contextmanager
    def session(self, *args, width=90):
        master, slave = pty.openpty()
        self.addCleanup(os.close, master)
        self.addCleanup(os.close, slave)
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 16, width, 0, 0))
        with subprocess.Popen(attached([*CMD, *args]), start_new_session=True, cwd=self.repo,
                              env=self.env, stdin=slave, stdout=slave, stderr=slave) as child:
            try:
                wait = terminal_reader(master, child, bytearray())

                def send(keys, marker=None):
                    if isinstance(keys, tuple):
                        cols, rows = keys
                        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))
                    else:
                        os.write(master, keys + (b"\x1b[I" if marker else b""))
                    if marker:
                        return wait(marker)
                    return child.wait(timeout=8)

                wait("Space Mark")
                yield send
            finally:
                if child.poll() is None:
                    child.terminate()
                    child.wait(timeout=8)

    def test_first_change_visible_at_minimum_height(self):
        self.write("solo", b"one\ntwo\nthree\nbefore\n")
        self.git("add", "solo")
        self.write("solo", b"one\ntwo\nthree\nafter\n")
        before = self.state()
        result = subprocess.check_output([*CMD, "--path", "solo", "--snapshot", "36", "8"],
                                         cwd=self.repo, env=self.env)
        rows = result.splitlines()
        self.assertIn(b"0/1 marked", rows[0])
        self.assertIn(b"before", rows[-3])
        self.assertIn(b"after", rows[-2])
        self.assertIn(b"Space Mark", rows[-1])
        self.assertEqual(before, self.state())

    def test_reveal_replacements_on_entry_and_hunk_jumps_but_keep_manual_position(self):
        self.addCleanup(setattr, sys, "path", sys.path.copy())
        sys.path.insert(0, str(APP.parent))
        import git_review_stage as stage
        for name in ("solo", "three"):
            self.write(name, b"one\ntwo\nthree\nbefore\nfive\n")
            self.git("add", name)
            self.write(name, b"one\ntwo\nthree\nafter\nfive\n")
        before = self.state()
        with ExitStack() as stack, stage.Tidal(82, 13) as ui:
            app = stage.Review(stage.Changes(stage.snapshot(self.repo, ["solo", "three"])), stack)
            app.draw(ui)
            for key, hunk in (("n", 1), ("p", 0)):
                app.event(stage.KeyEvent("char", key))
                # Keys from the same read cannot mark an unseen hunk.
                app.event(stage.KeyEvent("char", " "))
                self.assertFalse(app.marked)
                for width, height in ((36, 9), (36, 8), (82, 13)):
                    ui.resize(width, height)
                    app.draw(ui)
                    self.assertEqual(app.view.info.hunk, hunk)
                    self.assertIn("before", ui.snapshot())
                    self.assertIn("after", ui.snapshot())
                app.event(stage.KeyEvent("up"))
                app.draw(ui)
                selected = app.view.info.selected
                ui.resize(36, 9)
                app.draw(ui)
                self.assertEqual(app.view.info.selected, selected)
            for key in (stage.KeyEvent("char", " "), stage.KeyEvent("enter")):
                app.event(key)
                app.draw(ui)
            self.assertIn("Stage in index?", ui.snapshot())
            self.assertIn("before", ui.snapshot())
            self.assertIn("after", ui.snapshot())
            self.assertFalse(app.confirmed)
        self.assertEqual(before, self.state())

    def test_pan_both_replacements_before_staging(self):
        self.addCleanup(setattr, sys, "path", sys.path.copy())
        sys.path.insert(0, str(APP.parent))
        import git_review_stage as stage

        edits = [("en.json", "Your next appointment", "Next visit"),
                 ("ja.json", "次回のご予約日時", "次回の予約")]

        def calendar(heading):
            return ('{\n  "calendar": {\n    "title": "Visits",\n'
                    f'    "heading": "{heading}",\n'
                    '    "format": "HH:mm"\n  }\n}\n').encode()

        for name, old, new in edits:
            self.write(name, calendar(old))
            self.git("add", name)
            self.write(name, calendar(new))
        before = self.state()
        with ExitStack() as stack, stage.Tidal(36, 9) as ui:
            changes = stage.Changes(stage.snapshot(self.repo, [name for name, _, _ in edits]))
            app = stage.Review(changes, stack)
            app.draw(ui)

            def press(key):
                app.event(stage.KeyEvent("char", key) if len(key) == 1 else stage.KeyEvent(key))
                if app.proposal:
                    app.event(stage.KeyEvent("char", "Y"))  # No confirmation before repaint.
                    self.assertFalse(app.confirmed)
                app.draw(ui)

            for key in (" ", "n", " ", "enter"):
                press(key)
            patch = app.proposal
            for hunk, (_, old, new) in enumerate(edits):
                if hunk:
                    press("n")
                selected = app.view.info.selected
                start = ui.snapshot()
                detail, footer = start.splitlines()[-2:]
                for hint in ("Esc Back", "Y Stage", "←→ Pan", "q Quit"):
                    self.assertIn(hint, footer)
                for hint in ("2 files", "n/p Hunk", "Worktree unchanged"):
                    self.assertIn(hint, detail)
                self.assertIn(new, start)
                self.assertNotIn(old, start)
                self.assertIn("…", start)
                steps = 2 if hunk == 0 else 1
                for _ in range(steps):
                    press("right")
                self.assertIn(old + '",', ui.snapshot())
                self.assertIn("←→ Pan", ui.snapshot().splitlines()[-1])
                self.assertTrue(all(ui.measure(line) == 36 for line in ui.snapshot().splitlines()))
                for _ in range(steps):
                    press("left")
                self.assertEqual(start, ui.snapshot())
                self.assertEqual((app.view.info.hunk, app.view.info.selected), (hunk, selected))
            for width, height in ((36, 8), (40, 9), (46, 9), (82, 13)):
                ui.resize(width, height)
                app.draw(ui)
                footer = ui.snapshot().splitlines()[-1]
                self.assertIn("←→ Pan", footer)
                self.assertIn("n/p", footer)
                self.assertEqual(app.view.info.selected, selected)
            self.assertTrue(app.view.info.split)
            self.assertIn("次回のご予約日時", ui.snapshot())
            self.assertEqual(ui.snapshot().count("n/p Hunk"), 1)
            self.assertIn("n/p Hunk", ui.snapshot().splitlines()[-1])
            self.assertEqual(app.marked, {0, 1})
            self.assertEqual(app.proposal, patch)
            self.assertFalse(app.confirmed)
        self.assertEqual(before, self.state())

    def test_layout_action_matches_the_first_redraw_after_resize(self):
        self.addCleanup(setattr, sys, "path", sys.path.copy())
        sys.path.insert(0, str(APP.parent))
        import git_review_stage as stage
        before = self.state()
        with ExitStack() as stack, stage.Tidal(71, 12) as ui:
            changes = stage.Changes(stage.snapshot(self.repo, ["solo"]))
            app = stage.Review(changes, stack)
            app.draw(ui)
            app.event(stage.KeyEvent("char", " "))
            app.draw(ui)
            for preview in (False, True):
                if preview:
                    app.event(stage.KeyEvent("enter"))
                for width in (71, 82, 71, 82):
                    ui.resize(width, 12)
                    app.draw(ui)
                    first = ui.snapshot()
                    footer = first.splitlines()[-1]
                    self.assertEqual(app.view.info.split, width >= 72)
                    self.assertEqual("s Unified" in footer, width >= 72)
                    self.assertNotIn("s Split", footer)
                    app.draw(ui)
                    self.assertEqual(first, ui.snapshot())
                app.event(stage.KeyEvent("char", "s"))
                app.draw(ui)
                self.assertFalse(app.view.info.split)
                x = ui.snapshot().splitlines()[-1].index("s Split")
                for kind in ("press", "release"):
                    app.event(stage.MouseEvent("left", kind, x, 11))
                app.draw(ui)
                self.assertTrue(app.view.info.split)
                self.assertIn("s Unified", ui.snapshot().splitlines()[-1])
                self.assertEqual(app.marked, {0})
                self.assertEqual(app.view.info.hunk, 0)
                self.assertFalse(app.confirmed)
        self.assertEqual(before, self.state())

    def test_partial(self):
        before = self.state()
        with self.session() as send:
            send(b"n", "Hunk 2/3")
            send(b" ", "Enter Review")
            send(b"n", "Hunk 3/3")
            send(b" ", "2/3 marked")
            send(b"\r", "Stage in index?")
            preview = send(b"g", "Y Stage")
            self.assertIn(b"@@ -19,4 +19,4 @@", preview)
            self.assertNotIn(b"+unstaged", preview)
            self.assertEqual(before, self.state())
            self.assertEqual(send(b"Y"), 0)
        self.assertEqual(before[:2], self.state()[:2])
        self.assertEqual(self.git("show", ":" + ODD), self.base + b"!")
        self.assertEqual(self.git("show", ":solo"), b"after\n")

    def test_back_and_cancel(self):
        before = self.state()
        with self.session(width=36) as send:
            send(b"Y", "Space Mark")
            send(b" ", "Enter Review")
            send(b"\r", "Y Stage")
            send(b"\x1b", "Space Unmark")
            send(b" ", "Space Mark")
            send(b" ", "Enter Review")
            send(b"\r", "Y Stage")
            self.assertEqual(send(b"q"), 0)
        self.assertEqual(before, self.state())

    def test_mouse_and_small_preview(self):
        before = self.state()
        with self.session() as send:
            send(b"\x1b[<0;2;16M\x1b[<0;2;16m", "Enter Review")
            send(b"\r", "Y Stage")
            send((30, 7), "Grow to")
            # A repeated resize paint cannot acknowledge this key.
            send(b"Y", "Y ignored")
            send((90, 16), "Y Stage")
            self.assertEqual(send(b"q"), 0)
        self.assertEqual(before, self.state())

    def test_stale(self):
        for staged in (False, True):
            with self.session() as send:
                send(b" ", "Enter Review")
                send(b"\r", "Y Stage")
                if staged:
                    self.git("add", "solo")
                else:
                    self.write("solo", b"new change\n")
                before = self.state()
                self.assertEqual(send(b"Y"), 1)
            self.assertEqual(before, self.state())

    def test_subdir(self):
        with self.session("--repo", "dir", "--path", ODD[4:]) as send:
            send(b" ", "1/2 marked")
            send(b"\r", "Y Stage")
            self.assertEqual(send(b"Y"), 0)
        self.assertEqual(self.git("show", ":" + ODD), b"unstaged\n" + self.base)
        self.assertEqual(self.git("show", ":solo"), b"before\n")

    def test_repeated_context(self):
        # Omitting the insertion changes the new-side line number. Applying
        # with the old offset could target a different, identical line.
        self.write("solo", b"A\n" * 50)
        self.git("add", "solo")
        self.write("solo", b"new\n" * 9 + b"A\n" * 30 + b"B\n" + b"A\n" * 19)
        with self.session("--path", "solo") as send:
            send(b"n", "Hunk 2/2")
            send(b" ", "Enter Review")
            send(b"\r", "Y Stage")
            self.assertEqual(send(b"Y"), 0)
        self.assertEqual(self.git("show", ":solo"), b"A\n" * 30 + b"B\n" + b"A\n" * 19)

    def test_alternate_index(self):
        index = (self.repo / ".git/index").read_bytes()
        self.write(".git/alt", index)
        self.env["GIT_INDEX_FILE"] = str(self.repo / ".git/alt")
        before = self.state()
        with self.session("--repo", "dir", "--path", ODD[4:]) as send:
            send(b" ", "Enter Review")
            send(b"\r", "Y Stage")
            self.assertEqual(send(b"Y"), 0)
        self.assertEqual(before, self.state())
        self.assertEqual(self.git("show", ":" + ODD), b"unstaged\n" + self.base)

    def test_locked_index(self):
        before = self.state()
        with self.session() as send:
            send(b" ", "Enter Review")
            send(b"\r", "Y Stage")
            self.write(".git/index.lock", b"occupied")
            self.assertEqual(send(b"Y"), 1)
        self.assertEqual(before, self.state())
        self.assertEqual((self.repo / ".git/index.lock").read_bytes(), b"occupied")

    def test_mixed(self):
        self.git("add", ".")
        self.write("mode", b"before\n")
        self.git("add", "mode")
        (self.repo / "mode").chmod(0o755)
        self.write("mode", b"private\n")
        self.write("solo", b"")
        before = self.state()
        with self.session() as send:
            send(b" ", "1 skipped")
            send(b"\r", "Y Stage")
            self.assertEqual(send(b"Y"), 0)
        self.assertEqual(before[:2], self.state()[:2])
        self.assertEqual(self.git("show", ":solo"), b"")
        self.assertEqual(self.git("show", ":mode"), b"before\n")
        self.assertTrue(self.git("ls-files", "--stage", "mode").startswith(b"100644"))

    def test_skipped(self):
        for name in ("bad", "gone", "mode", "binary"):
            self.write(name, b"before\n")
        self.git("add", ".")
        self.write("bad", b"private\xff\n")
        self.write("binary", b"private\x00\n")
        (self.repo / "gone").unlink()
        self.write("mode", b"private\n")
        (self.repo / "mode").chmod(0o755)
        before = self.state()
        result = subprocess.check_output([*CMD, "--snapshot", "60", "12"], cwd=self.repo, env=self.env)
        self.assertIn(b"Skipped 4", result)
        self.assertNotIn(b"private", result)
        self.assertEqual(before, self.state())


if __name__ == "__main__":
    unittest.main()
