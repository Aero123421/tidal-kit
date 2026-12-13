"""Compare Braille traces and gestures across SDKs. Use --prefix zig-out [--static]."""
from array import array
from math import inf, nan
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "tests"), str(ROOT / "bindings/python")]
from control_clients import compare
from tidal import Attr, Brush, KeyEvent, MouseEvent, MousePixel, Tidal

FRAMES = ("dot press", "drag outside", "release", "extend", "cell press", "rollback")
RECORDS = ["geometry"] + [f"{event} {kind}" for event in FRAMES for kind in ("brush", "snapshot", "ANSI")]


def python_client(library):
    with Tidal(12, 6, library=library) as ui:
        # The missing sample still has a hit target and a highlight.
        sparse = ui.trace([0, 7, nan, -1, 1], 1, 1, 9, 2, extent=(0, 7), highlight=(2, 3))
        missing = ui.cell_at(5, 1)
        assert missing.attrs == Attr.REVERSE and missing.text == " "
        data = array("f", [0, 1, 7, 2, nan, 4, 4, inf, 3, 6, 7, 3, 1, 2, -inf, 6,
                           5, 4, 2, 0, 7, 4, 5, 2, 1, 1, 3, 6, 7, nan, 4, 0])
        brush = Brush(library=library)

        def draw():
            return ui.trace(data, 4, 4, 11, 4, brush=brush)

        p = draw()
        assert p.area == (4, 4, 8, 2) and p.count == 32 and p.extent == (0, 7)
        assert p.value_at(4) == 5.5 and p.value_at_dot(16) == 7
        gap, cell, dot = sparse.band(2), p.at(6, 4), p.dot_at(13, 16)
        geometry = (gap.x, gap.width, *sparse.dot(1, 7), *cell, *dot, *p.dot(10, data[10]))
        assert geometry == (4, 3, 6, 4, 8, 12, 10, 12, 13, 16)
        yield ",".join(map(str, geometry)).encode()

        # Pin the actual dots too. A shared rendering error could otherwise
        # produce matching frames in every language.
        assert ui.snapshot().splitlines()[4:] == ["    ⣸⣀⣾⠐⡄⣧⢰⢁", "    ⡟ ⠉⠆⢸⠘⠎⢸"]

        # Capture crosses the top edge, releases backwards, then Shift+End
        # crosses the anchor. An ordinary press previews a full cell bucket.
        steps = (
            (MouseEvent("left", "press", 6, 4, pixel=MousePixel(65, 64, 10, 16)), (1, 10, 12, 11, 1, 6, 1)),
            (MouseEvent("left", "move", 8, 2, pixel=MousePixel(80, 32, 10, 16)), (1, 10, 18, 17, 1, 6, 3)),
            (MouseEvent("left", "release", 4, 4, pixel=MousePixel(40, 64, 10, 16)), (2, 0, 12, 0, 0, 4, 3)),
            (KeyEvent("end", shift=True), (2, 11, 32, 31, 0, 6, 6)),
            (MouseEvent("left", "press", 5, 4), (1, 4, 8, 7, 1, 5, 1)),
            (KeyEvent("escape"), (3, 11, 32, 31, 0, 6, 6)),
        )
        for event, expected in steps:
            effect = brush.handle(event)
            band = draw().selection(*brush.range)
            state = (effect.value, *brush.range, brush.cursor, int(brush.dragging), band.x, band.width)
            assert state == expected, (event, state)
            yield ",".join(map(str, state)).encode()
            yield ui.snapshot().encode()
            ansi = ui.render()
            draw()
            assert ansi.startswith(b"\x1b[") and not ui.render()
            yield ansi


if __name__ == "__main__":
    compare(ROOT / "tests/trace_parity", python_client, RECORDS, cpp=True)
    print("PASS Zig, C, C++, Rust, Go, Python, JS and compiled TS: matching trace geometry, gestures and ANSI")
