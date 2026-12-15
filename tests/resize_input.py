"""Resize and delayed input delivery. Run after zig build native apps on POSIX."""
import argparse
import ctypes as c
import os
from pathlib import Path
import select
import struct
import subprocess
import sys
import time
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
from integration import TerminalTest, TIMEOUT
from panes import api, geometry
from tty_session import attached

prefix = Path("zig-out")
EVENT, TICK, DRAW, WAKE, IDLE = 1, 2, 3, 4, 5
PGDN = b"\x1b[6~"


class ZigResize(TerminalTest):
    def test_jobs_pages_in_resized_view(self):
        self.resize(80, 24)
        jobs = prefix / "bin/jobs"
        self.assertTrue(jobs.is_file() and os.access(jobs, os.X_OK),
                        f"Missing or non-executable {jobs}. Build with zig build apps -Dapp=jobs --prefix {prefix}")
        cmd = attached([jobs], self.slave)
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

    def start(self, tick=0, *, focused_input=False):
        flags = 0x400 | (0x80 if focused_input else 0)  # zero-based pixels, optional focused input
        self.app = self.lib.tidal_app_open_ex(1, tick, flags, 0)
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
        self.present_frame(self.ctx)

    def focus(self, *, focused_input=False):
        self.start(focused_input=focused_input)
        p, u = c.c_void_p, c.c_uint32
        for name, args, result in (
            ("create", [u], p), ("destroy", [p], None), ("sync", [p, p, p, u, u], u),
            ("sync_path", [p, p, p, u, p, u], u),
            ("event", [p, p, p], u), ("confirmed", [p], u), ("set", [p, u], u),
            ("invalidate", [p], None), ("current", [p], u),
        ):
            fn = getattr(self.lib, "tidal_focus_" + name)
            fn.argtypes, fn.restype = args, result
        self.router = self.lib.tidal_focus_create(2)
        self.assertTrue(self.router)
        self.addCleanup(self.lib.tidal_focus_destroy, self.router)
        self.layout()

    def layout(self, first=1, second=2):
        regions = (c.c_uint32 * 12)(first, 0, 0, 8, 1, 2, second, 0, 1, 8, 1, 2)
        self.assertEqual(self.lib.tidal_focus_sync(self.router, self.ctx, regions, 2, 0), 1)

    def route(self, packet=b""):
        kind, words = self.poll(packet, 100)
        self.assertEqual(kind, EVENT)
        out = (c.c_uint32 * 7)()
        self.assertEqual(self.lib.tidal_focus_event(self.router, (c.c_uint32 * 6)(*words), out), 1)
        return words[:3], out[0], self.lib.tidal_focus_confirmed(self.router)

    def test_split_reports_follow_the_entire_dialog_path(self):
        self.focus()
        # Replacing Review below Help changes the owner while the topmost
        # control, its geometry and even the dialog ID remain identical.
        def draw_dialog(review):
            self.assertEqual(self.poll(redraw=1)[0], DRAW)
            button = (c.c_uint32 * 6)(30, 0, 0, 8, 1, 2 | 4)
            dialogs = (c.c_uint32 * 2)(review, 99)
            self.assertEqual(self.lib.tidal_focus_sync_path(self.router, self.ctx, button, 1, dialogs, 2), 1)
            self.present_frame(self.ctx)

        draw_dialog(7)
        for parent in (7, 8):
            self.assertEqual(self.poll(b"\x1b[<0;1;1")[0], IDLE)
            draw_dialog(parent)
            end = b"M\x1b[<0;1;1m"
            if parent == 7:
                self.assertEqual(self.route(end), ((2, 0, 0), 30, 0))
                self.assertEqual(self.route(), ((2, 0, 1), 30, 30))
            else:
                self.assertEqual(self.route(end + b"!"), ((1, 0, 33), 30, 0))
        for parent in (8, 9):
            self.assertEqual(self.poll(b"\x1b[200")[0], IDLE)
            draw_dialog(parent)
            end = b"~X\x1b[201~"
            if parent == 8:
                self.assertEqual(self.route(end), ((4, 0, 0), 30, 0))
                self.assertEqual(self.route(), ((5, 0, ord("X")), 30, 0))
                self.assertEqual(self.route(), ((6, 0, 0), 30, 0))
            else:
                self.assertEqual(self.route(end + b"\r\n!"), ((1, 0, 33), 30, 0))
        self.assertEqual(self.route(b"\r"), ((1, 1, 0), 30, 30))

    def test_split_click_across_resize(self):
        self.focus()
        self.assertEqual(self.poll(b"\x1b[<0;1;1")[0], IDLE)
        self.draw(40, 5)
        self.layout(2, 1)
        # Drop the interrupted press and its tail. A fresh click still works.
        self.assertEqual(self.route(b"M\x1b[<32;1;1M\x1b[<0;1;1m!")[0], (1, 0, 33))
        self.assertEqual(self.route(b"\x1b[<0;1;1M\x1b[<0;1;1m"), ((2, 0, 0), 2, 0))
        self.assertEqual(self.route(), ((2, 0, 1), 2, 2))

    def split_press(self, during_resize=b"", *, focused_input=False):
        self.focus(focused_input=focused_input)
        self.assertEqual(self.poll(b"\x1b[<0;1;1")[0], IDLE)
        self.draw(40, 5, during_resize)
        self.layout(2, 3)

    def test_split_click_enter_during_resize(self):
        # The size change can first become visible while polling the press.
        self.split_press(b"M\x1b[<0;1;1m\r\n!")
        self.assertEqual(self.route(), ((1, 0, 33), 2, 0))
        self.assertEqual(self.route(b"\r"), ((1, 1, 0), 2, 2))

    def test_split_click_enter_after_resize(self):
        self.split_press()
        self.assertEqual(self.route(b"M\x1b[<0;1;1m\r\n!"), ((1, 0, 33), 2, 0))

    def test_stale_press_enter_before_release(self):
        self.split_press()
        self.assertEqual(self.route(b"M\r\n!"), ((1, 0, 33), 2, 0))
        self.assertEqual(self.route(b"\r"), ((1, 1, 0), 2, 2))

    def test_delayed_release_enter_after_resize(self):
        # Focused input never saw the press. The release still belongs to it.
        self.split_press(b"M", focused_input=True)
        self.assertEqual(self.route(b"\x1b[<0;1;1m\r\n!"), ((1, 0, 33), 2, 0))

    def test_split_click_keeps_later_read_enter(self):
        self.split_press()
        self.assertEqual(self.poll(b"M\x1b[<0;1;1m")[0], IDLE)
        self.assertEqual(self.route(b"\r"), ((1, 1, 0), 2, 2))

    def test_split_click_keeps_intentional_keys(self):
        self.split_press()
        # Ctrl+Enter after the stale press and Shift+Enter after its release.
        self.assertEqual(self.poll(b"M\x1b[13;5u", 100), (EVENT, (1, 1, 0, 1, 0, 0)))
        self.assertEqual(self.poll(b"\x1b[<0;1;1m\x1b[13;2u", 100), (EVENT, (1, 1, 0, 4, 0, 0)))
        self.assertEqual(self.poll(b"\x1b[<0;1;1")[0], IDLE)
        self.draw(80, 24)
        self.layout(1, 3)
        self.assertEqual(self.route(b"M\x1b[<0;1;1mx\r"), ((1, 0, ord("x")), 1, 0))
        self.assertEqual(self.route(), ((1, 1, 0), 1, 1))

    def test_resize_observed_on_receiving_the_event(self):
        self.focus()
        # The previous present left the loop in its input phase. The size
        # check may happen only after a full event was read, before routing.
        self.draw(40, 5, b"\x1b[<0;1;1M\x1b[<0;1;1m!")
        self.layout(2, 1)
        self.assertEqual(self.route()[0], (1, 0, 33))
        self.draw(80, 24, b"\x1b[200~OLD\x1b[201~!")
        self.layout(3, 4)
        self.assertEqual(self.route(), ((1, 0, 33), 3, 0))

    def test_split_click_across_invalidation_or_stable_redraw(self):
        self.focus()
        for invalidated in (True, False):
            self.assertEqual(self.poll(b"\x1b[<0;1;1")[0], IDLE)
            if invalidated:
                self.lib.tidal_focus_invalidate(self.router)
            self.assertEqual(self.poll(redraw=1)[0], DRAW)
            self.layout()
            self.present_frame(self.ctx)
            click = b"M\x1b[<0;1;1m"
            if invalidated:
                self.assertEqual(self.route(click + b"!")[0], (1, 0, 33))
            else:
                self.assertEqual(self.route(click), ((2, 0, 0), 1, 0))
                self.assertEqual(self.route(), ((2, 0, 1), 1, 1))

    def test_resize_retires_all_buffered_clicks_but_preserves_keys(self):
        self.focus()
        click = b"\x1b[<0;1;1M\x1b[<0;1;1m"
        self.draw(40, 5, click * 3 + b"x" + click + b"!")
        self.layout(2, 3)
        for ch in b"x!":
            self.assertEqual(self.route()[0], (1, 0, ch))
        self.assertEqual(self.route(click), ((2, 0, 0), 2, 0))
        self.assertEqual(self.route(), ((2, 0, 1), 2, 2))
        # A report beginning in the old buffer can finish in a fresh read.
        self.draw(80, 24, b"x\x1b[<0;1;1")
        self.layout(1, 2)
        self.assertEqual(self.route()[0], (1, 0, ord("x")))
        self.assertEqual(self.route(b"M\x1b[<0;1;1m!")[0], (1, 0, ord("!")))

    def test_resize_retires_buffered_paste_and_adjacent_submit_only_for_lost_owner(self):
        self.focus()
        paste = b"\x1b[200~BAD\r\x03\x1b[A\x1b[201~"
        self.draw(40, 5, b"x" + paste + b"\r\n!")
        self.layout(2, 3)
        for ch in b"x!":
            self.assertEqual(self.route()[0], (1, 0, ch))
        self.draw(80, 24, b"x" + paste)
        self.layout(1, 4)
        self.assertEqual(self.route()[0], (1, 0, ord("x")))
        self.assertEqual(self.poll()[0], IDLE)
        self.assertEqual(self.poll(b"\r", 100)[1][:3], (1, 1, 0))
        # A Tab after the repaint deliberately chooses the next owner.
        self.draw(40, 5, b"\t\x1b[200~Y\x1b[201~\r")
        self.layout(1, 4)
        self.assertEqual(self.route()[0], (1, 2, 0))
        self.assertEqual(self.route(), ((4, 0, 0), 4, 0))
        self.assertEqual(self.route(), ((5, 0, ord("Y")), 4, 0))
        self.assertEqual(self.route(), ((6, 0, 0), 4, 0))
        self.assertEqual(self.poll()[1][:3], (1, 1, 0))

    def test_buffered_resize_preserves_drag_release_then_retires_new_press(self):
        self.start()
        self.assertEqual(self.poll(b"\x1b[<0;1;1M", 100)[1][:3], (2, 0, 0))
        self.draw(40, 5, b"x\x1b[<32;2;1M\x1b[<0;2;1m\x1b[<0;1;1M\x1b[<0;1;1m!")
        for expected in [(1, 0, ord("x")), (2, 0, 2), (2, 0, 1), (1, 0, ord("!"))]:
            self.assertEqual(self.poll()[1][:3], expected)

    def test_tab_before_a_split_paste_selects_the_new_owner(self):
        self.focus()
        opener = b"\x1b[200~"
        for cut in range(1, len(opener)):
            with self.subTest(cut=cut):
                self.assertEqual(self.lib.tidal_focus_set(self.router, 1), 1)
                self.assertEqual(self.route(b"\t" + opener[:cut])[1], 0)
                self.assertEqual(self.lib.tidal_focus_current(self.router), 2)
                self.assertEqual(self.poll()[0], IDLE)
                self.assertEqual(self.poll(redraw=1)[0], DRAW)
                self.layout()
                self.present_frame(self.ctx)
                self.assertEqual(self.route(opener[cut:] + b"Y\x1b[201~"), ((4, 0, 0), 2, 0))
                self.assertEqual(self.route(), ((5, 0, ord("Y")), 2, 0))
                self.assertEqual(self.route(), ((6, 0, 0), 2, 0))

    def test_started_paste_cannot_submit_a_replacement(self):
        self.focus()
        # The complete opener belongs to the control selected by Tab.
        self.assertEqual(self.route(b"\t\x1b[200~")[0], (1, 2, 0))
        self.assertEqual(self.route(), ((4, 0, 0), 2, 0))
        self.assertEqual(self.route(b"X\x1b[201~\r"), ((5, 0, ord("X")), 2, 0))
        self.assertEqual(self.route(), ((6, 0, 0), 2, 0))
        self.assertEqual(self.route(), ((1, 1, 0), 2, 2))

        for width, owner, replacement, suffix in ((40, 2, 3, b""), (80, 3, 1, b"!\r")):
            self.assertEqual(self.route(b"\x1b[200~"), ((4, 0, 0), owner, 0))
            self.draw(width, 5)
            self.layout(replacement, 4)
            # The app still gets paste framing, with no routing target.
            self.assertEqual(self.route(b"X\x1b[201~\r\n" + suffix), ((5, 0, ord("X")), 0, 0))
            self.assertEqual(self.route(), ((6, 0, 0), 0, 0))
            if suffix:
                self.assertEqual(self.route(), ((1, 0, ord("!")), replacement, 0))
                self.assertEqual(self.route(), ((1, 1, 0), replacement, replacement))
            else:
                self.assertEqual(self.poll()[0], IDLE)
                self.assertEqual(self.route(b"\r"), ((1, 1, 0), replacement, replacement))

    def test_split_paste_follows_only_the_original_owner(self):
        self.focus()
        self.assertEqual(self.poll(b"\x1b[200")[0], IDLE)
        self.draw(40, 5)
        self.layout()
        self.assertEqual(self.route(b"~Y\x1b[201~"), ((4, 0, 0), 1, 0))
        self.assertEqual(self.route(), ((5, 0, ord("Y")), 1, 0))
        self.assertEqual(self.route(), ((6, 0, 0), 1, 0))
        self.assertEqual(self.poll(b"\x1b[200")[0], IDLE)
        self.draw(80, 24)
        self.layout(2, 3)
        self.assertEqual(self.route(b"~OLD\r\x03\x1b[20!\x1b[201~\r\n!"), ((1, 0, 33), 2, 0))
        self.assertEqual(self.poll(b"\r", 100)[1][:3], (1, 1, 0))
        self.assertEqual(self.poll(b"\x1b[20")[0], IDLE)
        for target in (3, 2):
            self.assertEqual(self.lib.tidal_focus_set(self.router, target), 1)
        self.assertEqual(self.route(b"0~OLD\x1b[201~\x1b[200~N\x1b[201~"), ((4, 0, 0), 2, 0))
        self.assertEqual(self.route(), ((5, 0, ord("N")), 2, 0))
        self.assertEqual(self.route(), ((6, 0, 0), 2, 0))

    def test_retired_prefix_does_not_swallow_escape_keys_or_new_sequences(self):
        self.focus()
        for prefix, suffix, key in (
            (b"\x1b", b"", (1, 3, 0)),
            (b"\x1b[", b"A", (1, 5, 0)),
            (b"\x1b[<0;1;", b"\x1b[<0;1;1M", (2, 0, 0)),
        ):
            self.assertEqual(self.poll(prefix)[0], IDLE)
            self.lib.tidal_focus_invalidate(self.router)
            self.layout()
            self.assertEqual(self.route(suffix)[0], key)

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
