"""POSIX native ABI integration. Run after zig build native.

Each worker creates its own session with a private PTY. The parent never
opens or changes its own controlling terminal. No external Python packages.
"""
import argparse
import ctypes as c
import os
from pathlib import Path
import re
import select
import signal
import socket
import struct
import subprocess
import sys
import threading
import time
import unittest

if os.name == "posix":
    import fcntl
    import pty
    import termios

FAIL = 0xffffffff
TTY = 1
STANDALONE = 0x20
LIMIT = 6
LABELS = "alpha\n東京\ncharlie\n".encode()


def streams():
    return [(os.fstat(i).st_ino, fcntl.fcntl(i, fcntl.F_GETFL)) for i in range(3)]


def restored(control):
    # Keep the session leader alive until the parent has checked termios
    # and drained the PTY. Darwin waits for output, then revokes the slave.
    os.write(control, b"!")
    assert os.read(control, 1) == b"!"


def stop_worker(lib, slave, case, control):
    # Use both /dev/tty and real stdin/stdout. Only the private session
    # leader redirects its streams, never the test driver.
    stdio = case in ("stalled", "reset", "wake", "trickle")
    if stdio:
        os.dup2(slave, 0)
        os.dup2(slave, 1)
    os.close(slave)
    before = streams()
    fds = Path("/proc/self/fd")
    original = set(fds.iterdir()) if fds.is_dir() else None

    lib.tidal_app_request_stop.argtypes = [c.c_void_p]
    lib.tidal_app_request_stop.restype = None
    lib.tidal_app_next_with_waker.argtypes = [c.c_void_p, c.c_uint32, c.POINTER(c.c_uint32), c.c_void_p]
    lib.tidal_app_present.argtypes = [c.c_void_p, c.c_void_p]
    lib.tidal_create.restype = c.c_void_p
    lib.tidal_destroy.argtypes = [c.c_void_p]
    lib.tidal_destroy.restype = None
    lib.tidal_text.argtypes = [c.c_void_p, c.c_uint32, c.c_uint32, c.c_uint32, c.c_char_p] + [c.c_uint32] * 4
    app = wake = sender = None
    sent = []

    def request():
        assert os.read(control, 1) == b"s"
        assert streams() == before
        if app and case != "paste":
            lib.tidal_app_request_stop(app)
            lib.tidal_app_request_stop(app)
        if wake:
            assert lib.tidal_waker_notify(wake) == 1
        if case == "paste":
            os.write(control, b"w")
        sent.append(True)

    if case not in ("reset", "routed", "trickle"):
        if case != "idle":
            wake = lib.tidal_waker_create()
            assert wake
        sender = threading.Thread(target=request)

    if case == "picker":
        # A standalone picker treats a blocked VT reset as best effort.
        labels = (b"START" + b"x" * 500 + b"\0") * 256
        sender.start()
        assert lib.tidal_pick_with_waker(labels, len(labels), 2, TTY | STANDALONE, 0, wake) == 0
    else:
        flags = 0 if stdio else TTY
        if case == "routed":
            flags |= 0x10  # TIDAL_HANDLE_CTRL_C
        app = lib.tidal_app_open_ex(0, 0, flags, 0)
        assert app and streams() == before
        words = (c.c_uint32 * 6)()

        def step():
            return lib.tidal_app_next_with_waker(app, 0, words, wake)

        assert step() == 3
        width, height = words[:2]
        ctx = lib.tidal_create(width, height)
        assert ctx
        if case == "trickle":
            lib.tidal_app_prepare_sixel_frame.argtypes = [c.c_void_p, c.c_void_p, c.c_uint32, c.c_uint32]
            assert lib.tidal_app_prepare_sixel_frame(app, ctx, 2, 4) == 1
        row = b"START".ljust(width, b"x")
        for y in range(height):
            if y == height - 1:
                row = b"END".rjust(width, b"x")
            assert lib.tidal_text(ctx, 0, y, width, row, width, 0xffffff, 0, 0) == width
        if case == "trickle":
            # A long packet with many small flushes and no intervening poll.
            data = bytes(range(256)) * (512 * 512 * 3 // 256)
            lib.tidal_draw_rgb.argtypes = [c.c_void_p] + [c.c_uint32] * 4 + [c.c_char_p] + [c.c_uint32] * 6
            assert lib.tidal_draw_rgb(ctx, 0, 1, 256, 128, data, len(data), 512, 512, 1, 0, 0) == 1
        if sender:
            sender.start()
        assert lib.tidal_app_present(app, ctx) == 1
        if case in ("idle", "wake"):
            os.write(control, b"i")
        if case in ("paste", "routed"):
            # A normal waker must survive a blocked frame. Preserve q and
            # literal pasted Ctrl+C, and deliver a routed Ctrl+C as a key.
            expected = [(1, 0, ord("q"), 0), (4, 0, 0, 0), (5, 0, 3, 0), (6, 0, 0, 0)]
            if case == "routed":
                expected.append((1, 0, ord("c"), 1))
            events = []
            woke = False
            for _ in range(len(expected) + int(bool(wake))):
                kind = step()
                if kind == 4:
                    woke = True
                else:
                    assert kind == 1, kind
                    events.append(tuple(words[:4]))
            assert events == expected and woke == bool(wake), (events, woke)
            lib.tidal_app_request_stop(app)
        assert step() == 0
        if case != "trickle":
            assert step() == 0
        if case in ("stalled", "trickle"):
            os.write(control, b"d")
            assert os.read(control, 1) == b"c"
        lib.tidal_destroy(ctx)
    if sender:
        sender.join(LIMIT)
        assert not sender.is_alive() and sent == [True]
    if app:
        assert lib.tidal_app_close(app) == int(case != "reset")
    if wake:
        lib.tidal_waker_destroy(wake)
    assert streams() == before
    if original is not None:
        assert set(fds.iterdir()) == original
    if case in ("reset", "picker"):
        os.write(control, b"d")
    restored(control)


def worker(library, slave, case, control):
    if not __debug__:
        raise RuntimeError("terminal tests require Python assertions")
    lib = c.CDLL(str(library))
    lib.tidal_pick.argtypes = [c.c_char_p, c.c_uint32, c.c_uint32]
    lib.tidal_pick_ex.argtypes = [c.c_char_p] + [c.c_uint32] * 4
    lib.tidal_pick_with_waker.argtypes = lib.tidal_pick_ex.argtypes + [c.c_void_p]
    lib.tidal_pick_with_waker.restype = c.c_uint32
    lib.tidal_waker_create.restype = c.c_void_p
    lib.tidal_waker_notify.argtypes = [c.c_void_p]
    lib.tidal_waker_destroy.argtypes = [c.c_void_p]
    lib.tidal_waker_destroy.restype = None
    lib.tidal_app_open_ex.argtypes = [c.c_uint32] * 4
    lib.tidal_pick.restype = lib.tidal_pick_ex.restype = c.c_uint32
    lib.tidal_app_open_ex.restype = c.c_void_p
    lib.tidal_app_close.argtypes = [c.c_void_p]
    if slave >= 0:
        fcntl.ioctl(slave, termios.TIOCSCTTY, 0)
        if case.startswith("stop-"):
            return stop_worker(lib, slave, case[5:], control)
        os.close(slave)

    labels = sys.stdin.buffer.readline().strip().split(b"|")
    packed = b"\0".join(labels) + b"\0"
    args = packed, len(packed), 2
    before = streams()
    assert lib.tidal_pick(*args) == FAIL  # strict even with a controlling tty
    assert lib.tidal_pick_ex(*args, 0, 3) == FAIL
    assert not lib.tidal_app_open_ex(1, 0, TTY, 3)  # inline mouse
    assert not lib.tidal_app_open_ex(0, 0, 2, 0)  # unknown flags

    if case == "detached":
        assert lib.tidal_pick_ex(*args, TTY, 3) == FAIL
    elif case == "background":
        # Keep the session leader in the foreground. An accidental
        # tcsetattr on the background child would suspend it with SIGTTOU.
        pid = os.fork()
        if pid == 0:
            os.setpgrp()
            os._exit(int(lib.tidal_pick_ex(*args, TTY, 3) != FAIL))
        _, status = os.waitpid(pid, os.WUNTRACED)
        if os.WIFSTOPPED(status):
            os.kill(pid, signal.SIGKILL)
            os.waitpid(pid, 0)
            raise AssertionError("background job suspended")
        assert status == 0
    elif case == "startup-timeout":
        start = time.monotonic()
        assert lib.tidal_pick_ex(*args, TTY | STANDALONE, 3) == FAIL
        assert time.monotonic() - start >= 1.9
    elif case in ("wake", "pending", "standalone-wake"):
        cancel = lib.tidal_waker_create()
        assert cancel
        received = []

        def send():
            if case != "pending":
                assert os.read(control, 1) == b"w"
            received.append(lib.tidal_waker_notify(cancel))

        if case == "pending":
            send()
        else:
            sender = threading.Thread(target=send, daemon=True)
            sender.start()
        flags = TTY | STANDALONE if case == "standalone-wake" else TTY
        result = lib.tidal_pick_with_waker(*args, flags, 3, cancel)
        if case != "pending":
            sender.join(LIMIT)
            assert not sender.is_alive()
        lib.tidal_waker_destroy(cancel)
        assert result == 0 and received == [1]
    elif case == "startup-stop":
        lib.tidal_app_next.argtypes = [c.c_void_p, c.c_uint32, c.POINTER(c.c_uint32)]
        session = lib.tidal_app_open_ex(0, 0, TTY | STANDALONE, 3)
        assert session and lib.tidal_app_next(session, 0, (c.c_uint32 * 6)()) == 0
        assert lib.tidal_app_close(session) == 1
    elif case == "startup-input":
        assert lib.tidal_pick_ex(*args, TTY | STANDALONE, 3) == 3
        sys.stdout.buffer.write(labels[2] + b"\n")
    elif case == "standalone":
        seen = []
        signal.signal(signal.SIGTERM, lambda sig, frame: seen.append(sig))
        assert lib.tidal_pick_ex(*args, TTY | STANDALONE, 3) == 0
        assert not seen
        signal.raise_signal(signal.SIGTERM)
        assert seen == [signal.SIGTERM]
    elif case in ("reuse", "alternate", "poll", "startup-routed"):
        # Pre-render a same-size surface to an independent destination.
        lib.tidal_create.restype = c.c_void_p
        lib.tidal_destroy.argtypes = [c.c_void_p]
        lib.tidal_render.argtypes = [c.c_void_p]
        lib.tidal_app_next.argtypes = [c.c_void_p, c.c_uint32, c.POINTER(c.c_uint32)]
        lib.tidal_app_present.argtypes = [c.c_void_p, c.c_void_p]
        ctx = lib.tidal_create(50, 3)
        assert ctx and lib.tidal_render(ctx) > 0
        flags = TTY | STANDALONE | 0x10 if case == "startup-routed" else TTY
        session = lib.tidal_app_open_ex(0, 0, flags, 3)
        words = (c.c_uint32 * 6)()
        assert session and lib.tidal_app_next(session, 0, words) == 3
        assert words[:2] == [50, 3]
        assert lib.tidal_app_present(session, ctx) == 1
        if case == "startup-routed":
            assert lib.tidal_app_next(session, 0, words) == 1
            assert words[:4] == [1, 0, ord("c"), 1]
        if case == "poll":
            lib.tidal_app_poll.argtypes = lib.tidal_app_next.argtypes + [c.c_void_p, c.c_uint32]
            lib.tidal_app_poll.restype = c.c_uint32
            lib.tidal_waker_create.restype = c.c_void_p
            lib.tidal_waker_notify.argtypes = lib.tidal_waker_destroy.argtypes = [c.c_void_p]
            lib.tidal_waker_destroy.restype = None
            wake = lib.tidal_waker_create()
            assert wake
            try:
                words[:] = list(range(6))
                poll = lib.tidal_app_poll
                assert poll(session, 2, words, None, 0) == FAIL
                assert poll(session, 0, words, None, 0) == 5
                start = time.monotonic()
                assert poll(session, 0, words, wake, 30) == 5
                assert time.monotonic() - start >= .025
                assert lib.tidal_waker_notify(wake) == 1
                assert poll(session, 0, words, wake, 0) == 4
                assert list(words) == list(range(6))
                assert poll(session, 1, words, wake, 0) == 3
                assert words[:2] == [50, 3]
                assert lib.tidal_app_present(session, ctx) == 1
                # Leave the parser halfway through a UTF-8 character.
                os.write(control, b"U")
                assert os.read(control, 1) == b"u"
                assert poll(session, 0, words, None, 0) == 5
                os.write(control, b"V")
                assert poll(session, 0, words, None, 1500) == 1
                assert words[:3] == [1, 0, ord("海")]
            finally:
                lib.tidal_waker_destroy(wake)
        if case == "alternate":
            # The terminal needs a fresh baseline when switching same-size
            # contexts or alternating direct ANSI rendering and presentation.
            lib.tidal_text.argtypes = [c.c_void_p, c.c_uint32, c.c_uint32, c.c_uint32,
                                       c.c_char_p, c.c_uint32, c.c_uint32, c.c_uint32, c.c_uint32]
            other = lib.tidal_create(50, 3)
            assert other
            for page, label in ((ctx, b"FIRST"), (other, b"SECOND")):
                assert lib.tidal_text(page, 0, 0, 10, label, len(label), 0xffffff, 0, 0) == len(label)
            for page in (ctx, other, ctx, ctx, ctx):
                assert lib.tidal_app_next(session, 1, words) == 3
                assert lib.tidal_app_present(session, page) == 1
            assert lib.tidal_render(ctx) > 0
            assert lib.tidal_render(ctx) == 0
            assert lib.tidal_app_next(session, 1, words) == 3
            assert lib.tidal_app_present(session, ctx) == 1
            lib.tidal_destroy(other)
        assert lib.tidal_app_close(session) == 1
        lib.tidal_destroy(ctx)
    elif case == "reopen":
        # Host descriptors must remain usable during a session, and every
        # acquisition (including nested rejection) must balance its resources.
        fds = Path("/proc/self/fd")
        original = set(fds.iterdir()) if fds.is_dir() else None
        for _ in range(8):
            session = lib.tidal_app_open_ex(0, 0, TTY, 3)
            assert session and streams() == before
            assert not lib.tidal_app_open_ex(0, 0, TTY, 3)
            assert lib.tidal_app_close(session) == 1
        if original is not None:
            assert set(fds.iterdir()) == original
        os.close(0)
        session = lib.tidal_app_open_ex(0, 0, TTY, 3)
        assert session
        try:
            os.fstat(0)
        except OSError:
            pass
        else:
            raise AssertionError("closed stdin was rebound")
        assert lib.tidal_app_close(session) == 1
        restored(control)
        return
    else:
        seen = []
        if case == "signal":
            for sig in (signal.SIGTERM, signal.SIGWINCH):
                signal.signal(sig, lambda sig, frame: seen.append(sig))
        signal.signal(signal.SIGHUP, signal.SIG_IGN)
        result = lib.tidal_pick_ex(*args, TTY, 0 if case == "full" else 3)
        if case == "oversize":
            assert result == FAIL
        elif case == "hangup":
            assert result in (FAIL, 0)
        else:
            assert result != FAIL
            if case == "signal":
                assert set(seen) == {signal.SIGTERM, signal.SIGWINCH}
            if result:
                sys.stdout.buffer.write(labels[result - 1] + b"\n")
    assert streams() == before
    restored(control)
    assert sys.stdin.buffer.read() == b"tail"


@unittest.skipUnless(os.name == "posix", "requires a POSIX PTY")
class TerminalIO(unittest.TestCase):
    def start(self, case="inline", *, blocked=False):
        self.master, self.slave = pty.openpty()
        self.addCleanup(os.close, self.slave)
        self.addCleanup(lambda: self.master is None or os.close(self.master))
        if case.startswith("stop-") and case not in ("stop-idle", "stop-wake"):
            self.resize(512, 256)  # first frame exceeds PTY output capacity
        else:
            self.resize(50, 12)
        self.before = termios.tcgetattr(self.slave)
        if blocked:
            termios.tcflow(self.slave, termios.TCOOFF)
            self.addCleanup(termios.tcflow, self.slave, termios.TCOON)
        self.raw = bytearray()
        self.offset = 0
        slave = self.slave if case != "detached" else -1
        self.control, peer = socket.socketpair()
        self.addCleanup(self.control.close)
        with peer:
            fds = (peer.fileno(), slave) if slave >= 0 else (peer.fileno(),)
            self.child = subprocess.Popen(
                [sys.executable, __file__, "--worker", str(library), str(slave), case, str(peer.fileno())],
                pass_fds=fds, start_new_session=True,
                stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            )
        self.addCleanup(self.reap)
        if case.startswith("stop-"):
            return
        self.child.stdin.write(b"|".join(LABELS.splitlines()) + b"\n")
        self.child.stdin.flush()

    def reap(self):
        self.control.close()
        if self.child.poll() is None:
            self.child.kill()
            if self.master is not None:
                os.close(self.master)
                self.master = None
        self.child.communicate(timeout=LIMIT)

    def resize(self, w, h):
        fcntl.ioctl(self.slave, termios.TIOCSWINSZ, struct.pack("HHHH", h, w, 0, 0))

    def expect(self, marker):
        end = time.monotonic() + LIMIT
        while marker not in self.raw[self.offset:]:
            if self.child.poll() is not None and not select.select([self.master], [], [], 0)[0]:
                self.fail(self.child.stderr.read())
            wait = end - time.monotonic()
            if wait <= 0 or not select.select([self.master], [], [], min(wait, .1))[0]:
                if wait <= 0:
                    self.fail(f"missing {marker!r} in {self.raw[-200:]!r}")
                continue
            self.raw.extend(os.read(self.master, 65536))
        self.offset = self.raw.index(marker, self.offset) + len(marker)

    def finish(self, expected=b"", *, inline=True, drawn=True, tail=b"tail", stalled=False):
        end = time.monotonic() + LIMIT
        inputs = [self.control] if self.master is None else [self.control, self.master]
        while True:
            ready = select.select(inputs, [], [], max(0, end - time.monotonic()))[0]
            self.assertTrue(ready, "Worker did not finish terminal cleanup")
            if self.master in ready:
                self.raw.extend(os.read(self.master, 65536))
            if self.control in ready:
                if self.control.recv(1) != b"!":
                    self.fail(self.child.stderr.read())
                break
        if self.master is not None:
            self.assertEqual(self.before, termios.tcgetattr(self.slave))
            while select.select([self.master], [], [], 0)[0]:
                self.raw.extend(os.read(self.master, 65536))
        self.control.sendall(b"!")
        actual, errors = self.child.communicate(tail, timeout=LIMIT)
        self.assertEqual((self.child.returncode, errors), (0, b""))
        self.assertEqual(actual, expected)
        if self.master is None:
            return
        if stalled:
            self.assertIn(b"START", self.raw)
        elif not drawn:
            self.assertFalse(self.raw)
        elif inline:
            self.assertNotRegex(self.raw, rb"\x1b\[(?:\?1049|\?100[26]|[0-9;]*[Hf]|[23]J)")
            self.assertIn(b"\r\x1b[J", self.raw)
            self.assertTrue(self.raw.endswith(b"\x1b[?7h\x1b[?25h"))
            # Track vertical displacement across paints and sparse diffs.
            row = 0
            for motion in re.findall(rb"\n|\x1b\[\d+A", self.raw):
                row += 1 if motion == b"\n" else -int(motion[2:-1])
                self.assertIn(row, range(3))
            self.assertEqual(row, 0)
        else:
            self.assertIn(b"\x1b[?1049h", self.raw)
            self.assertTrue(self.raw.endswith(b"\x1b[?1049l"))

    def stopping(self, case):
        self.start("stop-" + case)
        self.expect(b"START")
        self.control.settimeout(LIMIT)
        if case in ("idle", "wake"):
            self.assertEqual(self.control.recv(1), b"i")

    def test_stop_idle(self):
        self.stopping("idle")
        self.control.sendall(b"s")
        self.finish(inline=False, tail=None)

    def test_stop_idle_with_waker(self):
        self.stopping("wake")
        self.control.sendall(b"s")
        self.finish(inline=False, tail=None)

    def test_stop_while_presenting(self):
        self.stopping("stalled")
        self.control.sendall(b"s")
        # DONE must precede drainage. Allow reset only after relieving pressure.
        self.assertEqual(self.control.recv(1), b"d")
        while select.select([self.master], [], [], 0)[0]:
            self.raw.extend(os.read(self.master, 65536))
        self.control.sendall(b"c")
        self.finish(inline=False, tail=None)
        self.assertNotIn(b"END", self.raw)

    def stalled_startup(self, case="standalone"):
        if not sys.platform.startswith("linux"):
            self.skipTest("requires Linux PTY output flow control")
        self.start(case, blocked=True)
        deadline = time.monotonic() + LIMIT
        while termios.tcgetattr(self.slave)[3] & termios.ICANON:
            self.assertTrue(self.child.poll() is None and time.monotonic() < deadline)
            time.sleep(.005)

    def test_picker_ctrl_c_during_startup(self):
        self.stalled_startup()
        os.write(self.master, b"\x03")
        self.finish(drawn=False)

    def test_picker_signal_during_startup(self):
        self.stalled_startup()
        self.child.send_signal(signal.SIGTERM)
        self.finish(drawn=False)

    def test_picker_cancel_waker_during_startup(self):
        self.stalled_startup("wake")
        self.control.sendall(b"w")
        self.finish(drawn=False)

    def test_standalone_picker_cancel_waker_during_startup(self):
        self.stalled_startup("standalone-wake")
        self.control.sendall(b"w")
        self.finish(drawn=False)

    def test_pull_session_stopped_before_first_draw(self):
        self.stalled_startup("startup-stop")
        os.write(self.master, b"\x03")
        self.finish(drawn=False)

    def test_picker_startup_timeout(self):
        self.stalled_startup("startup-timeout")
        self.finish(drawn=False)

    def test_picker_startup_keeps_input_in_order(self):
        self.stalled_startup("startup-input")
        os.write(self.master, b"c\x1b[200~har\x1b[201~\r")
        time.sleep(.15)  # allow input inspection during the stalled write
        termios.tcflow(self.slave, termios.TCOON)
        self.finish(b"charlie\n")

    def test_routed_ctrl_c_during_startup(self):
        self.stalled_startup("startup-routed")
        os.write(self.master, b"\x03")
        time.sleep(.15)
        termios.tcflow(self.slave, termios.TCOON)
        self.finish()

    def test_stalled_picker_waker(self):
        self.stopping("picker")
        self.control.sendall(b"s")
        self.assertEqual(self.control.recv(1), b"d")
        self.finish(inline=False, tail=None, stalled=True)

    def test_ctrl_c_during_slow_progress(self):
        self.stopping("trickle")
        self.expect(b"\x1bP")
        os.write(self.master, b"\x03")
        # Keep freeing output space in small increments. A successful write
        # must not indefinitely postpone checking for the interrupt.
        deadline = time.monotonic() + LIMIT
        while True:
            ready = select.select([self.master, self.control], [], [], max(0, deadline - time.monotonic()))[0]
            self.assertTrue(ready and time.monotonic() < deadline)
            if self.control in ready:
                break
            self.raw.extend(os.read(self.master, 4096))
            time.sleep(.006)
        self.assertEqual(self.control.recv(1), b"d")
        self.control.sendall(b"c")
        self.finish(inline=False, tail=None)
        # A cancelled DCS goes directly to ST and sync end. A completed
        # picture would instead reposition the cursor between the two.
        self.assertTrue(b"\x1b\\\x1b[?2026l" in self.raw, self.raw[-128:])

    @unittest.skipUnless(sys.platform.startswith("linux"), "Linux TCOOFF blocks even short PTY writes")
    def test_stalled_ctrl_c_reports_failed_reset(self):
        self.stopping("reset")
        # Even a saturated PTY may have room for a short VT reset.
        termios.tcflow(self.slave, termios.TCOOFF)
        try:
            os.write(self.master, b"\x03")
            self.assertEqual(self.control.recv(1), b"d")
        finally:
            termios.tcflow(self.slave, termios.TCOON)
        self.finish(inline=False, tail=None, stalled=True)
        self.assertNotIn(b"\x1b[?1049l", self.raw)

    def test_stalled_paste_and_worker_wake(self):
        self.stopping("paste")
        self.control.sendall(b"s")
        self.assertEqual(self.control.recv(1), b"w")
        os.write(self.master, b"q\x1b[200~\x03\x1b[201~")
        # Wait for read-ahead while the frame is still blocked.
        end = time.monotonic() + LIMIT
        while select.select([self.slave], [], [], 0)[0]:
            self.assertLess(time.monotonic(), end)
            time.sleep(.005)
        self.expect(b"END")
        self.finish(inline=False, tail=None)

    def test_stalled_routed_ctrl_c(self):
        self.stopping("routed")
        os.write(self.master, b"q\x1b[200~\x03\x1b[201~\x03")
        self.expect(b"END")
        self.finish(inline=False, tail=None)

    def test_filter_and_resize(self):
        self.start()
        self.expect(b"alpha")
        self.expect(b"\x1b[2A")
        self.assertFalse(termios.tcgetattr(self.slave)[3] & (termios.ICANON | termios.ECHO | termios.ISIG))
        self.resize(50, 6)  # same logical height, possibly displaced rows
        self.expect(b"alpha")
        self.expect(b"\x1b[2A")
        self.resize(1, 1)
        self.expect(b"\r\x1b[0m\x1b[J")
        self.expect(b"\x1b[0m\r")
        self.resize(27, 2)
        self.expect(b"alpha")
        self.expect(b"\x1b[1A")
        self.resize(48, 8)
        self.expect(b"\x1b[2A")
        os.write(self.master, b"\x1b[200~char\x1b[201~")
        self.expect(b"charlie")
        os.write(self.master, b"\r")
        self.finish(b"charlie\n")

    def test_full_screen(self):
        self.start("full")
        self.expect(b"alpha")
        os.write(self.master, b"\x1b[B\r")
        self.finish("東京\n".encode(), inline=False)

    def test_inline_ignores_mouse_reports_from_an_outer_session(self):
        self.start()
        self.expect(b"alpha")
        # The prompt can start at any screen row. A window-relative report
        # must neither scroll the list nor confirm a row behind the prompt.
        os.write(self.master, b"\x1b[<65;4;2M\x1b[<0;4;3M\x1b[<0;4;3m\r")
        self.finish(b"alpha\n")

    def test_escape(self):
        self.start()
        self.expect(b"alpha")
        os.write(self.master, b"\x1b")
        self.finish()

    def test_host_signal_and_ctrl_c(self):
        self.start("signal")
        self.expect(b"alpha")
        self.child.send_signal(signal.SIGTERM)
        self.child.send_signal(signal.SIGWINCH)
        os.write(self.master, b"\x03")
        self.finish()

    def test_no_controlling_terminal(self):
        self.start("detached")
        self.finish(drawn=False)

    def test_picker_wake_after_blur(self):
        self.start("wake")
        self.expect(b"alpha")
        os.write(self.master, b"\x1b[O")
        self.control.sendall(b"w")
        self.finish()

    def test_picker_pending_notify(self):
        self.start("pending")
        self.finish()
        self.assertNotIn(b"alpha", self.raw)

    def test_standalone_picker_restores_signal_handlers(self):
        self.start("standalone")
        self.expect(b"alpha")
        self.child.send_signal(signal.SIGTERM)
        self.finish()

    @unittest.skipUnless(sys.platform.startswith("linux"), "fork after loading Python libraries on Linux")
    def test_background(self):
        self.start("background")
        self.finish(drawn=False)

    def test_surface_reuse(self):
        self.start("reuse")
        self.finish()
        self.assertIn(b"\x1b[2A", self.raw)

    def test_poll_timeout_and_split_input(self):
        self.start("poll")
        self.control.settimeout(LIMIT)
        self.assertEqual(self.control.recv(1), b"U")
        os.write(self.master, "海".encode()[:1])
        self.control.sendall(b"u")
        self.assertEqual(self.control.recv(1), b"V")
        os.write(self.master, "海".encode()[1:])
        self.finish()

    def test_reopen(self):
        self.start("reopen")
        self.finish(tail=None)

    def test_alternate_surfaces(self):
        self.start("alternate")
        self.finish()
        self.assertEqual(re.findall(b"FIRST|SECOND", self.raw),
                         [b"FIRST", b"SECOND", b"FIRST", b"FIRST"])

    def test_hangup(self):
        self.start("hangup")
        self.expect(b"alpha")
        os.close(self.master)
        self.master = None
        self.finish()

    def test_failed_resize(self):
        self.start("oversize")
        self.expect(b"alpha")
        self.resize(65535, 3)
        self.finish()


if __name__ == "__main__":
    if sys.argv[1:2] == ["--worker"]:
        worker(sys.argv[2], int(sys.argv[3]), sys.argv[4], int(sys.argv[5]))
    else:
        parser = argparse.ArgumentParser()
        parser.add_argument("--prefix", type=Path, default=Path("zig-out"))
        options, remaining = parser.parse_known_args()
        library = options.prefix.resolve() / "lib" / ("libtidal.dylib" if sys.platform == "darwin" else "libtidal.so")
        unittest.main(argv=[sys.argv[0], *remaining])
