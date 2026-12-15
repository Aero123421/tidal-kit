"""Single and multiple selections, including real terminal sessions."""
import os
import struct
import sys
import unittest
from concurrent.futures import ThreadPoolExecutor
from contextlib import ExitStack
from unittest.mock import patch

import tidal
from tidal import (
    Action, App, Attr, Choice, DesignSystem, Focus, FocusEvent, KeyEvent, MouseEvent, MultiPicker, PartPatch,
    PasteEvent, PickConfirmation, Picker, Region, TestScreen, Theme, Tidal, pick, pick_many,
)

from .support import legacy_app_api


def legacy_picker_api():
    """Simulate a picker library from before the focused input flag."""
    lib = tidal._library(None)

    class Legacy:
        def __getattr__(self, name):
            if name == "tidal_picker_confirmation":
                raise AttributeError(name)
            return getattr(lib, name)

    return patch("tidal._library", return_value=Legacy())


class TestPick(unittest.TestCase):
    def test_validation_before_terminal_entry(self):
        for prompt in (pick, pick_many):
            with self.subTest(prompt=prompt), patch.object(App, "__enter__") as enter:
                for labels, error in [(iter(()), ValueError), (["a\0b"], ValueError),
                                      ("abc", TypeError), (["a", 1], TypeError)]:
                    with self.assertRaises(error):
                        prompt(labels)
                with self.assertRaises(TypeError):
                    prompt(["one"], controlling_tty=1)
                with self.assertRaises(ValueError):
                    prompt(["one"], inline_rows=8193)
                enter.assert_not_called()

    def test_background_input_filtered_with_legacy_session_flags(self):
        def run(draw, update):
            with TestScreen(32, 5, draw, update) as screen:
                screen.feed(b"\x1b[O\x1b[200~one\x1b[201~\r")
                self.assertFalse(screen.done)
                screen.feed(b"\x1b[I\x1b[B\r")
                self.assertTrue(screen.done)

        for prompt, expected in ((pick, 1), (pick_many, (1,))):
            with self.subTest(prompt=prompt), legacy_picker_api(), legacy_app_api() as bind:
                with patch.object(App, "run", side_effect=run):
                    self.assertEqual(prompt(["one", "two"]), expected)
                bind.return_value.tidal_app_open_ex.assert_called_once_with(1, 0, 0, 0)

    def test_standalone_prompt_retires_a_paste_across_focus_records(self):
        # Drive the real decoder with the flags that App sent to native open.
        # Windows can send a separate focus record even inside a VT packet.
        def run(draw, update):
            flags = bind.return_value.tidal_app_open_ex.call_args.args[2]
            with TestScreen(32, 5, draw, update, focused_input=bool(flags & 0x80)) as screen:
                if background:
                    screen.send(FocusEvent(False))
                    screen.feed(b"\x1b[200~ber")
                    tail = b"ry"
                else:
                    screen.feed(b"\x1b[200")
                    screen.send(FocusEvent(False))
                    tail = b"~berry"
                screen.send(FocusEvent(True))
                screen.feed(tail + b"\x1b[201~\r\n")
                self.assertFalse(screen.done)
                self.assertIn("apple", screen.snapshot())
                screen.feed(b"\x1b[B\r")
                self.assertTrue(screen.done)

        for prompt, expected in ((pick, 1), (pick_many, (1,))):
            for background in (True, False):
                with self.subTest(prompt=prompt, background=background), legacy_app_api() as bind:
                    with patch.object(App, "run", side_effect=run):
                        self.assertEqual(prompt(["apple", "berry"]), expected)

    def test_standalone_prompt_hides_caret_on_blur_and_restores_query(self):
        def run(draw, update):
            with TestScreen(32, 5, draw, update) as screen:
                screen.feed(b"be")
                cursor = screen.text_cursor
                self.assertIsNotNone(cursor)
                self.assertTrue(screen.cell_at(*cursor).attrs & Attr.REVERSE)
                screen.feed(b"\x1b[O")
                self.assertIsNone(screen.text_cursor)
                self.assertFalse(screen.cell_at(*cursor).attrs & Attr.REVERSE)
                screen.resize(33, 5)
                self.assertIsNone(screen.text_cursor)
                screen.feed(b"x\r\x1b[I")
                self.assertFalse(screen.done)
                self.assertEqual(screen.text_cursor, cursor)
                self.assertTrue(screen.cell_at(*cursor).attrs & Attr.REVERSE)
                screen.feed(b"\r")

        for prompt, expected in ((pick, 1), (pick_many, (1,))):
            with self.subTest(prompt=prompt), legacy_app_api(), patch.object(App, "run", side_effect=run):
                self.assertEqual(prompt(["apple", "berry"]), expected)

    def test_native_blur_interrupts_a_partial_paste_in_both_prompt_hosts(self):
        # A Win32 focus record can occur within a bracketed paste. Older
        # libraries still supply the tail. The guarded App never receives it.
        for prompt, expected in ((pick, 1), (pick_many, (1,)), (None, 1)):
            with self.subTest(prompt=prompt), legacy_picker_api(), legacy_app_api() as bind:
                start = [(4,), (5, 0, ord("b")), (3, 0, 0), (3, 0, 1)]
                tail = [(5, 0, ord("e")), (6,)] if prompt else []
                actions = [(1, 1), (1, 6), (1, 1)]  # Enter, Down, Enter
                steps = iter([(32, 6), *start, *tail, *actions])

                def poll(session, redraw, words, waker, timeout):
                    record = next(steps)
                    words[:] = (*record, *(0,) * (6 - len(record)))
                    return 3 if record[0] == 32 else 1

                bind.return_value.tidal_app_poll.side_effect = poll
                if prompt:
                    actual = prompt(["apple", "berry"])
                else:
                    with Picker(["apple", "berry"]) as picker, App(focused_input=True) as app:
                        def update(event):
                            if picker.handle(event) is Choice.CHOSEN:
                                return Action.QUIT
                        app.run(picker.draw, update)
                        actual = picker.selected
                self.assertEqual(actual, expected)
                self.assertEqual(list(steps), [])

    def test_review_is_optional_with_older_libraries(self):
        lib = tidal._library(None)

        class Legacy:
            def __getattr__(self, name):
                if name in ("tidal_picker_reviewing", "tidal_picker_set_review_enabled"):
                    raise AttributeError(name)
                return getattr(lib, name)

        def run(draw, update):
            with TestScreen(24, 6, draw, update) as screen:
                screen.feed(b"\t\x1bOR")
                self.assertNotIn("F3", screen.snapshot())
                self.assertIs(screen.feed(b"\r"), Action.QUIT)

        with patch("tidal._library", return_value=Legacy()), legacy_app_api(), patch.object(App, "run", side_effect=run):
            with MultiPicker(["one", "two"]) as picker:
                self.assertFalse(picker.reviewing)
                with self.assertRaisesRegex(NotImplementedError, "set_review_enabled"):
                    picker.set_review_enabled(True)
            self.assertEqual(pick_many(["one", "two"]), (0,))

    def test_eof_and_terminal_errors(self):
        for prompt in (pick, pick_many):
            with self.subTest(prompt=prompt), legacy_app_api() as bind:
                api = bind.return_value
                api.tidal_app_open_ex.return_value = None
                with self.assertRaisesRegex(OSError, "exclusive TTY"):
                    prompt(["one"])
                api.tidal_app_open_ex.return_value = 1
                api.tidal_app_poll.return_value = 0
                self.assertIsNone(prompt(["one"]))
                api.tidal_app_close.return_value = 0
                with patch.object(App, "run", side_effect=lambda draw, update: update(KeyEvent("enter"))):
                    with self.assertRaisesRegex(OSError, "restore the terminal"):
                        prompt(["one"])

    def test_resize_and_rejected_paste_block_confirmation(self):
        def run(draw, update):
            with TestScreen(4, 1, draw, update) as screen:
                screen.assert_snapshot("Grow")
                self.assertIs(screen.feed(b"\r"), Action.IGNORE)
                screen.resize(40, 6)
                for data in (b"\n", b"a\nb\r\n", b"\xff", b"x" * 1025):
                    screen.send(PasteEvent(data))
                    self.assertIs(screen.feed(b"\r"), Action.REDRAW)
                    self.assertIn("Input rejected", screen.snapshot())
                    screen.feed(b"\x15")  # Ctrl+U
                screen.send(PasteEvent(b"one\n", truncated=True))
                self.assertIs(screen.feed(b"\r"), Action.REDRAW)
                self.assertIs(screen.feed(b"\x15\x1b[B\r"), Action.QUIT)

        with legacy_app_api(), patch.object(App, "run", side_effect=run):
            self.assertEqual(pick(["one", "two"]), 1)
            self.assertEqual(pick_many(["one", "two"]), (1,))


@unittest.skipUnless(sys.platform == "linux", "Requires a Linux controlling PTY")
class TestPickTerminal(unittest.TestCase):
    def prompt(self, name, keys, expected, *, cli=True, redirected=True, rows=0, interrupt=False):
        import fcntl
        import select
        import signal
        import subprocess
        import termios
        import time
        from pathlib import Path

        with ExitStack() as stack:
            master, slave = os.openpty()
            stack.callback(os.close, master)
            stack.callback(os.close, slave)
            fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 8, 60, 0, 0))
            before = termios.tcgetattr(slave)
            script = f"""
import fcntl, sys, termios
from tidal import {name}
fcntl.ioctl({slave}, termios.TIOCSCTTY, 0)
labels = sys.stdin.readline().split() if {redirected} else ["Build", "Test", "Test"]
result = {name}(iter(labels), controlling_tty={redirected}, inline_rows={rows},
                mode="mono", handle_signals={("cli" if cli else False)!r})
if result is not None:
    print(result, file=sys.stdout if {redirected} else sys.stderr)
"""
            flag = "-I" if sys.flags.isolated else "-E"
            pipe = subprocess.PIPE if redirected else slave
            child = stack.enter_context(subprocess.Popen(
                [sys.executable, flag, "-c", script], cwd=Path(tidal.__file__).parent,
                stdin=pipe, stdout=pipe, stderr=subprocess.PIPE, pass_fds=(slave,), start_new_session=True))
            stack.callback(child.kill)
            if redirected:
                child.stdin.write(b"Build Test Test\n")
                child.stdin.flush()
            # Wait for the first frame, never race input against raw-mode setup.
            frame = bytearray()
            deadline = time.monotonic() + 5
            while b"Build" not in frame and child.poll() is None:
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    self.fail(f"No prompt in {frame!r}")
                if select.select([master], [], [], min(remaining, 0.1))[0]:
                    frame.extend(os.read(master, 4096))
            if keys is None:
                child.send_signal(signal.SIGTERM)
            else:
                if isinstance(keys, tuple):
                    before_review, keys = keys
                    os.write(master, before_review)
                    review = bytearray()
                    while b"Remove" not in review:
                        remaining = deadline - time.monotonic()
                        if remaining <= 0 or not select.select([master], [], [], remaining)[0]:
                            self.fail(f"No review in {review!r}")
                        review.extend(os.read(master, 4096))
                os.write(master, keys)
                if interrupt:
                    # Wait for the child to read the paste before timing the
                    # 500 ms silence needed for a separate Ctrl+C to cancel.
                    while fcntl.ioctl(slave, termios.FIONREAD, bytes(4)) != bytes(4):
                        if time.monotonic() >= deadline:
                            self.fail("Picker did not read the unfinished paste")
                        time.sleep(0.01)
                    time.sleep(0.6)
                    os.write(master, b"\x03")
            out, err = child.communicate(timeout=5)
            self.assertEqual(child.returncode, 128 + signal.SIGTERM if keys is None else 0, err)
            self.assertIn(b"Build", frame)
            self.assertEqual((out, err), (expected, b"") if redirected else (None, expected))
            self.assertEqual(termios.tcgetattr(slave), before)

    def test_keyboard_mouse_and_pipeline(self):
        self.prompt("pick", b"\r", b"0\n")
        self.prompt("pick", b"\x1b[200~Test\r\n\x1b[201~\x1b[B\r", b"2\n")
        self.prompt("pick", b"\x1b[<0;3;3M\x1b[<0;3;3m\r", b"1\n")
        self.prompt("pick_many", b"\x1b[B\x1b[B\tBuild\t\r", b"(0, 2)\n")
        self.prompt("pick_many", b"\r", b"(0,)\n", rows=3)

    def test_standalone_review_writes_only_remaining_indices(self):
        # Check Build and the first Test. Hide Build, then open the review.
        open_review = b"\t\tTest\x1bOR"
        self.prompt("pick_many", (open_review, b"\x1b[H\x1bOQ\r"), b"(1,)\n")
        self.prompt("pick_many", (open_review, b"\x03"), b"", rows=5)

    def test_background_enter_cannot_accept_a_picker(self):
        keys = b"\x1b[O\x1b[200~Build\x1b[201~\r\x1b[I\x1b[B\r"
        self.prompt("pick", keys, b"1\n")
        self.prompt("pick_many", keys, b"(1,)\n")

    def test_cancellation(self):
        self.prompt("pick", b"\x03", b"", cli=False, redirected=False)
        self.prompt("pick_many", b"\t\x03", b"")
        self.prompt("pick_many", b"\t\x1b", b"")
        self.prompt("pick_many", b"\t\x1b[200~bad\nline\x1b[201~\r\x03", b"")
        self.prompt("pick", None, b"")

    def test_stalled_paste_discards_checks_and_preserves_stdout(self):
        self.prompt("pick_many", b"\t\x1b[200~Test", b"", interrupt=True)


class TestMultiPicker(unittest.TestCase):
    def test_review_is_opt_in_and_restores_the_search(self):
        with MultiPicker(["海", "Build", "Build", "Deploy"]) as p, Tidal(24, 6) as ui:
            p.set_checked(2)
            p.set_checked(0)
            p.handle(PasteEvent(b"dep"))
            p.draw(ui)
            self.assertIs(p.handle(KeyEvent("f3")), Choice.IGNORED)
            self.assertFalse(p.reviewing)
            p.set_review_enabled(True)
            p.draw(ui)
            self.assertIn("F3", ui.snapshot())
            self.assertIs(p.handle(KeyEvent("f3")), Choice.CHANGED)
            self.assertTrue(p.reviewing)
            self.assertFalse(p.can_confirm)
            self.assertIsNot(p.handle(KeyEvent("enter")), Choice.CHOSEN)
            p.draw(ui)
            self.assertIsNone(ui.text_cursor)
            self.assertEqual((p.count, p.selected, p.checked), (2, 0, (0, 2)))
            p.handle(KeyEvent("down"))
            self.assertEqual(p.selected, 2)
            for checks in ((0,), (0, 2), (0,)):
                self.assertIs(p.handle(KeyEvent("f2")), Choice.CHANGED)
                self.assertEqual((p.count, p.selected, p.checked), (2, 2, checks))
            self.assertIs(p.handle(KeyEvent("escape")), Choice.CHANGED)
            self.assertFalse(p.reviewing)
            self.assertFalse(p.can_confirm)
            self.assertIsNot(p.handle(KeyEvent("enter")), Choice.CHOSEN)
            p.draw(ui)
            self.assertEqual((p.query, p.count, p.selected, p.checked), ("dep", 1, 3, (0,)))
            self.assertIsNotNone(ui.text_cursor)
            self.assertIs(p.handle(KeyEvent("enter")), Choice.CHOSEN)

    def test_review_zero_checks_resize_and_rejection(self):
        with MultiPicker(["one", "two"]) as p, Tidal(24, 6) as ui:
            p.set_review_enabled(True)
            p.set_checked(0)
            p.handle(PasteEvent(b"missing"))
            p.draw(ui)
            self.assertIsNone(p.selected)
            p.handle(KeyEvent("f3"))
            self.assertTrue(p.reviewing)
            p.draw(ui, height=1)
            self.assertFalse(p.can_confirm)
            p.draw(ui, system=DesignSystem())
            p.handle(KeyEvent("f2"))
            for width in (24, 80, 24):
                ui.resize(width, 6)
                p.draw(ui)
                self.assertNotIn("Enter", ui.snapshot())
                self.assertIs(p.confirmation, PickConfirmation.NO_MATCHES)
                self.assertIsNot(p.handle(KeyEvent("enter")), Choice.CHOSEN)
                self.assertEqual(p.checked, ())
            p.handle(KeyEvent("f2"))
            self.assertIs(p.handle(KeyEvent("enter")), Choice.CHOSEN)
            self.assertEqual(p.checked, (0,))
            self.assertIs(p.handle(PasteEvent(b"oops")), Choice.REJECTED)
            p.handle(KeyEvent("f3"))
            self.assertFalse(p.reviewing)
            p.draw(ui)
            p.handle(KeyEvent("f3"))
            self.assertFalse(p.reviewing)
            self.assertIs(p.confirmation, PickConfirmation.REJECTED)
            self.assertEqual(p.query, "missing")

    def test_review_survives_surface_loss_without_accepting_stale_actions(self):
        with MultiPicker(["one", "two"]) as p:
            p.set_review_enabled(True)
            p.set_checked(1)
            with Tidal(24, 6) as ui:
                p.draw(ui)
                p.handle(KeyEvent("f3"))
                p.draw(ui)
                self.assertTrue(p.can_confirm)
                ui.resize(40, 6)
                self.assertIs(p.confirmation, PickConfirmation.STALE)
                self.assertIsNot(p.handle(KeyEvent("enter")), Choice.CHOSEN)
                p.draw(ui)
                self.assertTrue(p.can_confirm)
            self.assertTrue(p.reviewing)
            self.assertFalse(p.can_confirm)
            p.handle(MouseEvent("left", "press", 1, 1))
            self.assertEqual(p.checked, (1,))
            with Tidal(24, 6) as ui:
                p.draw(ui)
                self.assertIs(p.handle(KeyEvent("enter")), Choice.CHOSEN)

    def test_review_lifetime_and_external_changes(self):
        with MultiPicker(["a", "b"]) as p, Tidal(24, 6) as ui, ThreadPoolExecutor(1) as pool:
            with self.assertRaises(TypeError):
                p.set_review_enabled(1)
            with self.assertRaises(AttributeError):
                p.reviewing = True
            with self.assertRaisesRegex(RuntimeError, "creating thread"):
                pool.submit(lambda: p.reviewing).result()
            with self.assertRaisesRegex(RuntimeError, "creating thread"):
                pool.submit(p.set_review_enabled, True).result()
            for leave in (lambda: p.set_review_enabled(False), lambda: p.set_checked(1), p.reset):
                p.set_review_enabled(True)
                p.set_checked(0)
                p.draw(ui)
                p.handle(KeyEvent("f3"))
                p.draw(ui)
                self.assertTrue(p.reviewing)
                leave()
                self.assertFalse(p.reviewing)
            self.assertEqual(p.checked, ())
        with self.assertRaisesRegex(RuntimeError, "closed"):
            _ = p.reviewing
        with self.assertRaisesRegex(RuntimeError, "closed"):
            p.set_review_enabled(True)

    def test_confirmation_follows_live_picker_and_last_draw(self):
        for kind in (Picker, MultiPicker):
            with self.subTest(kind=kind), kind(["Tokyo", "Kyoto"]) as p, Tidal(36, 5) as ui:
                p.draw(ui, width=4, height=1)
                self.assertIs(p.confirmation, PickConfirmation.TOO_SMALL)
                self.assertFalse(p.can_confirm)
                p.draw(ui, height=1)
                self.assertIs(p.confirmation, PickConfirmation.CURRENT)
                p.handle(KeyEvent("down"))
                self.assertIs(p.confirmation, PickConfirmation.STALE)
                self.assertFalse(p.can_confirm)
                p.draw(ui, height=1, disabled=True)
                self.assertTrue(p.can_confirm)  # Host controls routing even when painted disabled.
                self.assertIs(p.confirmation, PickConfirmation.CURRENT)
                self.assertEqual(p.selected, 1)
                if kind is MultiPicker:
                    self.assertEqual(p.checked, ())
                self.assertIs(p.handle(KeyEvent("enter")), Choice.CHOSEN)
                if kind is MultiPicker:
                    self.assertEqual(p.checked, (1,))
                for name in ("confirmation", "can_confirm"):
                    with self.assertRaises(AttributeError):
                        setattr(p, name, None)
                for invalid in (0, 99):
                    with patch.object(p._api, "confirmation", return_value=invalid), self.assertRaises(RuntimeError):
                        _ = p.can_confirm
            with self.assertRaises(RuntimeError):
                _ = p.confirmation

    def test_confirmation_paste_and_hidden_checks(self):
        for kind in (Picker, MultiPicker):
            with self.subTest(kind=kind), kind(["Tokyo", "Kyoto"]) as p, Tidal(36, 5) as ui:
                # Observe the native begin marker inside an otherwise atomic PasteEvent.
                p._dispatch(tidal._EVENT.pack(4, 0, 0, 0, 0, 0))
                self.assertIs(p.confirmation, PickConfirmation.PENDING_PASTE)
                self.assertFalse(p.can_confirm)
                p.reset()
                p.handle(PasteEvent(b"missing"))
                p.draw(ui)
                self.assertIsNone(p.selected)
                self.assertIs(p.confirmation, PickConfirmation.NO_MATCHES)
                self.assertFalse(p.can_confirm)
                if kind is MultiPicker:
                    p.set_checked(0)
                    self.assertIs(p.confirmation, PickConfirmation.CHECKED)
                    self.assertTrue(p.can_confirm)
                    self.assertIs(p.handle(KeyEvent("enter")), Choice.CHOSEN)
                    self.assertEqual(p.checked, (0,))
                p.handle(PasteEvent(b"bad", truncated=True))
                p.draw(ui)
                self.assertIs(p.confirmation, PickConfirmation.REJECTED)
                self.assertFalse(p.can_confirm)
                self.assertIs(p.handle(KeyEvent("enter")), Choice.REJECTED)

    def test_confirmation_is_optional_on_older_libraries(self):
        with legacy_picker_api(), Tidal(36, 5) as ui:
            for kind in (Picker, MultiPicker):
                with self.subTest(kind=kind), kind(["Tokyo"]) as p:
                    p.draw(ui)
                    for name in ("confirmation", "can_confirm"):
                        with self.assertRaisesRegex(NotImplementedError, "Rebuild Tidal.*confirmation"):
                            getattr(p, name)
                    self.assertIs(p.handle(KeyEvent("enter")), Choice.CHOSEN)

    def test_system_parts_focus_and_rejection_for_both_pickers(self):
        system = DesignSystem(styles=(PartPatch("marker", fg=0xFF9E7D),
                                      PartPatch("body", fg=0xC7DCEA),
                                      PartPatch("field", bg=0x223344),
                                      PartPatch("warning", fg=0xF29F34)))
        for widget in (Picker, MultiPicker):
            with self.subTest(widget=widget), widget(["Tokyo", "京都"]) as p, Tidal(40, 7) as ui:
                ui.text(0, 1, "*")
                if widget is MultiPicker:
                    p.set_checked(1)
                for focused in (True, False, True):
                    p.draw(ui, 1, 1, 36, 5, system=system, focused=focused)
                    self.assertEqual(ui.cell_at(0, 1).text, "*")
                    self.assertEqual(ui.cell_at(1, 1).bg, 0x223344)
                    marker = ui.cell_at(1, 2)
                    self.assertEqual(marker.fg, 0xFF9E7D)
                    self.assertEqual(bool(marker.attrs & Attr.REVERSE), focused)
                    column = ui.snapshot().splitlines()[2].index("Tokyo")
                    self.assertEqual(ui.cell_at(column, 2).fg, 0xC7DCEA)
                self.assertEqual(p.handle(PasteEvent(b"bad", truncated=True)), Choice.REJECTED)
                p.draw(ui, 1, 1, 36, 5, system=system)
                self.assertEqual(ui.cell_at(1, 1).fg, 0xF29F34)
                self.assertIn("Input rejected", ui.snapshot())
                self.assertNotEqual(p.handle(KeyEvent("enter")), Choice.CHOSEN)
                if widget is MultiPicker:
                    self.assertEqual(p.checked, (1,))

    def test_disabled_is_paint_only_and_wins_over_focus(self):
        for widget in (Picker, MultiPicker):
            with self.subTest(widget=widget), widget(["海", "船"]) as p, Tidal(28, 5, mode="mono") as ui:
                p.draw(ui, disabled=True)
                marker = ui.cell_at(0, 1)
                self.assertTrue(marker.attrs & Attr.DIM)
                self.assertFalse(marker.attrs & Attr.REVERSE)
                p.draw(ui, system=DesignSystem(), focused=False, disabled=True)
                self.assertEqual(ui.cell_at(0, 1), marker)
                p.draw(ui, theme=Theme.HIGH_CONTRAST_LIGHT, disabled=True)
                self.assertTrue(ui.cell_at(0, 1).attrs & Attr.ITALIC)
                self.assertEqual(p.handle(KeyEvent("down")), Choice.CHANGED)
                self.assertEqual(p.selected, 1)
                p.draw(ui, system=DesignSystem())
                self.assertEqual(p.handle(KeyEvent("enter")), Choice.CHOSEN)

    def test_styled_picker_validation_and_legacy_draw(self):
        with Picker(["a", "b"]) as p, Tidal(16, 4) as ui:
            p.draw(ui, theme=Theme.DUSK)
            before = ui.snapshot()
            for options in (dict(theme=Theme(), system=DesignSystem()), dict(system=Theme()),
                            dict(disabled=1), dict(system=DesignSystem(), focused=1),
                            dict(disabled=True, theme=1), dict(system=DesignSystem(), x=8193)):
                with self.assertRaises((ValueError, TypeError)):
                    p.draw(ui, **options)
            self.assertEqual(ui.snapshot(), before)
            with patch.object(p._api, "draw_styled", side_effect=NotImplementedError):
                p.draw(ui, theme=Theme.DUSK)
                self.assertEqual(ui.snapshot(), before)
                with self.assertRaises(NotImplementedError):
                    p.draw(ui, system=DesignSystem())

    def test_builtin_picker_rows_need_a_readable_caption(self):
        enter = KeyEvent("enter")
        for widget in (Picker, MultiPicker):
            with self.subTest(widget=widget), widget(["Ready", "      東京", "\u200b"]) as p, Tidal(8, 5) as ui:
                p.draw(ui)
                p.handle(MouseEvent("left", "press", 1, 2))
                self.assertEqual(p.selected, 1)
                self.assertIs(p.confirmation, PickConfirmation.UNREADABLE)
                self.assertFalse(p.can_confirm)
                self.assertEqual(p.handle(enter), Choice.IGNORED)
                p.handle(KeyEvent("down"))
                self.assertEqual(p.handle(enter), Choice.IGNORED)
                if widget is MultiPicker:
                    p.handle(KeyEvent("f2"))
                    self.assertEqual(p.checked, ())
                p.handle(KeyEvent("up"))
                ui.resize(16, 5)
                p.draw(ui)
                self.assertIn("東京", ui.snapshot())
                self.assertEqual(p.handle(enter), Choice.CHOSEN)
                if widget is MultiPicker:
                    self.assertEqual(p.checked, (1,))

    def test_filter_checks_include_hidden_rows_in_original_order(self):
        labels = ["Build", "Deploy 海", "Test", "Deploy 海", "Deploy Paris"]
        toggle_all = KeyEvent("char", "t", ctrl=True)
        with MultiPicker(iter(labels)) as p:
            labels.clear()
            p.set_checked(4)
            p.set_checked(0)
            p.set_checked(0)
            self.assertEqual((p.checked_count, p.checked, p.selected), (2, (0, 4), 0))
            self.assertEqual(p.handle(PasteEvent("海".encode())), Choice.CHANGED)
            self.assertEqual((p.count, p.selected, p.query), (2, 1, "海"))
            self.assertEqual(p.handle(toggle_all), Choice.CHANGED)
            self.assertEqual(p.checked, (0, 1, 3, 4))
            p.handle(toggle_all)
            self.assertEqual(p.checked, (0, 4))
            p.set_checked(4, False)
            p.set_checked(3)
            self.assertEqual(p.handle(KeyEvent("enter")), Choice.CHOSEN)
            result = p.checked
            p.reset()
            self.assertEqual((p.checked, p.query, p.selected, p.count), ((), "", 0, 5))
        self.assertEqual(result, (0, 3))

    def test_keys_mouse_and_rejected_paste(self):
        with MultiPicker(["Set up", "Set up", "Review"]) as p:
            def update(event):
                return Action.QUIT if p.handle(event) is Choice.CHOSEN else Action.REDRAW

            with TestScreen(24, 5, p.draw, update, mode="mono") as scene:
                scene.feed(b"\t")
                self.assertEqual((p.checked, p.selected), ((0,), 1))
                scene.feed(b"\x1b[Z")
                self.assertEqual((p.checked, p.selected), ((0, 1), 0))
                scene.feed(b" ")
                self.assertEqual((p.query, p.count), (" ", 2))
                scene.send(MouseEvent("left", "press", 1, 2))
                self.assertEqual(p.checked, (0,))
                scene.send(PasteEvent(b"x", truncated=True))
                self.assertEqual(scene.feed(b"\r"), Action.REDRAW)
                self.assertFalse(scene.done)
                self.assertEqual((p.query, p.checked), (" ", (0,)))
                p.reset()
                scene.feed(b"Review")
                self.assertEqual(scene.feed(b"\r"), Action.QUIT)
                self.assertEqual(p.checked, (2,))
                self.assertTrue(scene.done)

    def test_extend_range_and_confirm_with_no_visible_matches(self):
        with MultiPicker(["A", "B", "C"]) as p, Tidal(24, 5, mode="mono") as ui:
            p.draw(ui)
            p.handle(KeyEvent("down", shift=True))
            self.assertEqual(p.checked, (0, 1))
            p.handle(MouseEvent("left", "press", 2, 3, shift=True))
            self.assertEqual(p.checked, (0, 1, 2))
            p.handle(KeyEvent("up", shift=True))
            self.assertEqual(p.checked, (0, 1))
            p.handle(PasteEvent(b"missing"))
            p.draw(ui)
            self.assertIn("2 hidden", ui.snapshot())
            self.assertIsNone(p.selected)
            self.assertEqual(p.handle(KeyEvent("enter")), Choice.CHOSEN)
            self.assertEqual(p.checked, (0, 1))

    def test_focus_keeps_tab_traversal_and_f2_toggles_in_place(self):
        with MultiPicker(["one", "two"]) as p, Focus() as focus, Tidal(24, 4) as ui:
            focus.sync(ui, [Region(1, 0, 0, 24, 3), Region(2, 0, 3, 8, 1)])
            p.draw(ui, height=3)
            key = KeyEvent("f2")
            self.assertEqual(focus.route(key).target, 1)
            self.assertEqual(p.handle(key), Choice.CHANGED)
            self.assertEqual((p.checked, p.selected), ((0,), 0))
            self.assertEqual(focus.route(KeyEvent("tab")).focused, 2)
            self.assertEqual(p.checked, (0,))

    def test_limits_validation_and_lifetime(self):
        with MultiPicker([]) as empty:
            self.assertEqual((empty.selected, empty.checked), (None, ()))
            self.assertEqual(empty.handle(KeyEvent("enter")), Choice.IGNORED)
            self.assertEqual(empty.handle(KeyEvent("escape")), Choice.CANCELLED)
        with self.assertRaises(ValueError):
            MultiPicker(["x"] * 131073)
        with MultiPicker(["x"] * 131072) as p:
            p.set_checked(131071)
            self.assertTrue(p.is_checked(131071))
            self.assertFalse(p.is_checked(0))
            for index in (-1, 131072, 0xFFFFFFFF):
                with self.assertRaises(ValueError):
                    p.set_checked(index)
                with self.assertRaises(ValueError):
                    p.is_checked(index)
            with self.assertRaises(TypeError):
                p.set_checked(0, 1)
            self.assertEqual(p.checked, (131071,))
            p.handle(KeyEvent("char", "t", ctrl=True))
            self.assertEqual(p.checked_count, 131072)
            self.assertEqual(p.checked[-1], 131071)
            with ThreadPoolExecutor(1) as pool, self.assertRaises(RuntimeError):
                pool.submit(p.set_checked, 0).result()
        with self.assertRaises(RuntimeError):
            _ = p.checked
