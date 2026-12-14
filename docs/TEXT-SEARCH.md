# Multilingual search and filtering

Zig `ui.Picker`, the native picker bindings and the portable search functions find **contiguous substrings** using Unicode 17.0.0 default simple case folding. Type `проект` to find `Проекты`. Matching keeps the label, query, duplicate rows and original list order intact. An empty query shows every row.

| Label | Query | Match | Why |
| --- | --- | --- | --- |
| `CAFÉ` | `afé` | Yes | Accented letters have case pairs. |
| `ΟΔΟΣ` | `οδος` | Yes | Sigma Σ, σ and final ς fold together. |
| `Проекты` | `РОЕ` | Yes | Case can differ inside a word. |
| `𖺠` | `𖺻` | Yes | Unicode 17 pairs Beria Erfe capital and small Arkab (U+16EA0 and U+16EBB). |
| `ﬅ` | `ﬆ` | Yes | U+FB05 folds to U+FB06. Neither ligature matches the two letters `st`. |
| `Straße` | `STRAẞE` | Yes | Capital ẞ folds to ß. |
| `Straße` | `STRASSE` | No | Simple folding keeps each code point separate. |
| `İzmir` | `izmir` | No | Locale-specific Turkish mappings are outside the default rules. |
| `東京` | `京` | Yes | Characters without case match literally. |
| `한` | `한` | No | Equivalent display widths do not imply identical code points. |

The picker does no normalization, accent stripping, transliteration or word splitting. Precomposed `é` differs from `e` followed by U+0301. Searching for `e` alone can find the base of that decomposed spelling because matching operates on code points. For display and cursor boundaries see [Text width](TEXT-WIDTH.md).

## Choose by data lifetime

| Input | Use | Result |
| --- | --- | --- |
| Fixed set of labels | [Picker](../src/picker.zig) | Query editor, scrolling, selected original index and activation. In Zig the labels are borrowed. Native wrappers copy them. |
| A list that grows or changes order | `FilterIndex` with a [virtual list](../src/virtual_list.zig) | A packed, reusable copy of just the labels. Each query yields source row numbers. The application retains IDs, metadata and sort order. |
| One string | `ui.search.Query.init(needle).find(label)` in Zig, `tidal_find` in C | First half-open **byte** range in the label. For `海Kſ` and `ks` the range is `[3, 8)`. |
| Very long lines | `ui.search.LineQuery` | The same offsets, with a linear-time bound for queries up to 512 bytes. |
| Styled terminal output | [`ui.ansi.find`](LOGS.md#build-a-search-preview) | First half-open **cell** range in visible text, including the whole glyph. |

The [Rust example](../bindings/rust/examples/filter.rs) adds records on F5 and keeps the active record by ID. See the APIs for [Go](../bindings/go/README.md), [Rust](../bindings/rust/README.md), [Python](../bindings/python/README.md) and [JS/TypeScript](../bindings/js/README.md). In C, pass `tidal_filter` one byte column and `count + 1` offsets, including the final byte length. There is no delimiter. A label can contain NUL or LF. In Zig you can scan the host's own rows with a borrowed query and store positions in [`ui.data.Marks`](../src/marks.zig).

The portable batch API accepts up to 1,048,576 rows, 64 MiB of labels and 512 bytes per UTF-8 query. An empty query matches every row. The [seven-language test](../tests/search_parity.py) checks original offsets, malformed bytes, duplicate rows and the query limit. A match can include part of a grapheme. Snap to display boundaries before styling a string.

Refresh the filter on edits or data changes. Retain the ordered result across paints and keyboard navigation. After replacing rows, invalidate previous pointer targets even if the count is unchanged. A press on a stale picker row blocks Enter until a new paint, edit or selection movement. A keyboard-only edit followed by Enter can still accept the first match.

## Keep up with an append-only stream

For a growing test log or job queue, save the row count as `first` before appending a batch. If the query and earlier records are unchanged, scan only `[first, count)`. Append the new hits to your previous result. For example, after 500,000 records the first new hit can be `500003`. Use it directly to fetch the label and metadata.

| Host | Search the newly appended rows |
| --- | --- |
| Zig | `try query.filterFrom(labels, first, out)` with `ui.search.LineQuery` |
| C | `tidal_filter_from(data, len, offsets, count, first, query, query_len, out, capacity)` |
| Rust | `index.filter_from_into(query, first, out)?` |
| Go | `index.FilterFromInto(query, first, out)` |
| Python | `index.filter_into(query, out, first=first)` with an `array('I')` |
| JS and TypeScript | `index.filterInto(query, out, first)` with a `Uint32Array` |

Pass an output slice with space for the new matches. Each call returns the total number of matches in the new batch, including any that did not fit. Use the total to grow the buffer and retry if needed. An empty batch returns zero. Rebuild the result from row zero after a new query, deletion, replacement or sort. Keep the previous query alongside its last scanned row if a worker can finish after another search starts.

## Select the match

Use both offsets in the original text. A one-byte query like `k` can match the three-byte Kelvin sign `K`. With a decomposed accent, the editor can select more bytes than the search found. Read the selection before replacing if the exact spelling matters. Skip the edit on a miss. If a worker searched an older revision, discard the result or search the current text again.

The [editor guide](TEXTAREA.md#jump-to-a-search-result-or-a-diagnostic) maps byte selections and cell coordinates to each host language. This Python example uses a precomposed character to replace a base letter and its combining accent in one undoable edit.

```python
from tidal import TextArea, find

with TextArea("海辺\r\nCafe\u0301") as draft:
    hit = find(draft.text, "E")
    if hit is not None:
        draft.select_bytes(*hit)
        if draft.selected_text == "e\u0301":
            draft.insert("é")
    assert draft.text == "海辺\r\nCafé"
```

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

test "replace only the bytes found in this revision" {
    var draft = try ui.TextArea.init(std.testing.allocator, "海K", 64);
    defer draft.deinit();
    const hit = ui.search.Query.init("k").find(draft.text()) orelse return error.MissingMatch;
    try draft.selectBytes(hit.start, hit.end);
    try std.testing.expectEqualStrings("K", draft.selected());
    try draft.insert("K");
    try std.testing.expectEqualStrings("海K", draft.text());
}
```

## Picker cost and input boundaries

Each query change scans the labels. The matcher allocates no heap memory. For ordinary ASCII searches it uses Zig's byte search. Searches involving `k` or `s` also consider the Kelvin sign K and long s ſ. For Unicode comparisons the matcher caches up to 16 folded query code points and reads the remainder from the original UTF-8. This cache does not limit the query. Query storage limits still count source bytes.

A long label with many partial matches can require repeated comparisons. Navigation and painting reuse the filtered indices. A batch query also scans its inputs. Packing avoids repeated transcoding and per-row foreign calls. For a corpus too large to scan on each edit, use a worker or an application-specific index.

Zig accepts borrowed label bytes. Malformed bytes interrupt a match. A valid substring on either side can still match. The editor rejects malformed query input, and the native embedded picker rejects malformed labels at creation.

## Verify or regenerate the data

Run `zig test src/picker.zig` to exercise filtering, selection and all 1,512 simple case mappings in both directions. Normal builds and tests require no downloads.

The table in [casefold.zig](../src/casefold.zig) uses the common and simple entries (statuses C and S) of [Unicode CaseFolding.txt 17.0.0](https://www.unicode.org/Public/17.0.0/ucd/CaseFolding.txt), covered by the [Unicode license](../NOTICE). To verify it, save that file unchanged and run the following from the repository root.

```sh
python3 tools/generate_casefold.py /path/to/CaseFolding.txt --check
```

Omit `--check` to regenerate the table in place. The generator verifies the source SHA-256 and checks that expanding the compressed ranges reproduces all 1,481 common and 31 simple mappings exactly. It also verifies the ASCII shortcut, including the two non-ASCII characters that fold into ASCII.
