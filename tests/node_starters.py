"""Use the installed JS and TS starter applications in private Linux PTYs."""
import fcntl
import os
from pathlib import Path
import subprocess
import sys
import termios
import unittest

from integration import TerminalTest
from tty_session import attached


class Starters(TerminalTest):
    def launch(self, folder, *args, pipe=False):
        self.flags = fcntl.fcntl(self.slave, fcntl.F_GETFL)
        env = dict(os.environ, TERM="xterm-256color", NO_COLOR="1",
                   PATH=str(projects / "node_modules/.bin") + os.pathsep + os.environ["PATH"])
        self.proc = subprocess.Popen(
            attached(["node", *args], fd=2), start_new_session=True, cwd=projects / folder, env=env, stdin=self.slave,
            stdout=subprocess.PIPE if pipe else self.slave, stderr=self.slave)
        if pipe:
            self.addCleanup(self.proc.stdout.close)
        self.addCleanup(self.reap)

    def quit(self, keys, expected=None):
        self.assertEqual(os.write(self.master, keys), len(keys))
        self.expect("\033[?1049l")
        self.assertEqual(self.proc.wait(timeout=4), 0)
        if expected is not None:
            self.assertEqual(self.proc.stdout.read(), expected)
        self.assertEqual(termios.tcgetattr(self.slave), self.before)
        self.assertEqual(fcntl.fcntl(self.slave, fcntl.F_GETFL), self.flags)

    def test_mouse_choice_goes_to_pipe_after_restore(self):
        self.resize(40, 10)
        self.launch("palette", "run.mjs", pipe=True)
        self.expect("Coral")
        # Row four starts below the heading and editable query field.
        self.quit(b"\033[<0;11;6M\033[<0;11;6m\r", b"#ff8866\n")

    def test_cancel_color_without_ansi_or_text(self):
        self.launch("palette", "run.mjs", pipe=True)
        self.expect("Pick a color")
        self.quit(b"\033", b"")

    def test_tiny_palette_only_offers_pick_when_it_has_a_match(self):
        self.resize(24, 4)
        self.launch("palette", "run.mjs", pipe=True)
        self.expect("1/6")
        self.command(b"blue", "1/2")
        self.command(b"\033[B", "2/2")
        self.expect("Ice blue")
        self.command(b"x\r", "No matching colors")
        self.expect("Edit filter")
        self.command(b"\x7f", "Deep blue")
        self.quit(b"\r", b"#709aff\n")

    def test_bytes_navigation_on_a_sparse_file(self):
        source = self.cwd / "海.bin"
        with source.open("wb") as data:
            data.write(b"\x1b[31mTidal\x00")
            data.seek(16_000_000)
            data.write(b"Z")
        self.resize(80, 24)
        self.launch("bytes", "main.js", source)
        self.expect("1b 5b 33 31 6d")
        self.expect("·[31mTidal·")
        self.assertNotIn(b"\x1b[31mTidal", self.output)
        self.command(b"\033[F", "00f42400")
        self.resize(24, 6)
        self.expect("00f423f4")
        self.expect("Quit")
        self.command(b"?", "File navigation")
        self.expect("Home/End")
        self.assertEqual(os.write(self.master, b"\033"), 1)
        self.expect("00f42400")
        self.command(b"\033[H", "00000000")
        self.expect("1b 5b 33 31")
        self.command(b"\033[F", "00f42400")
        self.expect("5a")
        self.quit(b"q")
        self.assertEqual(source.stat().st_size, 16_000_001)

    def test_empty_file(self):
        source = self.cwd / "empty"
        source.touch()
        self.launch("bytes", "main.js", source)
        self.expect("Empty file")
        self.quit(b"q")


if __name__ == "__main__":
    projects = Path(sys.argv.pop(1)).resolve()
    unittest.main()
