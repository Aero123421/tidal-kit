"""Drive the Python binding through real PTYs and pipes on Linux and macOS."""
import argparse
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import unittest

from integration import ROOT, TIMEOUT, TerminalTest, paste

PREFIX = ROOT / "zig-out"


def setUpModule():
    global sdk, env
    if sys.platform not in ("linux", "darwin"):
        raise unittest.SkipTest("Requires a POSIX PTY")
    tmp = tempfile.TemporaryDirectory(prefix="tidal python app ")
    unittest.addModuleCleanup(tmp.cleanup)
    sdk = Path(tmp.name)
    ext = ".dylib" if sys.platform == "darwin" else ".so"
    # Keep the test independent of other installations and checkout fallbacks.
    for name in ("tidal.py", "preview.py"):
        shutil.copyfile(ROOT / "bindings/python" / name, sdk / name)
    for name in ("libtidal", "libtidal_pixels"):
        shutil.copyfile(PREFIX / "lib" / (name + ext), sdk / (name + ext))
    env = dict(os.environ, TERM="xterm-256color", NO_COLOR="1",
               COLORTERM="truecolor", PYTHONPATH=str(sdk))
    for key in ("KITTY_WINDOW_ID", "TERM_PROGRAM", "TMUX", "STY", "ZELLIJ",
                "SSH_TTY", "SSH_CONNECTION", "SSH_CLIENT"):
        env.pop(key, None)


class Pipes(unittest.TestCase):
    def test_preview(self):
        preview = [sys.executable, sdk / "preview.py"]
        result = subprocess.run(preview, cwd=sdk, env=env, input=b"q", capture_output=True,
                                start_new_session=True, check=True, timeout=TIMEOUT)
        self.assertIn(b"Tide level", result.stdout)
        self.assertNotIn(b"\x1b", result.stdout)
        self.assertEqual(result.stderr, b"")
        result = subprocess.run([*preview, "-i"], cwd=sdk, env=env, input=b"q",
                                capture_output=True, start_new_session=True, timeout=TIMEOUT)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(b"exclusive TTY", result.stderr)
        self.assertEqual(result.stdout, b"")
        self.assertNotIn(b"\x1b", result.stderr)
        for options in (["--images=cells"], ["--images=kitty", "--ansi"],
                        ["--images=auto", "--ppm"], ["-i", "--images=bad"]):
            result = subprocess.run([*preview, *options], cwd=sdk, env=env, input=b"",
                                    capture_output=True, start_new_session=True, timeout=TIMEOUT)
            self.assertEqual(result.returncode, 2)
            self.assertIn(b"--images", result.stderr)
            self.assertEqual(result.stdout, b"")


# Use a tiny mutable source. Its bytes must be captured before draw_rgb
# returns, and an obscuring label must take precedence over a queued pane.
PANE_APP = """
import sys
from tidal import App, Action, KeyEvent
state = "start"
def draw(ui):
    ui.clear()
    ui.text(0, 0, "Image test")
    if state == "hide":
        return
    data = bytearray(b"RGB")
    ui.draw_rgb(data, 1, 1, 0, 1, 2, 1, fit="stretch", mode="half")
    data[:] = b"bad"
    assert ui.cell_at(0, 0).text == "I"
    if options.get("images") == "kitty":
        assert ui.cell_at(0, 1) is None
    else:
        assert ui.cell_at(0, 1).text == "▀"
    if state == "overlap":
        ui.text(0, 1, "X")
    if state == "snapshot":
        assert "▀▀" in ui.snapshot()
def event(e):
    global state
    if isinstance(e, KeyEvent):
        if e.text == "q":
            return Action.QUIT
        state = {"o": "overlap", "h": "hide", "s": "snapshot"}.get(e.text, "image")
        return Action.REDRAW
options = dict(images=sys.argv[1]) if len(sys.argv) > 1 else {}
with App(mouse=True, **options) as app:
    app.run(draw, event)
"""


POINTER_APP = """
import sys
from tidal import App, Action, KeyEvent, MouseEvent
label = "Ready"
def draw(ui):
    ui.clear()
    ui.text(0, 0, label)
def event(e):
    global label
    if isinstance(e, KeyEvent) and e.text == "q":
        return Action.QUIT
    if isinstance(e, MouseEvent):
        p = e.pixel
        source = f"{p.x},{p.y} in {p.cell_w}x{p.cell_h}" if p else "cells"
        label = f"{e.button} {e.kind} {e.x},{e.y} {source} {e.position}"
        return Action.REDRAW
with App(mouse=True, hover="hover" in sys.argv, mouse_pixels=sys.argv[1]) as app:
    app.run(draw, event)
"""


class Sessions(TerminalTest):
    def start_python(self, *args, color=False, **overrides):
        self.color = color
        self.proc = subprocess.Popen(
            [sys.executable, *args], cwd=self.cwd, env=dict(env, NO_COLOR="" if color else "1", **overrides),
            stdin=self.slave, stdout=self.slave, stderr=self.slave)
        self.addCleanup(self.reap)

    def test_viewer(self):
        self.resize(30, 5)
        self.start_python(sdk / "preview.py", "-i", color=True)
        self.expect("Tide level")
        self.expect("Fit: contain")
        self.expect("Target: 30x2  Cells: quadrants")
        self.expect("q quit  f fit  m to half")
        self.command(paste("q\x03f") + b"\x1b[C", "Fit: cover")
        self.command(b"\x1b[<0;5;3M\x1b[<0;5;3m", "Fit: stretch")
        self.command(b"m", "Cells: half")
        self.command(b"m", "Cells: mono")
        self.expect("q quit  f fit  m to quadrants")
        self.resize(29, 4)
        self.expect("Need 30 x 5")
        self.resize(57, 16)
        self.expect("Fit: stretch")
        self.expect("Target: 57x13  Cells: mono")
        self.expect("q quit  f/click fit  m to quadrants")
        self.finish()

    def pixel_grid(self, cols=120, rows=36, width=960, height=576):
        import fcntl
        import struct
        import termios

        fcntl.ioctl(self.slave, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, width, height))

    def test_viewer_measured_target_and_mono_toggle(self):
        # Ten by twenty device pixels per cell, with three rows of chrome.
        self.pixel_grid(57, 16, 570, 320)
        self.start_python(sdk / "preview.py", "-i", color=True, TERM="xterm-kitty")
        self.expect("Target: 570x260 px (measured)")
        self.expect("m to mono")
        self.expect("\033_Ga=T")
        self.expect("\033[?2026l")
        self.command(b"m", "Target: 57x13  Cells: mono")
        self.expect("m to pixels")
        self.assertIn(b"\033_Ga=d,d=I,i=", self.output)
        self.command(b"m", "Target: 570x260 px (measured)")
        self.expect("\033_Ga=T")
        self.expect("\033[?2026l")
        self.finish()

    def test_auto_viewer_retires_placement_on_exit(self):
        self.resize(40, 10)
        self.start_python(sdk / "preview.py", "-i", color=True, TERM="xterm-kitty")
        self.expect("Fit: contain")
        self.expect("Target: 320x112 px (estimated)")
        self.expect("\033_Ga=T")
        self.expect("\033[?2026l")
        self.finish()
        owner = re.search(rb"\x1b_Ga=T,[^;]+,i=(\d+),", self.output)[1]
        deletion = b"\x1b_Ga=d,d=I,i=" + owner + b",q=2;\x1b\\"
        self.assertEqual(self.output.count(deletion), 1)
        self.assertLess(self.output.index(deletion), self.output.index(b"\033[?1049l"))

    def test_forced_graphics_and_cell_fallback(self):
        self.start_python("-c", PANE_APP, "kitty", color=True)
        self.expect("m=0;UkdC")  # base64 of b"RGB"
        for key, cells in ((b"o", "▀"), (b"s", "▀▀"), (b"h", "")):
            os.write(self.master, key)
            self.expect("\033_Ga=d,d=I,i=")
            if key == b"o":
                self.expect("X")
            if cells:
                self.expect(cells)
            os.write(self.master, b"r")
            self.expect("m=0;UkdC")
        self.finish()
        self.assertEqual(self.output.count(b"\033_Ga=T"), 4)
        self.assertEqual(self.output.count(b"\033_Ga=d,d=I,i="), 4)

    def test_default_cells_on_kitty(self):
        self.start_python("-c", PANE_APP, color=True, TERM="xterm-kitty")
        self.expect("▀▀")
        self.finish()
        self.assertNotIn(b"\033_G", self.output)

    def test_auto_falls_back_over_ssh(self):
        self.start_python("-c", PANE_APP, "auto", color=True, TERM="xterm-kitty", SSH_TTY="/dev/pts/5")
        self.expect("▀▀")
        self.finish()
        self.assertNotIn(b"\033_G", self.output)

    def test_auto_viewer_no_color(self):
        self.start_python(sdk / "preview.py", "-i", "--images=auto", TERM="xterm-ghostty")
        self.expect("Cells: mono")
        self.finish()
        self.assertNotIn(b"m to ", self.output)
        self.assertNotIn(b"fallback", self.output)
        self.assertNotIn(b"\033_G", self.output)

    def confirm_pixel_mode(self):
        self.expect("\033[?1016$p")
        os.write(self.master, b"\033[?1016;2$y")
        self.expect("\033[?1016h\033[?1016$p")
        os.write(self.master, b"\033[?1016;1$y")

    def test_hover_and_pixel_reports(self):
        import termios

        self.pixel_grid()
        self.start_python("-c", POINTER_APP, "auto", "hover", TERM="xterm-kitty", KITTY_WINDOW_ID="1")
        self.expect("\033[?1003h")
        self.confirm_pixel_mode()
        self.command(b"\033[<35;19;53M", "none move 2,3 19,53 in 8x16 (2.4375, 3.34375)")
        self.command(b"\033[<0;0;0M", "left press 0,0 0,0 in 8x16 (0.0625, 0.03125)")
        self.command(b"\033[<0;960;53m", "left release 120,3 cells (120.5, 3.5)")
        # TerminalTest.finish expects 1002. Hover sessions instead own 1003.
        os.write(self.master, b"q")
        self.expect("\033[?1016l")
        self.expect("\033[?1003l")
        self.expect("\033[?1049l")
        self.assertEqual(self.proc.wait(timeout=TIMEOUT), 0)
        self.assertNotIn(b"\033[?1002", self.output)
        self.assertEqual(termios.tcgetattr(self.slave), self.before)

    def test_one_based_pixels_normalized(self):
        self.pixel_grid()
        self.start_python("-c", POINTER_APP, "one_based")
        self.confirm_pixel_mode()
        self.command(b"\033[<0;20;54M", "left press 2,3 19,53 in 8x16 (2.4375, 3.34375)")
        self.finish()

    def test_remote_auto_keeps_cells_without_probe(self):
        self.pixel_grid()
        self.start_python("-c", POINTER_APP, "auto", TERM="xterm-kitty", KITTY_WINDOW_ID="1",
                          SSH_TTY="/dev/pts/5")
        self.expect("Ready")
        self.command(b"\033[<0;3;4M", "left press 2,3 cells (2.5, 3.5)")
        self.finish()
        self.assertNotIn(b"\033[?1016", self.output)

    def test_unanswered_pixel_probe_keeps_cell_input(self):
        self.pixel_grid()
        self.start_python("-c", POINTER_APP, "zero_based")
        self.expect("\033[?1016$p")
        self.command(b"\033[<0;3;4M", "left press 2,3 cells (2.5, 3.5)")
        self.finish()
        self.assertNotIn(b"\033[?1016h", self.output)

    def test_paste_focus_ctrl_c(self):
        self.start_python("-c", """
from tidal import App, Action, PasteEvent, FocusEvent
label = 'Ready'
def draw(ui):
    ui.clear()
    ui.text(0, 0, label)
def event(e):
    global label
    if isinstance(e, PasteEvent):
        assert e == PasteEvent(b'q\\x03', truncated=True)
        label = 'Truncated'
    elif isinstance(e, FocusEvent) and not e.focused:
        label = 'Away'
    else:
        raise AssertionError(e)
    return Action.REDRAW
with App(mouse=True, max_paste_bytes=2) as app:
    app.run(draw, event)
""")
        self.expect("Ready")
        os.write(self.master, paste("q\x03abc"))
        self.expect("Truncated")
        os.write(self.master, b"\033[O")
        self.expect("Away")
        self.finish(b"\x03")

    def test_callback_failure_restores_and_reopens(self):
        self.start_python("-c", """
from tidal import App, Action
from contextlib import suppress
screens = []
ticks = 0
def tick():
    global ticks
    ticks += 1
    return Action.REDRAW
def draw(ui):
    screens.append(ui)
    if ticks >= 2:
        raise LookupError("test error")
    ui.text(0, 0, "First")
try:
    with App(tick_ms=20, mouse=True) as app:
        with suppress(OSError):
            with App():
                raise AssertionError("nested session")
        app.run(draw, lambda e: None, on_tick=tick)
except LookupError as e:
    assert str(e) == "test error"
else:
    raise AssertionError("lost callback exception")
try:
    screens[0].snapshot()
except RuntimeError:
    pass
else:
    raise AssertionError("retained surface is still live")
def reopened(ui):
    ui.text(0, 0, "Reopened")
with App(mouse=True) as app:
    app.run(reopened, lambda event: Action.QUIT)
""")
        self.expect("\033[?1049l")
        self.expect("Reopened")
        self.finish()

    def test_stop_while_paste_incomplete(self):
        self.start_python("-c", """
from tidal import App, FocusEvent
from threading import Timer
def draw(ui):
    ui.text(0, 0, "Waiting")
def event(e):
    assert e == FocusEvent(False)
    Timer(0.1, app.stop).start()
with App(mouse=True) as app:
    app.run(draw, event)
app.stop()
""")
        self.expect("Waiting")
        self.finish(b"\033[O\033[200~q\x03")

    def test_idle_process_signal(self):
        self.start_python("-c", """
from tidal import App
def draw(ui):
    ui.text(0, 0, "Idle")
try:
    with App(mouse=True) as app:
        app.run(draw, lambda e: None)
except KeyboardInterrupt:
    pass
else:
    raise AssertionError("missing KeyboardInterrupt")
""")
        self.expect("Idle")
        self.proc.send_signal(signal.SIGINT)
        self.finish(b"")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument("--prefix", type=Path, default=PREFIX)
    args, remaining = parser.parse_known_args()
    PREFIX = args.prefix
    unittest.main(argv=[sys.argv[0], *remaining])
