"""Generate a fixed-size Zig coverage atlas from an application-owned font.
Usage and licensing notes are in docs/TYPEFACE.md.
"""
import argparse
import re
from pathlib import Path

from PIL import ImageFont


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--font", required=True, type=Path, help="TTF, OTF or TTC file")
    parser.add_argument("--index", type=int, default=0, help="face number in a font collection")
    parser.add_argument("--size", type=int, default=20, help="pixels per em")
    parser.add_argument("--out", required=True, type=Path, help="new Zig source file, e.g. labels.zig")
    text = parser.add_mutually_exclusive_group(required=True)
    text.add_argument("--chars", help="characters to bake")
    text.add_argument("--file", type=Path, help="UTF-8 text containing characters to bake")
    args = parser.parse_args()
    if not 1 <= args.size <= 256 or args.index < 0:
        parser.error("Expected size 1 to 256 and a non-negative face index")
    if not re.fullmatch(r"[a-zA-Z0-9_-]+\.zig", args.out.name):
        parser.error("Choose a simple filename such as labels.zig")
    data = args.out.with_suffix(".bin")
    if args.out.exists() or data.exists():
        parser.error("Choose a new output path. Neither output file may exist")
    if args.file is not None and args.file.stat().st_size > 4 * 1024 * 1024:
        parser.error("Text file may not exceed 4 MiB")
    source = args.chars if args.file is None else args.file.read_text(encoding="utf-8")
    cps = sorted({ord(c) for c in source if ord(c) >= 160})
    if not 1 <= len(cps) <= 8192:
        parser.error("Expected 1 to 8,192 distinct scalars at or above U+00A0")
    font = ImageFont.truetype(str(args.font), size=args.size, index=args.index)
    blob = bytearray()
    lines = ['const Atlas = @import("tidal").typeface.Atlas;',
             f'const pixels = @embedFile("{data.name}");',
             'pub const atlas = Atlas{', f'    .size = {args.size},', '    .glyphs = &.{']
    for cp in cps:
        glyph, (left, dy) = font.getmask2(chr(cp), mode="L", anchor="ls")
        w, h = glyph.size
        top = round(dy + args.size * 0.864)
        advance = font.getlength(chr(cp))
        if max(w, h, abs(top), abs(left), advance) > 512:
            parser.error(f"U+{cp:04X} exceeds the mask limit")
        if len(blob) + w * h > 32 * 1024 * 1024:
            parser.error("Coverage data exceeds 32 MiB. Bake fewer labels or reduce font size")
        start = len(blob)
        blob.extend(bytes(glyph))
        lines.extend(['        .{', f'            .scalar = 0x{cp:x},', '            .mask = .{',
                      f'                .bytes = pixels[{start}..{len(blob)}],',
                      f'                .w = {w},', f'                .h = {h},',
                      f'                .left = {left},', f'                .top = {top},',
                      f'                .advance = {advance},', '            },', '        },'])
    lines.extend(['    },', '};', ''])
    with data.open("xb") as out:
        out.write(blob)
    with args.out.open("x", encoding="utf8", newline="\n") as out:
        out.write("\n".join(lines))
    print(f"{len(cps)} glyphs, {len(blob)} bytes of masks")


if __name__ == "__main__":
    main()
