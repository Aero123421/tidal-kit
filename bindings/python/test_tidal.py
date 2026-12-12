"""Run python3 bindings/python/test_tidal.py from the repository root."""
import copy
import unittest
from concurrent.futures import ThreadPoolExecutor

from tidal import (Attr, Batch, Decoder, FocusEvent, KeyEvent, Mode,
                   MouseEvent, PasteEvent, Tidal)


class TestTidal(unittest.TestCase):
    def test_snapshot(self):
        with Tidal(6, 2) as ui:
            ui.text(1, 0, "海e\u0301")
            self.assertEqual(ui.snapshot(), " 海e\u0301  \n      ")
            self.assertTrue(ui.render())
            ui.snapshot()
            self.assertEqual(ui.render(), b"")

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


if __name__ == "__main__":
    unittest.main()
