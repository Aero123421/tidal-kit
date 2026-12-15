"""Replay a format chooser on the full screen and above a shell prompt."""
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "tests"), str(ROOT / "bindings/python")]
from control_clients import compare
from tidal import Action, KeyEvent, MouseEvent, TestScreen


def chooser(library, inline):
    use_json = confirmed = False

    def draw(ui):
        ui.clear()
        ui.text(0, 0, " CSV   *JSON" if use_json else "*CSV    JSON")
        ui.text(0, 1, ("Use " if confirmed else "") + ("東京.json" if use_json else "東京.csv"))

    def update(event):
        nonlocal use_json, confirmed
        if isinstance(event, KeyEvent) and event.code == "right":
            use_json = True
        elif isinstance(event, KeyEvent) and event.code == "enter":
            confirmed = True
        elif isinstance(event, MouseEvent) and (event.button, event.kind, event.x, event.y) == ("left", "press", 1, 0):
            use_json = False
        else:
            return Action.IGNORE
        return Action.REDRAW

    with TestScreen(16, 4, draw, update, focused_input=True, mouse=not inline,
                    inline_rows=2 if inline else 0, library=library) as screen:
        def frame(width, height, expected):
            # Both kanji occupy two columns. The text snapshot contains
            # each once, even if the host uses a different string encoding.
            rows = [" CSV   *JSON" if expected.endswith("json") else "*CSV    JSON", expected]
            rows += [""] * (0 if inline else height - 2)
            want = "\n".join(row.ljust(width - (2 if i == 1 else 0)) for i, row in enumerate(rows))
            screen.assert_snapshot(want)
            return screen.snapshot().encode()

        yield frame(16, 4, "東京.csv")
        screen.feed(b"\x1b[")
        screen.feed(b"C")
        screen.feed(b"\x1b[O\r\x1b[I")
        screen.feed(b"\x1b[200~\r\x1b[201~")
        yield frame(16, 4, "東京.json")
        screen.feed(b"\x1b[<0;2;1")
        screen.resize(14, 3)
        yield frame(14, 3, "東京.json")
        # In a prompt mouse reports are inert, so the plain Enter applies.
        # A full-screen chooser discards the intervening click and its
        # adjacent submits, including the delayed release in another read.
        screen.feed(b"M\r\n")
        screen.feed(b"\x1b[<0;2;1m\r\n")
        yield frame(14, 3, "Use 東京.json" if inline else "東京.json")
        screen.feed(b"\x1b[<0;2;1M\x1b[<0;2;1m")
        yield frame(14, 3, "Use 東京.json" if inline else "東京.csv")
        screen.feed(b"\r")
        yield frame(14, 3, "Use 東京.json" if inline else "Use 東京.csv")
        screen.feed(b"\x03\x1b[C")
        if not screen.done or not confirmed or use_json != inline:
            raise AssertionError("Unexpected result after quitting mid-read")
        yield b"JSON" if use_json else b"CSV"


def python_client(library):
    yield from chooser(library, False)
    yield from chooser(library, True)


if __name__ == "__main__":
    labels = ("initial", "split Right", "resize", "stale input", "click", "Enter", "result")
    compare(ROOT / "tests/screen_parity", python_client,
            [f"{mode} {step}" for mode in ("full", "inline") for step in labels], cpp=True)
