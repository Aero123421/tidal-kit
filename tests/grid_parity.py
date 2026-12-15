"""Compare public data grid clients without a TTY or network.

Use --prefix zig-out or --prefix dist/linux-x64. With --static, C, Go and
Rust link archives. Python still loads the shared library. Provide tsc on
PATH, set TSC to its path, or install the React binding's development tools.
"""
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tests"))
sys.path.insert(0, str(ROOT / "bindings/python"))
from control_clients import compare
from tidal import Attr, DataGrid, KeyEvent, MouseEvent, Theme, Tidal

ROWS = 0xFFFFFFFF
FRAMES = ("wide", "frozen", "one cell")
RECORDS = [f"{frame} {kind}" for frame in FRAMES for kind in ("callbacks", "cursor", "text", "ANSI")]


def python_client(library):
    """Check literal geometry and cells before comparing style output."""
    body = "  7  ┃海e\u0301   │  π  │  42"
    cases = [
        (24, 5, range(3), [0, 1, 2, 3],
         [" " * 24, "  ID ╥Name  ┬Type ┬   N ", body + "┃", body + "│", body + "│"]),
        (11, 5, range(ROWS - 3, ROWS), [0, 3],
         [" " * 11, "  ID ╥ N ↑ ", "  7  ┃  42│", "  7  ┃  42│", "  7  ┃  42┃"]),
        (3, 2, range(ROWS - 1, ROWS), [3], ["   ", "  …"]),
    ]
    with Tidal(24, 5, library=library) as ui, DataGrid(
            ROWS, [3, 6, 5, 4], frozen=1, library=library) as grid:
        for w, h, rows, columns, lines in cases:
            ui.resize(w, h)
            visits = []

            def cell(row, col):
                visits.append((row, col))
                return ("7", "海e\u0301", "π", "42")[col]

            frame = grid.draw(ui, ["ID", "Name", "Type", "N"], cell, 2, 1, 80, 12,
                              alignments=["left", "left", "center", "right"], focused=w != 11, theme=Theme.DUSK)
            assert visits == [(r, c) for r in rows for c in columns], (w, visits)
            assert frame.rows == rows and [s.column for s in frame.spans] == columns
            assert frame.frozen == int(w != 3)
            assert ui.snapshot() == "\n".join(lines), repr(ui.snapshot())
            if w == 11:
                assert ui.cell_at(2, 2).attrs == Attr.UNDERLINE
                assert ui.cell_at(9, 4).attrs == Attr.UNDERLINE | Attr.BOLD
            else:
                assert ui.cell_at(2, frame.body.y).attrs == Attr.REVERSE | Attr.BOLD
            yield "".join(f"{r}:{c} " for r, c in visits).encode()
            cursor = grid.cursor_bounds
            assert cursor == {24: (2, 2, 3, 1), 11: (6, 4, 4, 1), 3: (2, 1, 1, 1)}[w], (w, cursor)
            yield ",".join(map(str, cursor)).encode()
            yield ui.snapshot().encode()
            ansi = ui.render()
            assert b"38;2;" in ansi and b"48;2;" in ansi
            yield ansi
            if w == 24:
                sort = grid.handle(MouseEvent("left", "press", 19, 1))
                assert (sort.kind, sort.column, sort.order) == ("sort", 3, "ascending")
                grid.set_sort(sort.column, sort.order)
                grid.handle(MouseEvent("left", "press", 2, 2))
                assert grid.handle(KeyEvent("enter")).kind == "ignored"
                grid.select(0, 0)
                grid.handle(KeyEvent("end", ctrl=True, shift=True))
                assert grid.state.selection == (range(ROWS), range(4))
        hit = grid.handle(KeyEvent("enter"))
        assert (hit.kind, hit.row, hit.column) == ("activate", ROWS - 1, 3)


if __name__ == "__main__":
    compare(ROOT / "tests/grid", python_client, RECORDS, cpp=True)
    print("PASS matching grid cursor, callbacks, text and ANSI across Zig, C, C++, Rust, Go, Python, JS and TS")
