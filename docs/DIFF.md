# Review a patch in the terminal

Use [changes](../examples/changes.zig) to inspect a proposed edit before committing it or to read a unified patch from a build or code assistant. It reads a finite snapshot through EOF. It never runs commands, follows patch paths, edits files, or applies changes.

For an embedded viewer, see the [Rust](../bindings/rust/README.md#add-commands-to-a-patch-review-screen) and [Go](../bindings/go/README.md#choose-a-command-and-review-a-patch) bindings. Compare the [same patch in Zig, Rust and Go](../tests/review_widgets) to see how the selected source line survives a narrow layout.

```sh
zig build changes -- --sample --split
zig build changes -- --sample --split --snapshot
zig build apps
git diff --no-color | zig-out/bin/changes --split
git diff --no-color | zig-out/bin/changes --split --svg > review.svg
git diff --cached --no-color | zig-out/bin/changes
zig-out/bin/changes --once < proposed.patch
```

On Linux and macOS the interactive pipe uses the foreground controlling terminal for display and keys. Use `--once` for jobs without a foreground terminal. Redirected stdout, empty input, and pipes on other platforms also select the plain summary. Use `--sample` with a terminal to try the viewer without a pipe.

```console
$ zig-out/bin/changes --sample --once
files=2 hunks=3 additions=4 deletions=2
```

Only counts go to stdout in summary mode. Invalid input returns a nonzero status and a diagnostic on stderr without source text. A successful interactive review exits without printing a summary.

## Compare before and after

![Side-by-side review of a prompt change, followed by the same edit in a second file](changes.svg)

Press **s** to switch between unified lines and two panes. The split view
aligns each run of removed lines with the following additions in order.
An unmatched line leaves a gap. Context appears on both sides. Each hunk
shows its range and function on the left and the file path on the right.
The `>` marker stays beside the selected range. Missing-newline notes span
both panes.

Below 72 columns the view returns to unified lines. Widen it to restore the
split. The selected source line survives both transitions. When a path is too
long for a hunk heading, the viewer shows the filename alone if it fits.
The bottom bar shows only complete shortcuts.

`--snapshot` prints a plain text preview. `--svg` exports the same frame as
a standalone image, including the visible patch text. Both options override
automatic summary mode and accept `--width` and `--height` (default 96 × 16).
To reproduce the image above and the [48-column view](changes-narrow.svg), run

```sh
zig build changes -- --sample --split --svg --height 13 > review.svg
zig build changes -- --sample --split --svg --width 48 --height 15 > narrow.svg
```

## Reading the pane

The heading follows the selected row's hunk and file. The left and right numbers refer to the old and new versions. On narrower screens one number remains, using the old number for deletions and the new number otherwise. At the smallest sizes only the change sign and whatever text fits remain. A `>` marks the selection where space permits. Try `NO_COLOR=1` to use these markers without color.

| Key | Action |
| --- | --- |
| s | Switch between split and unified views |
| ↓ / j, ↑ / k | Move one row |
| Page Down, Page Up | Move one visible page |
| ←, → | Pan the visible source left or right by up to eight columns |
| 0 | Return to the first source column |
| n, p | Jump to the next or previous hunk |
| Home / g, End / G | Jump to the first or last row |
| q, Escape, Ctrl+C | Leave the example |

Tabs in source advance to four-column stops. An ellipsis marks clipped source on the right when space permits. Pan with the arrow keys to read the rest. The heading shows the offset in display columns, for example `+8 cols`. A `<` beside the change sign marks hidden text to the left. Line numbers, signs, hunk headers and notes stay fixed. A wide glyph crossing the left edge leaves a blank cell so the following columns stay aligned. The offset resets when crossing into another hunk and shrinks as needed to keep the longest visible line in view.

Tidal replaces terminal controls with safe glyphs while drawing. Keep the original patch for exact bytes and for changes outside the displayed text.

## Embed `ui.diff`

```zig
const std = @import("std");
const ui = @import("tidal");

fn preview(allocator: std.mem.Allocator, bytes: []const u8, canvas: ui.Canvas) !void {
    var patch = try ui.diff.Patch.parse(allocator, bytes, .{ .max_rows = 20_000 });
    defer patch.deinit();
    var view = ui.diff.View{ .patch = &patch };
    view.draw(canvas, .{});
}
```

To support switching, initialize with `var view = try patch.splitView();`.
Set `view.layout` to `.unified` or `.split` and redraw. Read `view.split_active`
after drawing. `view.selectedRow()` returns an optional index in `patch.rows`.
The selection's display index can represent a pair in split mode. The first
`splitView` call builds a shared index of three machine words per source row.
Subsequent calls reuse it. A unified-only `View` needs no alignment index.

For an interactive model, keep the patch at a stable address and retain the view between frames. Keep the UTF-8 input alive and immutable until `patch.deinit()`. The patch owns the index and borrows the text. Its raw slices may contain control bytes. Draw them with Tidal instead of sending them directly to a terminal.

Pass input to `view.handle(event)` and request a redraw when it returns true. The host handles quitting. Call `view.draw(canvas, theme)` on resize too. Pass a clipped canvas for a smaller pane. The theme accepts a `widgets.Theme` in `.base` and separate `.added` and `.removed` colors.

Parsing validates UTF-8, indexes rows and hunks, and measures source lines once. Printable ASCII lines use direct byte offsets. For other source lines, the index stores a byte position and display column every 128 source columns. This costs at most one checkpoint per 32 source bytes even for all-tab input. Storage depends on actual text, independent of declared hunk counts. The default `ui.diff.Limits` cap input at 8 MiB, 100,000 rows including hunk headers and notes, and 10,000 hunks. The example reads at most one extra byte to detect overflow. Limit errors reject the snapshot without showing partial totals. Navigation uses indexed offsets. Drawing allocates nothing and visits only visible rows. Even after a long pan it scans at most one extra 128-column block per visible line before the viewport.

## Input and counting rules

- Use uncolored UTF-8 unified text hunks with LF or CRLF. Standard `---` and `+++` headers, Git preambles, omitted counts, empty ranges and missing-final-newline notes are supported. Hunk-only input shares the label `(patch)`.
- File counts represent sections with text hunks. The viewer shows the new path, or the old path for deletions. Git quoting stays literal. Metadata-only changes such as mode changes, pure renames and binary payloads do not contribute to the totals.
- Empty input yields zero counts. Nonempty input without text hunks returns `NoTextHunks`. Combined merge hunks, invalid UTF-8, overflowing unsigned 32-bit ranges and truncated hunks are errors.
- This is a text review aid. It skips surrounding metadata and does not verify patch applicability or compare against a working tree.

Run the widget tests with `zig test src/diff.zig`. The example test runs with `zig build test-apps`.
