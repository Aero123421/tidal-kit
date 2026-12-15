"""Cell rendering, composition and styling."""
import copy
import math
import sys
import unittest
from concurrent.futures import ThreadPoolExecutor
from dataclasses import astuple, replace
from unittest.mock import MagicMock, patch

import tidal
from tidal import (
    Action, AnsiMatch, Attr, Batch, Canvas, Cell, Decoder, Focus, FocusEvent, IndexedColor, IndexedLine, KeyEvent,
    Layer, Mode, MouseEvent, Oklch, PasteEvent, Picker, Region, Style, TestScreen, TextArea, TextFit, Theme,
    Tidal, VirtualList, color_scale, contrast_ratio, indexed_color, ink, live_size, wrapped_height,
)


class TestTidal(unittest.TestCase):
    def test_snapshot_svg_preserves_text_mode_and_pending_frame(self):
        from xml.etree import ElementTree

        with Tidal(7, 1) as ui:
            ui.text(0, 0, "<海&⠿", fg=0x123456)
            glyphs = ui.snapshot_svg()
            parsed = ElementTree.fromstring(glyphs)
            self.assertEqual(parsed.tag, "{http://www.w3.org/2000/svg}svg")
            self.assertEqual(parsed.get("viewBox"), "0 0 70 20")
            self.assertIn("<海&⠿", "".join(parsed.itertext()).replace("\n", ""))
            self.assertIn("#123456", glyphs)
            dots = ElementTree.fromstring(ui.snapshot_svg(vector_dots=True))
            self.assertEqual(len(dots.findall(".//{*}circle")), 6)
            self.assertNotIn("⠿", "".join(dots.itertext()))
            self.assertIn("海".encode(), ui.render())
            self.assertEqual(ui.snapshot_svg(), glyphs)
            self.assertEqual(ui.render(), b"")
            ui.set_mode("mono")
            self.assertNotIn("#123456", ui.snapshot_svg())
            with self.assertRaises(TypeError):
                ui.snapshot_svg(vector_dots=1)
        with self.assertRaises(RuntimeError):
            ui.snapshot_svg()

    def test_screen_svg_and_native_failure(self):
        def draw(ui):
            ui.clear()
            ui.text(0, 0, "⠁")

        with TestScreen(2, 1, draw, lambda event: None) as screen:
            self.assertIn("⠁", screen.snapshot_svg())
            self.assertIn("<circle", screen.snapshot_svg(vector_dots=True))
            self.assertTrue(screen.render())

        with Tidal(1, 1) as ui, patch.object(ui._lib, "tidal_snapshot_svg") as snapshot:
            for size in (0xFFFFFFFF, (64 << 20) + 1):
                snapshot.return_value = size
                with self.assertRaisesRegex(RuntimeError, "snapshot failed"):
                    ui.snapshot_svg()
            snapshot.side_effect = (10, 11)
            with self.assertRaisesRegex(RuntimeError, "snapshot changed"):
                ui.snapshot_svg()

    def test_fit_text_reserves_only_on_overflow_and_preserves_input(self):
        with Tidal(8, 1) as ui:
            self.assertEqual(ui.fit_text("", 0, ellipsis=True), TextFit("", 0, False))
            self.assertEqual(ui.fit_text("a", 0), TextFit("", 0, True))
            self.assertEqual(ui.fit_text("海", 1, ellipsis=True), TextFit("", 0, True))
            self.assertEqual(ui.fit_text("A海", 3, ellipsis=True), TextFit("A海", 3, False))
            self.assertEqual(ui.fit_text("A海!", 3), TextFit("A海", 3, True))
            self.assertEqual(ui.fit_text("A海!", 3, ellipsis=True), TextFit("A", 1, True))
            self.assertEqual(ui.fit_text("海!".encode(), 2), TextFit("海".encode(), 2, True))
            self.assertEqual(ui.fit_text(b"\xff\0X", 2), TextFit(b"\xff\0", 2, True))
            self.assertEqual(ui.fit_text(b"x", 0xFFFFFFFF), TextFit(b"x", 1, False))
            self.assertEqual(ui.snapshot(), " " * 8)

    def test_fit_text_respects_editing_and_display_boundaries(self):
        with Tidal(5, 1) as ui:
            self.assertEqual(ui.fitted_width("क्षि", 1), 1)
            self.assertEqual(ui.fit_text("क्षि", 1), TextFit("", 0, True))
            for cluster in ("क्षि", "👩🏾‍💻", "e" + "\u0301" * 150):
                width = ui.measure(cluster)
                with self.subTest(cluster=cluster):
                    self.assertEqual(ui.fit_text("A" + cluster, width), TextFit("A", 1, True))
                    self.assertEqual(ui.fit_text(cluster, width, ellipsis=True), TextFit(cluster, width, False))
                    self.assertEqual(ui.fit_text(cluster + "!", width), TextFit(cluster, width, True))

    def test_fit_text_canvas_lifetime_and_validation(self):
        with Tidal(4, 1) as ui:
            view = ui.view(1, 0, 2, 1)
            fit = view.fit_text("abc", view.width, ellipsis=True)
            self.assertEqual(fit, TextFit("a", 1, True))
            with self.assertRaises(AttributeError):
                fit.cells = 2
            for limit in (-1, 2**32):
                with self.assertRaises(ValueError):
                    ui.fit_text("x", limit)
            with self.assertRaises(ValueError):
                ui.fit_text("é" * (2**19 + 1), 1)
            with self.assertRaises(TypeError):
                ui.fit_text("x", True)
            with self.assertRaises(TypeError):
                ui.fit_text("x", 1, ellipsis=1)
            with self.assertRaises(TypeError):
                ui.fit_text(None, 1)
            with patch.object(ui._lib, "tidal_fit_text", return_value=0), self.assertRaises(RuntimeError):
                ui.fit_text("x", 1)
            ui.resize(5, 1)
            with self.assertRaises(RuntimeError):
                view.fit_text("x", 1)
        with self.assertRaises(RuntimeError):
            ui.fit_text("x", 1)
        self.assertEqual(fit.prefix, "a")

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

    def test_live_size_validates_output_stream(self):
        for stream in ("stdin", "STDOUT", 1, None):
            with self.assertRaises(ValueError):
                live_size(stream)

    @unittest.skipUnless(sys.platform in ("linux", "darwin"), "Requires a POSIX PTY")
    def test_live_size_uses_process_outputs_with_piped_input(self):
        import subprocess
        from pathlib import Path

        # Leave the runner's descriptors alone while exercising both outputs.
        script = r"""
import contextlib, fcntl, io, os, struct, termios
from tidal import live_size
os.environ["TERM"] = "xterm-256color"
assert live_size() is None and live_size("stdout") is None
master, slave = os.openpty()
before = termios.tcgetattr(slave)
def resize(cols, rows):
    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))
resize(24, 3)
os.dup2(slave, 1)
assert live_size("stdout") == (23, 3) and live_size() is None
resize(2, 1)
assert live_size("stdout") == (1, 1)
resize(1, 1)
assert live_size("stdout") is None
resize(24, 3)
saved = os.dup(2)
try:
    os.dup2(slave, 2)
    with contextlib.redirect_stderr(io.StringIO()):
        assert live_size() == live_size("stderr") == (23, 3)
    os.environ["TERM"] = "dumb"
    assert live_size() is None and live_size("stdout") is None
finally:
    os.dup2(saved, 2)
assert termios.tcgetattr(slave) == before
"""
        flag = "-I" if sys.flags.isolated else "-E"
        child = subprocess.run([sys.executable, flag, "-c", script], cwd=Path(tidal.__file__).parent,
                               input=b"", capture_output=True, timeout=10)
        self.assertEqual(child.returncode, 0, child.stderr)

    def test_live_updates_logs_and_reuse(self):
        with Tidal(12, 2) as ui:
            self.assertEqual(ui.render_live("clear"), b"")
            ui.text(0, 0, "Build")
            ui.text(0, 1, "10%")
            first = ui.render_live()
            self.assertEqual(ui.render_live(), b"")
            ui.text(0, 1, "20%")
            self.assertIn(b"2", ui.render_live("update"))
            logged = ui.render_live("log", "Step 海")
            self.assertLess(logged.index("Step 海".encode()), logged.index(b"Build"))
            self.assertEqual(ui.render_live(), b"")
            self.assertTrue(ui.render_live("clear"))
            self.assertEqual(ui.render_live("clear"), b"")
            self.assertIn(b"Build", ui.render_live("finish"))
            self.assertEqual(ui.render_live("clear"), b"")
            self.assertIn(b"Build", ui.render_live())
            self.assertTrue(ui.render_live("finish"))
        self.assertIn(b"10%", first)
        with self.assertRaisesRegex(RuntimeError, "closed"):
            ui.render_live()

    def test_live_plain_preserves_terminal_diff(self):
        with Tidal(8, 3) as ui:
            ui.text(0, 0, "  Ready")
            ui.text(0, 2, "海")
            self.assertEqual(ui.render_live(plain=True), b"")
            self.assertEqual(ui.render_live("finish", plain=True), "  Ready\n\n海\n".encode())
            self.assertIn(b"Ready", ui.render_live())
            self.assertEqual(ui.render_live("clear", plain=True), b"")
            self.assertEqual(ui.render_live("log", b"done", plain=True), b"done\n")
            self.assertEqual(ui.render_live("log", plain=True), b"\n")
            self.assertEqual(ui.render_live(), b"")
            ui.text(0, 2, "月")
            self.assertEqual(ui.render_live("finish", plain=True), "  Ready\n\n月\n".encode())
            self.assertIn("月".encode(), ui.render_live())
            self.assertTrue(ui.render_live("clear"))

    def test_live_log_sanitizes_controls_and_checks_arguments(self):
        with Tidal(8, 1) as ui:
            hostile = b"a\x1b[2J\r\n\0b"
            line = ui.render_live("log", hostile, plain=True)
            self.assertTrue(line.endswith(b"b\n"))
            self.assertEqual(line.count(b"\n"), 1)
            for control in (b"\x1b", b"\r", b"\0"):
                self.assertNotIn(control, line)
            self.assertNotIn(b"\x1b[2J", ui.render_live("log", hostile))
            self.assertEqual(ui.render_live("clear"), b"")
            for action in ("update", "finish", "clear", "unknown"):
                with self.assertRaises(ValueError):
                    ui.render_live(action, "unexpected")
            with self.assertRaises(ValueError):
                ui.render_live("log", b"x" * (2**20 + 1))
            with self.assertRaises(TypeError):
                ui.render_live("log", None)
            with self.assertRaises(TypeError):
                ui.render_live(plain=1)
            with patch.object(ui._lib, "tidal_render_live", return_value=0xFFFFFFFF):
                with self.assertRaisesRegex(RuntimeError, "rendering failed"):
                    ui.render_live()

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

    def test_indexed_line_searches_visible_columns(self):
        data = (b"\x1b]8;;https://hidden.test\x07" + "A\x1b[31m海\x1b[0m".encode() +
                b"\x1b]8;;\x07\0\x1b[2JB\t" + "Σe\x1b[34m\u0301".encode() + b"\xff\nnext")
        with IndexedLine(data) as line:
            self.assertEqual(line.width, 11)
            hit = line.find("a海b")
            self.assertEqual(hit, AnsiMatch(0, 4))
            self.assertEqual(line.find("海b".encode()), (1, 4))
            self.assertEqual(line.find("    σ"), (4, 9))
            self.assertEqual(line.find("\u0301"), (9, 10))
            self.assertEqual(line.find("\ufffd"), (10, 11))
            for missing in ("", b"\x00", "hidden", "next", "é", "2J"):
                self.assertIsNone(line.find(missing))
            with Tidal(11, 1) as ui:
                self.assertEqual(line.draw(ui, colors="plain", highlight=hit), 11)
                self.assertEqual(ui.snapshot(), "A海B    Σe\u0301\ufffd")
                self.assertNotIn(b"hidden", ui.render())
        self.assertEqual((hit.start, hit.end), (0, 4))

    def test_indexed_find_case_and_direction(self):
        with IndexedLine("aba\x1b[31mba ABA") as line:
            self.assertEqual(line.find("aba"), AnsiMatch(0, 3))
            self.assertEqual(line.find(b"ABA", case_sensitive=True), AnsiMatch(6, 9))
            self.assertEqual(line.find("aba", backward=True), AnsiMatch(6, 9))
            self.assertEqual(line.find("aba", case_sensitive=True, backward=True), AnsiMatch(2, 5))
            self.assertIsNone(line.find("aBa", case_sensitive=True))
            self.assertIsNone(line.find("", backward=True))
            for options in (dict(case_sensitive=0), dict(backward=1), dict(case_sensitive=True, backward=None)):
                with self.assertRaises(TypeError):
                    line.find("aba", **options)
            with self.assertRaises(TypeError):
                line.find("aba", True)
            for invalid in (b"\xff", b"x" * 513):
                with self.assertRaises(ValueError):
                    line.find(invalid, backward=True)
        with self.assertRaisesRegex(RuntimeError, "closed"):
            line.find("aba", case_sensitive=True)

        with IndexedLine("海σ\t海Σ") as line:
            self.assertEqual(line.find("海σ", backward=True), AnsiMatch(4, 7))
            self.assertEqual(line.find("海σ", backward=True, case_sensitive=True), AnsiMatch(0, 3))

    def test_indexed_find_on_a_library_without_search_options(self):
        lib = tidal._library(None)

        class Legacy:
            def __getattr__(self, name):
                if name == "tidal_ansi_index_find_ex":
                    raise AttributeError(name)
                return getattr(lib, name)

        with patch("tidal._library", return_value=Legacy()), IndexedLine("AbA") as line:
            self.assertEqual(line.find("aba"), AnsiMatch(0, 3))
            for options in (dict(case_sensitive=True), dict(backward=True)):
                with self.assertRaisesRegex(NotImplementedError, "find_ex"):
                    line.find("aba", **options)
            self.assertEqual(line.find("aba", case_sensitive=False, backward=False), AnsiMatch(0, 3))

    def test_indexed_pans_match_direct_ansi_styles_and_tab_expansion(self):
        value = "\x1b[1;7;38;2;17;34;51;48;2;68;85;102m" + "x" * 8191 + "海\t\x1b[0mend"
        with Tidal(12, 2) as ui:
            for tab_stop in (0, 7, 255):
                with IndexedLine(value, tab_stop=tab_stop) as line:
                    self.assertEqual(line.width, ui.ansi_width(value, tab_stop=tab_stop))
                    for policy in ("all", "foreground", "plain"):
                        for scroll in (8189, 8192, 0, line.width - 3, line.width):
                            ui.clear()
                            opts = dict(colors=policy, fg=12, bg=34, attrs=Attr.ITALIC, scroll=scroll)
                            width = ui.ansi_line(0, 0, value, tab_stop=tab_stop, **opts)
                            self.assertEqual(line.draw(ui, 0, 1, **opts), width)
                            self.assertEqual([ui.cell_at(x, 0) for x in range(12)],
                                             [ui.cell_at(x, 1) for x in range(12)])

    def test_indexed_highlight_and_ellipsis_in_local_cells(self):
        with IndexedLine("fooA\x1b[31m海\x1b[7mBxy\x1b[0m") as line, Tidal(12, 3) as ui:
            ui.fill(0, 0, 12, 3, "_")
            pane = ui.view(1, 1, 10, 2).view(2, 0, 6, 1)
            hit = line.find("a海B")
            self.assertEqual(hit, (3, 7))
            self.assertEqual(line.draw(pane, 1, 0, scroll=3, max_width=20, fg=12, bg=34, attrs=Attr.ITALIC,
                                       highlight=hit, ellipsis=True), 5)
            self.assertEqual(ui.snapshot(), "____________\n____A海B…___\n____________")
            for x, text, width in ((4, "A", 1), (5, "海", 2), (7, "B", 1)):
                self.assertEqual(ui.cell_at(x, 1), Cell(text, width, 34, 12, Attr(0)))
            self.assertEqual(ui.cell_at(8, 1), Cell("…", 1, 12, 34, Attr.ITALIC))
            style = Style(56, 78, Attr.UNDERLINE)
            self.assertEqual(line.draw(pane, scroll=3, colors="plain", highlight=(5, 6),
                                       highlight_style=style, ellipsis=True), 6)
            self.assertEqual(pane.cell_at(1, 0), Cell("海", 2, *style))
            self.assertEqual(pane.cell_at(5, 0).text, "y")  # A trailing reset alone does not clip.
            self.assertEqual(line.draw(pane, scroll=4, max_width=1, ellipsis=True), 1)
            self.assertEqual(pane.cell_at(0, 0).text, "…")
            ui.render()
            self.assertEqual(line.draw(pane, y=1), 0)
            self.assertEqual(line.draw(pane, x=6), 0)
            self.assertEqual(line.draw(pane, max_width=0), 0)
            self.assertEqual(ui.render(), b"")

    def test_indexed_limits_and_atomic_validation(self):
        with IndexedLine(b"") as empty:
            self.assertEqual(empty.width, 0)
            self.assertIsNone(empty.find("a"))
        with IndexedLine(b"x" * ((1 << 20) - 512) + "é".encode() * 256) as line:
            self.assertEqual(line.find("É" * 256), (line.width - 256, line.width))
        with self.assertRaises(ValueError):
            IndexedLine(b"\n" + b"x" * (1 << 20))
        with self.assertRaises(ValueError):
            IndexedLine("x", tab_stop=256)
        with IndexedLine("abc") as line, Tidal(4, 1) as ui:
            for query in (b"\xff", "é" * 256 + "a", b"a" * 513):
                with self.assertRaises(ValueError):
                    line.find(query)
            ui.text(0, 0, "keep")
            ui.render()
            for options in (dict(scroll=-1), dict(x=True), dict(y=-1), dict(max_width=-1),
                            dict(colors="mono"), dict(ellipsis=1), dict(attrs=64), dict(fg=-1),
                            dict(highlight=(-1, 0)), dict(highlight=(1,)), dict(highlight=(2, 1)),
                            dict(highlight=(0, 4)), dict(highlight=(0, True)), dict(highlight_style=1),
                            dict(highlight=(0, 1), highlight_style=Style(0, 0x1000000))):
                with self.subTest(options=options), self.assertRaises((TypeError, ValueError)):
                    line.draw(ui, **options)
            self.assertEqual(ui.snapshot(), "keep")
            self.assertEqual(ui.render(), b"")
            self.assertEqual(line.draw(ui, highlight=(3, 3)), 3)

    def test_indexed_lifetime_and_optional_library(self):
        lib = tidal._library(None)

        class Legacy:
            def __getattr__(self, name):
                if name.startswith("tidal_ansi_index_"):
                    raise AttributeError(name)
                return getattr(lib, name)

        with patch("tidal._library", return_value=Legacy()), Tidal(5, 1) as ui:
            self.assertEqual(ui.ansi_line(0, 0, "abc"), 3)
            with self.assertRaisesRegex(NotImplementedError, "IndexedLine"):
                IndexedLine("abc")

        with Tidal(4, 1) as ui:
            with IndexedLine("abc") as line:
                pane = ui.view(0, 0, 3, 1)
                with self.assertRaises(TypeError):
                    copy.copy(line)
                with self.assertRaises(RuntimeError):
                    line.__init__("new")
                with ThreadPoolExecutor(1) as pool:
                    for method in (line.close, lambda: line.width, lambda: line.find("a")):
                        with self.assertRaisesRegex(RuntimeError, "creating thread"):
                            pool.submit(method).result()
                with patch.object(line, "_lib", MagicMock(_handle=-1)), self.assertRaisesRegex(
                        ValueError, "same native library"):
                    line.draw(pane)
                ui.resize(3, 1)
                with self.assertRaisesRegex(RuntimeError, "expired"):
                    line.draw(pane)
                self.assertEqual(line.draw(ui), 3)
            line.close()
            for method in (lambda: line.width, lambda: line.find("a"), lambda: line.draw(ui)):
                with self.assertRaisesRegex(RuntimeError, "closed"):
                    method()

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

    def test_prose_breaks_keep_quotes_and_mixed_words_together(self):
        label = "海「空」へ"
        self.assertEqual(wrapped_height(label, 6), 2)
        self.assertEqual(wrapped_height(label, 6, wrap="prose"), 3)
        self.assertEqual(wrapped_height(label, 6, max_rows=2, wrap="prose"), 2)
        with Tidal(6, 3) as ui:
            self.assertEqual(ui.wrapped_text(0, 0, 6, 3, label.encode(), wrap="prose"), 3)
            self.assertEqual(ui.snapshot(), "海    \n「空」\nへ    ")
        with Tidal(8, 2) as ui:
            self.assertEqual(ui.wrapped_text(0, 0, 8, 2, "手順 CLIを開く", wrap="prose"), 2)
            self.assertEqual(ui.snapshot(), "手順 CLI\nを開く  ")

    def test_wrap_clip_and_glyphs(self):
        label = "a   b\r\n\r👩‍💻e\u0301\n海\r"
        self.assertEqual(wrapped_height(label, 3, wrap="glyph"), 5)
        for wrap in ("word", "glyph", "prose"):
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
            for data, wrap in (("海" * 350000, "word"), ("x", "character"), ("x", None)):
                with self.assertRaises(ValueError):
                    wrapped_height(data, 2, wrap=wrap)
                with self.assertRaises(ValueError):
                    ui.wrapped_text(0, 0, 2, 1, data, wrap=wrap)
            with self.assertRaises(ValueError):
                ui.wrapped_text(0, 0, 2, 1, "x", offset=2**32)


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
