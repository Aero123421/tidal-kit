# Measuring and editing multilingual text

Use terminal columns for layout and UTF-8 byte offsets for slicing. A single step in the Zig editor can cross several code points. For example, the Korean syllable 한 takes two columns whether the source contains one code point or three. Tidal retains the original spelling.

| Single-line text | UTF-8 bytes | Columns | Zig editor steps |
| --- | ---: | ---: | ---: |
| `A` | 1 | 1 | 1 |
| `И` + U+0306 (Cyrillic short I) | 4 | 1 | 1 |
| `ب` + U+0651 + U+064E (Arabic marks) | 6 | 1 | 1 |
| `می‌خواهم` (Persian with U+200C) | 17 | 7 | 7 |
| `कु` (nonspacing vowel) | 6 | 1 | 1 |
| `कि` (spacing vowel) | 6 | 2 | 2 |
| `한` (U+D55C) | 3 | 2 | 1 |
| `한` (U+1112 U+1161 U+11AB) | 9 | 2 | 1 |
| `ｶﾞ` (halfwidth voiced kana) | 6 | 2 | 1 |
| `🇧🇷` | 8 | 2 | 1 |
| `👩‍👩‍👧‍👦` | 25 | 2 | 1 |
| `👩🏻‍❤️‍💋‍👨🏾` | 35 | 2 | 1 |

Measure a complete single line with Zig `ui.width(text)`, Rust `tidal_kit::measure(text)?`, Go `tidal.Width(text)` (returns a count and an error), JavaScript `ui.measure(text)` on the terminal UI, or C `tidal_width(bytes, byte_count)`. These calls use the same width rules. JavaScript string indices count UTF-16 code units. Keep them separate from Zig byte offsets.

## Slice a complete display glyph

In Zig, `next` returns the source byte count in `len` and the column count in `width`. `previous` finds the start of the last glyph in a prefix. `snap` moves an interior byte offset to the start or end of the containing glyph. Offsets already on a boundary stay there.

```zig
const ui = @import("tidal");
const expect = @import("std").testing.expect;

test "select the whole Korean syllable" {
    const line = "A한B";
    const start = ui.unicode.snap(line, 4, false);
    const end = ui.unicode.snap(line, 4, true);
    try expect(start == 1 and end == 10);
    try expect(ui.unicode.previous(line[0..end]) == start);
    try expect(ui.width(line[start..end]) == 2);
    try expect(ui.width(line) == 4);
}
```

`Canvas.text` stops before a two-column glyph if only one column remains. For styled fragments, pass neighboring runs together to `ui.richtext.spans`. A glyph can span two runs, even if the split is inside a UTF-8 sequence. The first byte determines the style. Across calls, retain the unfinished end of the line and redraw it when more bytes arrive. Adding fragment widths independently can overcount a syllable or flag.

## Where terminal behavior varies

- Tidal uses Unicode 15.0 width and mark data. East Asian ambiguous characters count as one column. Modern conjoining Hangul initials and vowels, with an optional final, count as one wide glyph. A precomposed syllable without a final can also absorb a final. Compatibility jamo and historical clusters have no such rule.
- The iterator groups nonspacing and enclosing marks with a base. Spacing vowel signs and consonants in Indic conjuncts can take separate steps. Tidal keeps logical order. Arabic shaping, right-to-left visual order and font coverage depend on the display environment. Test on the terminals your users run.
- In `می‌خواهم`, the zero-width non-joiner (ZWNJ, U+200C) belongs to the preceding Persian letter. One ZWNJ may follow an Arabic-script letter in the Arabic, Supplement or Extended-A/B blocks, with up to two intervening combining marks. It can end the current input while you type. Cursor motion and Backspace treat the letter and its suffix as one unit.
- Unattached or repeated ZWNJ, isolated nonspacing marks, unpaired zero-width joiners, bidi controls and tag characters display as U+FFFD. Each malformed UTF-8 byte also produces a replacement. The [Zig editor](EDITOR.md) rejects malformed input, unsupported controls and ZWNJ that cannot attach within the glyph's capacity. Use its line and column methods for tabs and line endings.
- Each glyph has one base and three continuation tokens. Selected emoji pairs and triples fit in a single token. The upper bound is ten scalars. Use `ui.unicode.max_glyph_bytes` (40 bytes) to size a lookahead buffer. Longer sequences and combinations that cannot be packed split into multiple units. The iterator implements a bounded subset of [Unicode grapheme segmentation](https://www.unicode.org/reports/tr29/). Terminals can also disagree about the width of joined emoji.

When reading raw cell data, stop at the first zero token. Call `ui.unicode.expand(token)` and read its up to three nonzero scalars in order. The older `unpack(token)` has two output slots and returns U+FFFD for a triple. The built-in renderer and snapshot writers use `expand`.

See [the Japanese guide](UNICODE.md) for kana, streaming and terminal repaint examples.

## Verify the policy

Run `zig test src/unicode.zig` from the SDK root. The tests cover all 11,172 modern Hangul syllables, mixed-script cursor movement, packed emoji and malformed input.

For an optional offline audit, save the original [Emoji 15.0 test data](https://www.unicode.org/Public/emoji/15.0/emoji-test.txt) as `emoji-test.txt`. Run this command from the repository root.

```sh
zig run --dep tidal -Mroot=tools/check_emoji.zig -Mtidal=src/root.zig -- emoji-test.txt
```

The audit checks the input SHA-256. Of 3,655 fully qualified entries, 3,652 fit in two columns, round-trip through the grid and snapshot, and edit as a unit. The other three are the flags of England, Scotland and Wales. Their invisible tag characters are deliberately replaced. This test measures Tidal's behavior. The terminal and font determine the visible result.

The `extended_pictographic` ranges used to decide which symbols can join come from [Unicode 15.0 emoji-data.txt](https://www.unicode.org/Public/15.0.0/ucd/emoji/emoji-data.txt) under the [Unicode license](../NOTICE). To regenerate the range entries, save the linked file as `emoji-data.txt` and run the following in that directory.

```sh
python3 - <<'PY'
from pathlib import Path
ranges = []
for line in Path("emoji-data.txt").read_text(encoding="utf-8").splitlines():
    spec, _, prop = line.partition("#")[0].partition(";")
    if prop.strip() != "Extended_Pictographic":
        continue
    codes = spec.strip().split("..")
    start, end = int(codes[0], 16), int(codes[-1], 16)
    if ranges and ranges[-1][1] + 1 == start:
        ranges[-1][1] = end
    else:
        ranges.append([start, end])
for i in range(0, len(ranges), 5):
    print("    " + " ".join(".{0x%04x,0x%04x}," % tuple(r) for r in ranges[i:i+5]))
PY
```
