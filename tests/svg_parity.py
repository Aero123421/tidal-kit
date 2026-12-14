"""Compare SVG text, vector geometry, color projection and pending ANSI across SDKs."""
from pathlib import Path
import sys
from xml.etree import ElementTree

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "tests"), str(ROOT / "bindings/python")]
from control_clients import compare
from tidal import Attr, Tidal

RECORDS = ("text dots", "vector dots", "pending ANSI", "indexed SVG", "mono SVG", "mono ANSI")
NS = {"": "http://www.w3.org/2000/svg"}


def check_svg(svg, color, vector):
    root = ElementTree.fromstring(svg)
    assert root.tag == "{http://www.w3.org/2000/svg}svg" and root.get("viewBox") == "0 0 100 40"
    runs = {(int(r.get("x")), int(r.get("y"))): r for r in root.findall("svg", NS)}
    assert all(r.get("color") == color for r in runs.values())
    title = runs[10, 0].find("text", NS)
    assert title.text == "<&>e\u0301" and title.get("textLength") == "40"
    assert title.get("font-weight") == "bold" and title.get("font-style") == "italic"
    assert runs[10, 0].find("path", NS).get("d") == "M0 17h40v1H0Z"
    for x, label in ((50, "海"), (70, "👩‍💻")):
        run = runs[x, 0]
        assert run.get("width") == "20" and run.findtext("text", namespaces=NS) == label
    assert runs[10, 20].find("path", NS).get("d") == "M0 20V0H20V20ZM20 20V0h5V20Z"
    dots = runs[40, 20]
    centers = [(c.get("cx"), c.get("cy")) for c in dots.findall("circle", NS)]
    if vector:
        assert centers == [("2.5", "2.5"), ("7.5", "17.5")] and dots.find("text", NS) is None
    else:
        assert not centers and dots.findtext("text", namespaces=NS) == "⢁"
    return svg.encode()


def python_client(library):
    with Tidal(10, 2, library=library) as ui:
        colors = dict(fg=0x69e1e5, bg=0x111827)
        ui.text(1, 0, "<&>e\u0301海👩‍💻", attrs=Attr.BOLD | Attr.ITALIC | Attr.UNDERLINE, **colors)
        ui.render()
        ui.text(1, 1, "██▌⢁", **colors)
        yield check_svg(ui.snapshot_svg(), "#69e1e5", False)
        yield check_svg(ui.snapshot_svg(vector_dots=True), "#69e1e5", True)
        # Neither export can consume the edit or invalidate the clean first row.
        diff = ui.render()
        assert "██▌⢁".encode() in diff and "海".encode() not in diff
        yield diff
        for mode, color in (("indexed", "#5fd7d7"), ("mono", "#ffffff")):
            ui.set_mode(mode)
            yield check_svg(ui.snapshot_svg(vector_dots=True), color, True)
        ansi = ui.render()
        assert "海".encode() in ansi and b"38;2;" not in ansi and not ui.render()
        yield ansi


if __name__ == "__main__":
    compare(ROOT / "tests/svg_parity", python_client, RECORDS, cpp=True)
    print("PASS Zig, C, C++, Rust, Go, Python, JS and compiled TS: four matching SVGs and two ANSI frames")
