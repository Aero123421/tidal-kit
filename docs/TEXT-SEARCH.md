# Multilingual picker search

The built-in Zig `ui.Picker` and its C, Rust and Go wrappers find **contiguous substrings** using Unicode 15.0 default simple case folding. Type `проект` to find `Проекты`. Matching keeps the label, query, duplicate rows and original list order intact. An empty query shows every row.

| Label | Query | Match | Why |
| --- | --- | --- | --- |
| `CAFÉ` | `afé` | Yes | Accented letters have case pairs. |
| `ΟΔΟΣ` | `οδος` | Yes | Sigma Σ, σ and final ς fold together. |
| `Проекты` | `РОЕ` | Yes | Case can differ inside a word. |
| `Straße` | `STRAẞE` | Yes | Capital ẞ folds to ß. |
| `Straße` | `STRASSE` | No | Simple folding keeps each code point separate. |
| `İzmir` | `izmir` | No | Locale-specific Turkish mappings are outside the default rules. |
| `東京` | `京` | Yes | Characters without case match literally. |
| `한` | `한` | No | Equivalent display widths do not imply identical code points. |

The picker does no normalization, accent stripping, transliteration or word splitting. Precomposed `é` differs from `e` followed by U+0301. Searching for `e` alone can find the base of that decomposed spelling because matching operates on code points. For display and cursor boundaries see [Text width](TEXT-WIDTH.md).

## Try it in a Zig test

```zig
const ui = @import("tidal");
const std = @import("std");

test "a Greek query returns the original item index" {
    const labels = [_][]const u8{ "Other", "ΟΔΟΣ", "οδος" };
    var storage: ui.Picker.Storage(labels.len, 64) = undefined;
    var picker = try storage.init(&labels);
    for ([_]u21{ 'ο', 'δ', 'ο', 'ς' }) |cp| {
        _ = picker.handle(.{ .key = .{ .code = .char, .cp = cp } });
    }
    try std.testing.expectEqualStrings("οδος", picker.query());
    try std.testing.expectEqualSlices(usize, &.{ 1, 2 }, picker.matches[0..picker.count]);
    try std.testing.expectEqual(1, picker.handle(.{ .key = .{ .code = .enter } }).chosen);
}
```

## Cost and input boundaries

Each query change scans the labels. The matcher allocates no heap memory. For ordinary ASCII searches it uses Zig's byte search. Searches involving `k` or `s` also consider the Kelvin sign K and long s ſ. For Unicode comparisons the matcher caches up to 16 folded query code points and reads the remainder from the original UTF-8. This cache does not limit the query. Query storage limits still count source bytes.

A long label with many partial matches can require repeated comparisons. Navigation and painting reuse the filtered indices. For a large changing corpus, consider an application index and a custom results view.

Zig accepts borrowed label bytes. Malformed bytes interrupt a match. A valid substring on either side can still match. The editor rejects malformed query input, and the native embedded picker rejects malformed labels at creation.

## Verify or regenerate the data

Run `zig test src/picker.zig` to exercise filtering, selection and all 1,454 simple case mappings in both directions. Normal builds and tests require no downloads.

The table in [casefold.zig](../src/casefold.zig) uses the common and simple entries (statuses C and S) of [Unicode CaseFolding.txt 15.0.0](https://www.unicode.org/Public/15.0.0/ucd/CaseFolding.txt), covered by the [Unicode license](../NOTICE). To verify it, save that file unchanged and run the following from the repository root.

```sh
python3 tools/generate_casefold.py /path/to/CaseFolding.txt --check
```

Omit `--check` to regenerate the table in place. The generator verifies the source SHA-256 and checks that expanding the compressed ranges reproduces the source mappings exactly.
