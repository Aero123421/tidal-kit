"""Compare visible search, scrolling and colors in the seven languages."""
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "tests"), str(ROOT / "bindings/python")]
from control_clients import compare
from tidal import Attr, IndexedLine, Style, Tidal

# The first row contains an invisible OSC title, a NUL, two style boundaries
# inside a hit and a trailing second line. The second starts beyond 12 KiB.
EXPECTED = ("20|5|12|14|12294|14|13434880|1193046|238\n"
            "!   XERROR海 …\nxxxxxxxxtail海\n").encode()


def python_client(library):
    with IndexedLine("aba\x1b[31mba ABA", library=library) as line:
        matches = (line.find("aba"), line.find("aba", case_sensitive=True, backward=True),
                   line.find("aba", backward=True))
        if matches != ((0, 3), (2, 5), (6, 9)):
            raise AssertionError(f"Unexpected case or direction in visible search: {matches!r}")
    short = "!\t\x1b]0;hidden\x07\x1b[31mX\0E\x1b[32mRR\x1b[0mOR海 details\nskip"
    long = "\x1b[34m" + "x" * 12288 + "tail海"
    mark = Style(0x123456, 0xabcdef, Attr.BOLD)
    with Tidal(14, 2, library=library) as ui, IndexedLine(short, library=library) as first, \
            IndexedLine(long, library=library) as second:
        hit = first.find("error海")
        if not hit or first.find("hidden") or first.find("skip"):
            raise AssertionError("Visible text search did not respect control and line boundaries")
        n = first.draw(ui, highlight=hit, highlight_style=mark, ellipsis=True)
        m = second.draw(ui, y=1, colors="foreground", scroll=second.width - 14)
        for x in (5, 7, 10):
            if ui.cell_at(x, 0)[2:] != mark:
                raise AssertionError(f"Wrong highlight at column {x}")
        values = (first.width, hit.start, hit.end, n, second.width, m,
                  ui.cell_at(4, 0).fg, ui.cell_at(7, 0).fg, ui.cell_at(0, 1).fg)
        record = ("|".join(map(str, values)) + "\n" + ui.snapshot() + "\n").encode()
        if record != EXPECTED:
            raise AssertionError(f"Unexpected Python result: {record!r}")
        yield record


if __name__ == "__main__":
    compare(ROOT / "tests/ansi_parity", python_client, ["indexed ANSI"], cpp=True)
    print("PASS Zig, C, C++, Python, Go, Rust, JavaScript and strict TS: ANSI columns, highlight and pan")
