"""Text editing, display units and wrapping."""
import unittest
from unittest.mock import patch

import tidal
from tidal import (
    Attr, Decoder, DesignSystem, Edit, Field, FieldResult, FieldState, KeyEvent, MouseEvent, PartPatch, PasteEvent,
    Picker, SubmissionState, TextArea, TextAreaState, Theme, Tidal, graphemes,
)


class TestGraphemes(unittest.TestCase):
    def test_unicode_boundaries_and_utf8(self):
        parts = ["क्षि", "का", "e" + "\u0301" * 5, "\r\n", "각", "👩🏾‍💻", "🇦🇧", "🇨", "\0", "海"]
        text = "".join(parts)
        self.assertEqual(graphemes(text), parts)
        self.assertEqual(graphemes(text.encode(), library=tidal._library(None)._name), parts)
        self.assertEqual(graphemes(""), [])
        self.assertEqual(graphemes("क्\u200cष"), ["क्\u200c", "ष"])
        # Malformed bytes stand alone, even immediately before a combining mark.
        self.assertEqual(graphemes(b"\xf0\x9f" + "\u0301�\u0301".encode()), ["�", "�", "\u0301", "�\u0301"])

    def test_byte_limit(self):
        one_cluster = "é" + "\u0301" * ((1 << 19) - 1)
        self.assertEqual(graphemes(one_cluster), [one_cluster])
        for invalid in (one_cluster + "x", b"x" * (2**20 + 1)):
            with self.assertRaises(ValueError):
                graphemes(invalid)
        with self.assertRaises(TypeError):
            graphemes(None)

    def test_edit_at_cluster_boundaries(self):
        for kind in Field, TextArea:
            for part in ("क्षि", "का", "e" + "\u0301" * 5, "👩🏾‍💻", "각", "\r\n"):
                if kind is Field and part == "\r\n":
                    continue
                with self.subTest(kind=kind, part=part), kind("A" + part + "B") as editor:
                    end = 1 + len(part.encode())
                    editor.select_bytes(1)
                    editor.handle(KeyEvent("right", shift=True))
                    self.assertEqual(editor.selected_text, part)
                    self.assertEqual(editor.state.selection_end, end)
                    editor.select_bytes(end)
                    editor.handle(KeyEvent("left"))
                    self.assertEqual(editor.state.selection_start, 1)
                    inside = 1 + len(part[0].encode())
                    editor.select_bytes(inside, end)
                    self.assertEqual(editor.selected_text, part)
                    editor.select_bytes(inside)
                    self.assertEqual(editor.state.selection_start, 1)
                    editor.handle(KeyEvent("delete"))
                    self.assertEqual(editor.text, "AB")
                    editor.handle(PasteEvent(part.encode()))
                    self.assertEqual(editor.text, "A" + part + "B")
                    editor.handle(KeyEvent("backspace"))
                    self.assertEqual(editor.text, "AB")

    def test_pointer_inside_typed_conjunct(self):
        for kind in Field, TextArea:
            with kind() as editor, Tidal(16, 1) as ui:
                for char in "Aक्षिB":
                    editor.handle(KeyEvent("char", char))
                self.assertEqual(editor.text, "Aक्षिB")
                editor.draw(ui)
                for x in range(1, 1 + ui.measure("क्षि")):
                    editor.handle(MouseEvent("left", "press", x, 0))
                    editor.handle(MouseEvent("left", "release", x, 0))
                    self.assertEqual(editor.state.selection_start, 1)
                editor.handle(KeyEvent("right", shift=True))
                self.assertEqual(editor.selected_text, "क्षि")

    def test_match_inside_cluster(self):
        with TextArea("Aक्षिB") as editor:
            self.assertTrue(editor.find("ष"))
            self.assertEqual(editor.selected_text, "क्षि")
            editor.insert("X")
            self.assertEqual(editor.text, "AXB")
            editor.handle(KeyEvent("char", "z", ctrl=True))
            self.assertEqual(editor.selected_text, "क्षि")


class TestField(unittest.TestCase):
    def test_revision_tracks_edits_not_selection_or_rejections(self):
        with Field("東京", max_bytes=6) as field:
            initial = field.revision
            field.handle(KeyEvent("left"))
            field.select_bytes(0, 6)
            self.assertEqual(field.revision, initial)
            self.assertEqual(field.insert("大阪"), FieldResult.EDITED)
            replaced = field.revision
            self.assertNotEqual(replaced, initial)
            field.text = "東京"
            restored = field.revision
            self.assertNotIn(restored, (initial, replaced))
            field.text = field.text
            self.assertNotEqual(field.revision, restored)
            before = field.revision
            self.assertEqual(field.insert("!"), FieldResult.REJECTED)
            self.assertEqual(field.insert(""), FieldResult.IGNORED)
            with self.assertRaises(ValueError):
                field.text = b"\xff"
            self.assertEqual(field.revision, before)
            self.assertFalse(field.can_submit)
        with self.assertRaises(RuntimeError):
            _ = field.revision

    def test_delayed_field_validation(self):
        import asyncio

        async def check():
            with Field("dev", max_bytes=3) as field:
                async def validate(edit=None):
                    token, text = field.revision, field.submission()
                    if text is None:
                        return None
                    # An already finished worker need not yield to call_soon.
                    # Edit after submission and before consuming its result.
                    pending = asyncio.get_running_loop().run_in_executor(None, str.isalpha, text)
                    if edit is not None:
                        edit()
                    valid = await pending
                    if field.revision == token and field.can_submit:
                        return valid
                    return None

                def replace_and_restore():
                    field.text = "ops"
                    field.text = "dev"

                self.assertIsNone(await validate(replace_and_restore))
                self.assertTrue(await validate())
                self.assertIsNone(await validate(lambda: field.insert("!")))
                self.assertFalse(field.can_submit)

        asyncio.run(check())

    def test_persian_non_joiner_round_trip(self):
        word = "می\u200cخواهم"
        for packet in (word.encode(), b"\x1b[200~" + word.encode() + b"\x1b[201~"):
            with Field() as field, TextArea() as draft, Tidal(8, 1) as ui:
                for event in Decoder().iter_feed(packet):
                    self.assertEqual(field.handle(event), FieldResult.EDITED)
                    self.assertEqual(draft.handle(event), Edit.EDITED)
                self.assertEqual(field.submission(), word)
                self.assertEqual(draft.text, word)
                self.assertEqual(ui.measure(word), 7)
                field.draw(ui)
                self.assertEqual(ui.cell_at(1, 0).text, "ی\u200c")
                self.assertEqual(ui.snapshot(), word + " ")
                for widget in (field, draft):
                    widget.select_bytes(len("می".encode()), len("می\u200c".encode()))
                    self.assertEqual(widget.selected_text, "ی\u200c")

    def test_submission_per_key_and_atomic_paste(self):
        with Field("abc", max_bytes=4) as field:
            packet = "海a".encode()
            results = [field.handle(k) for k in Decoder().feed(packet)]
            self.assertEqual(results, [FieldResult.REJECTED, FieldResult.EDITED])
            self.assertEqual(field.submission(), "abca")
            field.text = "abc"
            paste, = Decoder().feed(b"\x1b[200~" + packet + b"\x1b[201~")
            self.assertEqual(field.handle(paste), FieldResult.REJECTED)
            self.assertIsNone(field.submission())
            self.assertEqual(field.text, "abc")

    def test_external_submission_checks_current_value(self):
        with Field(max_bytes=4) as field:
            self.assertTrue(field.can_submit)
            self.assertEqual(field.submission(), "")
            field.text = "海"
            self.assertEqual(field.handle(PasteEvent(b"xy")), FieldResult.REJECTED)
            self.assertFalse(field.can_submit)
            self.assertIsNone(field.submission())
            self.assertEqual(field.text, "海")
            field.cancel_paste()
            self.assertIsNone(field.submission())
            self.assertEqual(field.insert("!"), FieldResult.EDITED)
            self.assertEqual(field.submission(), "海!")
        with self.assertRaises(RuntimeError):
            field.submission()

    def test_cancel_pending_native_paste(self):
        with Field("old") as field, TextArea("old") as area:
            area.insert("!")
            for widget in (field, area):
                widget.select_bytes(0, 2)
                widget.cancel_paste()
                # Python normally delivers a complete PasteEvent. Exercise an
                # unfinished native stream directly, then a late end marker.
                widget._dispatch(tidal._EVENT.pack(4, 0, 0, 0, 0, 0))
                widget._dispatch(tidal._EVENT.pack(5, 0, ord("x"), 0, 0, 0))
            self.assertFalse(field.state.rejected)
            self.assertIsNone(field.submission())
            self.assertIs(area.submission_state, SubmissionState.PENDING_PASTE)
            self.assertFalse(area.acknowledge_rejection())
            self.assertIsNone(area.submission())
            before = area.state, area.revision
            for widget in (field, area):
                widget.cancel_paste()
                widget._dispatch(tidal._EVENT.pack(6, 0, 0, 0, 0, 0))
                self.assertEqual(widget.selected_text, "ol")
            self.assertTrue(field.state.rejected)
            self.assertFalse(field.can_submit)
            self.assertEqual((area.state, area.revision), before)
            self.assertEqual(area.text, "old!")
            self.assertIs(area.submission_state, SubmissionState.REJECTED)
            self.assertIsNone(area.submission())
            area.handle(KeyEvent("char", "z", ctrl=True))
            self.assertEqual(area.text, "old")

    def test_word_keys_in_fields_pickers_and_drafts(self):
        for modifier in ("ctrl", "alt"):
            with Field("東京　大阪") as field, TextArea(field.text) as editor, Picker([field.text]) as picker:
                picker.handle(PasteEvent(field.text.encode()))
                for widget in (field, editor, picker):
                    widget.handle(KeyEvent("left", shift=True, **{modifier: True}))
                for state in (field.state, editor.state):
                    self.assertEqual((state.selection_start, state.selection_end), (9, 15))
                for widget in (field, editor, picker):
                    widget.handle(KeyEvent("delete", **{modifier: True}))
                self.assertEqual((field.text, editor.text, picker.query), ("東京　",) * 3)
                editor.handle(KeyEvent("char", "z", ctrl=True))
                self.assertEqual(editor.text, "東京　大阪")
                editor.handle(KeyEvent("char", "z", ctrl=True, shift=True))
                self.assertEqual(editor.text, "東京　")

    def test_editor_field_patch_preserves_selection_caret_and_ime_anchor(self):
        for kind in (Field, TextArea):
            for theme in (None, Theme.preset("paper"), Theme.HIGH_CONTRAST_DARK):
                system = DesignSystem(theme=theme, styles=(PartPatch("field", add=Attr.UNDERLINE),))
                with self.subTest(kind=kind, theme=theme), kind("東京") as editor, Tidal(24, 6) as ui:
                    ui.clear()
                    editor.select_bytes(0, 6)
                    editor.draw(ui, 2, 1, 12, 2, theme=theme or Theme.preset("harbor"))
                    self.assertEqual(ui.text_cursor, (6, 1))
                    ui.restyle(2, 1, 12, 1 if kind is Field else 2, add=Attr.UNDERLINE)
                    expected = [ui.cell_at(x, y) for y in (1, 2) for x in range(1, 15)]
                    ui.clear()
                    editor.draw(ui, 2, 1, 12, 2, system=system)
                    self.assertEqual(editor.selected_text, "東京")
                    self.assertEqual(ui.text_cursor, (6, 1))
                    self.assertEqual([ui.cell_at(x, y) for y in (1, 2) for x in range(1, 15)], expected)
                    caret = ui.cell_at(6, 1)
                    self.assertTrue(caret.attrs & Attr.REVERSE)
                    self.assertTrue(caret.attrs & Attr.UNDERLINE)

    def test_shared_editor_palette_placeholder_and_single_row_clipping(self):
        for w, h in ((24, 6), (80, 24)):
            for theme in (None, Theme.preset("paper"), Theme.HIGH_CONTRAST_LIGHT):
                palette = theme or Theme.preset("harbor")
                system = DesignSystem(theme=theme)
                with Tidal(w, h) as ui, Field() as field, TextArea("海") as draft, Picker(["one"]) as picker:
                    ui.workspace_panel(0, 0, w, h, "Jobs", system=system)
                    self.assertEqual(ui.cell_at(1, 1).bg, palette.bg)
                    picker.draw(ui, 1, 1, 10, 4, focused=False, system=system)
                    field.draw(ui, 12, 1, w, 2, placeholder="検索".encode(), system=system)
                    self.assertEqual(ui.cell_at(14, 1).text, "検")
                    self.assertEqual(ui.cell_at(14, 1).fg, palette.muted)
                    self.assertEqual(ui.cell_at(14, 1).bg, ui.cell_at(1, 1).bg)
                    self.assertEqual(ui.cell_at(12, 2).bg, palette.bg)
                    draft.draw(ui, 12, 2, 8, 2, system=system, focused=False)
                    self.assertEqual(ui.cell_at(12, 2).fg, palette.fg)
                    self.assertEqual(ui.text_cursor, (12, 1))
                    self.assertEqual(ui.cell_at(0, 1).text, "│")

    def test_disabled_editor_paint_and_patch_order(self):
        for kind in (Field, TextArea):
            with self.subTest(kind=kind), kind("海") as editor, Tidal(24, 6, mode="mono") as ui:
                editor.draw(ui, disabled=True)
                self.assertIsNone(ui.text_cursor)
                cell = ui.cell_at(0, 0)
                self.assertTrue(cell.attrs & Attr.DIM)
                editor.draw(ui, system=DesignSystem(), disabled=True, focused=False)
                self.assertEqual(ui.cell_at(0, 0), cell)
                editor.draw(ui, theme=Theme.HIGH_CONTRAST_LIGHT, disabled=True)
                self.assertTrue(ui.cell_at(0, 0).attrs & Attr.ITALIC)
                system = DesignSystem(styles=(PartPatch("field", remove=Attr.DIM, add=Attr.BOLD),))
                editor.draw(ui, system=system, disabled=True)
                self.assertFalse(ui.cell_at(0, 0).attrs & Attr.DIM)
                self.assertTrue(ui.cell_at(0, 0).attrs & Attr.BOLD)
                editor.handle(KeyEvent("char", "x"))  # Input routing belongs to the host.
                self.assertEqual(editor.text, "海x")
                editor.draw(ui, system=system)
                self.assertEqual(ui.text_cursor, (3, 0))
                editor.draw(ui, system=system, disabled=True)
                self.assertIsNone(ui.text_cursor)

    def test_editor_system_validation_and_legacy_drawing(self):
        lib = tidal._library(None)

        class Legacy:
            def __getattr__(self, name):
                if name in ("tidal_field_draw_styled", "tidal_textarea_draw_styled"):
                    raise AttributeError(name)
                return getattr(lib, name)

        for kind in (Field, TextArea):
            with self.subTest(kind=kind), kind("x") as editor, Tidal(8, 3) as ui:
                for options in (dict(theme=Theme(), system=DesignSystem()), dict(system=Theme()),
                                dict(disabled=1), dict(system=DesignSystem(), focused=1),
                                dict(disabled=True, theme=1), dict(system=DesignSystem(), x=8193)):
                    with self.assertRaises((ValueError, TypeError)):
                        editor.draw(ui, **options)
                self.assertFalse(ui.snapshot().strip())
                with patch.object(editor._api, "draw_styled", return_value=0), self.assertRaises(ValueError):
                    editor.draw(ui, system=DesignSystem())
            with patch("tidal._library", return_value=Legacy()), kind("x") as editor, Tidal(8, 3) as ui:
                for theme in (None, Theme.DUSK):
                    editor.draw(ui, theme=theme)
                    self.assertEqual(ui.cell_at(0, 0).fg, (theme or Theme()).fg)
                with self.assertRaisesRegex(NotImplementedError, "draw_styled"):
                    editor.draw(ui, system=DesignSystem())
                with self.assertRaisesRegex(NotImplementedError, "draw_styled"):
                    editor.draw(ui, disabled=True)

    def test_wide_selection_and_mouse(self):
        with Field("a海") as field, Tidal(14, 3) as ui:
            self.assertEqual(field.handle(KeyEvent("left", shift=True)), FieldResult.MOVED)
            self.assertEqual(field.state, FieldState(1, 1, 4, False))
            field.draw(ui, 2, 1, 8, 2, theme=Theme.DUSK)
            self.assertEqual(ui.text_cursor, (3, 1))
            self.assertEqual(ui.cell_at(3, 1).fg, Theme.DUSK.accent)
            self.assertTrue(ui.cell_at(4, 1).attrs & Attr.REVERSE)
            self.assertEqual(field.insert("e\u0301"), FieldResult.EDITED)
            self.assertEqual(field.text, "ae\u0301")
            field.draw(ui, 2, 1, 8)
            field.handle(MouseEvent("left", "press", 2, 1))
            field.handle(MouseEvent("left", "move", 3, 1))
            field.handle(MouseEvent("none", "release", 3, 1))
            self.assertEqual(field.state, FieldState(1, 0, 1, False))
            self.assertEqual(field.handle(PasteEvent("海".encode())), FieldResult.EDITED)
            self.assertEqual(field.text, "海e\u0301")
            self.assertEqual(field.handle(KeyEvent("enter")), FieldResult.SUBMITTED)
            field.text = ""
            ui.clear()
            field.draw(ui, placeholder="Search")
            self.assertTrue(ui.snapshot().startswith("  Search"))
            ui.clear()
            field.draw(ui, placeholder=b"Search", focused=False)
            self.assertIsNone(ui.text_cursor)
            self.assertTrue(ui.snapshot().startswith("Search"))
            with self.assertRaises(ValueError):
                field.draw(ui, placeholder=b"\xff")

    def test_failed_replace_keeps_selection_and_blocks_enter(self):
        for bad in ("line\n", "a\tb", "\r", "\x00", "\u202e", b"\xff", "\ud800", "海海"):
            with self.subTest(bad=bad), Field("x海", max_bytes=4) as field:
                with self.assertRaises(ValueError):
                    Field(bad, max_bytes=4)
                field.handle(KeyEvent("left", shift=True))
                with self.assertRaises(ValueError):
                    field.text = bad
                self.assertEqual(field.text, "x海")
                self.assertEqual(field.state, FieldState(1, 1, 4, True))
                self.assertEqual(field.handle(KeyEvent("enter")), FieldResult.REJECTED)
                field.text = "ok"
                self.assertEqual(field.handle(KeyEvent("enter")), FieldResult.SUBMITTED)

    def test_paste_cannot_submit_stale_value(self):
        with Field("old", max_bytes=4) as field:
            for bad in (PasteEvent(b"x", True), PasteEvent(b"\n"), PasteEvent(b"A\xff"),
                        PasteEvent(b"ok"), PasteEvent(b"a" * 65537)):
                self.assertEqual(field.handle(bad), FieldResult.REJECTED)
                self.assertEqual(field.text, "old")
                self.assertEqual(field.insert(""), FieldResult.IGNORED)
                field.handle(KeyEvent("end"))
                self.assertEqual(field.handle(KeyEvent("enter")), FieldResult.REJECTED)
                self.assertEqual(field.handle(KeyEvent("escape")), FieldResult.CANCELLED)
                self.assertFalse(field.state.rejected)
            field.handle(PasteEvent(b"\n"))
            self.assertEqual(field.handle(KeyEvent("char", "!")), FieldResult.EDITED)
            self.assertEqual(field.handle(KeyEvent("enter")), FieldResult.SUBMITTED)
        with Field(max_bytes=65536) as field:
            self.assertEqual(field.handle(PasteEvent(b"a" * 65536)), FieldResult.EDITED)
            self.assertEqual(field.state.cursor, 65536)
        for size in (0, 65537):
            with self.assertRaises(ValueError):
                Field(max_bytes=size)


class TestTextAreaSubmission(unittest.TestCase):
    def test_rejection_survives_navigation_and_save_until_review(self):
        with TextArea("海\n", max_bytes=5) as editor:
            self.assertIs(editor.submission_state, SubmissionState.READY)
            self.assertTrue(editor.can_submit)
            self.assertFalse(editor.acknowledge_rejection())
            token = editor.revision
            self.assertIs(editor.handle(PasteEvent(b"xx")), Edit.REJECTED)
            self.assertIs(editor.submission_state, SubmissionState.REJECTED)
            self.assertFalse(editor.can_submit)
            self.assertIsNone(editor.submission())
            editor.handle(KeyEvent("left"))
            editor.insert("")
            editor.mark_saved()
            self.assertEqual(editor.text, "海\n")
            self.assertIsNone(editor.submission())
            self.assertTrue(editor.acknowledge_rejection())
            self.assertFalse(editor.acknowledge_rejection())
            self.assertEqual(editor.revision, token)
            self.assertEqual(editor.submission(), "海\n")
        with self.assertRaises(RuntimeError):
            editor.submission()

    def test_edit_and_reset_restore_submission(self):
        with TextArea(max_bytes=1) as editor:
            self.assertEqual(editor.submission(), "")
            with self.assertRaises(ValueError):
                editor.insert("too long")
            self.assertTrue(editor.can_submit)
            editor.handle(PasteEvent(b"", truncated=True))
            self.assertIsNone(editor.submission())
            editor.insert("x")
            self.assertEqual(editor.submission(), "x")
            self.assertIs(editor.handle(KeyEvent("char", "y")), Edit.REJECTED)
            with self.assertRaises(ValueError):
                editor.text = "xy"
            self.assertIsNone(editor.submission())
            editor.text = ""
            self.assertEqual(editor.submission(), "")

    def test_optional_on_legacy_library(self):
        lib = tidal._library(None)

        class Legacy:
            def __getattr__(self, name):
                if name in ("tidal_textarea_submission", "tidal_textarea_submission_state",
                            "tidal_textarea_acknowledge_rejection"):
                    raise AttributeError(name)
                return getattr(lib, name)

        with patch("tidal._library", return_value=Legacy()), TextArea() as editor:
            editor.insert("old")
            self.assertEqual(editor.text, "old")
            for call in (lambda: editor.can_submit, lambda: editor.submission_state,
                         editor.submission, editor.acknowledge_rejection):
                with self.assertRaisesRegex(NotImplementedError, "Rebuild Tidal.*textarea"):
                    call()


class TestTextAreaWrap(unittest.TestCase):
    def test_prose_wrap_keeps_punctuation_and_final_caret_row(self):
        with TextArea("海辺。明日", wrap="prose") as editor, Tidal(4, 4) as ui:
            self.assertEqual(editor.wrap, "prose")
            self.assertEqual(editor.height_for_width(4), 4)
            editor.move_to(0, 0)
            editor.draw(ui)
            self.assertEqual(ui.snapshot(), "海  \n辺。\n明日\n    ")
            editor.handle(KeyEvent("down", shift=True))
            self.assertEqual(editor.selected_text, "海")
            editor.wrap = "word"
            self.assertEqual(editor.height_for_width(4), 3)
            editor.wrap = "prose"
            self.assertEqual(editor.wrap, "prose")
            self.assertEqual(editor.selected_text, "海")

    def test_visual_rows_and_logical_coordinates(self):
        with TextArea("abc defg") as editor, Tidal(6, 2) as ui:
            self.assertIsNone(editor.wrap)
            self.assertEqual(editor.height_for_width(6), 1)
            for mode, start in (("word", 4), ("glyph", 6), ("prose", 4)):
                editor.wrap = mode
                editor.move_to(0, 0)
                editor.draw(ui)
                self.assertEqual(editor.height_for_width(6), 2)
                self.assertEqual(editor.height_for_width(2, max_rows=1), 1)
                self.assertEqual(editor.handle(KeyEvent("down")), Edit.MOVED)
                self.assertEqual(editor.state, TextAreaState(0, start, 1, start, start))
                editor.handle(KeyEvent("up"))
                editor.handle(MouseEvent("left", "press", 0, 1))
                self.assertEqual(editor.state.column, start)
                editor.wrap = None
                self.assertEqual(editor.handle(MouseEvent("left", "release", 1, 1)), Edit.IGNORED)
                self.assertEqual(editor.selected_text, "")

    def test_height_includes_caret_and_survives_text_reset(self):
        with TextArea(wrap="glyph") as editor:
            self.assertEqual(editor.height_for_width(1), 1)
            self.assertEqual(editor.height_for_width(0), 0)
            self.assertEqual(editor.height_for_width(8192, 0), 0)
            editor.text = "abcdef"
            self.assertEqual(editor.wrap, "glyph")
            self.assertEqual(editor.height_for_width(3), 3)
            self.assertEqual(editor.height_for_width(3, 0xFFFFFFFF), 3)
            editor.text = "A海B"
            self.assertEqual(editor.height_for_width(3), 2)
            editor.wrap = None
            editor.text = "a\r\nb\nc"
            self.assertEqual(editor.height_for_width(1), 3)
            self.assertEqual(editor.height_for_width(1, 2), 2)

    def test_wrap_preserves_selection_revision_and_undo(self):
        source = "A海\t e\u0301  \r\nB"
        with TextArea(source, wrap="word") as editor, Tidal(8, 5) as ui:
            editor.select_bytes(1, 4)
            before = editor.state, editor.revision
            for width, mode in ((1, "glyph"), (6, None), (4, "word")):
                editor.wrap = mode
                ui.resize(width, 5)
                editor.draw(ui)
                self.assertEqual((editor.state, editor.revision), before)
                self.assertEqual((editor.text, editor.selected_text), (source, "海"))
            self.assertEqual(editor.handle(PasteEvent(b"new")), Edit.EDITED)
            editor.wrap = None
            self.assertTrue(editor.modified)
            self.assertEqual(editor.handle(KeyEvent("char", "z", ctrl=True)), Edit.EDITED)
            self.assertEqual((editor.state, editor.revision), before)
            self.assertEqual(editor.text, source)
            self.assertFalse(editor.modified)

    def test_one_cell_wrap_keeps_graphemes_and_caret(self):
        with TextArea("海e\u0301", wrap="glyph") as editor, Tidal(1, 3) as ui:
            self.assertEqual(editor.height_for_width(1), 3)
            editor.move_to(0, 0)
            editor.draw(ui)
            self.assertEqual(ui.snapshot(), "…\ne\u0301\n ")
            editor.handle(KeyEvent("down", shift=True))
            self.assertEqual(editor.selected_text, "海")

    def test_validation_and_lifetime(self):
        with TextArea() as editor:
            for value, error in (("none", ValueError), ("WORD", ValueError), (True, TypeError), (0, TypeError)):
                with self.assertRaises(error):
                    TextArea(wrap=value)
                with self.assertRaises(error):
                    editor.wrap = value
            for args, error in [((-1,), ValueError), ((8193,), ValueError), ((True,), TypeError),
                                ((1, -1), ValueError), ((1, 1 << 32), ValueError), ((1, False), TypeError)]:
                with self.assertRaises(error):
                    editor.height_for_width(*args)
        with self.assertRaisesRegex(RuntimeError, "closed"):
            _ = editor.wrap
        with self.assertRaisesRegex(RuntimeError, "closed"):
            editor.wrap = None
        with self.assertRaisesRegex(RuntimeError, "closed"):
            editor.height_for_width(1)

    def test_native_failures_and_constructor_cleanup(self):
        with TextArea() as editor:
            api = editor._api
            with patch.object(api, "set_wrap", return_value=0), patch.object(api, "destroy", wraps=api.destroy) as free:
                with self.assertRaises(MemoryError):
                    TextArea(wrap="word")
                free.assert_called_once()
            with patch.object(api, "wrap", return_value=0xFFFFFFFF), self.assertRaises(RuntimeError):
                _ = editor.wrap
            with patch.object(api, "height", return_value=0xFFFFFFFF), self.assertRaises(RuntimeError):
                editor.height_for_width(1)
