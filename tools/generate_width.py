"""Regenerate the Unicode 17.0 terminal tables from pinned UCD files.

Pass the directory containing the flat files or a copy of ucd/17.0.0.
The regular build uses only the tables already in src/unicode.zig.
"""
import argparse
import hashlib
from pathlib import Path

SOURCE = "https://www.unicode.org/Public/17.0.0/ucd/"
FILES = {
    "EastAsianWidth.txt": "ea7ce50f3444a050333448dffef1cadd9325af55cbb764b4a2280faf52170a33",
    "auxiliary/GraphemeBreakProperty.txt": "d6b51d1d2ae5c33b451b7ed994b48f1f4dc62b2272a5831e7fd418514a6bae89",
    "extracted/DerivedGeneralCategory.txt": "d62e5bab70ca74f099343f71224fa051cb1fdd61a1ab45c0488c44cfc0b6102e",
    "emoji/emoji-data.txt": "2cb2bb9455cda83e8481541ecf5b6dfda66a3bb89efa3fa7c5297eccf607b72b",
}
OUTPUT = Path(__file__).resolve().parents[1] / "src" / "unicode.zig"


def read(folder, name):
    path = folder / name
    if not path.exists():
        path = folder / Path(name).name
    data = path.read_bytes()
    if hashlib.sha256(data).hexdigest() != FILES[name]:
        raise SystemExit(f"Expected the unmodified file from {SOURCE}{name}")
    for line in data.decode().splitlines():
        row = line.partition("#")[0].strip()
        if not row:
            continue
        spec, prop = map(str.strip, row.split(";"))
        span = spec.split("..")
        yield range(int(span[0], 16), int(span[-1], 16) + 1), prop


def table(name, points):
    ranges = []
    for cp in sorted(points):
        if ranges and cp == ranges[-1][1] + 1:
            ranges[-1][1] = cp
        else:
            ranges.append([cp, cp])
    items = [".{0x%04x,0x%04x}," % tuple(pair) for pair in ranges]
    body = "".join("    " + " ".join(items[i:i+5]) + "\n" for i in range(0, len(items), 5))
    return f"const {name} = [_]Interval{{\n{body}}};\n"


def generate(folder):
    marks, spacing, skip, wide, emoji = set(), set(), set(), set(), set()
    for span, prop in read(folder, "extracted/DerivedGeneralCategory.txt"):
        if prop in ("Mn", "Me"):
            marks.update(span)
        elif prop == "Mc":
            spacing.update(span)
        elif prop == "Cn":
            skip.update(span)
    for span, prop in read(folder, "EastAsianWidth.txt"):
        if prop in ("W", "F"):
            wide.update(span)
    wide.difference_update(skip, marks)
    # Some Mc signs, particularly in Myanmar, form independent graphemes.
    # Preserve their own columns, along with the four wide Mc tone signs.
    attached = set()
    for span, prop in read(folder, "auxiliary/GraphemeBreakProperty.txt"):
        if prop in ("SpacingMark", "Extend"):
            attached.update(span)
    spacing.intersection_update(attached)
    spacing.difference_update(wide)
    bases, defaults = set(), set()
    for span, prop in read(folder, "emoji/emoji-data.txt"):
        if prop == "Extended_Pictographic":
            emoji.update(span)
        elif prop == "Emoji_Modifier_Base":
            bases.update(span)
        elif prop == "Emoji_Presentation":
            defaults.update(span)
    return (table("wide", wide) + table("marks", marks) +
            table("spacing_marks", spacing) + table("text_emoji_bases", bases - defaults) +
            table("extended_pictographic", emoji))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ucd", type=Path)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    current = OUTPUT.read_text(encoding="utf-8")
    start = current.index("const wide = [_]Interval{")
    end = current.index("// zig fmt: on", start)
    expected = current[:start] + generate(args.ucd) + current[end:]
    if args.check:
        if current != expected:
            raise SystemExit("Stale width, mark or emoji data")
    else:
        OUTPUT.write_text(expected, encoding="utf-8")


if __name__ == "__main__":
    main()
