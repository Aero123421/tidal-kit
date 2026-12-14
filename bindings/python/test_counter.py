"""Run python -m unittest test_counter without opening a terminal."""
import unittest

from counter import Counter
from tidal import Action, KeyEvent, MouseEvent, TestScreen


class CounterTest(unittest.TestCase):
    def test_blur_ignores_keys_and_clicks(self) -> None:
        counter = Counter()
        with TestScreen(33, 2, counter.draw, counter.on_event) as screen:
            screen.feed(b"\x1b[O\r\x1b[<0;2;1M\x1b[I\x1b[<0;2;1m")
            self.assertEqual(counter.count, 0)
            screen.feed(b"\r")
            self.assertEqual(counter.count, 1)

    def test_input_and_resize(self) -> None:
        counter = Counter()
        with TestScreen(12, 1, counter.draw, counter.on_event, mode="mono") as screen:
            screen.assert_snapshot("カウント   0")
            screen.feed(b"\r")  # Enter through the terminal decoder
            screen.assert_snapshot("カウント   1")
            screen.send(MouseEvent("left", "press", 2, 0))
            screen.send(MouseEvent("left", "release", 2, 0))
            screen.assert_snapshot("カウント   2")

            screen.resize(4, 2)
            screen.assert_snapshot("2   \nEsc ")
            screen.resize(33, 2)
            self.assertIn("Esc  quit", screen.snapshot())
            self.assertTrue(screen.render())
            self.assertEqual(screen.render(), b"")  # No changes to repaint
            self.assertEqual(screen.send(KeyEvent("escape")), Action.QUIT)
            self.assertTrue(screen.done)


if __name__ == "__main__":
    unittest.main()
