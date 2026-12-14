"""Compare live terminal packets and plain output without opening a terminal."""
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "tests"), str(ROOT / "bindings/python")]
from control_clients import compare
from tidal import Tidal

PACKETS = ("initial", "idle", "log", "plain update", "plain clear", "plain log", "plain finish",
           "pending diff", "resize", "clear", "clear twice", "finish after clear", "clear after finish")


def python_client(library):
    title = "海 e\u0301"
    log = "✓\x1b[2J\n名"
    safe = "✓\ufffd[2J\ufffd名".encode()
    style = dict(fg=0x77ffcc, bg=0x101520)
    with Tidal(12, 3, library=library) as ui:
        ui.text(0, 0, title, **style)
        initial = ui.render_live("update")
        idle = ui.render_live("update")
        history = ui.render_live("log", log)
        assert b"\x1b[" in initial and title.encode() in initial and not idle
        assert safe + b"\r\n" in history and b"\x1b[2J" not in history
        assert history.index(safe) < history.index(title.encode())

        # Plain output must leave the pending edit and active terminal block intact.
        ui.text(1, 2, "15%", **style)
        plain = [ui.render_live("update", plain=True), ui.render_live("clear", plain=True),
                 ui.render_live("log", log, plain=True), ui.render_live("finish", plain=True)]
        assert plain == [b"", b"", safe + b"\n", (title + "\n\n 15%\n").encode()]
        diff = ui.render_live("update")
        assert b"15%" in diff and title.encode() not in diff

        ui.resize(8, 1)
        ui.text(0, 0, "完了", **style)
        resized = ui.render_live("update")
        clear = ui.render_live("clear")
        twice = ui.render_live("clear")
        finish = ui.render_live("finish")
        after = ui.render_live("clear")
        assert "完了".encode() in resized and clear and not twice
        assert "完了".encode() in finish and finish.endswith(b"\n") and not after
        return initial, idle, history, *plain, diff, resized, clear, twice, finish, after


if __name__ == "__main__":
    compare(ROOT / "tests/live_parity", python_client, PACKETS, cpp=True)
    print(f"PASS Zig, C, C++, Rust, Go, Python, JS and compiled TS: {len(PACKETS)} matching live packets")
