# Keep your place in a long document

[日本語](DOCUMENT.ja.md) · [Guide index](README.md) · [Source](../src/document.zig)

A help viewer needs to answer two questions quickly. Which lines fit on this page? What did the reader click? `Document` indexes immutable UTF-8 once at the pane width. Repaint the visible rows, map a click back to a source range and keep links active when the text wraps.

Try the [interactive manual](MANUAL.md) with `node tools/help.mjs`. Follow a link, resize and return with ←. The [navigation code](../tools/manual/reader.mjs) keeps the reading position and checks clicks against the last painted document.

## Choose a line break

For mixed East Asian and Latin text, try `.prose` in Zig or `"prose"` in JS, TypeScript or Python. The other spellings are `Wrap::Prose` in Rust, `tidal.WrapProse` in Go and `TIDAL_WRAP_PROSE` in C. Use the same mode to measure, draw and reflow.

| Input | Columns | Word or glyph | Prose |
| --- | --- | --- | --- |
| `海辺。明日` | 4 | `海辺` / `。明` / `日` | `海` / `辺。` / `明日` |
| `海「空」へ` | 6 | `海「空` / `」へ` | `海` / `「空」` / `へ` |

Prose mode retains the ASCII space policy of word wrapping. It adds breaks around ideographs, kana and Hangul and avoids separating common punctuation, small kana and opening brackets from their neighbors. [The pair rules](../src/prose.zig) are a limited set designed for terminal cells. There is no dictionary or full Unicode line-breaking algorithm. If a whole group cannot fit, the next row still advances by at least one glyph. [Editors](TEXTAREA.md#grow-a-draft-as-you-type) keep all source spaces and reserve space for the caret.

## Browse the C API offline

The [reference browser](../examples/reference.mjs) reads the two C headers under `include/`. Node.js 20 or later and the Wasm file in this checkout are sufficient. No package installation or network access is required.

```sh
node examples/reference.mjs
node examples/reference.mjs --print tidal_document_find
node examples/reference.mjs --snapshot 37 10 tidal_document_find
```

![A list of functions beside the declaration and notes for tidal_document_find in a 96 column terminal](reference.png)

Type `/trace`, press ↓, then Enter to leave the filter. Page Down reads ahead without changing the selection. Click an underlined function to jump to it. Enter prints the selected declaration and exits. With stdout redirected, interaction uses stdin and stderr. Press `q` outside the filter to leave the pipe empty. At narrow widths the name moves to the header and the body gets both panes' space.

## Keep the source, view and selection separate

1. **Index once.** Supply a valid UTF-8 string up to 1 MiB. Word wrapping uses ASCII spaces as break opportunities. Glyph wrapping preserves them. CR, LF and CRLF terminate lines. A trailing separator adds no empty row. A width of zero hides the rows. The maximum width is 8,192 cells.
2. **Paint a page.** Clear the destination, then draw from the zero-based first row into a clipped area. Drawing touches only the text. A narrower destination clips the existing layout. Use `reflow` when you want new line breaks.
3. **Restore a scroll position.** Save `row(first).start` when the reader scrolls. After resizing, locate that byte and clamp its row to the final page. Keep the original byte until the next scroll. Saving the new row start on each resize makes the page drift. Empty or hidden documents have no position.
4. **Make a link.** Attach an integer tag to a style span. Pass `x - pane.x` and `first + y - pane.y` to `hit` after checking the visible bounds. Blank margins miss. Both halves of a wide glyph yield the same range. Invalidate old hits when filtering or changing the page.
5. **Style a match.** Pass a temporary highlight when drawing. It overrides the glyph style and leaves its action tag intact. Up to 65,536 nonempty, sorted, disjoint spans are copied. If two spans touch one display glyph, the first wins.

### Test the right half of a wide character

Save as `link.zig` in the checkout and run `zig test --dep tidal -Mroot=link.zig -Mtidal=src/root.zig` with Zig 0.14.1.

```zig
const std = @import("std");
const ui = @import("tidal");

test "the same link after reflow" {
    const source = "Open\n海辺.md\nRead later";
    var doc = try ui.Document.initBorrowed(std.testing.allocator, source, 10, .word);
    defer doc.deinit();
    var matches = try doc.matches("海辺.MD", 0);
    const link = matches.next().?;
    try doc.setSpans(&.{.{
        .start = link.start,
        .end = link.end,
        .style = .{ .fg = 0xffc375, .attrs = .{ .underline = true } },
        .tag = 42,
    }});

    _ = try doc.reflow(4, .word);
    const first = (try doc.locate(link.start)).?.row;
    var grid = try ui.Grid.init(std.testing.allocator, 4, 2);
    defer grid.deinit();
    _ = try doc.draw(grid.canvas(), first, .{});

    const hit = doc.hit(1, first).?; // right half of 海
    try std.testing.expectEqual(@as(u32, 42), hit.tag);
    try std.testing.expectEqualStrings("海", source[hit.start..hit.end]);
    const sel = try doc.selection(link.end, link.start);
    try std.testing.expectEqualStrings("海辺.md", source[sel.start..sel.end]);
}
```

## Use the same offsets in each language

| Client example | Create | Search | Links | Release |
| --- | --- | --- | --- | --- |
| [Zig](../tests/document_parity/main.zig) | `Document.init` | `matches` | `setSpans` · `hit` | `deinit` |
| [C / C++](../tests/document_parity/main.c) | `tidal_document_create` | `tidal_document_find` | `tidal_document_set_spans` · `tidal_document_hit` | `tidal_document_destroy` |
| [Rust](../tests/document_parity/main.rs) | `Document::new` | `find` · `find_into` | `set_spans` · `hit` | `Drop` |
| [Go](../tests/document_parity/main.go) | `NewDocument` | `Find` · `FindInto` | `SetSpans` · `Hit` | `Close` |
| [Python](../tests/document_parity.py) | `Document` | `find` | `set_spans` · `hit` | `with` |
| [JS](../examples/reference.mjs) / [TS](../tests/document_parity/main.mts) | `ui.document` | `find` | `setSpans` · `hit` | `destroy` |

Offsets count **UTF-8 bytes**. Ranges include the start and exclude the end. Use scalar boundaries for both. A search for `e` in a decomposed `e` followed by a combining accent can match the base alone. Use `selection` to expand a nonempty range to whole [extended grapheme clusters](TEXT-WIDTH.md), including CRLF, before copying. Python and JS expose `selected_text` and `selectedText` for that conversion. A row's `end` omits dropped whitespace and line breaks. Its `next` includes them.

Search is literal, uses Unicode simple case folding and accepts up to 512 query bytes. It does not normalize the source. An empty query has no matches. Zig iterates over matches. For the bindings, request a page of up to 4,096 non-overlapping matches and resume at the last `end` until the page is short. Python defaults to 256 results. Node defaults to 4,096.

The Zig index uses eight bytes per wrapped row and retains its capacity on reflow. `initBorrowed` needs the source to remain alive and unchanged until `deinit`. Use `init` for an owned copy. Drawing, searching, selection and hit testing in the Zig core allocate no memory. Bindings can allocate result arrays or strings. Serialize access to one document. Destroy JS documents before the screen or let the owning screen release them.

For editable content, use [TextArea](TEXTAREA.md). For a live stream, see [bounded log search](LOGS.md). For a short paragraph that only needs painting, see [text width](TEXT-WIDTH.md).
