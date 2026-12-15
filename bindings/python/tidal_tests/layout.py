"""Layout, overlays, form rows and controls."""
import copy
import unittest
from concurrent.futures import ThreadPoolExecutor
from dataclasses import replace
from unittest.mock import patch

from tidal import (
    Action, Arrangement, Attr, Cell, FlowLayout, Focus, FocusEvent, FormLayout, GridRect, Hint, HintLayout,
    DesignSystem, PartPatch, RowLayout, StatusFact, StatusSlot, Workspace,
    GuidePosition, HintBarOptions, HintGuideLayout, HintSpan, KeyEvent, MouseEvent, MousePixel, PasteEvent,
    Shortcut, Shortcuts,
    Picker, Popup, Region, Slider, SliderResult, Split, SplitLayout, Style, TestScreen, TextArea, Theme, Tidal, Tiles, TrackSpec,
    arrange, flow, measure_form_row, measure_hint_bar, measure_hint_guide, measure_hints, place_popup,
)


class TestArrange(unittest.TestCase):
    def test_resize_keeps_order_and_removes_unused_gaps(self):
        tracks = [TrackSpec(min=12, max=16, priority=1), TrackSpec(min=24),
                  TrackSpec(min=10, max=10, priority=2)]

        def layout(width):
            return arrange((2, 3, width, 8), "columns", 2, iter(tracks))

        hidden = GridRect(0, 0, 0, 0)
        wide = layout(66)
        self.assertEqual(wide, Arrangement((GridRect(2, 3, 16, 8), GridRect(20, 3, 36, 8),
                                            GridRect(58, 3, 10, 8)), True, 3, 2, 0))
        self.assertEqual(layout(35), Arrangement((hidden, GridRect(2, 3, 24, 8), GridRect(27, 3, 10, 8)),
                                                  True, 2, 1, 0))
        self.assertEqual(layout(33), Arrangement((hidden, GridRect(2, 3, 33, 8), hidden), True, 1, 0, 0))
        self.assertEqual(layout(23), Arrangement((hidden,) * 3, False, 0, 0, 23))
        with self.assertRaises(AttributeError):
            wide.rects[0].width = 1

    def test_rows_weights_caps_and_priorities(self):
        area = [5, 10, 7, 8]
        rows = arrange(area, "rows", 0, [TrackSpec(min=0, weight=0), TrackSpec(weight=2)])
        self.assertEqual(rows.rects, (GridRect(5, 10, 7, 3), GridRect(5, 13, 7, 5)))
        small = TrackSpec(min=3, max=3, priority=1)
        rows = arrange(area, "rows", 1, [TrackSpec(min=9, priority=255), small, small, small])
        self.assertEqual([r.height for r in rows.rects], [0, 3, 3, 0])
        self.assertEqual((rows.shown, rows.gap, rows.spare), (2, 1, 1))
        for bounds in ((1, 0, 0, 8), (1, 0, 2, 2), (0, 0, 1, 0)):
            result = arrange(bounds, "rows", 0, [small])
            self.assertEqual(result, Arrangement((GridRect(0, 0, 0, 0),), False, 0, 0, bounds[3]))

    def test_limits_and_validation(self):
        tracks = [TrackSpec(weight=65535, priority=255)] * 64
        result = arrange((0, 8191, 8192, 1), "columns", 8192, tracks)
        self.assertEqual((result.shown, len(result.rects)), (64, 64))
        args = dict(bounds=(0, 0, 10, 1), axis="columns", gap=0, tracks=[TrackSpec()])
        for bad in (dict(bounds=(1, 0, 8192, 1)), dict(axis="x"), dict(gap=8193),
                    dict(tracks=[]), dict(tracks=tracks + [TrackSpec()])):
            with self.assertRaises(ValueError):
                arrange(**{**args, **bad})
        for invalid in (TrackSpec(min=-1), TrackSpec(max=8193), TrackSpec(min=3, max=2),
                        TrackSpec(weight=65536), TrackSpec(priority=256)):
            with self.assertRaises(ValueError):
                arrange(**{**args, "tracks": [invalid]})
        for bad in (dict(bounds=(0, 1, 2)), dict(gap=False), dict(tracks=[{}]),
                    dict(tracks=[TrackSpec(priority=True)]), dict(tracks=[TrackSpec(weight=1.5)])):
            with self.assertRaises(TypeError):
                arrange(**{**args, **bad})


class TestFlow(unittest.TestCase):
    def test_buttons_reflow_and_shrink_row_gap_before_clipping(self):
        sizes = [(6, 1), (5, 1), (6, 1), (10, 1)]

        def layout(width, height):
            return flow((2, 3, width, height), iter(sizes), row_gap=2, align="center")

        hidden = GridRect(0, 0, 0, 0)
        first = (GridRect(4, 3, 6, 1), GridRect(11, 3, 5, 1))
        self.assertEqual(layout(30, 5), FlowLayout((
            GridRect(2, 3, 6, 1), GridRect(9, 3, 5, 1),
            GridRect(15, 3, 6, 1), GridRect(22, 3, 10, 1)), 1, 1, 4, 0))
        self.assertEqual(layout(17, 3), FlowLayout(first + (
            GridRect(2, 5, 6, 1), GridRect(9, 5, 10, 1)), 3, 2, 4, 1))
        self.assertEqual(layout(17, 1), FlowLayout(first + (hidden, hidden), 1, 1, 2, 0))

    def test_zero_sizes_and_partially_visible_items_keep_input_positions(self):
        sizes = [[0, 1], [3, 2], [2, 0], [4, 1], [15, 3], [1, 1]]
        hidden = GridRect(0, 0, 0, 0)
        first = (hidden, GridRect(7, 2, 3, 2), hidden, GridRect(11, 2, 4, 1))
        clipped = flow([5, 2, 10, 4], sizes, row_gap=2, align="right")
        self.assertEqual(clipped, FlowLayout(first + (GridRect(5, 4, 10, 2), hidden), 4, 2, 3, 0))
        full = flow((5, 2, 10, 10), sizes, row_gap=2, align="right")
        self.assertEqual(full, FlowLayout(first + (
            GridRect(5, 6, 10, 3), GridRect(14, 11, 1, 1)), 10, 3, 4, 2))
        for bounds in ((5, 2, 0, 1), (5, 2, 1, 0)):
            self.assertEqual(flow(bounds, sizes), FlowLayout((hidden,) * 6, 0, 0, 0, 0))
        self.assertEqual(flow((0, 0, 10, 1), [(0, 1), (1, 0)]), FlowLayout((hidden,) * 2, 0, 0, 0, 0))

    def test_defaults_and_limits(self):
        result = flow(GridRect(1, 2, 8, 2), [(1, 1), (3, 1), (4, 1)])
        self.assertEqual(result, FlowLayout((
            GridRect(1, 2, 1, 1), GridRect(3, 2, 3, 1), GridRect(1, 3, 4, 1)), 2, 2, 3, 0))
        result = flow((0, 8191, 8192, 1), [(8192, 8192)] * 64, gap=8192, row_gap=8192)
        self.assertEqual(result.rects[0], GridRect(0, 8191, 8192, 1))
        self.assertEqual((result.shown, len(result.rects)), (1, 64))
        with self.assertRaises(AttributeError):
            result.rects[0].width = 1

    def test_validation(self):
        args = dict(bounds=(0, 0, 10, 1), items=[(1, 1)])
        for bad in (dict(bounds=(1, 0, 8192, 1)), dict(bounds=(0, 8192, 1, 1)), dict(align="end"),
                    dict(gap=-1), dict(row_gap=8193), dict(items=[]), dict(items=[(1, 1)] * 65),
                    dict(items=[(-1, 1)]), dict(items=[(1, 8193)])):
            with self.assertRaises(ValueError):
                flow(**{**args, **bad})
        for bad in (dict(bounds=(0, 0, 1)), dict(gap=False), dict(row_gap=0.5), dict(items=""),
                    dict(items=[{}]), dict(items=[(1,)]), dict(items=[(1, 2, 3)]),
                    dict(items=[(True, 1)]), dict(items=[(1, 1.0)])):
            with self.assertRaises(TypeError):
                flow(**{**args, **bad})


class TestSplit(unittest.TestCase):
    def test_drag_rollback_and_narrow_restore(self):
        split = Split()

        def layout(width=41):
            return split.layout((5, 2, width, 10), min_first=8, min_second=12,
                                initial_percent=40, narrow="second")

        self.assertFalse(split.handle(KeyEvent("right"), focused=True))
        start = layout()
        self.assertEqual(start, SplitLayout((5, 2, 16, 10), (21, 2, 1, 10), (22, 2, 24, 10)))
        self.assertFalse(split.handle(KeyEvent("right")))
        self.assertTrue(split.handle(KeyEvent("right", shift=True), focused=True))
        self.assertEqual(split.position, 5250)
        self.assertEqual(layout().first, (5, 2, 21, 10))
        self.assertTrue(split.handle(MouseEvent("left", "press", 26, 5)))
        self.assertTrue(split.handle(MouseEvent("left", "move", 100, 5)))
        self.assertTrue(split.dragging)
        self.assertEqual(layout().first[2], 28)
        self.assertEqual(split.position, 7000)
        self.assertTrue(split.handle(KeyEvent("escape")))
        self.assertFalse(split.dragging)
        self.assertEqual(split.position, 5250)
        small = layout(20)
        self.assertEqual(small.second, (5, 2, 20, 10))
        self.assertFalse(small.first[2] or small.divider[2])
        self.assertEqual(layout().first[2], 21)
        self.assertTrue(split.handle(KeyEvent("enter"), focused=True))
        self.assertEqual(split.position, 0)
        self.assertEqual(layout(), start)

    def test_rows_limits_persistence_and_reset(self):
        split = Split(3000)
        area = (2, 3, 4, 11)
        self.assertEqual(split.layout(area, axis="rows").divider, (2, 6, 4, 1))
        for key in (KeyEvent("left"), KeyEvent("down", alt=True), KeyEvent("up", ctrl=True)):
            self.assertFalse(split.handle(key, focused=True))
        for code, height in (("down", 4), ("home", 1), ("end", 9), ("up", 8)):
            self.assertTrue(split.handle(KeyEvent(code), focused=True))
            self.assertEqual(split.layout(area, axis="rows").first[3], height)
        self.assertTrue(split.handle(MouseEvent("left", "press", 3, 11)))
        self.assertTrue(split.handle(MouseEvent("left", "move", 3, 7)))
        self.assertTrue(split.handle(MouseEvent("left", "release", 3, 7)))
        self.assertFalse(split.dragging)
        self.assertEqual(split.position, 4000)
        other = Split(split.position)
        self.assertEqual(split.layout(area, axis="rows").divider, (2, 7, 4, 1))
        self.assertTrue(split.handle(MouseEvent("middle", "press", 3, 7)))
        self.assertEqual(split.position, 0)
        self.assertEqual(other.layout(area, axis="rows").first[3], 4)
        other.position = 0
        self.assertFalse(other.handle(KeyEvent("up"), focused=True))
        self.assertEqual(other.layout(area, axis="rows").first[3], 5)

    def test_drag_cancellation_and_hidden_area(self):
        split = Split(5000)
        area = (0, 0, 11, 3)
        for cancel in (FocusEvent(False), PasteEvent(b"x"), "resize", "options", "reset"):
            split.layout(area)
            split.handle(MouseEvent("left", "press", 5, 1))
            split.handle(MouseEvent("left", "move", 8, 1))
            self.assertTrue(split.dragging)
            self.assertEqual(split.position, 8000)
            if cancel == "resize":
                split.layout((8192, 8192, 0, 0))
                self.assertFalse(split.handle(KeyEvent("home"), focused=True))
            elif cancel == "options":
                split.layout(area, min_first=2)
            elif cancel == "reset":
                split.position = 5000
            else:
                self.assertFalse(split.handle(cancel))
            self.assertFalse(split.dragging)
            self.assertEqual(split.position, 5000)

    def test_validation_preserves_state(self):
        split = Split(9999)
        area = (8181, 8191, 11, 1)
        self.assertEqual(split.layout(area).first[2], 9)
        for value in (-1, True, 10000, 1 << 32):
            with self.assertRaisesRegex((ValueError, TypeError), "position"):
                split.position = value
        for options in (dict(min_first=0), dict(min_second=8193), dict(initial_percent=True),
                        dict(initial_percent=100), dict(axis="x"), dict(narrow="both")):
            with self.assertRaisesRegex((ValueError, TypeError), next(iter(options))):
                split.layout(area, **options)
        for bad in (None, (1,), (0, 0, 1 << 32, 1), (-1, 0, 1, 1), (8182, 0, 11, 1),
                    (0, 8192, 1, 1), (0, 0, True, 1)):
            with self.assertRaisesRegex((TypeError, ValueError), "area"):
                split.layout(bad)
        with self.assertRaises(TypeError):
            split.handle(KeyEvent("home"), focused=1)
        with self.assertRaises(AttributeError):
            split.dragging = True
        with self.assertRaises(TypeError):
            copy.copy(split)
        with ThreadPoolExecutor(1) as pool:
            with self.assertRaises(RuntimeError):
                pool.submit(split.layout, area).result()
        self.assertEqual(split.position, 9999)
        self.assertTrue(split.handle(KeyEvent("home"), focused=True))
        self.assertEqual(split.layout(area).first[2], 1)

    def test_headless_drag_with_native_widgets(self):
        split = Split()
        with Picker(["Build", "Test"]) as jobs, TextArea("Build passed") as log:
            def draw(ui):
                ui.clear()
                panes = split.layout((0, 0, ui.width, ui.height), min_first=8,
                                     min_second=12, initial_percent=40, narrow="second")
                jobs.draw(ui, *panes.first, focused=False)
                ui.fill(*panes.divider, "│")
                log.draw(ui, *panes.second, focused=False)

            def update(event):
                if split.handle(event, focused=True):
                    return Action.REDRAW

            with TestScreen(41, 4, draw, update) as screen:
                self.assertIn("│Build passed", screen.snapshot())
                screen.feed(b"\x1b[<0;17;2M\x1b[<32;22;2M\x1b[<0;22;2m")
                self.assertFalse(split.dragging)
                self.assertEqual(split.position, 5250)
                self.assertEqual(screen.snapshot().index("│"), 21)
                screen.resize(20, 4)
                self.assertNotIn("│", screen.snapshot())
                self.assertTrue(screen.snapshot().startswith("Build passed"))
                screen.resize(41, 4)
                self.assertEqual(screen.snapshot().index("│"), 21)
                screen.feed(b"\r")
                self.assertEqual(screen.snapshot().index("│"), 16)


class TestTiles(unittest.TestCase):
    def test_uneven_cards_absolute_hit_and_lifetime(self):
        with Tidal(18, 7) as ui:
            area = ui.view(2, 1, 20, 10).bounds
            page = ui.tiles(area, 11, min_width=4, min_height=2, gap_x=1, gap_y=1, first=1, reveal=10)
        self.assertEqual(page.area, GridRect(2, 1, 16, 6))
        self.assertEqual((page.first, page.end, page.columns, page.rows), (6, 11, 3, 2))
        self.assertEqual((page.gap_x, page.gap_y, page.count), (1, 1, 11))
        self.assertEqual(page.rect(6), GridRect(2, 1, 4, 2))
        self.assertEqual(page.rect(10), GridRect(7, 4, 5, 3))
        self.assertIsNone(page.rect(5))
        self.assertIsNone(page.rect(11))
        for i in range(page.first, page.end):
            x, y, w, h = page.rect(i)
            self.assertEqual(page.hit(x, y), i)
            self.assertEqual(page.hit(x + w - 1, y + h - 1), i)
        for miss in ((1, 1), (6, 1), (2, 3), (13, 4), (18, 5)):
            self.assertIsNone(page.hit(*miss))
        with self.assertRaises(AttributeError):
            page.first = 0
        with self.assertRaises(RuntimeError):
            ui.tiles(area, 2, min_width=4, min_height=2)

    def test_navigation_and_reflow(self):
        page = Tiles((0, 0, 12, 4), 11, min_width=1, min_height=1, max_columns=3, max_rows=2, first=5)
        self.assertEqual((page.first, page.end), (3, 9))
        for start, key, target in ((1, "left", 0), (2, "right", None), (3, "left", None),
                                   (1, "page_down", 7), (5, "page_up", 2), (8, "down", 10),
                                   (8, "page_down", 10), (4, "end", 10), (8, "home", 0),
                                   (10, "down", None), (11, "up", None), (0, "tab", None)):
            self.assertEqual(page.step(start, key), target, (start, key))
        resized = Tiles((0, 0, 8, 2), 11, min_width=4, min_height=1,
                        first=page.first, reveal=page.step(8, "down"))
        self.assertEqual((resized.first, resized.end), (8, 11))
        self.assertEqual(resized.rect(10), GridRect(0, 1, 4, 1))

    def test_capacity_empty_and_large_counts(self):
        for count in (0, 1):
            page = Tiles([0, 0, 12, 6], count, min_width=4, min_height=3)
            self.assertEqual((page.columns, page.rows, page.first, page.end), (3, 2, 0, count))
            self.assertEqual(page.hit(0, 0), 0 if count else None)
            self.assertIsNone(page.hit(5, 2))
        for width, height in ((0, 2), (2, 0)):
            page = Tiles((0, 0, width, height), 10, min_width=1, min_height=1, reveal=9)
            self.assertEqual((page.columns, page.rows, page.first, page.end), (0, 0, 0, 0))
            self.assertIsNone(page.step(0, "end"))
        limit = 2**32 - 1
        page = Tiles((8191, 8191, 1, 1), limit, min_width=10, min_height=6, first=limit)
        self.assertEqual((page.first, page.end), (limit - 1, limit))
        self.assertEqual(page.hit(8191, 8191), limit - 1)
        self.assertEqual(page.step(0, "end"), limit - 1)
        self.assertEqual(page.rect(limit - 1), page.area)

    def test_validation(self):
        args = dict(area=(1, 0, 8, 4), count=8, min_width=2, min_height=2)
        for bad in (dict(area=(1, 0, 8192, 1)), dict(min_width=0), dict(min_height=-1),
                    dict(max_columns=8193), dict(gap_x=-1), dict(count=2**32), dict(first=-1),
                    dict(reveal=2**32 - 1)):
            with self.assertRaises(ValueError):
                Tiles(**{**args, **bad})
        with self.assertRaises(TypeError):
            Tiles(**args, gap_y=False)
        page = Tiles(**args)
        with self.assertRaises(TypeError):
            page.hit(True, 0)
        with self.assertRaises(ValueError):
            page.rect(-1)
        with self.assertRaises(ValueError):
            page.step(0, "diagonal")


class TestPopup(unittest.TestCase):
    def test_clipping_and_candidates(self):
        bounds = (2, 3, 22, 10)
        anchor = GridRect(20, 11, 3, 1)
        self.assertEqual(place_popup(bounds, anchor, 9, 4), Popup(GridRect(15, 7, 9, 4), "above"))
        self.assertIsNone(place_popup(bounds, anchor, 9, 4, policy="fixed", gap=1))
        self.assertEqual(place_popup(bounds, (3, 6, 3, 3), 9, 5, gap=1, align="center", policy="around"),
                         Popup(GridRect(7, 5, 9, 5), "right"))
        self.assertEqual(place_popup(bounds, (0, 0, 6, 5), 2, 1, align="end"),
                         Popup(GridRect(4, 5, 2, 1), "below"))
        self.assertEqual(place_popup(bounds, anchor, 40, 20, side="right", gap=1),
                         Popup(GridRect(2, 3, 17, 10), "left"))
        self.assertIsNone(place_popup(bounds, (0, 0, 2, 3), 1, 1))
        self.assertIsNone(place_popup(bounds, anchor, 0, 1))
        self.assertIsNone(place_popup(bounds, bounds, 1, 1, policy="around"))

    def test_limits(self):
        area = (0, 0, 2, 1)
        for bad in ((8192, 0, 1, 0), (0, 2, 1, 8191), (-1, 0, 1, 1), (0, 0, 1, True), (1,)):
            with self.assertRaises((TypeError, ValueError)):
                place_popup(area, bad, 1, 1)
            with self.assertRaises((TypeError, ValueError)):
                place_popup(bad, area, 1, 1)
        for bad in (dict(width=-1), dict(height=8193), dict(width=1.0), dict(gap=2**32),
                    dict(gap=True), dict(side="bottom"), dict(align="middle"), dict(policy=0)):
            with self.assertRaisesRegex((TypeError, ValueError), next(iter(bad))):
                place_popup(area, area, **{"width": 2, "height": 1, **bad})

    def test_tooltip_tracks_current_frame(self):
        pointer = None
        hint = "F5 to refresh"
        with Focus() as focus:
            def update(event):
                nonlocal pointer
                if isinstance(event, MouseEvent):
                    pointer = (event.x, event.y)
                    return Action.REDRAW

            def draw(ui):
                ui.clear()
                help_key = Region(1, max(0, ui.width - 3), ui.height - 1, 3, 1)
                focus.sync(ui, [help_key])
                ui.text(help_key.x, help_key.y, "[?]")
                if pointer and focus.hit(*pointer) == help_key.id:
                    width = ui.measure(hint)
                    tip = place_popup((0, 0, ui.width, ui.height), help_key.area, width, 1)
                    if tip and tip.area.width == width:
                        ui.wrapped_text(*tip.area, hint, attrs=Attr.REVERSE)

            with TestScreen(16, 2, draw, update) as screen:
                screen.send(MouseEvent("none", "move", 14, 1))
                screen.assert_snapshot("   F5 to refresh\n             [?]")
                self.assertEqual(screen.cell_at(3, 0).attrs, Attr.REVERSE)
                screen.resize(20, 2)
                self.assertNotIn(hint, screen.snapshot())
                screen.send(MouseEvent("none", "move", 17, 1))
                self.assertIn(hint, screen.snapshot())
                screen.resize(20, 1)
                screen.send(MouseEvent("none", "move", 17, 0))
                screen.assert_snapshot("                 [?]")
                screen.resize(6, 2)
                screen.send(MouseEvent("none", "move", 4, 1))
                screen.assert_snapshot("      \n   [?]")


class TestFormRow(unittest.TestCase):
    def test_nested_layout_matches_measurement(self):
        options = dict(message="検証中", status="pending", min_input=8)
        stacked = FormLayout((2, 0, 4, 1), (0, 1, 14, 1), (8, 0, 6, 1), (0, 0, 1, 1),
                             3, True, False, False)
        inline = FormLayout((0, 0, 4, 1), (7, 0, 8, 1), (7, 1, 8, 1), (5, 0, 1, 1),
                            2, False, False, False)
        with Tidal(18, 4) as ui:
            for width, layout, cursor in ((14, stacked, (6, 2)), (15, inline, (10, 1))):
                ui.fill(0, 0, 18, 4, ".")
                ui.set_text_cursor(*cursor)
                view = ui.view(1, 1, width + 1, 2)
                actual = view.form_row(1, 0, 50, 5, "名前", **options)
                self.assertEqual(actual, layout)
                self.assertEqual(measure_form_row("名前".encode(), width, 2, **options), layout)
                self.assertEqual(measure_form_row("名前", width, 0, **options).height, layout.height)
                self.assertEqual(ui.text_cursor, cursor)
                self.assertEqual(ui.cell_at(*cursor).text, ".")
                expected = (["..~ 名前  検証中..", "." * 18] if layout.stacked else
                            ["..名前 ~ .........", "..       検証中  ."])
                self.assertEqual(ui.snapshot().splitlines(), ["." * 18, *expected, "." * 18])
            ui.resize(4, 2)
            with self.assertRaises(RuntimeError):
                view.form_row(0, 0, 4, 1, "old")

    def test_alignment_and_reserved_message(self):
        theme = Theme.HIGH_CONTRAST_LIGHT
        with Tidal(24, 2, mode="mono") as ui:
            fixed = dict(label_width=6, reserve_message=True, theme=theme)
            for status, mark in (("invalid", "!"), ("valid", "+"), ("pending", "~"), ("normal", "")):
                row = ui.form_row(0, 0, 24, 2, "ID", message="Check" if mark else "", status=status, **fixed)
                self.assertEqual(row.height, 2)
                self.assertEqual(row.input, (9, 0, 15, 1))
                self.assertEqual(row.message, (9, 1, 15, 1))
                self.assertEqual(ui.cell_at(7, 0).text, mark or " ")
                if mark:
                    self.assertEqual(row.marker, (7, 0, 1, 1))
                    self.assertEqual(ui.cell_at(7, 0).fg, theme.accent)
                    self.assertEqual(bool(ui.cell_at(7, 0).attrs & Attr.REVERSE), status == "invalid")
                else:
                    self.assertEqual(row.marker, (0, 0, 0, 0))
                    self.assertNotIn("Check", ui.snapshot())
            self.assertEqual(ui.form_row(0, 0, 24, 2, "Name", **fixed).input, row.input)
            self.assertTrue(measure_form_row("Name", 18, 2).stacked)
            self.assertFalse(measure_form_row("Name", 19, 2).stacked)

    def test_small_and_invalid_rows(self):
        with Tidal(8, 2) as ui:
            row = ui.form_row(0, 0, 2, 1, "ID", message="Error", status="invalid")
            self.assertEqual(row.input, (0, 0, 2, 1))
            self.assertTrue(row.label_clipped and row.message_clipped)
            self.assertEqual(row.marker[2], 0)
            self.assertEqual(measure_form_row("x", 0, 2).height, 0)
            ui.text(0, 0, "original")
            ui.render()
            for options in (dict(status="ok"), dict(status=1), dict(reserve_message=1), dict(min_input=True),
                            dict(label_width=-1), dict(min_input=2**32), dict(message=b"\xff"),
                            dict(message="x" * (1 << 20))):
                with self.assertRaises((ValueError, TypeError)):
                    ui.form_row(0, 0, 8, 2, "a", **options)
            self.assertEqual(ui.render(), b"")
            with self.assertRaises(ValueError):
                measure_form_row(b"\xff", 10, 2)
            with self.assertRaises(ValueError):
                measure_form_row("x", 8193, 1)
            with self.assertRaises(ValueError):
                measure_form_row("x", 1, 8193)


class TestHints(unittest.TestCase):
    hints = [Hint("F1", "Help", ""), Hint("海", "Open", "", 10), Hint("q", "Quit")]

    def test_priority_and_compact_fallback(self):
        hidden = HintSpan(0, 0, False)
        self.assertEqual(measure_hints(self.hints, 2),
                         HintLayout(1, 2, (hidden, HintSpan(0, 2, True), hidden)))
        self.assertEqual(measure_hints(self.hints, 1).shown, 0)
        self.assertEqual(measure_hints([Hint("q", "Quit")], 1).shown, 0)
        self.assertEqual(measure_hints([Hint("q", "Quit", "")], 1).shown, 1)
        self.assertEqual(measure_hints([Hint("a"), Hint("b")], 1).hit(0), 0)
        self.assertEqual(measure_hints([Hint("a"), Hint("b")], 10, gap=0).width, 3)
        self.assertEqual(measure_hints([Hint("a"), Hint("b")], 10, gap=0xFFFFFFFF).width, 10)
        for width in range(26):
            for align in ("left", "center", "right"):
                with Tidal(26, 1) as ui:
                    expected = measure_hints(self.hints, width, align=align)
                    self.assertEqual(ui.hints(0, 0, width, iter(self.hints), align=align), expected)

    def test_pressed_style_retains_local_hit_ranges(self):
        with Tidal(16, 3) as ui:
            ui.fill(0, 0, 16, 3, ".")
            pane = ui.view(2, 1, 12, 2)
            geom = pane.hints(1, 0, 24, self.hints, theme=Theme.DUSK)
            self.assertEqual(geom, HintLayout(2, 11, (HintSpan(0, 2, True),
                                                      HintSpan(4, 7, False), HintSpan(0, 0, False))))
            self.assertEqual(ui.snapshot().splitlines(), ["." * 16, "...F1  海 Open..", "." * 16])
            self.assertEqual(ui.cell_at(7, 1).fg, Theme.DUSK.fg)
            self.assertEqual(ui.cell_at(10, 1).fg, Theme.DUSK.muted)
            self.assertEqual(pane.hints(1, 0, 24, self.hints, pressed=1, key_fg=1, key_bg=2,
                                        key_attrs=Attr.DIM, label_fg=3, label_bg=4, label_attrs=0), geom)
            held = Attr.REVERSE | Attr.UNDERLINE
            self.assertEqual(ui.cell_at(7, 1), Cell("海", 2, 1, 2, held | Attr.DIM))
            self.assertEqual(ui.cell_at(10, 1), Cell("O", 1, 3, 4, held))
            self.assertEqual(ui.hints(0, 3, 10, self.hints).shown, 0)
            self.assertEqual(pane.hints(1, 0, 11, []), HintLayout(0, 0, ()))
            self.assertEqual(ui.snapshot().splitlines()[1], "..." + " " * 11 + "..")
        self.assertEqual([geom.hit(i) for i in (-1, 0, 1, 2, 3, 4, 5, 10, 11)],
                         [None, 0, 0, None, None, 1, 1, 1, None])
        with self.assertRaises(TypeError):
            geom.hit(False)

    def test_unicode_and_borrowed_text(self):
        with Tidal(7, 1) as ui:
            hints = [Hint("👩‍💻", "日本語", "e\u0301")]
            geom = ui.hints(0, 0, 7, hints, align="right")
            self.assertEqual(geom.spans, (HintSpan(3, 4, True),))
            self.assertEqual(ui.snapshot(), "   👩‍💻 e\u0301")
            self.assertIsNone(geom.hit(2))
            self.assertEqual(geom.hit(4), 0)
            self.assertEqual(measure_hints([Hint("a")] * 64, 8192).shown, 64)

            def resize():
                yield Hint("q", "Quit")
                ui.resize(8, 2)

            with self.assertRaises(RuntimeError):
                ui.view(0, 0, 7, 1).hints(0, 0, 7, resize())

    def test_invalid_hints_never_replace_the_row(self):
        with Tidal(8, 1) as ui:
            ui.text(0, 0, "original")
            for items in ([Hint("a")] * 65, ["q"], [Hint("F1", compact=False)], [Hint("q", b"Quit")],
                          [Hint("q", priority=True)], [Hint("q", priority=256)], [Hint("q", priority=-1)],
                          [Hint("q", "x" * (1 << 20))], [Hint("\ud800")]):
                with self.assertRaises((TypeError, ValueError)):
                    ui.hints(0, 0, 8, items)
            for options in (dict(pressed=True), dict(pressed=3), dict(pressed=-1), dict(gap=True),
                            dict(gap=-1), dict(align="end"), dict(label_fg=-1), dict(key_bg=1 << 24),
                            dict(key_attrs=64), dict(label_attrs=False)):
                with self.assertRaises((TypeError, ValueError)):
                    ui.hints(0, 0, 8, self.hints, **options)
            self.assertEqual(ui.snapshot(), "original")
            with self.assertRaises(ValueError):
                measure_hints([], 8193)
            with self.assertRaises(TypeError):
                measure_hints([], True)


class TestHintBar(unittest.TestCase):
    items = [Hint("F1", "Help", ""), Hint("👩‍💻", "日本語", "é", 10), Hint("q", "Quit")]

    def test_scoped_shortcuts_preserve_exact_case_and_modifiers(self):
        save = KeyEvent("char", "s", ctrl=True)
        entries = [
            Shortcut("save", save, "Save", compact="", priority=10),
            Shortcut("stage", KeyEvent("char", "Y"), "Stage", pointer=False),
            Shortcut(caption="↑↓", label="Move"),
            Shortcut("open", KeyEvent("enter"), "Open", caption="改行", disabled=True),
        ]
        scope = Shortcuts(iter(entries))
        entries.clear()
        self.assertEqual(scope.hints, (Hint("Ctrl+s", "Save", "", 10), Hint("Y", "Stage"),
                                       Hint("↑↓", "Move"), Hint("改行", "Open")))
        self.assertEqual(scope.disabled, (3,))
        self.assertEqual(scope.match_unhandled(save), "save")
        alternate = Shortcuts([Shortcut("save", save), Shortcut("save", KeyEvent("f2"))])
        self.assertEqual(alternate.match_unhandled(KeyEvent("f2")), "save")
        self.assertEqual(scope.match_unhandled(KeyEvent("char", "Y")), "stage")
        for event in (KeyEvent("char", "y"), KeyEvent("char", "S", ctrl=True), KeyEvent("char", "s"),
                      KeyEvent("char", "Y", shift=True), KeyEvent("char", "Y", alt=True),
                      KeyEvent("char", "Y", ctrl=True), KeyEvent("enter"), KeyEvent("up"),
                      PasteEvent(b"Y"), FocusEvent(False), MouseEvent("left", "press", 0, 0)):
            self.assertIsNone(scope.match_unhandled(event))
        self.assertEqual(scope.action_at(0), "save")
        for index in (None, False, -1, 1, 2, 3, 4, 0.0, "0"):
            self.assertIsNone(scope.action_at(index))
        with self.assertRaises(AttributeError):
            scope.disabled = ()

    def test_shortcut_layout_keeps_hidden_keys_and_suppresses_disabled_clicks(self):
        items = [Shortcut("save", KeyEvent("enter"), "Save", priority=10),
                 Shortcut("edit", KeyEvent("f2"), "Edit", disabled=True),
                 Shortcut("quit", KeyEvent("escape"), "Quit")]
        with Tidal(40, 3) as ui:
            scope = Shortcuts(items, library=ui._lib._name)
            options = HintBarOptions(primary=0)
            bar = scope.draw(ui.view(1, 1, 38, 2), 1, 0, 36, 1, options)
            self.assertEqual(bar, measure_hint_bar(scope.hints, 36, 1, replace(options, disabled=scope.disabled)))
            self.assertTrue(bar.slots[1].disabled)
            for slot, action in zip(bar.slots, ("save", None, "quit")):
                self.assertEqual(scope.action_at(bar.hit(slot.key.x, slot.key.y)), action)
            narrow = scope.draw(ui, 0, 0, 10, 1)
            self.assertEqual(narrow.shown, 1)
            self.assertEqual(narrow.slots[2].bounds.width, 0)
            self.assertEqual(scope.match_unhandled(KeyEvent("escape")), "quit")
            with self.assertRaises(ValueError):
                scope.draw(ui, 0, 0, 20, 1, HintBarOptions(disabled=(0,)))
        self.assertEqual(scope.match_unhandled(KeyEvent("enter")), "save")

    def test_shortcut_captions_and_high_indices(self):
        cases = [(KeyEvent("char", " "), "Space"), (KeyEvent("char", "海"), "海"),
                 (KeyEvent("escape"), "Esc"), (KeyEvent("left"), "←"), (KeyEvent("f12"), "F12"),
                 (KeyEvent("backspace", ctrl=True, alt=True, shift=True), "Ctrl+Alt+Shift+Backspace")]
        scope = Shortcuts(Shortcut(label, key) for key, label in cases)
        self.assertEqual([hint.key for hint in scope.hints], [label for _, label in cases])
        scope = Shortcuts(Shortcut(str(i), KeyEvent("char", chr(0x4E00 + i)), disabled=i in (32, 63))
                          for i in range(64))
        self.assertEqual(scope.disabled, (32, 63))
        with Tidal(300, 1) as ui:
            bar = scope.draw(ui, 0, 0, 300, 1)
            for i in (32, 63):
                self.assertTrue(bar.slots[i].disabled)
                self.assertIsNone(scope.action_at(i))

    def test_shortcut_validation_and_legacy(self):
        enter = KeyEvent("enter")
        for invalid in ([], [Shortcut(caption="ok")] * 65, [Shortcut()], [Shortcut("x")],
                        [Shortcut(key=enter)], [Shortcut("", enter)], [Shortcut("x", KeyEvent("f13"))],
                        [Shortcut("x", KeyEvent("enter", "x"))], [Shortcut("x", KeyEvent("char", "ab"))],
                        [Shortcut("x", enter, priority=256)],
                        [Shortcut("x", enter), Shortcut("y", enter, caption="↵", disabled=True)]):
            with self.assertRaises(ValueError):
                Shortcuts(invalid)
        for text in ("", " \u3000", "a\nb", "a\tb", "\0", "\u200b", "\u0301"):
            with self.assertRaises(ValueError):
                Shortcuts([Shortcut("x", enter, caption=text)])
        for char in ("\0", "\u200b", "\x1b", "\ud800"):
            with self.assertRaises(ValueError):
                Shortcuts([Shortcut("x", KeyEvent("char", char), caption="valid")])
        for item in (Hint("ok"), Shortcut("x", "enter"), Shortcut("x", enter, disabled=1),
                     Shortcut("x", enter, pointer=0), Shortcut("x", enter, caption=b"x"),
                     Shortcut("x", enter, label=1), Shortcut("x", replace(enter, ctrl=1))):
            with self.assertRaises(TypeError):
                Shortcuts([item])
        with patch("tidal._library", return_value=object()), self.assertRaisesRegex(NotImplementedError, "shortcut"):
            Shortcuts([Shortcut("x", enter)])

    def test_presets_and_states(self):
        for name, expected in (("default", Theme()), ("dusk", Theme.DUSK),
                               ("high_contrast_dark", Theme.HIGH_CONTRAST_DARK),
                               ("high_contrast_light", Theme.HIGH_CONTRAST_LIGHT)):
            self.assertEqual(Theme.preset(name), expected)
        for name in ("paper", "harbor"):
            theme = replace(Theme.preset(name), accent=0xAABBCC)
            self.assertEqual(theme.style("keycap"), Style(theme.accent, theme.selected, Attr.BOLD))
            self.assertEqual(theme.style("progress"), Style(theme.accent, theme.edge))
            self.assertTrue(theme.style("text", hovered=True).attrs & Attr.UNDERLINE)
            self.assertEqual(theme.style("muted", selected=True), theme.style("selection"))
            self.assertEqual(theme.style("control", focused=True, pressed=True),
                             theme.style("control", pressed=True))
            self.assertEqual(theme.style("border", disabled=True, pressed=True),
                             theme.style("border", disabled=True))
        with self.assertRaises(ValueError):
            Theme.preset("missing")
        with self.assertRaises(ValueError):
            Theme().style("missing")
        with self.assertRaises(TypeError):
            Theme().style("surface", focused=1)

    def test_optional_exports(self):
        with patch("tidal._library", return_value=object()):
            with self.assertRaises(NotImplementedError):
                Theme.preset("harbor")
            with self.assertRaises(NotImplementedError):
                Theme().style("keycap")
            with self.assertRaises(NotImplementedError):
                measure_hint_bar([], 1, 1)

    def test_canvas_measurement_and_local_hits(self):
        with Tidal(42, 6) as ui:
            pane = ui.view(1, 1, 40, 4)
            for variant in ("minimal", "keycaps", "segmented", "floating", "toolbar"):
                opts = HintBarOptions(variant=variant, wrap=True, align="center", disabled=iter([0]))
                for width in (0, 1, 4, 9, 16, 39):
                    for height in (1, 2, 4):
                        ui.fill(0, 0, 42, 6, ".")
                        layout = measure_hint_bar(self.items, width, height, opts)
                        paint = replace(opts, pressed=0, selected=1, focused=2, hovered=1)
                        self.assertEqual(pane.hint_bar(1, 0, width, height, iter(self.items), paint), layout)
                        self.assertEqual(ui.cell_at(2, 1 + layout.frame.height).text, ".")
                        self.assertEqual(len(layout.slots), 3)
                        self.assertEqual(layout.shown, sum(bool(s.bounds.width) for s in layout.slots))
                        for i, slot in enumerate(layout.slots):
                            if slot.bounds.width:
                                self.assertEqual(slot.disabled, i == 0)
                                self.assertEqual(layout.hit(slot.key.x, slot.key.y), i or None)
                                self.assertEqual(ui.cell_at(2 + slot.key.x, 1 + slot.key.y).text,
                                                 self.items[i].key[0] if i != 1 else "👩‍💻")
                            if slot.separator.width:
                                self.assertIsNone(layout.hit(slot.separator.x, slot.separator.y))
                self.assertEqual(pane.hint_bar(1, 0, 99, 99, self.items, opts),
                                 measure_hint_bar(self.items, 39, 4, opts))
                self.assertEqual(measure_hint_bar(self.items, 39, 4, opts).variant, variant)
                if variant in ("floating", "toolbar"):
                    self.assertEqual(measure_hint_bar(self.items, 39, 1, opts).variant, "keycaps")
        with self.assertRaises(TypeError):
            layout.hit(True, 0)

    def test_wrap_compact_and_disabled_high_bits(self):
        hints = [Hint("海", "Open", "")] * 64
        opts = HintBarOptions(wrap=True, disabled=(0, 31, 32, 63))
        layout = measure_hint_bar(hints, 2, 64, opts)
        self.assertEqual(layout.shown, 64)
        for i, slot in enumerate(layout.slots):
            self.assertTrue(slot.compact)
            self.assertEqual(slot.bounds, GridRect(0, i, 2, 1))
            self.assertEqual(layout.hit(1, i), None if i in opts.disabled else i)
        self.assertIsNone(layout.hit(0, -1))
        self.assertIsNone(layout.hit(2, 1))
        self.assertIsNone(layout.hit(0, 64))
        self.assertEqual(measure_hint_bar([Hint("海", "Open")], 2, 1).shown, 0)
        self.assertEqual(measure_hint_bar([], 0, 0).slots, ())

    def test_absolute_pointer_regions_match_local_cells(self):
        with Tidal(45, 6) as ui, Focus() as focus:
            opts = HintBarOptions(variant="floating", disabled=[2])
            layout = ui.hint_bar(3, 1, 40, 4, self.items, opts)
            regions = [Region(1, 0, 0, 45, 1)]
            for i, slot in enumerate(layout.slots):
                x, y, w, h = slot.bounds
                if w:
                    regions.append(Region(i + 2, x + 3, y + 1, w, h, disabled=slot.disabled,
                                          capture=True, pointer_only=True))
            focus.sync(ui, regions)
            for x in range(40):
                for y in range(4):
                    index = layout.hit(x, y)
                    self.assertEqual(focus.hit(x + 3, y + 1), None if index is None else index + 2)
            # The trailing cell of a double-width glyph belongs to the same shortcut.
            key = layout.slots[1].key
            for action in ("press", "release"):
                focus.route(MouseEvent("left", action, key.x + 4, key.y + 1))
            self.assertEqual(focus.confirmed, 3)
            self.assertEqual(focus.current, 1)

    def test_primary_and_trailing_group_with_outer_padding(self):
        items = [Hint("S", "Save"), Hint("?", "Help"), Hint("Q", "Quit")]
        theme = Theme.DUSK
        with Tidal(48, 1) as ui:
            for variant in ("minimal", "segmented"):
                opts = HintBarOptions(variant=variant, align="center", theme=theme, padding=2,
                                      primary=0, trailing=1, separator="|")
                layout = ui.hint_bar(0, 0, 48, 1, items, opts)
                self.assertEqual(layout, measure_hint_bar(items, 48, 1, opts))
                self.assertEqual(layout.background, theme.bg if variant == "minimal" else theme.selected)
                first, help_item, last = layout.slots
                self.assertEqual(first.bounds, GridRect(0, 0, 10, 1))
                self.assertEqual((first.key.x, first.label.x, first.cap.width), (2, 4, 1))
                for x in (first.key.x, first.label.x):
                    cell = ui.cell_at(x, 0)
                    self.assertEqual(cell.fg, theme.accent)
                    self.assertTrue(cell.attrs & Attr.BOLD)
                self.assertEqual(layout.hit(9, 0), 0)
                self.assertIsNone(layout.hit(10, 0))
                self.assertEqual(help_item.separator.width, 0)
                self.assertEqual(last.separator.width, 1)
                self.assertEqual(layout.hit(47, 0), 2)
                self.assertEqual(last.bounds.x + last.bounds.width, 48)

    def test_interaction_colors_match_theme_without_moving_targets(self):
        theme = Theme.preset("harbor")
        opts = HintBarOptions(variant="keycaps", theme=theme)
        items = [Hint("a"), Hint("b"), Hint("c"), Hint("d"), Hint("e")]
        with Tidal(32, 1) as ui:
            base = measure_hint_bar(items, 32, 1, opts)
            layout = ui.hint_bar(0, 0, 32, 1, items, replace(opts, hovered=0, selected=1,
                                                           focused=2, pressed=3, disabled=(4,)))
            for i, state in enumerate(("hovered", "selected", "focused", "pressed", "disabled")):
                slot = layout.slots[i]
                self.assertEqual(slot.bounds, base.slots[i].bounds)
                if state == "hovered":
                    style = Style(theme.fg, theme.selected, Attr.BOLD | Attr.UNDERLINE)
                else:
                    style = theme.style("keycap", **{state: True})
                self.assertEqual(ui.cell_at(slot.key.x, slot.key.y), Cell(items[i].key, 1, *style))
            self.assertEqual(ui.cell_at(31, 0).bg, theme.bg)

    def test_styles_and_separator(self):
        opts = HintBarOptions(variant="segmented", padding=0, gap=4, separator="海",
                              key=Style(1, 2, Attr.ITALIC), label=Style(3, 4),
                              surface=Style(5, 6), divider=Style(7, 8, Attr.BOLD))
        with Tidal(40, 1) as ui:
            layout = ui.hint_bar(0, 0, 40, 1, self.items, opts)
            self.assertEqual(layout.padding, 0)
            self.assertEqual(ui.cell_at(39, 0).bg, 6)
            slot = layout.slots[1]
            self.assertEqual(ui.cell_at(slot.key.x, 0), Cell("👩‍💻", 2, 1, 2, Attr.ITALIC))
            self.assertEqual(ui.cell_at(slot.label.x, 0), Cell("日", 2, 3, 4, 0))
            self.assertEqual(ui.cell_at(slot.separator.x, 0), Cell("海", 2, 7, 8, Attr.BOLD))
            for sep in (None, ""):
                layout = ui.hint_bar(0, 0, 40, 1, self.items, replace(opts, separator=sep))
                self.assertEqual(bool(layout.slots[1].separator.width), sep is None)

    def test_reserved_widths_keep_starts_stable_and_space_inert(self):
        widths = [4]
        opts = HintBarOptions(reserve=widths)
        widths[0] = 0
        with Tidal(12, 1) as ui:
            for key in ("x", "Esc"):
                items = [Hint(key), Hint("q")]
                bar = ui.hint_bar(0, 0, 12, 1, items, opts)
                self.assertEqual(bar, measure_hint_bar(items, 12, 1, opts))
                self.assertEqual(bar.slots[1].bounds.x, 6)
                self.assertIsNone(bar.hit(3, 0))
                self.assertEqual(bar.hit(6, 0), 1)
        self.assertEqual(measure_hint_bar(items, 12, 1, replace(opts, reserve=(8192, 0))),
                         measure_hint_bar(items, 12, 1))

    def test_keep_gap_prioritizes_spacing_over_low_priority_hints(self):
        items = [Hint("x"), Hint("q", priority=10)]
        with Tidal(6, 1) as ui:
            for gap, minimum in ((0, 2), (2, 2), (4, 4)):
                opts = HintBarOptions(gap=gap, divider=Style(0, 0))
                width = minimum + 1
                self.assertEqual(measure_hint_bar(items, width, 1, opts).shown, 2)
                opts = replace(opts, keep_gap=True)
                bar = ui.hint_bar(0, 0, width, 1, items, opts)
                self.assertEqual(bar, measure_hint_bar(items, width, 1, opts))
                self.assertEqual(bar.shown, 1)
                self.assertEqual(bar.hit(0, 0), 1)
                wide = ui.hint_bar(0, 0, width + 1, 1, items, opts)
                self.assertEqual((wide.shown, wide.gap), (2, minimum))
                self.assertIsNone(wide.hit(minimum, 0))
                self.assertEqual(wide.hit(minimum + 1, 0), 1)

    def test_invalid_input_and_stale_canvas(self):
        with Tidal(8, 1) as ui:
            ui.text(0, 0, "original")
            for kwargs in (dict(variant="unknown"), dict(align="start"), dict(gap=8193),
                           dict(padding=8193), dict(padding=-1), dict(wrap=0), dict(keep_gap=1), dict(separator=b""),
                           dict(separator="é" * (1 << 19)), dict(disabled=[3]), dict(disabled=[False]),
                           dict(pressed=True), dict(focused=-1), dict(selected=3), dict(hovered=64),
                           dict(reserve=(0,) * 4), dict(reserve=(8193,)), dict(reserve=(-1,)),
                           dict(reserve=(False,)), dict(reserve=(1.5,)), dict(reserve=b"x"),
                           dict(primary=-1), dict(trailing=3), dict(primary=True), dict(trailing=False),
                           dict(theme=Theme(bg=-1)), dict(key=Style(1 << 24, 0)),
                           dict(label=Style(0, -1)), dict(surface=Style(0, 0, 64)), dict(divider=())):
                with self.assertRaises((ValueError, TypeError)):
                    ui.hint_bar(0, 0, 8, 1, self.items, HintBarOptions(**kwargs))
            self.assertEqual(ui.snapshot(), "original")

            def resize():
                yield Hint("q")
                ui.resize(10, 1)

            with self.assertRaises(RuntimeError):
                ui.view(0, 0, 8, 1).hint_bar(0, 0, 8, 1, resize())
        with self.assertRaises(ValueError):
            measure_hint_bar([], 1, 8193)
        with self.assertRaises(ValueError):
            measure_hint_bar([Hint("q")] * 65, 10, 1)


class TestHintGuide(unittest.TestCase):
    def test_clipped_canvas_and_full_captions(self):
        items = [Hint("👩‍💻", "日本語", "短", 1), Hint("q", "Exit", "", 10)]
        with Tidal(26, 6) as ui:
            ui.fill(0, 0, 26, 6, ".")
            pane = ui.view(1, 1, 23, 4)
            layout = pane.hint_guide(1, 0, 99, 99, iter(items), gap=3)
            self.assertIsInstance(layout, HintGuideLayout)
            self.assertEqual(layout, measure_hint_guide(items, 22, 4, gap=3))
            self.assertEqual((layout.first, layout.end, layout.count), (GuidePosition(), 2, 2))
            self.assertEqual((layout.rows, layout.total_rows, layout.label_x), (2, 2, 5))
            self.assertEqual(ui.cell_at(2, 1).text, "👩‍💻")
            self.assertEqual(ui.cell_at(2 + layout.label_x, 1).text, "日")
            self.assertIn("日本語", ui.snapshot())
            self.assertNotIn("短", ui.snapshot())
            self.assertEqual(ui.cell_at(2, 4).text, " ")
            for x, y in ((1, 1), (24, 1), (2, 0), (2, 5)):
                self.assertEqual(ui.cell_at(x, y).text, ".")
            for width, height in ((0, 0), (1, 2), (6, 0), (7, 3)):
                self.assertEqual(ui.hint_guide(0, 0, width, height, items),
                                 measure_hint_guide(items, width, height))

    def test_positions_follow_resize_and_tall_actions(self):
        items = [Hint(str(i), "Open") for i in range(7)]
        top = measure_hint_guide(items, 20, 2)
        self.assertEqual(measure_hint_guide(items, 20, 0).total_rows, top.total_rows)
        self.assertEqual(measure_hint_guide(items, 20, 2, gap=0, min_label=0), top)
        self.assertEqual(measure_hint_guide([], 20, 2).count, 0)
        self.assertEqual((top.first, top.previous, top.page_up), (GuidePosition(),) * 3)
        self.assertEqual((top.next, top.page_down), ((1, 0), (2, 0)))
        second = measure_hint_guide(items, 20, 2, first=top.page_down)
        self.assertEqual((second.first.item, second.previous.item, second.page_up.item), (2, 1, 0))
        bottom = measure_hint_guide(items, 20, 2, first=top.last)
        self.assertEqual((bottom.first, bottom.next, bottom.page_down), (top.last,) * 3)
        self.assertEqual(bottom.end, len(items))
        self.assertEqual(measure_hint_guide(items, 20, 2, first=(0xFFFFFFFF, 0xFFFFFFFF)), bottom)
        items[2] = Hint("g", "海 " * 40)
        narrow = measure_hint_guide(items, 6, 2, first=second.first)
        self.assertEqual(narrow.label_x, 0)
        self.assertEqual(narrow.next, GuidePosition(2, 1))
        self.assertGreater(narrow.page_down.line, narrow.next.line)
        wider = measure_hint_guide(items, 32, 2, first=narrow.next)
        self.assertEqual(wider.first.item, 2)

    def test_design_and_high_disabled_indices(self):
        items = [Hint("k", "body")] * 64
        opts = HintBarOptions(disabled=iter([0, 31, 32, 63]))
        system = DesignSystem(styles=(PartPatch("title", add=Attr.ITALIC),
                                      PartPatch("body", add=Attr.UNDERLINE)))
        with Tidal(20, 64) as ui:
            layout = ui.hint_guide(0, 0, 20, 64, items, system=system, disabled=opts.disabled)
            self.assertEqual(layout, measure_hint_guide(items, 20, 64, disabled=iter(opts.disabled), system=system))
            for i in range(64):
                for x, part in ((0, "title"), (layout.label_x, "body")):
                    style = system.style(part, disabled=part == "title" and i in opts.disabled)
                    cell = ui.cell_at(x, i)
                    self.assertEqual((cell.fg, cell.bg, cell.attrs), (style.fg, style.bg, style.attrs), (i, part))

    def test_invalid_guide_is_atomic(self):
        with Tidal(8, 1) as ui:
            ui.text(0, 0, "original")
            for items in ([Hint("x")] * 65, [Hint(b"x")], [Hint("x", "\ud800")],
                          [Hint("x", compact="\udfff")], [Hint("x", compact="é" * (1 << 19))]):
                with self.assertRaises((TypeError, ValueError)):
                    ui.hint_guide(0, 0, 8, 1, items)
            for options in (dict(gap=8193), dict(min_label=-1), dict(first=(1,)), dict(first=None),
                            dict(first=(True, 0)), dict(first=(0, 1 << 32)), dict(first=(-1, 0)),
                            dict(disabled=[0] * 65), dict(disabled=[True]), dict(disabled=[1]),
                            dict(disabled=b""), dict(system=Theme()), dict(system=DesignSystem(density="bad"))):
                with self.assertRaises((TypeError, ValueError)):
                    ui.hint_guide(0, 0, 8, 1, [Hint("x")], **options)
            self.assertEqual(ui.snapshot(), "original")

            def resize():
                yield 0
                ui.resize(9, 1)

            with self.assertRaises(RuntimeError):
                ui.view(0, 0, 8, 1).hint_guide(0, 0, 8, 1, [Hint("x")], disabled=resize())
        with self.assertRaises(ValueError):
            measure_hint_guide([], 8193, 1)

    def test_optional_export(self):
        with patch("tidal._library", return_value=object()):
            with self.assertRaisesRegex(NotImplementedError, "Rebuild Tidal.*hint_guide"):
                measure_hint_guide([], 8, 2)


class TestSlider(unittest.TestCase):
    def test_keyboard_wheel_and_vertical_track(self):
        s = Slider(101, 50)
        self.assertEqual((s.maximum, s.page, s.fraction), (101, 11, 50 / 101))
        for key, expected in (("right", 51), ("down", 50), ("page_up", 61),
                              ("page_down", 50), ("end", 101), ("home", 0)):
            self.assertEqual(s.handle(KeyEvent(key)), SliderResult.CHANGED)
            self.assertEqual(s.value, expected)
        s.handle(KeyEvent("up", shift=True))
        self.assertEqual(s.value, 11)
        self.assertEqual(s.sync((2, 3, 1, 6), axis="rows"), SliderResult.IGNORED)
        self.assertEqual(s.handle(MouseEvent("wheel_up", "press", 3, 3)), SliderResult.IGNORED)
        for wheel, expected in (("wheel_up", 12), ("wheel_right", 13),
                                ("wheel_down", 12), ("wheel_left", 11)):
            self.assertEqual(s.handle(MouseEvent(wheel, "press", 2, 3)), SliderResult.CHANGED)
            self.assertEqual(s.value, expected)
        s.handle(MouseEvent("left", "press", 2, 8))
        self.assertEqual(s.value, 0)
        self.assertEqual(s.handle(MouseEvent("left", "release", 2, 3)), SliderResult.CHANGED)
        self.assertEqual(s.fraction, 1.0)

    def test_clip_preview_and_rollback(self):
        s = Slider(100, 25, page=5)
        press = MouseEvent("left", "press", 9, 2)
        with Tidal(15, 4, mode="mono") as ui:
            def draw():
                return s.draw(ui, 4, 2, 100, 1, focused=False, theme=Theme.HIGH_CONTRAST_LIGHT)

            self.assertEqual(draw(), SliderResult.IGNORED)
            self.assertEqual(ui.cell_at(7, 2).text, "●")
            for interrupt in (FocusEvent(False), KeyEvent("escape")):
                self.assertEqual(s.handle(press), SliderResult.PREVIEW)
                self.assertEqual((s.value, s.dragging), (50, True))
                self.assertEqual(draw(), SliderResult.IGNORED)
                self.assertEqual(ui.cell_at(9, 2).text, "◆")
                self.assertTrue(s.dragging)
                s.handle(KeyEvent("end"))
                self.assertEqual(s.value, 50)
                self.assertEqual(s.handle(interrupt), SliderResult.CANCELLED)
                self.assertEqual((s.value, s.dragging), (25, False))
            s.handle(press)
            ui.resize(12, 4)
            self.assertEqual(draw(), SliderResult.CANCELLED)
            self.assertEqual(s.value, 25)
        s.sync((4, 2, 11, 1))
        s.handle(press)
        self.assertEqual(s.handle(MouseEvent("left", "release", 100, 7)), SliderResult.CHANGED)
        self.assertEqual((s.value, s.dragging), (100, False))
        s.handle(press)
        self.assertEqual(s.sync((4, 2, 0, 1)), SliderResult.CANCELLED)
        self.assertEqual(s.handle(press), SliderResult.IGNORED)
        self.assertEqual(s.value, 100)

    def test_pixel_drag_and_stale_scale(self):
        s = Slider(87, 20)
        s.sync((4, 1, 11, 1))
        press = MouseEvent("left", "press", 4, 1, pixel=MousePixel(35, 16, 8, 16))
        s.handle(press)
        self.assertEqual(s.value, 3)
        move = replace(press, kind="move", pixel=MousePixel(36, 16, 8, 16))
        s.handle(move)
        self.assertEqual(s.value, 4)
        changed = replace(move, pixel=MousePixel(40, 16, 10, 16))
        self.assertEqual(s.handle(changed), SliderResult.CANCELLED)
        self.assertEqual(s.value, 20)
        s.handle(press)
        self.assertEqual(s.cancel(), SliderResult.CANCELLED)
        self.assertEqual(s.cancel(), SliderResult.IGNORED)
        s.set(45)
        thumb = MouseEvent("left", "press", 9, 1)
        s.handle(thumb)
        s.handle(replace(thumb, kind="release"))
        self.assertEqual(s.value, 45)

    def test_validations_lifetime_and_explicit_set(self):
        for args in ((0,), (2**31,), (10, 11), (10, 1, 11)):
            with self.assertRaises(ValueError):
                Slider(*args)
        s = Slider(100, 25)
        s.sync((0, 0, 11, 1))
        s.handle(MouseEvent("left", "press", 0, 0))
        for invalid in (lambda: s.set(101), lambda: s.sync((8192, 0, 1, 1)),
                        lambda: s.sync((0, 0, 2048, 1024)), lambda: s.sync((0, 0, 1, 1), axis="x"),
                        lambda: s.handle(MouseEvent("left", "move", 0, 0,
                                                    pixel=MousePixel(0, 0, 65536, 8)))):
            with self.assertRaises(ValueError):
                invalid()
            self.assertEqual((s.value, s.dragging), (0, True))
        s.set(10)
        self.assertEqual((s.value, s.dragging), (10, False))
        with self.assertRaises(TypeError):
            copy.copy(s)
        with ThreadPoolExecutor(1) as pool, self.assertRaises(RuntimeError):
            pool.submit(s.set, 9).result()


class TestDesignSystem(unittest.TestCase):
    def test_parts_and_state_patches(self):
        base = DesignSystem()
        self.assertEqual(base.style("body"), Style(0xE5F6FF, 0x071B27))
        self.assertTrue(base.style("marker", focused=True).attrs & Attr.REVERSE)
        self.assertFalse(base.style("marker", selected=True).attrs & Attr.REVERSE)
        paper = Theme.preset("paper")
        custom = DesignSystem(theme=paper, styles=(
            PartPatch("title", fg=0x161616, add=Attr.ITALIC, remove=Attr.BOLD),
            PartPatch("secondary", bg=0x112233, opacity=0, add=Attr.STRIKE),
        ))
        self.assertEqual(custom.style("title"), Style(0x161616, paper.bg, Attr.ITALIC))
        self.assertEqual(custom.style("secondary"), Style(paper.muted, paper.bg, Attr.STRIKE))
        self.assertEqual(custom.style("button", pressed=True, disabled=True),
                         paper.style("control", disabled=True))
        self.assertEqual(custom.style("body"), Style(paper.fg, paper.bg))
        with self.assertRaises(AttributeError):
            custom.theme = None
        with self.assertRaises(ValueError):
            DesignSystem(styles=(PartPatch("row"), PartPatch("row")))
        with self.assertRaises(TypeError):
            DesignSystem(styles=[PartPatch("title")])

    def test_spacing_and_responsive_panes(self):
        system = DesignSystem()
        self.assertEqual(system.spacing(80), (1, 2))
        self.assertEqual(DesignSystem(density="compact").spacing(80), (0, 1))
        self.assertEqual(DesignSystem(density="spacious").spacing(80), (2, 3))
        self.assertEqual(DesignSystem(inset_cells=0, gap_cells=4).spacing(80), (0, 4))
        self.assertEqual(DesignSystem(inset_cells=8192, gap_cells=8192).spacing(1), (0, 0))
        self.assertEqual(system.split((3, 2, 80, 8)),
                         Workspace(GridRect(3, 2, 32, 8), GridRect(37, 2, 46, 8)))
        area = GridRect(7, 1, 79, 6)
        self.assertEqual(system.split(area), Workspace(area, None))
        self.assertEqual(system.split(area, detail_only=True).detail, area)
        self.assertEqual(system.split(area, breakpoint=60, maximum=35, percent=60).list.width, 35)
        self.assertEqual(system.split((8192, 8192, 0, 0)).list.width, 0)

    def test_status_uses_complete_phrases_and_absolute_bounds(self):
        facts = (StatusFact("4 errors", "4 err", part="danger", priority=9),
                 StatusFact(b"6 warnings", b"6 warn"),
                 StatusFact("東京 1/4", "1/4", priority=10, trailing=True))
        system = DesignSystem(styles=(PartPatch("danger", fg=0xABCDEF),))
        hidden = StatusSlot(GridRect(0, 0, 0, 0), "hidden")
        with Tidal(40, 5) as ui:
            ui.clear(0x101010)
            pane = ui.view(3, 1, 32, 3)
            for width in range(33):
                slots = pane.workspace_status(1, 1, width, 2, iter(facts), system=system)
                self.assertEqual(slots, system.measure_status((4, 2, min(width, 31), 2), facts))
            self.assertEqual(slots[-1], StatusSlot(GridRect(27, 2, 8, 1), "full"))
            self.assertIn("東京 1/4", ui.snapshot())
            self.assertEqual(ui.cell_at(4, 2).fg, 0xABCDEF)
            self.assertEqual(ui.cell_at(4, 3).bg, 0x101010)
            self.assertEqual(ui.cell_at(3, 2).bg, 0x101010)
            slots = pane.workspace_status(1, 1, 10, 1, facts)
            self.assertEqual(slots, (StatusSlot(GridRect(4, 2, 5, 1), "short"), hidden,
                                     StatusSlot(GridRect(11, 2, 3, 1), "short")))
            self.assertIn("4 err  1/4", ui.snapshot())
            self.assertEqual(pane.workspace_status(0, 1, 32, 1, []), ())
            self.assertFalse(ui.snapshot().strip())
        self.assertEqual(system.measure_status((0, 0, 32, 0), facts), (hidden,) * 3)
        reserved = [StatusFact("1", reserve_cells=5), StatusFact("files")]
        self.assertEqual(system.measure_status((0, 0, 12, 1), reserved)[1].bounds.x, 7)
        self.assertEqual(system.measure_status((0, 0, 8, 1), reserved)[1].bounds.x, 3)

    def test_invalid_status_is_atomic_and_iterators_can_resize(self):
        with Tidal(20, 4) as ui:
            ui.text(0, 0, "keep")
            before = ui.snapshot()
            for facts in ([StatusFact("ok"), StatusFact(" ")], [StatusFact("a", "b\n")],
                          [StatusFact(b"\xff")], [StatusFact("x", part="other")],
                          [StatusFact("x", priority=256)], [StatusFact("x", reserve_cells=8193)],
                          [StatusFact("x")] * 65, [StatusFact("x" * (1 << 20), "a")]):
                with self.assertRaises(ValueError):
                    ui.workspace_status(0, 0, 20, 4, facts)
            for facts in ("", [None], [StatusFact("a", trailing=1)], [StatusFact("b", priority=True)]):
                with self.assertRaises(TypeError):
                    ui.workspace_status(0, 0, 20, 4, facts)
            self.assertEqual(ui.snapshot(), before)
            pane = ui.view(0, 0, 10, 1)

            def changing():
                ui.resize(30, 4)
                yield StatusFact("changed")

            with self.assertRaises(RuntimeError):
                pane.workspace_status(0, 0, 10, 1, changing())

    def test_nested_panel_heading_and_row(self):
        system = DesignSystem(styles=(PartPatch("title", add=Attr.ITALIC),
                                      PartPatch("match", fg=0xAABBCC)))
        with Tidal(48, 8) as ui:
            ui.clear(0x111111)
            pane = ui.view(2, 1, 40, 6)
            inner = pane.workspace_panel(0, 0, 100, 20, "Files", system=system)
            self.assertEqual(inner, GridRect(3, 2, 38, 4))
            self.assertTrue(ui.cell_at(5, 1).attrs & Attr.ITALIC)
            body = ui.view(*inner)
            body.workspace_heading(0, 0, 38, 4, "src", context="/", meta="2/5", inset=0, system=system)
            self.assertIn("/src", ui.snapshot())
            self.assertEqual(ui.cell_at(4, 2).text, "s")
            self.assertEqual(ui.cell_at(4, 3).text, " ")
            opts = dict(meta="2 B", match=(0, 3), focused=True, selected=True, strong=True)
            actual = body.workspace_row(0, 1, 80, 3, "海.txt", system=system, **opts)
            self.assertEqual(actual, system.measure_row((3, 3, 38, 3), "海.txt", **opts))
            self.assertEqual(actual, RowLayout(GridRect(4, 3, 31, 1), GridRect(37, 3, 3, 1), 6, False))
            self.assertTrue(ui.cell_at(3, 3).attrs & Attr.REVERSE)
            self.assertEqual(ui.cell_at(4, 3).fg, 0xAABBCC)
            self.assertTrue(ui.cell_at(6, 3).attrs & Attr.ITALIC)
            self.assertEqual(ui.cell_at(42, 3).bg, 0x111111)
            narrow = ui.workspace_row(1, 7, 5, 1, "long name", meta="3 B")
            self.assertTrue(narrow.clipped)
            self.assertEqual(narrow.meta.width, 0)
            self.assertEqual(narrow, DesignSystem().measure_row((1, 7, 5, 1), "long name", meta="3 B"))
            ui.resize(20, 5)
            with self.assertRaises(RuntimeError):
                body.workspace_panel(0, 0, 8, 2, "Expired")

    def test_reject_before_painting(self):
        system = DesignSystem()
        for area in ((8192, 0, 1, 1), (0, 1, 1, 8192), (0, 0, 1, -1)):
            with self.assertRaises(ValueError):
                system.split(area)
            with self.assertRaises(ValueError):
                system.measure_row(area, "abc")
        with self.assertRaises(ValueError):
            system.split((0, 0, 32, 4), percent=101)
        with self.assertRaises(TypeError):
            system.style("body", pressed=1)
        with self.assertRaises(ValueError):
            system.style("unknown")
        with Tidal(20, 5) as ui:
            ui.text(0, 0, "keep")
            before = ui.snapshot()
            for label in ("a\nb", "a\rb", b"\xff", "a" * (1 << 20) + "b"):
                with self.assertRaises(ValueError):
                    ui.workspace_panel(0, 0, 20, 5, label)
            with self.assertRaises(ValueError):
                ui.workspace_heading(0, 0, 20, 1, "x", context="a" * ((1 << 20) - 1), meta="z")
            with self.assertRaises(ValueError):
                ui.workspace_heading(0, 0, 20, 1, "x", inset=0xFFFFFFFF)
            for match in ((1, 0), (1, 1), (0, 4), (-1, 2), (0, 2), (1, 3)):
                with self.assertRaises(ValueError):
                    ui.workspace_row(0, 0, 20, 1, "海", match=match)
            for part in (PartPatch("row", fg=-1), PartPatch("row", opacity=256),
                         PartPatch("row", add=64), PartPatch("unknown")):
                with self.assertRaises(ValueError):
                    ui.workspace_row(0, 0, 20, 1, "a", system=DesignSystem(styles=(part,)))
            self.assertEqual(ui.snapshot(), before)

    def test_optional_exports(self):
        system = DesignSystem()
        with patch("tidal._library", return_value=object()):
            with self.assertRaises(NotImplementedError):
                system.style("body")
            with self.assertRaises(NotImplementedError):
                system.spacing(10)
            with self.assertRaises(NotImplementedError):
                system.split((0, 0, 10, 1))
            with self.assertRaises(NotImplementedError):
                system.measure_row((0, 0, 10, 1), "a")
            with self.assertRaises(NotImplementedError):
                system.measure_status((0, 0, 10, 1), [])
        with Tidal(20, 5) as ui:
            with patch.object(ui, "_lib", object()):
                for paint in (ui.workspace_row, ui.workspace_heading, ui.workspace_panel, ui.workspace_status):
                    with self.assertRaises(NotImplementedError):
                        paint(0, 0, 20, 2, "test")
            ui.text(0, 0, "still works")
            self.assertIn("still works", ui.snapshot())
