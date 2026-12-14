"""Scales, traces, chart coordinates and gestures."""
import copy
import math
import sys
import unittest
from array import array
from concurrent.futures import ThreadPoolExecutor
from dataclasses import replace
from unittest.mock import patch

import tidal
from tidal import (
    Attr, Brush, BrushResult, Cell, FocusEvent, Gesture, GestureResult, GridRect, KeyEvent,
    Mode, MouseEvent, MousePixel, PaneMap, PasteEvent, PixelSurface, PixelTrace, SampleRange,
    Scale, SeriesPoint, Tidal, TracePlot,
)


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
