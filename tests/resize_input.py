"""Resize and delayed input delivery. Run after zig build native apps on POSIX."""
import argparse
import ctypes as c
import os
from pathlib import Path
import select
import struct
import subprocess
import sys
import termios
import time
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
from choose import ATTACH
from integration import TerminalTest, TIMEOUT
from panes import api, geometry

prefix = Path("zig-out")
EVENT, TICK, DRAW, WAKE, IDLE = 1, 2, 3, 4, 5
PGDN = b"\x1b[6~"


class ZigResize(TerminalTest):
    def test_jobs_pages_in_resized_view(self):
        self.resize(80, 24)
        cmd = [sys.executable, "-c", ATTACH, str(self.slave), prefix / "bin/jobs"]
        self.proc = subprocess.Popen(cmd, start_new_session=True, pass_fds=(self.slave,),
                                     stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                     stderr=subprocess.PIPE, env=dict(os.environ, NO_COLOR="1"))
        self.addCleanup(self.reap)
        self.expect("Job queue")
        self.resize(40, 5)
        os.write(self.master, PGDN + b"\r")
        self.expect("\x1b[?1049l")
        out, err = self.proc.communicate(timeout=TIMEOUT)
        self.assertEqual((self.proc.returncode, out, err), (0, b"#000004\n", b""))
        self.assertEqual(termios.tcgetattr(self.slave), self.before)


class NativeResize(TerminalTest):
    def setUp(self):
        super().setUp()
        name = "libtidal.dylib" if sys.platform == "darwin" else "libtidal.so"
        self.lib = api((prefix / "lib" / name).resolve())
        self.lib.tidal_app_mouse_pixels.argtypes = c.c_void_p, c.c_void_p
        self.lib.tidal_app_mouse_pixels.restype = c.c_uint32
        geometry(self.slave, 80, 24)
        for fd in (0, 1):
            saved = os.dup(fd)
            self.addCleanup(os.close, saved)
            self.addCleanup(os.dup2, saved, fd)
            os.dup2(self.slave, fd)

    def start(self, tick=0):
        self.app = self.lib.tidal_app_open_ex(1, tick, 0x400, 0)  # zero-based pixel reports
        self.assertTrue(self.app)
        self.addCleanup(self.lib.tidal_app_close, self.app)
        self.ctx = self.lib.tidal_create(80, 24)
        self.assertTrue(self.ctx)
        self.addCleanup(self.lib.tidal_destroy, self.ctx)
        if tick:
            self.assertEqual(self.poll()[0], TICK)
        self.draw(80, 24)

    def poll(self, packet=b"", timeout=0, pixel=None, *, redraw=0, waker=None):
        if packet:
            self.assertEqual(os.write(self.master, packet), len(packet))
        words = (c.c_uint32 * 6)()
        status = self.lib.tidal_app_poll(self.app, redraw, words, waker, timeout)
        out = (c.c_uint32 * 4)()
        found = self.lib.tidal_app_mouse_pixels(self.app, out)
        self.assertEqual(found, int(pixel is not None))
        if found:
            self.assertEqual(struct.unpack("<4I", out), pixel)
        return status, struct.unpack("<6I", words)

    def draw(self, w, h, packet=b""):
        geometry(self.slave, w, h)
        self.assertEqual(self.poll(packet, 100), (DRAW, (w, h, 0, 0, 0, 0)))
        self.assertEqual(self.lib.tidal_resize(self.ctx, w, h), 1)
        self.assertEqual(self.lib.tidal_app_present(self.app, self.ctx), 1)
        while select.select([self.master], [], [], 0)[0]:
            os.read(self.master, 65536)

    def test_page_then_enter(self):
        self.start()
        self.draw(40, 5, PGDN + b"\r")
        self.assertEqual(self.poll(), (EVENT, (1, 12, 0, 0, 0, 0)))
        self.assertEqual(self.poll(), (EVENT, (1, 1, 0, 0, 0, 0)))
        self.assertEqual(self.poll()[0], IDLE)

    def test_resize_between_host_callbacks_and_mid_paste(self):
        self.start()
        self.assertEqual(self.poll(b"x", 100)[1][:3], (1, 0, ord("x")))
        self.draw(50, 10, b"\x1b[O")
        self.assertEqual(self.poll()[1][:3], (3, 0, 0))
        self.draw(50, 10)  # Focus changes request a refresh between batches.
        self.assertEqual(self.poll(b"\x1b[I", 100)[1][:3], (3, 0, 1))
        self.draw(50, 10)
        self.assertEqual(self.poll(b"\x1b[200~", 100)[1][0], 4)
        data = PGDN + "海".encode()
        self.draw(60, 15, data + b"\x1b[201~")
        for byte in data:
            self.assertEqual(self.poll()[1][:3], (5, 0, byte))
        self.assertEqual(self.poll()[1][0], 6)
        self.assertEqual(self.poll()[0], IDLE)

    def test_drag_preserves_pixels_across_resize(self):
        self.start()
        self.assertEqual(self.poll(b"\x1b[?1016;2$y", 40)[0], IDLE)
        pos = (25, 37, 8, 16)
        self.assertEqual(self.poll(b"\x1b[?1016;1$y\x1b[<0;25;37M", 100, pos),
                         (EVENT, (2, 0, 0, 0, 3, 2)))
        self.draw(40, 5, b"\x1b[<32;26;38M\x1b[<0;27;39m")
        self.assertEqual(self.poll(pixel=(26, 38, 8, 16)), (EVENT, (2, 0, 2, 0, 3, 2)))
        self.assertEqual(self.poll(pixel=(27, 39, 8, 16)), (EVENT, (2, 0, 1, 0, 3, 2)))
        self.assertEqual(self.poll()[0], IDLE)

    def delayed(self, prefix, suffix, pause=0.06):
        # The host yields between reads. Queue the suffix *before* the
        # callback delay, so a slow host cannot be mistaken for slow input.
        for i, packet in enumerate((prefix, suffix)):
            self.assertEqual(os.write(self.master, packet), len(packet))
            self.assertTrue(select.select([self.slave], [], [], TIMEOUT)[0])
            if i == 0:
                self.assertEqual(self.poll()[0], IDLE)
                self.assertFalse(select.select([self.slave], [], [], 0)[0])
        time.sleep(pause)

    def test_slow_host_keeps_queued_sequence_suffixes(self):
        self.start()
        for prefix, suffix, code in [(b"\x1b[", b"A", 5), (b"\x1bO", b"M", 1), (b"\x1b[[", b"E", 19)]:
            self.delayed(prefix, suffix)
            self.assertEqual(self.poll(), (EVENT, (1, code, 0, 0, 0, 0)))
        text = "海".encode()
        self.delayed(text[:1], text[1:], 0.55)
        self.assertEqual(self.poll(), (EVENT, (1, 0, ord("海"), 0, 0, 0)))
        self.assertEqual(self.poll()[0], IDLE)

    def test_slow_host_keeps_paste_controls_literal(self):
        self.start()
        data = b"x\r\x03\x1b[A"
        self.delayed(b"\x1b[20", b"0~" + data + b"\x1b[201~!")
        self.assertEqual(self.poll()[1][0], 4)
        for b in data:
            self.assertEqual(self.poll()[1][:3], (5, 0, b))
        self.assertEqual(self.poll()[1][0], 6)
        self.assertEqual(self.poll()[1][:3], (1, 0, ord("!")))

    def test_lone_escape_and_true_input_gaps_still_expire(self):
        self.start()
        self.delayed(b"\x1b", b"x")
        self.assertEqual(self.poll(), (EVENT, (1, 3, 0, 0, 0, 0)))
        self.assertEqual(self.poll(), (EVENT, (1, 0, ord("x"), 0, 0, 0)))
        self.assertEqual(self.poll(b"\x1b[", 70)[0], IDLE)
        self.assertEqual(self.poll(b"A", 100), (EVENT, (1, 0, ord("A"), 0, 0, 0)))
        self.assertEqual(self.poll(b"\xe6", 700), (EVENT, (1, 0, 0xfffd, 0, 0, 0)))

    def make_waker(self):
        self.lib.tidal_waker_create.restype = c.c_void_p
        self.lib.tidal_waker_notify.argtypes = (c.c_void_p,)
        self.lib.tidal_waker_destroy.argtypes = (c.c_void_p,)
        self.lib.tidal_waker_destroy.restype = None
        waker = self.lib.tidal_waker_create()
        self.assertTrue(waker)
        self.addCleanup(self.lib.tidal_waker_destroy, waker)
        return waker

    def test_worker_wakes_cannot_starve_unicode_expiry(self):
        self.start()
        waker = self.make_waker()
        self.assertEqual(self.poll(b"\xe6", 10)[0], IDLE)
        time.sleep(0.55)
        self.assertEqual(self.lib.tidal_waker_notify(waker), 1)
        self.assertEqual(self.poll(waker=waker)[0], WAKE)
        self.assertEqual(self.lib.tidal_waker_notify(waker), 1)
        self.assertEqual(self.poll(waker=waker), (EVENT, (1, 0, 0xfffd, 0, 0, 0)))
        self.assertEqual(self.poll(waker=waker)[0], WAKE)

    def test_slow_callback_yields_to_worker_tick_and_redraw_before_next_key(self):
        self.start(tick=20)
        waker = self.make_waker()
        self.assertEqual(self.poll(b"ab", 100)[1][:3], (1, 0, ord("a")))
        self.assertEqual(self.lib.tidal_waker_notify(waker), 1)
        time.sleep(0.03)  # Host is busy past both the batch budget and the tick.
        self.assertEqual(self.poll(waker=waker, redraw=1)[0], WAKE)
        self.assertEqual(self.poll(waker=waker)[0], TICK)
        self.draw(80, 24)
        self.assertEqual(self.poll()[1][:3], (1, 0, ord("b")))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--prefix", type=Path, default=prefix)
    args, rest = parser.parse_known_args()
    prefix = args.prefix.resolve()
    unittest.main(argv=[sys.argv[0], *rest])
