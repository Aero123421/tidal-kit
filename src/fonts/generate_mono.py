"""Rebuild the Noto Sans Mono 2.006 tables from Debian fonts-noto-mono 20201225-2."""
import argparse
import hashlib
from math import sqrt
from pathlib import Path
import struct

from fontTools.ttLib import TTFont

from generate import EXTRA, HERE, outlines

FACES = {
    400: ("Regular", "6b692c4b6d15ccf59f1c1fe8d11cb8a92f51960f3e9f1f523781755a3af7e29f"),
    700: ("Bold", "b22563d5f03b345a62115e78d8789c9ed99c2cfa8059fad6e7a5c4ced288e21e"),
}
CHARS = list(range(32, 127)) + [i for i in range(160, 256) if i != 173] + sorted(map(ord, EXTRA))


def glyph(font, cmap, cp, weight):
    if cp == 0xfffd:
        # Fit the shared neutral replacement to one cell, retaining cap height.
        advance, points = outlines(font, None, cp, weight)
        return [(x * 600 / advance, y * 1000 / 2048, on, end) for x, y, on, end in points]

    # Use the font's actual arrows, bypassing generate.outlines' synthetic icons.
    diagonal = {"↖": (1, 1), "↗": (1, -1), "↘": (-1, -1), "↙": (-1, 1)}.get(chr(cp))
    name = cmap[ord("↑") if diagonal else cp]
    _, points = outlines(font, name, 0, weight)
    if diagonal:
        # Rotate the up arrow about its bounding-box center in font units.
        c, s = (sign / sqrt(2) for sign in diagonal)
        return [(300 + 1.15 * (c * (x - 300) - s * (y - 266)),
                 307 + 1.15 * (s * (x - 300) + c * (y - 266)), on, end)
                for x, y, on, end in points]
    if chr(cp) in "←→↑↓":
        # Source horizontal arrows sit just 166 units above the baseline.
        # Set their visual center close to the middle of a lowercase x.
        middle = 166 if chr(cp) in "←→" else 266
        return [(300 + 1.15 * (x - 300), 290 + 1.15 * (y - middle), on, end)
                for x, y, on, end in points]
    # Center the zero-advance fraction slash and the overhanging regular TM.
    shift = 300 if cp == 0x2044 else 10 if cp == 0x2122 and weight == 400 else 0
    return [(x + shift, y, on, end) for x, y, on, end in points]


def build(path, weight):
    font = TTFont(path)
    assert font["head"].unitsPerEm == 1000
    assert len(CHARS) == 222 and CHARS == sorted(set(CHARS))
    cmap = font.getBestCmap()
    index = bytearray(struct.pack("<HBB", len(CHARS), 1, 1))
    ink = bytearray()
    for cp in CHARS:
        points = glyph(font, cmap, cp, weight)
        assert len(points) <= 96
        index += struct.pack("<HHHBBB", cp, round(2048 * 0.6), len(ink), len(points), 0, 0)
        for x, y, on, end in points:
            assert 0 <= x <= 600
            x, y = round(x * 1024 / 1000) + 256, round(y * 1024 / 1000) + 384
            assert 0 <= x < 2048 and 0 <= y < 2048
            bits = x | (y << 11) | (not on) << 22 | end << 23
            ink.extend(bits.to_bytes(3, "little"))
    return index + b"\0" + ink  # Single zero kerning pair.


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path, nargs="?", default=Path("/usr/share/fonts/truetype/noto"))
    args = parser.parse_args()
    for weight, (style, digest) in FACES.items():
        path = args.directory / f"NotoSansMono-{style}.ttf"
        if hashlib.sha256(path.read_bytes()).hexdigest() != digest:
            parser.error(f"Unexpected SHA-256 for {path}")
        data = build(path, weight)
        out = HERE / f"mono-{weight}.bin"
        out.write_bytes(data)
        print(out.name, len(data), hashlib.sha256(data).hexdigest())


if __name__ == "__main__":
    main()
