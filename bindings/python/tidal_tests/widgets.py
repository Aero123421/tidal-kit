"""Widget behavior, headless input and snapshots."""
import copy
import sys
import unittest
import weakref
from concurrent.futures import ThreadPoolExecutor
from dataclasses import replace

from tidal import (
    Action, Attr, Choice, Command, CommandPalette, Edit, Field, FieldResult, FilterIndex,
    Focus, FocusEvent, KeyEvent, MouseEvent, PasteEvent, Picker, Region, TestScreen, TextArea,
    TextAreaState, Theme, Tidal, VirtualList, find,
)


class TestWidgets(unittest.TestCase):
    def test_save_revision_after_continued_edits(self):
        from tempfile import TemporaryDirectory
        from pathlib import Path

        undo, redo = KeyEvent("char", "z", ctrl=True), KeyEvent("char", "y", ctrl=True)
        with TextArea("draft") as editor, TemporaryDirectory() as directory, ThreadPoolExecutor(1) as pool:
            self.assertFalse(editor.modified)
            initial = editor.revision
            self.assertGreater(initial, 0)
            editor.insert(" 海")
            revision, text = editor.revision, editor.text
            self.assertTrue(editor.modified)
            self.assertNotEqual(initial, revision)
            path = Path(directory) / "note.txt"
            write = pool.submit(path.write_bytes, text.encode())
            editor.insert("!")
            latest = editor.revision
            self.assertEqual(write.result(), len(text.encode()))
            editor.mark_saved(revision)
            self.assertEqual((editor.revision, editor.text, editor.modified), (latest, "draft 海!", True))
            editor.handle(undo)
            self.assertEqual((editor.revision, editor.modified), (revision, False))
            self.assertEqual(editor.text.encode(), path.read_bytes())
            editor.handle(undo)
            self.assertEqual((editor.revision, editor.modified), (initial, True))
            editor.handle(redo)
            self.assertEqual((editor.revision, editor.modified), (revision, False))
            editor.handle(redo)
            self.assertEqual((editor.revision, editor.modified), (latest, True))
            editor.mark_saved()
            self.assertFalse(editor.modified)
            with self.assertRaisesRegex(RuntimeError, "creating thread"):
                pool.submit(editor.mark_saved, revision).result()
            self.assertFalse(editor.modified)
        with self.assertRaises(RuntimeError):
            _ = editor.revision

    def test_revision_tokens_expire_only_after_successful_set(self):
        with TextArea("a", max_bytes=2) as editor:
            initial = editor.revision
            editor.insert("b")
            edited = editor.revision
            with self.assertRaises(ValueError):
                editor.text = "abc"
            editor.mark_saved(edited)
            self.assertFalse(editor.modified)
            editor.text = "ab"
            current = editor.revision
            self.assertNotIn(current, (initial, edited))
            self.assertFalse(editor.modified)
            for invalid in (0, initial, edited, -1, (1 << 32) + current, 1 << 64, (1 << 64) + current):
                with self.assertRaises(ValueError):
                    editor.mark_saved(invalid)
            for bad in (True, 1.0, "1"):
                with self.assertRaises(TypeError):
                    editor.mark_saved(bad)
            self.assertEqual((editor.revision, editor.modified), (current, False))
            editor.handle(KeyEvent("char", "z", ctrl=True))
            self.assertEqual(editor.text, "ab")

    def test_search_wrap_fold_and_direction(self):
        with TextArea("Kſ\r\n海e\u0301 ks") as editor:
            start = editor.revision
            self.assertFalse(editor.find("ks", wrap=False))
            self.assertTrue(editor.find("ks", ignore_case=True))
            self.assertEqual(editor.selected_text, "Kſ")
            self.assertEqual(editor.state, TextAreaState(0, 2, 2, 0, 5))
            self.assertTrue(editor.find(b"ks"))
            self.assertEqual(editor.selected_text, "ks")
            self.assertFalse(editor.find("ks", backward=True, wrap=False))
            self.assertTrue(editor.find("E", backward=True, ignore_case=True, wrap=False))
            self.assertEqual(editor.selected_text, "e\u0301")
            self.assertEqual(editor.state, TextAreaState(1, 2, 2, 10, 13))
            self.assertTrue(editor.find(b"\n", backward=True))
            self.assertEqual(editor.selected_text, "\r\n")
            self.assertEqual(editor.state, TextAreaState(0, 2, 2, 5, 7))
            self.assertTrue(editor.find("ks", backward=True, ignore_case=True))
            self.assertEqual(editor.state, TextAreaState(0, 0, 2, 0, 5))
            self.assertTrue(editor.find("ks", backward=True))
            self.assertEqual(editor.selected_text, "ks")
            self.assertEqual((editor.revision, editor.modified), (start, False))

    def test_find_miss_or_error_preserves_drag_and_selection(self):
        with TextArea("abcdef") as editor, Tidal(8, 1) as ui:
            editor.draw(ui)
            editor.handle(MouseEvent("left", "press", 1, 0))
            editor.handle(MouseEvent("left", "move", 3, 0))
            before = editor.state
            self.assertEqual(editor.selected_text, "bc")
            for query in ("", b"XY", "é" * 256):
                self.assertFalse(editor.find(query))
            for invalid in (b"\xff", "é" * 257, b"x" * 513):
                with self.assertRaises(ValueError):
                    editor.find(invalid)
            for name in ("backward", "ignore_case", "wrap"):
                with self.assertRaises(TypeError):
                    editor.find("x", **{name: 1})
            with self.assertRaises(TypeError):
                editor.find(None)
            self.assertEqual(editor.state, before)
            self.assertEqual(editor.handle(MouseEvent("left", "release", 5, 0)), Edit.MOVED)
            self.assertEqual(editor.selected_text, "bcde")
            editor.handle(MouseEvent("left", "press", 0, 0))
            self.assertTrue(editor.find("cd"))
            self.assertEqual(editor.handle(MouseEvent("left", "release", 4, 0)), Edit.IGNORED)
            self.assertEqual(editor.selected_text, "cd")
            editor.insert("X")
            self.assertEqual(editor.text, "abXef")
            editor.handle(KeyEvent("char", "z", ctrl=True))
            self.assertEqual(editor.selected_text, "cd")
            self.assertFalse(editor.modified)

    def test_edit_and_undo_unicode_selection(self):
        original = "A\r\n海e\u0301"
        with TextArea(original, max_bytes=32) as editor:
            self.assertEqual(editor.handle(KeyEvent("left", shift=True)), Edit.MOVED)
            self.assertEqual(editor.state, TextAreaState(1, 2, 2, 6, 9))
            editor.insert("!")
            self.assertEqual(editor.text, "A\r\n海!")
            self.assertEqual(editor.handle(KeyEvent("char", "z", ctrl=True)), Edit.EDITED)
            self.assertEqual(editor.text, original)
            editor.text = "draft"
            editor.handle(KeyEvent("char", "z", ctrl=True))
            self.assertEqual(editor.text, "draft")

    def test_paste_is_atomic(self):
        with TextArea("a", max_bytes=8) as editor:
            self.assertEqual(editor.handle(PasteEvent("海\r\n\r".encode())), Edit.EDITED)
            self.assertEqual(editor.text, "a海\r\n\n")
            for event in (PasteEvent(b"x", True), PasteEvent(b"\xff"), PasteEvent(b"\x03"),
                          PasteEvent(b"full"), KeyEvent("char", "海")):
                self.assertEqual(editor.handle(event), Edit.REJECTED)
            with self.assertRaises(ValueError):
                editor.text = "\x1b"
            with self.assertRaises(ValueError):
                editor.insert("long")
            self.assertEqual(editor.text, "a海\r\n\n")
            editor.handle(KeyEvent("char", "z", ctrl=True))
            self.assertEqual(editor.text, "a")

    def test_select_a_search_result_without_splitting_a_display_glyph(self):
        for kind in Field, TextArea:
            with kind("海e\u0301岸") as editor:
                start, end = find(editor.text, "E")
                editor.select_bytes(end, start)
                before = editor.state
                self.assertEqual(editor.selected_text, "e\u0301")
                for bad in (1, 2, 5, -1, 10, 1 << 32):
                    with self.assertRaises(ValueError):
                        editor.select_bytes(bad)
                    with self.assertRaises(ValueError):
                        editor.select_bytes(0, bad)
                with self.assertRaises(TypeError):
                    editor.select_bytes(False)
                self.assertEqual(editor.state, before)
                editor.insert("辺")
                self.assertEqual(editor.text, "海辺岸")
                self.assertEqual(editor.selected_text, "")
                if kind is TextArea:
                    editor.handle(KeyEvent("char", "z", ctrl=True))
                    self.assertEqual(editor.state, before)
                    self.assertEqual(editor.selected_text, "e\u0301")

    def test_move_to_display_columns_and_preserve_crlf(self):
        with TextArea("a海\r\ne\u0301\t東京") as editor:
            editor.select_bytes(5)
            self.assertEqual(editor.state, TextAreaState(0, 3, 2, 4, 4))
            editor.move_to(1, 3, extend=True)
            self.assertEqual(editor.selected_text, "\r\ne\u0301")
            editor.move_to(0, 2)
            self.assertEqual(editor.state.column, 1)
            editor.move_to(1 << 64, 1 << 64, extend=True)
            self.assertEqual(editor.selected_text, "海\r\ne\u0301\t東京")
            with self.assertRaises(ValueError):
                editor.move_to(-1, 0)
            with self.assertRaises(TypeError):
                editor.move_to(0, False)
            with self.assertRaises(TypeError):
                editor.move_to(0, 1, extend=1)
            self.assertEqual(editor.state.column, 8)

    def test_textarea_absolute_mouse_and_clip(self):
        with TextArea("abc\ndef") as editor, Tidal(14, 6) as ui:
            editor.draw(ui, 2, 1, 8, 3, theme=Theme(accent=0xFFCC00))
            for kind, x in (("press", 3), ("move", 5), ("release", 5)):
                editor.handle(MouseEvent("left", kind, x, 1))
            editor.insert("X")
            self.assertEqual(editor.text, "aX\ndef")
            ui.resize(1, 1)
            editor.draw(ui)
            ui.resize(10, 3)
            editor.draw(ui, focused=False)
            self.assertIn("aX", ui.snapshot())
            self.assertIn("def", ui.snapshot())

    def test_textarea_click_never_replaces_text_after_horizontal_scrolling(self):
        for redraw in (False, True):
            with TextArea("abc\nabcdefghij") as editor, Tidal(5, 2) as ui:
                editor.draw(ui)
                editor.handle(MouseEvent("left", "press", 0, 0))
                if redraw:
                    editor.draw(ui)
                    editor.handle(MouseEvent("left", "move", 0, 0))
                self.assertEqual(editor.handle(MouseEvent("none", "release", 0, 0)), Edit.MOVED)
                self.assertEqual(editor.state, TextAreaState(0, 3, 2, 3, 3))
                editor.handle(KeyEvent("char", "Y"))
                self.assertEqual(editor.text, "abcY\nabcdefghij")

    def test_textarea_paste_ends_drag_even_on_rejection(self):
        for event in (PasteEvent(b""), PasteEvent(b"", True), PasteEvent(b"\xff"),
                      PasteEvent(b"\0\r"), PasteEvent(b"too long"), PasteEvent(b"!", True)):
            with TextArea("abcde", max_bytes=6) as editor, Tidal(6, 1) as ui:
                editor.draw(ui)
                editor.handle(MouseEvent("left", "press", 1, 0))
                self.assertEqual(editor.handle(event), Edit.IGNORED if event == PasteEvent(b"") else Edit.REJECTED)
                self.assertEqual(editor.handle(MouseEvent("left", "release", 4, 0)), Edit.IGNORED)
                editor.insert("!")
                self.assertEqual(editor.text, "a!bcde")

    def test_backwards_selection_and_plain_caret_survive_narrow_layout(self):
        for control in (Field, TextArea):
            for width in (1, 6):
                with control("a海") as editor, Tidal(width, 1) as ui:
                    for selected in (True, False):
                        editor.text = "a海"
                        editor.handle(KeyEvent("left", shift=selected))
                        editor.draw(ui)
                        attrs = ui.cell_at(0 if width == 1 else 1, 0).attrs
                        self.assertTrue(attrs & Attr.REVERSE)
                        self.assertEqual(bool(attrs & Attr.UNDERLINE), selected)

    def test_filter_drag_edits_only_the_query_and_reranks_on_commit(self):
        labels = ["Save", "Send"]
        for create in (lambda: Picker(labels), lambda: CommandPalette([Command(s) for s in labels])):
            with create() as p, Tidal(18, 6) as screen:
                self.assertEqual(p.handle(PasteEvent(b"Save")), Choice.CHANGED)
                p.draw(screen, 2, 1, 14, 4)
                self.assertEqual(p.handle(MouseEvent("left", "press", 3, 1)), Choice.CHANGED)
                p.draw(screen, 2, 1, 14, 4)
                self.assertEqual(p.handle(MouseEvent("none", "release", 6, 3)), Choice.CHANGED)
                self.assertEqual((p.query, p.selected), ("Save", 0))
                self.assertEqual(p.handle(PasteEvent(b"end")), Choice.CHANGED)
                self.assertEqual((p.query, p.selected), ("Send", 1))
                self.assertEqual(p.handle(KeyEvent("enter")), Choice.CHOSEN)

    def test_picker_duplicate_labels_and_rejected_paste(self):
        with Picker(["abc", "海", "xyz", "海"]) as p, Tidal(20, 7) as ui:
            self.assertEqual(p.handle(PasteEvent("海".encode())), Choice.CHANGED)
            self.assertEqual((p.query, p.count, p.selected), ("海", 2, 1))
            p.draw(ui, 2, 2)
            self.assertEqual(p.handle(MouseEvent("left", "press", 3, 4)), Choice.CHANGED)
            self.assertEqual(p.handle(KeyEvent("enter")), Choice.CHOSEN)
            self.assertEqual(p.selected, 3)
            for bad in (PasteEvent(b"x", True), PasteEvent(b"y" * 1025), PasteEvent(b"a\n")):
                self.assertEqual(p.handle(bad), Choice.REJECTED)
                self.assertEqual(p.handle(KeyEvent("enter")), Choice.REJECTED)
                self.assertEqual(p.query, "海")
            p.reset()
            self.assertEqual((p.query, p.count, p.selected), ("", 4, 0))
            self.assertEqual(p.handle(KeyEvent("escape")), Choice.CANCELLED)

    def test_palette_preserves_disabled_state(self):
        commands = [Command("Open", "Ctrl+O", aliases=("load",)),
                    Command("Share", disabled="Offline", aliases=("送信",))]
        with CommandPalette(commands) as palette, Tidal(36, 8) as ui:
            palette.handle(PasteEvent("送信".encode()))
            palette.draw(ui)
            self.assertIn("Offline", ui.snapshot())
            self.assertEqual(palette.handle(KeyEvent("enter")), Choice.DISABLED)
            self.assertEqual(palette.selected, 1)
            palette.reset()
            palette.handle(PasteEvent(b"LOAD"))
            self.assertEqual(palette.handle(KeyEvent("enter")), Choice.CHOSEN)
            self.assertEqual(palette.selected, 0)
            self.assertEqual(palette.handle(PasteEvent(b"x", True)), Choice.REJECTED)
            self.assertEqual(palette.handle(KeyEvent("enter")), Choice.REJECTED)

    def test_empty_widgets_invalid_data_and_lifetime(self):
        for fn in (lambda: TextArea("\r"), lambda: TextArea("海", max_bytes=2),
                   lambda: Picker(["a\0b"]), lambda: Picker("labels"),
                   lambda: CommandPalette([Command("")]),
                   lambda: CommandPalette([Command("Open", aliases=("",))]),
                   lambda: CommandPalette([Command("Close", disabled="\x1b")])):
            with self.assertRaises((TypeError, ValueError)):
                fn()
        with Tidal(8, 2) as ui, ThreadPoolExecutor(1) as pool:
            for widget in (Field(), TextArea(), Picker([]), CommandPalette([])):
                with widget:
                    if isinstance(widget, (Picker, CommandPalette)):
                        self.assertEqual(widget.count, 0)
                        self.assertIsNone(widget.selected)
                    with self.assertRaises(TypeError):
                        copy.copy(widget)
                    with self.assertRaises(RuntimeError):
                        pool.submit(widget.close).result()
                    for bad in (KeyEvent("char", "ab"), KeyEvent("invalid"),
                                MouseEvent("left", "press", -1, 0)):
                        with self.assertRaises(ValueError):
                            widget.handle(bad)
                widget.close()
                with self.assertRaises(RuntimeError):
                    widget.draw(ui)

    def test_activation_depends_on_a_successful_usable_viewport(self):
        rows = VirtualList(2)
        self.assertEqual(rows.selected, 0)
        self.assertIsNone(rows.activation_index)
        with Tidal(5, 3) as ui:
            for area in ((5, 0, 1, 1), (1, 3, 4, 2), (0, 0, 0, 1), (2, 1, 1, 0)):
                rows.draw(ui, str, 4, 2, 10, 10)
                self.assertEqual(rows.activation_index, 0)
                rows.draw(ui, str, *area)
                rows.set_length(2)
                self.assertEqual(rows.selected, 0)
                self.assertIsNone(rows.activation_index)
            rows.set_length(0)
            rows.draw(ui, str, 4, 2)
            self.assertIsNone(rows.activation_index)
            rows.set_length(2)
            rows.handle(KeyEvent("down"))
            self.assertEqual(rows.activation_index, 1)
            rows.set_length(sys.maxsize)
            rows.handle(KeyEvent("end"))
            self.assertEqual(rows.activation_index, sys.maxsize - 1)
            rows.draw(ui, str)
            self.assertEqual(rows.activation_index, sys.maxsize - 1)
            # Keyboard scrolling doesn't invalidate the rows still on screen.
            rows.handle(KeyEvent("home"))
            self.assertTrue(rows.handle(MouseEvent("left", "press", 1, 0)))
            self.assertEqual(rows.activation_index, sys.maxsize - 3)

    def test_only_stale_left_press_inside_clipped_list_blocks_activation(self):
        rows = VirtualList(3)
        press = MouseEvent("left", "press", 3, 2)
        with Tidal(5, 3) as ui:
            rows.draw(ui, str, 3, 2, 20, 20)
            rows.set_length(3)  # same-size reorder
            for event in (replace(press, x=2), replace(press, x=5), replace(press, y=1),
                          replace(press, y=3), replace(press, ctrl=True), replace(press, alt=True),
                          replace(press, shift=True), replace(press, kind="move"),
                          replace(press, kind="release"), replace(press, button="right"),
                          replace(press, button="wheel_down"), FocusEvent(False), PasteEvent(b"")):
                self.assertFalse(rows.handle(event))
                self.assertEqual(rows.activation_index, 0)
            self.assertFalse(rows.handle(press))  # even over the selected row
            self.assertIsNone(rows.activation_index)
            self.assertTrue(rows.handle(KeyEvent("down")))
            self.assertEqual(rows.selected, 1)
            rows.set_length(7)
            rows.select(4)
            self.assertIsNone(rows.activation_index)
            rows.draw(ui, str)
            self.assertEqual(rows.activation_index, 4)
            rows.set_length(0)
            self.assertFalse(rows.handle(press))
            rows.set_length(1)
            self.assertEqual(rows.selected, 0)
            self.assertIsNone(rows.activation_index)
            rows.draw(ui, str)
            self.assertEqual(rows.activation_index, 0)

    def test_failed_or_interrupted_draw_cancels_activation(self):
        rows = VirtualList(3)

        def broken(index):
            self.assertIsNone(rows.activation_index)
            if index:
                raise LookupError
            return "ok"

        with Tidal(6, 3) as ui:
            rows.draw(ui, str)
            with self.assertRaises(LookupError):
                rows.draw(ui, broken)
            self.assertFalse(rows.handle(MouseEvent("left", "press", 2, 1)))
            rows.set_length(3)
            self.assertIsNone(rows.activation_index)
            rows.draw(ui, str)
            with self.assertRaises(ValueError):
                rows.draw(ui, str, x=-1)
            self.assertIsNone(rows.activation_index)
            for change in (lambda: rows.set_length(3), lambda: ui.resize(8, 3)):
                def mutate(index):
                    self.assertEqual(index, 0)
                    change()
                    return "old"

                rows.draw(ui, str)
                rows.draw(ui, mutate)
                self.assertIsNone(rows.activation_index)
            rows.draw(ui, str)
            self.assertEqual(rows.activation_index, 0)

    def test_virtual_list_retires_hits_and_activation_with_the_surface(self):
        rows = VirtualList(8)
        press = MouseEvent("left", "press", 0, 1)
        with Tidal(8, 2) as ui:
            rows.draw(ui, str)
            ui.resize(8, 2)
            self.assertEqual(rows.activation_index, 0)
            ui.resize(3, 1)
            ui.resize(8, 2)
            self.assertIsNone(rows.activation_index)
            self.assertFalse(rows.handle(press))
            self.assertFalse(rows.handle(MouseEvent("wheel_down", "press", 0, 0)))
            self.assertTrue(rows.handle(KeyEvent("down")))
            rows.set_length(8)
            self.assertIsNone(rows.activation_index)
            rows.draw(ui, str)
            self.assertEqual(rows.activation_index, 1)
        self.assertFalse(rows.handle(MouseEvent("left", "press", 0, 0)))
        self.assertIsNone(rows.activation_index)
        ui = Tidal(8, 2)
        ref = weakref.ref(ui)
        rows.draw(ui, str)
        del ui
        self.assertIsNone(ref())
        self.assertIsNone(rows.activation_index)
        with TestScreen(8, 2, lambda ui: rows.draw(ui, str), lambda e: None) as screen:
            self.assertEqual(rows.activation_index, 1)
            screen.resize(8, 3)
            rows.set_length(7)
            rows.handle(KeyEvent("down"))
            self.assertEqual(rows.activation_index, 2)

    def test_virtual_list_cannot_publish_a_reentrant_frame(self):
        rows = VirtualList(8)
        with Tidal(8, 2) as ui:
            def select(index):
                rows.select(7)
                return str(index)

            def nested(index):
                rows.draw(ui, str)
                return str(index)

            rows.draw(ui, select)
            self.assertIsNone(rows.activation_index)
            self.assertFalse(rows.handle(MouseEvent("left", "press", 0, 0)))
            rows.draw(ui, str)
            self.assertEqual(rows.activation_index, 7)
            with self.assertRaisesRegex(RuntimeError, "label callback"):
                rows.draw(ui, nested)
            self.assertIsNone(rows.activation_index)
            rows.draw(ui, str)
            self.assertEqual(rows.activation_index, 7)

    def test_filter_then_click_and_enter_in_one_input_batch(self):
        jobs = ["Compile", "Deploy · 東京", "Deploy · 大阪"]
        records, opened = FilterIndex(jobs), []
        hits = records.filter("")
        rows = VirtualList(len(hits))
        with Field() as query, Focus() as focus:
            def draw(ui):
                field = Region(1, 0, 0, ui.width, 1)
                results = Region(2, 0, 1, ui.width, ui.height - 1)
                active = focus.sync(ui, [field, results])
                query.draw(ui, *field.area, focused=active == 1)
                rows.draw(ui, lambda i: jobs[hits[i]], *results.area, focused=active == 2)

            def update(event):
                nonlocal hits
                target = focus.route(event).target
                if target == 1:
                    result = query.handle(event)
                    if result == FieldResult.EDITED:
                        hits = records.filter(query.text)
                        rows.set_length(len(hits))
                    elif result == FieldResult.IGNORED:
                        rows.handle(event)
                elif target == 2:
                    rows.handle(event)
                if event == KeyEvent("enter") and not query.state.rejected:
                    i = rows.activation_index
                    if i is not None:
                        opened.append(hits[i])
                return Action.REDRAW

            with TestScreen(20, 2, draw, update) as scene:
                scene.feed(b"d\x1b[<0;2;2M\r")
                self.assertEqual(opened, [])
                scene.feed(b"\r")
                self.assertEqual(opened, [1])
                scene.feed(b"\te\x1b[B\r")
                self.assertEqual(opened, [1, 2])
                scene.resize(20, 1)
                scene.feed(b"\r")
                self.assertEqual(opened, [1, 2])
                scene.resize(20, 2)
                scene.send(PasteEvent(b"invalid", truncated=True))
                scene.feed(b"\t\r")
                self.assertTrue(query.state.rejected)
                self.assertEqual(opened, [1, 2])

    def test_virtual_list_previews_large_filtered_logs(self):
        labels = ["A海e\u0301" + "東京" * 200000 + "error",
                  b"a\xff" + "🌊".encode() * 300000 + b"ERROR"]
        hits = FilterIndex(labels).filter("error")
        self.assertEqual(list(hits), [0, 1])
        rows = VirtualList(len(hits))
        with Tidal(10, 2) as ui:
            rows.draw(ui, lambda i: labels[hits[i]], x=2, width=6)
            self.assertEqual(ui.snapshot(), "  > A海e\u0301  \n    a�🌊  ")
            with self.assertRaises(ValueError):
                ui.text(0, 0, labels[0], max_width=4)
            with self.assertRaises(TypeError):
                rows.draw(ui, lambda i: bytearray())

    def test_virtual_list_preview_matches_native_glyph_clipping(self):
        rows = VirtualList(1)
        for unit in ("a\u0308\u0301\u0302", "🧑🏾‍🤝‍🧑🏻", "e\u0301海", "🌊界", "漢字"):
            label = unit * 128
            for value in (label, label.encode()):
                with self.subTest(unit=unit, binary=isinstance(value, bytes)), Tidal(25, 2) as ui:
                    rows.draw(ui, lambda i: value, height=1)
                    ui.text(2, 1, value)
                    first, second = ui.snapshot().split("\n")
                    self.assertEqual(first[2:], second[2:])

    def test_virtual_list_never_materializes_invisible_rows(self):
        seen = []
        def label(i):
            seen.append(i)
            return f"{i} 東京"

        rows = VirtualList(10**8)
        with Tidal(24, 6) as ui:
            rows.draw(ui, label, 2, 1, 30, 3)
            self.assertEqual(seen, [0, 1, 2])
            self.assertTrue(rows.handle(KeyEvent("end")))
            self.assertEqual(rows.selected, 10**8 - 1)
            # Before the repaint a click targets the original visible rows.
            self.assertTrue(rows.handle(MouseEvent("left", "press", 3, 2)))
            self.assertEqual(rows.selected, 1)
            rows.handle(KeyEvent("end"))
            rows.draw(ui, label, 2, 1, 30, 3)
            self.assertEqual(seen[3:], list(range(10**8 - 3, 10**8)))
            self.assertIn("> 99999999 東京", ui.snapshot())
            rows.set_length(2)
            self.assertFalse(rows.handle(MouseEvent("left", "press", 2, 1)))
            self.assertEqual(rows.selected, 1)
            rows.set_length(0)
            self.assertIsNone(rows.selected)
            self.assertEqual(len(rows.visible), 0)

    def test_callbacks_drive_bounded_paste_and_snapshot(self):
        with Picker(["x", "波浪", "波"]) as picker:
            def draw(ui):
                picker.draw(ui)

            def event(e):
                return Action.QUIT if picker.handle(e) is Choice.CHOSEN else Action.REDRAW

            with TestScreen(8, 3, draw, event, max_paste_bytes=3) as screen:
                encoded = "波".encode()
                screen.feed(encoded[:1])
                screen.feed(encoded[1:])
                screen.assert_snapshot("波      \n> 波浪  \n  波    ")
                self.assertTrue(screen.render())
                self.assertEqual(screen.render(), b"")
                screen.feed(b"\x1b[200~xyzq\x1b[201~\r")
                self.assertFalse(screen.done)
                self.assertEqual(picker.query, "波")
                screen.resize(12, 5)
                screen.send(MouseEvent("left", "press", 1, 2))
                self.assertEqual(screen.feed(b"\r"), Action.QUIT)
                self.assertTrue(screen.done)
                self.assertEqual(picker.selected, 2)
                with self.assertRaises(RuntimeError):
                    screen.feed(b"more")

    def test_hand_built_events_and_snapshot_diagnostics(self):
        events = []
        with TestScreen(3, 1, lambda ui: None, events.append, max_paste_bytes=2) as scene:
            scene.send(PasteEvent(b"abc"))
            self.assertEqual(events, [PasteEvent(b"ab", truncated=True)])
            with self.assertRaises(ValueError):
                scene.send(KeyEvent("bad"))
            with self.assertRaisesRegex(AssertionError, "--- expected"):
                scene.assert_snapshot("  ")
            with self.assertRaises(TypeError):
                copy.copy(scene)

    def test_headless_tick_focus_timeout_and_cancellation(self):
        calls = []
        def draw(ui):
            ui.text(0, 0, str(len(calls)))

        def update():
            calls.append("tick")
            return Action.REDRAW

        with TestScreen(3, 1, draw, calls.append, on_tick=update) as screen:
            self.assertEqual(screen.snapshot(), "1  ")
            self.assertEqual(screen.tick(), Action.REDRAW)
            self.assertEqual(screen.snapshot(), "2  ")
            screen.send(FocusEvent(False))
            self.assertEqual(screen.tick(), Action.IGNORE)
            screen.send(FocusEvent(True))
            self.assertEqual(screen.snapshot(), "5  ")
            screen.feed(b"\x1b")
            screen.timeout()
            self.assertEqual(calls, ["tick", "tick", FocusEvent(False), FocusEvent(True),
                                     "tick", KeyEvent("escape")])
            self.assertEqual(screen.feed(b"\x03"), Action.QUIT)
            self.assertEqual(len(calls), 6)
        with self.assertRaises(RuntimeError):
            screen.snapshot()

    def test_focus_burst_restarts_once_and_invalidates_unchanged_frame(self):
        calls = []

        def draw(ui):
            calls.append("draw")
            ui.text(0, 0, "海")

        with TestScreen(3, 1, draw, calls.append, on_tick=lambda: calls.append("tick")) as screen:
            self.assertEqual(calls, ["tick", "draw"])
            frame = screen.render()
            self.assertIn("海".encode(), frame)
            self.assertEqual(screen.render(), b"")
            calls.clear()
            self.assertEqual(screen.feed(b"\x1b[O\x1b[Ix"), Action.REDRAW)
            self.assertEqual(calls, [FocusEvent(False), FocusEvent(True), KeyEvent("char", "x"),
                                     "tick", "draw"])
            self.assertEqual(screen.render(), frame)
            calls.clear()
            screen.send(FocusEvent(True))
            self.assertEqual(calls, [FocusEvent(True), "draw"])
            self.assertEqual(screen.render(), frame)
            screen.send(FocusEvent(False))
            self.assertEqual(screen.render(), b"")
            calls.clear()
            screen.feed(b"\x1b[I\x1b[O")
            self.assertEqual(calls, [FocusEvent(True), FocusEvent(False), "draw"])
            self.assertEqual(screen.render(), frame)

    def test_automatic_tick_can_quit_before_drawing(self):
        draws = []
        with TestScreen(3, 1, draws.append, lambda e: None, on_tick=lambda: Action.QUIT) as screen:
            self.assertTrue(screen.done)
            self.assertFalse(draws)
        ticks = iter([Action.IGNORE, Action.QUIT])
        with TestScreen(3, 1, draws.append, lambda e: None, on_tick=lambda: next(ticks)) as screen:
            self.assertEqual(screen.feed(b"\x1b[O\x1b[I"), Action.QUIT)
            self.assertTrue(screen.done)
            self.assertEqual(len(draws), 1)
        with self.assertRaises(TypeError):
            TestScreen(3, 1, draws.append, lambda e: None, on_tick=lambda: True)
