"""Drive the Python binding through real PTYs and pipes on Linux and macOS."""
import argparse
import os
from pathlib import Path
import re
import select
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
import unittest

from integration import ROOT, TIMEOUT, TerminalTest, paste
from inspect_cli import png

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
    for name in ("tidal.py", "preview.py", "sample_color.py", "async_dashboard.py"):
        shutil.copyfile(ROOT / "bindings/python" / name, sdk / name)
    (sdk / "palette.png").write_bytes(png(4, 2, bytes(range(24))))
    coords = bytes(c for y in range(96) for x in range(192) for c in (x, y, 255))
    (sdk / "coords.png").write_bytes(png(192, 96, coords))
    for name in ("libtidal", "libtidal_pixels"):
        shutil.copyfile(PREFIX / "lib" / (name + ext), sdk / (name + ext))
    env = dict(os.environ, TERM="xterm-256color", NO_COLOR="1",
               COLORTERM="truecolor", PYTHONPATH=str(sdk))
    for key in ("KITTY_WINDOW_ID", "TERM_PROGRAM", "TMUX", "STY", "ZELLIJ",
                "SSH_TTY", "SSH_CONNECTION", "SSH_CLIENT"):
        env.pop(key, None)


class Pipes(unittest.TestCase):
    def test_signal_policy_rejects_hosts_and_rolls_back_failed_entry(self):
        result = subprocess.run([sys.executable, "-c", """
import asyncio, signal, unittest
from concurrent.futures import ThreadPoolExecutor
from unittest.mock import patch
from tidal import App
check = unittest.TestCase()
signals = (signal.SIGTERM, signal.SIGHUP, signal.SIGWINCH)
def handlers():
    return tuple(map(signal.getsignal, signals))
def host(sig, frame):
    raise AssertionError("unexpected signal")
signal.signal(signal.SIGTERM, host)
signal.signal(signal.SIGHUP, signal.SIG_IGN)
before = handlers()
def enter():
    with App(handle_signals=True):
        raise AssertionError("unexpected terminal")
with check.assertRaises(TypeError):
    App(handle_signals=1)
with ThreadPoolExecutor(1) as pool, check.assertRaisesRegex(RuntimeError, "main thread"):
    pool.submit(enter).result()
async def active_loop():
    with check.assertRaisesRegex(RuntimeError, "asyncio"):
        enter()
asyncio.run(active_loop())
assert handlers() == before
get = signal.getsignal
with patch("signal.getsignal", lambda sig: None if sig == signal.SIGWINCH else get(sig)):
    with check.assertRaisesRegex(RuntimeError, "non-Python"):
        enter()
assert handlers() == before
with check.assertRaisesRegex(OSError, "exclusive TTY"):
    enter()
assert handlers() == before
"""], cwd=sdk, env=env, input=b"", capture_output=True, start_new_session=True, timeout=TIMEOUT)
        self.assertEqual((result.returncode, result.stdout, result.stderr), (0, b"", b""))

    def test_sample_at_original_size(self):
        image = sdk / "wide.png"
        image.write_bytes(png(1281, 1, bytes(3 * 1280) + b"\xaa\xbb\xcc"))
        command = [sys.executable, sdk / "sample_color.py", image, "--at"]
        result = subprocess.run([*command, "1280", "0"], cwd=sdk, env=env, input=b"",
                                capture_output=True, start_new_session=True, timeout=TIMEOUT)
        self.assertEqual((result.returncode, result.stdout, result.stderr), (0, b"#AABBCC\n", b""))
        for x in ("-1", "1281"):
            result = subprocess.run([*command, x, "0"], cwd=sdk, env=env, input=b"",
                                    capture_output=True, start_new_session=True, timeout=TIMEOUT)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(result.stdout, b"")
            self.assertNotIn(b"Traceback", result.stderr)
            self.assertNotIn(b"\x1b", result.stderr)

    def test_async_pipe_and_failed_startup(self):
        def run(*args):
            return subprocess.run([sys.executable, *args], cwd=sdk, env=env, input=b"",
                                  capture_output=True, start_new_session=True,
                                  check=True, timeout=TIMEOUT)
        result = run(sdk / "async_dashboard.py")
        self.assertRegex(result.stdout, rb"^\d+\.\d GiB free of \d+\.\d GiB\n$")
        self.assertEqual(result.stderr, b"")
        result = run("-c", """
import asyncio
from async_dashboard import dashboard, samples
try:
    asyncio.run(dashboard(samples()))
except OSError as exc:
    assert "exclusive TTY" in str(exc)
else:
    raise AssertionError("expected terminal startup failure")
""")
        self.assertEqual((result.stdout, result.stderr), (b"", b""))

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
        assert "#524742" in ui.snapshot_svg()  # b"RGB" rendered as a solid vector cell
        assert ui.cell_at(0, 1) is None  # the image is still queued for presentation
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

    def test_sample_mouse_and_resize(self):
        self.resize(32, 8)
        self.start_python(sdk / "sample_color.py", sdk / "palette.png")
        self.expect("#121314")
        self.expect("Enter pick  q quit")
        # Six rows at two display units per row leave four columns either side.
        self.command(b"\x1b[<0;6;2M\x1b[<0;6;2m", "#000102")
        self.command(b"\x1b[<0;1;3M\x1b[<0;1;3m", "#000102")  # left margin
        self.command(b"\x1b[<64;28;7M", "#151617")
        self.expect("2x")
        self.resize(10, 2)
        self.expect("q quit")
        self.command(b"\x1b[<0;1;2M", "#151617")
        self.resize(72, 12)
        self.expect("3, 1")
        self.command(b"0", "1x")
        self.finish(b"\r")

    def test_sample_distinguishes_two_pixels_in_one_cell(self):
        self.pixel_grid(32, 8, 256, 128)
        self.start_python(sdk / "sample_color.py", sdk / "coords.png", color=True,
                          TERM="xterm-kitty", KITTY_WINDOW_ID="1")
        self.confirm_pixel_mode()
        self.command(b"", "#6030FF")
        # One row of header and 32 physical pixels of horizontal margin.
        self.command(b"\x1b[<0;37;19M", "#0503FF")
        self.command(b"\x1b[<32;38;19M", "#0603FF")
        self.finish(b"\r")
        self.assertIn(b"\x1b_G", self.output)

    def sample_pipe(self, keys, expected):
        import termios
        from tty_session import attached
        cmd = [sys.executable, sdk / "sample_color.py", sdk / "palette.png"]
        self.proc = subprocess.Popen(
            attached(cmd, self.slave), cwd=self.cwd, start_new_session=True, env=env,
            pass_fds=(self.slave,), stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.addCleanup(self.reap)
        self.expect("#121314")
        self.command(paste("q\r") + b"\x1b[A\x1b[D", "#030405")
        os.write(self.master, keys)
        self.expect("\x1b[?1049l")
        stdout, stderr = self.proc.communicate(timeout=TIMEOUT)
        self.assertEqual((self.proc.returncode, stdout, stderr), (0 if expected else 1, expected, b""))
        if sys.platform != "darwin":
            self.assertEqual(termios.tcgetattr(self.slave), self.before)

    def test_sample_keeps_stdout_clean(self):
        self.sample_pipe(b"\r", b"#030405\n")

    def test_sample_cancel_has_no_output(self):
        self.sample_pipe(b"q", b"")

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
        # Hide before taking snapshots so the next frame must send a new image.
        for remove, restore in ((b"o", b"r"), (b"h", b"s"), (b"h", b"r")):
            os.write(self.master, remove)
            self.expect("\033_Ga=d,d=I,i=")
            if remove == b"o":
                self.expect("X")
                self.expect("▀")
            os.write(self.master, restore)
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
import signal
from tidal import App, Action
from contextlib import suppress
signals = (signal.SIGTERM, signal.SIGHUP, signal.SIGWINCH)
before = list(map(signal.getsignal, signals))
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
    with App(tick_ms=20, mouse=True, handle_signals=True) as app:
        with suppress(OSError):
            with App():
                raise AssertionError("nested session")
        app.run(draw, lambda e: None, on_tick=tick)
except LookupError as e:
    assert str(e) == "test error"
else:
    raise AssertionError("lost callback exception")
assert list(map(signal.getsignal, signals)) == before
try:
    screens[0].snapshot()
except RuntimeError:
    pass
else:
    raise AssertionError("retained surface is still live")
def reopened(ui):
    ui.text(0, 0, "Reopened")
with App(mouse=True) as app:
    assert list(map(signal.getsignal, signals)) == before
    app.run(reopened, lambda event: Action.QUIT)
""")
        self.expect("\033[?1049l")
        self.expect("Reopened")
        self.finish()

    def test_worker_wake_unfocused_and_before_run(self):
        self.start_python("-c", """
from concurrent.futures import ThreadPoolExecutor
from queue import Empty, Queue
from threading import current_thread, Event
from tidal import App, FocusEvent, Action
messages = Queue(2)
away, painted = Event(), Event()
owner = current_thread()
label = ""
def draw(ui):
    ui.clear()
    ui.text(0, 0, label)
    if label == "Updated":
        painted.set()
def event(e):
    if e == FocusEvent(False):
        away.set()
def receive():
    global label
    assert current_thread() is owner
    try:
        label = messages.get_nowait()
    except Empty:
        return
    return Action.QUIT if label == "done" else Action.REDRAW
def worker():
    assert away.wait(3)
    messages.put("Updated")
    assert app.notify()
    assert painted.wait(3)
    messages.put("done")
    assert app.notify()
with ThreadPoolExecutor(1) as pool, App(mouse=True) as app:
    messages.put("Primed")
    assert app.notify() and app.notify()
    task = pool.submit(worker)
    app.run(draw, event, on_wake=receive)
    assert not app.notify()
task.result()
""")
        self.expect("Primed")
        os.write(self.master, b"\033[O\033[200~ignored")
        self.expect("Updated")
        self.finish(b"")

    def test_async_dashboard(self):
        import termios
        self.start_python(sdk / "async_dashboard.py")
        self.expect("GiB")
        os.write(self.master, b"q")
        self.expect("\033[?1049l")
        self.assertEqual(self.proc.wait(timeout=TIMEOUT), 0)
        self.assertEqual(termios.tcgetattr(self.slave), self.before)

    def test_async_delivery_and_owner(self):
        self.start_python("-c", """
import asyncio, termios, threading
from tidal import Action, AsyncUI, Field, run_async
before = termios.tcgetattr(0)
main = threading.current_thread()
seen, closed = [], []
def build(resources):
    owner = threading.current_thread()
    assert owner is not main
    field = resources.enter_context(Field("starting"))
    def cleanup():
        assert threading.current_thread() is owner
        closed.append("owner")
    resources.callback(cleanup)
    def draw(ui):
        field.draw(ui)
    def update(value):
        assert threading.current_thread() is owner
        seen.append(value)
        field.text = str(value)
        if value == 24:
            return Action.QUIT
    return AsyncUI(draw, lambda event: None, on_update=update)
async def source():
    try:
        assert threading.current_thread() is main
        assert termios.tcgetattr(0) != before
        yield None
        for i in range(25):
            assert seen == [None] + list(range(i))
            yield i
        raise AssertionError("read past QUIT")
    finally:
        await asyncio.sleep(0)
        closed.append("source")
asyncio.run(run_async(build, source()))
assert seen == [None] + list(range(25))
assert sorted(closed) == ["owner", "source"]
assert termios.tcgetattr(0) == before
print("Ordered updates complete")
""")
        self.expect("Ordered updates complete")
        self.assertEqual(self.proc.wait(timeout=TIMEOUT), 0)

    def test_async_repeated_cancel_during_callback(self):
        self.start_python("-c", """
import asyncio, termios, threading
from tidal import Action, AsyncUI, run_async
before = termios.tcgetattr(0)
async def check(fail):
    loop = asyncio.get_running_loop()
    busy = asyncio.Event()
    release = threading.Event()
    def update(item):
        loop.call_soon_threadsafe(busy.set)
        assert release.wait(5)
        if fail:
            raise LookupError("ui failed")
        return Action.REDRAW
    def build(resources):
        return AsyncUI(lambda ui: None, lambda event: None, update)
    async def source():
        yield "one"
    task = asyncio.create_task(run_async(build, source()))
    await busy.wait()
    for _ in range(2):
        task.cancel()
        await asyncio.sleep(0)
        assert not task.done()
    release.set()
    try:
        await task
    except LookupError:
        assert fail
    except asyncio.CancelledError:
        assert not fail
    else:
        raise AssertionError("missing cancellation or callback error")
    assert termios.tcgetattr(0) == before
for fail in (True, False):
    asyncio.run(check(fail))
print("Restored after cancellation")
""")
        self.expect("Restored after cancellation")
        self.assertEqual(self.proc.wait(timeout=TIMEOUT), 0)

    def test_async_cleanup(self):
        self.start_python("-c", """
import asyncio, termios
from async_dashboard import dashboard
from tidal import Action, App
before = termios.tcgetattr(0)
async def main():
    ready, finished = asyncio.Event(), asyncio.Event()
    async def readings():
        try:
            ready.set()
            yield "Streaming"
            await asyncio.Event().wait()
        finally:
            finished.set()
    task = asyncio.create_task(dashboard(readings()))
    await ready.wait()
    task.cancel()
    try:
        await task
    except asyncio.CancelledError:
        pass
    assert task.cancelled() and finished.is_set()
    assert termios.tcgetattr(0) == before
    async def broken():
        yield "starting"
        raise LookupError("source")
    async def finite(value):
        yield value
    for source, error in ((broken(), LookupError), (finite(object()), TypeError)):
        try:
            await dashboard(source)
        except error:
            pass
        else:
            raise AssertionError("missing source or draw error")
        assert termios.tcgetattr(0) == before
    await dashboard(finite("Final reading"))
    assert termios.tcgetattr(0) == before
asyncio.run(main())
def draw(ui):
    ui.text(0, 0, "Reopened")
with App(mouse=True) as app:
    app.run(draw, lambda event: Action.QUIT)
""")
        self.expect("Final reading")
        os.write(self.master, b"q")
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

    @unittest.skipUnless(sys.platform == "linux", "requires Linux PTY output flow control")
    def test_interrupt_during_app_open(self):
        import termios
        import time

        for opt_in in ("0", "1"):
            # Block the first VT write inside the native open call. ICANON
            # turning off tells us exactly when the terminal belongs to App.
            termios.tcflow(self.slave, termios.TCOOFF)
            try:
                self.start_python("-c", """
import signal, sys, termios
from tidal import App
signal.signal(signal.SIGINT, signal.default_int_handler)
before = termios.tcgetattr(0)
try:
    with App(mouse=True, handle_signals=sys.argv[1] == "1"):
        raise AssertionError("SIGINT missed startup")
except KeyboardInterrupt:
    pass
assert termios.tcgetattr(0) == before, "terminal left raw after interrupted open"
with App():
    pass
print("Reopened")
""", opt_in)
                deadline = time.monotonic() + TIMEOUT
                while termios.tcgetattr(self.slave)[3] & termios.ICANON:
                    if self.proc.poll() is not None or time.monotonic() >= deadline:
                        self.fail("Child did not enter raw mode")
                    time.sleep(.005)
                self.proc.send_signal(signal.SIGINT)
            finally:
                termios.tcflow(self.slave, termios.TCOON)
            self.expect("Reopened")
            self.assertEqual(self.proc.wait(timeout=TIMEOUT), 0)
            self.assertEqual(termios.tcgetattr(self.slave), self.before)
            self.assertEqual(self.output.count(b"\033[?1049h"), self.output.count(b"\033[?1049l"))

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
with App():  # An interrupted poll must release the native session too.
    pass
""")
        self.expect("Idle")
        self.proc.send_signal(signal.SIGINT)
        self.finish(b"")

    def test_opt_in_exit_during_unfocused_idle(self):
        self.start_python("-c", """
import signal
from tidal import App, Action, FocusEvent
def host(sig, frame):
    raise AssertionError("handler unexpectedly chained")
signal.signal(signal.SIGTERM, host)
signal.signal(signal.SIGHUP, signal.SIG_IGN)
signals = (signal.SIGTERM, signal.SIGHUP, signal.SIGWINCH, signal.SIGINT)
before = list(map(signal.getsignal, signals))
label = "Here"
def draw(ui):
    ui.text(0, 0, label)
def event(e):
    global label
    assert e == FocusEvent(False)
    label = "Away"
    return Action.REDRAW
with App(mouse=True, handle_signals=True) as app:
    assert app.termination_signal is None and signal.getsignal(signal.SIGINT) == before[-1]
    app.run(draw, event)
assert app.termination_signal == signal.SIGTERM and not app.notify()
assert list(map(signal.getsignal, signals)) == before
""")
        self.expect("Here")
        os.write(self.master, b"\033[O\033[200~partial")
        self.expect("Away")
        self.proc.send_signal(signal.SIGTERM)
        self.finish(b"")

    def test_cli_signals_interrupt_backpressure_before_the_stall_timeout(self):
        self.resize(512, 256)
        self.color = False
        program = """
import os, signal, sys
from tidal import App
control = int(sys.argv[1])
def draw(ui):
    ui.fill(0, 0, ui.width, ui.height, "x")
    ui.text(0, 0, "BEGIN")
    ui.text(0, ui.height - 1, "END")
with App(mouse=True, handle_signals="cli") as app:
    app.run(draw, lambda e: None)
    assert app.termination_signal == signal.SIGTERM
    os.write(control, b"s")
    assert os.read(control, 1) == b"c"
assert signal.set_wakeup_fd(-1) == -1
"""
        control, peer = socket.socketpair()
        self.addCleanup(control.close)
        with peer:
            self.proc = subprocess.Popen(
                [sys.executable, "-c", program, str(peer.fileno())], pass_fds=(peer.fileno(),),
                cwd=self.cwd, env=env, stdin=self.slave, stdout=self.slave, stderr=self.slave)
        self.addCleanup(self.reap)
        self.expect("BEGIN")
        deadline = time.monotonic() + TIMEOUT
        while select.select([], [self.slave], [], 0)[1]:
            self.assertLess(time.monotonic(), deadline)
            time.sleep(.005)
        # A non-terminating signal must not cancel the presentation.
        self.proc.send_signal(signal.SIGWINCH)
        self.assertFalse(select.select([control], [], [], .1)[0])
        self.proc.send_signal(signal.SIGTERM)
        control.settimeout(1.6)
        self.assertEqual(control.recv(1), b"s")
        while select.select([self.master], [], [], 0)[0]:
            self.output.extend(os.read(self.master, 65536))
        control.sendall(b"c")
        self.finish(b"")
        self.assertNotIn(b"END", self.output)

    def test_cli_preserves_existing_signal_wakeup_and_recovers_failed_entry(self):
        self.start_python("-c", """
import os, signal
from tidal import App, Action
reader, writer = os.pipe()
os.set_blocking(writer, False)
assert signal.set_wakeup_fd(writer) == -1
before = signal.getsignal(signal.SIGTERM)
try:
    with App(handle_signals="cli"):
        raise AssertionError("took over another host")
except RuntimeError as exc:
    assert "wakeup fd" in str(exc)
assert signal.getsignal(signal.SIGTERM) == before
assert signal.set_wakeup_fd(-1) == writer
os.close(writer)
os.close(reader)
def draw(ui):
    ui.text(0, 0, "Recovered")
with App(mouse=True, handle_signals="cli") as app:
    app.run(draw, lambda e: Action.QUIT)
assert signal.set_wakeup_fd(-1) == -1
""")
        self.expect("Recovered")
        self.finish()

    def test_opt_in_repeated_exit_while_locked(self):
        self.start_python("-c", """
import signal
from tidal import App, KeyEvent
def draw(ui):
    ui.text(0, 0, "Ready")
def event(e):
    assert e == KeyEvent("char", "c", ctrl=True)
    # A signal callback calling stop() here would deadlock the main thread.
    with app._lock:
        signal.raise_signal(signal.SIGHUP)
        signal.raise_signal(signal.SIGHUP)
        signal.raise_signal(signal.SIGTERM)
    assert app.termination_signal == signal.SIGHUP
with App(mouse=True, handle_signals=True, quit_on_ctrl_c=False) as app:
    app.run(draw, event)
assert app.termination_signal == signal.SIGHUP
""")
        self.expect("Ready")
        self.finish(b"\x03")

    def test_opt_in_same_size_repaint(self):
        self.start_python("-c", """
import fcntl, signal, struct, termios
from tidal import App, Action
def draw(ui):
    ui.text(0, 0, "Stable text")
def event(e):
    assert e.text == "r"
    size = fcntl.ioctl(0, termios.TIOCGWINSZ, bytes(8))
    for dimensions in (struct.pack("HHHH", 3, 8, 0, 0), size):
        fcntl.ioctl(0, termios.TIOCSWINSZ, dimensions)
        signal.raise_signal(signal.SIGWINCH)
    return Action.IGNORE
with App(mouse=True, handle_signals=True) as app:
    app.run(draw, event)
assert app.termination_signal is None
""")
        self.expect("Stable text")
        os.write(self.master, b"r")
        self.expect("Stable text")
        self.proc.send_signal(signal.SIGWINCH)
        self.expect("Stable text")
        self.finish(b"\x03")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument("--prefix", type=Path, default=PREFIX)
    args, remaining = parser.parse_known_args()
    PREFIX = args.prefix
    unittest.main(argv=[sys.argv[0], *remaining])
