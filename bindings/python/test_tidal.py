"""Run python3 bindings/python/test_tidal.py from the repository root."""
import copy
import ctypes
import math
import os
import pickle
import struct
import sys
import unittest
import zlib
from array import array
from concurrent.futures import ThreadPoolExecutor
from contextlib import ExitStack
from dataclasses import astuple, replace
from unittest.mock import MagicMock, patch

import tidal

from tidal import (Action, App, Attr, Batch, Cell, Decoder, FocusEvent, ImageMetrics, KeyEvent, Mode,
                   Bezier, Transition, TransitionSample, FrameInfo,
                   color_scale, contrast_ratio, ink, graphemes, wrapped_height, Popup, place_popup,
                   Oklch, IndexedColor, indexed_color,
                   Hint, HintSpan, HintLayout, measure_hints,
                   FormLayout, measure_form_row,
                   DataGrid, GridEffect, GridRect, GridSpan, Tiles,
                   TrackSpec, Arrangement, arrange,
                   Scale, SeriesPoint, TracePlot, PixelTrace, SampleRange, Brush, BrushResult,
                   Document, DocumentRange, DocumentRow, DocumentHit, DocumentPosition, DocumentSpan,
                   Field, FieldResult, FieldState, FilterIndex, find,
                   MouseEvent, MousePixel, PasteEvent, PixelSurface, ImageViewport, Sampling,
                   PngError, PngStatus, Tidal, Canvas, Layer, DiffView, DiffInfo,
                   VectorPath, PathCommand as P, PathBounds, PathNearest, Transform, FillRule,
                   Gradient, GradientStop,
                   TextArea, TextAreaState, Picker, MultiPicker, pick, pick_many, CommandPalette, Command, Edit,
                   Choice, VirtualList, TestScreen, Theme, Focus, Region, Route, Split, SplitLayout,
                   PaneMap, Gesture, GestureResult, Slider, SliderResult)


class TestLayer(unittest.TestCase):
    def test_nested_capture_outlives_frame_and_screen(self):
        layers = []
        views = []

        def draw(ui):
            ui.text(2, 1, "Sea 🌊", attrs=Attr.BOLD)
            pane = ui.view(0, 0, 9, 3).inset(1, 1)
            views.append(pane)
            layers.append(pane.capture_layer(1, 0, 100, 10))
            ui.clear()

        with TestScreen(10, 3, draw, lambda event: None):
            with self.assertRaises(RuntimeError):
                views[0].capture_layer()
        with layers[0] as layer, Tidal(12, 3) as ui:
            self.assertIsInstance(layer, Layer)
            self.assertEqual(layer.bounds, (2, 1, 6, 1))
            self.assertEqual((layer.width, layer.height), (6, 1))
            ui.set_text_cursor(7, 2)
            ui.view(1, 0, 10, 3).inset(1, 1).draw_layer(layer, 1)
            self.assertEqual(ui.snapshot().splitlines()[1], "   Sea 🌊   ")
            self.assertEqual(ui.cell_at(7, 1).attrs, Attr.BOLD)
            self.assertEqual(ui.text_cursor, (7, 2))

    def test_cropped_wide_edges_and_styled_spaces(self):
        with Tidal(8, 2) as ui:
            ui.text(0, 1, "海A  \u0301🌊X", fg=1, bg=2)
            with ui.capture_layer(1, 1, 5, 1) as clipped, ui.capture_layer() as layer:
                ui.fill(0, 0, 8, 2, ".")
                # Both captured edges are partial wide glyphs.
                ui.draw_layer(clipped, skip_spaces=True)
                self.assertEqual(ui.snapshot().splitlines()[0], ".A. \u0301....")
                self.assertEqual(ui.cell_at(3, 0).bg, 2)
                self.assertNotEqual(ui.cell_at(2, 0).bg, 2)
                ui.draw_layer(layer, 2, 1, width=5, source_x=1, source_y=1)
                self.assertEqual(ui.snapshot().splitlines()[1], "...A  \u0301..")
                self.assertEqual(ui.cell_at(4, 1).bg, 2)
                ui.render()
                ui.draw_layer(layer, source_y=layer.height)
                ui.draw_layer(layer, source_x=0xffffffff)
                ui.draw_layer(layer, width=0)
                with ui.view(2, 0, 4, 1).capture_layer(10) as empty:
                    self.assertEqual(empty.bounds, (6, 0, 0, 1))
                    ui.draw_layer(empty)
                self.assertEqual(ui.render(), b"")

    def test_cached_large_cell_image_matches_fresh_draw(self):
        with Tidal(160, 63) as source:
            source.draw_rgb(bytes(range(256)) * (1024 * 768 * 3 // 256), 1024, 768, fit="stretch")
            layer = source.capture_layer()
            expected = source.render()
            source.resize(1, 1)
        with layer, Tidal(160, 63) as target:
            target.draw_layer(layer)
            self.assertEqual(target.render(), expected)
            target.draw_layer(layer)
            self.assertEqual(target.render(), b"")
            target.text(42, 17, "hover")
            target.draw_layer(layer)
            self.assertEqual(target.render(), b"")

    def test_invalid_use(self):
        with self.assertRaises(TypeError):
            Layer()
        with Tidal(4, 1) as ui:
            with ui.capture_layer() as layer:
                with self.assertRaises(AttributeError):
                    layer.width = 9
                with self.assertRaises(TypeError):
                    copy.copy(layer)
                with patch.object(layer, "_lib", MagicMock(_handle=-1)), self.assertRaises(ValueError):
                    ui.view(0, 0, 4, 1).draw_layer(layer)
                for options in (dict(source_x=True), dict(source_y=-1), dict(skip_spaces=1), dict(width=-1)):
                    with self.assertRaises((TypeError, ValueError)):
                        ui.draw_layer(layer, **options)
                with ThreadPoolExecutor(1) as pool, self.assertRaises(RuntimeError):
                    pool.submit(layer.close).result()

            layer.close()
            with self.assertRaises(RuntimeError):
                ui.draw_layer(layer)
            with self.assertRaises(RuntimeError):
                _ = layer.bounds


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


class TestCanvas(unittest.TestCase):
    def test_adjacent_and_nested_views(self):
        with Tidal(12, 3) as ui:
            left = ui.view(0, 0, 4, 3)
            right = ui.view(4, 0, 100, 100)
            self.assertIsInstance(left, Canvas)
            self.assertEqual(right.bounds, (4, 0, 8, 3))
            right.text(0, 0, "Preview")
            self.assertEqual(left.text(0, 0, "Ready 🌊"), 4)
            self.assertEqual(left.text(0, 1, "ABC海"), 3)
            self.assertEqual(left.text(0, 2, "🌊!?", max_width=3), 3)
            self.assertEqual(left.measure("🌊!"), 3)
            self.assertEqual(left.fitted_width("A🌊", 2), 1)
            self.assertEqual(ui.snapshot(), "ReadPreview \nABC         \n🌊!         ")
            self.assertIsNone(left.cell_at(4, 0))
            self.assertEqual(left.cell_at(1, 2).width, 0)
            child = right.inset(1, 1).view(2, 0, 40, 2)
            self.assertEqual(child.bounds, (7, 1, 4, 1))
            self.assertEqual((child.width, child.height), (4, 1))
            child.label(0, 0, 10, 2, "Ready 🌊")
            self.assertEqual(ui.snapshot().splitlines()[1], "ABC    Rea… ")
            self.assertEqual(child.cell_at(3, 0), ui.cell_at(10, 1))

    def test_controls_and_empty_edges(self):
        with Tidal(12, 5) as ui:
            ui.fill(0, 0, 12, 5, ".")
            pane = ui.view(2, 0, 7, 4)
            pane.fill(0, 0, 50, 1, "海")
            pane.progress(2, 1, 50, 1)
            pane.button(0, 2, 50, 1, "Go", pressed=True)
            pane.checkbox(0, 3, 50, 2, "Done", checked=True)
            self.assertTrue(pane.cell_at(3, 2).attrs & Attr.UNDERLINE)
            self.assertEqual(ui.snapshot(), "..海海海 ...\n....█████...\n..  Go   ...\n"
                                            "..[x] Do…...\n............")
            self.assertEqual(pane.inset(10, 10).bounds, (9, 4, 0, 0))
            self.assertEqual(pane.view(10, 1, 1, 1).bounds, (9, 1, 0, 1))
            ui.render()
            for empty in (pane.inset(0, 2), pane.view(9, 1, 1, 1), pane.view(1, 8, 2, 2)):
                self.assertEqual(empty.text(0, 0, "late"), 0)
                empty.fill(0, 0, 20, 20, "x")
                empty.label(0, 0, 10, 1, "late")
                empty.button(0, 0, 10, 1, "late")
                empty.checkbox(0, 0, 10, 1, "late")
                empty.restyle(0, 0, 20, 20, add=Attr.BOLD)
                empty.progress(0, 0, 2, 1)
                self.assertIsNone(empty.cell_at(0, 0))
            self.assertEqual(ui.render(), b"")

    def test_restyle_whole_glyphs_only(self):
        with Tidal(6, 1) as ui:
            ui.text(0, 0, "A海🌊Z", fg=0xff0000, bg=0, attrs=Attr.BOLD)
            ui.set_text_cursor(3, 0)
            ui.render()
            ui.view(2, 0, 2, 1).restyle(0, 0, 50, 1, bg=1, add=Attr.ITALIC)
            self.assertEqual(ui.render(), b"")
            pane = ui.view(1, 0, 3, 1)
            pane.restyle(0, 0, 4, 2, fg=0xffffff, opacity=128,
                         add=Attr.BOLD | Attr.DIM, remove=Attr.BOLD)
            self.assertEqual(pane.cell_at(0, 0), Cell("海", 2, 0xff8080, 0, Attr.BOLD | Attr.DIM))
            self.assertEqual(pane.cell_at(1, 0), Cell("", 0, 0xff8080, 0, Attr.BOLD | Attr.DIM))
            self.assertEqual(pane.cell_at(2, 0), Cell("🌊", 2, 0xff0000, 0, Attr.BOLD))
            ui.restyle(1, 0, 2, 1, bg=0xffffff, opacity=0, remove=Attr.DIM)
            self.assertEqual(pane.cell_at(0, 0), Cell("海", 2, 0xff8080, 0, Attr.BOLD))
            self.assertEqual(ui.text_cursor, (3, 0))
            self.assertEqual(ui.snapshot(), "A海🌊Z")
            self.assertTrue(ui.render())

    def test_lifetime_and_validation(self):
        with Tidal(8, 2) as ui:
            view = ui.view(0, 0, 8, 1)
            ui.render()
            for options in (dict(fg=-1), dict(bg=0xffffffff), dict(add=64),
                            dict(remove=-1), dict(opacity=256), dict(opacity=True)):
                with self.assertRaises((TypeError, ValueError)):
                    view.restyle(0, 0, 8, 1, **options)
            with self.assertRaises(ValueError):
                view.view(-1, 0, 1, 1)
            with self.assertRaises(TypeError):
                view.inset(False, 1)
            with ThreadPoolExecutor(1) as worker:
                with self.assertRaises(RuntimeError):
                    worker.submit(view.text, 0, 0, "late").result()
            self.assertEqual(ui.render(), b"")
            ui.resize(1, 2)
            ui.resize(8, 2)
            with self.assertRaises(RuntimeError):
                view.fill(0, 0, 1, 1)
            fresh = ui.view(0, 0, 8, 2)
        with self.assertRaises(RuntimeError):
            fresh.cell_at(0, 0)
        ui.__init__(8, 2)
        with ui, self.assertRaises(RuntimeError):
            fresh.restyle(0, 0, 1, 1, bg=1)

    def test_frame_views_expire_but_region_bounds_are_absolute(self):
        previous = []
        with Focus() as focus:
            def draw(ui):
                if previous:
                    with self.assertRaises(RuntimeError):
                        previous[-1].text(0, 0, "late")
                button = ui.view(1, 0, 6, 3).inset(1, 1)
                focus.sync(ui, [Region(1, *button.bounds, capture=True)])
                button.button(0, 0, 4, 1, "GO")
                previous.append(button)

            with TestScreen(8, 3, draw, lambda _: Action.REDRAW) as scene:
                self.assertEqual(focus.hit(2, 1), 1)
                self.assertIsNone(focus.hit(1, 0))
                with self.assertRaises(RuntimeError):
                    previous[-1].label(0, 0, 4, 1, "late")
                scene.feed(b"x")
                self.assertEqual(len(previous), 2)


class TestTidal(unittest.TestCase):
    def test_fitted_width_and_styled_labels(self):
        with Tidal(8, 3) as ui:
            self.assertEqual(ui.fitted_width("A海", 2), 1)
            self.assertEqual(ui.fitted_width("e\u0301海".encode(), 3), 3)
            self.assertEqual(ui.fitted_width("🇯🇵", 1), 0)
            self.assertEqual(ui.fitted_width("", 0), 0)
            with self.assertRaises(ValueError):
                ui.fitted_width("a", -1)
            ui.label(0, 0, 8, 1, "海", align="center", fg=0x123456, bg=7, attrs=Attr.BOLD)
            ui.label(1, 1, 4, 1, "海海海", align="right")
            ui.label(6, 2, 9, 1, b"abc")
            self.assertEqual(ui.snapshot(), "   海   \n  海…   \n      a…")
            self.assertEqual(ui.cell_at(3, 0), Cell("海", 2, 0x123456, 7, Attr.BOLD))

    def test_form_controls_in_mono(self):
        focus = Attr.BOLD | Attr.REVERSE
        with Tidal(12, 5, mode="mono") as ui:
            for y, attrs in enumerate((0, focus, focus | Attr.UNDERLINE, Attr.DIM)):
                flags = dict(focused=y >= 1, pressed=y >= 2, disabled=y == 3, theme=Theme.DUSK)
                ui.button(0, y, 4, 1, "OK", **flags)
                ui.checkbox(4, y, 8, 2, "海", checked=y % 2 == 1, **flags)
                self.assertEqual(ui.cell_at(1, y).attrs, attrs)
                self.assertEqual(ui.cell_at(5, y).attrs, attrs)
            ui.checkbox(0, 4, 1, 1, "tiny")
            ui.checkbox(1, 4, 2, 1, "tiny", checked=True)
            self.assertEqual(ui.snapshot(), " OK [ ] 海  \n OK [x] 海  \n" * 2 + "-x          ")
            self.assertEqual(ui.cell_at(1, 3).fg, Theme.DUSK.muted)
            self.assertIn(b"\x1b[0;1;4;7m OK ", ui.render())

    def test_invalid_form_options_leave_cells_unchanged(self):
        with Tidal(8, 1) as ui:
            ui.text(0, 0, "original")
            for draw, kwargs in ((ui.button, dict(pressed=1, disabled=True)),
                                 (ui.checkbox, dict(checked=None)), (ui.checkbox, dict(disabled=1)),
                                 (ui.label, dict(align="end")), (ui.label, dict(attrs=64))):
                with self.assertRaises((TypeError, ValueError)):
                    draw(0, 0, 8, 1, "change", **kwargs)
                self.assertEqual(ui.snapshot(), "original")

    def test_snapshot(self):
        with Tidal(6, 2) as ui:
            ui.text(1, 0, "海e\u0301")
            self.assertEqual(ui.snapshot(), " 海e\u0301  \n      ")
            self.assertTrue(ui.render())
            ui.snapshot()
            self.assertEqual(ui.render(), b"")

    def test_relative_frames(self):
        with Tidal(10, 3) as ui:
            ui.text(3, 2, "海")
            full = ui.render_inline()
            self.assertTrue(full.startswith(b"\r\x1b[0m\x1b[J"))
            self.assertEqual(ui.render_inline(), b"")
            ui.text(4, 2, "!")
            patch = ui.render_inline()
            self.assertNotIn(b"\x1b[J", patch)
            self.assertIn(b"!", patch)
            self.assertTrue(patch.endswith(b"\r\x1b[2A"))
            self.assertTrue(ui.render().startswith(b"\x1b[1;1H"))
        self.assertIn("海".encode(), full)
        with self.assertRaises(RuntimeError):
            ui.render_inline()

    def test_frame_lifetime(self):
        with Tidal(40, 8) as ui:
            ui.clear()
            ui.panel(0, 0, 40, 8)
            ui.fill(1, 1, 35, 1, ".", attrs=Attr.DIM)
            self.assertEqual(ui.text(2, 2, "A海", attrs=Attr.BOLD | Attr.ITALIC), 3)
            ui.line(4, 14, 30, 18)
            ui.progress(2, 6, 36, 0.65)
            frame = ui.render()
            self.assertIsInstance(frame, bytes)
            self.assertEqual(ui.render(), b"")
            ui.invalidate()
            self.assertEqual(ui.render(), frame)
            ui.resize(20, 5)
            self.assertEqual((ui.width, ui.height), (20, 5))
            self.assertTrue(ui.render())
        self.assertIn("A海".encode(), frame)
        ui.close()
        with self.assertRaises(RuntimeError):
            ui.render()

    def test_text(self):
        with Tidal(16, 2) as ui:
            self.assertEqual(ui.measure("e\u0301海"), 3)
            self.assertEqual(ui.text(0, 0, "A海", max_width=2), 1)
            self.assertEqual(ui.text(15, 1, "海"), 0)
            self.assertEqual(ui.text(100, 0, "offscreen"), 0)
            self.assertEqual(ui.text(0, 1, b"\x00\x1b]X\x07\xff"), 6)
            frame = ui.render()
            self.assertIn(b"]X", frame)
            for control in (b"\0", b"\x1b]", b"\x07", b"\xff"):
                self.assertNotIn(control, frame)

    def test_limits_and_ownership(self):
        for size in ((0, 1), (1, 8193), (1024, 1025)):
            with self.assertRaises(ValueError):
                Tidal(*size)
        with Tidal(10, 2) as ui:
            for fn in (lambda: ui.text(-1, 0, "x"),
                       lambda: ui.clear(1 << 24),
                       lambda: ui.resize(1 << 34, 4),
                       lambda: ui.text(0, 0, "x", attrs=64),
                       lambda: ui.fill(0, 0, 1, 1, "ab"),
                       lambda: ui.measure("海" * 350000),
                       lambda: ui.progress(0, 0, 4, float("nan"))):
                with self.assertRaises(ValueError):
                    fn()
            with self.assertRaises(TypeError):
                copy.copy(ui)
            with ThreadPoolExecutor(1) as pool:
                with self.assertRaises(RuntimeError):
                    pool.submit(ui.close).result()
            self.assertTrue(ui.render())


    def test_color_modes_persist_and_invalidate(self):
        with Tidal(8, 2, mode="mono") as ui:
            ui.text(0, 0, "海")
            self.assertEqual(ui.mode, Mode.MONO)
            self.assertNotIn(b"38;", ui.render())
            ui.set_mode(Mode.INDEXED)
            self.assertIn(b"38;5;", ui.render())
            ui.set_mode("indexed")
            self.assertEqual(ui.render(), b"")
            ui.resize(9, 3)
            self.assertIn(b"38;5;", ui.render())
            ui.set_mode("rgb")
            self.assertIn(b"38;2;", ui.render())
            with self.assertRaises(ValueError):
                ui.set_mode("bw")
            with self.assertRaises(TypeError):
                ui.set_mode(True)
        with self.assertRaises(RuntimeError):
            ui.set_mode("rgb")

    def test_batch_matches_direct_and_can_be_reused(self):
        with Tidal(24, 4) as ui:
            ui.fill(0, 0, 24, 4, ".")
            ui.text(2, 0, "潮汐", attrs=Attr.BOLD)
            ui.text(3, 1, b"a\0b")
            ui.line(14, 8, 43, 9)
            ui.progress(0, 3, 16, .5)
            expected = ui.render()
            ui.clear()
            with ui.commands() as cmds:
                cmds.fill(0, 0, 24, 4, ".").text(2, 0, "潮汐", attrs=Attr.BOLD)
                cmds.text(3, 1, b"a\0b")
                cmds.line(14, 8, 43, 9)
                cmds.progress(0, 3, 16, .5)
            self.assertEqual(ui.render(), b"")
            self.assertEqual(len(cmds), 5)
            ui.invalidate()
            ui.batch(cmds)
            self.assertEqual(ui.render(), expected)
            ui.batch([dict(op="text", x=2, y=1, value="hello")])
            self.assertIn(b"hello", ui.render())

    def test_batch_rollback_and_limits(self):
        with Tidal(80, 30) as ui:
            ui.render()
            with self.assertRaises(ValueError):
                with ui.commands() as cmds:
                    cmds.text(0, 0, "ignored")
                    cmds.fill(-1, 1, 2, 3)
            self.assertEqual(ui.render(), b"")
            with self.assertRaises(ValueError):
                ui.batch([dict(op="text", x=0, y=0, value="ignored"), dict(op="bad")])
            with self.assertRaises(ValueError):
                Batch().text(0, 0, b"X" * 1048576).text(0, 0, "8")
            with self.assertRaises(ValueError):
                ui.batch([dict(op="fill", x=0, y=0, width=80, height=30, ch="*")] * 7000)
            with self.assertRaises(ValueError):
                ui.batch([dict(op="text", x=0, y=0, value="x")] * 16385)
            self.assertEqual(ui.render(), b"")

    def test_streaming_decoder(self):
        d = Decoder()
        self.assertEqual(d.feed(b"\x1b"), [])
        self.assertEqual(d.timeout(), [KeyEvent("escape")])
        self.assertEqual(d.feed(b"\x1b[1;5D"), [KeyEvent("left", ctrl=True)])
        self.assertEqual(d.feed(b"\x1b[<0;4;5M"), [MouseEvent("left", "press", 3, 4)])
        self.assertEqual(d.feed(b"\x1b[I\x1b[O"), [FocusEvent(True), FocusEvent(False)])
        data = "猫".encode()
        self.assertEqual(d.feed(data[:2]), [])
        self.assertEqual(d.feed(data[2:]), [KeyEvent("char", "猫")])
        self.assertEqual(d.feed(b"\x03"), [KeyEvent("char", "c", ctrl=True)])
        with self.assertRaises(TypeError):
            d.feed("str")
        with self.assertRaises(ValueError):
            d.feed(b"A" * 65537)
        with ThreadPoolExecutor(1) as pool:
            with self.assertRaises(RuntimeError):
                pool.submit(d.reset).result()

    def test_paste_stays_inert_and_recovers(self):
        d = Decoder(max_paste_bytes=5)
        self.assertEqual(d.feed(b"\x1b[200~\x03\x1b["), [])
        self.assertEqual(d.timeout(), [])
        self.assertEqual(d.feed(b"abc\x1b[20"), [])
        self.assertEqual(d.feed(b"1~Q"), [PasteEvent(b"\x03\x1b[ab", True), KeyEvent("char", "Q")])
        self.assertEqual(d.feed(b"\x1b[200~a"), [])
        d.reset()
        self.assertEqual(d.feed(b"\x1b[200~\xff\x1b[201~")[0].text, "\ufffd")


def rgba_png(width, height, pixels):
    def chunk(tag, payload):
        return (struct.pack(">I", len(payload)) + tag + payload
                + struct.pack(">I", zlib.crc32(tag + payload)))

    header = struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)
    stride = width * 4
    rows = b"".join(b"\0" + pixels[i:i + stride] for i in range(0, len(pixels), stride))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header)
            + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))


class TestStyle(unittest.TestCase):
    def test_oklch_rgb_round_trip(self):
        red = Oklch.from_rgb(0xff0000)
        self.assertAlmostEqual(red.l, 0.62795536, places=7)
        self.assertAlmostEqual(red.c, 0.25768331, places=7)
        self.assertAlmostEqual(red.h, 29.233885, places=5)
        for rgb in (0, 0x808080, 0xffffff, 0xff0000, 0xff00, 0xff, 0x112233):
            color = Oklch.from_rgb(rgb)
            self.assertTrue(color.in_gamut())
            self.assertEqual(color.to_rgb(), rgb)
            if rgb in (0, 0x808080, 0xffffff):
                self.assertEqual((color.c, color.h), (0.0, 0.0))
        with self.assertRaises(AttributeError):
            red.h = 90

    def test_oklch_boundary_and_wrapping(self):
        self.assertAlmostEqual(Oklch.max_chroma(0.6, 90), 0.12261436, places=7)
        for hue in (-630, 90, 450):
            color = Oklch(0.6, 0.2, hue)
            self.assertFalse(color.in_gamut())
            self.assertEqual(color.to_rgb(), 0x9d7c00)
            self.assertTrue(replace(color, c=Oklch.max_chroma(color.l, hue)).in_gamut())
        # Near blue, a single hue can leave and re-enter sRGB.
        blue = Oklch.from_rgb(0x0000ff)
        self.assertGreater(blue.c, Oklch.max_chroma(blue.l, blue.h))
        self.assertTrue(blue.in_gamut())
        gap = replace(blue, c=0.28)
        self.assertFalse(gap.in_gamut())
        self.assertEqual(gap.to_rgb(), 0x0031e5)

    def test_oklch_nonfinite_components(self):
        for value in (math.nan, math.inf, -math.inf):
            for color in (Oklch(value, 0, 0), Oklch(0.5, value, 0), Oklch(0.5, 0, value)):
                self.assertFalse(color.in_gamut())
            self.assertEqual(Oklch(value, 0.2, 90).to_rgb(), 0)
            self.assertEqual(Oklch(0.5, value, 90).to_rgb(), 0x636363)
            self.assertEqual(Oklch(0.5, 0.1, value).to_rgb(), Oklch(0.5, 0.1, 0).to_rgb())
            self.assertEqual(Oklch.max_chroma(value, 90), 0.0)
            self.assertEqual(Oklch.max_chroma(0.5, value), Oklch.max_chroma(0.5, 0))
        self.assertEqual(Oklch(2, 0, 0).to_rgb(), 0xffffff)
        self.assertEqual(Oklch(0.5, -1, 90).to_rgb(), 0x636363)

    def test_indexed_color_matches_renderer(self):
        self.assertEqual(indexed_color(0), IndexedColor(16, 0))
        self.assertEqual(indexed_color(0xffffff), IndexedColor(231, 0xffffff))
        self.assertEqual(indexed_color(0x0d0d0d), IndexedColor(232, 0x080808))
        with Tidal(1, 1, mode="indexed") as ui:
            source = 0x69e1e5
            mapped = indexed_color(source)
            ui.text(0, 0, "A", fg=source)
            self.assertIn(f"38;5;{mapped.index};".encode(), ui.render())
            self.assertEqual(contrast_ratio(source, mapped.color, Mode.INDEXED), 1)

    def test_color_component_types(self):
        for invalid in (True, None, "90"):
            with self.assertRaises(TypeError):
                Oklch(0.5, invalid, 0)
            with self.assertRaises(TypeError):
                Oklch.max_chroma(0.5, invalid)
        for convert in (Oklch.from_rgb, indexed_color):
            with self.assertRaises(TypeError):
                convert(True)
            for rgb in (-1, 0x1000000):
                with self.assertRaises(ValueError):
                    convert(rgb)

    def test_palette(self):
        black, white = 0, 0xFFFFFF
        self.assertEqual(contrast_ratio(black, white), 21)
        self.assertEqual(contrast_ratio(0x111111, 0x121212, "indexed"), 1)
        self.assertIsNone(contrast_ratio(black, white, Mode.MONO))
        self.assertEqual(ink(0x202030, black, white), white)
        self.assertEqual(ink(0x202030, black, white, "mono"), black)
        self.assertEqual(ink(white, 0x111111, 0x121212, Mode.INDEXED), 0x111111)
        self.assertEqual(color_scale([black, white], 3), [black, 0x636363, white])
        stops = [0x2A4251, 0xED1C18, 0xF0D3A8]
        self.assertEqual(color_scale(iter(stops), 5)[::2], stops)
        self.assertEqual(color_scale(stops, 1), stops[:1])
        self.assertEqual(color_scale([stops[0]], 65536), stops[:1] * 65536)

    def test_scrolled_details(self):
        scale = color_scale([0x17546B, 0xFFB441], 101)
        details = "Drive 2\nBack up data today"
        self.assertEqual(wrapped_height(details, 12), 3)
        self.assertEqual(wrapped_height(details, 12, max_rows=2), 2)
        for mode in Mode:
            def draw(ui):
                bg = scale[85]
                fg = ink(bg, 0, 0xFFFFFF, ui.mode)
                ui.text(0, 0, "85%", bg=bg, fg=fg, attrs=Attr.BOLD)
                self.assertEqual(ui.wrapped_text(0, 1, 12, 2, details, offset=1), 2)
            with TestScreen(12, 3, draw, lambda e: None, mode=mode) as screen:
                screen.assert_snapshot("85%         \nBack up data\ntoday       ")
                cell = screen.cell_at(1, 0)
                self.assertEqual((cell.bg, cell.attrs), (scale[85], Attr.BOLD))
                if mode != Mode.MONO:
                    self.assertGreaterEqual(contrast_ratio(cell.bg, cell.fg, mode), 4.5)

    def test_wrap_clip_and_glyphs(self):
        label = "a   b\r\n\r👩‍💻e\u0301\n海\r"
        self.assertEqual(wrapped_height(label, 3, wrap="glyph"), 5)
        for wrap in ("word", "glyph"):
            self.assertEqual(wrapped_height("海\r\n", 1, wrap=wrap), 1)
        self.assertEqual(wrapped_height("", 4), 0)
        self.assertEqual(wrapped_height(label, 0), 0)
        self.assertEqual(wrapped_height(label, 2, 0), 0)
        with Tidal(4, 5) as ui:
            ui.fill(0, 0, 4, 5, "#")
            self.assertEqual(ui.wrapped_text(1, 0, 10, 9, label.encode(), wrap="glyph",
                                             fg=0x102030, attrs=Attr.UNDERLINE), 5)
            self.assertEqual(ui.snapshot(), "#a  \n# b#\n####\n#👩‍💻e\u0301\n#海#")
            self.assertEqual(ui.cell_at(3, 3).attrs, Attr.UNDERLINE)
            self.assertEqual(ui.cell_at(3, 3).fg, 0x102030)
            self.assertEqual(ui.wrapped_text(0, 0, 1, 5, "海\r\n", wrap="glyph"), 1)
            self.assertEqual(ui.cell_at(0, 0).text, "…")
            before = ui.snapshot()
            self.assertEqual(ui.wrapped_text(0, 0, 3, 2, label, offset=0xFFFFFFFF), 0)
            self.assertEqual(ui.wrapped_text(4, 0, 3, 2, label), 0)
            self.assertEqual(ui.snapshot(), before)
        with self.assertRaises(RuntimeError):
            ui.wrapped_text(0, 0, 1, 1, label)

    def test_style_limits(self):
        for stops, size in (([], 1), ([0] * 257, 1), ([0], 0), ([0], 65537), ([-1], 1)):
            with self.assertRaises(ValueError):
                color_scale(stops, size)
        for mode in (True, "gray", -1):
            with self.assertRaises((ValueError, TypeError)):
                contrast_ratio(0, 1, mode)
        with self.assertRaises(ValueError):
            ink(0, 1, 0x1000000)
        with self.assertRaises(ValueError):
            wrapped_height("x", 8193)
        with self.assertRaises(ValueError):
            wrapped_height("x", 1, 2**32)
        with Tidal(2, 1) as ui:
            for data, wrap in (("海" * 350000, "word"), ("x", "character")):
                with self.assertRaises(ValueError):
                    wrapped_height(data, 2, wrap=wrap)
                with self.assertRaises(ValueError):
                    ui.wrapped_text(0, 0, 2, 1, data, wrap=wrap)
            with self.assertRaises(ValueError):
                ui.wrapped_text(0, 0, 2, 1, "x", offset=2**32)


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

    def test_split_selection_at_absolute_pointer_and_resize(self):
        with DiffView(self.patch.encode(), split=True) as diff, Tidal(84, 8) as ui:
            self.assertFalse(diff.select_at(6, 5))
            pane = ui.view(1, 1, 82, 6)
            diff.draw(pane, 1, 1)
            self.assertEqual(diff.info, DiffInfo(1, 1, 1, 1, 4, 0, 0, True, 0))
            self.assertFalse(diff.select_at(1, 5))
            self.assertTrue(diff.select_at(6, 5))
            self.assertEqual(diff.info.selected, 2)
            self.assertTrue(diff.select_at(79, 5))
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


class TestDocument(unittest.TestCase):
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


class TestCells(unittest.TestCase):
    def test_inspect_original_clusters_and_style(self):
        family = "👨‍👩‍👧‍👦"
        style = (0x102030, 0x405060, Attr.BOLD | Attr.ITALIC)
        for mode in Mode:
            with self.subTest(mode=mode), Tidal(6, 1, mode=mode) as ui:
                ui.text(0, 0, "e\u0301海" + family, fg=style[0], bg=style[1], attrs=style[2])
                self.assertEqual(ui.cell_at(0, 0), Cell("e\u0301", 1, *style))
                self.assertEqual(ui.cell_at(1, 0), Cell("海", 2, *style))
                self.assertEqual(ui.cell_at(2, 0), Cell("", 0, *style))
                saved = ui.cell_at(3, 0)
                self.assertEqual(saved, Cell(family, 2, *style))
                self.assertIsInstance(saved.attrs, Attr)
                self.assertIsNone(ui.cell_at(6, 0))
                self.assertIsNone(ui.cell_at(0, 1))
                self.assertIn(family.encode(), ui.render())
                self.assertEqual(ui.cell_at(3, 0), saved)
                self.assertEqual(ui.render(), b"")
                ui.clear()
            self.assertEqual(saved.text, family)
            with self.assertRaises(RuntimeError):
                ui.cell_at(0, 0)

    def test_cursor(self):
        with Tidal(4, 2) as ui:
            self.assertIsNone(ui.text_cursor)
            ui.set_text_cursor(3, 1)
            for x, y in ((0, 2), (4, 0), (-1, 0)):
                with self.assertRaises(ValueError):
                    ui.set_text_cursor(x, y)
                self.assertEqual(ui.text_cursor, (3, 1))
            ui.clear_text_cursor()
            self.assertIsNone(ui.text_cursor)
            ui.set_text_cursor(0, 0)
            ui.clear()
            self.assertIsNone(ui.text_cursor)

    def test_inspect_editor_without_committing_frame(self):
        with TextArea("a海") as editor:
            def handle(event):
                editor.handle(event)
                return Action.REDRAW

            with TestScreen(8, 2, editor.draw, handle) as screen:
                self.assertEqual(screen.text_cursor, (3, 0))
                self.assertFalse(screen.cell_at(1, 0).attrs & Attr.REVERSE)
                screen.send(KeyEvent("left", shift=True))
                self.assertEqual(screen.text_cursor, (1, 0))
                self.assertTrue(screen.cell_at(1, 0).attrs & Attr.REVERSE)
                self.assertEqual(screen.cell_at(2, 0).width, 0)
                self.assertIn("海".encode(), screen.render())

    def test_ansi_style_policy_and_reset(self):
        line = "\x1b[1;7;38;2;17;34;51;48;2;68;85;102m海\x1b[0mX"
        base = Attr.ITALIC
        for policy, style in (
            ("all", (0x112233, 0x445566, base | Attr.BOLD | Attr.REVERSE)),
            ("foreground", (0x112233, 34, base | Attr.BOLD)),
            ("plain", (12, 34, base)),
        ):
            with self.subTest(policy=policy), Tidal(4, 1) as ui:
                self.assertEqual(ui.ansi_width(line), 3)
                self.assertEqual(ui.ansi_line(0, 0, line, colors=policy, fg=12, bg=34, attrs=base), 3)
                self.assertEqual(ui.cell_at(0, 0), Cell("海", 2, *style))
                self.assertEqual(ui.cell_at(2, 0), Cell("X", 1, 12, 34, base))

    def test_ansi_filter_and_clip(self):
        data = b"\x1b]8;;https://example.test\x07link\x1b]8;;\x07\x00\x1b[2J\xff\nnext"
        with Tidal(7, 1) as ui:
            self.assertEqual(ui.ansi_width(data), 5)
            self.assertEqual(ui.ansi_line(0, 0, data), 5)
            self.assertEqual(ui.snapshot(), "link\ufffd  ")
            frame = ui.render()
            self.assertNotIn(b"example.test", frame)
            self.assertNotIn(b"\x1b]8", frame)
            line = "\x1b[32m海\te\x1b[31m\u0301👩‍💻"
            self.assertEqual(ui.ansi_width(line), 7)
            self.assertEqual(ui.ansi_width(line, tab_stop=0), 6)
            self.assertEqual(ui.ansi_line(0, 0, line, scroll=1, max_width=5), 5)
            self.assertEqual(ui.snapshot(), "   e\u0301   ")
            self.assertEqual(ui.cell_at(0, 0).fg, 0x00CD00)
            self.assertEqual(ui.cell_at(3, 0).fg, 0x00CD00)
            self.assertEqual(ui.cell_at(4, 0).fg, 0xCD0000)

    def test_ansi_limits(self):
        with Tidal(2, 1) as ui:
            self.assertEqual(ui.ansi_width(b""), 0)
            self.assertEqual(ui.ansi_line(0, 0, ""), 0)
            for options in (dict(scroll=-1), dict(colors="rgb"), dict(max_width=-1),
                            dict(attrs=64), dict(tab_stop=256), dict(fg=0x1000000)):
                with self.assertRaises(ValueError):
                    ui.ansi_line(0, 0, "X", **options)
            with self.assertRaises(TypeError):
                ui.ansi_width(1)
            with self.assertRaises(ValueError):
                ui.ansi_width("X", tab_stop=-1)
            for value in (b"x" * (2**20 + 1), "海" * 350000):
                with self.assertRaises(ValueError):
                    ui.ansi_line(0, 0, value)
                with self.assertRaises(ValueError):
                    ui.ansi_width(value)
            self.assertEqual(ui.snapshot(), "  ")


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


def legacy_app_api():
    """Exercise fallback on ABI 1 releases predating caller-owned slots."""
    api = MagicMock()
    del api.tidal_app_open_into
    del api.tidal_app_request_stop
    return patch("tidal._app_api", return_value=api)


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
    def test_ctrl_c_terminal(self):
        import subprocess
        from pathlib import Path

        # Give the child its own tiny terminal. Send bytes only after raw mode is active.
        script = r"""
import asyncio, fcntl, os, struct, termios
from tidal import Action, App, KeyEvent, PasteEvent
master, slave = os.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 3, 12, 0, 0))
os.dup2(slave, 0)
os.dup2(slave, 1)
before = termios.tcgetattr(slave)
def session(**options):
    seen = []
    def draw(ui):
        os.write(master, b"\x1b[200~\x03\x1b[201~\x03" + (b"q" if options else b""))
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
assert asyncio.run(asyncio.to_thread(session, quit_on_ctrl_c=False)) == [
    paste, KeyEvent("char", "c", ctrl=True), KeyEvent("char", "q")]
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


class TestGradient(unittest.TestCase):
    def test_spreads_and_device_axes(self):
        stops = [GradientStop(0, 0x00AA00), GradientStop(0.25, 0xFE1700, 100),
                 GradientStop(0.75, 0x0000EE), GradientStop(1, 0x555555)]
        for option, expected in [("pad", (0x00AA00, 255)), ("repeat", (0x0000EE, 255)),
                                 ("reflect", (0xFE1700, 100))]:
            g = Gradient((2, 1), (6, 1), stops, spread=option)
            self.assertEqual(g.sample(1, 3), expected)
        radial = Gradient((2, 1), (6, 1), stops, kind="radial")
        self.assertEqual(radial.sample(2, -2), (0x0000EE, 255))
        sweep = Gradient((2, 1), (6, 1), stops, kind="sweep")
        self.assertEqual(sweep.sample(2, 1), (0x00AA00, 255))
        self.assertEqual(sweep.sample(2, 4), (0xFE1700, 100))
        self.assertEqual(sweep.sample(2, -4), (0x0000EE, 255))

    def test_stop_copy_hard_edges_and_alpha(self):
        stops = [GradientStop(0.5, 0xFF0000), GradientStop(0.5, 0x00FFFF)]
        start = [0, 0]
        g = Gradient(start, (4, 0), iter(stops))
        stops.clear()
        start[0] = 1
        self.assertEqual(g.start, (0, 0))
        self.assertEqual(g.sample(1, 0), (0xFF0000, 255))
        self.assertEqual(g.sample(2, 0), (0x00FFFF, 255))
        with self.assertRaises(AttributeError):
            g.stops[0].alpha = 0
        fade = Gradient((0, 0), (1, 0), [GradientStop(0, 0xFF0000, 0), GradientStop(1, 0xFFFFFF)])
        self.assertEqual(fade.sample(0.5, 0), (0xFFFFFF, 128))
        with PixelSurface(1, 1) as image:
            image.clear()
            image.paint_rect(0, 0, 1, 1, fade, alpha=128)
            self.assertEqual(image.color_at(0, 0), 0x404040)

    def test_paths_and_clip_share_pixel_center_samples(self):
        g = Gradient((0, 0), (8, 0), [GradientStop(0, 0x00FF00), GradientStop(1, 0x0000FF)])
        ops = [P.move(0, 0), P.line(4, 0), P.line(4, 4), P.line(0, 4), P.close()]
        shift = Transform().translate(2, 2)
        with PixelSurface(8, 8) as image, VectorPath(ops) as path:
            image.clear()
            with image.clip(2, 2, 4, 4):
                image.paint_rect(0, 0, 8, 8, g, radius=1)
            self.assertEqual(image.color_at(1, 3), 0)
            self.assertEqual(image.color_at(3, 3), g.sample(3.5, 3.5)[0])
            reference = image.rgb()
            image.clear()
            image.fill_gradient(path, g, transform=shift, rule=FillRule.NON_ZERO)
            self.assertEqual(image.rgb(), reference)
            image.clear()
            image.stroke_gradient(path, g, transform=shift, width=2)
            self.assertEqual(image.color_at(1, 3), g.sample(1.5, 3.5)[0])
            self.assertEqual(image.color_at(3, 3), 0)

    def test_invalid_descriptors_and_draws(self):
        stops = [GradientStop(0, 0), GradientStop(1, 1)]
        for args in ((math.nan, 0), (-1, 0), (1.1, 1), (0, 0x1000000), (0, 1, 256)):
            with self.assertRaises(ValueError):
                GradientStop(*args)
        for invalid in ([], stops[:1], stops[::-1], stops[:1] * 17):
            with self.assertRaises(ValueError):
                Gradient((0, 0), (1, 0), invalid)
        for end in ((math.inf, 1), (1, 2**21), (1 + 2**-26, 0)):
            with self.assertRaises(ValueError):
                Gradient((1, 0), end, stops)
        for options in (dict(kind="angle"), dict(spread="mirror")):
            with self.assertRaises(ValueError):
                Gradient((0, 0), (1, 0), stops, **options)
        with self.assertRaises(TypeError):
            Gradient((0, 0), (1, 0), [stops[0], (1, 0)])
        g = Gradient((0, 0), (1, 0), stops)
        with PixelSurface(2, 2) as image, VectorPath([P.move(0, 0), P.line(2, 2)]) as path:
            image.clear(0x123456)
            before = image.rgb()
            with self.assertRaises(ValueError):
                image.stroke_gradient(path, g, width=0)
            with self.assertRaises(TypeError):
                image.fill_gradient(path, 1)
            with self.assertRaises(ValueError):
                image.paint_rect(0, 0, 2, 2, g, alpha=256)
            path.close()
            with self.assertRaisesRegex(RuntimeError, "closed"):
                image.fill_gradient(path, g)
            self.assertEqual(image.rgb(), before)
        with self.assertRaisesRegex(RuntimeError, "closed"):
            image.paint_rect(0, 0, 2, 2, g)


class TestVectorPath(unittest.TestCase):
    def test_arc_direction_extrema_and_zero_sweep(self):
        t = Transform().translate(8, 8)
        for sign in (1, -1):
            with VectorPath([P.arc(0, 0, 6, 4, 0, sign * math.pi / 2)]) as path:
                y = 8 + sign * 4
                self.assertEqual(path.bounds(transform=t), PathBounds(8, min(8, y), 14, max(8, y)))
                self.assertEqual(path.nearest(8, y, transform=t).distance, 0)
                self.assertTrue(path.contains_stroke(14, 8, transform=t))
        start = P.arc(3, 4, 2, 1, 0, 0)
        with VectorPath([start]) as path:
            self.assertIsNone(path.bounds())
        with VectorPath([P.move(0, 4), start]) as path:
            self.assertEqual(path.bounds(), PathBounds(0, 4, 5, 4))

    def test_arc_starts_contours_and_fills_a_ring(self):
        ring = [P.arc(8, 8, 7, 6, 0, math.tau), P.close(),
                P.arc(8, 8, 2, 2, math.pi, -math.tau), P.close()]
        paint = Gradient((0, 0), (16, 0), [GradientStop(0, 0xFF0000), GradientStop(1, 0x0000FF)])
        with VectorPath(ring) as path, PixelSurface(16, 16) as image:
            self.assertEqual(path.bounds(), PathBounds(1, 2, 15, 14))
            self.assertTrue(path.contains(12, 8))
            self.assertFalse(path.contains(8, 8))
            image.clear()
            image.fill_gradient(path, paint)
            self.assertEqual(image.color_at(8, 8), 0)
            self.assertEqual(image.color_at(12, 8), paint.sample(12.5, 8.5)[0])

    def test_invalid_arcs(self):
        for arc in (P.arc(0, 0, 0, 1, 0, 1), P.arc(0, 0, 1, -1, 0, 1),
                    P.arc(0, 0, 1, 1, math.nan, 1), P.arc(0, 0, 1, 1, 0, -7),
                    P.arc(2**20, 0, 1, 1, 0, math.pi)):
            with self.assertRaises(ValueError):
                VectorPath([arc])
        with self.assertRaises(TypeError):
            VectorPath([P.arc(0, 0, 1, 1, 0, True)])

    def test_transform_positions_displacements_and_inverse(self):
        t = Transform(0, 2, -4, 0, 7, -3)
        self.assertEqual(t.point(4, 2), (-1, 5))
        self.assertEqual(t.vector(4, 2), (-8, 8))
        back = t.inverse()
        self.assertEqual(back.point(-1, 5), (4, 2))
        self.assertEqual(back.vector(-8, 8), (4, 2))
        self.assertEqual(Transform().scale(2**-20).inverse(), Transform().scale(2**20))
        for invalid in (Transform().scale(0), Transform(1, 1, 1, 1 + 2**-30),
                        Transform().scale(2**-21), Transform(a=0.5, tx=2**20)):
            with self.assertRaises(ValueError):
                invalid.inverse()
        for call in (lambda: t.point(math.nan, 1), lambda: t.point(0, -2**18),
                     lambda: t.vector(0, 2**20), lambda: t.vector(0, math.inf)):
            with self.assertRaises(ValueError):
                call()
        with self.assertRaises(TypeError):
            t.point(True, 0)

    def test_nearest_uses_device_distance_and_explicit_close(self):
        t = Transform(a=2, tx=-1, ty=3)
        ops = [P.move(100, 100), P.move(0, 0), P.line(2, 0), P.line(2, 2)]
        with VectorPath(ops) as path:
            self.assertEqual(path.bounds(transform=t), PathBounds(-1, 3, 3, 5))
            self.assertEqual(path.nearest(1, 4, transform=t), PathNearest(1, 3, 1, 0.5, 0))
        with VectorPath(ops + [P.close(), P.move(4, -1), P.line(4, -1)]) as path:
            self.assertEqual(path.nearest(1, 4, transform=t), PathNearest(1, 4, 0, 0.5, 2))
            self.assertEqual(path.nearest(3, 3, transform=t).segment, 0)  # Shared endpoint.
            self.assertEqual(path.nearest(7, 1, transform=t), PathNearest(7, 2, 1, 0, 3))
            nearest = path.nearest(0, 4, transform=t)
            self.assertAlmostEqual(nearest.t, 0.7, places=14)
            self.assertAlmostEqual(nearest.distance, math.sqrt(0.2), places=14)
            self.assertEqual(path.nearest(3, 4, transform=Transform().scale(0)), PathNearest(0, 0, 5, 0, 0))
            box = path.bounds(transform=t, stroke_width=1.5)
        self.assertEqual(box, PathBounds(-1.75, 1.25, 7.75, 5.75))
        self.assertTrue(box.contains(box.max_x, box.min_y))
        self.assertFalse(box.contains(box.min_x, box.max_y + 0.001))
        with self.assertRaises(RuntimeError):
            path.nearest(0, 0)
        with self.assertRaises(RuntimeError):
            path.bounds()

    def test_bounds_precision_empty_paths_and_rejected_queries(self):
        with VectorPath([P.move(30, 40), P.close()]) as empty:
            self.assertIsNone(empty.nearest(30, 40))
            self.assertIsNone(empty.bounds())
            self.assertIsNone(empty.bounds(stroke_width=16384))
        with VectorPath([P.move(0, 0), P.line(2**20, 0)]) as path:
            box = path.bounds(stroke_width=1/32)
            self.assertEqual(box.max_x, 2**20 + 1/64)  # Lost if narrowed to float32.
            self.assertTrue(box.contains(box.max_x, 0))
            for width in (-1, 1e-50, 16385, math.inf, math.nan):
                with self.assertRaises(ValueError):
                    path.bounds(stroke_width=width)
            for call in (lambda: path.bounds(transform=Transform(tx=1)),
                         lambda: path.nearest(0, 0, transform=Transform(tx=1)),
                         lambda: path.nearest(0, 2**21)):
                with self.assertRaises(ValueError):
                    call()
            with self.assertRaises(TypeError):
                path.bounds(stroke_width=False)
            with self.assertRaises(TypeError):
                path.nearest(0, 0, transform=1)
            with ThreadPoolExecutor(1) as pool, self.assertRaises(RuntimeError):
                pool.submit(path.bounds).result()
            self.assertEqual(path.bounds(), PathBounds(0, 0, 2**20, 0))

    def test_curves_holes_and_reuse(self):
        ops = [P.move(3, 3), P.line(17, 3), P.quadratic(23, 4, 19, 13),
               P.cubic(17, 18, 2, 19, 3, 3), P.close(),
               P.move(7, 7), P.line(11, 7), P.line(11, 10), P.line(7, 10), P.close()]
        t = Transform().scale(1.5, 1.25).translate(4, 2)
        self.assertEqual(t, Transform(1.5, 0, 0, 1.25, 4, 2))
        with VectorPath(iter(ops), tolerance=0.125) as path:
            ops.clear()
            self.assertFalse(path.contains(17, 12, transform=t))
            self.assertTrue(path.contains(17, 12, transform=t, rule=FillRule.NON_ZERO))
            self.assertTrue(path.contains_stroke(9, 6, transform=t, width=1.75))
            snap = path.nearest(32, 17, transform=t)
            self.assertTrue(path.bounds(transform=t).contains(snap.x, snap.y))
            self.assertTrue(path.contains_stroke(snap.x, snap.y, transform=t, width=0.5))
            with PixelSurface(48, 32) as image:
                image.clear(0x172330)
                image.fill_path(path, 0x64CED3, transform=t, alpha=178)
                pixels = image.rgb()
                hole = (12 * 48 + 17) * 3
                self.assertEqual(pixels[hole:hole + 3], bytes.fromhex("172330"))
                self.assertNotEqual(pixels[:3], pixels[hole - 15:hole - 12])
                image.stroke_path(path, 0xFFDF97, transform=t, width=1.75, alpha=211)
                self.assertNotEqual(pixels, image.rgb())
            with PixelSurface(2, 2) as other:
                other.resize(48, 32)
                other.fill_path(path, 0xFFFFFF, transform=t, rule=FillRule.NON_ZERO)
                self.assertEqual(other.rgb()[hole:hole + 3], bytes([255] * 3))
                self.assertTrue(path.contains(4, 4))

    def test_clip_transform_and_open_contour(self):
        ops = [P.move(0, 0), P.line(4, 0), P.line(4, 4)]
        base = Transform().scale(2)
        t = base.rotate(math.pi / 2).translate(10, 1)
        self.assertEqual(t, base.then(Transform().rotate(math.pi / 2).translate(10, 1)))
        self.assertEqual(base, Transform(a=2, d=2))
        with VectorPath(ops) as path, PixelSurface(12, 12) as image:
            self.assertTrue(path.contains(8, 7, transform=t))
            self.assertFalse(path.contains_stroke(6, 5, transform=t))
            self.assertTrue(path.contains_stroke(10, 0.5, transform=t, width=2))
            self.assertFalse(path.contains_stroke(11.5, 6, transform=t, width=2))
            with VectorPath(ops + [P.close()]) as closed:
                self.assertTrue(closed.contains_stroke(6, 5, transform=t))
            with image.clip(0, 0, 2, 2):
                image.fill_path(path, 0xFFFFFF, transform=t)
                image.stroke_path(path, 0xFFFFFF, transform=t)
                self.assertTrue(path.contains(8, 7, transform=t))
                self.assertEqual(path.nearest(10, 5, transform=t).distance, 0)
                self.assertTrue(path.bounds(transform=t).contains(10, 5))
            image.fill_path(path, 0xFFFFFF, transform=t, alpha=0)
            self.assertEqual(image.rgb(), bytes(12 * 12 * 3))
            image.fill_path(path, 0xFFFFFF, transform=t)
            self.assertIn(bytes([255] * 3), image.rgb())

    def test_invalid_path(self):
        move = P.move(0, 0)
        for commands in ([], [move] * 1025, [P.close()], [P.line(0, 1)],
                         [move, P.close(), P.line(2, 2)], [P.move(math.inf, 0)],
                         [move, P.quadratic(1, 1, 2**21, 0)], [P("move", (0,))],
                         [P("arc", ())], [P("unknown", ())], [move] + [P.quadratic(0, 10, 1, 1)] * 1023):
            with self.assertRaises(ValueError):
                VectorPath(commands)
        for value in (0.0009, 4097, math.nan):
            with self.assertRaises(ValueError):
                VectorPath([move], tolerance=value)
        for commands in ([move, "close"], [P.move(True, 0)]):
            with self.assertRaises(TypeError):
                VectorPath(commands)
        with self.assertRaises(ValueError):
            Transform(tx=math.nan)
        with self.assertRaises(ValueError):
            Transform().scale(1024).scale(1025)
        with self.assertRaises(TypeError):
            Transform().then(1)

    def test_errors_and_ownership(self):
        with PixelSurface(4, 4) as image:
            with VectorPath([P.move(1, 1), P.line(3, 3)]) as path:
                bad = Transform(tx=2**20)
                for call in (lambda: path.contains(1, 1, transform=bad),
                             lambda: image.fill_path(path, 1, transform=bad),
                             lambda: image.stroke_path(path, 1, width=0),
                             lambda: image.fill_path(path, 1, alpha=256),
                             lambda: path.contains_stroke(1, 1, width=16385),
                             lambda: path.contains(math.nan, 0)):
                    with self.assertRaises(ValueError):
                        call()
                self.assertEqual(image.rgb(), bytes(48))
                for call in (lambda: image.stroke_path(None, 1), lambda: image.fill_path(path, 1, rule=True),
                             lambda: path.contains(1, 0, transform=1), lambda: copy.copy(path)):
                    with self.assertRaises(TypeError):
                        call()
                with ThreadPoolExecutor(1) as pool:
                    with self.assertRaises(RuntimeError):
                        pool.submit(path.close).result()
                image.stroke_path(path, 0xFFFFFF)
                self.assertNotEqual(image.rgb(), bytes(48))
            path.close()
            with self.assertRaises(RuntimeError):
                path.contains(1, 1)
            with self.assertRaises(RuntimeError):
                image.fill_path(path, 1)


class TestImageViewport(unittest.TestCase):
    def test_bounds_and_double_precision(self):
        view = ImageViewport(200, 100, 400, 400)
        self.assertEqual((view.source_width, view.source_height, view.width, view.height),
                         (200, 100, 400, 400))
        self.assertEqual((view.center_x, view.center_y, view.zoom, view.scale), (100, 50, 1, 2))
        self.assertEqual(view.project(0.5, 0.5), (1, 101))
        self.assertEqual(view.unproject(-1, 0), (-0.5, -50))
        self.assertEqual(view.pixel_at(0, 100), (0, 0))
        self.assertIsNone(view.pixel_at(0, math.nextafter(100, 0)))
        self.assertEqual(view.pixel_at(399.5, math.nextafter(300, 0)), (199, 99))
        for point in ((400, 200), (-1, 101), (0, 300), (200, 400)):
            self.assertIsNone(view.pixel_at(*point))

        view = ImageViewport(900, 600, 300, 200)
        self.assertEqual(view.scale, 1 / 3)
        anchor = (119.4, 63.1)
        source = view.unproject(*anchor)
        for zoom in (5, 1.5, 20, 8192, 1):
            view.zoom_at(zoom, *anchor)
            for projected, original in zip(view.project(*source), anchor):
                self.assertAlmostEqual(projected, original, delta=1e-8)

    def test_changes_and_copy(self):
        view = ImageViewport(48, 32, 20, 20)
        original = copy.copy(view)
        self.assertIsNone(view.pixel_at(2, 1))
        self.assertEqual(view.pixel_at(10, 10), (24, 16))
        view.zoom_at(4, 10, 10)
        view.drag(2.5, -1.25)
        view.resize(22, 18)
        self.assertEqual(view.pixel_at(11, 9), (22, 16))
        self.assertEqual((view.center_x, view.center_y, view.zoom), (22.5, 16.75, 4))
        self.assertEqual((original.width, original.height, original.zoom), (20, 20, 1))
        view.move_to(12.123456789, 20)
        self.assertEqual((view.center_x, view.center_y), (12.123456789, 20))
        saved = copy.deepcopy(view)
        view.zoom_at(9000, 11, 9)
        self.assertEqual(view.zoom, 8192)
        view.reset()
        self.assertEqual((saved.center_x, saved.center_y, saved.zoom), (12.123456789, 20, 4))
        self.assertEqual((view.width, view.height, view.center_x, view.center_y, view.zoom),
                         (22, 18, 24, 16, 1))

    def test_invalid_geometry_is_atomic(self):
        for dims in ((0, 1, 1, 1), (1, 8193, 1, 1), (1, 1, 65536, 1), (1, 1, 1, 2**32 + 1)):
            with self.assertRaises(ValueError):
                ImageViewport(*dims)
        view = ImageViewport(8192, 8192, 65535, 65535)
        with self.assertRaises(AttributeError):
            view.zoom = 2
        for op, args in ((view.resize, (1, 0)), (view.move_to, (0, math.nan)),
                         (view.drag, (math.inf, 1)), (view.zoom_at, (2, 0, -2**20 - 1)),
                         (view.project, (math.nan, 0)), (view.unproject, (2**20 + 1, 0)),
                         (view.pixel_at, (0, -math.inf))):
            with self.assertRaises(ValueError):
                op(*args)
        self.assertEqual((view.center_x, view.center_y, view.zoom, view.width, view.height),
                         (4096, 4096, 1, 65535, 65535))
        with self.assertRaises(TypeError):
            view.zoom_at(True, 0, 0)

    def test_sampling_clip_negative_origin_and_alpha(self):
        view = ImageViewport(2, 1, 1, 1)
        with PixelSurface(2, 1) as source, PixelSurface(4, 4) as dest:
            source.pixel(1, 0, 0xC80000)
            with patch("ctypes.string_at", side_effect=AssertionError("unexpected copy")):
                dest.draw_view(source, view)
                dest.draw_view(source, view, x=1, sampling=Sampling.NEAREST)
            self.assertEqual(dest.rgb()[:6], bytes.fromhex("640000c80000"))
            view.resize(4, 4)
            dest.clear()
            dest.draw_view(source, view, sampling=Sampling.LINEAR)
            self.assertEqual(dest.rgb()[12:24:3], bytes([0, 50, 150, 200]))
            dest.clear()
            with dest.clip(0, 0, 2, 2):
                dest.draw_view(source, view, x=-1, alpha=128)
            dest.draw_view(source, view, alpha=0)
            self.assertEqual(dest.rgb(), bytes(15) + b"\x64" + bytes(32))
            self.assertEqual(source.rgb(), bytes.fromhex("000000c80000"))

    def test_draw_errors_and_lifetime(self):
        view = ImageViewport(2, 1, 2, 1)
        with PixelSurface(2, 1) as dest:
            with PixelSurface(2, 1) as source:
                source.clear(0xABCDEF)
                for options in (dict(alpha=256), dict(x=2**20 + 1), dict(y=-2**20 - 1)):
                    with self.assertRaises(ValueError):
                        dest.draw_view(source, view, **options)
                for options in (dict(x=0.5), dict(alpha=True), dict(sampling=1)):
                    with self.assertRaises(TypeError):
                        dest.draw_view(source, view, **options)
                with self.assertRaises(ValueError):
                    dest.draw_view(dest, view)
                with self.assertRaises(TypeError):
                    dest.draw_view(source, None)
                with ThreadPoolExecutor(1) as pool:
                    with self.assertRaises(RuntimeError):
                        pool.submit(dest.draw_view, source, view).result()
                source.resize(1, 1)
                with self.assertRaises(ValueError):
                    dest.draw_view(source, view)
            with self.assertRaises(RuntimeError):
                dest.draw_view(source, view)
            self.assertEqual(dest.rgb(), bytes(6))
            with PixelSurface(2, 1) as other:
                other.clear(0x123456)
                dest.draw_view(other, view)
            self.assertEqual(dest.rgb(), bytes.fromhex("123456123456"))
        self.assertEqual(view.pixel_at(1.5, 0.5), (1, 0))


class TestPixels(unittest.TestCase):
    def test_rgb_lifetime_and_resize(self):
        with PixelSurface(2, 1) as p:
            self.assertEqual(p.rgb(), bytes(6))
            data = bytearray(b"\0abcde")
            p.write_rgb(memoryview(data))
            saved = p.rgb()
            self.assertEqual(p.color_at(1, 0), 0x636465)
            with self.assertRaises((TypeError, ValueError)):
                p.color_at(True, 0)
            for x, y in ((-1, 0), (2, 0), (0, 1), (1 << 32, 0)):
                with self.assertRaises(ValueError):
                    p.color_at(x, y)
            data[:] = bytes(6)
            self.assertEqual(p.rgb(), saved)
            self.assertIs(p.copy_rgb(data), data)
            p.resize(2, 1)
            self.assertEqual(p.rgb(), saved)
            with self.assertRaises(ValueError):
                p.resize(8192, 8192)
            self.assertEqual(p.rgb(), saved)
            p.resize(1, 1)
            self.assertEqual(p.rgb(), bytes(3))
            self.assertEqual(p.color_at(0, 0), 0)
            with self.assertRaises(ValueError):
                p.color_at(1, 0)
        self.assertEqual(saved, b"\0abcde")
        self.assertEqual(data, saved)
        p.close()
        for operation in (p.rgb, p.clear, lambda: p.width, lambda: p.measure("a"), lambda: p.color_at(0, 0)):
            with self.assertRaises(RuntimeError):
                operation()

    def test_ownership(self):
        with PixelSurface(2, 1) as p, ThreadPoolExecutor(1) as pool:
            for fn in (copy.copy, copy.deepcopy, pickle.dumps):
                with self.assertRaises(TypeError):
                    fn(p)
            for fn in (p.rgb, p.close, lambda: p.pixel(1, 0, 1)):
                with self.assertRaises(RuntimeError):
                    pool.submit(fn).result()
            self.assertEqual(p.rgb(), bytes(6))

    def test_clips(self):
        with PixelSurface(3, 2) as p:
            with self.assertRaisesRegex(LookupError, "stop"):
                with p.clip(1, 0, 2, 2), p.clip(0, 1, 2, 1):
                    p.clear(0xFFFFFF)
                    with self.assertRaises(RuntimeError):
                        p.resize(3, 2)
                    with self.assertRaises(RuntimeError):
                        p.load_png(b"")
                    with self.assertRaises(RuntimeError):
                        p.write_rgb(bytes(18))
                    raise LookupError("stop")
            self.assertEqual(p.rgb(), bytes(12) + b"\xff" * 3 + bytes(3))
            with ExitStack() as clips:
                for _ in range(32):
                    clips.enter_context(p.clip(0, 0, 1, 1))
                with self.assertRaises(ValueError):
                    clips.enter_context(p.clip(0, 0, 1, 1))
            p.clear(0x010203)
            self.assertEqual(p.rgb(), b"\1\2\3" * 6)
            p.resize(1, 1)

    def test_composite_borrows_distinct_surfaces_and_snapshots_self(self):
        with PixelSurface(3, 1) as dst, PixelSurface(3, 1) as src:
            src.write_rgb(b"redskyice")
            with patch("ctypes.string_at", side_effect=AssertionError("unexpected copy")):
                dst.composite(src, 0, 0, 3, 1)
            src.clear()
            self.assertEqual(dst.rgb(), b"redskyice")
            dst.composite(dst, 1, 0, 3, 1)
            self.assertEqual(dst.rgb(), b"redredsky")
            src.close()
            with self.assertRaisesRegex(RuntimeError, "closed"):
                dst.composite(src, 0, 0, 3, 1)
            self.assertEqual(dst.rgb(), b"redredsky")

    def test_composite_mask_and_alpha(self):
        with PixelSurface(2, 1) as p, PixelSurface(1, 1) as layer:
            layer.pixel(0, 0, 0x123456)
            p.composite(layer, 0, 0, 2, 1)
            self.assertEqual(p.rgb(), bytes.fromhex("123456123456"))
            p.composite_rgb(bytes(3), 1, 1, 0, 0, 2, 1)
            p.mask(bytearray([0, 255, 128]), 3, 1, -1, 0, 0xFFFFFF)
            self.assertEqual(p.rgb(), bytes.fromhex("ffffff808080"))
            p.composite(p, 0, 0, 2, 1, alpha=0)
            self.assertEqual(p.rgb(), bytes.fromhex("ffffff808080"))

    def test_drawing_and_type(self):
        with PixelSurface(80, 32) as p:
            for draw, args, options in [
                (p.rect, (2, 2, 40, 20, 0xFFFFFF), dict(radius=4)),
                (p.border, (1, 1, 48, 22, 0xDECADE), dict(thickness=2)),
                (p.gradient, (0, 0, 80, 32, 0xABCDEF, 0x123456), {}),
                (p.shadow, (10, 10, 20, 10, 0xFFFFFF), dict(blur=3.5)),
                (p.glass, (0, 0, 80, 32), dict(blur=5)),
                (p.line, (-1, 0, 79, 30, 0xFFFFFF), dict(thickness=1.5)),
                (p.circle, (40, 16, 8, 0xFFFFFF), {}),
                (p.glow, (40, 16, 16, 0xFFFFFF), dict(alpha=190)),
            ]:
                with self.subTest(draw=draw.__name__):
                    p.clear()
                    draw(*args, **options)
                    self.assertTrue(any(p.rgb()))
            p.clear()
            style = dict(size=18, bold=True, tracking=0.5)
            width = p.measure("Sea", **style)
            self.assertGreater(width, 0)
            self.assertEqual(p.text(0, 0, b"Sea", **style), width)
            self.assertTrue(any(p.rgb()))

    def test_limits_do_not_wrap_or_mutate(self):
        for dims in ((0, 1), (1, 8193), (4096, 2049), (2**32 + 1, 1)):
            with self.assertRaises(ValueError):
                PixelSurface(*dims)
        with PixelSurface(2, 1) as p:
            for fn in (
                lambda: p.clear(0x1000000), lambda: p.pixel(1 << 32, 0, 0),
                lambda: p.pixel(0, 0, 1, alpha=256), lambda: p.pixel(0, 0, True),
                lambda: p.rect(float("nan"), 0, 1, 1, 0),
                lambda: p.line(1, 1, 2, float("inf"), 0),
                lambda: p.circle(1, 1, -1e-50, 0), lambda: p.glass(0, 0, 1, 1, blur=257),
                lambda: p.measure("海" * 1366), lambda: p.measure(b"\xff"),
                lambda: p.text(0, 0, "a", size=257), lambda: p.write_rgb(b"abc"),
                lambda: p.copy_rgb(bytes(6)), lambda: p.copy_rgb(bytearray(7)),
                lambda: p.composite_rgb(bytes(6), 1, 1, 0, 0, 2, 1),
                lambda: p.mask(bytes(1), 2, 1, 0, 0, 0), lambda: p.kitty(0, 1, 1),
                lambda: p.kitty(1, 8193, 1), lambda: p.remove_kitty(2**32 + 1),
            ):
                with self.subTest(line=fn.__code__.co_firstlineno):
                    with self.assertRaises((TypeError, ValueError)):
                        fn()
            self.assertEqual(p.rgb(), bytes(6))

    def test_png_replacement_is_atomic(self):
        png = rgba_png(2, 1, bytes.fromhex("ff000000ff0000ff"))
        with PixelSurface(1, 1) as p:
            p.load_png(memoryview(png), background=0x112233)
            self.assertEqual((p.width, p.height), (2, 1))
            saved = p.rgb()
            self.assertEqual(saved, bytes.fromhex("112233ff0000"))
            p.resize(1, 1)
            p.load_png_exact(png, background=0x112233)
            self.assertEqual((p.width, p.height, p.rgb()), (2, 1, saved))
            with self.assertRaises(PngError) as failure:
                p.load_png(png[:-3])
            self.assertEqual(failure.exception.status, PngStatus.INVALID)
            self.assertEqual((p.width, p.height, p.rgb()), (2, 1, saved))
            tall = rgba_png(1, 8193, b"\xff" * (4 * 8193))
            with self.assertRaises(PngError) as failure:
                p.load_png_exact(tall)
            self.assertEqual(failure.exception.status, PngStatus.TOO_LARGE)
            with self.assertRaises(PngError) as failure:
                p.load_png(tall)
            self.assertEqual(failure.exception.status, PngStatus.TOO_LARGE)
            self.assertEqual(p.rgb(), saved)
            p.load_png(tall, allow_tall=True, max_height=3)
            self.assertEqual((p.width, p.height, p.rgb()), (1, 3, b"\xff" * 9))

    def test_kitty_owned_bytes(self):
        with PixelSurface(1, 1) as p:
            p.clear(0x010203)
            transfer = p.kitty(9, 2, 3)
            remove = p.remove_kitty(9)
            p.resize(64, 32)
            self.assertIn(b"m=1;", p.kitty(0xffffffff, 64, 16))
        self.assertEqual(transfer, b"\x1b_Ga=T,f=24,s=1,v=1,i=9,c=2,r=3,C=1,q=2,m=0;AQID\x1b\\")
        self.assertEqual(remove, b"\x1b_Ga=d,d=I,i=9,q=2;\x1b\\")


class TestCellImages(unittest.TestCase):
    def test_legacy_libraries(self):
        # Exercise the actual symbol binding code without relying on old binaries.
        cdll = ctypes.CDLL

        class Legacy:
            has_field = False

            def __init__(self, path):
                self.library = cdll(path)

            def __getattr__(self, name):
                if name == "tidal_field_create" and not self.has_field:
                    raise AttributeError(name)
                if name in ("tidal_draw_rgb", "tidal_measure_image", "tidal_pixels_load_png_status",
                            "tidal_pixels_color_at", "tidal_pixels_path_bounds", "tidal_pixels_transform_point",
                            "tidal_pixels_sample_gradient", "tidal_pixels_paint_rect",
                            "tidal_pixels_fill_gradient", "tidal_pixels_stroke_gradient",
                            "tidal_split_layout", "tidal_gesture_init", "tidal_slider_init", "tidal_pane_project",
                            "tidal_cell_at", "tidal_text_cursor",
                            "tidal_set_text_cursor", "tidal_ansi_line", "tidal_ansi_width",
                            "tidal_field_can_submit", "tidal_field_revision",
                            "tidal_field_cancel_paste", "tidal_textarea_cancel_paste",
                            "tidal_label_style", "tidal_checkbox", "tidal_button_ex", "tidal_fitted_width",
                            "tidal_grapheme_ends",
                            "tidal_restyle", "tidal_theme_from_colors", "tidal_markdown", "tidal_hints",
                            "tidal_oklch_from_rgb", "tidal_indexed_color",
                            "tidal_diff_find", "tidal_diff_draw_dusk", "tidal_layer_capture", "tidal_form_row",
                            "tidal_tiles_layout", "tidal_arrange", "tidal_scale_init",
                            "tidal_find", "tidal_filter", "tidal_grid_create",
                            "tidal_focus_invalidate", "tidal_focus_neighbor", "tidal_focus_button_caption",
                            "tidal_focus_captured",
                            "tidal_picker_create_multi", "tidal_picker_checked",
                            "tidal_picker_is_checked", "tidal_picker_set_checked",
                            "tidal_textarea_set_wrap", "tidal_textarea_wrap", "tidal_textarea_height",
                            "tidal_textarea_revision", "tidal_textarea_modified",
                            "tidal_textarea_mark_saved", "tidal_textarea_find",
                            "tidal_textarea_select", "tidal_textarea_selected", "tidal_textarea_move_to"):
                    raise AttributeError(name)
                return getattr(self.library, name)

        with ExitStack() as stack:
            stack.enter_context(patch("tidal.C.CDLL", Legacy))
            stack.enter_context(patch("tidal._load", tidal._load.__wrapped__))
            stack.enter_context(patch("tidal._load_pixels", tidal._load_pixels.__wrapped__))
            stack.enter_context(patch("tidal._path_queries", tidal._path_queries.__wrapped__))
            stack.enter_context(patch("tidal._gradient_api", tidal._gradient_api.__wrapped__))
            with VectorPath([P.move(0, 0), P.line(2, 0)]) as path:
                self.assertTrue(path.contains_stroke(1, 0))
                with self.assertRaisesRegex(NotImplementedError, "vector queries"):
                    path.bounds()
                with self.assertRaisesRegex(NotImplementedError, "vector queries"):
                    Transform().translate(5, 5).point(0, 0)
            with self.assertRaisesRegex(NotImplementedError, "Theme.from_colors"):
                Theme.from_colors(0, 0xffffff, 0xffff00)
            self.assertEqual(contrast_ratio(0, 0xffffff), 21)
            with self.assertRaisesRegex(NotImplementedError, "OKLCH"):
                Oklch.from_rgb(0)
            with self.assertRaisesRegex(NotImplementedError, "indexed colors"):
                indexed_color(0)
            with self.assertRaisesRegex(NotImplementedError, "Unicode graphemes"):
                graphemes("a")
            with self.assertRaisesRegex(NotImplementedError, "chart scales"):
                Scale(1, 2, 0, 1)
            with DiffView("") as diff, Tidal(16, 1) as ui:
                with self.assertRaisesRegex(NotImplementedError, "form rows"):
                    ui.form_row(0, 0, 16, 1, "old")
                with self.assertRaisesRegex(NotImplementedError, "form rows"):
                    measure_form_row("old", 16, 1)
                with self.assertRaisesRegex(RuntimeError, "Rebuild Tidal for layer"):
                    ui.capture_layer()
                with self.assertRaisesRegex(NotImplementedError, "shortcut hints"):
                    ui.hints(0, 0, 16, [])
                with self.assertRaisesRegex(NotImplementedError, "shortcut hints"):
                    measure_hints([Hint("q")], 16)
                with self.assertRaisesRegex(NotImplementedError, "Markdown"):
                    ui.markdown(0, 0, 16, 1, "test")
                with self.assertRaisesRegex(NotImplementedError, "diff.find"):
                    diff.find("text")
                with self.assertRaisesRegex(NotImplementedError, "diff.draw_dusk"):
                    diff.draw(ui, dusk=True)
                diff.draw(ui)
                self.assertIn("No changes", ui.snapshot())
            with Focus() as focus, Tidal(8, 1) as ui:
                ui.button(0, 0, 8, 1, "old", focused=True)
                self.assertEqual(ui.snapshot(), "  old   ")
                with self.assertRaises(NotImplementedError):
                    ui.button(0, 0, 8, 1, "new", pressed=True)
                with self.assertRaises(NotImplementedError):
                    ui.checkbox(0, 0, 8, 1, "new")
                with self.assertRaises(NotImplementedError):
                    ui.label(0, 0, 8, 1, "new")
                with self.assertRaises(NotImplementedError):
                    ui.fitted_width("new", 2)
                with self.assertRaises(NotImplementedError):
                    ui.view(0, 0, 2, 1).restyle(0, 0, 1, 1, add=Attr.BOLD)
                focus.sync(ui, [Region(1, 0, 0, 8, 1)])
                with self.assertRaisesRegex(NotImplementedError, "focus.captured"):
                    _ = focus.captured
                with self.assertRaisesRegex(NotImplementedError, "focus.invalidate"):
                    focus.invalidate()
                with self.assertRaisesRegex(NotImplementedError, "focus.neighbor"):
                    focus.move_focus("right")
                with self.assertRaisesRegex(NotImplementedError, "focus.button_caption"):
                    focus.button_caption(1, "old")
                with self.assertRaisesRegex(NotImplementedError, "tile layout"):
                    ui.tiles(ui.bounds, 2, min_width=4, min_height=1)
                self.assertEqual(focus.route(KeyEvent("enter")).target, 1)
            with self.assertRaisesRegex(NotImplementedError, "track layout"):
                arrange((0, 0, 1, 1), "rows", 0, [TrackSpec()])
            with Picker(["one"]) as picker:
                self.assertEqual(picker.handle(KeyEvent("enter")), Choice.CHOSEN)
            with self.assertRaisesRegex(NotImplementedError, "create_multi"):
                MultiPicker(["one"])
            with self.assertRaisesRegex(NotImplementedError, "textarea.set_wrap"):
                TextArea("old", wrap="word")
            with TextArea("old") as editor:
                editor.insert("!")
                with self.assertRaisesRegex(NotImplementedError, "textarea.wrap"):
                    _ = editor.wrap
                with self.assertRaisesRegex(NotImplementedError, "textarea.set_wrap"):
                    editor.wrap = "glyph"
                with self.assertRaisesRegex(NotImplementedError, "textarea.height"):
                    editor.height_for_width(6)
                with self.assertRaises(NotImplementedError):
                    editor.cancel_paste()
                with self.assertRaisesRegex(NotImplementedError, "textarea.select"):
                    editor.select_bytes(0, 1)
                with self.assertRaisesRegex(NotImplementedError, "textarea.selected"):
                    _ = editor.selected_text
                with self.assertRaisesRegex(NotImplementedError, "textarea.move_to"):
                    editor.move_to(0, 1)
                with self.assertRaisesRegex(NotImplementedError, "textarea.revision"):
                    _ = editor.revision
                with self.assertRaisesRegex(NotImplementedError, "textarea.modified"):
                    _ = editor.modified
                with self.assertRaisesRegex(NotImplementedError, "textarea.mark_saved"):
                    editor.mark_saved(1)
                with self.assertRaisesRegex(NotImplementedError, "textarea.find"):
                    editor.find("old")
                self.assertEqual("old!", editor.text)
            with Tidal(2, 1) as ui, PixelSurface(1, 1) as p:
                ui.text(0, 0, "OK")
                g = Gradient((0, 0), (1, 1), [GradientStop(0, 0), GradientStop(1, 1)])
                p.gradient(0, 0, 1, 1, 0, 1)
                with self.assertRaisesRegex(NotImplementedError, "gradient paints"):
                    g.sample(0, 0)
                with self.assertRaisesRegex(NotImplementedError, "gradient paints"):
                    p.paint_rect(0, 0, 1, 1, g)
                png = rgba_png(1, 1, b"abc\xff")
                p.load_png(png)
                self.assertEqual(p.rgb(), b"abc")
                with self.assertRaisesRegex(RuntimeError, "Rebuild"):
                    p.load_png_exact(png)
                self.assertEqual(p.color_at(0, 0), 0x616263)
                with self.assertRaises(ValueError):
                    p.color_at(1, 0)
                with self.assertRaises(RuntimeError):
                    p.load_png(png, allow_tall=True)
                with self.assertRaises(RuntimeError):
                    p.draw_to(ui)
                with self.assertRaisesRegex(NotImplementedError, "image measurements"):
                    ui.measure_image()
                with self.assertRaisesRegex(NotImplementedError, "cell inspection"):
                    ui.cell_at(0, 0)
                with self.assertRaisesRegex(NotImplementedError, "ANSI lines"):
                    ui.ansi_line(0, 0, "X")
                with self.assertRaisesRegex(RuntimeError, "Rebuild Tidal for split"):
                    Split()
                with self.assertRaisesRegex(RuntimeError, "Rebuild Tidal for gesture"):
                    Gesture()
                with self.assertRaisesRegex(RuntimeError, "Rebuild Tidal for slider"):
                    Slider(10)
                with self.assertRaisesRegex(RuntimeError, "Rebuild Tidal for pane"):
                    PaneMap((0, 0, 1, 1), 1, 1)
                with self.assertRaisesRegex(RuntimeError, "Rebuild Tidal for field"):
                    Field()
                Legacy.has_field = True
                with Field("old") as field:
                    with self.assertRaisesRegex(NotImplementedError, "field.revision"):
                        _ = field.revision
                    with self.assertRaises(NotImplementedError):
                        field.submission()
                    with self.assertRaises(NotImplementedError):
                        field.cancel_paste()
                    self.assertEqual(field.text, "old")
                with self.assertRaisesRegex(NotImplementedError, "Unicode filtering"):
                    FilterIndex()
                with self.assertRaisesRegex(RuntimeError, "Rebuild Tidal for grid"):
                    DataGrid(1, [1])
                self.assertEqual(ui.snapshot(), "OK")


    def test_measure_image_is_clipped_and_read_only(self):
        with patch("tidal._load_pixels", side_effect=AssertionError), Tidal(12, 6) as ui:
            ui.text(0, 0, "pending")
            pane = ui.measure_image(2, 1, 11, 3)
            self.assertEqual(pane, ImageMetrics(80, 48, 40, 24, "cells"))
            self.assertIn(b"pending", ui.render())
            self.assertEqual(ui.measure_image(x=2, y=3), pane)
            for area in ((12, 0), (0, 6), (1, 1, 0, 5), (2, 2, 1, 0)):
                self.assertIsNone(ui.measure_image(*area))
            for area in ((True,), ("1",), (1, None), (1, 2, 1.5)):
                with self.assertRaises(TypeError):
                    ui.measure_image(*area)
            for area in ((-1,), (1, 2, -3), (0, 0, 3, 2**32)):
                with self.assertRaises(ValueError):
                    ui.measure_image(*area)
            self.assertEqual(ui.render(), b"")
            ui.resize(6, 2)
            self.assertEqual(ui.measure_image(2, 1, 11, 3), ImageMetrics(32, 16, 16, 8, "cells"))
            with ThreadPoolExecutor(1) as pool:
                with self.assertRaises(RuntimeError):
                    pool.submit(ui.measure_image).result()
        self.assertEqual(pane.raster_width, 40)
        with self.assertRaises(RuntimeError):
            ui.measure_image()

    def test_measure_image_bounds_generated_bitmaps(self):
        with Tidal(8192, 1, mode=Mode.MONO) as ui:
            self.assertEqual(ui.measure_image(), ImageMetrics(65536, 16, 4096, 1, "cells"))
            ui.resize(256, 512)
            size = ui.measure_image()
            self.assertEqual(size, ImageMetrics(2048, 8192, 512, 2048, "cells"))
            self.assertEqual(size.raster_width * size.raster_height, 1048576)

    def test_raw_rgb_without_pixels(self):
        with patch("tidal._load_pixels", side_effect=AssertionError), Tidal(4, 2) as ui:
            rgb = b"\0\xff\0\xff\0\0"
            ui.draw_rgb(rgb, 1, 2, 1, 1, 6, 1, mode="half", fit="stretch")
            self.assertEqual(ui.snapshot(), "    \n ▀▀▀")
            self.assertIn(b"0;255;0", ui.render())
            ui.draw_rgb(rgb, 1, 2, x=4)
            for options in (dict(fit="bad"), dict(mode="bad"), dict(x=-1), dict(background=-1)):
                with self.assertRaises(ValueError):
                    ui.draw_rgb(rgb, 1, 2, **options)
            with self.assertRaises(ValueError):
                ui.draw_rgb(rgb, 2, 2)
            self.assertEqual(ui.render(), b"")

    def test_draw_to_matches_raw_and_diff(self):
        with Tidal(5, 3) as ui, PixelSurface(6, 4) as p:
            p.gradient(0, 0, 6, 4, 0, 0xFFFFFF)
            for fit in ("contain", "cover", "stretch"):
                for mode in ("quadrants", "half", "mono"):
                    opts = dict(x=1, width=3, height=2, fit=fit, mode=mode, background=0x888888)
                    p.draw_to(ui, **opts)
                    ui.render()
                    ui.draw_rgb(p.rgb(), p.width, p.height, **opts)
                    self.assertEqual(ui.render(), b"")
            ui.set_mode("mono")
            p.clear(0xFFFFFF)
            p.draw_to(ui, mode="half", fit="stretch")
            p.close()
            ui.text(0, 0, "OK")
            self.assertEqual(ui.snapshot(), "OK@@@\n@@@@@\n@@@@@")
            self.assertNotIn(b"38;", ui.render())
            with self.assertRaises(RuntimeError):
                p.draw_to(ui)


class TestScale(unittest.TestCase):
    def test_reversed_axes_and_ticks(self):
        axis = Scale(0, 0.6, 90, 0)
        self.assertEqual((axis.kind, axis.domain, axis.range), ("linear", (0, 0.6), (90, 0)))
        self.assertEqual(axis.ticks(0), [])
        self.assertEqual(axis.ticks(1), [0])
        self.assertEqual(axis.ticks(2), [0, 0.6])
        self.assertEqual(axis.ticks(4), [0, 0.2, 0.4, 0.6])
        self.assertEqual(axis.ticks(2**32 - 1), axis.ticks(256))
        self.assertEqual(axis.project(0.3), 45)
        self.assertEqual(axis.invert(45), 0.3)
        log = Scale(100, 1, -5, 5, kind="log")
        self.assertEqual(log.kind, "log")
        self.assertEqual(log.ticks(3), [100, 10, 1])
        self.assertEqual(log.ticks(7), [100, 50, 20, 10, 5, 2, 1])
        self.assertAlmostEqual(log.project(10), 0)
        self.assertAlmostEqual(log.invert(0), 10)
        for v in (math.inf, -math.inf, math.nan, 10**400, -6, 101):
            self.assertIsNone(log.project(v))
            self.assertIsNone(log.invert(v))

    def test_extreme_and_adjacent_doubles(self):
        limit = sys.float_info.max
        wide = Scale(-limit, limit, -1, 1)
        self.assertEqual(wide.project(0), 0)
        self.assertEqual(wide.invert(0), 0)
        for kind in ("linear", "log"):
            start = 1e200
            end = math.nextafter(start, math.inf)
            axis = Scale(start, end, 0, 1, kind=kind)
            self.assertEqual(axis.ticks(), [start, end])
            self.assertEqual(list(axis.project_many([start, end])), [0, 1])
            self.assertEqual(list(axis.invert_many([0, 1])), [start, end])

    def test_nearest_uses_visible_screen_distance_and_first_tie(self):
        axis = Scale(1, 100, 20, 0, kind="log")
        xs = array("d", [0, 1, 10, 10, 100, 101])
        self.assertEqual(axis.nearest(xs, 20), 1)
        self.assertEqual(axis.nearest(memoryview(xs), 4), 4)
        self.assertEqual(axis.nearest(iter(xs), 6), 2)
        self.assertEqual(axis.nearest(xs, 10), 2)
        self.assertEqual(Scale(0, 4, 0, 4).nearest([1, 3], 2), 0)
        for pos in (-1, 21, math.nan, math.inf):
            self.assertIsNone(axis.nearest(xs, pos))
        self.assertIsNone(axis.nearest([], 5))
        self.assertIsNone(axis.nearest([0, 101], 5))

    def test_points_keep_extrema_source_indices_and_gaps(self):
        x, y = Scale(0, 10, 1, 0), Scale(0, 10, 10, 0)
        xs = array("d", [-1, 0, 1, 2, 3, 4, 6, 7, 8, 9, 10, 11])
        ys = [1, 3, 9, 4, 1, 4, math.nan, 7, 11, 2, math.inf, 0]
        points = x.points(y, memoryview(xs), iter(ys))
        self.assertEqual([p.index for p in points], [1, 2, 4, 5, 7, 9])
        self.assertEqual([p.move for p in points], [True, False, False, False, True, True])
        for p in points:
            self.assertIsInstance(p, SeriesPoint)
            self.assertEqual((p.x, p.y), (x.project(xs[p.index]), y.project(ys[p.index])))
        self.assertEqual(x.points(y, [], []), [])
        self.assertEqual(x.points(y, [1, 1], [math.nan, 11]), [])

        # A very wide plot exceeds the initial output buffer and needs a retry.
        axis = Scale(0, 20000, 0, 20000)
        result = axis.points(axis, range(20001), range(20001))
        self.assertEqual(len(result), 20001)
        self.assertEqual(result[-1], SeriesPoint(20000, 20000, 20000, False))

    def test_legacy_axes_and_brush_still_work(self):
        lib = tidal._library(None)

        class Legacy:
            def __getattr__(self, name):
                if name in ("tidal_series_points", "tidal_series_nearest", "tidal_brush_set_directional"):
                    raise AttributeError(name)
                return getattr(lib, name)

        with patch("tidal._library", return_value=Legacy()):
            axis = Scale(0, 1, 0, 10)
            brush = Brush()
            brush.sync((0, 0, 5, 2), 10)
            brush.set(2, 6)
            self.assertEqual((axis.project(1), brush.cursor), (10, 5))
            with self.assertRaises(NotImplementedError):
                axis.points(axis, [], [])
            with self.assertRaises(NotImplementedError):
                axis.nearest([], 0)
            with self.assertRaises(NotImplementedError):
                brush.set(2, 6, reverse=True)
            self.assertEqual(brush.cursor, 5)

    def test_series_invalid_inputs(self):
        axis = Scale(0, 1, 0, 1)
        for xs in ([1, 0], [math.nan, 1], [0, math.inf], [-math.inf, 0]):
            with self.assertRaises(ValueError):
                axis.nearest(xs, 1)
            with self.assertRaises(ValueError):
                axis.points(axis, xs, [1, 1])
        with self.assertRaises(ValueError):
            axis.points(axis, [0], [])
        with self.assertRaises(TypeError):
            axis.points(None, [], [])
        with self.assertRaises(TypeError):
            axis.points(axis, [0], [True])
        with self.assertRaises(TypeError):
            axis.nearest([0], False)
        with self.assertRaises(ValueError):
            axis.nearest(array("d", [0]) * (2**20 + 1), 0)

    def test_owned_batch_results_preserve_gaps(self):
        axis = Scale(1, 100, 40, 0, kind="log")
        values = array("d", [1, 10, math.inf, math.nan, 0, 100, 101])
        original = values.tobytes()
        positions = axis.project_many(values)
        self.assertEqual(positions.typecode, "d")
        self.assertEqual(values.tobytes(), original)
        self.assertEqual((positions[0], positions[5]), (40, 0))
        self.assertAlmostEqual(positions[1], 20)
        recovered = axis.invert_many(iter(positions))
        self.assertAlmostEqual(recovered[1], 10)
        for i in (2, 3, 4, 6):
            self.assertTrue(math.isnan(positions[i]) and math.isnan(recovered[i]))
        self.assertTrue(math.isnan(axis.invert_many([41])[0]))
        self.assertEqual(axis.project_many([]), array("d"))
        self.assertEqual(list(axis.project_many(memoryview(values)[5::-5])), [0, 40])
        data = b"x" + array("d", [40, 0]).tobytes()
        self.assertEqual(list(axis.invert_many(memoryview(data)[1:].cast("d"))), [1, 100])

    def test_validation_and_bounded_iteration(self):
        for args in ((0, 0, 1, 2), (0, 1, 2, 2), (math.inf, 1, 2, 3), (0, 1, 2, math.nan)):
            with self.assertRaises(ValueError):
                Scale(*args)
        for kind in ("log", "unknown"):
            with self.assertRaises(ValueError):
                Scale(0, 1, 2, 3, kind=kind)
        axis = Scale(0, 1, 10, 0)
        for call in (lambda: axis.project(True), lambda: axis.invert("5"), lambda: axis.ticks(False),
                     lambda: axis.project_many([0, True]), lambda: axis.invert_many(b"abc"),
                     lambda: axis.project_many(memoryview(b"abc"))):
            with self.assertRaises(TypeError):
                call()
        with self.assertRaises(ValueError):
            axis.ticks(-1)
        with self.assertRaises(ValueError):
            axis.project_many(array("d", [0]) * (2**20 + 1))

        def oversized():
            yield from range(2**20 + 1)
            self.fail("Consumed more than one sample beyond the limit")

        with self.assertRaises(ValueError):
            axis.invert_many(oversized())


class TestPixelTrace(unittest.TestCase):
    def test_geometry_and_borrowed_lifetime(self):
        import gc
        import weakref
        values = array("f", [-1, 0, 1])
        with PixelSurface(9, 7) as image:
            source, surface = weakref.ref(values), weakref.ref(image)
            plot = image.trace(values, 1, 2, 7, 3, extent=(-1, 1))
            self.assertIsInstance(plot, PixelTrace)
            self.assertEqual((plot.area, plot.count, plot.columns, plot.extent),
                             (GridRect(1, 2, 7, 3), 3, 0, (-1, 1)))
            self.assertEqual(image.color_at(4, 3), 0x69E1E5)
            values.append(2)  # no export left pinned
        del values, image
        gc.collect()
        self.assertIsNone(source())
        self.assertIsNone(surface())
        self.assertEqual(plot.point(0, -1), (1.5, 4.5))
        self.assertEqual(plot.point(2, 1), (7.5, 2.5))
        for i, v in ((3, 1), (1, 2), (0, math.nan), (0, -math.inf)):
            self.assertIsNone(plot.point(i, v))
        with self.assertRaises(AttributeError):
            plot.count = 0

    def test_clipped_crossings_and_gaps(self):
        with PixelSurface(17, 15) as image:
            style = dict(extent=(-1, 1), thickness=2, color=0xDE7857)
            with image.clip(7, 0, 3, 15):
                image.trace([2, 3], 2, 1, 13, 13, **style)
                self.assertFalse(any(image.rgb()))
                plot = image.trace(iter([-2, 2]), 2, 1, 13, 13, **style)
            self.assertEqual(image.color_at(8, 7), style["color"])
            self.assertEqual(plot.point(0, 0), (2.5, 7.5))  # before clipping
            for x in range(17):
                if x not in range(7, 10):
                    self.assertFalse(any(image.color_at(x, y) for y in range(15)))
            image.clear()
            image.trace([0, math.inf, 0], 2, 1, 13, 13, **style)
            self.assertEqual(image.color_at(2, 7), style["color"])
            self.assertEqual(image.color_at(14, 7), style["color"])
            self.assertEqual(image.color_at(8, 7), 0)

    def test_dense_extrema_and_overlapping_strokes(self):
        with PixelSurface(1, 80) as image:
            values = [math.nan, 79, math.nan, 64, 9, math.nan, 0]
            image.trace(values, 0, 0, 1, 80, extent=(0, 79), thickness=1, color=0xFFFFFF)
            lit = [y for y in range(80) if image.color_at(0, y)]
            self.assertEqual(lit, [0, *range(15, 71), 79])
        with PixelSurface(9, 7) as image:
            plot = image.trace([1, 1, 1], 0, 0, 9, 7, extent=(1, 1), thickness=1, color=0xFFFFFF, alpha=128)
            self.assertEqual(plot.point(1, 1), (4.5, 3.5))
            self.assertEqual(image.color_at(2, 3), 0x808080)
            self.assertEqual(image.color_at(4, 3), 0xC0C0C0)
            before = image.rgb()
            image.trace([2], 0, 0, 9, 7, extent=(1, 2), alpha=0)
            empty = image.trace([], 0, 0, 9, 7, extent=(1, 2))
            self.assertIsNone(empty.point(0, 1))
            self.assertEqual(image.rgb(), before)

    def test_aligned_cell_hits_across_densities(self):
        with Tidal(7, 2) as ui, PixelSurface(21, 5) as image:
            for pitch in (3, 4):
                for count in (1, 4, 5, 8, 10, 16, 40):
                    samples = array("f", [0.5]) * count
                    lane = ui.trace(samples, 2, 1, 5, 1)
                    plot = image.trace(memoryview(samples), 1, 0, 5 * pitch, 5,
                                       extent=lane.extent, columns=lane.area.width)
                    for i, value in enumerate(samples):
                        x, y = plot.point(i, value)
                        cell, within = divmod(int(x) - 1, pitch)
                        first, end = lane.dot_at(2 * (2 + cell) + (within >= pitch // 2), 4)
                        self.assertTrue(first <= i < end)

    def test_invalid_input_preserves_pixels(self):
        with PixelSurface(4, 4) as image:
            image.clear(0x123456)
            before = image.rgb()
            for opts in (dict(extent=(1, 0)), dict(extent=(0, math.inf)), dict(columns=8193),
                         dict(alpha=256), dict(color=-1), dict(thickness=0), dict(thickness=16.1)):
                with self.assertRaises(ValueError):
                    image.trace([0], 0, 0, 4, 4, **{"extent": (0, 1), **opts})
            for area in ((0, 0, 0, 4), (0, 0, 4, 0), (-1, 0, 4, 4), (8191, 0, 2, 4)):
                with self.assertRaises(ValueError):
                    image.trace([0], *area, extent=(0, 1))
            with self.assertRaises(TypeError):
                image.trace([0], 0.5, 0, 4, 4, extent=(0, 1))
            with self.assertRaises(ValueError):
                image.trace(array("f", [0]) * (2**20 + 1), 0, 0, 4, 4, extent=(0, 1))
            self.assertEqual(image.rgb(), before)

            def closed():
                image.close()
                yield 0

            with self.assertRaises(RuntimeError):
                image.trace(closed(), 0, 0, 4, 4, extent=(0, 1))


class TestTrace(unittest.TestCase):
    def test_geometry_after_clipping_and_close(self):
        with Tidal(6, 4) as ui:
            samples = array("f", range(80))
            plot = ui.trace(samples, 2, 2, 10, 4, extent=(0, 80))
            self.assertIsInstance(plot, TracePlot)
            del samples[:]
        self.assertEqual(plot.area, GridRect(2, 2, 4, 2))
        self.assertEqual((plot.count, plot.extent), (80, (0, 80)))
        self.assertEqual(plot.at(2, 3), SampleRange(0, 20))
        self.assertEqual(plot.dot_at(4, 8), (0, 10))
        self.assertEqual(plot.dot_at(5, 8), (10, 20))
        self.assertEqual(plot.selection(19, 41), (2, 2, 3, 2))
        self.assertEqual(plot.band(79), plot.selection(79, 100))
        self.assertEqual(plot.dot(0, 0), (4, 15))
        self.assertEqual(plot.dot(79, 80), (11, 8))
        self.assertEqual(plot.value_at_dot(15), 0)
        self.assertAlmostEqual(plot.value_at(2), 80 * 5.5 / 7, places=5)
        for miss in (plot.at(6, 3), plot.dot_at(4, 7), plot.band(80), plot.selection(0, 0),
                     plot.dot(0, math.nan), plot.dot(0, 81), plot.value_at(1), plot.value_at_dot(16)):
            self.assertIsNone(miss)

    def test_gaps_extent_and_styles(self):
        with Tidal(1, 2) as ui:
            plot = ui.trace(iter([1, math.nan, 0, math.inf, 1, -math.inf]))
            self.assertEqual(plot.extent, (0, 1))
            self.assertEqual(ui.snapshot(), "⠉\n⡀")
            ui.trace([-2, 2], extent=(-1, 1))
            self.assertEqual(ui.snapshot(), "⢸\n⡇")
            ui.trace([2, 3, 4], extent=(-1, 1))
            self.assertEqual(ui.snapshot(), " \n ")
        with Tidal(9, 2, mode=Mode.MONO) as ui:
            plot = ui.trace([7], extent=(7, 7))
            self.assertEqual(plot.band(0), (0, 0, 9, 2))
            self.assertEqual(plot.dot(0, 7), (8, 3))
            gaps = ui.trace([math.inf, math.nan, -math.inf], highlight=(1, 2), attrs=Attr.BOLD)
            self.assertIsNone(gaps.extent)
            self.assertIsNone(gaps.value_at(0))
            self.assertEqual(gaps.at(4, 1), (1, 2))
            self.assertEqual(ui.cell_at(4, 1).attrs, Attr.REVERSE)
            self.assertEqual(ui.cell_at(0, 1).attrs, Attr.BOLD)
            ui.trace([1], highlight=(0, 8), selected_fg=0x123456, selected_bg=7, selected_attrs=63)
            self.assertEqual(ui.cell_at(1, 1), Cell(" ", 1, 0x123456, 7, Attr(63)))
            self.assertIsNone(ui.trace([]).at(0, 0))
            self.assertEqual(ui.snapshot(), " " * 9 + "\n" + " " * 9)

    def test_pinned_samples_and_copy_fallbacks(self):
        values = array("f", [-3, 1, 8, 5])
        with Tidal(4, 1) as ui:
            api = tidal._widget_api(ui._lib, "trace")
            borrow = api.borrow

            def check_pin(ctx, area, data, count, *args):
                self.assertEqual((data, count), (values.buffer_info()[0] + 4, 3))
                with self.assertRaises(BufferError):
                    values.append(1)
                return borrow(ctx, area, data, count, *args)

            if getattr(sys, "_is_gil_enabled", lambda: True)():
                with patch.object(api, "borrow", side_effect=check_pin) as borrowed:
                    self.assertEqual(ui.trace(memoryview(values)[1:]).extent, (1, 8))
                    borrowed.assert_called_once()
            # Cast an offset byte slice to float32 without assuming native alignment.
            raw = array("f", [0] * 5)
            unaligned = memoryview(raw).cast("B")[1:17]
            unaligned[:] = values.tobytes()
            external = memoryview(bytearray(values.tobytes())).cast("f")
            with patch.object(api, "borrow", side_effect=AssertionError("unsafe borrow")):
                for data in (unaligned.cast("f"), external, memoryview(values).toreadonly()):
                    self.assertEqual(ui.trace(data).extent, (-3, 8))
                self.assertEqual(ui.trace(memoryview(values)[1::2]).extent, (1, 5))
            large = array("f", [0]) * (1 << 20)
            large[2] = 1
            plot = ui.trace(large)
            self.assertEqual((plot.count, plot.extent), (1 << 20, (0, 1)))
            self.assertEqual(ui.cell_at(0, 0).text, "⣇")  # narrow peak and the next baseline dot

    def test_atomic_errors_and_reentrant_input(self):
        brush = Brush()
        with Tidal(3, 1) as ui:
            ui.trace([0, 1], brush=brush)
            brush.set(0, 1)
            before = ui.snapshot()
            for options in (dict(extent=(1, 0)), dict(extent=(-math.inf, 1)), dict(extent=(0, math.nan)),
                            dict(extent=(0, 1e40)), dict(highlight=(1, 0)), dict(highlight=(0, 2**32)),
                            dict(fg=-1), dict(selected_bg=0x1000000), dict(selected_attrs=64)):
                with self.assertRaises(ValueError):
                    ui.trace([], brush=brush, **options)
            with self.assertRaises(ValueError):
                ui.trace(array("f", [0]) * (2**20 + 1))
            for values in (b"abc", [None], [False], memoryview(b"bad")):
                with self.assertRaises(TypeError):
                    ui.trace(values)
            with self.assertRaises(ValueError):
                ui.trace([1, 1e40])
            self.assertEqual((ui.snapshot(), brush.range), (before, (0, 1)))

            def changed_screen():
                ui.resize(2, 2)
                yield 10

            self.assertEqual(ui.trace(changed_screen()).area, (0, 0, 2, 2))

            def closed_screen():
                ui.close()
                yield 1

            with self.assertRaises(RuntimeError):
                ui.trace(closed_screen())

    def test_brush_navigation_and_rollback(self):
        brush = Brush()
        self.assertIsNone(brush.cursor)
        self.assertEqual(brush.handle(KeyEvent("home")), BrushResult.IGNORED)
        brush.sync((3, 1, 10, 2), 100)
        press = MouseEvent("left", "press", 5, 2)
        release = MouseEvent("left", "release", 3, 2)
        self.assertEqual(brush.handle(press), BrushResult.PREVIEW)
        self.assertTrue(brush.dragging)
        self.assertEqual(brush.range, (20, 30))
        self.assertEqual(brush.handle(MouseEvent("left", "move", 8, 4)), BrushResult.PREVIEW)
        self.assertEqual(brush.range, (20, 60))
        self.assertEqual(brush.handle(release), BrushResult.CHANGED)
        self.assertEqual((brush.range, brush.cursor), ((0, 30), 0))
        self.assertEqual(brush.handle(KeyEvent("right")), BrushResult.CHANGED)
        self.assertEqual(brush.range, (29, 30))
        brush.handle(KeyEvent("page_up", shift=True))
        self.assertEqual((brush.range, brush.cursor), ((19, 30), 19))
        for event in (FocusEvent(False), KeyEvent("escape"), MouseEvent("none", "move", 1, 1)):
            brush.handle(press)
            self.assertEqual(brush.handle(event), BrushResult.CANCELLED)
            self.assertEqual(brush.handle(release), BrushResult.IGNORED)
            self.assertEqual(brush.range, (19, 30))
        self.assertFalse(brush.dragging)
        self.assertEqual(brush.handle(KeyEvent("escape")), BrushResult.IGNORED)
        self.assertEqual(brush.handle(PasteEvent(b"abc")), BrushResult.IGNORED)
        brush.handle(press)
        self.assertEqual(brush.cancel(), BrushResult.CANCELLED)
        self.assertEqual(brush.cancel(), BrushResult.IGNORED)

    def test_brush_pixels_and_stale_geometry(self):
        brush = Brush()
        values = array("f", range(80))
        press = MouseEvent("left", "press", 2, 2, pixel=MousePixel(20, 32, 8, 16))
        release = MouseEvent("left", "release", 2, 2, pixel=MousePixel(19, 32, 8, 16))
        with Tidal(6, 3) as ui:
            ui.trace(values, 2, 2, brush=brush)
            self.assertEqual(brush.handle(press), BrushResult.PREVIEW)
            self.assertEqual(brush.range, (10, 20))
            self.assertEqual(brush.handle(release), BrushResult.CHANGED)
            self.assertEqual((brush.range, brush.cursor), ((0, 20), 0))
            brush.handle(press)
            self.assertEqual(brush.handle(MouseEvent("left", "release", 2, 2)), BrushResult.CANCELLED)
            brush.handle(press)
            changed = MouseEvent("left", "move", 2, 2, pixel=MousePixel(25, 32, 10, 16))
            self.assertEqual(brush.handle(changed), BrushResult.CANCELLED)
            self.assertEqual(brush.handle(release), BrushResult.IGNORED)
            brush.handle(press)
            ui.trace(values, 2, 2, extent=(1, 2), brush=brush, highlight=(20, 80))
            self.assertTrue(brush.dragging)
            self.assertEqual(ui.cell_at(2, 2).attrs, Attr.REVERSE)
            self.assertEqual(ui.cell_at(3, 2).attrs, 0)
            ui.trace(values, 1, 2, brush=brush)
            self.assertEqual(brush.handle(release), BrushResult.IGNORED)
            self.assertEqual(brush.range, (0, 20))
            brush.handle(press)
            ui.trace(values[:9], 1, 2, brush=brush)
            self.assertEqual((brush.range, brush.dragging), ((0, 9), False))
            brush.set(1, 99)
            self.assertEqual(brush.range, (1, 9))
            brush.set(2, 2)
            self.assertIsNone(brush.range)

    def test_reverse_brush_preserves_active_end_on_sliding_window(self):
        brush = Brush()
        brush.sync((0, 0, 5, 2), 10)
        brush.set(6, 7)
        left = KeyEvent("left", shift=True)
        brush.handle(left)
        brush.handle(left)
        first, end = brush.range
        self.assertEqual((first, end, brush.cursor), (4, 7, 4))
        brush.set(first - 1, end - 1, reverse=brush.cursor == first)
        brush.handle(left)
        self.assertEqual((brush.range, brush.cursor), ((2, 6), 2))
        with self.assertRaises(TypeError):
            brush.set(1, 2, reverse=1)
        self.assertEqual(brush.cursor, 2)
        brush.set(8, 20, reverse=True)
        self.assertEqual((brush.range, brush.cursor), ((8, 10), 8))
        brush.set(8, 8, reverse=True)
        self.assertIsNone(brush.cursor)

    def test_invalid_brush_input(self):
        brush = Brush()
        brush.sync((0, 0, 5, 2), 10)
        brush.set(4, 6)
        malformed = MouseEvent("left", "press", 0, 0, pixel=MousePixel(0, 0, 65536, 16))
        for call in (lambda: brush.handle(malformed), lambda: brush.set(9, 4),
                     lambda: brush.sync((8191, 0, 2, 1), 4), lambda: brush.sync((0, 0, 4, 4), 2**20 + 1)):
            with self.assertRaises(ValueError):
                call()
        self.assertEqual(brush.range, (4, 6))
        with ThreadPoolExecutor(1) as pool:
            with self.assertRaises(RuntimeError):
                pool.submit(brush.cancel).result()
        with self.assertRaises(TypeError):
            copy.copy(brush)


class TestPaneMap(unittest.TestCase):
    def test_local_pixels_and_fractional_cells(self):
        area = [2, 3, 4, 2]
        pane = PaneMap(area, 40, 20)
        area.clear()
        self.assertEqual((pane.area, pane.width, pane.height), (GridRect(2, 3, 4, 2), 40, 20))
        self.assertEqual(pane.project(5, 5), (2.5, 3.5))
        self.assertEqual(pane.unproject(1, 5), (-10, 20))
        self.assertEqual(pane.unproject(2, 3, mode="inside"), (0, 0))
        for point in [(1.999, 3), (6, 3), (2, 5)]:
            self.assertIsNone(pane.unproject(*point, mode="inside"))
        mouse = MouseEvent("left", "press", 2, 3)
        self.assertEqual(pane.pointer(mouse), (5, 5))
        fine = replace(mouse, pixel=MousePixel(17, 50, 8, 16))
        self.assertEqual(pane.pointer(fine), (1.875, 1.5625))
        self.assertEqual(pane.project(*pane.pointer(fine)), fine.position)
        outside = MouseEvent("left", "release", 7, 0)
        self.assertIsNone(pane.pointer(outside))
        self.assertEqual(pane.pointer(outside, mode="free"), (55, -25))
        x, y = pane.pointer(outside, mode="clamp")
        self.assertTrue(39 <= x < 40)
        self.assertEqual(y, 0)

    def test_bounds_and_precision(self):
        pane = PaneMap((8191, 8191, 1, 1), 65535, 65535)
        point = (17.25, 63228.5)
        recovered = pane.unproject(*pane.project(*point))
        for a, b in zip(point, recovered):
            self.assertAlmostEqual(a, b, delta=1e-7)
        x, y = pane.unproject(2**40, -(2**40), mode="clamp")
        self.assertEqual((int(x), y), (65534, 0))
        for invalid in (lambda: PaneMap((0, 0, 1, 0), 10, 10),
                        lambda: PaneMap((8191, 0, 2, 1), 1, 1),
                        lambda: PaneMap(pane.area, 65536, 10),
                        lambda: PaneMap(pane.area, 10, 0),
                        lambda: pane.project(math.inf, 0),
                        lambda: pane.unproject(1, math.nan, mode="inside"),
                        lambda: pane.unproject(2**40 + 1, 1),
                        lambda: pane.pointer(MouseEvent("left", "press", 0, 0), mode="near"),
                        lambda: pane.pointer(MouseEvent("left", "press", 0, 0,
                                                       pixel=MousePixel(0, 0, 65536, 1)))):
            with self.assertRaises(ValueError):
                invalid()
        with self.assertRaises(TypeError):
            pane.pointer(KeyEvent("enter"))


class TestGesture(unittest.TestCase):
    press = MouseEvent("left", "press", 2, 2)
    release = MouseEvent("none", "release", 2, 2)

    def test_repeat_window_counts_from_release_in_full_milliseconds(self):
        g = Gesture()
        self.assertIs(g.handle(self.press, 0), GestureResult.IGNORED)
        self.assertIs(g.sync(1, 2, 8, 1), GestureResult.IGNORED)
        now = 2**32 - 501
        for delay, count in ((0, 1), (400, 2), (1, 3), (0, 1), (2**32, 1), (-1, 1)):
            now += delay
            self.assertIs(g.handle(self.press, now), GestureResult.PRESSED)
            self.assertEqual((g.held, g.dragging, g.clicks), (True, False, count))
            self.assertIs(g.sync(1, 2, 8, 1), GestureResult.IGNORED)
            now += 500
            self.assertIs(g.handle(self.release, now), GestureResult.CLICKED)
            self.assertEqual((g.held, g.dragging, g.clicks), (False, False, count))
        self.assertIs(g.handle(replace(self.press, shift=True), now), GestureResult.PRESSED)
        self.assertEqual(g.clicks, 1)
        self.assertIs(g.cancel(), GestureResult.CANCELLED)
        self.assertEqual(g.clicks, 0)

    def test_pixel_slop_latched_drag_and_final_position(self):
        g = Gesture(slop_px=3)
        g.sync(1, 2, 8, 1)
        start = replace(self.press, pixel=MousePixel(16, 32, 8, 16))
        near = replace(start, kind="move", pixel=MousePixel(19, 35, 8, 16))
        far = replace(near, pixel=MousePixel(20, 32, 8, 16))
        self.assertIs(g.handle(start, 1), GestureResult.PRESSED)
        self.assertIs(g.handle(near, 2), GestureResult.IGNORED)
        self.assertIs(g.handle(far, 3), GestureResult.DRAGGED)
        self.assertEqual((g.held, g.dragging, g.clicks), (True, True, 0))
        self.assertIs(g.handle(near, 4), GestureResult.DRAGGED)
        self.assertIs(g.handle(replace(near, kind="release"), 5), GestureResult.RELEASED)
        self.assertEqual((g.held, g.dragging, g.clicks), (False, False, 0))
        self.assertIs(g.handle(start, 6), GestureResult.PRESSED)
        self.assertIs(g.handle(replace(near, kind="release"), 7), GestureResult.CLICKED)
        self.assertIs(g.handle(self.press, 8), GestureResult.PRESSED)
        self.assertEqual(g.clicks, 1)
        self.assertIs(g.handle(replace(self.release, x=20), 9), GestureResult.RELEASED)

    def test_interruptions_and_geometry(self):
        g = Gesture(repeat_ms=0)
        g.sync(1, 2, 8, 1)
        for event in (KeyEvent("enter"), PasteEvent(b"text"), FocusEvent(False), self.press,
                      replace(self.release, kind="move"), replace(self.release, pixel=MousePixel(16, 32, 8, 16))):
            self.assertIs(g.handle(self.press, 1), GestureResult.PRESSED)
            self.assertIs(g.handle(FocusEvent(True), 2), GestureResult.IGNORED)
            self.assertIs(g.handle(replace(self.press, button="right"), 3), GestureResult.IGNORED)
            self.assertIs(g.handle(event, 4), GestureResult.CANCELLED)
            self.assertEqual((g.held, g.clicks), (False, 0))
            self.assertIs(g.handle(self.release, 5), GestureResult.IGNORED)
        for _ in range(2):
            g.handle(self.press, 6)
            self.assertIs(g.handle(self.release, 6), GestureResult.CLICKED)
            self.assertEqual(g.clicks, 1)
        g.handle(self.press, 7)
        self.assertIs(g.sync(1, 2, 7, 1), GestureResult.CANCELLED)
        self.assertIs(g.handle(self.release, 8), GestureResult.IGNORED)
        self.assertIs(g.sync(1, 2, 0, 1), GestureResult.IGNORED)
        self.assertIs(g.handle(self.press, 9), GestureResult.IGNORED)

    def test_validation_preserves_hold(self):
        for options in (dict(repeat_ms=-1), dict(repeat_ms=2**32), dict(slop_px=65536)):
            with self.assertRaises(ValueError):
                Gesture(**options)
        with self.assertRaises(TypeError):
            Gesture(slop_px=True)
        g = Gesture(2**32 - 1, 65535)
        g.sync(1, 2, 8, 1)
        g.handle(self.press, 0)
        with self.assertRaises(TypeError):
            copy.copy(g)
        with ThreadPoolExecutor(1) as pool, self.assertRaises(RuntimeError):
            pool.submit(g.cancel).result()
        with self.assertRaises(ValueError):
            g.sync(1, 2, 8193, 1)
        with self.assertRaises(ValueError):
            g.sync(1, 2, 8192, 1)  # Valid dimensions, but extends beyond the native grid.
        with self.assertRaises(TypeError):
            g.handle(self.release, False)
        for now in (-1, 2**64):
            with self.assertRaises(ValueError):
                g.handle(self.release, now)
        with self.assertRaises(ValueError):
            g.handle(MouseEvent("left", "move", 0, 0, pixel=MousePixel(0, 0, 65536, 16)), 2)
        self.assertIs(g.handle(self.release, 2**64 - 1), GestureResult.CLICKED)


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


class TestTheme(unittest.TestCase):
    def test_from_colors_checks_both_palettes(self):
        for bg, high in ((0x151924, False), (0x808080, False), (0, True), (0xFFFFFF, True)):
            with self.subTest(bg=bg, high=high):
                theme = Theme.from_colors(bg, bg, bg, high_contrast=high)
                self.assertEqual(theme.bg, bg)
                for mode in (Mode.RGB, Mode.INDEXED):
                    for paper in (theme.bg, theme.selected):
                        for color in (theme.fg, theme.muted, theme.accent):
                            self.assertGreaterEqual(contrast_ratio(color, paper, mode), 7 if high else 4.5)
                    self.assertGreaterEqual(contrast_ratio(theme.edge, theme.accent, mode), 3)
                    if high:
                        self.assertGreaterEqual(contrast_ratio(theme.edge, bg, mode), 3)
                with Tidal(8, 1) as ui:
                    ui.button(0, 0, 8, 1, "Run", focused=True, theme=theme)
                    cell = ui.cell_at(2, 0)
                    self.assertEqual((cell.fg, cell.bg), (theme.accent, bg))

    def test_from_colors_invalid_or_unachievable(self):
        with self.assertRaisesRegex(ValueError, "contrast"):
            Theme.from_colors(0x808080, 0xffffff, 0, high_contrast=True)
        for colors in ((-1, 1, 2), (0, 1 << 24, 2), (1, 2, -1)):
            with self.assertRaises(ValueError):
                Theme.from_colors(*colors)
        with self.assertRaises(TypeError):
            Theme.from_colors(True, 1, 2)
        with self.assertRaises(TypeError):
            Theme.from_colors(0, 1, 2, high_contrast=1)

    def test_presets_preserve_default_and_positional_fields(self):
        self.assertEqual(Theme(), Theme(0x0B0E18, 0xF2F1FC, 0x959FBC, 0x303A55, 0x69E1E5, 0x24223D))
        self.assertEqual(astuple(Theme.DUSK),
                         (0x101321, 0xE5E8F4, 0x9DA8CA, 0x343E59, 0xFFC18F, 0x252C45))
        self.assertEqual(astuple(Theme.HIGH_CONTRAST_DARK),
                         (0x000000, 0xFFFFFF, 0xBCD6ED, 0x626E79, 0x7CFFF6, 0x101528))
        self.assertEqual(astuple(Theme.HIGH_CONTRAST_LIGHT),
                         (0xFFFFFF, 0x081420, 0x30184A, 0x72798A, 0x001756, 0xE5F0FF))
        with self.assertRaises(AttributeError):
            Theme.DUSK.accent = 0
        self.assertEqual(replace(Theme.DUSK, accent=0).accent, 0)
        self.assertEqual(Theme.DUSK.accent, 0xFFC18F)

    def test_picker_selection_and_button_focus(self):
        # Expected xterm indices for background, selection and accent.
        for theme, indices in ((Theme.DUSK, (233, 236, 216)),
                               (Theme.HIGH_CONTRAST_DARK, (16, 234, 123)),
                               (Theme.HIGH_CONTRAST_LIGHT, (231, 255, 17))):
            with Tidal(7, 4) as ui, Picker(["One", "Two"]) as picker:
                picker.draw(ui, 0, 0, 7, 3, focused=False, theme=theme)
                ui.button(0, 3, 7, 1, "Go", focused=True, theme=theme)
                self.assertEqual(ui.snapshot(), "Filter \n> One  \n  Two  \n  Go   ")
                for mode in Mode:
                    ui.set_mode(mode)
                    frame = ui.render().decode()
                    if mode == Mode.MONO:
                        self.assertNotIn("38;", frame)
                        self.assertNotIn("48;", frame)
                        self.assertIn("\x1b[0;1;4m> One  ", frame)
                        self.assertIn("\x1b[0;1;7m  Go   ", frame)
                        continue
                    if mode == Mode.INDEXED:
                        bg, selected, accent = (f"5;{i}" for i in indices)
                    else:
                        bg, selected, accent = ("2;" + ";".join(map(str, rgb.to_bytes(3, "big")))
                                                for rgb in (theme.bg, theme.selected, theme.accent))
                    self.assertIn(f"\x1b[0;1;4;38;{accent};48;{selected}m> One  ", frame)
                    self.assertIn(f"\x1b[0;1;7;38;{accent};48;{bg}m  Go   ", frame)

    def test_narrow_virtual_list_keeps_label_and_highlight(self):
        rows = VirtualList(2)
        label = ("猫", "abc").__getitem__
        with Tidal(3, 2, mode="mono") as ui:
            rows.draw(ui, label, theme=Theme.DUSK)
            self.assertEqual(ui.snapshot(), "猫 \nabc")
            self.assertIn("\x1b[0;1;7m猫 ", ui.render().decode())
            ui.resize(2, 2)
            rows.draw(ui, label, focused=False, theme=Theme.HIGH_CONTRAST_LIGHT)
            self.assertEqual(ui.snapshot(), "猫\nab")
            self.assertIn("\x1b[0;1;4m猫", ui.render().decode())
            ui.resize(1, 2)
            rows.draw(ui, label, theme=None)
            self.assertEqual(ui.snapshot(), "…\na")
            with self.assertRaises(TypeError):
                rows.draw(ui, label, theme="dusk")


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
                async def validate():
                    token, text = field.revision, field.submission()
                    if text is None:
                        return None
                    valid = await asyncio.to_thread(str.isalpha, text)
                    if field.revision == token and field.can_submit:
                        return valid
                    return None

                def replace_and_restore():
                    field.text = "ops"
                    field.text = "dev"

                loop = asyncio.get_running_loop()
                loop.call_soon(replace_and_restore)
                self.assertIsNone(await validate())
                self.assertTrue(await validate())
                loop.call_soon(field.insert, "!")
                self.assertIsNone(await validate())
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
            before = area.state, area.revision
            for widget in (field, area):
                widget.cancel_paste()
                widget._dispatch(tidal._EVENT.pack(6, 0, 0, 0, 0, 0))
                self.assertEqual(widget.selected_text, "ol")
            self.assertTrue(field.state.rejected)
            self.assertFalse(field.can_submit)
            self.assertEqual((area.state, area.revision), before)
            self.assertEqual(area.text, "old!")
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


class TestDataGrid(unittest.TestCase):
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
        grid.close()
        with self.assertRaisesRegex(RuntimeError, "closed"):
            grid.width(0)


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
    def prompt(self, name, keys, expected, *, cli=True, redirected=True, rows=0):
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
                os.write(master, keys)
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

    def test_cancellation(self):
        self.prompt("pick", b"\x03", b"", cli=False, redirected=False)
        self.prompt("pick_many", b"\t\x03", b"")
        self.prompt("pick_many", b"\t\x1b", b"")
        self.prompt("pick_many", b"\t\x1b[200~bad\nline\x1b[201~\r\x03", b"")
        self.prompt("pick", None, b"")


class TestMultiPicker(unittest.TestCase):
    def test_builtin_picker_rows_need_a_readable_caption(self):
        enter = KeyEvent("enter")
        for widget in (Picker, MultiPicker):
            with self.subTest(widget=widget), widget(["Ready", "      東京", "\u200b"]) as p, Tidal(8, 5) as ui:
                p.draw(ui)
                p.handle(MouseEvent("left", "press", 1, 2))
                self.assertEqual(p.selected, 1)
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


class TestTextAreaWrap(unittest.TestCase):
    def test_visual_rows_and_logical_coordinates(self):
        with TextArea("abc defg") as editor, Tidal(6, 2) as ui:
            self.assertIsNone(editor.wrap)
            self.assertEqual(editor.height_for_width(6), 1)
            for mode, start in (("word", 4), ("glyph", 6)):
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


if __name__ == "__main__":
    unittest.main()
