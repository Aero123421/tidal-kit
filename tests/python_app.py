"""Drive the Python binding through real PTYs and pipes on Linux and macOS."""
import argparse
import os
from pathlib import Path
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


class Sessions(TerminalTest):
    def start_python(self, *args, color=False):
        self.color = color
        self.proc = subprocess.Popen(
            [sys.executable, *args], cwd=self.cwd, env=dict(env, NO_COLOR="" if color else "1"),
            stdin=self.slave, stdout=self.slave, stderr=self.slave)
        self.addCleanup(self.reap)

    def test_viewer(self):
        self.start_python(sdk / "preview.py", "-i", color=True)
        self.expect("Tide level")
        self.expect("Fit: contain")
        self.command(paste("q\x03f") + b"\x1b[C", "Fit: cover")
        self.command(b"\x1b[<0;5;3M\x1b[<0;5;3m", "Fit: stretch")
        self.command(b"m", "View: half")
        self.resize(29, 4)
        self.expect("Need 30 x 5")
        self.resize(60, 20)
        self.expect("Fit: stretch")
        self.finish()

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
