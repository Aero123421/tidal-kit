"""Bake a portable .tka or a fixed-size .zig/.bin atlas from your own font.
Generation requires Pillow with FreeType. See docs/TYPEFACE.md for licensing.
"""
import argparse
from contextlib import ExitStack
from pathlib import Path
import re
import struct


HEADER = struct.Struct("<4sHH")
RECORD = struct.Struct("<IIHHhhHH")
MAX_TEXT = 4 * 1024 * 1024
MAX_PAIRS = 8192


def load_font(path, size, index):
    try:
        from PIL import ImageFont
        # Avoid truetype() quietly substituting a system font with the same basename.
        font = ImageFont.FreeTypeFont(str(path), size=size, index=index)
    except ImportError as error:
        raise ValueError("Install Pillow 8 or later with FreeType to generate an atlas") from error
    except OSError as error:
        raise ValueError(f"Cannot load font {path} (face {index}): {error}") from error
    if not hasattr(font, "getlength"):
        raise ValueError("Upgrade to Pillow 8 or later to generate an atlas")
    return font


def scalars(args, sizes):
    source = args.chars
    if args.file is not None:
        with args.file.open("rb") as file:
            raw = file.read(MAX_TEXT + 1)
        if len(raw) > MAX_TEXT:
            raise ValueError("Text file may not exceed 4 MiB")
        source = raw.decode("utf-8")
    chars = set()
    for cp in map(ord, source):
        if cp < 0xA0:
            continue
        if 0xD800 <= cp <= 0xDFFF:
            raise ValueError("Expected Unicode scalar values")
        chars.add(cp)
        if len(chars) * len(sizes) > MAX_PAIRS:
            raise ValueError("Expected at most 8,192 distinct size and character pairs")
    if not chars:
        raise ValueError("Expected at least one character at or above U+00A0")
    return sorted(chars)


def check_coverage(path, index, cps):
    try:
        from fontTools.ttLib import TTFont
    except ImportError as error:
        raise ValueError("Install fontTools to use --strict") from error
    face = f"{path} (face {index})"
    try:
        with TTFont(path, fontNumber=index, lazy=True) as font:
            cmap = font.getBestCmap()
    except Exception as error:
        # Table decoders can raise format-specific exceptions outside TTLibError.
        raise ValueError(f"Cannot read Unicode cmap for {face}: {error}") from error
    if not cmap:
        raise ValueError(f"No usable Unicode cmap for {face}")
    missing = [cp for cp in cps if cmap.get(cp) in (None, ".notdef")]
    if missing:
        names = ", ".join(f"U+{cp:04X}" for cp in missing[:8])
        if len(missing) > 8:
            names += f" and {len(missing) - 8} more"
        raise ValueError(f"{face} lacks glyphs for {names}")


def bake(args, sizes, cps, portable):
    count = len(cps) * len(sizes)
    if portable:
        # Reserve the directory so each offset already points into the final file.
        start = HEADER.size + RECORD.size * count
        blob = bytearray(start)
        HEADER.pack_into(blob, 0, b"TKA1", 0, count)
        entry = HEADER.size
    else:
        data = args.out.with_suffix(".bin")
        blob = bytearray()
        lines = ['const Atlas = @import("tidal").typeface.Atlas;',
                 f'const pixels = @embedFile("{data.name}");',
                 'pub const atlas = Atlas{', f'    .size = {sizes[0]},', '    .glyphs = &.{']
    limit = 16 if portable else 32
    for size in sizes:
        font = load_font(args.font, size, args.index)
        for cp in cps:
            glyph, (left, dy) = font.getmask2(chr(cp), mode="L", anchor="ls")
            w, h = glyph.size
            top = round(dy + size * 0.864)
            advance = font.getlength(chr(cp))
            if not (0 <= w <= 512 and 0 <= h <= 512 and abs(top) <= 512 and
                    abs(left) <= 512 and 0 <= advance <= 512):
                raise ValueError(f"U+{cp:04X} at {size}px exceeds the mask limit")
            offset = len(blob)
            if offset + w * h > limit * 1024 * 1024:
                raise ValueError(f"Atlas exceeds {limit} MiB. Bake fewer labels or reduce font size")
            blob.extend(bytes(glyph))
            if len(blob) != offset + w * h:
                raise ValueError(f"U+{cp:04X} at {size}px has an invalid alpha mask")
            if portable:
                RECORD.pack_into(blob, entry, cp, offset, w, h, left, top, round(advance * 64), size)
                entry += RECORD.size
            else:
                lines.extend(['        .{', f'            .scalar = 0x{cp:x},', '            .mask = .{',
                              f'                .bytes = pixels[{offset}..{len(blob)}],',
                              f'                .w = {w},', f'                .h = {h},',
                              f'                .left = {left},', f'                .top = {top},',
                              f'                .advance = {advance},', '            },', '        },'])
    if portable:
        return {args.out: blob}, len(blob) - start
    lines.extend(['    },', '};', ''])
    return {data: blob, args.out: "\n".join(lines).encode("utf-8")}, len(blob)


def write_new(outputs):
    # A failure creating the second Zig file must not leave a stray sidecar.
    with ExitStack() as cleanup:
        for path, contents in outputs.items():
            with path.open("xb") as out:
                cleanup.callback(path.unlink, missing_ok=True)
                out.write(contents)
        cleanup.pop_all()


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--font", required=True, type=Path, help="path to a TTF, OTF or TTC file")
    parser.add_argument("--index", type=int, default=0, help="face number in a font collection")
    parser.add_argument("--strict", action="store_true",
                        help="require a Unicode cmap entry for every character baked (needs fontTools)")
    parser.add_argument("--size", type=int, action="append",
                        help="pixels per em (default 20), repeat for multiple sizes in a .tka")
    parser.add_argument("--out", required=True, type=Path, help="new labels.tka or labels.zig + labels.bin")
    text = parser.add_mutually_exclusive_group(required=True)
    text.add_argument("--chars", help="characters to bake")
    text.add_argument("--file", type=Path, help="UTF-8 text containing characters to bake")
    args = parser.parse_args(argv)
    sizes = sorted(set(args.size or [20]))
    if sizes[0] < 1 or sizes[-1] > 256 or args.index < 0:
        parser.error("Expected size 1 to 256 and a non-negative face index")
    portable = args.out.suffix == ".tka"
    if not portable:
        if not re.fullmatch(r"[a-zA-Z0-9_-]+\.zig", args.out.name):
            parser.error("Choose a filename such as labels.tka or labels.zig")
        if len(sizes) != 1:
            parser.error("Use .tka for multiple sizes. A .zig atlas accepts one size")
    paths = [args.out] if portable else [args.out, args.out.with_suffix(".bin")]
    try:
        for path in paths:
            if path.exists() or path.is_symlink():
                raise ValueError(f"Choose a new output path. {path} already exists")
        cps = scalars(args, sizes)
        if args.strict:
            check_coverage(args.font, args.index, cps)
        outputs, mask_bytes = bake(args, sizes, cps, portable)
        write_new(outputs)
    except (OSError, ValueError, OverflowError) as error:
        parser.error(str(error))
    print(f"{len(cps) * len(sizes)} glyphs, {mask_bytes} bytes of masks")


if __name__ == "__main__":
    main()
