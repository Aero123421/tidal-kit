"""Compare multi-picker selection and rendering across SDKs. Use --prefix zig-out [--static]."""
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "tests"), str(ROOT / "bindings/python")]
from control_clients import compare
from tidal import Choice, KeyEvent, MultiPicker, PickConfirmation, Tidal

FRAMES = ("filter", "toggle", "extend", "grow", "shrink", "hide", "confirm")
RECORDS = [f"{event} {kind}" for event in FRAMES for kind in ("state", "snapshot", "ANSI")]


def python_client(library):
    labels = ["east", "東京", "west", "東京", "京橋", "north"]
    with Tidal(46, 7, library=library) as ui, MultiPicker(labels, library=library) as p:
        p.set_checked(5)
        # Match count, highlighted source index, then checked source indices.
        # Shrinking the range must uncheck 京橋. After narrowing to 京橋,
        # Enter confirms both hidden duplicates and the preselected north.
        steps = (
            (KeyEvent("char", "京"), (3, 1, 5)),
            (KeyEvent("f2"), (3, 1, 1, 5)),
            (KeyEvent("down", shift=True), (3, 3, 1, 3, 5)),
            (KeyEvent("down", shift=True), (3, 4, 1, 3, 4, 5)),
            (KeyEvent("up", shift=True), (3, 3, 1, 3, 5)),
            (KeyEvent("char", "橋"), (1, 4, 1, 3, 5)),
            (KeyEvent("enter"), (1, 4, 1, 3, 5)),
        )
        for event, expected in steps:
            confirm = event.code == "enter"
            effect = p.handle(event)
            assert effect == (Choice.CHOSEN if confirm else Choice.CHANGED), (event, effect)
            p.draw(ui, 3, 1, 55, 8)
            assert p.confirmation == PickConfirmation.CHECKED and p.can_confirm
            state = (p.count, p.selected, *p.checked)
            assert state == expected, (event, state)
            yield ",".join(map(str, state)).encode()
            snapshot = ui.snapshot()
            rows = snapshot.splitlines()
            assert not rows[0].strip() and all(row.startswith("   ") for row in rows)
            if confirm:
                assert rows[2].rstrip() == "   > [ ] 京橋"
                assert rows[-1].startswith("   3 checked  3 hidden")
            yield snapshot.encode()
            ansi = ui.render()
            assert (not ansi) if confirm else ansi.startswith(b"\x1b[")
            yield ansi

        # Identical labels in a one-line preview. Only the source index
        # changes, and inspecting the result must never add a check.
        p.reset()
        p.handle(KeyEvent("char", "東"))
        p.draw(ui, 3, 1, 32, 1)
        before = ui.snapshot()
        p.handle(KeyEvent("down"))
        assert p.selected == 3 and p.confirmation == PickConfirmation.STALE
        p.draw(ui, 3, 1, 32, 1)
        assert p.confirmation == PickConfirmation.CURRENT and not p.checked
        assert ui.snapshot() == before


if __name__ == "__main__":
    compare(ROOT / "tests/picker_parity", python_client, RECORDS, cpp=True)
    print("PASS Zig, C, C++, Rust, Go, Python, JS and compiled TS: matching multi-picker checks, snapshots and ANSI")
