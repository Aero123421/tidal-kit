"""Focus transitions in examples that use the pixel library."""
import unittest

from proof import MAX_WIDTH, ProofView, Sheet, valid
from sample_color import Picker
from tidal import Field, FocusEvent, MouseEvent, PixelSurface, TestScreen


class VisualExamplesTest(unittest.TestCase):
    def test_proof_blur_preserves_edit_and_cancels_save_press(self):
        with PixelSurface(1, 1) as pixels, PixelSurface(1, 1) as board, Field() as field:
            sheet = Sheet(pixels, ("A", "B"), 114, 48, 0, False)
            view = ProofView(sheet, board, field, valid, MAX_WIDTH)
            with TestScreen(96, 24, view.draw, view.event, focused_input=True) as screen:
                screen.feed(b"\x1b[Be")
                self.assertIsNotNone(screen.text_cursor)
                x = 96 - 26 + view.hints.spans[0].x
                screen.send(MouseEvent("left", "press", x, 23))
                self.assertEqual(view.pressed, 0)
                screen.send(FocusEvent(False))
                self.assertIsNone(view.pressed)
                self.assertIsNone(screen.text_cursor)
                screen.feed(b"other\r")
                screen.send(FocusEvent(True))
                screen.send(MouseEvent("left", "release", x, 23))
                self.assertIsNotNone(screen.text_cursor)
                self.assertEqual(field.selected_text, "B")
                screen.feed(b"new\r")
                self.assertEqual(sheet.labels[1].text, "new")

    def test_color_picker_hides_marker_and_ends_drag(self):
        with PixelSurface(8, 4) as image, PixelSurface(1, 1) as canvas:
            picker = Picker(image, canvas)
            with TestScreen(32, 10, picker.draw, picker.event) as screen:
                screen.send(MouseEvent("left", "press", 2, 2))
                point = picker.x, picker.y
                self.assertIn("+", screen.snapshot().splitlines()[2])
                screen.send(FocusEvent(False))
                self.assertNotIn("+", "".join(screen.snapshot().splitlines()[1:-1]))
                screen.feed(b"\r")
                self.assertFalse(screen.done)
                screen.send(FocusEvent(True))
                screen.send(MouseEvent("left", "move", 22, 6))
                self.assertEqual((picker.x, picker.y), point)
                self.assertIn("+", screen.snapshot().splitlines()[2])
