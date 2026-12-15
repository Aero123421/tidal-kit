"""Compare document contents, mouse placement, cursor and output in eight clients.

Use --prefix zig-out or --prefix dist/linux-x64. As for grid_parity.py, pass
--static to link native archives and TSC to override the TypeScript compiler.
"""
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "tests"), str(ROOT / "bindings/python")]
from control_clients import compare
from tidal import (Attr, DesignSystem, Edit, KeyEvent, MouseEvent, PartPatch, PasteEvent, SubmissionState,
                   TextArea, Tidal, find, graphemes)

FRAMES = ("select", "paste", "undo", "redo", "narrow click", "search", "extend by cells",
          "previous match", "edit during save", "undo to saved", "word wrap", "visual up",
          "glyph wrap", "visual down", "widen", "select cluster", "delete cluster",
          "prose selection", "prose reflow")
RECORDS = [f"{frame} {kind}" for frame in FRAMES for kind in ("submission", "state", "document", "snapshot", "ANSI")]
RECORDS.extend(["reject", "move", "empty paste", "keep", "empty draft"])
RECORDS.extend(["ASCII", "CRLF", "Unicode 17 emoji", "Indic conjunct"])
RECORDS.extend(["styled selection", "disabled selection", "restored caret"])


def python_client(library):
    original = "a海\r\n東京　大阪"
    pasted = "a海\r\n東京　🚢\ne\u0301\t42\r\nFin"
    with Tidal(16, 5, library=library) as screen, TextArea(original, max_bytes=64, library=library) as editor:
        box = (2, 1, 12, 3)

        def submission(expected):
            value = editor.submission()
            assert value == expected, (value, expected)
            assert editor.submission_state is (SubmissionState.REJECTED if value is None else SubmissionState.READY)
            return b"blocked" if value is None else b"ready:" + value.encode()

        def frame(state, document, *, rejected=False):
            # A shortcut may arrive before the next draw.
            yield submission(None if rejected else document)
            editor.draw(screen, *box)
            s = editor.state
            actual = (s.row, s.column, s.line_count, s.selection_start, s.selection_end, *screen.text_cursor)
            assert actual == state, (actual, state)
            assert editor.text == document, (editor.text, document)
            if s.selection_start != s.selection_end:
                attrs = screen.cell_at(*screen.text_cursor).attrs
                assert attrs & Attr.UNDERLINE and attrs & Attr.REVERSE
            yield ",".join(map(str, actual)).encode()
            yield editor.text.encode()
            yield screen.snapshot().encode()
            ansi = screen.render()
            assert ansi.startswith(b"\x1b[") and not screen.render()
            yield ansi

        editor.handle(KeyEvent("left", ctrl=True, shift=True))
        if editor.handle(PasteEvent(b"bad", True)) != Edit.REJECTED:
            raise AssertionError("Truncated paste accepted")
        yield from frame((1, 6, 2, 15, 21, 8, 2), original, rejected=True)
        if editor.handle(PasteEvent("🚢\re\u0301\t42\r\nFin".encode())) != Edit.EDITED:
            raise AssertionError("Complete paste failed")
        yield from frame((3, 3, 4, 31, 31, 5, 3), pasted)
        editor.handle(KeyEvent("char", "z", ctrl=True))
        yield from frame((1, 6, 2, 15, 21, 8, 2), original)
        editor.handle(KeyEvent("char", "z", ctrl=True, shift=True))
        yield from frame((3, 3, 4, 31, 31, 5, 3), pasted)

        # Keep the old content outside the new rectangle to check clipping.
        editor.text = "abc\nabcdefghij"
        box = (2, 1, 5, 2)
        for kind in ("press", "release"):
            editor.draw(screen, *box)
            editor.handle(MouseEvent("left", kind, 2, 1))
        editor.insert("Y")
        yield from frame((0, 4, 2, 4, 4, 6, 1), "abcY\nabcdefghij")
        assert screen.cell_at(8, 1).text == "🚢" and screen.cell_at(7, 2).text == "2"

        editor.text = text = "a海\r\ne\u0301\t東京"
        start, end = find(text, "E", library=library)
        editor.select_bytes(end, start)
        assert editor.selected_text == "e\u0301"
        yield from frame((1, 0, 2, 6, 9, 2, 2), text)
        editor.move_to(0, 2, extend=True)
        assert editor.selected_text == "海\r\ne\u0301"
        yield from frame((0, 1, 2, 1, 9, 3, 1), text)

        editor.text = text = "ks\n海Kſ\nkS"
        for _ in range(2):
            assert editor.find("ks", backward=True, ignore_case=True)
        assert not editor.modified and editor.selected_text == "Kſ"
        yield from frame((1, 2, 3, 6, 11, 4, 2), text)
        editor.insert("A")
        writing = editor.revision
        editor.insert("B")
        editor.mark_saved(writing)
        assert editor.modified
        yield from frame((1, 4, 3, 8, 8, 6, 2), "ks\n海AB\nkS")
        editor.handle(KeyEvent("char", "z", ctrl=True))
        assert not editor.modified and editor.revision == writing
        yield from frame((1, 3, 3, 7, 7, 5, 2), "ks\n海A\nkS")

        # Six cells break after "abc " in word mode and "abc de" in glyph mode.
        # Keep the selection anchored after 海, across the original CRLF.
        assert editor.wrap is None
        editor.wrap = "word"
        editor.text = text = "abc defg\r\n海\tZ"
        saved = editor.revision
        editor.select_bytes(13, 5)
        box = (2, 1, 6, 3)
        assert editor.wrap == "word" and editor.height_for_width(6) == 3
        assert editor.height_for_width(0) == editor.height_for_width(6, 0) == 0
        assert editor.height_for_width(6, 2) == 2
        yield from frame((0, 5, 2, 5, 13, 3, 2), text)
        assert editor.selected_text == "efg\r\n海" and screen.cell_at(6, 3).text == "Z"
        # Measuring a different width must not change the painted navigation map.
        assert editor.height_for_width(12) == 2
        editor.handle(KeyEvent("up", shift=True))
        yield from frame((0, 1, 2, 1, 13, 3, 1), text)
        assert screen.cell_at(5, 1).attrs & Attr.UNDERLINE and screen.cell_at(2, 2).text == "d"
        editor.wrap = "glyph"
        yield from frame((0, 1, 2, 1, 13, 3, 1), text)
        assert screen.cell_at(2, 2).text == "f"
        editor.handle(KeyEvent("down", shift=True))
        yield from frame((0, 7, 2, 7, 13, 3, 2), text)
        box = (2, 1, 12, 3)
        yield from frame((0, 7, 2, 7, 13, 9, 1), text)
        editor.wrap = None
        assert editor.height_for_width(6) == 2 and editor.selected_text == "g\r\n海"
        assert not editor.modified and editor.revision == saved

        # A single Shift+Left selects all 12 bytes across three display cells.
        parts = ["a", "\r\n", "\U0001faea", "क्षि"]
        editor.text = text = "".join(parts)
        if editor.handle(KeyEvent("left", shift=True)) != Edit.MOVED:
            raise AssertionError("Shift+Left failed")
        assert editor.selected_text == parts[-1]
        yield from frame((1, 2, 2, 7, 19, 4, 2), text)
        assert all(screen.cell_at(x, 2).attrs & Attr.UNDERLINE for x in range(4, 7))
        if editor.handle(KeyEvent("delete")) != Edit.EDITED:
            raise AssertionError("Delete failed")
        yield from frame((1, 2, 2, 7, 7, 4, 2), "".join(parts[:-1]))

        # Keep the full stop with the decomposed kana. A full last row
        # reserves another caret row, even when that row is off screen.
        box = (2, 1, 4, 3)
        editor.wrap = "prose"
        editor.text = prose = "海か\u3099。明日"
        assert editor.wrap == "prose" and editor.height_for_width(4) == 4
        editor.select_bytes(9, 9)
        editor.handle(KeyEvent("left", shift=True))
        assert editor.selected_text == "か\u3099"
        yield from frame((0, 2, 1, 3, 9, 2, 2), prose)
        rows = [[screen.cell_at(x, y).text for x in (2, 4)] for y in (1, 2, 3)]
        assert rows == [["海", " "], ["か\u3099", "。"], ["明", "日"]]
        editor.handle(KeyEvent("delete"))
        yield from frame((0, 2, 1, 3, 3, 4, 1), "海。明日")
        assert editor.height_for_width(4) == 3
        assert screen.cell_at(4, 1).text == "。" and screen.cell_at(2, 2).text == "明"

        revision = editor.revision
        if editor.handle(PasteEvent(b"bad", True)) != Edit.REJECTED:
            raise AssertionError("Truncated paste accepted")
        yield submission(None)
        editor.move_to(0, 0)
        yield submission(None)
        editor.handle(PasteEvent(b""))
        yield submission(None)
        if not editor.acknowledge_rejection() or editor.acknowledge_rejection():
            raise AssertionError("Keep must clear a rejection exactly once")
        assert editor.revision == revision and editor.text == "海。明日" and editor.modified
        yield submission("海。明日")
        editor.text = ""
        yield submission("")

        clusters = graphemes(text, library=library)
        assert clusters == parts
        for cluster in clusters:
            yield cluster.encode()

        editor.text = "OK\n下書"
        editor.handle(KeyEvent("left", shift=True))
        system = DesignSystem(styles=(PartPatch("field", bg=0x335577, opacity=128, add=Attr.UNDERLINE),))
        for disabled in (False, True, False):
            editor.draw(screen, 2, 1, 12, 3, system=system, focused=True, disabled=disabled)
            assert screen.text_cursor == (None if disabled else (4, 2))
            assert screen.cell_at(2, 1).attrs & Attr.UNDERLINE
            assert "下書" in screen.snapshot()
            ansi = screen.render()
            assert ansi and not screen.render()
            yield ansi


if __name__ == "__main__":
    compare(ROOT / "tests/editor_parity", python_client, RECORDS, cpp=True)
    print(f"PASS Zig, C, C++, Rust, Go, Python, JS and compiled TS: {len(FRAMES)} matching editor states, submissions, text, ANSI, graphemes and styled selection")
