"""Pixel drawing, vector paths and image display."""
import copy
import ctypes
import math
import pickle
import struct
import unittest
import zlib
from concurrent.futures import ThreadPoolExecutor
from contextlib import ExitStack
from unittest.mock import patch

import tidal
from tidal import (
    Attr, Choice, DataGrid, DiffView, Field, FillRule, FilterIndex, Focus, Gesture, Gradient,
    GradientStop, GridRect, Hint, HintBarOptions, ImageMetrics, ImageViewport, KeyEvent, Mode, MultiPicker, Oklch,
    PaneMap, PathBounds, PathCommand as P, PathNearest, Picker, PixelSurface, PngError,
    PngStatus, Region, Sampling, Scale, Slider, Split, Style, TextArea, TextMetrics, Theme, Tidal, TrackSpec,
    Transform, VectorPath, arrange, contrast_ratio, flow, graphemes, indexed_color, measure_form_row,
    measure_hint_bar, measure_hints,
)


def rgba_png(width, height, pixels):
    def chunk(tag, payload):
        return (struct.pack(">I", len(payload)) + tag + payload
                + struct.pack(">I", zlib.crc32(tag + payload)))

    header = struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)
    stride = width * 4
    rows = b"".join(b"\0" + pixels[i:i + stride] for i in range(0, len(pixels), stride))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header)
            + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))


def atlas(scalar="海"):
    # One 3×2 mask, with a negative left bearing and an 8.25 px advance.
    return (struct.pack("<4sHHIIHHhhHH", b"TKA1", 0, 1, ord(scalar), 28, 3, 2, -1, 2, 528, 16)
            + bytes.fromhex("ff80000040ff"))


class TestPixels(unittest.TestCase):
    def test_present_hint_bar_headless_and_expired_owners(self):
        with PixelSurface(2, 2) as p, Tidal(16, 2) as ui:
            p.clear(0x123456)
            before = p.rgb()
            items = [Hint("S", "保存")]
            expected = measure_hint_bar(items, 16, 2)
            self.assertEqual(p.present_hint_bar(ui, 0, 0, 16, 2, iter(items)), expected)
            self.assertIn("S 保存", ui.snapshot())
            self.assertEqual(p.rgb(), before)
            with self.assertRaises(TypeError):
                p.present_hint_bar(None, 0, 0, 16, 2, items)

            def resize():
                yield Hint("A")
                ui.resize(17, 2)

            with self.assertRaises(RuntimeError):
                p.present_hint_bar(ui.view(0, 0, 16, 2), 0, 0, 16, 2, resize())

            def close():
                yield Hint("B")
                p.close()

            ui.clear()
            with self.assertRaises(RuntimeError):
                p.present_hint_bar(ui, 0, 0, 16, 2, close())
            self.assertNotIn("B", ui.snapshot())

    def test_present_hint_bar_stages_only_matching_geometry(self):
        items = [Hint("S", "Save"), Hint("Q", "Quit")]
        opts = HintBarOptions(variant="keycaps", theme=Theme.DUSK, primary=0, trailing=1,
                              surface=Style(1, 0x456789))
        expected = measure_hint_bar(items, 20, 3, opts)
        staged = []

        def size(ctx, area, metrics):
            self.assertEqual(list(area), [3, 2, 20, 1])
            metrics[:] = 200, 24, 10, 24
            return 1

        def submit(ctx, area, data, length, w, h, bg):
            self.assertEqual(list(area), [3, 2, 20, 1])
            self.assertEqual((w, h, length), (200, 24, 14400))
            staged.append((ctypes.string_at(data, length), bg))
            return 0  # Even a declined submission leaves the cell bar intact.

        with PixelSurface(1, 1) as p, Tidal(25, 6) as ui, ExitStack() as stack:
            canvas = ui.view(2, 1, 21, 4)
            stack.enter_context(patch.object(ui._lib, "tidal_overlay_size", size, create=True))
            stack.enter_context(patch.object(ui._lib, "tidal_overlay_rgb", submit, create=True))

            def draw(rows=items, options=opts):
                return p.present_hint_bar(canvas, 1, 1, 99, 99, iter(rows), options)

            with p.clip(0, 0, 1, 1):
                self.assertEqual(draw(), expected)
            with patch.object(p._lib, "tidal_pixels_hint_bar", None):
                self.assertEqual(draw(), expected)
            with patch.object(p._lib, "tidal_pixels_resize", return_value=0):
                self.assertEqual(draw(), expected)
            self.assertEqual((p.width, p.height), (1, 1))
            self.assertEqual(draw([], HintBarOptions()).shown, 0)
            self.assertEqual(draw([Hint("S", "保存")], HintBarOptions()).shown, 1)
            self.assertIn("保存", ui.snapshot())
            with patch.object(ui._lib, "tidal_overlay_rgb", None):
                self.assertEqual(draw(), expected)
            paint = p._lib.tidal_pixels_hint_bar

            def shifted(*args):
                shown = paint(*args)
                args[-2][0] += 1  # Simulate a pixel library that offsets the frame.
                return shown

            with patch.object(p._lib, "tidal_pixels_hint_bar", shifted):
                self.assertEqual(draw(), expected)
            self.assertEqual(staged, [])
            self.assertEqual(draw(), expected)
            self.assertEqual(staged, [(p.rgb(), 0x456789)])
            self.assertIn("Save", ui.snapshot())
            draw(options=HintBarOptions(theme=Theme.DUSK))
            self.assertEqual(staged[-1][1], Theme.DUSK.bg)
            reverse = draw(options=HintBarOptions(surface=Style(0x123456, 0xFFFFFF, Attr.REVERSE)))
            self.assertEqual(reverse.background, 0x123456)
            self.assertEqual(staged[-1][1], reverse.background)

    def test_keep_gap_matches_cell_and_pixel_hits_at_the_breakpoint(self):
        items = [Hint("x"), Hint("q", priority=10)]
        opts = HintBarOptions(keep_gap=True)
        with PixelSurface(40, 24) as pixels, Tidal(4, 1) as ui:
            for width, shown in ((3, 1), (4, 2)):
                expected = measure_hint_bar(items, width, 1, opts)
                self.assertEqual(expected.shown, shown)
                self.assertEqual(pixels.present_hint_bar(ui, 0, 0, width, 1, items, opts), expected)
                bar = pixels.hint_bar(0, 0, width * 10, 24, items, opts)
                self.assertEqual(bar.cells, expected)
                for x in range(width):
                    self.assertEqual(bar.hit(x * 10, 0), expected.hit(x, 0))

    def test_reserved_columns_are_inert_in_pixels(self):
        items = [Hint("x"), Hint("q")]
        opts = HintBarOptions(reserve=(4,))
        with PixelSurface(120, 24) as p:
            bar = p.hint_bar(0, 0, 120, 24, items, opts)
            self.assertEqual(bar.cells, measure_hint_bar(items, 12, 1, opts))
            self.assertIsNone(bar.hit(30, 0))
            self.assertEqual(bar.hit(60, 0), 1)

    def test_hint_bar_clip_and_pixel_hits(self):
        items = [Hint("W", "Write"), Hint("Esc", "Close"), Hint("Q", "Quit", "")]
        with PixelSurface(256, 128) as p:
            for variant in ("minimal", "keycaps", "segmented", "floating", "toolbar"):
                opts = HintBarOptions(variant=variant, wrap=True, disabled=(1,), focused=0)
                p.clear(0xFF00FF)
                with p.clip(12, 0, 230, 128):
                    bar = p.hint_bar(5, 3, 247, 122, iter(items), opts)
                self.assertEqual(bar.cells, measure_hint_bar(items, 24, 5, opts))
                self.assertEqual(bar.area, GridRect(5, 3, 247, 122))
                self.assertEqual(bar.clip, GridRect(12, 3, 230, 122))
                self.assertEqual((bar.cell_width, bar.cell_height), (10, 24))
                self.assertEqual(p.color_at(11, 3), 0xFF00FF)
                self.assertNotEqual(p.color_at(12, 3), 0xFF00FF)
                for i, slot in enumerate(bar.cells.slots):
                    x, y, w, h = bar.rect(slot.bounds)
                    if w:
                        # A toolbar caption can end in the clipped part of
                        # the last cell. Only its visible pixels are active.
                        last = min(x + w, bar.clip.x + bar.clip.width) - 1
                        self.assertEqual(bar.hit(last, y + h - 1), None if i == 1 else i)
                        if last < x + w - 1:
                            self.assertIsNone(bar.hit(last + 1, y + h - 1))
                for x in (4, 5, 11, 12, 14, 15, 241, 242, 251, 252):
                    for y in (2, 3, 26, 27, 124, 125):
                        index = bar.cells.hit((x - 5) // 10, (y - 3) // 24)
                        self.assertEqual(bar.hit(x, y), index if 12 <= x < 242 and 3 <= y < 125 else None)
            with self.assertRaises(TypeError):
                bar.hit(0, True)

    def test_hint_bar_fallback_and_atlas(self):
        with PixelSurface(240, 32) as p:
            p.clear(0xABCDEF)
            before = p.rgb()
            self.assertIsNone(p.hint_bar(0, 0, 240, 32, [Hint("A"), Hint("B", "保存")]))
            self.assertIsNone(p.hint_bar(0, 0, 240, 32, [Hint("A")], cell_height=4))
            self.assertEqual(p.hint_bar(0, 0, 240, 32, []).cells.shown, 0)
            self.assertEqual(p.rgb(), before)
            p.set_atlas(atlas())
            # This atlas contains a 16 px mask. At 10 × 19 the bar uses 16 px.
            bar = p.hint_bar(0, 0, 240, 32, [Hint("A", "海")], cell_width=10, cell_height=19)
            self.assertEqual(bar.cells.shown, 1)
            self.assertEqual(bar.rect(bar.cells.slots[0].key), GridRect(0, 0, 10, 19))
            self.assertNotEqual(p.rgb(), before)
            p.clear_atlas()
            self.assertIsNone(p.hint_bar(0, 0, 240, 32, [Hint("A", "海")]))

    def test_hint_bar_validation_and_lifetime(self):
        with PixelSurface(40, 24) as p:
            p.clear(0x123456)
            before = p.rgb()
            with patch.object(p, "_lib", object()), self.assertRaises(NotImplementedError):
                p.hint_bar(0, 0, 40, 24, [])
            with patch.object(p._lib, "tidal_pixels_hint_bar", return_value=0xFFFFFFFF):
                with self.assertRaises(ValueError):
                    p.hint_bar(0, 0, 40, 24, [])
            for kwargs in (dict(cell_width=0), dict(cell_height=8193), dict(cell_width=True),
                           dict(options=HintBarOptions(pressed=1)), dict(options=HintBarOptions(gap=8193))):
                with self.assertRaises((TypeError, ValueError)):
                    p.hint_bar(0, 0, 40, 24, [Hint("A")], **kwargs)
            for area in ((1, 0, 8192, 24), (0, 0, 1 << 32, 1), (0, 8192, 1, 1), (-1, 0, 1, 1)):
                with self.assertRaises(ValueError):
                    p.hint_bar(*area, [Hint("A")])
            with self.assertRaises(ValueError):
                p.hint_bar(0, 0, 40, 24, [Hint("A", "é" * (1 << 19))])
            self.assertEqual(p.rgb(), before)
            layout = p.hint_bar(0, 0, 8192, 8192, [Hint("A")] * 64)
            self.assertEqual(layout.cells.shown, 64)
            self.assertIsNone(layout.hit(60, 0))

            def close():
                yield Hint("A")
                p.close()

            with self.assertRaises(RuntimeError):
                p.hint_bar(0, 0, 40, 24, close())
        self.assertEqual(layout.hit(0, 0), 0)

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
        for operation in (p.rgb, p.clear, p.encode_png, lambda: p.width,
                          lambda: p.measure("a"), lambda: p.color_at(0, 0)):
            with self.assertRaises(RuntimeError):
                operation()

    def test_ownership(self):
        with PixelSurface(2, 1) as p, ThreadPoolExecutor(1) as pool:
            for fn in (copy.copy, copy.deepcopy, pickle.dumps):
                with self.assertRaises(TypeError):
                    fn(p)
            for fn in (p.rgb, p.close, p.encode_png, lambda: p.pixel(1, 0, 1)):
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

    def test_pixel_text_metrics(self):
        with PixelSurface(64, 24) as image:
            m = image.metrics("AV ", size=18, bold=True, tracking=0.25)
            self.assertIsInstance(m, TextMetrics)
            self.assertAlmostEqual(m.baseline, 0.864 * 18, places=5)
            self.assertLess(m.left, m.right)
            self.assertLess(m.top, m.bottom)
            self.assertEqual((m.fallback, m.missing), (0, 0))
            with self.assertRaises(AttributeError):
                m.left = 0
            with image.clip(0, 0, 1, 1):
                self.assertEqual(m, image.metrics(b"AV ", size=18, bold=True, tracking=0.25))
                self.assertEqual(image.text(2, 2, "AV ", size=18, bold=True, tracking=0.25), m.advance)
            self.assertFalse(any(image.rgb()))
            spaces = image.metrics("   ")
            self.assertGreater(spaces.advance, 0)
            self.assertEqual((spaces.left, spaces.top, spaces.right, spaces.bottom), (0, 0, 0, 0))
            self.assertEqual(image.metrics("AA", tracking=-64).advance, 0)
            self.assertGreater(image.metrics("海" * 1365 + "A").advance, 0)
            for bad in (b"\xff", "海" * 1366):
                with self.assertRaises(ValueError):
                    image.metrics(bad)
            with self.assertRaises(TypeError):
                image.metrics("abc", bold=1)
            with self.assertRaises(ValueError):
                image.metrics("abc", tracking=float("nan"))

    def test_atlas_copy_isolation_and_resize(self):
        with PixelSurface(8, 6) as image, PixelSurface(8, 6) as other:
            builtin = image.metrics("海")
            self.assertEqual((builtin.fallback, builtin.missing), (0, 1))
            data = bytearray(atlas())
            image.set_atlas(memoryview(data))
            data[:] = bytes(len(data))
            self.assertEqual(other.metrics("海"), builtin)
            self.assertEqual(image.metrics("海", size=17), other.metrics("海", size=17))
            self.assertFalse(any(image.rgb()))
            image.resize(12, 8)
            m = image.metrics("海", bold=True)
            self.assertEqual(m, image.metrics("海"))
            self.assertEqual((m.left, m.top, m.right, m.bottom), (-1, 2, 2, 4))
            self.assertEqual(m.advance, 8.25)
            self.assertEqual(image.measure("海"), m.advance)
            self.assertEqual(image.text(3, 0, "海", bold=True), m.advance)
            self.assertEqual(image.color_at(2, 2), 0xFFFFFF)
            self.assertEqual(image.color_at(4, 3), 0xFFFFFF)
            self.assertEqual(image.color_at(4, 2), 0)
            mixed = image.metrics("A海月", tracking=1)
            self.assertEqual((mixed.fallback, mixed.missing), (1, 1))
            self.assertEqual(mixed.advance, image.measure("A海月", tracking=1))
            self.assertEqual(mixed.advance, image.text(0, 0, "A海月", tracking=1))
            image.load_png_exact(rgba_png(1, 1, b"abc\xff"))
            self.assertEqual(image.metrics("海"), m)
            pixels = image.rgb()
            image.set_atlas(atlas("月"))
            self.assertEqual(image.metrics("海"), builtin)
            self.assertEqual(image.metrics("月"), m)
            image.clear_atlas()
            self.assertEqual(image.metrics("月"), other.metrics("月"))
            self.assertEqual(image.rgb(), pixels)

    def test_atlas_validation_and_lifetime(self):
        data = atlas()
        with PixelSurface(8, 6) as image, ThreadPoolExecutor(1) as pool:
            image.set_atlas(data)
            for bad in (b"", data[:-1], data + b"\0", bytes(16 * 1024 * 1024 + 1)):
                with self.assertRaises(ValueError):
                    image.set_atlas(bad)
                self.assertEqual(image.metrics("海").fallback, 1)
            with self.assertRaises(TypeError):
                image.set_atlas(None)
            calls = (image.clear_atlas, lambda: image.set_atlas(data), lambda: image.metrics("海"))
            for call in calls:
                with self.assertRaisesRegex(RuntimeError, "thread"):
                    pool.submit(call).result()
        for call in calls:
            with self.assertRaisesRegex(RuntimeError, "closed"):
                call()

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

    def test_png_owned_bytes_and_exact_round_trip(self):
        rgb = bytes(range(18))
        with PixelSurface(3, 2) as p:
            p.write_rgb(rgb)
            with p.clip(1, 0, 1, 1):
                png = p.encode_png()
            self.assertIsInstance(png, bytes)
            self.assertEqual(png, p.encode_png())
            self.assertEqual(p.rgb(), rgb)
            p.clear()
            self.assertNotEqual(png, p.encode_png())
            p.kitty(1, 3, 2)
            p.resize(1, 1)
        self.assertTrue(png.startswith(b"\x89PNG\r\n\x1a\n"))
        self.assertEqual(struct.unpack_from(">IIBBBBB", png, 16), (3, 2, 8, 2, 0, 0, 0))
        with PixelSurface(1, 1) as decoded:
            decoded.load_png_exact(png)
            self.assertEqual((decoded.width, decoded.height, decoded.rgb()), (3, 2, rgb))

    def test_png_encoding_failure_never_returns_old_bytes(self):
        with PixelSurface(1, 1) as p:
            p.encode_png()
            with patch.object(p._lib, "tidal_pixels_encode_png", return_value=0):
                with self.assertRaisesRegex(RuntimeError, "PNG encoding failed"):
                    p.encode_png()

    def test_kitty_owned_bytes(self):
        with PixelSurface(1, 1) as p:
            p.clear(0x010203)
            transfer = p.kitty(9, 2, 3)
            remove = p.remove_kitty(9)
            p.resize(64, 32)
            self.assertIn(b"m=1;", p.kitty(0xffffffff, 64, 16))
        self.assertEqual(transfer, b"\x1b_Ga=T,f=24,s=1,v=1,i=9,c=2,r=3,C=1,q=2,m=0;AQID\x1b\\")
        self.assertEqual(remove, b"\x1b_Ga=d,d=I,i=9,q=2;\x1b\\")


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
                if name in ("tidal_render_live", "tidal_live_size", "tidal_snapshot_svg",
                            "tidal_draw_rgb", "tidal_measure_image", "tidal_pixels_load_png_status",
                            "tidal_pixels_set_atlas", "tidal_pixels_metrics", "tidal_pixels_encode_png",
                            "tidal_pixels_color_at", "tidal_pixels_path_bounds", "tidal_pixels_transform_point",
                            "tidal_pixels_sample_gradient", "tidal_pixels_paint_rect",
                            "tidal_pixels_fill_gradient", "tidal_pixels_stroke_gradient",
                            "tidal_split_layout", "tidal_gesture_init", "tidal_slider_init", "tidal_pane_project",
                            "tidal_cell_at", "tidal_text_cursor",
                            "tidal_set_text_cursor", "tidal_ansi_line", "tidal_ansi_width",
                            "tidal_field_can_submit", "tidal_field_revision",
                            "tidal_field_cancel_paste", "tidal_textarea_cancel_paste",
                            "tidal_label_style", "tidal_checkbox", "tidal_button_ex", "tidal_fitted_width",
                            "tidal_grapheme_ends", "tidal_fit_text",
                            "tidal_restyle", "tidal_theme_from_colors", "tidal_markdown", "tidal_hints",
                            "tidal_oklch_from_rgb", "tidal_indexed_color",
                            "tidal_diff_find", "tidal_diff_draw_dusk", "tidal_layer_capture", "tidal_form_row",
                            "tidal_tiles_layout", "tidal_arrange", "tidal_flow", "tidal_scale_init",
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
                with self.assertRaisesRegex(NotImplementedError, "fit_text"):
                    ui.fit_text("new", 2)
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
            with self.assertRaisesRegex(NotImplementedError, "flow layout"):
                flow((0, 0, 1, 1), [(1, 1)])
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
                with self.assertRaisesRegex(NotImplementedError, "live rendering"):
                    ui.render_live()
                self.assertIsNone(tidal.live_size())
                with self.assertRaisesRegex(NotImplementedError, "SVG"):
                    ui.snapshot_svg()
                self.assertEqual(ui.snapshot(), "OK")
                self.assertIn(b"OK", ui.render_inline())
                self.assertEqual(p.measure("AV"), p.text(0, 0, "AV"))
                with self.assertRaisesRegex(NotImplementedError, "metrics"):
                    p.metrics("AV")
                with self.assertRaisesRegex(NotImplementedError, "atlas"):
                    p.set_atlas(atlas())
                with self.assertRaisesRegex(NotImplementedError, "atlas"):
                    p.clear_atlas()
                g = Gradient((0, 0), (1, 1), [GradientStop(0, 0), GradientStop(1, 1)])
                p.gradient(0, 0, 1, 1, 0, 1)
                with self.assertRaisesRegex(NotImplementedError, "gradient paints"):
                    g.sample(0, 0)
                with self.assertRaisesRegex(NotImplementedError, "gradient paints"):
                    p.paint_rect(0, 0, 1, 1, g)
                png = rgba_png(1, 1, b"abc\xff")
                p.load_png(png)
                self.assertEqual(p.rgb(), b"abc")
                with self.assertRaisesRegex(NotImplementedError, "PNG encoding"):
                    p.encode_png()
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

    def test_canvas_image_clips_before_fitting(self):
        rgb = b"\0\0\0\xff\xff\xff"
        with patch("tidal._load_pixels", side_effect=AssertionError), Tidal(8, 3) as ui:
            ui.fill(0, 0, 8, 3, ".")
            pane = ui.view(1, 0, 5, 2).view(2, 1, 9, 4)
            self.assertEqual(pane.measure_image(1, 0, 9, 4), ui.measure_image(4, 1, 2, 1))
            pane.draw_rgb(rgb, 2, 1, 1, 0, 9, 4, fit="stretch", mode="mono")
            self.assertEqual(ui.snapshot(), "........\n.... @..\n........")
            self.assertIsNone(pane.measure_image(x=3))
            pane.draw_rgb(rgb, 2, 1, x=3)
            for options in (dict(mode="bad"), dict(fit="bad"), dict(background=-1)):
                with self.assertRaises(ValueError):
                    pane.draw_rgb(rgb, 2, 1, x=3, **options)
            with self.assertRaises(ValueError):
                pane.draw_rgb(rgb, 1, 1, x=3)
            self.assertEqual(ui.snapshot(), "........\n.... @..\n........")
            ui.resize(6, 2)
            with self.assertRaises(RuntimeError):
                pane.measure_image()
            with self.assertRaises(RuntimeError):
                pane.draw_rgb(rgb, 2, 1)

    def test_draw_to_canvas_matches_raw(self):
        with Tidal(7, 3) as ui, PixelSurface(2, 1) as image:
            image.write_rgb(b"\0\0\0\xff\xff\xff")
            pane = ui.view(2, 1, 2, 1)
            image.draw_to(pane, width=4, fit="stretch", mode="mono")
            self.assertEqual(ui.snapshot().splitlines()[1], "   @   ")
            ui.render()
            pane.draw_rgb(image.rgb(), 2, 1, fit="stretch", mode="mono")
            self.assertEqual(ui.render(), b"")
            ui.resize(6, 2)
            with self.assertRaises(RuntimeError):
                image.draw_to(pane)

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
