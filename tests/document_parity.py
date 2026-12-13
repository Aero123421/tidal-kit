"""Compare indexed text and a scroll anchor across SDKs. Use --prefix zig-out [--static]."""
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "tests"), str(ROOT / "bindings/python")]
from control_clients import compare
from tidal import Attr, Document, DocumentSpan, Tidal

RECORDS = ["search and selection", "selected text"]
RECORDS += [f"{frame} {kind}" for frame in ("wide", "reflow") for kind in ("geometry", "snapshot", "ANSI")]


def python_client(library):
    text = "Send now\r\nTo 海 e\u0301ast!!"
    with Tidal(14, 3, library=library) as ui, Document(text, 12, library=library) as doc:
        anchor = doc.row(1).start
        match, = doc.find("E", start=anchor, limit=1)
        selected = doc.selection(match.end, match.start)
        assert (anchor, *match, *selected) == (10, 17, 18, 17, 20)
        yield f"{anchor},{match.start},{match.end},{selected.start},{selected.end}".encode()
        selection = doc.selected_text(match.end, match.start)
        assert selection == "e\u0301"
        yield selection.encode()
        doc.set_spans([DocumentSpan(13, 16, 0x00AADD, 0, Attr.UNDERLINE, 0x89ABCDEF)])
        mark = DocumentSpan(*match, 0xFFFFFF, 0, Attr.REVERSE)

        # Refind the top row by byte, then clip one column without rewrapping.
        for width, clip in ((12, 12), (6, 5)):
            doc.reflow(width)
            first = doc.locate(anchor).row
            hit = doc.hit(4, first)
            assert hit == (13, 16, 0x89ABCDEF) and hit == doc.hit(3, first)
            area = dict(x=1, y=1, width=clip, height=2, first=first, fg=0xFFFFFF, bg=0, highlight=mark)
            count = doc.draw(ui, **area)
            assert (doc.rows, first, count) == ((2, 1, 1) if width == 12 else (4, 2, 2))
            assert ui.cell_at(4, 1).attrs == Attr.UNDERLINE
            cell = ui.cell_at(7, 1) if width == 12 else ui.cell_at(1, 2)
            assert (cell.text, cell.attrs) == ("e\u0301", Attr.REVERSE)
            if width == 6:
                assert ui.cell_at(6, 2).text == " " and ui.cell_at(7, 1).text == "e\u0301"
            yield f"{doc.rows},{first},{hit.start},{hit.end},{hit.tag},{count}".encode()
            yield ui.snapshot().encode()
            ansi = ui.render()
            doc.draw(ui, **area)
            assert ansi.startswith(b"\x1b[") and not ui.render()
            yield ansi


if __name__ == "__main__":
    compare(ROOT / "tests/document_parity", python_client, RECORDS, cpp=True)
    print("PASS Zig, C, C++, Rust, Go, Python, JS and compiled TS: matching document geometry, text and ANSI")
