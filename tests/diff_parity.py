"""Compare original patch rows, split-pane clicks and incremental Dusk frames."""
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "tests"), str(ROOT / "bindings/python")]
from control_clients import compare
from tidal import DiffRow, DiffView, KeyEvent, Tidal


def python_client(library):
    patch = "--- a/x\n+++ b/海.zig\n@@ -42 +51,2 @@\n-old\n+新しい\n+more\n--- a/other\n+++ /dev/null\n@@ -90 +0,0 @@\n-last\n"
    with Tidal(85, 6, library=library) as ui, DiffView(patch, split=True, library=library) as diff:
        pane = ui.view(3, 1, 82, 5)
        diff.draw(pane, dusk=True)
        # Search scrolls the *next* frame. A press before repaint must
        # still hit the old text under the pointer and clear the match.
        assert diff.find("LAST") and diff.info.selected == 5
        assert not diff.select_at(43, 3)  # divider
        assert not diff.select_at(10, 4)  # absent left side
        old = DiffRow(1, "removed", "old", "b/海.zig", 0, 42, None)
        new = DiffRow(2, "added", "新しい", "b/海.zig", 0, None, 51)
        deleted = DiffRow(5, "removed", "last", "a/other", 1, 90, None)
        steps = (
            (lambda: diff.select_at(10, 3), old, new.index),
            (lambda: diff.select_at(65, 3), new, old.index),
            (lambda: diff.handle(KeyEvent("char", "t")), old, new.index),
            (lambda: diff.handle(KeyEvent("char", "t")), new, old.index),
            (lambda: diff.find("LAST"), deleted, None),
        )
        for act, expected, opposite in steps:
            if not act():
                raise AssertionError("Expected a row")
            diff.draw(pane, dusk=True)
            state = diff.info
            assert state.split and state.selected == expected.index and state.hunk == expected.hunk
            row = diff.row(state.selected)
            assert row == expected and diff.paired_index == opposite and diff.info == state
            yield "|".join(map(str, (row.index, row.hunk, row.kind, row.old_line or 0,
                                     row.new_line or 0, row.path, row.text))).encode()
            snapshot = ui.snapshot()
            lines = snapshot.splitlines()
            assert not lines[0].strip() and all(line.startswith("   ") for line in lines)
            assert row.text in snapshot and snapshot.count(">") == 1
            yield snapshot.encode()
            ansi = ui.render()
            assert ansi.startswith(b"\x1b[")
            yield ansi


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run without -O to check expected selections")
    records = [f"{step} {field}" for step in ("left", "right", "old key", "new key", "deleted file")
               for field in ("row", "snapshot", "ANSI")]
    compare(ROOT / "tests/diff_parity", python_client, records, cpp=True)
