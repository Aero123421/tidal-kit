"""Rebuild the two embedded outline tables from a pinned Inter font.
See docs/TYPEFACE.md. Neither Python nor fontTools is used at runtime.
"""
import argparse
import hashlib
from math import cos, pi, sin
from pathlib import Path
import struct

from fontTools.ttLib import TTFont
from fontTools.varLib.instancer import instantiateVariableFont

HERE = Path(__file__).resolve().parent
SHA256 = "2c295d99e26dcf357d4d01bcf270fd6924b600c9a13dd8c363ef114f4c6976fa"
ICONS = "←↑→↓↖↗↘↙"
EXTRA = "Œœı  –—‘’‚“”„•…′″‹›⁄€™−" + ICONS + "�"


def kern_pairs(font):
    # This Inter subset has two pair adjustment types, explicit pairs
    # and class pairs. Only the first matching subtable per lookup applies.
    gpos = font["GPOS"].table
    lookup_ids = next(
        feature.Feature.LookupListIndex for feature in gpos.FeatureList.FeatureRecord
        if feature.FeatureTag == "kern"
    )
    tables = []
    for lookup_id in dict.fromkeys(lookup_ids):
        lookup = gpos.LookupList.Lookup[lookup_id]
        assert lookup.LookupType == 2
        rules = []
        for table in lookup.SubTable:
            assert table.ValueFormat1 == 4 and table.ValueFormat2 == 0
            if table.Format == 1:
                pairs = {(left, record.SecondGlyph): record.Value1.XAdvance
                         for left, pairs in zip(table.Coverage.glyphs, table.PairSet)
                         for record in pairs.PairValueRecord}
                rules.append(pairs)
            else:
                assert table.Format == 2
                rules.append((set(table.Coverage.glyphs), table))
        tables.append(rules)

    def kern(left, right):
        if not left or not right:
            return 0
        value = 0
        for rules in tables:
            for rule in rules:
                if isinstance(rule, dict):
                    if (left, right) in rule:
                        value += rule[left, right]
                        break
                elif left in rule[0]:
                    table = rule[1]
                    i = table.ClassDef1.classDefs.get(left, 0)
                    j = table.ClassDef2.classDefs.get(right, 0)
                    value += table.Class1Record[i].Class2Record[j].Value1.XAdvance
                    break
        return round(value / 8)

    return kern


def outlines(font, name, cp, weight):
    if cp == 0xFFFD:
        # A neutral outlined replacement. The reverse inner contour cuts a hole.
        contours = [[(160, 0), (160, 1490), (1320, 1490), (1320, 0)],
                    [(310, 150), (1170, 150), (1170, 1340), (310, 1340)]]
        return 1480, [(x, y, 1, i == 3) for contour in contours
                      for i, (x, y) in enumerate(contour)]
    if chr(cp) in ICONS:
        a = {"→": 0, "↗": 1, "↑": 2, "↖": 3,
             "←": 4, "↙": 5, "↓": 6, "↘": 7}[chr(cp)] * pi / 4
        h = 72 if weight == 400 else 95
        path = [(-820, h), (530, h), (90, 510), (90 + h * 1.4, 510 + h * 1.4),
                (630 + h * 1.4, 0), (90 + h * 1.4, -510 - h * 1.4),
                (90, -510), (530, -h), (-820, -h)]
        return 1900, [(950 + x * cos(a) - y * sin(a), 710 + x * sin(a) + y * cos(a),
                       1, i == len(path) - 1) for i, (x, y) in enumerate(path)]
    g = font["glyf"][name]
    coords, ends, flags = g.getCoordinates(font["glyf"])
    assert all(flags[i] & 1 for i in [0] + [n+1 for n in ends[:-1]]) if coords else True
    return font["hmtx"][name][0], [(x, y, flags[i] & 1, i in ends)
                                   for i, (x, y) in enumerate(coords)]


def build(path, weight):
    font = instantiateVariableFont(TTFont(path), {"wght": weight, "opsz": 16})
    assert font["head"].unitsPerEm == 2048
    chars = list(range(32, 127)) + [i for i in range(160, 256) if i != 173]
    chars.extend(sorted(map(ord, EXTRA)))
    assert len(chars) <= 255 and chars == sorted(set(chars))
    cmap = font.getBestCmap()
    names = [cmap.get(cp) if chr(cp) not in ICONS + "�" else None for cp in chars]
    pairs = kern_pairs(font)
    rows = {}
    ink = bytearray()
    index = bytearray()
    def pack_adjustment(value):
        assert -128 <= value <= 127
        return value & 255

    key_rows = []
    for name in names:
        row = bytes(pack_adjustment(pairs(name, right)) for right in names)
        key_rows.append(rows.setdefault(row, len(rows)))
    columns = {}
    key_cols = []
    for col in zip(*rows):
        key_cols.append(columns.setdefault(col, len(columns)))
    for cp, name, row, col in zip(chars, names, key_rows, key_cols):
        advance, points = outlines(font, name, cp, weight)
        index += struct.pack("<HHHBBB", cp, advance, len(ink), len(points), row, col)
        for x, y, on_curve, last in points:
            x, y = round(x / 2) + 256, round(y / 2) + 384
            assert 0 <= x < 2048 and 0 <= y < 2048
            bits = x | (y << 11) | (not on_curve) << 22 | last << 23
            ink.extend(bits.to_bytes(3, "little"))
    kern = b"".join(bytes(row) for row in zip(*columns))
    return struct.pack("<HBB", len(chars), len(rows), len(columns)) + index + kern + ink


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("input", type=Path)
    args = parser.parse_args()
    if hashlib.sha256(args.input.read_bytes()).hexdigest() != SHA256:
        parser.error("Expected @fontsource-variable/inter 5.3.1 inter-latin-standard-normal.woff2")
    for weight in (400, 600):
        data = build(args.input, weight)
        out = HERE / ("ui-%d.bin" % weight)
        out.write_bytes(data)
        print(out.name, len(data), hashlib.sha256(data).hexdigest())


if __name__ == "__main__":
    main()
