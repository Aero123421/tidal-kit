"""Offline checks for the two Projects exports and their published examples."""
import argparse
from pathlib import Path
import re
import subprocess
import sys
import unicodedata
import xml.etree.ElementTree as XML

ROOT = Path(__file__).resolve().parents[1]


def export(exe, *args):
    p = subprocess.run([exe, *args], stdin=subprocess.DEVNULL, capture_output=True, timeout=10, check=True)
    if p.stderr or b"\x1b" in p.stdout:
        raise AssertionError(p.stderr or "Unexpected terminal output")
    return p.stdout


def check(exe):
    if not __debug__:
        raise RuntimeError("Assertions required")
    svg = export(exe, "--svg")
    assert (ROOT / "docs/projects.svg").read_bytes() == svg, "Regenerate docs/projects.svg with projects --svg 84 20"
    example = (ROOT / "docs/COMPONENTS.md").read_text(encoding="utf-8")
    sample = re.search(r"^```text\n(.+?)\n```", example, re.M | re.S).group(1)
    sizes = ((1, 1), (24, 5), (29, 18), (30, 8), (30, 9), (32, 9), (35, 8), (35, 9),
             (36, 7), (36, 8), (36, 9), (30, 14), (31, 16), (40, 15), (56, 16),
             (59, 17), (60, 8), (60, 9), (60, 16), (60, 17), (80, 18), (84, 20),
             (110, 30), (120, 36))
    for w, h in sizes:
        size = str(w), str(h)
        text = export(exe, "--snapshot", *size).decode("utf-8")
        rows = text.split("\n")
        assert len(rows) == h and all(
            sum(2 if unicodedata.east_asian_width(c) in ("F", "W") else 1 for c in row) == w
            for row in rows
        ), (size, rows)
        data = export(exe, "--svg", *size)
        node = XML.fromstring(data)
        assert node.tag == "{http://www.w3.org/2000/svg}svg"
        assert node.get("viewBox") == f"0 0 {w * 10} {h * 20}"
        if w >= 30 and h >= (9 if w < 36 else 8):
            assert rows[0].strip().startswith("Project review") and rows[0].rstrip().endswith("1/6")
            assert "In review" in text and "Release notes" in text
            assert "In review" in "".join(node.itertext())
            assert "Mark complete" in text and "install." in text
            assert text.count("Release notes") == (2 if w >= 60 else 1)
            assert any("Filter" in line and "Emi Tan" in line for line in rows) == (w >= 60)
            assert "Enter Review" in rows[-1] and rows[-1].rstrip().endswith("Esc Quit")
            if (w, h) == (56, 16):
                assert [row[3:].strip() for row in rows[2:8]] == [
                    "Release notes", "Mobile checkout", "Search ranking", "Invoice export",
                    "日本語ガイド", "Keyboard access",
                ]
            assert ("Activity · 7 days" in text and "38 edits" in text) == (w >= 60 and h >= 17)
        elif w >= 24:
            assert "Resize to 30×9" in text and "Mark complete" not in text
        if (w, h) == (84, 20):
            assert data == svg and export(exe, "--snapshot").decode("utf-8") == text
        if (w, h) == (60, 17):
            assert "\n".join(line.rstrip() for line in rows) == sample, "Update the first Projects frame in COMPONENTS.md"
    for args in (("--svg", "0", "30"), ("--snapshot", "8000", "8000"),
                 ("--snapshot", "20"), ("--svg", "2", "3", "extra"), ("--bad",)):
        run = subprocess.run([exe, *args], stdin=subprocess.DEVNULL, capture_output=True, timeout=10)
        assert run.returncode != 0 and not run.stdout, (args, run.returncode, run.stdout[:50])
    print(f"PASS Projects text and SVG at {len(sizes)} sizes, docs match, invalid arguments fail")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prefix", type=Path, default=ROOT / "zig-out")
    options = parser.parse_args()
    check(options.prefix / "bin" / ("projects.exe" if sys.platform == "win32" else "projects"))
