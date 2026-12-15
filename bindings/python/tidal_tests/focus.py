"""Focus routing, input delivery and keyboard navigation."""
import copy
import sys
import unittest
import weakref
from concurrent.futures import ThreadPoolExecutor
from dataclasses import astuple, replace
from enum import IntEnum
from unittest.mock import patch

import tidal
from tidal import (
    Action, Decoder, Field, FieldResult, Focus, FocusEvent, Hint, KeyEvent, MouseEvent,
    PasteEvent, Region, Route, TestScreen, TextArea, Tidal,
)


class TestFocus(unittest.TestCase):
    def test_button_caption_tracks_complete_glyphs_not_padding(self):
        button = Region(1, 0, 0, 12, 3, capture=True)
        mask = Region(2, 0, 1, 4, 1, disabled=True)
        with Focus() as focus, Tidal(13, 3) as ui:
            self.assertEqual(focus.button_caption(1, "保存"), "hidden")
            focus.sync(ui, [button, mask])
            ui.button(*button.area, "保存", focused=True)
            self.assertEqual(focus.button_caption(1, "保存".encode()), "full")
            self.assertEqual(focus.button_caption(2, "x"), "hidden")
            self.assertEqual(focus.button_caption(1, b"\xff"), "hidden")
            self.assertEqual(focus.button_caption(1, "  "), "hidden")
            with self.assertRaises(ValueError):
                focus.button_caption(0, "保存")
            with self.assertRaises(TypeError):
                focus.button_caption(1, None)

            # The first glyph loses one cell, then both glyphs are incomplete.
            focus.sync(ui, [button, replace(mask, x=5, width=1)])
            self.assertEqual(focus.button_caption(1, "保存"), "partial")
            focus.sync(ui, [button, replace(mask, x=5, width=2)])
            focus.route(KeyEvent("enter"))
            self.assertEqual(focus.confirmed, 1)
            self.assertEqual(focus.hit(0, 1), 1)
            self.assertEqual(focus.button_caption(1, "保存"), "hidden")
            self.assertEqual(focus.confirmed, 1)  # Query has no side effects.
            focus.sync(ui, [replace(button, x=12)])
            self.assertEqual(focus.button_caption(1, "保存"), "hidden")  # Only an ellipsis.
            self.assertEqual(focus.button_caption(1, "Save"), "partial")
            self.assertEqual(focus.button_caption(1, "e\u0301"), "full")

    def test_surface_lifetime_retires_caption_and_press(self):
        regions = [Region(1, 0, 0, 8, 1, capture=True)]
        press = MouseEvent("left", "press", 0, 0)
        release = replace(press, kind="release")
        with Focus() as focus, Tidal(8, 1) as first, Tidal(8, 1) as second:
            focus.sync(first, regions)
            focus.route(press)
            first.resize(8, 1)
            self.assertEqual(focus.pressed, 1)
            first.resize(7, 1)
            first.resize(8, 1)
            self.assertIsNone(focus.current)
            self.assertIsNone(focus.pressed)
            self.assertEqual(focus.button_caption(1, "Save"), "hidden")
            focus.sync(first, regions)
            self.assertEqual(focus.button_caption(1, "Save"), "full")
            self.assertIsNone(focus.route(release).target)
            self.assertIsNone(focus.confirmed)
            focus.route(press)
            self.assertEqual(focus.pressed, 1)
            focus.sync(second, regions)
            late = focus.route(release)
            self.assertTrue(late.consumed)
            self.assertIsNone(late.target)
            self.assertIsNone(focus.confirmed)
            focus.route(KeyEvent("enter"))
            self.assertEqual(focus.confirmed, 1)
            second.close()
            self.assertIsNone(focus.confirmed)
            self.assertEqual(focus.button_caption(1, "Save"), "hidden")
            self.assertTrue(focus.route(KeyEvent("enter")).consumed)
        with self.assertRaises(RuntimeError):
            focus.button_caption(1, "Save")

    def test_same_owner_paste_needs_live_geometry(self):
        regions = [Region(1, 0, 0, 8, 1)]
        with Focus() as focus, Tidal(8, 1) as ui, Tidal(8, 1) as other:
            decoder = Decoder()
            for change in ("resize", "stale", "switch", "replace"):
                focus.sync(ui, regions)
                decoder.feed(b"\x1b[200~pending")
                ui.resize(7, 1)
                if change == "stale":
                    self.assertEqual(focus.route(PasteEvent(b"now")), Route(None, None, None, True, False, 0, 0))
                elif change == "switch":
                    focus.sync(other, regions)
                elif change == "replace":
                    ui.close()
                    ui.__init__(8, 1)
                ui.resize(8, 1)
                self.assertEqual(focus.sync(ui, regions), 1)
                event, = decoder.feed(b"\x1b[201~")
                result = focus.route(event)
                self.assertEqual(result.target, 1 if change == "resize" else None, change)
                self.assertEqual(result.consumed, change != "resize", change)

    def test_neighbor_is_opt_in_and_uses_clipped_geometry(self):
        with Focus() as focus, Tidal(16, 5) as ui:
            self.assertIsNone(focus.neighbor("up"))
            regions = [Region(1, 0, 1, 4, 1), Region(2, 4, 2, 2, 1),
                       Region(3, 4, 1, 2, 1, disabled=True), Region(4, 6, 1, 2, 1, pointer_only=True),
                       Region(5, 12, 1, 10, 1), Region(6, 12, 3, 4, 1)]
            self.assertEqual(focus.sync(ui, regions), 1)
            event = KeyEvent("right")
            self.assertEqual(focus.route(event).target, 1)
            self.assertEqual(focus.neighbor(event.code), 5)  # Aligned beats a closer diagonal.
            self.assertEqual(focus.current, 1)
            self.assertTrue(focus.move_focus(event.code))
            self.assertEqual(focus.current, 5)
            self.assertFalse(focus.move_focus("right"))
            self.assertFalse(focus.move_focus("tab"))
            self.assertEqual(focus.current, 5)
            self.assertEqual(focus.neighbor("down"), 6)
            self.assertTrue(focus.move_focus("down"))
            self.assertTrue(focus.move_focus("up"))
            self.assertTrue(focus.move_focus("left"))
            self.assertEqual(focus.current, 1)
            with self.assertRaisesRegex(ValueError, "Unknown key code"):
                focus.neighbor("diagonal")
            with self.assertRaises(TypeError):
                focus.move_focus(event)
            focus.invalidate()
            self.assertIsNone(focus.neighbor("right"))
            self.assertFalse(focus.move_focus("right"))
        with self.assertRaises(RuntimeError):
            focus.neighbor("right")

    def test_neighbor_respects_modal_scope_and_retires_pending_paste(self):
        root = [Region(1, 4, 0, 4, 1)]
        dialog = [Region(2, 0, 0, 4, 1, modal=True), Region(3, 8, 0, 4, 1, modal=True)]
        with Focus() as focus, Tidal(12, 1) as ui:
            focus.sync(ui, root)
            self.assertEqual(focus.sync(ui, root + dialog, modal=True), 2)
            decoder = Decoder()
            decoder.feed(b"\x1b[200~pending")
            self.assertTrue(focus.move_focus("right"))
            self.assertEqual(focus.current, 3)
            self.assertTrue(focus.move_focus("left"))
            paste, = decoder.feed(b"\x1b[201~")
            self.assertIsNone(focus.route(paste).target)
            self.assertEqual(focus.sync(ui, root), 1)
            self.assertIsNone(focus.neighbor("right"))

    def test_pointer_only_hint_keeps_editor_active(self):
        with Focus() as focus, Field("sea") as field, Tidal(12, 3) as ui:
            span, = ui.hints(0, 2, 12, [Hint("F1", "Help")]).spans
            hint = Region(2, span.x, 2, span.width, 1, capture=True, pointer_only=True)
            regions = [hint, Region(1, 0, 0, 12, 1), Region(3, 0, 1, 12, 1)]
            self.assertEqual(focus.sync(ui, regions), 1)
            self.assertEqual(focus.hit(0, 2), 2)
            self.assertEqual(focus.bounds(2), hint.area)
            self.assertFalse(focus.set(2))
            press = MouseEvent("left", "press", 1, 2)
            route = focus.route(press)
            self.assertEqual((route.target, route.captured, route.focused), (2, 2, 1))
            self.assertEqual(focus.sync(ui, regions), 1)
            self.assertEqual(focus.pressed, 2)
            move = focus.route(replace(press, kind="move", y=0))
            self.assertEqual((move.target, move.captured, move.inside), (2, 2, False))
            self.assertIsNone(focus.pressed)
            focus.route(replace(press, kind="move"))
            self.assertEqual(focus.pressed, 2)
            focus.route(replace(press, kind="release"))
            self.assertEqual((focus.confirmed, focus.current), (2, 1))
            for event in (KeyEvent("char", "s"), PasteEvent(b"ide")):
                self.assertEqual(focus.route(event).target, 1)
                self.assertEqual(field.handle(event), FieldResult.EDITED)
            self.assertEqual(field.text, "seaside")
            self.assertEqual(focus.route(KeyEvent("tab", shift=True)).focused, 3)
            self.assertEqual(focus.route(KeyEvent("tab")).focused, 1)

    def test_pointer_only_without_keyboard_owner(self):
        item = Region(2, 0, 0, 4, 1, pointer_only=True)
        click = MouseEvent("left", "press", 0, 0)
        with Tidal(4, 1) as ui, Focus() as focus:
            for capture in (False, True):
                targets = [replace(item, capture=capture)]
                self.assertIsNone(focus.sync(ui, targets))
                self.assertFalse(focus.set(2))
                for event in (KeyEvent("enter"), KeyEvent("char", " "), KeyEvent("tab")):
                    self.assertIsNone(focus.route(event).target)
                    self.assertIsNone(focus.current)
                    self.assertIsNone(focus.confirmed)
                route = focus.route(click)
                self.assertEqual(route.target, 2)
                self.assertEqual(route.captured, 2 if capture else None)
                self.assertIsNone(focus.sync(ui, targets))
                self.assertEqual(focus.pressed, 2 if capture else None)
                focus.route(replace(click, kind="release"))
                self.assertEqual(focus.confirmed, 2 if capture else None)
                self.assertIsNone(focus.current)
            with self.assertRaises(TypeError):
                focus.sync(ui, [replace(item, pointer_only=1)])
            self.assertIsNone(focus.hit(0, 0))

    def test_pointer_only_capture_cancel_and_recover_hover(self):
        first = Region(1, 0, 0, 8, 1)
        second = Region(2, 0, 1, 8, 1)
        hint = Region(3, 0, 2, 8, 1, pointer_only=True, capture=True)
        press = MouseEvent("left", "press", 2, 2)
        for loss in ("set", "remove", "modal", "hover"):
            with self.subTest(loss=loss), Tidal(8, 3) as ui, Focus() as focus:
                focus.sync(ui, [first, second, hint])
                focus.route(press)
                self.assertEqual(focus.pressed, 3)
                if loss == "set":
                    self.assertTrue(focus.set(2))
                elif loss == "remove":
                    self.assertEqual(focus.sync(ui, [second, hint]), 2)
                elif loss == "modal":
                    dialog = Region(4, 0, 2, 8, 1, capture=True, modal=True)
                    self.assertEqual(focus.sync(ui, [first, second, hint, dialog], modal=True), 4)
                else:
                    hover = focus.route(MouseEvent("none", "move", 2, 1))
                    self.assertEqual((hover.target, hover.focused, hover.captured), (2, 1, None))
                self.assertIsNone(focus.pressed)
                stale = focus.route(replace(press, kind="release"))
                self.assertTrue(stale.consumed)
                self.assertIsNone(stale.target)
                self.assertIsNone(focus.confirmed)

    def test_invalidate_blocks_input_and_preserves_modal_restore(self):
        root = [Region(1, 0, 0, 4, 1), Region(2, 4, 0, 4, 1, capture=True)]
        modal = root + [replace(r, id=r.id + 2, modal=True) for r in root]
        blocked = Route(None, None, None, True, False, 0, 0)
        with Focus() as focus, Tidal(8, 1) as ui:
            focus.invalidate()  # cannot make an unsynced router usable
            with self.assertRaises(RuntimeError):
                focus.route(KeyEvent("enter"))
            focus.sync(ui, root)
            self.assertTrue(focus.set(2))
            focus.route(KeyEvent("enter"))
            self.assertEqual(focus.confirmed, 2)
            focus.invalidate()
            focus.invalidate()
            self.assertIsNone(focus.current)
            self.assertIsNone(focus.confirmed)
            self.assertIsNone(focus.hit(4, 0))
            self.assertIsNone(focus.bounds(2))
            self.assertFalse(focus.set(1))
            for event in (KeyEvent("enter"), KeyEvent("tab"), KeyEvent("char", " "),
                          PasteEvent(b"ok"), FocusEvent(False), FocusEvent(True),
                          MouseEvent("left", "press", 5, 0), MouseEvent("left", "release", 5, 0)):
                self.assertEqual(focus.route(event), blocked)
                self.assertIsNone(focus.pressed)
                self.assertIsNone(focus.confirmed)
            with self.assertRaises(ValueError):
                focus.route(MouseEvent("left", "press", -1, 0))
            self.assertEqual(focus.sync(ui, modal, modal=True), 3)
            focus.route(KeyEvent("tab"))
            focus.invalidate()
            self.assertEqual(focus.sync(ui, modal, modal=True), 4)
            focus.invalidate()
            self.assertEqual(focus.sync(ui, root), 2)
            with ThreadPoolExecutor(1) as worker, self.assertRaises(RuntimeError):
                worker.submit(focus.invalidate).result()
            self.assertEqual(focus.current, 2)
        with self.assertRaises(RuntimeError):
            focus.invalidate()

    def test_invalidate_cancels_capture_and_late_paste_at_same_id(self):
        regions = [Region(1, 0, 0, 6, 1, capture=True)]
        press = MouseEvent("left", "press", 1, 0)
        with Focus() as focus, Tidal(6, 1) as ui:
            focus.sync(ui, regions)
            self.assertEqual(focus.route(press).captured, 1)
            self.assertEqual(focus.pressed, 1)
            focus.invalidate()
            self.assertIsNone(focus.pressed)
            focus.sync(ui, regions)
            self.assertIsNone(focus.route(replace(press, kind="release")).captured)
            self.assertIsNone(focus.confirmed)
            for started_before in (True, False):
                decoder = Decoder()
                if not started_before:
                    focus.invalidate()
                self.assertEqual(decoder.feed(b"\x1b[200~old"), [])
                if started_before:
                    focus.invalidate()
                self.assertEqual(focus.sync(ui, regions), 1)
                event, = decoder.feed(b" data\x1b[201~")
                self.assertEqual(event.data, b"old data")
                result = focus.route(event)
                self.assertIsNone(result.target)
                self.assertTrue(result.consumed)
                self.assertEqual(focus.route(PasteEvent(b"new")).target, 1)

    def test_invalidate_retires_a_dismissed_dialog_in_one_burst(self):
        base = [Region(1, 0, 0, 8, 1)]
        buttons = [Region(2, 0, 1, 4, 1, modal=True), Region(3, 4, 1, 4, 1, modal=True)]
        actions = []
        with Focus() as focus:
            def draw(ui):
                focus.sync(ui, base if actions else base + buttons, modal=not actions)

            def event(value):
                focus.route(value)
                if focus.confirmed in (2, 3):
                    actions.append(focus.confirmed)
                    focus.invalidate()
                    return Action.REDRAW

            with TestScreen(8, 2, draw, event) as scene:
                scene.feed(b"\r\t\r")  # Keep, then stale Tab + Discard
                self.assertEqual(actions, [2])
                self.assertEqual(focus.current, 1)
                scene.feed(b"\r")
                self.assertEqual(focus.confirmed, 1)

    def test_confirm_on_release_over_original_button(self):
        button = Region(1, 0, 0, 6, 1, capture=True)
        regions = [button, Region(2, 4, 0, 4, 1, capture=True)]
        press = MouseEvent("left", "press", 2, 0)
        release = replace(press, kind="release")
        with Focus() as focus, Tidal(8, 1) as ui:
            self.assertIsNone(focus.confirmed)
            self.assertIsNone(focus.pressed)
            focus.sync(ui, regions)
            focus.route(press)
            self.assertIsNone(focus.confirmed)
            self.assertEqual(focus.pressed, 1)
            focus.sync(ui, regions)
            self.assertEqual(focus.pressed, 1)
            # The pointer remains in the rectangle but the other button is on top.
            self.assertEqual(focus.route(replace(press, kind="move", x=5)).captured, 1)
            self.assertIsNone(focus.pressed)
            focus.route(replace(press, kind="move", x=0))
            self.assertEqual(focus.pressed, 1)
            focus.route(release)
            self.assertIsNone(focus.pressed)
            self.assertEqual(focus.confirmed, 1)
            focus.route(release)
            self.assertIsNone(focus.confirmed)
            focus.route(press)
            focus.route(replace(release, x=5))
            self.assertIsNone(focus.confirmed)
            self.assertIsNone(focus.pressed)
            # A new layer swallows a stale release, even after a keyboard confirmation.
            focus.route(press)
            focus.sync(ui, [button, replace(button, id=2)])
            focus.route(KeyEvent("enter"))
            self.assertEqual(focus.confirmed, 2)
            self.assertIsNone(focus.route(release).target)
            self.assertIsNone(focus.confirmed)
        for attr in ("pressed", "confirmed"):
            with self.assertRaises(RuntimeError):
                getattr(focus, attr)

    def test_keyboard_and_orphan_events_never_repeat_confirmation(self):
        with Focus() as focus, Tidal(8, 1) as ui:
            regions = [Region(1, 0, 0, 4, 1), Region(2, 4, 0, 4, 1)]
            focus.sync(ui, regions)
            stale, = Decoder().feed(b"\x1b[200~old\x1b[201~")
            focus.set(2)
            focus.route(KeyEvent("enter"))
            self.assertEqual(focus.confirmed, 2)
            # Python drops the paste begin when the old owner lost focus.
            self.assertIsNone(focus.route(stale).target)
            self.assertIsNone(focus.confirmed)
            focus.route(KeyEvent("char", " "))
            self.assertEqual(focus.confirmed, 2)
            focus.sync(ui, regions)
            self.assertIsNone(focus.confirmed)
            focus.route(KeyEvent("enter"))
            focus.set(1)
            self.assertIsNone(focus.confirmed)
            for event in (KeyEvent("enter", alt=True), KeyEvent("char", " ", shift=True),
                          MouseEvent("left", "press", 0, 0), MouseEvent("left", "release", 0, 0)):
                focus.route(event)
                self.assertIsNone(focus.pressed)
                self.assertIsNone(focus.confirmed)

    def test_cancel_button_hold_and_ignore_stale_release(self):
        button = Region(1, 0, 0, 6, 1, capture=True)
        press = MouseEvent("left", "press", 2, 0)
        release = replace(press, kind="release")
        with Focus() as focus, Tidal(8, 1) as ui:
            for interruption in (FocusEvent(False), KeyEvent("left"), PasteEvent(b" "),
                                 replace(button, x=1), replace(button, disabled=True)):
                with self.subTest(interruption=interruption):
                    focus.sync(ui, [button])
                    focus.route(press)
                    if isinstance(interruption, Region):
                        focus.sync(ui, [interruption])
                    else:
                        focus.route(interruption)
                    self.assertIsNone(focus.pressed)
                    focus.route(release)
                    self.assertIsNone(focus.confirmed)

    def test_streaming_decoder_routes_tab_before_paste(self):
        decoder = Decoder()
        data = bytearray(b"\t\x1b[200~new\x1b[201~")
        with Focus() as focus, Tidal(8, 2) as ui:
            focus.sync(ui, [Region(1, 0, 0, 8, 1), Region(2, 0, 1, 8, 1)])
            events = decoder.iter_feed(data)
            data.clear()
            self.assertEqual(focus.route(next(events)).focused, 2)
            event, = events
            self.assertEqual(event, PasteEvent(b"new"))
            self.assertEqual(focus.route(event).target, 2)
            # Eager lists have already begun their paste before a caller can route Tab.
            tab, event = decoder.feed(b"\t\x1b[200~new\x1b[201~")
            self.assertEqual(focus.route(tab).focused, 1)
            self.assertIsNone(focus.route(event).target)
        with ThreadPoolExecutor(1) as pool:
            events = decoder.iter_feed(b"ab")
            self.assertEqual(next(events), KeyEvent("char", "a"))
            with self.assertRaises(RuntimeError):
                pool.submit(next, events).result()

    def test_read_boundaries_once_per_valid_feed_and_optional_on_legacy(self):
        seen = []
        lib = tidal._library(None)
        with TestScreen(8, 2, lambda ui: None, seen.append) as screen:
            with patch.object(lib, "tidal_parser_begin_read", wraps=lib.tidal_parser_begin_read) as begin, \
                    patch.object(lib, "tidal_parser_end_read", wraps=lib.tidal_parser_end_read) as end:
                screen.feed(b"")
                with self.assertRaises(ValueError):
                    screen.feed(b"x" * 65537)
                screen.feed(bytearray(b"ab"))
                screen.timeout()
                screen.send(KeyEvent("tab"))
                begin.assert_called_once()
                end.assert_called_once_with(*begin.call_args.args)
            with patch.object(lib, "tidal_parser_begin_read", return_value=0), self.assertRaises(RuntimeError):
                screen.feed(b"!")
            with patch.object(lib, "tidal_parser_begin_read", None), patch.object(lib, "tidal_parser_end_read", None):
                screen.feed(b"\x1b[20")
                screen.feed(b"0~ok\x1b[201~")
        self.assertEqual(seen, [KeyEvent("char", "a"), KeyEvent("char", "b"), KeyEvent("tab"), PasteEvent(b"ok")])

    def test_tab_preceding_a_split_paste_selects_its_owner(self):
        seen = []

        def draw(ui):
            focus.sync(ui, [Region(1, 0, 0, 8, 1), Region(2, 0, 1, 8, 1)])

        def receive(event):
            target = focus.route(event).target
            if target:
                seen.append((event, target))
            return Action.REDRAW

        with Focus() as focus, TestScreen(8, 2, draw, receive) as screen:
            screen.feed(b"\t\x1b[200")
            self.assertEqual(focus.current, 2)
            screen.feed(b"~ok\x1b[201~\r")
            self.assertEqual(seen, [(PasteEvent(b"ok"), 2), (KeyEvent("enter"), 2)])
            seen.clear()

            screen.feed(b"\t\x1b[200")
            self.assertEqual(focus.current, 1)
            self.assertTrue(focus.set(2))
            screen.feed(b"~old\x1b[201~\r!")
            self.assertEqual(seen, [(KeyEvent("char", "!"), 2)])

    def test_redraw_after_a_read_can_replace_the_paste_owner(self):
        owner = 1
        seen = []

        def draw(ui):
            focus.sync(ui, [Region(owner, 0, 0, 8, 1)])

        def receive(event):
            nonlocal owner
            seen.append((event, focus.route(event).target))
            owner = 2
            return Action.REDRAW

        with Focus() as focus, TestScreen(8, 1, draw, receive) as screen:
            screen.feed(b"x\x1b[20")
            self.assertEqual(focus.current, 2)
            screen.feed(b"0~old\x1b[201~\r!")
            self.assertEqual(seen, [(KeyEvent("char", "x"), 1), (KeyEvent("char", "!"), 2)])

    def test_split_paste_opener_tracks_owner_across_reflow(self):
        opener = b"\x1b[200~"
        seen = []

        def draw(ui):
            focus.sync(ui, [Region(owner, 0, 0, ui.width, 1)])

        def receive(event):
            seen.append((event, focus.route(event).target, focus.confirmed))

        for cut in range(1, len(opener)):
            owner = 1
            with self.subTest(cut=cut), Focus() as focus, TestScreen(
                    80, 24, draw, receive, on_wake=lambda: Action.REDRAW, focused_input=True) as screen:
                screen.feed(opener[:cut])
                screen.resize(40, 5)
                screen.feed(opener[cut:] + b"ok\x1b[201~")
                self.assertEqual(seen, [(PasteEvent(b"ok"), 1, None)])
                seen.clear()

                screen.feed(opener[:cut])
                owner = 2
                screen.resize(80, 24)
                screen.feed(opener[cut:] + b"OLD\r\x03\x1b[201~\r\n")
                self.assertEqual(seen, [])
                screen.feed(b"\r")
                self.assertEqual(seen, [(KeyEvent("enter"), 2, 2)])
                seen.clear()

                screen.feed(opener[:cut])
                focus.invalidate()
                screen.wake()
                screen.feed(opener[cut:] + b"old\x1b[201~\r" + opener + b"new\x1b[201~")
                self.assertEqual(seen, [(PasteEvent(b"new"), 2, None)])
                seen.clear()

    def test_split_click_submit_follows_read_and_inline_boundaries(self):
        prefix = b"\x1b[<0;1;1"
        release = prefix + b"m"
        enter = (KeyEvent("enter"), 2, 2)

        def draw(ui):
            owner = 1 if ui.width == 80 else 2
            focus.sync(ui, [Region(owner, 0, 0, ui.width, 1, capture=True)])

        def receive(event):
            seen.append((event, focus.route(event).target, focus.confirmed))

        for rows in (0, 2):
            for guarded in (False, True):
                seen = []
                adjacent = [enter, enter] if rows else []
                with self.subTest(rows=rows, guarded=guarded), Focus() as focus, TestScreen(
                        80, 24, draw, receive, inline_rows=rows, focused_input=guarded) as screen:
                    screen.feed(prefix)
                    screen.resize(40, 5)
                    screen.feed(b"M\r\n")
                    self.assertEqual(seen, adjacent)
                    seen.clear()
                    screen.feed(b"\r")
                    self.assertEqual(seen, [enter])
                    seen.clear()
                    screen.feed(release + b"\r\n!")
                    self.assertEqual(seen, adjacent + [(KeyEvent("char", "!"), 2, None)])
                    seen.clear()

                    screen.feed(prefix)
                    screen.resize(30, 4)
                    screen.feed(b"M" + release + b"\r\n")
                    self.assertEqual(seen, adjacent)
                    seen.clear()
                    screen.feed(prefix)
                    screen.resize(20, 3)
                    screen.feed(b"M\x1b[13;5u" + release + b"x\r")
                    self.assertEqual(seen, [(KeyEvent("enter", ctrl=True), 2, None),
                                            (KeyEvent("char", "x"), 2, None), enter])

    def test_split_mouse_across_stable_and_invalidated_redraw(self):
        press, release = b"\x1b[<0;1;1M", b"\x1b[<0;1;1m"
        seen = []

        def draw(ui):
            focus.sync(ui, [Region(2, 0, 0, ui.width, 1, capture=True)])

        def receive(event):
            focus.route(event)
            seen.append((event, focus.confirmed))

        def wake():
            if invalidate:
                focus.invalidate()
            return Action.REDRAW

        with Focus() as focus, TestScreen(40, 5, draw, receive, on_wake=wake) as screen:
            for invalidate in (False, True):
                screen.feed(press[:-1])
                screen.wake()
                screen.feed(press[-1:] + release + b"!")
                click = [(MouseEvent("left", "press", 0, 0), None),
                         (MouseEvent("left", "release", 0, 0), 2)]
                self.assertEqual(seen, ([] if invalidate else click) + [(KeyEvent("char", "!"), None)])
                seen.clear()

    def test_paste_keeps_its_original_owner(self):
        seen = []

        def draw(ui):
            focus.sync(ui, [Region(1, 0, 1, ui.width, 1), Region(2, 0, 0, ui.width, 1)])

        def receive(event):
            route = focus.route(event)
            if isinstance(event, PasteEvent):
                seen.append((event, route.target))
                self.assertEqual(route.consumed, route.target is None)
            return Action.REDRAW

        with Focus() as focus, TestScreen(8, 2, draw, receive) as screen:
            screen.feed(b"\x1b[200~note")
            screen.resize(8, 1)
            self.assertIsNone(focus.current)
            screen.feed(b"\x1b[201~")
            self.assertEqual(seen.pop(), (PasteEvent(b"note"), None))

            screen.send(KeyEvent("tab"))
            self.assertEqual(focus.current, 2)
            screen.feed(b"\x1b[200~title")
            screen.resize(12, 2)
            self.assertTrue(focus.set(2))
            screen.feed(b"\x1b[201~")
            self.assertEqual(seen.pop(), (PasteEvent(b"title"), 2))

            # Route a Tab before the next paste, including in one input burst.
            screen.feed(b"\t\x1b[200~ok\x1b[201~\x1b[200~stale")
            self.assertEqual(seen.pop(), (PasteEvent(b"ok"), 1))
            screen.resize(12, 1)
            screen.resize(12, 2)
            self.assertTrue(focus.set(1))
            screen.feed(b"\x1b[201~")
            self.assertEqual(seen.pop(), (PasteEvent(b"stale"), None))
            screen.feed(b"\x1b[200~before")
            screen.send(KeyEvent("tab"))
            screen.send(KeyEvent("tab"))
            self.assertEqual(focus.current, 1)
            screen.feed(b"\x1b[201~")
            self.assertEqual(seen.pop(), (PasteEvent(b"before"), None))
            screen.send(PasteEvent(b"now"))
            self.assertEqual(seen.pop(), (PasteEvent(b"now"), 1))

    def test_paste_crossing_scopes_and_typed_truncation(self):
        decoder = Decoder()
        seen = []
        region = Region(1, 0, 0, 8, 1)
        with Focus() as focus, Tidal(8, 1) as ui:
            focus.sync(ui, [region])
            decoder.feed(b"\x1b[200~word")
            focus.sync(ui, [replace(region, modal=True)], modal=True)
            focus.sync(ui, [region])
            event, = decoder.feed(b"\x1b[201~")
            self.assertEqual(astuple(event), (b"word", False))
            self.assertEqual(focus.route(event), Route(None, 1, None, True, False, 0, 0))
            with TestScreen(8, 1, lambda ui: None, seen.append, max_paste_bytes=2) as screen:
                screen.send(event)
            self.assertEqual(seen, [PasteEvent(b"wo", True)])
            self.assertIsNone(focus.route(seen[0]).target)

    @unittest.skipUnless(sys.platform in ("linux", "darwin"), "Requires a POSIX PTY")
    def test_paste_during_focus_change_terminal(self):
        import subprocess
        from pathlib import Path

        script = r"""
import fcntl, os, struct, termios
from tidal import Action, App, Focus, PasteEvent, Region
master, slave = os.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 3, 12, 0, 0))
os.dup2(slave, 0)
os.dup2(slave, 1)
before = termios.tcgetattr(slave)
seen = []
def draw(ui):
    focus.sync(ui, [Region(1, 0, 0, 12, 1), Region(2, 0, 1, 12, 1)])
    os.write(master, b"\x1b[200~old")
def tick():
    # Synchronize on actual input, not a sleep or assumed PTY latency.
    if app._events.paste == b"old" and focus.current == 1:
        assert focus.set(2)
        os.write(master, b"\x1b[201~\x1b[200~new\x1b[201~")
def receive(event):
    route = focus.route(event)
    seen.append((event, route.target, route.consumed))
    if len(seen) == 2:
        return Action.QUIT
with Focus() as focus, App(tick_ms=10) as app:
    app.run(draw, receive, on_tick=tick)
assert termios.tcgetattr(slave) == before
assert seen == [(PasteEvent(b"old"), None, True), (PasteEvent(b"new"), 2, False)], seen
"""
        flag = "-I" if sys.flags.isolated else "-E"
        subprocess.run([sys.executable, flag, "-c", script], cwd=Path(tidal.__file__).parent,
                       check=True, timeout=10)

    def test_clip_capture_and_hit_order(self):
        with Focus(4) as focus, Tidal(20, 5) as ui:
            self.assertIsNone(focus.hit(0, 0))
            regions = [Region(1, 0, 0, 20, 5), Region(2, 3, 1, 10, 2, disabled=True),
                       Region(3, 12, 2, 30, 5, capture=True), Region(4, 0, 9, 1, 1)]
            self.assertEqual(focus.sync(ui, regions), 1)
            self.assertIsNone(focus.bounds(2))
            self.assertIsNone(focus.bounds(4))
            self.assertEqual(focus.bounds(3), (12, 2, 8, 3))
            self.assertFalse(focus.set(2))
            self.assertIsNone(focus.hit(5, 1))
            self.assertIsNone(focus.hit(20, 2))
            self.assertIsNone(focus.hit(0xFFFFFFFF, 0xFFFFFFFF))
            self.assertEqual(focus.hit(12, 2), 3)
            self.assertEqual(focus.current, 1)
            self.assertIsNone(focus.route(MouseEvent("left", "press", 5, 1)).target)
            self.assertEqual(focus.route(MouseEvent("left", "press", 12, 2)),
                             Route(3, 3, 3, True, True, 0, 0))
            self.assertEqual(focus.hit(0, 0), 1)
            self.assertEqual(focus.current, 3)
            move = MouseEvent("left", "move", 0, 10)
            self.assertEqual(focus.route(move), Route(3, 3, 3, False, False, 0, 2))
            self.assertIsNone(focus.route(FocusEvent(False)).captured)
            self.assertIsNone(focus.route(move).target)
            self.assertEqual(focus.route(PasteEvent(b"data")).target, 3)
            # The last region now covers the whole screen, including ID 3.
            self.assertEqual(focus.sync(ui, reversed(regions)), 1)
            self.assertFalse(focus.set(3))
            self.assertIsNone(focus.bounds(3))
            self.assertEqual(focus.route(KeyEvent("enter")).target, 1)
            self.assertEqual(focus.route(MouseEvent("left", "press", 12, 2)).target, 1)

    def test_sync_path_restores_each_dialog_and_root(self):
        root = [Region(10, 0, 0, 8, 1), Region(11, 8, 0, 8, 1)]
        review = [Region(20, 0, 1, 8, 1, modal=True), Region(21, 8, 1, 8, 1, modal=True)]
        help_button = Region(30, 0, 2, 8, 1, modal=True)
        with Focus(4) as focus, Tidal(16, 3) as ui:
            self.assertEqual(focus.sync_path(ui, root, []), 10)
            self.assertEqual(focus.route(KeyEvent("tab")).focused, 11)
            self.assertEqual(focus.sync_path(ui, root + review, [7]), 20)
            self.assertEqual(focus.route(KeyEvent("tab")).focused, 21)
            focus.invalidate()
            self.assertIsNone(focus.route(KeyEvent("enter")).target)
            self.assertEqual(focus.sync_path(ui, [help_button], iter([7, 9])), 30)
            self.assertIsNone(focus.hit(8, 1))
            self.assertIsNone(focus.sync_path(ui, root, [7, 9]))
            self.assertTrue(focus.route(KeyEvent("enter")).consumed)
            self.assertIsNone(focus.confirmed)
            self.assertEqual(focus.sync_path(ui, review, [7]), 21)
            self.assertEqual(focus.sync(ui, root), 11)
            self.assertEqual(focus.sync_path(ui, review, [7]), 20)

    def test_sync_path_replacements_cancel_old_press_and_partial_paste(self):
        dialog = [Region(1, 0, 0, 8, 1, modal=True, capture=True)]
        press = MouseEvent("left", "press", 0, 0)
        decoder = Decoder()
        with Focus() as focus, Tidal(8, 1) as ui:
            for replacement in ([7, 9], [7, 10], [8, 9]):
                path = [7, 9]
                focus.sync_path(ui, dialog, path)
                focus.route(press)
                decoder.feed(b"\x1b[200~text")
                path[:] = replacement
                focus.sync_path(ui, dialog, path)
                same = replacement == [7, 9]
                self.assertEqual(focus.pressed, 1 if same else None)
                focus.route(replace(press, kind="release"))
                self.assertEqual(focus.confirmed, 1 if same else None)
                paste, = decoder.feed(b"\x1b[201~")
                self.assertEqual(focus.route(paste).target, 1 if same else None)

            focus.sync(ui, dialog, modal=True)
            decoder.feed(b"\x1b[200~text")
            focus.sync_path(ui, dialog, (1,))
            paste, = decoder.feed(b"\x1b[201~")
            self.assertEqual(focus.route(paste).target, 1)

    def test_sync_path_bounds_and_rejection_clear_history(self):
        class Scope(IntEnum):
            LAST = 0xFFFFFFFF

        def too_many():
            yield from range(1, 18)
            self.fail("Read beyond the first excess ID")

        def broken():
            raise LookupError("iterator failed")
            yield

        root = [Region(1, 0, 0, 4, 1), Region(2, 4, 0, 4, 1)]
        dialog = Region(1, 0, 0, 4, 1, modal=True, capture=True)
        with Focus(2) as focus, Tidal(8, 1) as ui:
            for path, regions, error in (
                ([0], [dialog], ValueError), ([1 << 32], [dialog], ValueError),
                ([1, 2, 1], [dialog], ValueError), ([True], [dialog], TypeError),
                (None, [dialog], TypeError), (too_many(), [dialog], ValueError),
                (broken(), [dialog], LookupError), ([1], broken(), LookupError),
                ([], [dialog], ValueError), ([1], [dialog, dialog], ValueError),
            ):
                with self.subTest(path=path):
                    self.assertEqual(focus.sync(ui, root), 1)
                    focus.set(2)
                    self.assertEqual(focus.sync_path(ui, [dialog], [*range(1, 16), Scope.LAST]), 1)
                    focus.route(MouseEvent("left", "press", 0, 0))
                    with self.assertRaises(error):
                        focus.sync_path(ui, regions, path)
                    self.assertIsNone(focus.current)
                    self.assertIsNone(focus.pressed)
                    self.assertIsNone(focus.hit(0, 0))
                    with self.assertRaises(RuntimeError):
                        focus.route(KeyEvent("enter"))
            with self.assertRaises(TypeError):
                focus.sync(ui, [dialog], modal=1)

    def test_sync_path_does_not_retain_screen(self):
        with Focus() as focus:
            ui = Tidal(8, 1)
            screen = weakref.ref(ui)
            focus.sync_path(ui, [Region(1, 0, 0, 8, 1, modal=True)], [7])
            del ui
            self.assertIsNone(screen())
            self.assertIsNone(focus.current)

    def test_sync_path_optional_on_boolean_library(self):
        lib = tidal._library(None)

        class Legacy:
            def __getattr__(self, name):
                if name == "tidal_focus_sync_path":
                    raise AttributeError(name)
                return getattr(lib, name)

        region = Region(1, 0, 0, 8, 1)
        with patch("tidal._library", return_value=Legacy()), Tidal(8, 1) as ui, Focus() as focus:
            self.assertEqual(focus.sync(ui, [region]), 1)
            self.assertEqual(focus.sync(ui, [replace(region, modal=True)], modal=True), 1)
            with self.assertRaisesRegex(NotImplementedError, "Rebuild Tidal.*sync_path"):
                focus.sync_path(ui, [region], [7, 9])
            self.assertIsNone(focus.current)
            with self.assertRaises(RuntimeError):
                focus.route(KeyEvent("enter"))
            self.assertEqual(focus.sync(ui, [region]), 1)

    def test_modal_restores_focus_and_blocks_fallback(self):
        root = [Region(1, 0, 0, 8, 1), Region(2, 0, 1, 8, 1)]
        dialog = [Region(3, 0, 3, 8, 1, modal=True), Region(4, 8, 3, 8, 1, modal=True)]
        with Focus() as focus, Tidal(20, 6) as ui:
            focus.sync(ui, root)
            self.assertTrue(focus.set(2))
            self.assertEqual(focus.sync(ui, root + dialog, modal=True), 3)
            self.assertIsNone(focus.hit(1, 0))
            self.assertEqual(focus.hit(8, 3), 4)
            self.assertFalse(focus.set(1))
            self.assertIsNone(focus.bounds(2))
            self.assertIsNone(focus.route(MouseEvent("left", "press", 0, 0)).target)
            self.assertEqual(focus.route(KeyEvent("tab", shift=True)).focused, 4)
            self.assertEqual(focus.route(KeyEvent("tab", ctrl=True)).target, 4)
            self.assertEqual(focus.route(KeyEvent("enter")), Route(4, 4, None, True, False, 0, 0))
            self.assertIsNone(focus.sync(ui, root, modal=True))
            self.assertTrue(focus.route(PasteEvent(b"blocked")).consumed)
            self.assertEqual(focus.sync(ui, root), 2)

    def test_invalid_frame_stops_routing_until_resync(self):
        for capacity in (0, 1025):
            with self.assertRaises(ValueError):
                Focus(capacity)
        with Focus(2) as focus, Tidal(10, 5) as ui:
            region = Region(0xFFFFFFFF, 0, 0, 5, 1)
            for invalid in ([region, region], [region] * 3, [Region(0, 0, 0, 5, 1)],
                            [Region(1, 0, 0, 5, 1, modal=True)], [Region(1, -1, 0, 1, 1)]):
                self.assertEqual(focus.sync(ui, [region]), region.id)
                with self.assertRaises(ValueError):
                    focus.sync(ui, invalid)
                focus.invalidate()  # failed sync still requires a valid sync
                self.assertIsNone(focus.current)
                self.assertIsNone(focus.hit(0, 0))
                with self.assertRaises(RuntimeError):
                    focus.route(KeyEvent("enter"))
            self.assertEqual(focus.sync(ui, [region]), region.id)
            with self.assertRaises(TypeError):
                copy.copy(focus)
            with ThreadPoolExecutor(1) as pool:
                with self.assertRaises(RuntimeError):
                    pool.submit(focus.close).result()
                with self.assertRaises(RuntimeError):
                    pool.submit(focus.hit, 1, 0).result()
            with self.assertRaises(ValueError):
                focus.hit(-1, 0)
            with self.assertRaises(TypeError):
                focus.hit(1, True)
        focus.close()
        with self.assertRaises(RuntimeError):
            focus.hit(0, 0)
        with self.assertRaises(RuntimeError):
            focus.bounds(1)

    def test_routed_controls_in_headless_app(self):
        with TextArea("ab") as editor, Focus() as focus:
            def draw(ui):
                ui.clear()
                selected = focus.sync(ui, [Region(1, 0, 0, 8, 1), Region(2, 0, 1, 8, 1)])
                editor.draw(ui, 0, 0, 8, 1, focused=selected == 1)
                ui.button(0, 1, 8, 1, "Done", focused=selected == 2)

            def event(e):
                route = focus.route(e)
                if route.target == 1:
                    editor.handle(e)
                if route.target == 2 and e == KeyEvent("enter"):
                    return Action.QUIT
                return Action.REDRAW

            with TestScreen(8, 2, draw, event) as scene:
                scene.feed(b"\t")
                self.assertEqual(focus.current, 2)
                scene.feed(b"\033[<0;1;1M\033[<0;1;1m")
                scene.feed(b"\033[200~x\033[201~")
                scene.assert_snapshot("xab     \n  Done  ")
                scene.feed(b"\033[Z\r")
                self.assertTrue(scene.done)
