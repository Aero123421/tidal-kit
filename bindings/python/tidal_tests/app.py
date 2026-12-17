"""Native app sessions, asynchronous callbacks and timing."""
import copy
import ctypes
import math
import os
import struct
import sys
import unittest
from concurrent.futures import ThreadPoolExecutor
from unittest.mock import MagicMock, patch

import tidal
from tidal import (
    Action, App, Bezier, FocusEvent, FrameInfo, KeyEvent, Mode, MouseEvent, MousePixel,
    PasteEvent, TestScreen, Tidal, Transition, TransitionSample,
)

from .support import legacy_app_api


class TestApp(unittest.TestCase):
    def test_stop_borrows_handles_only_until_close(self):
        api = MagicMock()
        del api.tidal_app_open_into
        with patch("tidal._app_api", return_value=api):
            with App() as app:
                app.stop()
                api.tidal_app_request_stop.assert_called_once_with(api.tidal_app_open_ex.return_value)
                api.tidal_waker_notify.assert_called_once_with(api.tidal_waker_create.return_value)
            app.stop()
            api.tidal_app_request_stop.assert_called_once()
            api.tidal_waker_notify.assert_called_once()

    def test_cli_signal_mode_is_explicit(self):
        with self.assertRaises(TypeError):
            App(handle_signals="yes")
        app = App(handle_signals="cli")
        self.assertEqual(app._signals is not None, os.name == "posix")
        with legacy_app_api() as bind, patch.object(app, "_install_signals"), patch.object(app, "_watch_signals"):
            with app:
                # Python keeps signal ownership. Do not request native signal handlers.
                bind.return_value.tidal_app_open_ex.assert_called_once_with(0, 0, 0x40, 0)

    def test_interrupt_paste_is_independent_of_signal_handlers(self):
        with self.assertRaises(TypeError):
            App(interrupt_paste=1)
        with legacy_app_api() as bind, App(interrupt_paste=True) as app:
            self.assertIsNone(app._signals)
            bind.return_value.tidal_app_open_ex.assert_called_once_with(0, 0, 0x40, 0)

    def test_focused_input_flag_and_unsupported_open(self):
        import asyncio

        with self.assertRaises(TypeError):
            App(focused_input=1)
        with self.assertRaises(TypeError):
            TestScreen(1, 1, lambda ui: None, lambda e: None, focused_input=1)
        with legacy_app_api() as bind:
            api = bind.return_value
            api.tidal_app_open_ex.return_value = None
            with self.assertRaisesRegex(OSError, "focused_input=True"):
                with App(focused_input=True, controlling_tty=True, interrupt_paste=True):
                    self.fail("Unsupported flag silently ignored")
            api.tidal_app_open_ex.assert_called_once_with(0, 0, 0xC1, 0)
            api.tidal_waker_destroy.assert_called_once()
        with legacy_app_api() as bind:
            bind.return_value.tidal_app_poll.return_value = 0
            asyncio.run(tidal.run_async(lambda stack: tidal.AsyncUI(lambda ui: None, lambda e: None),
                                        focused_input=True, quit_on_ctrl_c=False))
            bind.return_value.tidal_app_open_ex.assert_called_once_with(0, 0, 0x90, 0)

    def test_focused_input_headless_bursts_wakes_and_ctrl_c(self):
        blur, resume = FocusEvent(False), FocusEvent(True)
        seen = []
        with TestScreen(8, 2, lambda ui: None, seen.append, focused_input=True,
                        on_wake=lambda: seen.append("wake")) as screen:
            screen.feed(b"\x1b[O\t\x1b[<0;2;2M\x1b[200~old\x1b[201~")
            screen.send(PasteEvent(b"ignored"))
            screen.send(KeyEvent("enter"))
            screen.wake()
            screen.resize(12, 2)
            screen.feed(b"\x1b[I\x1b[200~new\x1b[201~q")
            self.assertEqual(seen, [blur, "wake", resume, PasteEvent(b"new"), KeyEvent("char", "q")])
            screen.feed(b"\x1b[200~old")
            screen.send(blur)
            screen.send(resume)
            screen.feed(b"\x1b[201~")
            self.assertEqual(seen[-2:], [FocusEvent(False, paste_interrupted=True), resume])
            self.assertEqual(screen.feed(b"\x1b[O\x03"), Action.QUIT)
            self.assertEqual(seen[-1], blur)
        for opt in (True, False):
            seen.clear()
            with TestScreen(8, 2, lambda ui: None, seen.append, focused_input=opt,
                            quit_on_ctrl_c=False) as screen:
                screen.feed(b"\x1b[O\x03\x1b[I\x03")
                ctrl_c = KeyEvent("char", "c", ctrl=True)
                self.assertEqual(seen, [blur, resume, ctrl_c] if opt else [blur, ctrl_c, resume, ctrl_c])

    def test_blur_during_paste_cannot_confirm_an_old_choice(self):
        # A Windows FOCUS_EVENT is a separate record, even inside a VT paste.
        for cls in (tidal.Picker, tidal.MultiPicker):
            with self.subTest(cls=cls), cls(["apple", "berry"]) as picker:
                results = []
                with TestScreen(24, 6, picker.draw, lambda e: results.append(picker.handle(e)),
                                focused_input=True) as screen:
                    screen.snapshot()
                    screen.feed(b"\x1b[200~ber")
                    screen.send(FocusEvent(False))
                    screen.send(FocusEvent(True))
                    before = len(results)
                    screen.feed(b"ry\x1b[201~\r\n")
                    self.assertEqual(len(results), before)
                    self.assertEqual(picker.confirmation, tidal.PickConfirmation.REJECTED)
                    screen.feed(b"\r")
                    self.assertEqual(results[-1], tidal.Choice.REJECTED)
                    self.assertNotIn(tidal.Choice.CHOSEN, results)
                    self.assertEqual(picker.query, "")
                    screen.feed(b"\x1b[B\r")
                    self.assertEqual(results[-1], tidal.Choice.CHOSEN)
                    self.assertEqual(picker.selected, 1)

    def test_paste_crossing_refocus_cannot_submit_the_previous_choice(self):
        # A paste started in the background has no rejection for the picker
        # to act on. Its trailing Enter must be filtered by the input loop.
        for rows in (0, 3):
            with self.subTest(rows=rows), tidal.Picker(["apple", "berry"]) as picker:
                results = []
                with TestScreen(24, 6, picker.draw, lambda e: results.append(picker.handle(e)),
                                focused_input=True, inline_rows=rows) as screen:
                    screen.send(FocusEvent(False))
                    screen.feed(b"\x1b[200~ber")
                    screen.send(FocusEvent(True))
                    results.clear()
                    screen.feed(b"ry\x1b[201~\r\n")
                    self.assertEqual(results, [])
                    self.assertEqual(picker.query, "")
                    screen.feed(b"\r")
                    self.assertEqual(results, [tidal.Choice.CHOSEN])
                    self.assertEqual(picker.selected, 0)

    def test_split_paste_opener_across_focus_records(self):
        opener = b"\x1b[200~"
        blur, resume = FocusEvent(False), FocusEvent(True)
        enter = KeyEvent("enter")
        for cut in range(1, len(opener)):
            for guard in (False, True):
                seen = []
                with self.subTest(cut=cut, guard=guard), TestScreen(
                        8, 2, lambda ui: None, seen.append, focused_input=guard) as screen:
                    screen.feed(opener[:cut])
                    screen.send(blur)
                    screen.send(resume)
                    screen.feed(opener[cut:] + b"old\x1b[201~\r\n")
                    expected = [] if guard else [PasteEvent(b"old"), enter, enter]
                    self.assertEqual(seen, [blur, resume, *expected])
                    seen.clear()

                    screen.send(blur)
                    screen.feed(opener[:cut])
                    screen.send(resume)
                    screen.feed(opener[cut:] + b"old\x1b[201~\x1b[13;5u\r")
                    expected = [] if guard else [PasteEvent(b"old")]
                    self.assertEqual(seen, [blur, resume, *expected, KeyEvent("enter", ctrl=True), enter])
                    seen.clear()

                    # A duplicate focus-in leaves the prefix intact.
                    screen.feed(opener[:cut])
                    screen.send(resume)
                    screen.feed(opener[cut:] + b"ok\x1b[201~\r")
                    self.assertEqual(seen, [resume, PasteEvent(b"ok"), enter])

    def test_an_interrupted_paste_leaves_editors_unchanged_and_allows_a_new_paste(self):
        with self.assertRaises(ValueError):
            FocusEvent(True, paste_interrupted=True)
        for cls, rejected in ((tidal.Field, tidal.FieldResult.REJECTED), (tidal.TextArea, tidal.Edit.REJECTED)):
            with self.subTest(cls=cls), cls("saved") as editor:
                results = []
                with TestScreen(24, 6, editor.draw, lambda e: results.append(editor.handle(e)),
                                focused_input=True) as screen:
                    screen.feed(b"\x1b[200~abc")
                    screen.send(FocusEvent(False))
                    self.assertEqual(results[-1], rejected)
                    screen.send(FocusEvent(True))
                    screen.feed(b"123\x1b[201~")
                    self.assertEqual(editor.text, "saved")
                    self.assertFalse(editor.can_submit)
                    self.assertIsNone(editor.submission())
                    screen.feed(b"\x1b[200~ok\x1b[201~")
                    self.assertIn("ok", editor.text)
                    self.assertNotIn("abc", editor.text)
                    self.assertEqual(editor.submission(), editor.text)

    def test_raw_paste_remains_intact_and_background_paste_is_silent(self):
        for guard in (False, True):
            events = []
            with TestScreen(24, 6, lambda ui: None, events.append, focused_input=guard) as screen:
                if guard:
                    screen.send(FocusEvent(False))
                screen.feed(b"\x1b[200~abc")
                if guard:
                    screen.send(FocusEvent(True))
                screen.send(FocusEvent(False))
                screen.send(FocusEvent(True))
                screen.feed(b"123\x1b[201~")
                self.assertEqual(events, ([FocusEvent(False), FocusEvent(True)] if guard else []) +
                                 [FocusEvent(False), FocusEvent(True)] +
                                 ([] if guard else [PasteEvent(b"abc123")]))

    def test_inline_height_relative_render_and_cursor(self):
        frames = []
        cursor_row = 0

        def draw(ui):
            frames.append((ui.width, ui.height, ui.frame_info()))
            ui.clear()
            ui.text(0, 0, "海")
            ui.set_text_cursor(2, cursor_row)

        with TestScreen(5, 20, draw, lambda e: Action.REDRAW, inline_rows=2) as screen:
            screen.assert_snapshot("海   \n     ")
            self.assertIsNone(screen.cell_at(0, 2))
            self.assertEqual(screen.text_cursor, (2, 0))
            first = screen.render()
            self.assertTrue(first.startswith(b"\r\x1b[0m\x1b[J"))
            self.assertTrue(first.endswith(b"\r\x1b[1A\x1b[2C"))
            self.assertEqual(screen.render(), b"")
            screen.advance(0.5)
            screen.resize(5, 8)
            self.assertEqual(screen.render(), first)
            screen.resize(5, 8)
            self.assertEqual(screen.render(), b"")
            self.assertEqual(frames, [(5, 2, FrameInfo(0, True, False)), (5, 2, FrameInfo(0.5, True, False))])
            screen.resize(5, 1)
            screen.assert_snapshot("海   ")
            screen.resize(4, 20)
            screen.assert_snapshot("海  \n    ")
            screen.render()
            # The requested grid anchor remains observable. Relative output
            # can position the terminal cursor only on the first owned row.
            cursor_row = 1
            screen.send(KeyEvent("down"))
            self.assertEqual(screen.text_cursor, (2, 1))
            self.assertEqual(screen.render(), b"\r")

    def test_inline_resize_retries_failed_draw_until_a_frame_succeeds(self):
        # Physical height only, width only, and a clipped viewport height.
        for size in ((5, 8), (4, 20), (5, 1)):
            for via_wake in (False, True):
                frames = []
                failure = OSError("temporary")

                def draw(ui):
                    frames.append((ui.width, ui.height))
                    ui.clear()
                    ui.request_frame(30)
                    if len(frames) == 2:
                        raise failure
                    ui.text(0, 0, "ok")

                with self.subTest(size=size, via_wake=via_wake), TestScreen(
                        5, 20, draw, lambda e: None, inline_rows=2, on_wake=lambda: Action.REDRAW) as screen:
                    screen.render()
                    with self.assertRaises(OSError) as caught:
                        screen.resize(*size)
                    self.assertIs(caught.exception, failure)
                    self.assertIsNone(screen.requested_fps)
                    if via_wake:
                        screen.wake()
                    screen.resize(*size)
                    current = size[0], min(size[1], 2)
                    self.assertEqual(frames, [(5, 2), current, current])
                    self.assertEqual(screen.requested_fps, 30)
                    self.assertTrue(screen.snapshot().startswith("ok"))
                    self.assertIn(b"ok", screen.render())
                    screen.resize(*size)
                    self.assertEqual(len(frames), 3)
                    self.assertEqual(screen.render(), b"")

    def test_inline_validates_physical_axes_before_clipping(self):
        def ignore(arg):
            pass

        for options in (dict(inline_rows=1, mouse=True), dict(inline_rows=-1), dict(inline_rows=8193),
                        dict(inline_rows=True), dict(mouse=1)):
            with self.assertRaises((TypeError, ValueError)):
                TestScreen(4, 8, ignore, ignore, **options)
        with self.assertRaises(ValueError):
            TestScreen(8192, 8192, ignore, ignore, inline_rows=129)
        with TestScreen(8192, 8192, ignore, ignore, inline_rows=1) as screen:
            self.assertEqual(len(screen.snapshot()), 8192)
            screen.render()
            for w, h in ((0, 5), (8193, 5), (2, 0), (2, 8193), (2, -1), (2, 2.5), (2, True)):
                with self.assertRaises((TypeError, ValueError)):
                    TestScreen(w, h, ignore, ignore, inline_rows=1)
                with self.assertRaises((TypeError, ValueError)):
                    screen.resize(w, h)
            screen.resize(8192, 8192)
            self.assertEqual(screen.render(), b"")

    def test_inline_ignores_mouse_but_keeps_split_key_and_paste_until_quit(self):
        press = b"\x1b[<0;2;1M"
        typed = MouseEvent("left", "press", 1, 0, pixel=MousePixel(8, 0, 8, 16))
        for guard in (False, True):
            seen = []
            with TestScreen(8, 6, lambda ui: None, seen.append, inline_rows=2, focused_input=guard) as screen:
                self.assertIs(screen.send(typed), Action.IGNORE)
                screen.feed(press[:-1])
                screen.resize(8, 4)
                screen.feed(b"M\x1b[<0;2;1m" + press + b"\x1b[<32;2;1M\x1b[<0;2;1m\x1b[<64;2;1M\x1b[")
                screen.feed(b"B\x1b[200~" + press)
                screen.resize(8, 1)
                screen.feed(b"\x1b[201~")
                self.assertEqual(seen, [KeyEvent("down"), PasteEvent(press)])
                self.assertIs(screen.feed(b"\x03x"), Action.QUIT)
                self.assertTrue(screen.done)
                for action in (lambda: screen.feed(b"x"), lambda: screen.send(typed), lambda: screen.resize(8, 2)):
                    with self.assertRaisesRegex(RuntimeError, "quit"):
                        action()
                self.assertEqual(len(seen), 2)
                screen.assert_snapshot(" " * 8)
        for mouse in (False, True):
            seen = []
            with TestScreen(8, 6, lambda ui: None, seen.append, mouse=mouse) as screen:
                screen.send(typed)
                screen.feed(press)
                self.assertEqual(seen, [typed, MouseEvent("left", "press", 1, 0)])
                self.assertTrue(screen.render().startswith(b"\x1b[1;1H"))

    def test_split_mouse_press_across_resize_and_focus_changes(self):
        press, drag, release = b"\x1b[<0;2;1M", b"\x1b[<32;2;1M", b"\x1b[<0;2;1m"
        click = [MouseEvent("left", kind, 1, 0) for kind in ("press", "release")]
        for guard in (True, False):
            for change in ("resize", "blur", "resume"):
                for cut in range(1, len(press)):
                    seen = []
                    with self.subTest(guard=guard, change=change, cut=cut), TestScreen(
                            8, 2, lambda ui: None, seen.append, focused_input=guard) as screen:
                        if change == "resume":
                            screen.send(FocusEvent(False))
                        screen.feed(press[:cut])
                        if change == "resize":
                            screen.resize(6, 2)
                        else:
                            if change == "blur":
                                screen.send(FocusEvent(False))
                            screen.send(FocusEvent(True))
                        seen.clear()
                        screen.feed(press[cut:] + drag + release + b"q" + press + release)
                        self.assertEqual(seen, [KeyEvent("char", "q"), *click])

    def test_focus_still_retires_mouse_on_a_pointer_only_library(self):
        lib = tidal._library(None)
        step = lib.tidal_parser_step

        def legacy_step(state, action, out):
            return 0 if action == 260 else step(state, action, out)

        seen = []
        with patch.object(lib, "tidal_parser_step", legacy_step), TestScreen(
                8, 2, lambda ui: None, seen.append, focused_input=True) as screen:
            screen.feed(b"\x1b[<0;2;1")
            screen.send(FocusEvent(False))
            screen.send(FocusEvent(True))
            screen.feed(b"Mq")
            self.assertEqual(seen, [FocusEvent(False), FocusEvent(True), KeyEvent("char", "q")])

    def test_retiring_pointer_preserves_keys_paste_text_and_existing_release(self):
        decoder = tidal.Decoder()
        with ThreadPoolExecutor(1) as pool, self.assertRaisesRegex(RuntimeError, "creating thread"):
            pool.submit(decoder.retire_pointer).result()
        self.assertEqual(decoder.feed(b"\x1b[<0;2;1M"), [MouseEvent("left", "press", 1, 0)])
        for start, end, expected in (
                (b"\x1b[<32;2;", b"1M", []),
                (b"\x1b[<0;2;", b"1m", [MouseEvent("left", "release", 1, 0)]),
                (b"\x1b[<0;2;", b"1M\x1b[<0;2;1m\r\n", [KeyEvent("enter")] * 2),
                (b"\x1b[", b"B", [KeyEvent("down")]),
                (b"\xe6", b"\xb5\xb7", [KeyEvent("char", "海")]),
                (b"\x1b[20", b"0~abc\x1b[201~", [PasteEvent(b"abc")]),
                (b"\x1b[200~a", b"b\x1b[201~", [PasteEvent(b"ab")])):
            self.assertEqual(decoder.feed(start), [])
            decoder.retire_pointer()
            self.assertEqual(decoder.feed(end), expected)

    def test_focused_input_matches_each_button_and_resets_on_blur(self):
        seen = []
        with TestScreen(8, 2, lambda ui: None, seen.append, focused_input=True) as screen:
            def mouse(button, kind, accept):
                event = MouseEvent(button, kind, 1, 0)
                screen.send(event)
                self.assertEqual(seen, [event] if accept else [])
                seen.clear()

            mouse("left", "release", False)
            mouse("right", "move", False)
            mouse("left", "press", True)
            screen.send(FocusEvent(False))
            seen.clear()
            mouse("middle", "press", False)
            mouse("none", "move", False)
            screen.send(FocusEvent(True))
            seen.clear()
            mouse("none", "move", True)
            mouse("wheel_down", "press", True)
            mouse("left", "move", False)
            mouse("middle", "release", False)
            mouse("right", "press", True)
            mouse("left", "release", False)
            mouse("right", "move", True)
            mouse("middle", "press", True)
            mouse("right", "release", True)
            mouse("right", "release", False)
            mouse("middle", "move", True)
            mouse("left", "press", True)
            mouse("none", "release", True)
            mouse("middle", "release", False)
            mouse("left", "move", False)
            mouse("none", "release", False)
            mouse("middle", "press", True)
            screen.resize(16, 2)
            mouse("middle", "release", True)
            mouse("left", "press", True)
            mouse("none", "move", True)
            mouse("left", "release", False)

    @unittest.skipUnless(sys.platform in ("linux", "darwin"), "Requires a POSIX PTY")
    def test_focused_input_terminal(self):
        import subprocess
        from pathlib import Path

        script = r"""
import fcntl, os, struct, termios
from tidal import Action, App, FocusEvent, KeyEvent, MouseEvent, PasteEvent

master, slave = os.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 4, 20, 0, 0))
os.dup2(slave, 0)
os.dup2(slave, 1)
before = termios.tcgetattr(slave)

def session(quit_on_ctrl_c):
    seen = []
    sent = False
    def draw(ui):
        nonlocal sent
        if not sent:
            sent = True
            os.write(master, b"\x1b[O\t\x1b[<0;2;2M\x1b[200~old\x1b[201~")
    def receive(event):
        seen.append(event)
        if event == FocusEvent(False):
            assert app.notify()
        if event == KeyEvent("char", "q"):
            return Action.QUIT
    def wake():
        seen.append("wake")
        os.write(master, b"\x03")
        if not quit_on_ctrl_c:
            os.write(master, b"\x1b[I\x1b[<32;2;2M\x1b[<0;2;2m\x1b[<0;3;1M\x1b[<0;3;1m"
                             b"\x1b[200~new\x1b[201~q")
    with App(mouse=True, focused_input=True, quit_on_ctrl_c=quit_on_ctrl_c) as app:
        app.run(draw, receive, on_wake=wake)
    assert termios.tcgetattr(slave) == before
    return seen

expected = [FocusEvent(False), "wake"]
assert session(True) == expected
events = session(False)
assert events == expected + [FocusEvent(True), MouseEvent("left", "press", 2, 0),
                             MouseEvent("left", "release", 2, 0), PasteEvent(b"new"),
                             KeyEvent("char", "q")], events
"""
        flag = "-I" if sys.flags.isolated else "-E"
        subprocess.run([sys.executable, flag, "-c", script], cwd=Path(tidal.__file__).parent,
                       check=True, timeout=10)

    def test_native_open_owns_handles_even_on_interrupted_return(self):
        for interrupted in (False, True):
            closed = []

            def open_into(mouse, tick, flags, rows, session, waker):
                self.assertEqual((mouse, tick, flags, rows), (1, 0, 0x101, 0))
                for slot, handle in ((session, 42), (waker, 17)):
                    pointer = ctypes.cast(slot, ctypes.POINTER(ctypes.c_void_p))
                    self.assertIsNone(pointer[0])
                    pointer[0] = handle
                if interrupted:
                    raise KeyboardInterrupt
                return 1

            def close(handle):
                closed.append(handle.value)
                return 1

            with self.subTest(interrupted=interrupted), patch("tidal._app_api") as bind:
                api = bind.return_value
                api.tidal_app_open_into.side_effect = open_into
                api.tidal_app_close.side_effect = close
                api.tidal_waker_destroy.side_effect = close
                app = App(mouse=True, hover=True, controlling_tty=True)
                if interrupted:
                    with self.assertRaises(KeyboardInterrupt), app:
                        self.fail("Interrupted session entered")
                else:
                    with app:
                        self.assertEqual(closed, [])
                self.assertEqual(closed, [42, 17])
                self.assertFalse(app.notify())
                api.tidal_waker_create.assert_not_called()
                api.tidal_app_open_ex.assert_not_called()

    def test_async_callbacks_fail_before_open(self):
        import asyncio

        async def accidental(value):
            pass

        async def source():
            self.fail("Stream must not start before terminal entry")
            yield 1

        def ignore(value):
            pass

        with self.assertRaisesRegex(TypeError, "on_event must be synchronous"):
            TestScreen(4, 1, ignore, accidental)
        with legacy_app_api() as bind:
            for name, factory, updates in (
                    ("factory", accidental, None),
                    ("draw", lambda stack: tidal.AsyncUI(accidental, ignore), None),
                    ("on_event", lambda stack: tidal.AsyncUI(ignore, accidental), None),
                    ("on_update", lambda stack: tidal.AsyncUI(ignore, ignore, accidental), source()),
                    ("on_update", lambda stack: tidal.AsyncUI(ignore, ignore), source()),
                    ("on_tick", lambda stack: tidal.AsyncUI(ignore, ignore, on_tick=accidental), None)):
                with self.subTest(name=name), self.assertRaisesRegex(TypeError, name):
                    asyncio.run(tidal.run_async(factory, updates))
            with self.assertRaisesRegex(ValueError, "handle_signals"):
                asyncio.run(tidal.run_async(ignore, handle_signals=True))
            with self.assertRaisesRegex(TypeError, "async iterable"):
                asyncio.run(tidal.run_async(ignore, [1]))
            with self.assertRaisesRegex(TypeError, "AsyncUI"):
                asyncio.run(tidal.run_async(ignore))
            with self.assertRaisesRegex(RuntimeError, "StopIteration"):
                asyncio.run(tidal.run_async(lambda stack: next(iter(()))))
            bind.assert_not_called()
            with App() as app, self.assertRaisesRegex(TypeError, "draw must be synchronous"):
                app.run(accidental, ignore)

    def test_async_sessions_isolate_context_through_shutdown(self):
        import asyncio
        import threading
        from contextvars import ContextVar

        job = ContextVar("job", default="outside")

        def session(**options):
            # No terminal ownership in this test. Use the real worker and producer.
            notified = threading.Event()

            def run(draw, event, *, on_tick, on_wake):
                self.assertTrue(notified.wait(5))
                on_wake()

            app = MagicMock(_stopped=False)
            app.run.side_effect = run
            app.notify.side_effect = lambda: notified.set() or True
            return app

        async def check(name, fail):
            job.set(name)
            seen = {}

            def build(stack):
                seen["factory"] = job.get()
                job.set(name + "/ui")
                stack.callback(lambda: seen.update(ui_close=job.get()))

                def update(value):
                    seen["update"] = job.get()
                    if fail:
                        raise LookupError("bad update")
                    return Action.QUIT

                return tidal.AsyncUI(lambda ui: None, lambda event: None, update)

            async def readings():
                seen["source"] = job.get()
                job.set(name + "/source")
                try:
                    yield 1
                finally:
                    await asyncio.sleep(0)
                    seen["source_close"] = job.get()

            if fail:
                with self.assertRaisesRegex(LookupError, "bad update"):
                    await tidal.run_async(build, readings())
            else:
                await tidal.run_async(build, readings())
            self.assertEqual(job.get(), name)
            self.assertEqual(seen, {"factory": name, "source": name, "update": name + "/ui",
                                    "ui_close": name + "/ui", "source_close": name + "/source"})

        async def both():
            await asyncio.gather(check("first", False), check("second", True))
            self.assertEqual(job.get(), "outside")

        with patch("tidal.App", side_effect=session):
            asyncio.run(both())

    def test_async_nested_factory_context_on_startup_error(self):
        import asyncio
        from contextvars import ContextVar

        job = ContextVar("job", default="outside")

        def inner(stack):
            self.assertEqual(job.get(), "outer")
            job.set("inner")
            raise LookupError("inner startup")

        def outer(stack):
            self.assertEqual(job.get(), "caller")
            job.set("outer")
            with self.assertRaisesRegex(LookupError, "inner startup"):
                asyncio.run(tidal.run_async(inner))
            self.assertEqual(job.get(), "outer")
            raise LookupError("outer startup")

        async def check():
            job.set("caller")
            with self.assertRaisesRegex(LookupError, "outer startup"):
                await tidal.run_async(outer)
            self.assertEqual(job.get(), "caller")

        asyncio.run(check())

    def test_async_startup_cancel_and_failure(self):
        import asyncio
        import threading

        async def check(fail):
            loop = asyncio.get_running_loop()
            started, release = asyncio.Event(), threading.Event()
            closed = []

            def build(stack):
                with Tidal(8, 1) as source:
                    source.text(0, 0, "Loading")
                    layer = source.capture_layer()

                def after_close():
                    with self.assertRaisesRegex(RuntimeError, "closed"):
                        _ = layer.bounds
                    closed.append(threading.current_thread())

                stack.callback(after_close)
                stack.enter_context(layer)
                loop.call_soon_threadsafe(started.set)
                self.assertTrue(release.wait(5))
                if fail:
                    raise LookupError("startup")
                return tidal.AsyncUI(lambda ui: ui.draw_layer(layer), lambda event: None)

            task = asyncio.create_task(tidal.run_async(build))
            await started.wait()
            task.cancel()
            await asyncio.sleep(0)
            self.assertFalse(task.done())
            release.set()
            with self.assertRaises(LookupError if fail else asyncio.CancelledError):
                await task
            self.assertEqual(len(closed), 1)
            self.assertFalse(closed[0].is_alive())

        with legacy_app_api() as bind:
            for fail in (False, True):
                asyncio.run(check(fail))
            bind.assert_not_called()

    def test_async_update_failure_and_iterator_cleanup(self):
        import asyncio
        import threading
        import traceback

        async def check(cleanup):
            notified = threading.Event()
            reports = []
            asyncio.get_running_loop().set_exception_handler(lambda loop, context: reports.append(context))
            cause = ValueError("original cause")
            primary = LookupError("bad row")
            secondary = OSError("flush failed")

            def update(value):
                raise primary from cause

            def build(stack):
                return tidal.AsyncUI(lambda ui: None, lambda event: None, update)

            async def source():
                try:
                    yield "row"
                finally:
                    await asyncio.sleep(0)
                    if cleanup == "failure":
                        raise secondary
                    if cleanup == "shared":
                        raise primary

            def run(draw, event, *, on_tick, on_wake):
                self.assertTrue(notified.wait(5))
                on_wake()

            with patch("tidal.App") as create:
                app = create.return_value
                app._stopped = False
                app.run.side_effect = run
                app.notify.side_effect = lambda: notified.set() or True
                try:
                    await tidal.run_async(build, source())
                except LookupError as exc:
                    self.assertIs(exc, primary)
                    self.assertIs(exc.__cause__, cause)
                    self.assertIsNot(exc.__context__, secondary)
                    frames = traceback.extract_tb(exc.__traceback__)
                    self.assertIn("update", [frame.name for frame in frames])
                else:
                    self.fail("UI failure was lost")

            notes = getattr(primary, "__notes__", [])
            if cleanup != "failure":
                self.assertFalse(notes)
                self.assertFalse(reports)
            elif sys.version_info >= (3, 11):
                self.assertFalse(reports)
                self.assertEqual(len(notes), 1)
                self.assertIn("in source", notes[0])
                self.assertIn("OSError: flush failed", notes[0])
                self.assertNotIn("GeneratorExit", notes[0])
            else:
                self.assertEqual(len(reports), 1)
                self.assertIs(reports[0]["exception"], secondary)
                self.assertIsNotNone(secondary.__traceback__)

        for cleanup in ("failure", "normal", "shared"):
            with self.subTest(cleanup=cleanup):
                asyncio.run(check(cleanup))

    def test_async_cancelled_cleanup_preserves_source_failure(self):
        import asyncio
        import threading

        async def check(case):
            started = threading.Event()
            failure = ValueError("bad row")
            finished = []

            class Source:
                def __aiter__(self):
                    return self

                async def __anext__(self):
                    if case == "cause":
                        raise asyncio.CancelledError from failure
                    if case == "plain":
                        raise asyncio.CancelledError
                    raise failure

                async def aclose(self):
                    finished.append(True)
                    if case == "child":
                        child = asyncio.create_task(asyncio.sleep(1))
                        child.cancel()
                        await child

            async def rows():
                try:
                    raise failure
                finally:
                    started.set()
                    try:
                        await asyncio.Event().wait()
                    finally:
                        finished.append(True)
                yield 1

            def build(stack):
                return tidal.AsyncUI(lambda ui: None, lambda event: None, lambda value: None)

            with patch("tidal.App") as create:
                app = create.return_value
                app._stopped = False
                app.stop.side_effect = started.set
                app.run.side_effect = lambda *a, **kw: self.assertTrue(started.wait(5))
                source = rows() if case == "finally" else Source()
                if case == "plain":
                    with self.assertRaises(asyncio.CancelledError):
                        await tidal.run_async(build, source)
                else:
                    with self.assertRaises(ValueError) as caught:
                        await tidal.run_async(build, source)
                    self.assertIs(caught.exception, failure)
                    self.assertIsNone(failure.__context__)
                self.assertEqual(finished, [True])

        for case in ("child", "cause", "plain", "finally"):
            with self.subTest(case=case):
                asyncio.run(check(case))

    def test_external_cancel_during_source_retry(self):
        import asyncio
        import threading

        async def check():
            retrying = asyncio.Event()
            stopped = threading.Event()
            finished = []

            async def rows():
                try:
                    raise OSError("temporary")
                except OSError:
                    retrying.set()
                    try:
                        await asyncio.Event().wait()
                    finally:
                        finished.append(True)
                yield 1

            def build(stack):
                return tidal.AsyncUI(lambda ui: None, lambda event: None, lambda value: None)

            with patch("tidal.App") as create:
                app = create.return_value
                app._stopped = False
                app.run.side_effect = lambda *a, **kw: self.assertTrue(stopped.wait(5))
                app.stop.side_effect = stopped.set
                task = asyncio.create_task(tidal.run_async(build, rows()))
                await asyncio.wait_for(retrying.wait(), 5)
                task.cancel()
                with self.assertRaises(asyncio.CancelledError):
                    await task
                self.assertEqual(finished, [True])

        asyncio.run(check())

    def test_async_exit_during_iterator_close(self):
        import asyncio
        import threading

        async def check(cancel, failure):
            closing, release, stopping = asyncio.Event(), asyncio.Event(), asyncio.Event()
            quit_ui = threading.Event()
            closed = []

            class Source:
                def __aiter__(self):
                    return self

                async def __anext__(self):
                    if failure == "source":
                        raise LookupError("source")
                    raise StopAsyncIteration

                async def aclose(self):
                    closing.set()
                    await release.wait()
                    closed.append(True)
                    if failure == "close":
                        raise LookupError("close")

            def stop():
                quit_ui.set()
                stopping.set()

            def build(stack):
                return tidal.AsyncUI(lambda ui: None, lambda event: None, lambda value: None)

            with patch("tidal.App") as create:
                app = create.return_value
                app._signals, app._stopped = None, False
                app.run.side_effect = lambda *args, **kwargs: self.assertTrue(quit_ui.wait(5))
                app.stop.side_effect = stop
                task = asyncio.create_task(tidal.run_async(build, Source()))
                await asyncio.wait_for(closing.wait(), 5)
                if cancel:
                    task.cancel()
                else:
                    quit_ui.set()
                await asyncio.wait_for(stopping.wait(), 5)
                if cancel:
                    task.cancel()  # even a second cancellation must join the cleanup
                release.set()
                if failure:
                    with self.assertRaisesRegex(LookupError, failure):
                        await task
                elif cancel:
                    with self.assertRaises(asyncio.CancelledError):
                        await task
                else:
                    await task
                self.assertEqual(closed, [True])

        for cancel in (True, False):
            for failure in (None, "source", "close"):
                with self.subTest(cancel=cancel, failure=failure):
                    asyncio.run(check(cancel, failure))

    def test_ctrl_c_input(self):
        ctrl_c = KeyEvent("char", "c", ctrl=True)
        seen = []

        def receive(event):
            seen.append(event)
            return Action.REDRAW

        def draw(ui):
            ui.text(0, 0, str(len(seen)))

        for quit_on_ctrl_c in (True, False):
            seen.clear()
            with TestScreen(1, 1, draw, receive, quit_on_ctrl_c=quit_on_ctrl_c) as screen:
                self.assertEqual(screen.feed(b"\x1b[200~\x03\x1b[201~"), Action.REDRAW)
                self.assertEqual(seen, [PasteEvent(b"\x03")])
                if quit_on_ctrl_c:
                    self.assertEqual(screen.feed(b"\x03"), Action.QUIT)
                    self.assertTrue(screen.done)
                    screen.assert_snapshot("1")
                    self.assertEqual(len(seen), 1)
                else:
                    self.assertEqual(screen.feed(b"\x03"), Action.REDRAW)
                    self.assertEqual(screen.send(ctrl_c), Action.REDRAW)
                    self.assertFalse(screen.done)
                    screen.assert_snapshot("3")
                    self.assertEqual(seen[1:], [ctrl_c, ctrl_c])
        with self.assertRaises(TypeError):
            TestScreen(1, 1, draw, receive, quit_on_ctrl_c=0)
        with self.assertRaises(TypeError):
            App(quit_on_ctrl_c=0)
        with legacy_app_api() as bind:
            with App(mouse=True, hover=True, controlling_tty=True, quit_on_ctrl_c=False):
                bind.return_value.tidal_app_open_ex.assert_called_once_with(1, 0, 0x111, 0)

    @unittest.skipUnless(sys.platform in ("linux", "darwin"), "Requires a POSIX PTY")
    def test_terminal_focus_out_never_edits_or_prints(self) -> None:
        import subprocess
        from pathlib import Path

        script = r"""
import fcntl, os, struct, termios, threading, tidal
if hasattr(tidal, "__path__"):
    from tidal.examples.snippets import Composer
else:
    from snippets import Composer
from tidal import App, Focus, Picker, TextArea

master, slave = os.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 8, 64, 0, 0))
os.dup2(slave, 0)
os.dup2(slave, 1)
before = termios.tcgetattr(slave)

# Act like a terminal throughout presentation and restoration. The macOS
# PTY output queue can fill before the editor finishes drawing a frame.
def drain_output():
    while os.read(master, 65536):
        pass

# The isolated child owns both PTY endpoints for its entire lifetime.
threading.Thread(target=drain_output, daemon=True).start()
phase = 0
def draw(ui):
    global phase
    editor.draw(ui)
    if phase == 0:
        phase = 1
        os.write(master, b"\x1b[O\t\x1b[200~old\x1b[201~\t\t\r\x13\x1b[I")
    elif phase == 1 and editor.window_focused:
        phase = 2
        os.write(master, b"\t\x1b[200~new\x1b[201~\x13")

with Picker(["one"]) as picker, TextArea("notes") as draft, Focus(6) as focus:
    editor = Composer(picker, draft, focus)
    with App(mode="mono") as app:
        app.run(draw, editor.on_event)
    assert phase == 2 and editor.saved and draft.text == "notesnew", (phase, editor.saved, draft.text)
assert termios.tcgetattr(slave) == before
"""
        flag = "-I" if sys.flags.isolated else "-E"
        subprocess.run([sys.executable, flag, "-c", script], cwd=Path(tidal.__file__).parent,
                       check=True, timeout=10)

    @unittest.skipUnless(sys.platform in ("linux", "darwin"), "Requires a POSIX PTY")
    def test_ctrl_c_terminal(self):
        import subprocess
        from pathlib import Path

        # Give the child its own tiny terminal. Send bytes only after raw mode is active.
        script = r"""
import asyncio, fcntl, os, struct, termios, time
from tidal import Action, App, KeyEvent, PasteEvent
master, slave = os.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 3, 12, 0, 0))
os.dup2(slave, 0)
os.dup2(slave, 1)
before = termios.tcgetattr(slave)
def session(**options):
    seen = []
    def draw(ui):
        quit_key = b"" if options.get("quit_on_ctrl_c", True) else b"q"
        os.write(master, b"\x1b[200~\x03\x1b[201~\x03" + quit_key)
    def receive(event):
        seen.append(event)
        if event == KeyEvent("char", "q"):
            return Action.QUIT
    with App(**options) as app:
        app.run(draw, receive)
    assert termios.tcgetattr(slave) == before
    return seen
paste = PasteEvent(b"\x03")
assert session() == [paste]
assert session(handle_signals="cli") == [paste]
assert asyncio.run(asyncio.to_thread(session, quit_on_ctrl_c=False)) == [
    paste, KeyEvent("char", "c", ctrl=True), KeyEvent("char", "q")]

def stalled(mode):
    seen = []
    sent = False
    def draw(ui):
        os.write(master, b"\x1b[200~partial")
    def tick():
        nonlocal sent
        if not sent and app._events.paste == b"partial":
            # Start the silence interval only once the partial paste arrived.
            time.sleep(0.6)
            os.write(master, b"\x03")
            sent = True
        elif app._events.paste == b"partial\x03":
            os.write(master, b"\x1b[201~")
    def receive(event):
        seen.append(event)
        return Action.QUIT
    with App(tick_ms=10, handle_signals=mode, quit_on_ctrl_c=False) as app:
        app.run(draw, receive, on_tick=tick)
    assert sent and app.termination_signal is None and not app._events.paste
    assert termios.tcgetattr(slave) == before
    return seen
assert stalled("cli") == []
assert stalled(True) == [PasteEvent(b"partial\x03")]

import signal
from tidal import AsyncUI, run_async

async def worker():
    signals = signal.SIGTERM, signal.SIGHUP, signal.SIGWINCH
    handlers = list(map(signal.getsignal, signals))
    seen = []
    closed = []
    def build(stack):
        stack.callback(closed.append, True)
        def draw(ui):
            os.write(master, b"\x1b[200~\x03\x1b[201~\x1b[200~partial")
        return AsyncUI(draw, seen.append, on_update=lambda item: None)
    async def updates():
        await asyncio.sleep(0.7)
        assert list(map(signal.getsignal, signals)) == handlers
        os.write(master, b"\x03")
        yield None
    await asyncio.wait_for(run_async(build, updates(), interrupt_paste=True,
                                     quit_on_ctrl_c=False), 3)
    assert closed == [True] and seen == [paste]
    assert termios.tcgetattr(slave) == before
    assert list(map(signal.getsignal, signals)) == handlers

asyncio.run(worker())
"""
        flag = "-I" if sys.flags.isolated else "-E"
        subprocess.run([sys.executable, flag, "-c", script], cwd=Path(tidal.__file__).parent,
                       check=True, timeout=10)

    def test_worker_wake_and_shutdown(self):
        seen = []

        def opening(*args):
            # The waker exists, but session setup could still fail.
            self.assertFalse(pool.submit(app.notify).result(timeout=2))
            return 1

        def poll(session, redraw, words, waker, timeout):
            seen.append(redraw)
            return 4  # TIDAL_WAKE

        def closing(session):
            # Another producer may still be finishing when the terminal closes.
            self.assertFalse(pool.submit(app.notify).result(timeout=2))
            pool.submit(app.stop).result(timeout=2)
            return 1

        with ThreadPoolExecutor(1) as pool, legacy_app_api() as bind:
            api = bind.return_value
            api.tidal_app_open_ex.side_effect = opening
            api.tidal_app_poll.side_effect = poll
            api.tidal_app_close.side_effect = closing
            app = App()
            self.assertFalse(app.notify())
            with app:
                self.assertTrue(pool.submit(app.notify).result(timeout=2))
                with self.assertRaises(TypeError):
                    app.run(lambda ui: None, lambda e: None, on_wake=True)

                def wake():
                    if len(seen) == 1:
                        self.assertTrue(app.notify())
                        return Action.REDRAW
                    return Action.QUIT

                app.run(lambda ui: None, lambda e: None, on_wake=wake)
                self.assertEqual(seen, [0, 1])
                self.assertFalse(app.notify())
            self.assertFalse(app.notify())
            app.stop()
            self.assertEqual(api.tidal_waker_notify.call_count, 2)
            api.tidal_waker_destroy.assert_called_once_with(api.tidal_waker_create.return_value)
            with self.assertRaisesRegex(RuntimeError, "cannot be reused"):
                with app:
                    self.fail("App was reused")

    def test_worker_wake_validation_and_stop(self):
        with legacy_app_api() as bind:
            api = bind.return_value
            api.tidal_app_poll.return_value = 4
            with App() as app:
                api.tidal_waker_notify.return_value = 0
                with self.assertRaises(OSError):
                    app.notify()
                api.tidal_waker_notify.return_value = 1
                self.assertTrue(app.notify())
                with self.assertRaisesRegex(RuntimeError, "on_wake"):
                    app.run(lambda ui: None, lambda e: None)
            with App() as app:
                app.stop()
                self.assertFalse(app.notify())
                app.run(lambda ui: self.fail(), lambda e: self.fail(), on_wake=self.fail)
            with App() as app:
                with self.assertRaisesRegex(TypeError, "Action"):
                    app.run(lambda ui: None, lambda e: None, on_wake=lambda: True)

    def test_headless_wake_while_unfocused(self):
        pending, display = [], []

        def wake():
            if pending:
                display.append(pending.pop())
                return Action.QUIT if display[-1] == "stop" else Action.REDRAW

        def draw(ui):
            ui.text(0, 0, display[-1] if display else "idle")

        with TestScreen(4, 1, draw, lambda e: None, on_wake=wake) as screen:
            screen.send(FocusEvent(False))
            self.assertEqual(screen.wake(), Action.IGNORE)
            pending.append("done")
            self.assertEqual(screen.wake(), Action.REDRAW)
            screen.assert_snapshot("done")
            pending.append("stop")
            self.assertEqual(screen.wake(), Action.QUIT)
            self.assertTrue(screen.done)
            screen.assert_snapshot("done")
            with self.assertRaises(RuntimeError):
                screen.wake()
        with TestScreen(4, 1, draw, lambda e: None) as screen:
            with self.assertRaisesRegex(RuntimeError, "on_wake"):
                screen.wake()
        with self.assertRaisesRegex(TypeError, "on_wake"):
            TestScreen(4, 1, draw, lambda e: None, on_wake=1)

    def test_borrowed_screen_checks_match(self):
        def poll(session, redraw, words, waker, timeout):
            struct.pack_into("<6I", words, 0, 4, 1, 0, 0, 0, 0)
            return 3

        def resize_twice(ui):
            ui.resize(2, 1)
            ui.resize(4, 1)

        for draw in (resize_twice, lambda ui: ui.close()):
            with self.assertRaisesRegex(RuntimeError, "borrowed screen"):
                TestScreen(4, 1, draw, lambda e: None)
            with legacy_app_api() as bind:
                api = bind.return_value
                api.tidal_app_poll.side_effect = poll
                with self.assertRaisesRegex(RuntimeError, "borrowed screen"):
                    with App() as app:
                        app.run(draw, lambda e: None)
                api.tidal_app_present.assert_not_called()
                api.tidal_app_close.assert_called_once()

    def test_callback_error_survives_teardown_failure(self):
        def fail():
            raise LookupError("source failed")

        with legacy_app_api() as bind:
            api = bind.return_value
            api.tidal_app_poll.return_value = 4
            api.tidal_app_close.return_value = 0
            with self.assertRaisesRegex(LookupError, "source failed") as caught:
                with App() as app:
                    app.run(lambda ui: None, lambda e: None, on_wake=fail)
            error = caught.exception
            self.assertIn("restore the terminal", str(getattr(error, "__notes__", error.__cause__)))
            api.tidal_waker_destroy.assert_called_once()
            with self.assertRaisesRegex(OSError, "restore the terminal"):
                with App():
                    pass

    def test_options_and_mode(self):
        for kwargs in (dict(mouse=1), dict(inline_rows=1, mouse=True), dict(tick_ms=-1),
                       dict(controlling_tty=1), dict(inline_rows=8193), dict(tick_ms=2**32),
                       dict(max_paste_bytes=1048577), dict(images="invalid"), dict(images=True),
                       dict(images="kitty", inline_rows=1), dict(images="kitty", controlling_tty=True),
                       dict(images="sixel", inline_rows=1), dict(images="sixel", controlling_tty=True)):
            with self.assertRaises((TypeError, ValueError)):
                App(**kwargs)
        with patch.dict("os.environ", TERM="xterm-256Color", NO_COLOR="", COLORTERM="", WT_SESSION=""):
            self.assertEqual(Mode.detect(), Mode.INDEXED)
            with patch.dict("os.environ", WT_SESSION="1"):
                self.assertEqual(Mode.detect(), Mode.RGB)
            with patch.dict("os.environ", COLORTERM="TrueColor"):
                self.assertEqual(Mode.detect(), Mode.RGB)
                with patch.dict("os.environ", TERM="DUMB"):
                    self.assertEqual(Mode.detect(), Mode.MONO)
                with patch.dict("os.environ", NO_COLOR="1"):
                    self.assertEqual(Mode.detect(), Mode.MONO)
        with self.assertRaises(RuntimeError):
            App().run(lambda ui: None, lambda e: None)
        with self.assertRaises(TypeError):
            copy.copy(App())

    def test_windows_attached_console(self):
        # Test the Windows option path without claiming the runner’s console.
        with legacy_app_api() as bind:
            api = bind.return_value
            api.tidal_app_poll.return_value = 0
            with patch.object(tidal.sys, "platform", "win32"):
                with self.assertRaisesRegex(ValueError, "Inline"):
                    App(controlling_tty=True, inline_rows=1)
                app = App(mouse=True, controlling_tty=True)
            with app:
                app.run(lambda ui: None, lambda e: None)
            api.tidal_app_open_ex.assert_called_once_with(1, 0, 1, 0)
            api.tidal_app_close.assert_called_once()

    def test_pointer_flags_and_legacy_fallback(self):
        for invalid in (dict(hover=True), dict(mouse_pixels="auto"), dict(mouse=True, hover=1),
                        dict(mouse=True, mouse_pixels="zero"), dict(mouse=True, mouse_pixels=True)):
            with self.assertRaises((ValueError, TypeError)):
                App(**invalid)
        for mode, flag in (("off", 0), ("auto", 0x200), ("zero_based", 0x400), ("one_based", 0x800)):
            with legacy_app_api() as bind:
                api = bind.return_value
                with App(mouse=True, hover=True, controlling_tty=True, mouse_pixels=mode):
                    api.tidal_app_open_ex.assert_called_once_with(1, 0, 0x101 | flag, 0)
        with legacy_app_api() as bind:
            api = bind.return_value
            del api.tidal_app_mouse_pixels
            with App(mouse=True, mouse_pixels="auto"):
                api.tidal_app_open_ex.assert_called_once_with(1, 0, 0, 0)
            with self.assertRaisesRegex(NotImplementedError, "hover"):
                with App(mouse=True, hover=True):
                    self.fail("Expected an unsupported hover error")
            api.tidal_app_close.assert_called_once()

    def test_mouse_pixel_coordinates(self):
        # The original seven positional arguments still work.
        ordinary = MouseEvent("left", "press", 2, 3, True, False, True)
        self.assertIsNone(ordinary.pixel)
        self.assertEqual(ordinary.position, (2.5, 3.5))
        hover = MouseEvent("none", "move", 2, 3, pixel=MousePixel(19, 53, 8, 16))
        self.assertEqual(hover.position, (2.4375, 3.34375))
        with self.assertRaises(AttributeError):
            hover.pixel.x = 100
        for values in ((-1, 1, 8, 16), (2, 1, 0, 8), (2, 1, True, 8)):
            with self.assertRaises((ValueError, TypeError)):
                MousePixel(*values)
        with self.assertRaises(ValueError):
            MouseEvent("none", "move", 0, 0, pixel=hover.pixel)
        seen = []
        with TestScreen(4, 4, lambda ui: None, seen.append) as screen:
            screen.send(hover)
            screen.feed(b"\x1b[<35;3;4M")
        self.assertEqual(seen, [hover, MouseEvent("none", "move", 2, 3)])

    def test_screen_rejects_out_of_range_pixel_metadata_before_dispatch(self):
        seen = []
        with TestScreen(4, 4, lambda ui: None, seen.append) as scene:
            for pixel in (MousePixel(65536, 0, 8, 16), MousePixel(0, 65536, 8, 16),
                          MousePixel(0, 0, 65536, 16), MousePixel(0, 0, 8, 65536)):
                event = MouseEvent("none", "move", pixel.x // pixel.cell_w,
                                   pixel.y // pixel.cell_h, pixel=pixel)
                with self.assertRaisesRegex(ValueError, "16 bits"):
                    scene.send(event)
            maximum = MouseEvent("none", "move", 1, 1, pixel=MousePixel(65535, 65535, 65535, 65535))
            scene.send(maximum)
        self.assertEqual(seen, [maximum])

    def test_pixel_metadata_lifetime(self):
        # Alternate two pixel reports, a key and a cell-only release. The
        # native getter leaves its out buffer untouched on the last event.
        reports = iter([(2, 3, 2, 0, 2, 3), (1, 0, ord("a"), 0, 0, 0),
                        (2, 0, 0, 4, 0, 0), (2, 0, 1, 0, 65535, 65535)])
        positions = iter([(19, 53, 8, 16), (0, 0, 8, 16), None])

        def poll(app, redraw, words, waker, timeout):
            report = next(reports, None)
            if report is None:
                return 0
            struct.pack_into("<6I", words, 0, *report)
            return 1

        def read(app, out):
            position = next(positions)
            if position is None:
                return 0
            struct.pack_into("<4I", out, 0, *position)
            return 1

        seen = []
        with legacy_app_api() as bind:
            api = bind.return_value
            api.tidal_app_poll.side_effect = poll
            api.tidal_app_mouse_pixels.side_effect = read
            with App(mouse=True, hover=True, mouse_pixels="auto") as app:
                app.run(lambda ui: None, seen.append)
            self.assertEqual(api.tidal_app_mouse_pixels.call_count, 3)
        self.assertEqual(seen, [MouseEvent("none", "move", 2, 3, pixel=MousePixel(19, 53, 8, 16)),
                                KeyEvent("char", "a"),
                                MouseEvent("left", "press", 0, 0, shift=True, pixel=MousePixel(0, 0, 8, 16)),
                                MouseEvent("left", "release", 65535, 65535)])

    def test_session_contract(self):
        # Test callbacks without taking ownership of the test process's TTY.
        with legacy_app_api() as bind:
            api = bind.return_value
            api.tidal_app_poll.return_value = 2  # tick
            with App(tick_ms=1) as app:
                with self.assertRaises(TypeError):
                    app.run(lambda ui: None, lambda e: None)
                with ThreadPoolExecutor(1) as pool:
                    with self.assertRaises(RuntimeError):
                        pool.submit(app.run, lambda ui: None, lambda e: None,
                                    on_tick=lambda: Action.QUIT).result()
                with self.assertRaises(TypeError):
                    app.run(lambda ui: None, lambda e: None, on_tick=lambda: True)
                with self.assertRaises(RuntimeError):
                    app.run(lambda ui: None, lambda e: None, on_tick=lambda: Action.QUIT)
            api.tidal_app_close.assert_called_once()
            api.tidal_waker_destroy.assert_called_once()
            api.tidal_app_present.assert_not_called()

    def test_legacy_draw_without_motion(self):
        def draw(ui):
            self.assertIsNone(ui.frame_info())
            with self.assertRaises(NotImplementedError):
                ui.request_frame()
            app.stop()

        def poll(session, redraw, words, waker, timeout):
            words[0], words[1] = 20, 4
            return 3

        with legacy_app_api() as bind:
            api = bind.return_value
            del api.tidal_app_prepare_frame
            api.tidal_app_poll.side_effect = poll
            with App(images="auto") as app:
                app.run(draw, lambda e: None)
            api.tidal_app_images.assert_called_once()

    def test_legacy_image_protocol(self):
        with legacy_app_api() as bind:
            api = bind.return_value
            del api.tidal_app_prepare_frame, api.tidal_app_images
            api.tidal_app_poll.return_value = 0
            with App(images="auto") as app:
                app.run(lambda ui: None, lambda e: None)
            for protocol in ("kitty", "sixel"):
                with self.assertRaisesRegex(RuntimeError, protocol.title()):
                    with App(images=protocol):
                        self.fail("Expected an unsupported protocol error")
            api.tidal_app_open_ex.assert_called_once()
            api.tidal_app_close.assert_called_once()

    def test_older_frame_api_rejects_sixel_and_restores_session(self):
        def poll(session, redraw, words, waker, timeout):
            words[0], words[1] = 20, 8
            return 3

        with legacy_app_api() as bind:
            api = bind.return_value
            api.tidal_app_poll.side_effect = poll
            api.tidal_app_prepare_frame.return_value = 0
            with self.assertRaisesRegex(OSError, "Rebuild Tidal with Sixel"):
                with App(images="sixel") as app:
                    app.run(lambda ui: self.fail("Frame was rejected"), lambda e: None)
            self.assertEqual(api.tidal_app_prepare_frame.call_args.args[-1], 3)
            api.tidal_app_present.assert_not_called()
            api.tidal_app_close.assert_called_once()

    def test_sixel_cell_validation_and_legacy_library(self):
        for protocol in ("auto", "cells", "kitty"):
            with self.assertRaisesRegex(ValueError, "requires images='sixel'"):
                App(images=protocol, sixel_cell=(8, 16))
        for size in ((0, 1), (1, -1), (257, 8), (8, 257)):
            with self.assertRaises(ValueError):
                App(images="sixel", sixel_cell=size)
        for size in ((False, 12), (8, 1.5), (7,), (8, 16, 32), "8x16"):
            with self.assertRaises(TypeError):
                App(images="sixel", sixel_cell=size)
        with legacy_app_api() as bind:
            api = bind.return_value
            del api.tidal_app_prepare_sixel_frame
            with self.assertRaisesRegex(RuntimeError, "Rebuild Tidal for Sixel"):
                with App(images="sixel", sixel_cell=(1, 256)):
                    self.fail("Expected a missing feature error")
            api.tidal_app_open_ex.assert_not_called()
            with App(images="sixel"):
                pass
            api.tidal_app_open_ex.assert_called_once()

    @unittest.skipUnless(sys.platform in ("linux", "darwin"), "Requires a POSIX PTY")
    def test_sixel_only_on_request_with_exact_grid(self):
        import subprocess
        from pathlib import Path

        script = r"""
import asyncio, fcntl, os, re, select, struct, termios
from tidal import Action, App, AsyncUI, run_async
master, slave = os.openpty()
os.dup2(slave, 0)
os.dup2(slave, 1)
before = termios.tcgetattr(slave)
def frame(images="sixel", mode="rgb", pixels=(160, 96), cell=None, asynchronous=False):
    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 8, 20, *pixels))
    targets = []
    def draw(ui):
        targets.append(ui.measure_image(1, 1, 18, 6))
        ui.draw_rgb(b"\x00\x90\xff", 1, 1, 1, 1, 18, 6, fit="stretch")
        os.write(master, b"q")
    options = dict(images=images, mode=mode, sixel_cell=cell)
    if asynchronous:
        asyncio.run(run_async(lambda stack: AsyncUI(draw, lambda event: Action.QUIT), **options))
    else:
        with App(**options) as app:
            app.run(draw, lambda event: Action.QUIT)
    assert termios.tcgetattr(slave) == before
    raw = bytearray()
    while select.select([master], [], [], 0)[0]:
        raw.extend(os.read(master, 65536))
    assert b"\x1b[?1049l" in raw
    sent = re.search(rb'\x1bP[0-9;]*q"1;1;(\d+);(\d+)', raw)
    if images == "sixel":
        target = targets[-1]
        assert target.kind == ("measured" if sent else "cells"), target
        if sent:
            assert tuple(map(int, sent.groups())) == (target.width, target.height)
            if cell:
                assert (target.width, target.height) == (18 * cell[0], 6 * cell[1])
    return sent is not None

assert frame()
assert frame(pixels=(160, 48))  # Exactly six pixels remain below the pane.
assert frame(pixels=(0, 0), cell=(12, 24))
assert frame(pixels=(161, 96), cell=(12, 24), asynchronous=True)
assert frame(cell=(7, 13))  # Explicit dimensions win even over an integral measurement.
assert not frame(cell=(8, 5))
assert not frame(images="auto")
assert not frame(mode="mono")
# No pixel grid, fractional cells, too little bottom clearance, oversized
# cells, too wide a pane, and too many total pixels respectively.
for size in [(0, 0), (161, 96), (160, 40), (160, 8*257), (20*256, 96), (20*128, 8*128)]:
    assert not frame(pixels=size), size

# A single cell fits in the pane budget. The full terminal must also fit
# in the native pixel extent, even when the cell size is explicit.
for cols, expected in ((255, "measured"), (256, "cells")):
    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 2, cols, 0, 0))
    def inspect(ui):
        assert ui.frame_info() is not None
        assert ui.measure_image(0, 0, 1, 1).kind == expected
        app.stop()
    with App(images="sixel", mode="rgb", sixel_cell=(256, 12)) as app:
        app.run(inspect, lambda event: Action.QUIT)
    assert termios.tcgetattr(slave) == before
"""
        flag = "-I" if sys.flags.isolated else "-E"
        subprocess.run([sys.executable, flag, "-c", script], cwd=Path(tidal.__file__).parent,
                       env=dict(os.environ, TERM="xterm-256color", NO_COLOR=""), check=True, timeout=10)

    def test_stop_discards_draw(self):
        def request(app, redraw, words, waker, timeout):
            words[0], words[1] = 20, 4
            return 3  # draw

        def draw(ui):
            self.assertEqual((ui.width, ui.height), (20, 4))
            app.stop()

        with legacy_app_api() as bind:
            api = bind.return_value
            api.tidal_app_poll.side_effect = request
            with App() as app:
                with self.assertRaises(ValueError):
                    app.run(draw, lambda e: None, on_tick=lambda: Action.QUIT)
                app.run(draw, lambda e: None)
            api.tidal_app_prepare_frame.assert_called_once()
            api.tidal_app_images.assert_not_called()
            api.tidal_waker_notify.assert_called_once()
            api.tidal_app_present.assert_not_called()


class TestMotion(unittest.TestCase):
    def test_timing_curves(self):
        self.assertEqual(Bezier.LINEAR.at(0.37), 0.37)
        self.assertAlmostEqual(Bezier.EASE.at(0.5), 0.802403387584857, places=13)
        self.assertAlmostEqual(Bezier.EASE_IN_OUT.at(0.5), 0.5)
        self.assertAlmostEqual(Bezier.EASE_IN.at(0.3), 1 - Bezier.EASE_OUT.at(0.7))
        curve = Bezier(0, 2, 1, 2)
        self.assertGreater(curve.at(0.5), 1)
        self.assertEqual((curve.at(-1), curve.at(2)), (0, 1))
        for x, y in [(1.1, 0), (-1, 1), (0, -65537), (1, math.nan), (math.inf, 0)]:
            with self.assertRaises(ValueError):
                Bezier(x, y, 0, 1)
        with self.assertRaises(ValueError):
            curve.at(math.inf)

    def test_retarget_and_settle(self):
        x = Transition(0)
        self.assertEqual(x.sample(0), TransitionSample(0, False))
        x.retarget(10, 100, 2, Bezier.LINEAR)
        self.assertEqual(x.sample(11), TransitionSample(50, True))
        x.retarget(11, 100, 2, Bezier.LINEAR)
        self.assertEqual(x.sample(11.5), TransitionSample(75, True))
        x.retarget(11.5, -25, 2, Bezier.LINEAR)
        self.assertEqual(x.sample(11.5), TransitionSample(75, True))
        self.assertEqual(x.sample(12.5), TransitionSample(25, True))
        self.assertEqual(x.sample(13.5), TransitionSample(-25, False))
        self.assertEqual(x.sample(12), TransitionSample(-25, False))
        x.retarget(14, 10, 3)
        self.assertEqual(x.sample(15, reduced_motion=True), TransitionSample(10, False))
        self.assertEqual(x.sample(15), TransitionSample(10, False))
        x.retarget(16, 200, 0)
        self.assertEqual(x.sample(16), TransitionSample(200, False))

    def test_transition_validation(self):
        with self.assertRaises(ValueError):
            Transition(1e101)
        x = Transition(0)
        x.retarget(0, 10, 1, Bezier.LINEAR)
        for args in [(-1, 5, 0), (0, math.nan, 0), (0, 0, -1), (0, 0, math.inf)]:
            with self.assertRaises(ValueError):
                x.retarget(*args)
        with self.assertRaises(TypeError):
            x.retarget(0, 1, 1, (0, 0, 1, 1))
        with self.assertRaises(ValueError):
            x.sample(math.nan, True)
        with self.assertRaises(TypeError):
            x.sample(0, 1)
        with self.assertRaises(TypeError):
            copy.copy(x)
        with ThreadPoolExecutor(1) as pool, self.assertRaises(RuntimeError):
            pool.submit(x.sample, 1).result()
        self.assertEqual(x.sample(0.5), TransitionSample(5, True))

    def test_max_redraw_fps_forwarding(self):
        import asyncio

        for cap, err in ((-1, ValueError), (241, ValueError), (True, TypeError), (1.5, TypeError)):
            with self.assertRaises(err):
                App(max_redraw_fps=cap)
            with self.assertRaises(err):
                TestScreen(1, 1, lambda ui: None, lambda e: None, max_redraw_fps=cap)
        with legacy_app_api() as bind:
            bind.return_value.tidal_app_poll.return_value = 0
            asyncio.run(tidal.run_async(lambda stack: tidal.AsyncUI(lambda ui: None, lambda e: None),
                                        max_redraw_fps=30, quit_on_ctrl_c=False))
            bind.return_value.tidal_app_open_ex.assert_called_once_with(0, 0, (30 << 16) | 0x10, 0)

    def test_redraw_limit_delivers_input_and_paints_latest_state_once(self):
        frames, events = [], []

        def draw(ui):
            frames.append(len(events))
            ui.text(0, 0, str(len(events)))

        def changed(event):
            events.append(event)
            return Action.REDRAW

        with TestScreen(6, 1, draw, changed, max_redraw_fps=60,
                        on_wake=lambda: changed("wake"), on_tick=lambda: changed("tick")) as screen:
            for key in b"abc":
                self.assertIs(screen.feed(bytes([key])), Action.REDRAW)
            screen.wake()
            screen.tick()
            self.assertEqual(len(events), 6)
            self.assertEqual(frames, [1])
            self.assertIs(screen.advance(.016666666), Action.IGNORE)
            self.assertIs(screen.advance(.000000001), Action.REDRAW)
            self.assertEqual(frames, [1, 6])
            self.assertEqual(screen.snapshot(), "6     ")
            self.assertIs(screen.advance(10), Action.IGNORE)
            screen.feed(b"d")
            screen.feed(b"e")
            self.assertEqual(frames, [1, 6, 7])
            screen.advance(10)
            self.assertEqual(frames, [1, 6, 7, 8])
            screen.feed(b"f")
            self.assertIs(screen.feed(b"\x03"), Action.QUIT)
            self.assertEqual(frames, [1, 6, 7, 8])

    def test_redraw_limit_focus_resize_and_scheduled_request(self):
        frames = []

        def draw(ui):
            frames.append((ui.width, ui.frame_info().focused))
            ui.request_frame(240)

        with TestScreen(8, 1, draw, lambda e: Action.REDRAW, max_redraw_fps=2) as screen:
            self.assertIs(screen.advance(.499), Action.IGNORE)
            self.assertIs(screen.advance(.001), Action.REDRAW)
            screen.feed(b"x")
            screen.resize(6, 1)
            screen.send(FocusEvent(False))
            screen.send(FocusEvent(True))
            self.assertEqual(frames, [(8, True), (8, True), (6, True), (6, False), (6, True)])
            self.assertIs(screen.advance(.1), Action.IGNORE)
            self.assertIs(screen.advance(.4), Action.REDRAW)
            self.assertEqual(len(frames), 6)

    def test_clock_and_focus(self):
        frames, ticks = [], []

        def draw(ui):
            frame = ui.frame_info()
            frames.append(frame)
            for fps in (12, 60, 30):
                self.assertIs(ui.request_frame(fps), frame.focused)
            self.assertEqual(ui.frame_info(), frame)

        with TestScreen(8, 2, draw, lambda e: None, on_tick=lambda: ticks.append(1)) as screen:
            self.assertEqual(frames, [FrameInfo(0, True, False)])
            self.assertEqual(screen.requested_fps, 60)
            self.assertIs(screen.advance(0.016666666), Action.IGNORE)
            self.assertIs(screen.advance(0.000000001), Action.REDRAW)
            self.assertEqual(frames[-1].seconds, 0.016666667)
            screen.advance(3)  # one late frame, no catch-up or synthetic tick
            self.assertEqual((len(frames), len(ticks)), (3, 1))
            screen.send(FocusEvent(False))
            self.assertIsNone(screen.requested_fps)
            self.assertIs(screen.advance(1), Action.IGNORE)
            screen.send(FocusEvent(True))
            self.assertEqual(frames[-1], FrameInfo(4.016666667, True, False))
            self.assertEqual(screen.requested_fps, 60)
            self.assertEqual(len(ticks), 2)
            screen.feed(b"\x03")
            self.assertIsNone(screen.requested_fps)

    def test_request_lifetime(self):
        seen = []

        def draw(ui):
            seen.append(ui)
            for fps in (0, 241):
                with self.assertRaises(ValueError):
                    ui.request_frame(fps)
            if len(seen) == 1:
                self.assertTrue(ui.request_frame())
            elif len(seen) == 3:
                ui.request_frame(240)
                raise ArithmeticError

        with TestScreen(8, 2, draw, lambda e: Action.REDRAW) as screen:
            self.assertEqual(screen.requested_fps, 60)
            for duration in (-1, math.nan, math.inf):
                with self.assertRaises(ValueError):
                    screen.advance(duration)
            screen.feed(b"x")
            self.assertIsNone(screen.requested_fps)
            self.assertIs(screen.advance(1), Action.IGNORE)
            with self.assertRaises(ArithmeticError):
                screen.resize(6, 1)
            self.assertIsNone(screen.requested_fps)
            self.assertIsNone(seen[-1].frame_info())
            with self.assertRaises(RuntimeError):
                seen[-1].request_frame()

        def settle(ui):
            self.assertIs(ui.frame_info().reduced_motion, True)
            self.assertFalse(ui.request_frame())

        with TestScreen(8, 2, settle, lambda e: None, reduced_motion=True) as screen:
            self.assertIsNone(screen.requested_fps)
            self.assertIs(screen.advance(sys.float_info.max), Action.IGNORE)
            with self.assertRaises(ValueError):
                screen.advance(sys.float_info.max)

    @unittest.skipUnless(sys.platform in ("linux", "darwin"), "Requires a POSIX PTY")
    def test_deferred_draw_survives_idle_poll(self):
        import subprocess
        from pathlib import Path

        # The 250 ms frame interval crosses Python's 200 ms idle poll.
        # Only a pending draw can write q. No timer or worker wakes the app.
        script = r"""
import asyncio, fcntl, os, struct, termios
from tidal import Action, App, AsyncUI, KeyEvent, run_async

master, slave = os.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 3, 12, 0, 0))
os.dup2(slave, 0)
os.dup2(slave, 1)
before = termios.tcgetattr(slave)

for background in (False, True):
    frames, keys = [], []

    def draw(ui):
        text = "".join(keys)
        frames.append((text, ui.frame_info().seconds))
        ui.text(0, 0, text)
        if not text:
            os.write(master, b"abc")
        elif text == "abc":
            os.write(master, b"q")

    def receive(event):
        if event == KeyEvent("char", "q"):
            return Action.QUIT
        if isinstance(event, KeyEvent):
            keys.append(event.text)
            return Action.REDRAW

    if background:
        asyncio.run(run_async(lambda stack: AsyncUI(draw, receive), max_redraw_fps=4))
    else:
        with App(max_redraw_fps=4) as app:
            app.run(draw, receive)
    assert termios.tcgetattr(slave) == before
    assert keys == list("abc"), keys
    assert frames[0][0] == "" and frames[-1][0] == "abc", frames
    assert frames[-1][1] - frames[0][1] >= 0.24, frames
"""
        flag = "-I" if sys.flags.isolated else "-E"
        subprocess.run([sys.executable, flag, "-c", script], cwd=Path(tidal.__file__).parent,
                       check=True, timeout=10)

    @unittest.skipUnless(sys.platform in ("linux", "darwin"), "Requires a POSIX PTY")
    def test_app_requests_frame_without_ticks(self):
        import subprocess
        from pathlib import Path

        # Only a requested frame can reach the second draw. No ticks or worker.
        script = r"""
import fcntl, os, struct, termios
from tidal import Action, App
master, slave = os.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 3, 12, 0, 0))
os.dup2(slave, 0)
os.dup2(slave, 1)
before = termios.tcgetattr(slave)
for setting in (None, "TIDAL_REDUCED_MOTION", "REDUCE_MOTION"):
    os.environ.pop("TIDAL_REDUCED_MOTION", None)
    os.environ.pop("REDUCE_MOTION", None)
    if setting:
        os.environ[setting] = "yes"
    frames = []
    def draw(ui):
        frame = ui.frame_info()
        assert frame.focused and frame.reduced_motion == bool(setting)
        frames.append(frame)
        if len(frames) == 1:
            assert ui.request_frame(60) == (setting is None)
        if setting or len(frames) == 2:
            os.write(master, b"q")
    with App() as app:
        app.run(draw, lambda event: Action.QUIT)
    assert termios.tcgetattr(slave) == before
    assert len(frames) == (1 if setting else 2)
    if not setting:
        assert frames[1].seconds > frames[0].seconds
"""
        flag = "-I" if sys.flags.isolated else "-E"
        subprocess.run([sys.executable, flag, "-c", script], cwd=Path(tidal.__file__).parent,
                       check=True, timeout=10)
