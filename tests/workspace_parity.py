"""Compare workspace geometry, Unicode labels and shortcut pages across the SDKs."""
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
from control_clients import ROOT, compare

sys.path.insert(0, str(ROOT / "bindings/python"))
from tidal import Attr, DesignSystem, Hint, PartPatch, Theme, Tidal, measure_hint_guide

RECORDS = ("tiny spacing", "normal spacing", "79 columns", "80 columns", "96 columns",
           "panel interior", "measure full", "draw full", "measure clipped", "draw clipped",
           "measure short match", "draw short match", "styled workspace SVG",
           "stacked keys", "wrapped captions", "next action", "styled guide SVG")


def fields(*values):
    return ",".join(map(str, values)).encode()


def python_client(library):
    system = DesignSystem(theme=Theme.preset("paper", library=library), density="spacious",
                          gap_cells=4, styles=(PartPatch("title", fg=0x123456, opacity=128,
                                                        add=Attr.ITALIC, remove=Attr.BOLD),))
    for width, expected in [(3, (1, 1)), (96, (2, 4))]:
        spacing = system.spacing(width, library=library)
        assert spacing == expected
        yield fields(*spacing)
    for width, left, right in [(79, 79, 0), (80, 32, 44), (96, 38, 54)]:
        panes = system.split((3, 2, width, 8), library=library)
        assert panes.list == (3, 2, left, 8)
        assert panes.detail == ((3 + left + 4, 2, right, 8) if right else None)
        yield fields(*panes.list, *(panes.detail or (0, 0, 0, 0)))

    with Tidal(40, 6, library=library) as ui:
        inside = ui.workspace_panel(1, 0, 38, 6, "Files", system=system)
        assert inside == (2, 1, 36, 4)
        yield fields(*inside)
        ui.workspace_heading(*inside, "Docs", context="src/", meta="1/2", inset=0, system=system)
        title = ui.cell_at(6, 1)
        assert (title.text, title.fg, title.bg, title.attrs) == ("D", 0x212E3B, 0xFFF8E9, Attr.ITALIC)

        # The byte range covers 京テ and ends before the combining dakuten.
        # The first two rows must highlight the whole cluster. The last
        # has only three cells for a four-cell match.
        label = "notes-東京テ\u3099モ-file.txt"
        row = dict(meta="4 B", match=(9, 15), selected=True, focused=True)
        for y, width, cells in [(2, 36, 25), (3, 13, 9), (4, 7, 3)]:
            area = (2, y, width, 1)
            measured = system.measure_row(area, label, library=library, **row)
            drawn = ui.workspace_row(*area, label, system=system, **row)
            assert drawn == measured
            assert drawn.label == (4, y, cells, 1)
            assert drawn.meta == ((33, y, 3, 1) if y == 2 else (0, 0, 0, 0))
            assert drawn.label_cells == 23 and drawn.clipped == (y != 2)
            assert ui.cell_at(2, y).attrs & Attr.REVERSE
            text = ui.snapshot().splitlines()[y]
            assert ("4 B" in text) == (y == 2)
            if y == 4:
                assert "京…" in text and ui.cell_at(4, y).attrs & Attr.REVERSE
            else:
                hit = ui.cell_at(14 if y == 2 else 9, y)
                assert hit.text == "テ\u3099" and hit.width == 2 and hit.attrs & Attr.REVERSE
            for layout in (measured, drawn):
                yield fields(*layout.label, *layout.meta, layout.label_cells, int(layout.clipped))
        # Paint resolved styles to compare all attributes and colors in the SVG.
        for x, disabled in [(21, False), (22, True)]:
            style = system.style("button", pressed=True, focused=True, disabled=disabled, library=library)
            assert bool(style.attrs & Attr.REVERSE) != disabled
            ui.text(x, 4, "B", **style._asdict())
        yield ui.snapshot_svg().encode()
        items = [Hint("Ctrl+S", "Review the change"), Hint("↑↓", "次の区間を見る"),
                 Hint("Space", "Resume the current job"), Hint("?", "Show controls")]
        options = dict(system=system, disabled=(2,))
        tiny = measure_hint_guide(items, 8, 2, library=library, **options)
        assert tiny.label_x == 0 and tiny.next == (0, 1) and tiny.page_down == (0, 2)
        normal = measure_hint_guide(items, 24, 4, library=library, **options)
        assert (normal.label_x, normal.rows, normal.total_rows) == (8, 3, 6)
        shown = ui.hint_guide(2, 1, 24, 4, items, first=normal.next, **options)
        assert shown.first == shown.last == (1, 0) and shown.end == 4
        assert ui.cell_at(2, 1).attrs & Attr.ITALIC
        assert "次の区間を見る" in ui.snapshot() and "current job" in ui.snapshot()
        for g in (tiny, normal, shown):
            yield fields(*g.first, *g.previous, *g.next, *g.page_up, *g.page_down, *g.last,
                         g.end, g.count, g.rows, g.total_rows, g.label_x)
        yield ui.snapshot_svg().encode()


if __name__ == "__main__":
    compare(ROOT / "tests/workspace_parity", python_client, RECORDS, cpp=True)
    print("PASS workspace geometry, Unicode rows, shortcut pages and styled SVG across Zig, C, C++, Go, Rust, Python, JS and TS")
