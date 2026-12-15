"""Verify focus-sensitive output through the shipped Zig app entry points."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
from integration import ROOT, TIMEOUT, TerminalTest, paste

OUT = b"\x1b[O"
IN = b"\x1b[I"
DOWN = b"\x1b[B"
SAVE = b"\x13"


@unittest.skipUnless(sys.platform in ("linux", "darwin"), "requires a foreground PTY")
class Focus(TerminalTest):
    bin_dir = ROOT / "zig-out" / "bin"

    def launch(self, app, *args, data=b""):
        from tty_session import attached
        editor = app == "editor"
        self.resize(96, 18)
        self.proc = subprocess.Popen(
            attached([self.bin_dir / app, *args], self.slave),
            start_new_session=True, pass_fds=(self.slave,), cwd=self.cwd,
            stdin=self.slave if editor else subprocess.PIPE,
            stdout=self.slave if editor else subprocess.PIPE, stderr=subprocess.PIPE,
            env=dict(os.environ, TERM="xterm-256color", NO_COLOR="1"))
        self.addCleanup(self.reap)
        if not editor:
            self.proc.stdin.write(data)
            self.proc.stdin.close()
            self.proc.stdin = None
        self.expect("\x1b[?1004h")

    def result(self, keys):
        self.assertEqual(os.write(self.master, keys), len(keys))
        # Choose is inline. All these apps restore focus reporting, and
        # tty_session checks termios before the session leader exits.
        self.expect("\x1b[?1004l")
        out, err = self.proc.communicate(timeout=TIMEOUT)
        self.assertEqual((self.proc.returncode, err), (0, b""))
        return out

    def test_editor_keeps_the_file_and_unsaved_changes(self):
        path = self.cwd / "notes.txt"
        path.write_bytes(b"KEEP\n")
        self.launch("editor", path.name)
        self.expect("^S Save")
        self.command(OUT + paste("BAD") + SAVE, "^S Save")
        self.assertEqual(path.read_bytes(), b"KEEP\n")
        self.command(b"ok\x11", "Unsaved changes")
        self.command(OUT + b"d", "Unsaved changes")
        self.result(SAVE + b"\x11")
        self.assertEqual(path.read_bytes(), b"okKEEP\n")

    def test_compose(self):
        self.launch("compose")
        self.expect("Compose")
        out = self.result(OUT + paste("bad") + SAVE + IN + paste("new") + SAVE)
        self.assertEqual(out, b"new")

    def test_preferences_takes_input_from_the_foreground_session_only(self):
        self.launch("preferences", "--from", "-", data=b'{"name":"Ari","daily_digest":false}')
        self.expect("Ari")
        self.command(OUT + paste("BAD") + SAVE + b"\r", "Ari")
        self.command(IN + paste("a") + SAVE, "Print JSON?")
        self.command(OUT + b"\033[C\033[C\r", "Print JSON?")
        self.command(IN + b"\r", "Notifications")  # Back is still focused.
        self.command(SAVE, "Print JSON?")
        out = self.result(b"\033[C\033[C\r")
        self.assertEqual(json.loads(out), {"name": "Aria", "daily_digest": False})

    def test_preferences_routes_a_split_paste_after_shift_tab(self):
        self.launch("preferences", "--from", "-", data=b'{"name":"Ari","daily_digest":false}')
        self.expect("Ari")
        self.command(b"\t", "Daily email digest")
        # Refocus forces a full paint. Shift+Tab selects Name and the
        # beginning of a paste shares its read. Wait for the intervening
        # paint before completing the opening delimiter.
        packet = IN + b"\x1b[Z\x1b[200"
        self.assertEqual(os.write(self.master, packet), len(packet))
        self.expect("Notifications")
        self.command(b"~a\x1b[201~" + SAVE, "Print JSON?")
        out = self.result(b"\033[C\033[C\r")
        self.assertEqual(json.loads(out), {"name": "Aria", "daily_digest": False})

    def test_preferences_routes_a_split_paste_after_validation(self):
        self.launch("preferences", "--from", "-", data=b'{"name":"Ari","daily_digest":false}')
        self.expect("Ari")
        self.command(b"\x15\t", "Required")
        # Ctrl+S returns focus to the empty field. The paste that starts
        # after the shortcut belongs to that field even across a paint.
        packet = IN + SAVE + b"\x1b[200"
        self.assertEqual(os.write(self.master, packet), len(packet))
        self.expect("Notifications")
        self.command(b"~Alice\x1b[201~", "Alice")
        self.command(SAVE, "Print JSON?")
        out = self.result(b"\033[C\033[C\r")
        self.assertEqual(json.loads(out), {"name": "Alice", "daily_digest": False})

    def test_scroll_form(self):
        self.launch("scroll-form")
        self.expect("Notifications")
        out = self.result(OUT + SAVE + IN + b" " + SAVE)
        self.assertFalse(json.loads(out)["mentions"])

    def test_choose_multi(self):
        self.launch("choose", "--multi", data=b"apple\nbanana\ncherry\n")
        self.expect("cherry")
        out = self.result(OUT + b"\x14\r" + IN + DOWN + b"\r")
        self.assertEqual(out, b"banana\n")

    def test_jobs_wheel_and_resize(self):
        self.launch("jobs")
        self.expect("#000001")
        self.resize(42, 9)
        self.expect("#000001")
        out = self.result(OUT + b"\x1b[<65;3;3M" + IN + b"\r")
        self.assertEqual(out, b"#000001\n")

    def test_sheet(self):
        self.launch("sheet", "--tty", "--images=cells", "-", data=b"id,qty\napple,1\nbanana,2\n")
        self.expect("Export")
        self.assertEqual(self.result(OUT + DOWN + b"\r" + IN + b"\r"), b"apple\n")

    def test_timings(self):
        self.launch("timings", "--tty", "--images=cells", "-", data=b"10\n30\n20\n50\n15\n")
        self.expect("Timings")
        stats = json.loads(self.result(OUT + b"\x1b[F\r" + IN + b"\r"))
        self.assertEqual((stats["first"], stats["last"]), (1, 5))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--prefix", type=Path, default=ROOT / "zig-out")
    options, rest = parser.parse_known_args()
    Focus.bin_dir = options.prefix.resolve() / "bin"
    unittest.main(argv=[sys.argv[0], *rest])
