"""Reading, reviewing, searching and tabulating data."""
import copy
import unittest
import weakref
from array import array
from concurrent.futures import ThreadPoolExecutor
from dataclasses import replace
from unittest.mock import MagicMock, patch

import tidal
from tidal import (
    Action, Attr, Cell, DataGrid, DiffInfo, DiffRow, DiffView, Document, DocumentHit, DocumentPosition,
    DocumentRange, DocumentRow, DocumentSpan, FilterIndex, Focus, FocusEvent, GridEffect,
    GridRect, GridSpan, KeyEvent, Mode, MouseEvent, PasteEvent, Region, SearchExcerpt, Style, TestScreen, Theme,
    Tidal, VirtualList, contrast_ratio, excerpt, find, ink,
)


class TestDocument(unittest.TestCase):
    def test_prose_reflow_preserves_utf8_offsets(self):
        with self.assertRaises(ValueError):
            Document("x", 1, wrap=None)
        with Document("海辺。明日", 4, wrap="prose") as doc:
            self.assertEqual((doc.wrap, doc.rows), ("prose", 3))
            self.assertEqual(doc.row(0), DocumentRow(0, 3, 3))
            self.assertEqual(doc.row(1), DocumentRow(3, 9, 9))
            self.assertEqual(doc.locate(6), DocumentPosition(1, 2))
            self.assertEqual(doc.reflow(6), 2)
            self.assertEqual(doc.wrap, "prose")
            doc.reflow(4, wrap="word")
            self.assertEqual(doc.locate(6), DocumentPosition(1, 0))
            doc.reflow(4, wrap="prose")
            self.assertEqual(doc.locate(6), DocumentPosition(1, 2))

    def test_search_reveal_and_scrolled_click(self):
        with Document("aaa abcdeXy bla", 10) as doc:
            self.assertEqual(doc.rows, 3)
            self.assertEqual(doc.row(0), DocumentRow(0, 3, 4))
            self.assertEqual(doc.row(1), DocumentRow(4, 11, 12))
            self.assertIsNone(doc.row(3))
            self.assertIsNone(doc.hit(3, 0))
            self.assertEqual(doc.locate(3), (0, 3))
            self.assertEqual(doc.locate(doc.byte_length), (2, 3))
            match, = doc.find("x")
            self.assertEqual(match, DocumentRange(9, 10))
            # The rest of the word pushes X to the next row despite room in the prefix.
            pos = doc.locate(match.start)
            self.assertEqual(pos, DocumentPosition(1, 5))
            doc.set_spans([DocumentSpan(4, 11, attrs=Attr.UNDERLINE, tag=17)])
            clicked = []

            def draw(ui):
                ui.fill(0, 0, ui.width, ui.height, "#")
                count = doc.draw(ui, 1, 1, 6, 2, first=pos.row, highlight=match)
                self.assertEqual(count, 2)

            def receive(event):
                clicked.append(doc.hit(event.x - 1, pos.row + event.y - 1))

            with TestScreen(8, 3, draw, receive, mode=Mode.MONO) as screen:
                screen.assert_snapshot("########\n#abcdeX#\n#bla####")
                self.assertEqual(screen.cell_at(5, 1).attrs, Attr.UNDERLINE)
                self.assertEqual(screen.cell_at(6, 1).attrs, Attr.REVERSE)
                screen.send(MouseEvent("left", "press", 6, 1))
                self.assertEqual(clicked, [DocumentHit(9, 10, 17)])
            self.assertEqual(doc.reflow(15), 1)
            self.assertEqual(doc.locate(match.start), (0, 9))
            self.assertEqual(doc.hit(9, 0), clicked[0])
            self.assertEqual(doc.selected_text(12, 0), "aaa abcdeXy ")

    def test_whole_glyphs_exact_matches_and_highlight(self):
        label = "👩‍🔧fix e\u0301cho\r\n海"
        with Document(label.encode(), 20) as doc, Tidal(12, 2) as ui:
            self.assertEqual(doc.text, label)
            self.assertEqual(doc.byte_length, 26)
            match, = doc.find("🔧")
            self.assertEqual(match, (7, 11))
            self.assertEqual(doc.locate(7), (0, 0))
            self.assertEqual(doc.selection(11, 7), (0, 11))
            self.assertEqual(doc.selected_text(*match), "👩‍🔧")
            self.assertEqual(doc.selected_text(*doc.find("E")[0]), "e\u0301")
            self.assertEqual(doc.selection(16, 16), (15, 15))
            self.assertEqual(doc.selected_text(23, 22), "\r\n")
            self.assertEqual(doc.row(0), (0, 21, 23))
            spans = [DocumentSpan(0, 4, tag=3), DocumentSpan(7, 11, tag=7),
                     DocumentSpan(16, 18, 0x123456, 0x456789, Attr.BOLD, 0xFFFFFFFF)]
            doc.set_spans(iter(spans))
            spans.clear()
            self.assertEqual(doc.hit(0, 0), DocumentHit(0, 11, 3))
            self.assertEqual(doc.hit(1, 0), doc.hit(0, 0))
            self.assertEqual(doc.hit(6, 0), (15, 18, 0xFFFFFFFF))
            mark = DocumentSpan(*match, 0x112233, 0x334455, Attr.ITALIC, 42)
            self.assertEqual(doc.draw(ui, highlight=mark), 2)
            self.assertEqual(ui.cell_at(0, 0), Cell("👩‍🔧", 2, mark.fg, mark.bg, mark.attrs))
            self.assertEqual(ui.cell_at(6, 0), Cell("e\u0301", 1, 0x123456, 0x456789, Attr.BOLD))
            self.assertEqual(doc.hit(0, 0).tag, 3)
            doc.draw(ui, highlight=DocumentSpan(7, 7, attrs=Attr.REVERSE))
            self.assertEqual(ui.cell_at(0, 0).attrs, 0)
            doc.set_spans([])
            self.assertEqual(doc.hit(1, 0).tag, 0)

    def test_empty_hidden_and_narrow_layouts(self):
        with Document("", 8) as doc:
            self.assertEqual((doc.rows, doc.text, doc.selection(0, 0)), (0, "", (0, 0)))
            self.assertIsNone(doc.locate(0))
            self.assertEqual(doc.find("a"), [])
        with Document("海\r\n", 0, wrap="glyph") as doc, Tidal(3, 1) as ui:
            doc.set_spans([DocumentSpan(0, 3, tag=1)])
            self.assertEqual(doc.rows, 0)
            self.assertIsNone(doc.locate(0))
            self.assertIsNone(doc.row(0))
            self.assertIsNone(doc.hit(0, 0))
            self.assertEqual(doc.draw(ui), 0)
            self.assertEqual(doc.selected_text(*doc.find("海")[0]), "海")
            self.assertEqual(doc.reflow(1), 1)
            self.assertEqual((doc.width, doc.wrap), (1, "glyph"))
            self.assertEqual(doc.draw(ui), 1)
            self.assertEqual(ui.snapshot(), "…  ")
            self.assertEqual(doc.hit(0, 0), (0, 3, 1))
            self.assertEqual(doc.row(0), (0, 3, 5))
            self.assertEqual(doc.draw(ui, first=0xFFFFFFFF), 0)
            self.assertEqual(doc.reflow(2, wrap="word"), 1)
            self.assertEqual(doc.wrap, "word")
            self.assertEqual(doc.hit(1, 0), (0, 3, 1))

    def test_clipping_stops_at_a_partial_wide_glyph(self):
        with Document("a海z", 4) as doc, Tidal(2, 1) as ui:
            # A new style after the clipped glyph must not squeeze z into its place.
            doc.draw(ui, highlight=DocumentRange(4, 5))
            self.assertEqual(ui.snapshot(), "a ")
            doc.set_spans([DocumentSpan(1, 4, attrs=Attr.BOLD)])
            doc.draw(ui)
            self.assertEqual(ui.snapshot(), "a ")
        with Document("one   \r\ntwo", 3) as doc:
            self.assertEqual(doc.row(0), DocumentRow(0, 3, 8))
            self.assertEqual(doc.rows, 2)
            self.assertEqual(doc.selected_text(3, 8), "   \r\n")

    def test_bounded_search_and_resume(self):
        with Document("KſKS\0ks", 8) as doc:
            self.assertEqual(doc.text, "KſKS\0ks")
            page = doc.find("ks", limit=2)
            self.assertEqual(page, [(0, 5), (5, 7)])
            self.assertEqual(doc.find(b"ks", start=page[-1].end), [(8, 10)])
            self.assertEqual(doc.find("ks", limit=0), [])
            self.assertEqual(doc.find(""), [])
        with Document("A" * 8195, 80) as doc:
            page = doc.find("aa", limit=4096)
            self.assertEqual(len(page), 4096)
            self.assertEqual(doc.find("aa", start=page[-1].end), [(8192, 8194)])

    def test_failure_preserves_layout_spans_and_screen(self):
        for data, width in ((b"\xff", 1), ("", 8193), ("x" * (2**20 + 1), 1)):
            with self.assertRaises(ValueError):
                Document(data, width)
        with Document("海ab", 6) as doc, Tidal(6, 1) as ui:
            valid = DocumentSpan(0, 3, tag=12)
            doc.set_spans([valid])
            ui.fill(0, 0, 6, 1, "#")
            for spans in ([valid, valid], [DocumentSpan(3, 4), valid], [DocumentSpan(3, 3)],
                          [DocumentSpan(1, 3)], [DocumentSpan(0, 6)], [valid] * 65537,
                          [valid._replace(fg=2**24)], [valid._replace(attrs=64)], [valid._replace(tag=2**32)]):
                with self.assertRaises(ValueError):
                    doc.set_spans(spans)
            for call in (lambda: doc.reflow(8193), lambda: doc.reflow(2, wrap="line"),
                         lambda: doc.locate(1), lambda: doc.locate(6), lambda: doc.selection(0, 2),
                         lambda: doc.find(b"\xff"), lambda: doc.find("z" * 513),
                         lambda: doc.find("a", start=1), lambda: doc.find("a", limit=4097),
                         lambda: doc.draw(ui, highlight=DocumentSpan(1, 3)),
                         lambda: doc.draw(ui, highlight=DocumentRange(4, 3)),
                         lambda: doc.draw(ui, bg=2**24)):
                with self.assertRaises(ValueError):
                    call()
            with self.assertRaises(TypeError):
                doc.set_spans([valid._replace(tag=True)])
            self.assertEqual((doc.width, doc.wrap, doc.rows), (6, "word", 1))
            self.assertEqual(doc.hit(1, 0).tag, 12)
            self.assertEqual(ui.snapshot(), "######")

    def test_ownership(self):
        with Document("code", 5) as doc, ThreadPoolExecutor(1) as pool:
            with self.assertRaises(TypeError):
                copy.copy(doc)
            with self.assertRaises(RuntimeError):
                pool.submit(doc.selected_text, 0, 4).result()
            saved = doc.selected_text(0, 4)

            def interrupted():
                doc.close()
                yield DocumentSpan(0, 4)

            with self.assertRaises(RuntimeError):
                doc.set_spans(interrupted())
        self.assertEqual(saved, "code")
        with self.assertRaises(RuntimeError):
            doc.find("x")


class TestReview(unittest.TestCase):
    patch = "--- a/app.py\n+++ b/app.py\n@@ -1,2 +1,2 @@\n ready\n-limit = 3\n+limit = 5\n"
    article = "# Plan\n```python\nprint(42) # 海\n```"

    def test_markdown_offset_and_empty_canvas(self):
        with Tidal(30, 5) as ui:
            ui.fill(0, 0, 30, 5, ".")
            pane = ui.view(1, 1, 28, 2)
            self.assertEqual(pane.markdown(0, 0, 99, 3, self.article.encode(), offset=2), 2)
            self.assertIn("print(42) # 海", ui.snapshot())
            self.assertNotIn("Plan", ui.snapshot())
            self.assertEqual(ui.cell_at(29, 1).text, ".")
            self.assertEqual(ui.cell_at(2, 3).text, ".")
            self.assertEqual(pane.markdown(0, 0, 28, 2, self.article, offset=99), 0)
            self.assertEqual(pane.cell_at(3, 0).text, " ")
            self.assertEqual(pane.markdown(0, 5, 28, 2, "# Hidden"), 0)
            with self.assertRaises(ValueError):
                ui.markdown(0, 0, 8, 1, "text", offset=-1)
            with self.assertRaises(ValueError):
                ui.markdown(0, 0, 8, 1, b"x" * (2**20 + 1))

    def test_light_theme_on_real_code_and_changes(self):
        theme = Theme.HIGH_CONTRAST_LIGHT
        with DiffView(self.patch) as diff, Tidal(80, 9) as ui:
            self.assertEqual(ui.markdown(0, 0, 80, 4, self.article, theme=theme), 4)
            self.assertNotEqual(ui.cell_at(2, 2).fg, ui.cell_at(8, 2).fg)
            for split in (False, True):
                diff.set_split(split)
                self.assertTrue(diff.select_row(3))
                diff.draw(ui, y=4, theme=theme)
                self.assertEqual(diff.info.split, split)
                frame = ui.snapshot()
                for text in ("Plan", "print(42)", "limit = 3", "limit = 5"):
                    self.assertIn(text, frame)
                pairs = set()
                for y in range(ui.height):
                    for x in range(ui.width):
                        cell = ui.cell_at(x, y)
                        if cell.text and cell.text not in " │─╭╰":
                            pairs.add((cell.fg, cell.bg))
                for ink, paper in pairs:
                    for mode in (Mode.RGB, Mode.INDEXED):
                        self.assertGreaterEqual(contrast_ratio(ink, paper, mode), 7)

    def test_diff_row_copies_raw_labels_and_source_after_close(self):
        name = "a/海\0file.py"
        text = "−1\0\x1b[31m海"
        patch_text = (f"--- {name}\told\r\n+++ /dev/null\r\n"
                      f"@@ -17 +0,0 @@ deleted\r\n-{text}\r\n"
                      "\\ No newline at end of file\r\n")
        with DiffView(patch_text.encode()) as diff:
            rows = [diff.row(i) for i in range(diff.info.rows)]
        self.assertEqual(rows, [
            DiffRow(0, "header", "@@ -17 +0,0 @@ deleted", name, 0, None, None),
            DiffRow(1, "removed", text, name, 0, 17, None),
            DiffRow(2, "note", "\\ No newline at end of file", name, 0, None, None),
        ])
        with self.assertRaises(AttributeError):
            rows[1].text = "replacement"

    def test_diff_row_without_file_headers_or_text(self):
        with DiffView("@@ -3 +5 @@\n \n@@ -8,0 +11,2 @@\n+\n+++ a\n") as diff:
            self.assertEqual(diff.row(1), DiffRow(1, "context", "", "(patch)", 0, 3, 5))
            self.assertEqual(diff.row(3), DiffRow(3, "added", "", "(patch)", 1, None, 11))
            self.assertEqual(diff.row(4), DiffRow(4, "added", "++ a", "(patch)", 1, None, 12))
        with DiffView("--- old\n+++ \n@@ -1 +1 @@\n x\n") as diff:
            self.assertEqual(diff.row(1).path, "")

    def test_diff_row_bounds_thread_and_lifetime(self):
        with DiffView("") as empty:
            self.assertIsNone(empty.row(0))
        with DiffView(self.patch) as diff, ThreadPoolExecutor(1) as worker:
            for index in (diff.info.rows, 0xFFFFFFFE):
                self.assertIsNone(diff.row(index))
            for index in (-1, 0xFFFFFFFF, 1 << 64):
                with self.assertRaises(ValueError):
                    diff.row(index)
            for index in (None, True, 1.5):
                with self.assertRaises(TypeError):
                    diff.row(index)
            with self.assertRaisesRegex(RuntimeError, "creating thread"):
                worker.submit(diff.row, 0).result()
        with self.assertRaisesRegex(RuntimeError, "closed"):
            diff.row(0)

    def test_diff_row_optional_export(self):
        lib = tidal._library(None)

        class Legacy:
            def __getattr__(self, name):
                if name == "tidal_diff_get_row":
                    raise AttributeError(name)
                return getattr(lib, name)

        with patch("tidal._library", return_value=Legacy()), DiffView(self.patch) as diff:
            self.assertTrue(diff.select_row(2))
            with self.assertRaisesRegex(NotImplementedError, "diff.get_row"):
                diff.row(2)
            self.assertEqual(diff.info.selected, 2)

    def test_split_selection_at_absolute_pointer_and_resize(self):
        with DiffView(self.patch.encode(), split=True) as diff, Tidal(84, 8) as ui:
            self.assertFalse(diff.select_at(6, 5))
            pane = ui.view(1, 1, 82, 6)
            diff.draw(pane, 1, 1)
            self.assertEqual(diff.info, DiffInfo(1, 1, 1, 1, 4, 0, 0, True, 0))
            self.assertFalse(diff.select_at(1, 5))
            self.assertTrue(diff.select_at(6, 5))
            self.assertEqual(diff.info.selected, 2)
            self.assertEqual(diff.row(diff.info.selected),
                             DiffRow(2, "removed", "limit = 3", "b/app.py", 0, 2, None))
            self.assertTrue(diff.select_at(79, 5))
            before = diff.info
            self.assertEqual(diff.row(before.selected),
                             DiffRow(3, "added", "limit = 5", "b/app.py", 0, None, 2))
            self.assertEqual(diff.row(1), DiffRow(1, "context", "ready", "b/app.py", 0, 1, 1))
            self.assertEqual(diff.info, before)
            self.assertEqual(diff.info.selected, 3)
            self.assertFalse(diff.select_row(4))
            ui.resize(71, 6)
            with self.assertRaises(RuntimeError):
                diff.draw(pane)
            diff.draw(ui)
            self.assertFalse(diff.info.split)
            self.assertEqual(diff.info.selected, 3)
            ui.resize(90, 8)
            diff.draw(ui, dusk=True)
            self.assertTrue(diff.info.split)
            self.assertIn("limit = 5", ui.snapshot())
            diff.draw(ui, width=0)
            self.assertFalse(diff.select_at(6, 5))

    def test_unicode_search_and_keyboard_navigation(self):
        patch = "@@ -1 +1 @@\n-K 海\n+K 海\n@@ -8 +8 @@\n-old\n+new\n"
        with DiffView(patch) as diff:
            def paint(ui):
                diff.draw(ui.view(0, 0, ui.width, ui.height))

            def update(event):
                return Action.REDRAW if diff.handle(event) else Action.IGNORE

            with TestScreen(48, 8, paint, update) as screen:
                self.assertTrue(diff.find("k 海"))
                self.assertEqual(diff.info.selected, 1)
                self.assertTrue(diff.find("k 海".encode(), backward=True))
                self.assertEqual(diff.info.selected, 2)
                self.assertFalse(diff.find("absent"))
                self.assertEqual(diff.info.selected, 2)
                diff.clear_match()
                self.assertEqual(screen.feed(b"n"), Action.REDRAW)
                self.assertEqual(diff.info.hunk, 1)
                self.assertEqual(screen.feed(b"p"), Action.REDRAW)
                self.assertEqual(diff.info.hunk, 0)
                self.assertFalse(diff.handle(PasteEvent(b"n")))
                self.assertFalse(diff.handle(MouseEvent("left", "press", 0, 1)))
            self.assertTrue(diff.select_row(0))

    def test_diff_validation_and_lifetime(self):
        for invalid in (b"\xff", "not a unified patch", "@@ -1 +1 @@\n+missing deletion"):
            with self.assertRaises(ValueError):
                DiffView(invalid)
        with self.assertRaises(TypeError):
            DiffView("", split=1)
        with DiffView("") as diff, Tidal(24, 2) as ui:
            self.assertEqual(diff.info, DiffInfo(0, 0, 0, 0, 0, None, None, False, 0))
            diff.draw(ui)
            self.assertIn("No changes", ui.snapshot())
            with self.assertRaises(ValueError):
                diff.select_row(-1)
            with self.assertRaises(ValueError):
                diff.find(b"\xff")
            with self.assertRaises(ValueError):
                diff.draw(ui, theme=Theme.DUSK, dusk=True)
            with patch.object(diff, "_lib", MagicMock(_handle=-1)), self.assertRaisesRegex(
                    ValueError, "same native library"):
                diff.draw(ui.view(0, 0, 1, 1))
            with ThreadPoolExecutor(1) as worker, self.assertRaises(RuntimeError):
                worker.submit(diff.find, "q").result()
        with self.assertRaises(RuntimeError):
            diff.handle(PasteEvent(b"x"))
        with self.assertRaises(RuntimeError):
            _ = diff.info


class TestSearch(unittest.TestCase):
    def test_find_utf8_spans(self):
        for label, query, expected in (
            ("海Kſks", b"ks", (3, 8)), ("ks", "Kſ", (0, 2)),
            ("σΣ", "ς", (0, 2)), ("ß", "ss", None), ("é", "e\u0301", None),
            (b"a\0B\nC", "\0b\n", (1, 4)), (b"a\xffb", "ab", None),
            (b"\xffb", "B", (1, 2)), (b"\xff", "\ufffd", None),
            ("", "", (0, 0)), ("", "x", None), ("é" * 256, "É" * 256, (0, 512)),
        ):
            with self.subTest(label=label, query=query):
                self.assertEqual(find(label, query), expected)
                index = FilterIndex([label])
                self.assertEqual(list(index.filter(query)), [] if expected is None else [0])

    def test_excerpt_context_markers_and_partial_hits(self):
        label = "abcDEFghi"
        hit = find(label, "def")
        row = excerpt(label, hit, 7)
        self.assertEqual(row, SearchExcerpt(2, 7, 3, 6, 2, 5, 7, True, True, True,
                                            "c", "DEF", "g", "…cDEFg…"))
        with self.assertRaises(AttributeError):
            row.text = "changed"
        for width, preview in ((9, label), (6, "…cDEF…"), (5, "…DEF…"), (4, "…DEF"), (3, "DEF"), (2, "DE")):
            self.assertEqual(excerpt(label, hit, width).text, preview)
        self.assertEqual(excerpt("a東京b", (1, 7), 3), SearchExcerpt(
            1, 4, 1, 4, 0, 2, 3, False, True, False, "", "東", "", "東…"))
        for width in (0, 1):
            self.assertEqual(excerpt("a東京b", (1, 7), width), SearchExcerpt(
                1, 1, 1, 1, 0, width, width, False, bool(width), False, "", "", "", "…" * width))

    def test_excerpt_expands_clusters_and_keeps_source_parts(self):
        for cluster, part in (("e\u0301", "\u0301"), ("क्षि", "ष"), ("👩🏾‍💻", "💻"), ("\r\n", "\n")):
            label = "a" + cluster + "b"
            hit = find(label, part)
            row = excerpt(label, hit, 20)
            self.assertEqual((row.before, row.match, row.after), ("a", cluster, "b"))
            self.assertEqual((row.hit_start, row.hit_end), (1, 1 + len(cluster.encode())))
            self.assertEqual(excerpt(label.encode(), hit, 20), row)
        label = "海\r\nabc\tDEF\rx\nz"
        self.assertEqual(excerpt(label, find(label, "ABC"), 14), SearchExcerpt(
            0, len(label.encode()), 5, 8, 3, 6, 14, False, False, True,
            "海\r\n", "abc", "\tDEF\rx\nz", "海↵abc⇥DEF↵x↵z"))
        self.assertEqual(excerpt(b"\0x", (1, 2), 2).before, "\0")

    def test_excerpt_validation_and_legacy_library(self):
        for hit in ((0, 0), (0, 1), (1, 3), (3, 0), (0, 4), (-1, 3)):
            with self.assertRaises(ValueError):
                excerpt("海", hit, 3)
        for hit in (None, (), (0,), (0, 1, 2), [0, 3], (True, 3), (0, "3")):
            with self.assertRaises(TypeError):
                excerpt("海", hit, 3)
        for limit in (-1, 8193):
            with self.assertRaises(ValueError):
                excerpt("abc", (0, 1), limit)
        with self.assertRaises(TypeError):
            excerpt("abc", (0, 1), False)
        for text in (b"abc\xff", "abc\udfff", "海" + "x" * ((1 << 20) - 2)):
            with self.assertRaises(ValueError):
                excerpt(text, (0, 3), 3)
        lib = tidal._library(None)
        self.assertEqual(excerpt("海" + "x" * ((1 << 20) - 3), (0, 3), 8192, library=lib._name).cells, 8192)
        with patch("tidal._library") as load:
            legacy = load.return_value
            del legacy.tidal_excerpt, legacy.tidal_draw_excerpt
            legacy.tidal_find = lib.tidal_find
            hit = find("海", "海")
            self.assertEqual(hit, (0, 3))
            with self.assertRaisesRegex(NotImplementedError, "excerpt"):
                excerpt("海", hit, 2)
            with Tidal(3, 1) as ui, self.assertRaisesRegex(NotImplementedError, "draw_excerpt"):
                ui.draw_excerpt(0, 0, "海", hit)

    def test_draw_excerpt_clips_locally_and_styles_visible_hit(self):
        label = "abcDEFghi"
        hit = find(label, "def")
        with Tidal(12, 2) as ui:
            pane = ui.view(1, 1, 8, 1)
            ui.text(0, 1, "............")
            row = pane.draw_excerpt(1, 0, label.encode(), hit, fg=0x123, bg=0x456, attrs=Attr.ITALIC)
            self.assertEqual(row, excerpt(label, hit, 7))
            self.assertEqual(ui.snapshot().splitlines()[1], "..…cDEFg…...")
            self.assertEqual(ui.cell_at(2, 1), Cell("…", 1, 0x123, 0x456, Attr.ITALIC))
            self.assertEqual(ui.cell_at(4, 1), Cell("D", 1, 0x456, 0x123, Attr.ITALIC | Attr.BOLD))
            style = Style(0x445566, 0x112233, Attr.DIM)
            row = ui.draw_excerpt(0, 0, "a東京b", (1, 7), max_width=1, highlight_style=style)
            self.assertEqual(row, excerpt("a東京b", (1, 7), 1))
            self.assertEqual(ui.cell_at(0, 0), Cell("…", 1, *style))
            snapshot = ui.snapshot()
            for x, y in ((8, 0), (0, 1)):
                self.assertEqual(pane.draw_excerpt(x, y, label, hit), excerpt(label, hit, 0))
            self.assertEqual(ui.snapshot(), snapshot)
            ui.resize(4, 1)
            with self.assertRaises(RuntimeError):
                pane.draw_excerpt(0, 0, label, hit)
        with self.assertRaises(RuntimeError):
            ui.draw_excerpt(0, 0, label, hit)

    def test_draw_excerpt_keeps_combining_marks_separate_from_substitutions(self):
        with Tidal(3, 1) as ui:
            for source, marker in (("\n", "↵"), ("\r", "↵"), ("\r\n", "↵"), ("\t", "⇥"), ("x\n", "…")):
                label = source + "\u0301a"
                row = ui.draw_excerpt(0, 0, label, find(label, "a"))
                self.assertEqual(row.text, marker + "\u0301a")
                self.assertEqual((row.cells, row.highlight_start, row.highlight_end), (3, 2, 3))
                self.assertEqual(ui.cell_at(0, 0).text, marker)
                self.assertEqual(ui.cell_at(2, 0).text, "a")
                self.assertTrue(ui.cell_at(2, 0).attrs & Attr.BOLD)

    def test_draw_excerpt_rejects_bad_input_without_mutating_screen(self):
        with Tidal(8, 1) as ui:
            ui.text(0, 0, "original")
            for options in (dict(fg=-1), dict(bg=1 << 24), dict(attrs=64), dict(max_width=-1),
                            dict(highlight_style=Style(1, 2, 64))):
                with self.assertRaises(ValueError):
                    ui.draw_excerpt(0, 0, "abc", (0, 1), **options)
            with self.assertRaises(TypeError):
                ui.draw_excerpt(0, 0, "abc", (0, 1), highlight_style=(1, 2, 0))
            for text in (b"abc\xff", "海"):
                with self.assertRaises(ValueError):
                    ui.draw_excerpt(0, 0, text, (0, 1))
            self.assertEqual(ui.snapshot(), "original")

    def test_stable_indices_append_and_rebuild(self):
        index = FilterIndex(iter(["", "Kſ", b"KS\0", "k", "s", "Kſ", b"\xff"]))
        first = index.filter("ks")
        self.assertEqual(first, array("I", [1, 2, 5]))
        self.assertEqual(index.append("Ks"), 7)
        self.assertEqual(len(index), 8)
        self.assertEqual(index.filter(""), array("I", range(8)))
        self.assertEqual(list(index.filter("ks")), [1, 2, 5, 7])
        self.assertEqual(list(index.filter(b"\0")), [2])
        for bad in ("text", b"text", ["one", None]):
            with self.assertRaises(TypeError):
                index.rebuild(bad)
            self.assertEqual(len(index), 8)
        index.clear()
        self.assertEqual(len(index), 0)
        self.assertFalse(index.filter(""))
        index.rebuild(["", "", ""])
        self.assertEqual(list(index.filter("")), [0, 1, 2])
        self.assertEqual(first, array("I", [1, 2, 5]))

    def test_streaming_batches_preserve_original_ids(self):
        index = FilterIndex(["Kſ", "other", "KS"])
        hits = index.filter("ks")
        for batch in [[], ["", "k", "s", "Kſ"], [b"kS", b"\xffks", "other"]]:
            first = len(index)
            for label in batch:
                index.append(label)
            hits.extend(index.filter(b"ks", first=first))
            self.assertEqual(hits, index.filter("ks"))
            self.assertEqual(list(index.filter("", first=first)), list(range(first, len(index))))
            self.assertFalse(index.filter("ks", first=len(index)))
        self.assertEqual(list(hits), [0, 2, 6, 7, 8])
        self.assertEqual(list(index.filter("other")), [1, 9])

    def test_filter_into_capacity_and_reuse(self):
        index = FilterIndex(["k", "k", "x", "K", "K"])
        rows = array("I", [99, 99])
        self.assertEqual(index.filter_into("k", rows, first=1), 3)
        self.assertEqual(list(rows), [1, 3])
        self.assertEqual(index.filter_into("x", rows), 1)
        self.assertEqual(list(rows), [2, 3])
        self.assertEqual(index.filter_into("", rows, first=len(index)), 0)
        self.assertEqual(list(rows), [2, 3])
        self.assertEqual(index.filter_into("", array("I"), first=2), 3)
        self.assertEqual(FilterIndex().filter_into("", rows), 0)
        self.assertEqual(list(rows), [2, 3])

    def test_suffix_validation_does_not_modify_or_pin_output(self):
        index = FilterIndex(["α", "β"])
        rows = array("I", [42])
        for first in (-1, 3, 2**32, True, 1.0):
            error = ValueError if type(first) is int else TypeError
            with self.assertRaises(error):
                index.filter("", first=first)
            with self.assertRaises(error):
                index.filter_into("", rows, first=first)
        for invalid in (array("i"), array("L"), [], bytearray(4), memoryview(array("I"))):
            with self.assertRaises(TypeError):
                index.filter_into("", invalid)
        with self.assertRaises(TypeError):
            index.filter("β", 1)
        with self.assertRaises(TypeError):
            index.filter_into("β", rows, 1)
        with self.assertRaises(ValueError):
            index.filter(b"\xff", first=len(index))
        try:
            index.filter_into(b"\xff", rows, first=1)
        except ValueError:
            rows.append(43)
            index.append("γ")
        else:
            self.fail("Invalid suffix query accepted")
        self.assertEqual(list(rows), [42, 43])

    def test_legacy_filter_without_suffix(self):
        current = tidal._library(None)
        with patch("tidal._library") as load:
            legacy = load.return_value
            del legacy.tidal_filter_from
            legacy.tidal_filter = current.tidal_filter
            index = FilterIndex(["α", "β"])
            rows = array("I", [42])
            self.assertEqual(list(index.filter("α", first=0)), [0])
            self.assertEqual(index.filter_into("β", rows), 1)
            with self.assertRaisesRegex(NotImplementedError, "incremental filtering"):
                index.filter_into("", rows, first=1)
            self.assertEqual(list(rows), [1])

    def test_invalid_query_and_thread_ownership(self):
        index = FilterIndex(["jobs"])
        for value in (b"\xff", b"x" * 513, "é" * 257):
            with self.assertRaises(ValueError):
                find("", value)
            try:
                index.filter(value)
            except ValueError:
                # The exception traceback is still alive during this append.
                index.append("row")
            else:
                self.fail("Invalid filter query accepted")
        with ThreadPoolExecutor(1) as pool:
            for fn, args in ((index.append, ("x",)), (index.clear, ()), (index.rebuild, ([],)),
                             (index.filter, ("",)), (index.filter_into, ("", array("I")))):
                with self.assertRaisesRegex(RuntimeError, "creating thread"):
                    pool.submit(fn, *args).result()
        with self.assertRaises(TypeError):
            copy.copy(index)
        self.assertEqual(list(index.filter("row")), [1, 2, 3])

    def test_large_filter_drives_only_visible_labels(self):
        index = FilterIndex(f"Build {i:05d}" for i in range(100000))
        matches = index.filter("build 99")
        self.assertEqual(matches, array("I", range(99000, 100000)))
        rows = VirtualList(len(matches))
        rows.select(len(matches) - 1)
        with Tidal(10, 2) as ui:
            rows.draw(ui, lambda i: str(matches[i]))
            self.assertEqual(rows.visible, range(998, 1000))
            self.assertIn("> 99999", ui.snapshot())


class TestDataGrid(unittest.TestCase):
    def test_cursor_bounds_track_the_live_cell_in_the_last_layout(self):
        with DataGrid(8, [4, 12, 8], frozen=1) as grid, Tidal(14, 6) as ui:
            self.assertIsNone(grid.cursor_bounds)
            grid.set_rows(8)
            grid.handle(KeyEvent("down"))
            self.assertEqual(grid.handle(KeyEvent("enter")), GridEffect("activate", 1, 0))
            grid.draw(ui, ["A", "B", "C"], lambda *_: "x", 2, 1, 50, 4)
            self.assertEqual(grid.cursor_bounds, GridRect(2, 3, 4, 1))
            grid.handle(KeyEvent("right"))
            self.assertEqual(grid.cursor_bounds, GridRect(7, 3, 6, 1))  # clipped before scrollbar
            grid.append_rows(1)
            self.assertEqual(grid.cursor_bounds, GridRect(7, 3, 6, 1))
            grid.handle(KeyEvent("right"))
            self.assertIsNone(grid.cursor_bounds)
            grid.handle(KeyEvent("end"))
            self.assertEqual(grid.handle(KeyEvent("enter")), GridEffect("activate", 8, 2))
            self.assertIsNone(grid.cursor_bounds)
            with grid.layout(ui, 2, 1, 50, 4):
                self.assertIsNone(grid.cursor_bounds)
            self.assertEqual(grid.cursor_bounds, GridRect(2, 4, 8, 1))
            grid.select(0, 2)
            self.assertIsNone(grid.cursor_bounds)
            grid.select(8, 2)
            self.assertIsInstance(grid.cursor_bounds, GridRect)
            grid.set_width(2, 7)
            self.assertIsNone(grid.cursor_bounds)

    def test_enter_after_replacement_failure_and_hidden_frames(self):
        enter = KeyEvent("enter")
        with DataGrid(3, [4]) as grid, Tidal(8, 4) as ui:
            def draw(width=8):
                grid.draw(ui, ["A"], lambda *_: "new", width=width)

            draw()
            grid.set_rows(3)
            grid.select(0, 0)
            grid.handle(KeyEvent("up"))  # Already at the limit.
            self.assertIsNone(grid.cursor_bounds)
            self.assertEqual(grid.handle(enter).kind, "ignored")
            grid.handle(KeyEvent("down"))
            self.assertEqual(grid.handle(enter), GridEffect("activate", 1, 0))
            self.assertIsNone(grid.cursor_bounds)
            draw()
            self.assertEqual(grid.cursor_bounds, GridRect(0, 2, 4, 1))
            with self.assertRaisesRegex(ValueError, "abort"):
                with grid.layout(ui):
                    self.assertIsNone(grid.cursor_bounds)
                    raise ValueError("abort")
            grid.set_rows(3)
            grid.handle(KeyEvent("up"))
            self.assertIsNone(grid.cursor_bounds)
            self.assertEqual(grid.handle(enter).kind, "ignored")
            draw(0)
            grid.handle(KeyEvent("down"))
            self.assertIsNone(grid.cursor_bounds)
            self.assertEqual(grid.handle(enter).kind, "ignored")
            draw()
            self.assertEqual(grid.handle(enter), GridEffect("activate", 1, 0))
            grid.set_rows(0)
            draw()
            grid.append_rows(3)
            grid.handle(KeyEvent("down"))
            self.assertEqual(grid.handle(enter).kind, "ignored")
            self.assertIsNone(grid.cursor_bounds)

    def test_cursor_bounds_require_live_surface_without_retaining_it(self):
        with DataGrid(3, [4]) as grid:
            def draw(ui):
                grid.draw(ui, ["A"], lambda *_: "x")

            with Tidal(8, 4) as ui:
                draw(ui)
                ui.resize(8, 4)
                self.assertEqual(grid.cursor_bounds, GridRect(0, 1, 4, 1))
                ui.resize(6, 2)
                ui.resize(8, 4)
                self.assertIsNone(grid.cursor_bounds)
                self.assertEqual(grid.handle(MouseEvent("left", "press", 0, 2)).kind, "ignored")
                self.assertEqual(grid.handle(KeyEvent("enter")).kind, "ignored")
                draw(ui)
                self.assertEqual(grid.handle(KeyEvent("enter")), GridEffect("activate", 0, 0))
                grid.handle(MouseEvent("left", "press", 4, 0))
                grid.handle(MouseEvent("left", "move", 6, 0))
                self.assertTrue(grid.state.dragging)
                ui.resize(9, 4)
                self.assertFalse(grid.state.dragging)
                self.assertEqual(grid.width(0), 4)
                self.assertEqual(grid.handle(MouseEvent("left", "release", 6, 0)).kind, "ignored")
                draw(ui)
            self.assertIsNone(grid.cursor_bounds)
            self.assertEqual(grid.handle(KeyEvent("enter")).kind, "ignored")
            ui = Tidal(8, 4)
            draw(ui)
            ref = weakref.ref(ui)
            del ui
            self.assertIsNone(ref())
            self.assertIsNone(grid.cursor_bounds)
            self.assertEqual(grid.handle(KeyEvent("enter")).kind, "ignored")
            with TestScreen(8, 4, draw, lambda _: Action.IGNORE) as screen:
                self.assertEqual(grid.cursor_bounds, GridRect(0, 1, 4, 1))
                screen.resize(2, 1)
                self.assertEqual(grid.cursor_bounds, GridRect(0, 0, 2, 1))
            self.assertIsNone(grid.cursor_bounds)

    def test_cursor_bounds_optional_export(self):
        lib = tidal._library(None)

        class Legacy:
            def __getattr__(self, name):
                if name == "tidal_grid_cursor_bounds":
                    raise AttributeError(name)
                return getattr(lib, name)

        with patch("tidal._library", return_value=Legacy()), Tidal(8, 3) as ui, DataGrid(2, [4]) as grid:
            grid.draw(ui, ["A"], lambda *_: "x")
            with self.assertRaisesRegex(NotImplementedError, "grid.cursor_bounds"):
                _ = grid.cursor_bounds
            grid.handle(KeyEvent("down"))
            self.assertEqual(grid.handle(KeyEvent("enter")), GridEffect("activate", 1, 0))

    def test_only_visible_labels_are_requested(self):
        headers = ["Job", "City", "Stage", "Seconds"]
        calls = []

        def cell(row, column):
            calls.append((row, column))
            return str(row + 1) if column == 0 else "海"

        with DataGrid(1_000_000, [8, 12, 16, 10], frozen=1) as grid, Tidal(80, 5) as ui:
            with patch.object(grid._api, "paint", wraps=grid._api.paint) as paint:
                first = grid.draw(ui, headers, cell)
                self.assertEqual(paint.call_count, 1)
            self.assertEqual(first.body, GridRect(0, 1, 79, 4))
            self.assertEqual(first.track, GridRect(79, 1, 1, 4))
            self.assertEqual(first.spans[0], GridSpan(0, 0, 8, 8))
            self.assertEqual(calls, [(r, c) for r in range(4) for c in range(4)])
            self.assertEqual(grid.handle(KeyEvent("end", ctrl=True)), GridEffect("changed"))
            self.assertEqual(grid.handle(KeyEvent("enter")), GridEffect("activate", 999999, 3))
            calls.clear()
            ui.resize(20, 5)
            narrow = grid.draw(ui, headers, cell)
            self.assertEqual(narrow.frozen, 1)
            self.assertEqual(narrow.rows, range(999996, 1000000))
            self.assertEqual(calls, [(r, c) for r in narrow.rows for c in (0, 3)])
            self.assertEqual(first.rows, range(4))
            self.assertIn("1000000", ui.snapshot())
            calls.clear()
            ui.resize(1, 1)
            tiny = grid.draw(ui, headers, cell)
            self.assertEqual(tiny.header.height, 0)
            self.assertEqual(tiny.frozen, 0)
            self.assertEqual(tiny.spans, (GridSpan(3, 0, 1, None),))
            self.assertEqual(calls, [(999999, 3)])
            calls.clear()
            hidden = grid.draw(ui, headers, cell, width=0)
            self.assertFalse(hidden.rows or hidden.spans or calls)

    def test_selection_sort_and_resize(self):
        with DataGrid(0xFFFFFFFF, [3, 4, 5]) as grid:
            grid.select(0xFFFFFFFE, 2)
            grid.select(0xFFFFFFFC, 1, extend=True)
            state = grid.state
            self.assertEqual(state.selection, (range(0xFFFFFFFC, 0xFFFFFFFF), range(1, 3)))
            self.assertEqual(grid.handle(KeyEvent("escape")).kind, "changed")
            self.assertEqual(grid.state.selection, (range(0xFFFFFFFC, 0xFFFFFFFD), range(1, 2)))
            grid.freeze(2)
            self.assertEqual(grid.state.frozen, 2)
            grid.set_width(1, 8)
            self.assertEqual(grid.handle(KeyEvent("right", alt=True)),
                             GridEffect("resized", column=1, width=9))
            self.assertEqual(grid.width(1), 9)
            intent = grid.handle(KeyEvent("char", "s"))
            self.assertEqual(intent, GridEffect("sort", column=1, order="ascending"))
            self.assertIsNone(grid.state.sort_column)
            grid.set_sort(intent.column, intent.order)
            self.assertEqual(grid.state.order, "ascending")
            self.assertEqual(grid.handle(KeyEvent("char", "s")).order, "descending")
            grid.set_sort()
            self.assertIsNone(grid.state.order)
            grid.set_rows(0)
            self.assertEqual(grid.state.selection, (range(0), range(0)))
            self.assertEqual(grid.handle(KeyEvent("enter")).kind, "ignored")
            grid.handle(KeyEvent("right"))
            self.assertEqual(grid.handle(KeyEvent("char", "s")).column, 2)
            with self.assertRaises(ValueError):
                grid.select(0, 0)
            with Tidal(20, 1) as ui:
                empty = grid.draw(ui, ["A", "B", "C"], lambda *_: self.fail("Empty body"))
                self.assertEqual((empty.header.height, empty.body.height), (1, 0))
                self.assertIn("C", ui.snapshot())

    def test_clip_styles_and_binary_labels(self):
        with Tidal(25, 4, mode="mono") as ui, DataGrid(1, [8, 8]) as grid:
            ui.fill(0, 0, 25, 4, ".")
            def draw(focused):
                return grid.draw(ui, ["City", "ID"], lambda r, c: ("海", b"A\0\xffB")[c],
                                 3, 2, 99, 99, alignments=("right", "left"),
                                 focused=focused, theme=Theme.HIGH_CONTRAST_LIGHT)

            frame = draw(True)
            self.assertEqual(frame.body, GridRect(3, 3, 22, 1))
            self.assertEqual(ui.cell_at(2, 3).text, ".")
            self.assertEqual(ui.cell_at(9, 3).text, "海")
            self.assertTrue(ui.cell_at(9, 3).attrs & Attr.REVERSE)
            self.assertIn("A\ufffd\ufffdB", ui.snapshot())
            self.assertTrue(ui.render())
            draw(True)
            self.assertEqual(ui.render(), b"")
            draw(False)
            self.assertTrue(ui.cell_at(9, 3).attrs & Attr.UNDERLINE)

    def test_streaming_rows_and_routed_drag(self):
        with DataGrid(3, [6, 6]) as grid, Tidal(24, 7) as ui, Focus(1) as focus:
            region = Region(1, 1, 1, 18, 4, capture=True)

            def draw():
                focus.sync(ui, [region])
                return grid.draw(ui, ["A", "B"], lambda r, c: str(r), *region.area)

            def send(kind, x, y):
                event = MouseEvent("left", kind, x, y)
                route = focus.route(event)
                effect = grid.handle(event) if route.target == region.id else None
                # A release clears capture but must reach the grid first.
                if grid.state.dragging and focus.captured != region.id:
                    grid.cancel_drag()
                return effect

            frame = draw()
            sep, top = frame.spans[0].separator, frame.header.y
            send("press", sep, top)
            grid.append_rows(4)
            send("move", sep + 2, top + region.height)
            self.assertEqual((grid.state.rows, grid.width(0)), (7, 8))
            self.assertTrue(grid.state.dragging)
            self.assertIsNone(focus.pressed)
            self.assertEqual(focus.captured, region.id)
            draw()
            self.assertEqual(focus.captured, region.id)
            effect = send("release", sep + 2, top + region.height)
            self.assertEqual(effect, GridEffect("resized", column=0, width=8))
            self.assertIsNone(focus.captured)
            self.assertFalse(grid.cancel_drag())
            self.assertEqual(grid.width(0), 8)

            sep = draw().spans[0].separator
            send("press", sep, top)
            send("move", sep - 2, top)
            self.assertEqual(grid.width(0), 6)
            focus.sync(ui, [])
            self.assertIsNone(focus.captured)
            self.assertTrue(grid.state.dragging)
            self.assertTrue(grid.cancel_drag())
            self.assertEqual(grid.width(0), 8)
            self.assertFalse(grid.state.dragging)
            self.assertIsNone(send("release", sep - 2, top))

    def test_append_keeps_visible_rows_and_selection(self):
        with DataGrid(2, [6]) as grid, Tidal(10, 6) as ui:
            grid.draw(ui, ["A"], lambda *_: "")
            grid.select(1, 0, extend=True)
            old = grid.state
            grid.append_rows(0)
            self.assertEqual(grid.state, old)
            grid.append_rows(1)
            self.assertEqual(grid.state, replace(old, rows=3))
            self.assertEqual(grid.handle(MouseEvent("left", "press", 1, 3)).kind, "ignored")
            self.assertEqual(grid.handle(KeyEvent("enter")).row, 1)
            grid.draw(ui, ["A"], lambda *_: "")
            grid.handle(MouseEvent("left", "press", 1, 3))
            self.assertEqual(grid.state.row, 2)
            grid.append_rows(0xffffffff - 3)
            for bad in (1, -1, 1 << 32, False):
                with self.assertRaises((TypeError, ValueError)):
                    grid.append_rows(bad)
            self.assertEqual(grid.state.rows, 0xffffffff)

    def test_custom_paint_mouse_and_stale_press(self):
        with DataGrid(40, [6, 6]) as grid, Tidal(22, 7) as ui:
            with grid.layout(ui, 3, 1, 16, 5) as frame:
                for y, r in enumerate(frame.rows, frame.body.y):
                    for span in frame.spans:
                        ui.text(span.x, y, f"{r}/{span.column}", max_width=span.width)
            self.assertIn("2/1", ui.snapshot())
            x, y = frame.spans[1].x, frame.body.y + 2
            press = MouseEvent("left", "press", x, y)
            grid.handle(KeyEvent("end"))
            grid.handle(press)  # Targets the visible row, even before the next repaint.
            grid.handle(MouseEvent("none", "release", x, y))
            self.assertEqual(grid.handle(KeyEvent("enter")), GridEffect("activate", 2, 1))
            sep, top = frame.spans[0].separator, frame.header.y
            grid.handle(MouseEvent("left", "press", sep, top))
            self.assertTrue(grid.state.dragging)
            grid.handle(MouseEvent("left", "move", sep + 2, top))
            self.assertEqual(grid.width(0), 8)
            grid.handle(FocusEvent(False))
            self.assertFalse(grid.state.dragging)
            self.assertEqual(grid.width(0), 6)
            grid.set_rows(40)
            self.assertEqual(grid.handle(press).kind, "ignored")
            self.assertEqual(grid.handle(KeyEvent("enter")).kind, "ignored")
            grid.draw(ui, ["A", "B"], lambda *_: "")
            self.assertEqual(grid.handle(KeyEvent("enter")).kind, "activate")

    def test_sort_and_click_in_one_terminal_burst(self):
        records = [("42", "York"), ("17", "Oslo")]
        chosen = []
        with DataGrid(len(records), [5, 8]) as grid:
            def draw(ui):
                grid.draw(ui, ["ID", "City"], lambda r, c: records[r][c])

            def update(event):
                effect = grid.handle(event)
                if effect.kind == "sort":
                    records.sort(key=lambda r: r[effect.column], reverse=effect.order == "descending")
                    grid.set_rows(len(records))
                    grid.set_sort(effect.column, effect.order)
                elif effect.kind == "activate":
                    chosen.append(records[effect.row][0])
                return Action.REDRAW

            with TestScreen(14, 3, draw, update) as screen:
                click_header = b"\x1b[<0;7;1M\x1b[<0;7;1m"
                click_row = b"\x1b[<0;7;2M\x1b[<0;7;2m"
                screen.feed(click_header + click_row + b"\r")
                self.assertFalse(chosen)
                self.assertIn("↑", screen.snapshot())
                self.assertIn("Oslo", screen.snapshot().splitlines()[1])
                screen.feed(click_row + b"\r")
                self.assertEqual(chosen, ["17"])

    def test_failed_or_reentrant_paint_never_commits(self):
        headers = ["Row"]
        with DataGrid(4, [8]) as grid, Tidal(10, 4) as ui:
            grid.draw(ui, headers, lambda *_: "old")
            before = ui.snapshot()
            def broken(r, c):
                if r == 1:
                    raise LookupError("unavailable")
                return "new"

            with self.assertRaisesRegex(LookupError, "unavailable"):
                grid.draw(ui, headers, broken)
            self.assertIsNone(grid.cursor_bounds)
            self.assertEqual(grid.handle(KeyEvent("enter")).kind, "ignored")
            self.assertEqual(ui.snapshot(), before)
            press = MouseEvent("left", "press", 1, 2)
            self.assertEqual(grid.handle(press).kind, "ignored")
            for mutate in (grid.close, lambda: grid.set_rows(3), grid.cancel_drag,
                           lambda: grid.append_rows(1), lambda: grid.draw(ui, headers, broken)):
                with self.assertRaisesRegex(RuntimeError, "during drawing"):
                    grid.draw(ui, headers, lambda *_: mutate())
            with self.assertRaisesRegex(ValueError, "abort"):
                with grid.layout(ui):
                    self.assertEqual(grid.state.rows, 4)
                    raise ValueError("abort")
            self.assertEqual(grid.handle(press).kind, "ignored")
            with self.assertRaisesRegex(RuntimeError, "Surface changed"):
                with grid.layout(ui):
                    ui.resize(8, 2)
            with self.assertRaisesRegex(RuntimeError, "Surface changed"):
                with grid.layout(ui):
                    ui.resize(10, 4)
                    ui.resize(8, 2)
            self.assertEqual(grid.handle(press).kind, "ignored")
            grid.draw(ui, headers, lambda *_: "retry")
            self.assertIn("retry", ui.snapshot())
            with self.assertRaisesRegex(RuntimeError, "closed"):
                grid.draw(ui, headers, lambda *_: ui.close() or "closed")

    def test_grid_bounds_and_lifetime(self):
        for widths in ([], [0], [8193], [1] * 257, [True]):
            with self.assertRaises((ValueError, TypeError)):
                DataGrid(8, widths)
        with DataGrid(1, [1]) as grid, Tidal(4, 2) as ui, ThreadPoolExecutor(1) as pool:
            for fn in (lambda: grid.set_rows(1 << 32), lambda: grid.select(-1, 0),
                       lambda: grid.set_sort(0, "up"), lambda: grid.set_width(0, 0),
                       lambda: grid.width(1), lambda: grid.freeze(2),
                       lambda: grid.draw(ui, [], str), lambda: grid.draw(ui, ["a"], str, alignments=["bad"]),
                       lambda: grid.draw(ui, ["a"], lambda *_: 1),
                       lambda: grid.draw(ui, ["a"], lambda *_: b"x" * (16 << 20)),
                       lambda: copy.copy(grid)):
                with self.assertRaises((ValueError, TypeError)):
                    fn()
            with self.assertRaisesRegex(RuntimeError, "creating thread"):
                pool.submit(grid.select, 0, 0).result()
            with self.assertRaisesRegex(RuntimeError, "creating thread"):
                pool.submit(lambda: grid.cursor_bounds).result()
        grid.close()
        with self.assertRaisesRegex(RuntimeError, "closed"):
            _ = grid.cursor_bounds
        with self.assertRaisesRegex(RuntimeError, "closed"):
            grid.width(0)
