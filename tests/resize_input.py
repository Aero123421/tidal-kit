"""Resize immediately before input. Run after zig build native apps on POSIX."""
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

    def test_slow_callback_yields_to_worker_tick_and_redraw_before_next_key(self):
        self.start(tick=20)
        self.lib.tidal_waker_create.restype = c.c_void_p
        self.lib.tidal_waker_notify.argtypes = (c.c_void_p,)
        self.lib.tidal_waker_destroy.argtypes = (c.c_void_p,)
        self.lib.tidal_waker_destroy.restype = None
        waker = self.lib.tidal_waker_create()
        self.assertTrue(waker)
        self.addCleanup(self.lib.tidal_waker_destroy, waker)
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
