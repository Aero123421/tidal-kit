"""Drive the native mouse negotiation with a private PTY and explicit replies."""
import argparse
from contextlib import contextmanager
import ctypes as c
import fcntl
import os
from pathlib import Path
import select
import struct
import sys
import termios
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
from integration import TerminalTest
from panes import api

HOVER, AUTO, ZERO, ONE = 0x100, 0x200, 0x400, 0x800
QUERY, ENABLE, RESET = b"\x1b[?1016$p", b"\x1b[?1016h", b"\x1b[?1016l"
SUPPORTED, ACTIVE = b"\x1b[?1016;2$y", b"\x1b[?1016;1$y"
KEY, MOUSE, DRAW, IDLE = 1, 2, 3, 5
KITTY = {"TERM": "xterm-kitty", "KITTY_WINDOW_ID": "7"}
prefix = Path("zig-out")


class Pointer(TerminalTest):
    def setUp(self):
        super().setUp()
        libname = "libtidal.dylib" if sys.platform == "darwin" else "libtidal.so"
        self.lib = api((prefix / "lib" / libname).resolve())
        self.lib.tidal_app_mouse_pixels.argtypes = (c.c_void_p, c.c_void_p)
        self.lib.tidal_app_mouse_pixels.restype = c.c_uint32
        self.metrics()
        # Keep the test runner's original descriptors for cleanup on failure.
        for fd in (0, 1):
            saved = os.dup(fd)
            self.addCleanup(os.close, saved)
            self.addCleanup(os.dup2, saved, fd)
            os.dup2(self.slave, fd)

    def metrics(self, width=640, height=384):
        fcntl.ioctl(self.slave, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 80, width, height))

    def read(self):
        data = bytearray()
        while select.select([self.master], [], [], 0.01)[0]:
            data.extend(os.read(self.master, 65536))
        return bytes(data)

    @contextmanager
    def session(self, flags=HOVER | AUTO, probe=True, **hints):
        with patch.dict(os.environ, {**KITTY, **hints}, clear=True):
            self.app = self.lib.tidal_app_open_ex(1, 0, flags, 0)
            self.assertTrue(self.app)
            ctx = self.lib.tidal_create(80, 24)
            try:
                startup = self.read()
                self.assertEqual(QUERY in startup, probe)
                self.assertIn(b"\x1b[?1003h" if flags & HOVER else b"\x1b[?1002h", startup)
                self.assertNotIn(b"\x1b[?1002h" if flags & HOVER else b"\x1b[?1003h", startup)
                self.assertEqual(self.poll()[0], DRAW)
                self.assertEqual(self.lib.tidal_app_present(self.app, ctx), 1)
                self.read()
                yield
            finally:
                self.lib.tidal_destroy(ctx)
                self.assertEqual(self.lib.tidal_app_close(self.app), 1)
            self.cleanup = self.read()
            self.assertIn(b"\x1b[?1003l" if flags & HOVER else b"\x1b[?1002l", self.cleanup)
            self.assertIn(b"\x1b[?1006l", self.cleanup)
            self.assertEqual(termios.tcgetattr(self.slave), self.before)

    def poll(self, packet=b"", timeout=30):
        if packet:
            self.assertEqual(os.write(self.master, packet), len(packet))
        words = (c.c_uint32 * 6)()
        result = self.lib.tidal_app_poll(self.app, 0, words, None, timeout)
        out = (c.c_uint32 * 4)(100, 101, 102, 103)
        available = self.lib.tidal_app_mouse_pixels(self.app, out)
        self.assertIn(available, (0, 1))
        event = struct.unpack("<6I", words)
        if not available:
            self.assertEqual(tuple(out), (100, 101, 102, 103))
            return result, event, None
        self.assertEqual((result, event[0]), (1, MOUSE))
        self.assertEqual(self.lib.tidal_app_mouse_pixels(self.app, None), 0)
        return result, event, struct.unpack("<4I", out)

    def activate(self):
        self.assertEqual(self.poll(SUPPORTED)[0], IDLE)
        self.assertEqual(self.read(), ENABLE + QUERY)

    def test_invalid_combinations(self):
        for mouse, flags in [(0, HOVER), (0, ONE), (1, 2), (1, AUTO | ONE),
                             (1, AUTO | ZERO), (1, ONE | ZERO), (1, 0x1000)]:
            self.assertFalse(self.lib.tidal_app_open_ex(mouse, 0, flags, 0))
            self.assertEqual(termios.tcgetattr(self.slave), self.before)
        self.assertEqual(self.read(), b"")

    def test_auto_policy(self):
        for name in ("TMUX", "STY", "ZELLIJ", "SSH_TTY", "SSH_CONNECTION", "SSH_CLIENT",
                     "TERM", "KITTY_WINDOW_ID"):
            with self.subTest(variable=name), self.session(
                    probe=False, **{name: "" if name == "KITTY_WINDOW_ID" else "other"}):
                self.assertEqual(self.poll(SUPPORTED + b"\x1b[<35;8;16M"),
                                 (1, (MOUSE, 3, 2, 0, 7, 15), None))
                self.assertEqual(self.read(), b"")
        for width in (0, 39, 641):
            self.metrics(width)
            with self.subTest(width=width), self.session(probe=False):
                self.assertEqual(self.poll(b"k")[1][2], ord("k"))

    def test_precise_motion_and_cleanup(self):
        with self.session():
            self.activate()
            # Suppress ambiguous input during the switch, allow ordinary keys.
            self.assertEqual(self.poll(b"\x1b[<35;7;9Mx"), (1, (KEY, 0, 120, 0, 0, 0), None))
            self.assertEqual(self.poll(ACTIVE + b"\x1b[<35;0;0M"),
                             (1, (MOUSE, 3, 2, 0, 0, 0), (0, 0, 8, 16)))
            self.assertEqual(self.poll(b"\x1b[<0;31;111M"),
                             (1, (MOUSE, 0, 0, 0, 3, 6), (31, 111, 8, 16)))
            self.assertEqual(self.poll(b"\x1b[<32;30;110M"),
                             (1, (MOUSE, 0, 2, 0, 3, 6), (30, 110, 8, 16)))
            self.assertEqual(self.poll()[0], IDLE)
            self.assertEqual(self.poll(b"\x1b[<0;-1;110m"), (1, (MOUSE, 0, 1, 0, 80, 6), None))
            self.assertEqual(self.poll(b"\x1b[<64;31;111M")[2], (31, 111, 8, 16))
            self.assertEqual(self.poll(b"\x1b[A"), (1, (KEY, 5, 0, 0, 0, 0), None))
        self.assertLess(self.cleanup.index(RESET), self.cleanup.index(b"\x1b[?1006l"))

    def test_explicit_origins_resize_and_lost_metrics(self):
        for mode, origin in [(ONE, 1), (ZERO, 0)]:
            with self.subTest(mode=mode), self.session(mode, TERM="xterm"):
                self.activate()
                self.assertEqual(self.poll(ACTIVE + f"\x1b[<0;{8+origin};{16+origin}M".encode()),
                                 (1, (MOUSE, 0, 0, 0, 1, 1), (8, 16, 8, 16)))
                self.metrics(800, 480)
                self.assertEqual(self.poll(b"\x1b[<32;18;35M")[2], (18-origin, 35-origin, 10, 20))
                self.metrics(801, 480)
                self.assertEqual(self.poll(b"\x1b[<0;18;35m"),
                                 (1, (MOUSE, 0, 1, 0, 65535, 65535), None))
                self.assertEqual(self.poll()[0], IDLE)
                self.assertEqual(self.read(), RESET + b"\x1b[?1006h" + QUERY)
                self.metrics()
                self.assertEqual(self.poll(SUPPORTED + b"\x1b[<0;18;15M"),
                                 (1, (MOUSE, 0, 0, 0, 17, 14), None))

    def test_missing_replies(self):
        with self.session():
            self.assertEqual(self.poll(timeout=1050)[0], IDLE)
            self.assertEqual(self.poll(SUPPORTED + b"j")[1][2], ord("j"))
            self.assertEqual(self.read(), b"")
        self.assertNotIn(RESET, self.cleanup)
        with self.session():
            self.activate()
            self.assertEqual(self.poll(timeout=280)[0], IDLE)
            self.assertEqual(self.read(), RESET + b"\x1b[?1006h" + QUERY)
            self.assertEqual(self.poll(ACTIVE + b"\x1b[<35;120;100MK")[1][2], ord("K"))
            self.assertEqual(self.poll(timeout=280)[0], IDLE)
            self.assertEqual(self.poll(b"\x1b[<35;8;16M"), (1, (MOUSE, 3, 2, 0, 7, 15), None))

    def test_paste_does_not_negotiate_or_click(self):
        with self.session():
            body = SUPPORTED + b"\x1b[<0;23;10M" + ACTIVE
            self.assertEqual(self.poll(b"\x1b[200~" + body + b"\x1b[201~")[1][0], 4)
            for byte in body:
                self.assertEqual(self.poll()[1][:3], (5, 0, byte))
            self.assertEqual(self.poll()[1][0], 6)
            self.assertEqual(self.poll()[0], IDLE)
            self.assertEqual(self.read(), b"")
            self.activate()
        self.assertIn(RESET, self.cleanup)

    def test_never_switch_during_a_cell_drag(self):
        with self.session():
            self.assertEqual(self.poll(b"\x1b[<0;7;4M")[1][4:], (6, 3))
            self.assertEqual(self.poll(SUPPORTED + b"\x1b[<32;8;5M"),
                             (1, (MOUSE, 0, 2, 0, 7, 4), None))
            self.assertEqual(self.poll(b"\x1b[<0;8;5m")[1][4:], (7, 4))
            self.assertEqual(self.read(), b"")
        self.assertNotIn(RESET, self.cleanup)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--prefix", type=Path, default=prefix)
    args, rest = parser.parse_known_args()
    prefix = args.prefix
    unittest.main(argv=[sys.argv[0], *rest])
