"""Run python -m unittest test_counter without opening a terminal."""
import unittest
from contextlib import redirect_stderr, redirect_stdout
from io import BytesIO, StringIO, TextIOWrapper

from counter import Counter, main
from tidal import Action, KeyEvent, MouseEvent, TestScreen


def preview(*args: str) -> str:
    data = BytesIO()
    with TextIOWrapper(data) as output, redirect_stdout(output):
        main(list(args))
        return data.getvalue().decode("utf-8")


class CounterTest(unittest.TestCase):
    def test_snapshot_sizes(self) -> None:
        default = preview("--snapshot")
        self.assertEqual(default, preview("--snapshot", "33", "2"))
        self.assertEqual(default, preview())
        self.assertEqual(preview("--snapshot", "1", "1"), "0\n")
        self.assertEqual(preview("--snapshot", "8", "2"), "0       \nEsc     \n")
        wide = preview("--snapshot", "256", "128").splitlines()
        self.assertEqual(len(wide), 128)
        self.assertEqual(wide[1], "Enter / click  +1       Esc  quit".ljust(256))

    def test_invalid_snapshot_sizes(self) -> None:
        for args in ("1", "1 2 3", "0 2", "2 0", "257 1", "1 129", "+1 1", "1_0 1", "1 ２", "--snapshot"):
            with self.subTest(args=args), redirect_stderr(StringIO()), self.assertRaises(SystemExit) as error:
                preview("--snapshot", *args.split())
            self.assertEqual(error.exception.code, 2)

    def test_count_never_shows_partial_digits(self) -> None:
        counter = Counter()
        counter.count = 9
        with TestScreen(1, 1, counter.draw, counter.on_event) as screen:
            screen.assert_snapshot("9")
            screen.feed(b"\r")
            screen.assert_snapshot("…")
            screen.resize(2, 1)
            screen.assert_snapshot("10")
            screen.resize(13, 1)
            screen.assert_snapshot("カウント   10")

    def test_hint_fits_the_second_row(self) -> None:
        counter = Counter()
        with TestScreen(1, 2, counter.draw, counter.on_event) as screen:
            for first, last, hint in (
                (1, 2, ""),
                (3, 8, "Esc"),
                (9, 11, "Enter Esc"),
                (12, 32, "Enter +1 Esc"),
                (33, 34, "Enter / click  +1       Esc  quit"),
            ):
                for width in (first, last):
                    with self.subTest(width=width):
                        screen.resize(width, 2)
                        self.assertEqual(screen.snapshot().split("\n")[1], hint.ljust(width))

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
