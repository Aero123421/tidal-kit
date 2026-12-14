# Measuring and editing multilingual text

A cursor has a byte offset in a file and a column on screen. The next press of Right moves over one extended grapheme cluster. These numbers can differ even on a single line. Tidal preserves the original spelling.

| Text | UTF-8 bytes | Terminal columns | Editor steps |
| --- | ---: | ---: | ---: |
| `A` | 1 | 1 | 1 |
| `И` + U+0306 (Cyrillic short I) | 4 | 1 | 1 |
| `ب` + U+0651 + U+064E (Arabic marks) | 6 | 1 | 1 |
| `می‌خواهم` (Persian with U+200C) | 17 | 7 | 7 |
| `कु` (nonspacing vowel) | 6 | 1 | 1 |
| `कि` (spacing vowel) | 6 | 2 | 1 |
| `क्षि` (conjunct and vowel) | 12 | 3 | 1 |
| `한` (U+D55C) | 3 | 2 | 1 |
| `한` (U+1112 U+1161 U+11AB) | 9 | 2 | 1 |
| `ｶﾞ` (halfwidth voiced kana) | 6 | 2 | 1 |
| `🇧🇷` | 8 | 2 | 1 |
| `👩‍👩‍👧‍👦` | 25 | 2 | 1 |
| `👩🏻‍❤️‍💋‍👨🏾` | 35 | 2 | 1 |

## Choose a boundary

| Language | Measure one line | Split into editing units |
| --- | --- | --- |
| Zig | `ui.width(text)` | `ui.grapheme.next(text)` returns the first cluster's byte count, or `null` |
| C | `tidal_width(text, n)` | `tidal_grapheme_ends(text, n, ends, capacity)` writes exclusive UTF-8 end offsets |
| Rust | `tidal_kit::measure(text)?` | `tidal_kit::graphemes(text)?` yields borrowed slices in either direction |
| Go | `tidal.Width(text)` | `tidal.Graphemes(text)` returns the substrings and an error |
| Python | `screen.measure(text)` | `tidal.graphemes(text)` returns a list of strings |
| JavaScript and TypeScript | `ui.measure(text)` | `ui.graphemes(text)` returns an array of strings |

The C and Wasm calls accept up to 1 MiB of UTF-8. The C function returns the total count even if the output array is short. Query it with `NULL, 0` to size the array. Check for `UINT32_MAX` before allocating. JavaScript string indices count UTF-16 code units. Use the API's documented offset unit for each selection.

[TextArea](TEXTAREA.md), the Zig editor and single-line Zig fields use Unicode 17 extended grapheme boundaries from [UAX #29](https://www.unicode.org/reports/tr29/). The standalone JavaScript [LineEditor](../bindings/js/README.md) uses its host's `Intl.Segmenter`. Its Unicode version can vary. Both halves of CRLF form a single editing step. The standalone Zig and C segmenters give each malformed byte its own boundary. Editors validate input separately.

## Slice a complete display glyph

A display glyph occupies one or two columns. `Canvas.text` skips the final wide glyph if only one column remains. Use `ui.unicode.next`, `previous` and `snap` when painting by column. Use `ui.grapheme` for user selections. A long cluster can span several glyphs.

```zig
const ui = @import("tidal");
const expect = @import("std").testing.expect;

test "select the conjunct and measure the columns it covers" {
    const text = "Aक्षिB";
    const start = ui.grapheme.snap(text, 4, false);
    const end = ui.grapheme.snap(text, 4, true);
    try expect(start == 1 and end == 13);
    try expect(ui.grapheme.previous(text[0..end]) == start);
    try expect(ui.grapheme.next(text[start..]).? == end - start);
    try expect(ui.width(text[start..end]) == 3);

    const first = ui.unicode.next(text[start..]).?;
    try expect(first.width == 1 and first.len == "क्".len);
    try expect(ui.unicode.previous(text[0..end]) == start + first.len);
    try expect(ui.unicode.snap(text, 4, true) == start + first.len);
}
```

Pass neighboring styled runs to `ui.richtext.spans` together. A display glyph can span two runs, even if the split is inside a UTF-8 sequence. The first byte determines the style. Across calls, retain the unfinished end of the line and redraw it when more bytes arrive. Adding fragment widths independently can overcount a syllable or flag.

## Where terminal behavior varies

- Widths use Unicode 17.0 assigned East Asian wide and fullwidth ranges. Ambiguous characters normally take one column. A single regional indicator and a complete flag each take two. Nine emoji modifier bases with default text presentation (including `✌`) reserve two columns even before a skin tone arrives. An explicit text selector U+FE0E on one of those bases asks for one column.
- Modern Hangul initials and vowels, with an optional final, fit in one wide glyph. A precomposed syllable without a final can absorb a final. A narrow spacing vowel sign that extends its base shares a wide glyph with it. Updating the vowel redraws the base as well.
- Some emulators draw each pictograph in a joined emoji or advance fewer columns for an unfamiliar character. The ANSI renderer can erase the allocated columns with ECH, reposition the next run and repaint neighbors a longer sequence may have overwritten. This protects the following text in many common cases. A component of the original glyph can still be missing. See the [libvterm checks](VTERM.md) and [Japanese examples](UNICODE.md).
- In `می‌خواهم`, one zero-width non-joiner (ZWNJ, U+200C) may follow an Arabic-script letter in the Arabic, Supplement or Extended-A/B blocks, with up to two intervening combining marks. It can end a partial input. Unattached or repeated ZWNJ, isolated combining marks, unpaired joiners, bidi controls, tag characters and malformed UTF-8 bytes display as U+FFFD. The [editor](EDITOR.md) rejects malformed UTF-8, unsupported controls and invalid ZWNJ attachment.
- A cell stores a base and three continuation tokens. Selected emoji pairs and triples share a token. The bound is ten scalars or `ui.unicode.max_glyph_bytes` (40 bytes). Longer or unsupported sequences can split at display time. Text stays in logical order. Arabic shaping, right-to-left visual order, font coverage and IME candidates depend on the host.

When reading raw cell data, stop at the first zero token. Call `ui.unicode.expand(token)` and read its up to three nonzero scalars in order. The older `unpack(token)` has two slots and returns U+FFFD for a triple.

## Verify the policy

Run `zig test src/unicode.zig` and `zig test src/grapheme.zig` without downloads. The tests check the shortcuts against the full property tables, all 11,172 modern Hangul syllables and mixed-script forward and backward movement.

For a reproducible offline audit, collect these unmodified [Unicode 17.0 files](https://www.unicode.org/Public/17.0.0/) in one directory. The generators also accept the original `ucd/` directory structure. The data is covered by the [Unicode license](../NOTICE).

- `ucd/CaseFolding.txt`, `ucd/DerivedCoreProperties.txt`, `ucd/EastAsianWidth.txt` and `ucd/extracted/DerivedGeneralCategory.txt`
- `ucd/auxiliary/GraphemeBreakProperty.txt` and `ucd/auxiliary/GraphemeBreakTest.txt`
- `ucd/emoji/emoji-data.txt` and `emoji/emoji-test.txt`

From the repository root, set `UCD` to the directory of flat files. The tools validate SHA-256 sums. Omit `--check` from a generator to rewrite its table.

```sh
python3 tools/generate_width.py "$UCD" --check
python3 tools/generate_grapheme.py "$UCD" --check
python3 tools/generate_casefold.py "$UCD/CaseFolding.txt" --check
zig run --dep grapheme -Mroot=tools/check_grapheme.zig -Mgrapheme=src/grapheme.zig -- "$UCD/GraphemeBreakTest.txt"
zig run --dep tidal -Mroot=tools/check_emoji.zig -Mtidal=src/root.zig -- "$UCD/emoji-test.txt"
```

All 766 official grapheme cases pass in both directions and at every byte offset. Of 3,944 fully qualified Emoji 17.0 entries, 3,941 round-trip through the grid and snapshot as a single two-column glyph and edit as a unit. Three flags (England, Scotland and Wales) use invisible tags that Tidal replaces. The emoji audit also accepts the original [Emoji 15.0 file](https://www.unicode.org/Public/emoji/15.0/emoji-test.txt).
