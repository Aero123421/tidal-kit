"""Run the label proof against a checkout with the native and pixel libraries."""
import json
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
from integration import ROOT, TIMEOUT, TerminalTest, paste
from png_reference import decode_rgb

PY = ROOT / "bindings/python"
sys.path.insert(0, str(PY))
from proof import MAX_WIDTH, MAX_LABEL_BYTES, Sheet, ProofView, valid
from proof_board import BLUE, PAPER, ROSE, Ruler, draw_board
from tidal import Action, Field, FocusEvent, KeyEvent, MouseEvent, PasteEvent, PixelSurface, Tidal


def cli(*args):
    return subprocess.run([sys.executable, str(PY / "proof.py"), *args], stdin=subprocess.DEVNULL,
                          capture_output=True, cwd=ROOT, timeout=10)


def mask():
    # At size 16 this glyph starts one pixel left of the pen, two above the em,
    # and advances 8.25 pixels. The 3 x 2 mask needs a 10 x 18 box.
    return (struct.pack("<4sHHIIHHhhHH", b"TKA1", 0, 1, ord("海"), 28, 3, 2, -1, -2, 528, 16)
            + bytes.fromhex("ff80000040ff"))


class Batch(unittest.TestCase):
    def test_coverage_must_match_size_and_include_negative_bearings(self):
        with tempfile.TemporaryDirectory() as tmp:
            atlas = Path(tmp) / "sample.tka"
            atlas.write_bytes(mask())
            args = ("--atlas", str(atlas), "海")
            narrow = cli("--check", "--size", "16", "--width", "9", *args)
            self.assertEqual(narrow.returncode, 1, narrow.stderr)
            row = json.loads(narrow.stdout)["labels"][0]
            self.assertEqual((row["overflow"], row["required"], row["height"]), (1, 10, 18))
            self.assertEqual(row["ink"], [0, 0, 3, 2])
            self.assertEqual((row["fallback"], row["missing"], row["fits"]), (1, 0, False))
            fits = cli("--check", "--size", "16", "--width", "10", *args)
            self.assertEqual(fits.returncode, 0, fits.stderr)
            other = cli("--check", "--size", "17", *args)
            self.assertEqual(other.returncode, 1)
            self.assertEqual(json.loads(other.stdout)["labels"][0]["missing"], 1)
            png = cli("--png", "--size", "16", "--width", "10", *args)
            self.assertEqual(png.returncode, 0, png.stderr)
            data = decode_rgb(png.stdout, 10, 18)
            self.assertNotEqual(data[:3], PAPER.to_bytes(3, "big"))
            self.assertEqual(data[-3:], PAPER.to_bytes(3, "big"))

    def test_check_and_png_use_the_same_glyphs_and_width(self):
        args = ("--size", "36", "--width", "256", "--tracking", "-0.5", "--bold", "fjord ")
        data = cli("--png", *args)
        report = cli("--check", *args)
        self.assertEqual((data.returncode, report.returncode), (0, 0), (data.stderr, report.stderr))
        with PixelSurface(1, 1) as p:
            s = Sheet(p, ["fjord ", "fjord"], 256, 36, -.5, True)
            self.assertGreater(s.labels[0].width, s.labels[1].width)
            self.assertEqual(json.loads(report.stdout)["labels"][0], s.report()["labels"][0])
            self.assertEqual(decode_rgb(data.stdout, 256, s.labels[0].height), s.paint(s.labels[0], 256).rgb())
        for text in ("東京", "Too wide"):
            result = cli("--png", "--width", "8", text)
            self.assertEqual((result.returncode, result.stdout), (1, b""), result.stderr)
            self.assertIn(b"missing glyphs", result.stderr)

    def test_all_modes_reject_controls_before_entering_the_editor(self):
        for args, text in (((), "San\u200bJosé"), (("--check",), "A\u2028B"),
                           (("--snapshot", "42", "9"), "a\u2066b"), (("--png",), "x\ufeffy")):
            with self.subTest(args=args, text=text):
                result = cli(*args, text)
                self.assertEqual((result.returncode, result.stdout), (2, b""), result.stderr)
                self.assertIn(b"Label 1", result.stderr)

    def test_input_is_bounded_and_keeps_spaces_and_duplicates(self):
        with tempfile.TemporaryDirectory() as tmp:
            file = Path(tmp) / "labels.txt"
            file.write_bytes(b"\xef\xbb\xbfMap  \r\nMap  \r\n")
            report = cli("--check", "--file", str(file))
            self.assertEqual(report.returncode, 0, report.stderr)
            self.assertEqual([row["text"] for row in json.loads(report.stdout)["labels"]], ["Map  "] * 2)
            for data in (b"\xff", b"\nA", b"\x1b[30m", b"x" * 65537, b"A\n" * 129, b"\xc3\xa9" * 129):
                file.write_bytes(data)
                result = cli("--check", "--file", str(file))
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn(b"Traceback", result.stderr)
                self.assertFalse(result.stdout)
            for args in (("--tracking", "nan"), ("--snapshot", "5", "-1"), ("--width", "2049"),
                         ("--images", "sixel:0x24"), ("--file", str(file), "Label"), ("--png", "X", "Y")):
                result = cli(*args)
                self.assertEqual((result.returncode, result.stdout), (2, b""), result.stderr)


class View(unittest.TestCase):
    def setUp(self):
        pixels, board, field = PixelSurface(1, 1), PixelSurface(1, 1), Field(max_bytes=MAX_LABEL_BYTES)
        for resource in (pixels, board, field):
            self.addCleanup(resource.close)
        self.sheet = Sheet(pixels, ("A", "Helsinki", "Umeå", "海", "H" * 256), 114, 48, 0, False)
        self.view = ProofView(self.sheet, board, field, valid, MAX_WIDTH)

    def test_ruler_marks_the_exact_cut_and_preview_work_is_bounded(self):
        s = self.sheet
        item = s.labels[1]
        p = s.paint(item, item.width, (ROSE, BLUE))
        self.assertEqual((p.color_at(113, 0), p.color_at(114, 0)), (PAPER, ROSE))
        with PixelSurface(960, 315) as b:
            for width, height in ((960, 315), (192, 84), (310, 160)):
                b.resize(width, height)
                for item in s.labels:
                    ruler = Ruler.fit(width, height, item, s.width, False)
                    draw_board(b, s, item, ruler)
                    self.assertLessEqual(s.surface.width, 3072)
                    self.assertEqual(b.color_at(ruler.at(s.width), height // 2), BLUE)
        self.assertGreater(s.labels[-1].width, MAX_WIDTH)
        self.view.event(KeyEvent("char", "f"))
        self.assertEqual(s.width, MAX_WIDTH)
        self.assertFalse(s.labels[-1].fits(s.width))

    def test_form_partially_received_paste_never_replaces_a_label(self):
        v = self.view
        v.event(KeyEvent("char", "e"))
        for paste_event in (PasteEvent(b"wrong", truncated=True), PasteEvent(b"x" * 257), PasteEvent(b"\xff")):
            v.event(paste_event)
            v.event(KeyEvent("enter"))
            self.assertTrue(v.editing)
            self.assertEqual(self.sheet.labels[0].text, "A")
        v.event(KeyEvent("escape"))
        self.assertFalse(v.editing)
        v.event(KeyEvent("char", "e"))
        v.event(PasteEvent(b"q"))
        v.event(KeyEvent("enter"))
        self.assertFalse(v.editing)
        self.assertEqual(self.sheet.labels[0].text, "q")
        self.assertIs(v.event(KeyEvent("char", "q")), Action.QUIT)
        self.assertFalse(v.accepted)

    def test_mouse_activation_waits_for_the_current_screen(self):
        v = self.view
        with Tidal(96, 24) as ui:
            v.draw(ui)
            enter = v.hints.spans[5].x + 1
            v.event(KeyEvent("char", "e"))
            for kind in ("press", "release"):
                v.event(MouseEvent("left", kind, enter, 23))
            self.assertTrue(v.editing)
            v.draw(ui)
            v.event(PasteEvent(b"London"))
            for kind in ("press", "release"):
                v.event(MouseEvent("left", kind, 96 - 26 + v.hints.spans[0].x, 23))
            self.assertFalse(v.editing)
            self.assertEqual(self.sheet.labels[0].text, "London")
            v.event(MouseEvent("left", "press", 13, 3))
            self.assertIsNone(v.drag)
            self.assertFalse(v.accepted)

    def test_resize_focus_and_shortcuts_cancel_drag_and_reflow_rows(self):
        v = self.view
        with Tidal(96, 24) as ui:
            v.draw(ui)
            v.event(MouseEvent("left", "press", 3, v.table + 1))
            self.assertEqual(v.selected, 1)
            v.draw(ui)
            for kind in ("focus", "resize", "key", "release"):
                v.event(MouseEvent("left", "press", 10, 3))
                v.draw(ui)
                self.assertIsNotNone(v.drag)
                v.event(MouseEvent("left", "move", 20, 3))
                self.assertEqual(self.sheet.width, v.ruler.value(20.5))
                if kind == "focus":
                    v.event(FocusEvent(False))
                elif kind == "resize":
                    ui.resize(62, 19)
                    v.draw(ui)
                elif kind == "key":
                    v.event(KeyEvent("right", shift=True))
                else:
                    v.event(MouseEvent("left", "release", 100, 30))
                self.assertIsNone(v.drag)
                v.draw(ui)
                value = self.sheet.width
                v.event(MouseEvent("left", "move", 1, 3))
                self.assertEqual(self.sheet.width, value)
            v.event(KeyEvent("end"))
            for w in (1, 27, 28, 32, 49, 50, 66, 67, 80, 81, 96):
                for h in (1, 6, 7, 8, 14, 16, 24):
                    ui.resize(w, h)
                    v.draw(ui)
                    if w >= 28 and h >= 7:
                        self.assertIn("+", ui.snapshot())
                        self.assertLess(v.selected, v.start + v.count)
                    else:
                        self.assertIsNone(v.pane)
            x = v.hints.spans[2].x + 1
            v.event(MouseEvent("left", "press", x, 23))
            v.event(MouseEvent("left", "release", x, 20))
            self.assertLess(self.sheet.width, MAX_WIDTH)
            v.event(MouseEvent("left", "press", x, 23))
            v.draw(ui)
            self.assertLess(self.sheet.width, MAX_WIDTH)
            v.event(MouseEvent("left", "release", x, 23))
            self.assertEqual(self.sheet.width, MAX_WIDTH)


@unittest.skipUnless(sys.platform in ("linux", "darwin"), "requires a controlling PTY")
class Interactive(TerminalTest):
    def launch(self, color):
        from tty_session import attached
        self.color = color
        self.resize(88, 21)
        cmd = [sys.executable, str(PY / "proof.py"), "--images=cells", "--width", "220", "London", "Paris"]
        self.proc = subprocess.Popen(
            attached(cmd, self.slave),
            env=dict(os.environ, TERM="xterm-256color", COLORTERM="truecolor", NO_COLOR="" if color else "1"),
            cwd=self.cwd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=self.slave,
            start_new_session=True, pass_fds=(self.slave,))
        self.addCleanup(self.proc.stdout.close)
        self.addCleanup(self.reap)
        self.expect("Label proof")

    def result(self, keys):
        self.assertEqual(os.write(self.master, keys), len(keys))
        self.expect("\x1b[?1049l")
        # The session leader checks termios before Darwin revokes the slave.
        out, _ = self.proc.communicate(timeout=TIMEOUT)
        self.assertEqual(self.proc.returncode, 0, bytes(self.output[-320:]))
        self.assert_terminal_modes()
        return out

    def test_resize_and_edit_before_export(self):
        self.launch(True)
        self.command(b"\x1b[Be", "Edit label")
        self.resize(18, 3)
        self.expect("Resize")
        self.resize(96, 24)
        self.expect("Edit label")
        result = json.loads(self.result(paste("Zürich") + b"\rbf\r"))
        self.assertTrue(result["bold"])
        self.assertEqual([row["text"] for row in result["labels"]], ["London", "Zürich"])
        self.assertEqual(result["width"], max(row["required"] for row in result["labels"]))

    def test_cancel_after_edit_has_empty_stdout_in_mono(self):
        self.launch(False)
        self.assertEqual(self.result(b"e" + paste("q") + b"\rq"), b"")


if __name__ == "__main__":
    unittest.main()
