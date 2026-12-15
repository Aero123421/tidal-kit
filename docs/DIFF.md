# Review a patch in the terminal

[日本語](DIFF.ja.md) · [Pick a line as JSON](#return-a-line-to-another-program)

Use [changes](../examples/changes.zig) to inspect a proposed edit before committing it or to read a unified patch from a build or code assistant. It reads a finite snapshot through EOF. It never runs commands, follows patch paths, edits files, or applies changes.

To browse files directly in a Git repository, run [tidal-review](GIT-REVIEW.md). It reads the worktree, index or a branch comparison and loads one patch at a time.

To embed the viewer, [draw a patch](#embed-uidiff) and [read the selected source line](#attach-a-comment-to-a-source-line). The [seven-language comparison](../tests/diff_parity.py) selects both halves of a change, then searches a deleted file.

```sh
zig build changes -- --sample --split
zig build changes -- --sample --split --snapshot
zig build apps
git diff --no-color | zig-out/bin/changes --split
git diff --no-color | zig-out/bin/changes --split --svg > review.svg
git diff --cached --no-color | zig-out/bin/changes
zig-out/bin/changes --once < proposed.patch
```

The interactive pipe reads keys from the foreground terminal on Linux and macOS, or from an attached Windows console. Use `--once` for jobs without a terminal. By default, redirected stdout or an empty patch also selects the plain summary. Use `--sample` with a terminal to try the viewer without a pipe.

```console
$ zig-out/bin/changes --sample --once
files=2 hunks=3 additions=4 deletions=2
```

Only counts go to stdout in summary mode. Invalid input returns a nonzero status and a diagnostic on stderr without source text. A successful interactive review exits without printing a summary.

## Return a line to another program

In this checkout, `--pick` reads the patch from stdin, opens the foreground terminal for interaction, and reserves stdout for one JSON line. Try the built-in patch with a consumer that just displays the record.

```sh
zig build apps -Doptimize=ReleaseSafe
zig-out/bin/changes --sample --split --pick | cat
```

At 72 columns or more press `j` twice to reach the removed line. Press `t` to select its replacement. Once the heading says **New 4**, press Enter. The terminal returns to normal before the record appears.

```json
{"path":"b/src/prompt.zig","kind":"added","oldLine":null,"newLine":4,"text":"const prompt = \"Open a project\";"}
```

For a staged edit, run `git diff --cached --no-color | zig-out/bin/changes --split --pick > line.json`. A caller should handle three outcomes.

- A record holds an `added`, `removed` or `context` line. Line numbers start at one. A missing side is `null`. The text is the whole source line without the patch marker or line ending, even when the screen shows an ellipsis. The output escapes controls and non-ASCII text. Parse it as JSON.
- Empty stdout with status zero means no choice. This includes canceling with `q`, Escape or Ctrl+C, an empty patch and hunks with no source lines.
- Invalid input or an unavailable foreground terminal for a nonempty selection produces a nonzero status. Check the status before reading the record.

Enter works on a displayed source line in a focused terminal of at least 32 × 6. It does nothing on a hunk heading or a missing-newline note. After moving, wait for the heading to update. See the [selection code](../examples/changes_pick.zig) and the [terminal tests](../tests/changes.py).

Treat `path` as a patch label. It can be `(patch)`, a Git-quoted name or a path that does not exist locally. Resolve it against your own list of files. Both the label and text can contain controls after JSON decoding.

## Compare before and after

![Side-by-side review of a prompt change, followed by the same edit in a second file](changes.svg)

At 72 columns or wider, press **s** to switch between unified lines and two panes. The split view
aligns each run of removed lines with the following additions in order.
An unmatched line leaves a gap. Context appears on both sides. Each hunk
shows its range on the left. In a single file the path stays in the title and the function can use the right pane. In a multi-file patch the right pane shows the path.
The `>` marker stays beside the selected range. Missing-newline notes span
both panes.

Below 72 columns the view returns to unified lines. Widen it to restore the
split. The selected source line survives both transitions. Long paths keep the filename and as much of its parent directory as fits. A middle ellipsis preserves the extension when possible.
The bottom bar shows only complete shortcuts. In this checkout, open the sample at 36 columns and press **→** to see the end of `Open a project`. Click **0 Reset** to return to the start of the line. **n** moves to the next hunk. Widen the window to 72 columns to compare it side by side. Click **s Unified** to return to a single pane or **q Quit** to exit. Drag away before releasing to cancel a click. Paired keys such as **n/p** are keyboard reminders.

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
| s | Switch between split and unified views at 72 columns or wider |
| t | Select the other side of a paired replacement in this checkout |
| ↓ / j, ↑ / k | Move one row |
| Page Down, Page Up | Move one visible page |
| ←, → | Pan the visible source left or right by up to eight columns |
| 0 | Return to the first source column |
| n, p | Jump to the next or previous hunk |
| Home / g, End / G | Jump to the first or last row |
| Enter | Return the displayed source line in `--pick` mode |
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
    var view = try patch.splitView();
    view.draw(canvas, ui.diff.Theme.dusk);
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

On light paper use `ui.diff.Theme.fromBase(ui.widgets.Theme.highContrastLight)`. The constructor chooses inks for additions and deletions on the new surface. [Build a palette](ACCESSIBILITY.md#start-with-your-own-colors) if your app accepts user colors.

### Make changes stand out

[Changes](../examples/changes.zig) and the [Git reviewer](GIT-REVIEW.md) use `ui.diff.Theme.dusk`. For the original single-color text treatment, call `view.draw(canvas, .{})`. A custom theme can enable each feature separately.

| Option | Behavior |
| --- | --- |
| `.code = .{}` | [Line-local syntax colors](../src/code_tokens.zig) based on filename extensions. Customize `ui.diff.CodeColors` to match your palette. |
| `.inline_changes = true` | Emphasize changed spans within a paired replacement. Initialize with `try patch.splitView()` even when you want `view.layout = .unified`. |
| `.overview = true` | Show a clickable strip of hunk counts when at least two groups fit. Each pair has deletions on the left and additions on the right. |
| `.compact = true` | Keep one line number in unified views under 60 columns. When code has 56 columns or less, an overflowing hunk can fold four or more leading spaces shared by its nonempty lines. The `┊` guide marks the fold. |

The [inline comparison](../src/diff_spans.zig) aligns short runs of words, punctuation and wide glyphs. It marks changed whitespace with `·` for spaces and `→` for tabs when the changed span consists only of whitespace. Normal spaces stay blank. Oversized or unrelated pairs keep the line tint. The limits per side are 1,024 bytes, 96 tokens and 16 changed spans. The syntax pass treats unknown extensions and lines over 4,096 bytes as plain text. Each line starts fresh, so multiline strings and comments can look different from a full parser.

On a mouse press call `view.selectAt(mouse.x, mouse.y)` after drawing and request a redraw on `true`. Coordinates are absolute, including inside a clipped pane. A click uses the rows on screen, including after a search but before the next redraw. In a split pair the left side selects the deletion and the right selects the addition. Press **t** to switch sides on the current replacement without changing the horizontal scroll. The `>` marker follows the selected source row. Moving vertically keeps that side, even across lines with just one possible selection. The divider and empty half of an unpaired change do nothing. An actual blank source line is still selectable. If you hide the view without drawing it, call `view.invalidatePointer()` to discard its click targets.

The overview combines adjacent hunks into at most 16 groups and uses a square-root scale. Clicking a group jumps to its first hunk. Use **n** or **p** for individual hunks. **Changes** also accepts mouse wheel scrolling.

The [Rust](../bindings/rust/README.md) and [Go](../bindings/go/README.md) bindings expose the same drawing and selection through `draw_dusk` / `select_at` and `DrawDusk` / `SelectAt`. See the [standalone consumers](../tests/review_widgets) and [shared screen checks](../tests/review_parity.py).

### Attach a comment to a source line

Suppose a replacement shows old line 42 and new line 51 side by side. A click on the left should attach a comment to the original line. A click on the right should attach it to the revision. Both have the same screen coordinates on the y axis. Use the selected **unified row**, then choose the source line for that side.

The table describes this checkout. The published v2.0.0 SDK predates the new row accessors and the JS viewer. Use matching headers, bindings and native or Wasm binaries.

| Host | Read the selection | Inspect the row |
| --- | --- | --- |
| [Zig](../tests/diff_parity/main.zig) | `view.selectedRow()` | `patch.rows[i]` and `patch.hunks[row.hunk].path` |
| [C](../tests/diff_parity/main.c) | `tidal_diff_get_info(diff, &info)` | `tidal_diff_get_row(diff, info.selected, &row)` |
| [Rust](../bindings/rust/README.md#attach-a-comment-to-a-diff-row) | `view.info()?.selected` | `view.row(i)` |
| [Go](../bindings/go/README.md#attach-a-comment-to-a-diff-row) | `view.Info()` | `view.Row(info.Selected)` after checking `info.HasSelection` |
| [Python](../bindings/python/README.md#attach-a-comment-to-a-patch-row) | `view.info.selected` | `view.row(i)` |
| [JS and TS](../bindings/js/README.md#attach-a-comment-to-a-diff-row) | `view.info.selected` | `view.selectedRow` or `view.row(i)` |

- Row and hunk indices start at zero except in C, where they start at one. Check for an empty selection before looking up a row.
- Original line numbers start at one. Deletions have only an old line, additions only a new line. Context has both. Headers and notes have neither. An absent line is zero in Zig, C and Go, and absent from the optional value in other bindings.
- The text excludes the leading source marker and line ending. Headers and notes retain their prefixes. The path label comes from `+++`, or `---` for deletions, and defaults to `(patch)`. Both fields can contain controls and NUL. Render them as text, and resolve paths through the host's own file list.
- C borrows both strings until `tidal_diff_destroy`. Use the byte lengths. Rust borrows from the view. Go, Python and JS return independent copies.

To decide whether to offer a side switch, ask for the opposite row with Zig `pairedRow()`, C `tidal_diff_paired_row`, Rust `paired_index()`, Go `PairedIndex()`, Python `paired_index` or JS `pairedIndex`. The result is an index into the same unified rows, or an absent value outside a split replacement. Check the result explicitly. It can change after a resize.

### Jump to a row or search source text

Use `view.selectRow(index)` to reveal an index in `patch.rows`. For example, a
file picker can jump to `patch.hunks[h].row`. A valid index returns true,
clears the search mark and resets horizontal scrolling. An invalid index
leaves the view unchanged. In split mode either side of a replacement can
be selected, even when both sides share one display row.

The host supplies the query and decides which keys run a search. This helper
shows the next line containing `return` and gives the host its source index.

```zig
fn nextReturn(view: *ui.diff.View, canvas: ui.Canvas) ?usize {
    const found = view.find("return", false);
    view.draw(canvas, .{});
    return if (found) view.selectedRow() else null;
}
```

Pass `true` to search backwards. Each call starts beyond the selected source
row and wraps once in patch order, checking the starting row last. Both
directions use the first literal occurrence on each matching line. Search
includes context, removals and additions. It skips file paths, hunk headings,
change signs and missing-newline notes. Unicode simple case folding matches
`É` with `é`. It does not normalize accents or expand `ß` into `ss`.

The view keeps the hit visible through resizes, uses reverse video for the matched glyphs
and marks the matching side of a split replacement. Moving or panning clears
the mark. A miss, including an empty or malformed UTF-8 query, returns false
and clears the mark without moving. Call `view.clearMatch()` to dismiss it
explicitly. Redraw after either outcome.

To measure search alone, run `zig build bench-data -Doptimize=ReleaseSafe`.
The [last measurement](../bench/data.zig) reports the median of five misses
on one 2 MiB line of `Π`. The query repeats `π` 249 times followed by `x`, so
many prefixes match. The timer excludes Git, parsing and rendering.
The reviewer accepts queries up to 512 UTF-8 bytes. Longer queries in the
library use the general matcher and can take longer on repetitive input.

For search without moving the view, call `patch.find(query, after, backwards)`.
Pass a source index for `after`, or `null` to start from the first or last row.
The result and `view.match` both use `?ui.diff.Match`, with zero-based `row` and `byte` within
`patch.rows[row].text`, plus the display columns `[start, end)` including
complete glyphs and expanded tabs. Neither search call retains the query.

### Resource limits

Search uses fixed scratch space and scans the patch at most once per call.
Queries up to 512 UTF-8 bytes take linear time even when a line contains
many nearly identical matches. Longer queries are accepted, but repeated
prefixes can make them slower. For interactive search, limit the query to
512 bytes.

Parsing validates UTF-8, indexes rows and hunks, and measures source lines once. Printable ASCII lines use direct byte offsets. For other source lines, the index stores a byte position and display column every 128 source columns. This costs at most one checkpoint per 32 source bytes even for all-tab input. Storage depends on actual text, independent of declared hunk counts. The default `ui.diff.Limits` cap input at 8 MiB, 100,000 rows including hunk headers and notes, and 10,000 hunks. The example reads at most one extra byte to detect overflow. Limit errors reject the snapshot without showing partial totals. Navigation uses indexed offsets. Drawing allocates nothing and visits only visible rows. Locating a horizontal offset scans at most one extra 128-column block per visible line before the viewport. The optional code and inline passes use the separate bounds above.

## Input and counting rules

- Use uncolored UTF-8 unified text hunks with LF or CRLF. Standard `---` and `+++` headers, Git preambles, omitted counts, empty ranges and missing-final-newline notes are supported. Hunk-only input shares the label `(patch)`.
- File counts represent sections with text hunks. The viewer shows the new path, or the old path for deletions. Git quoting stays literal. Metadata-only changes such as mode changes, pure renames and binary payloads do not contribute to the totals.
- Empty input yields zero counts. Nonempty input without text hunks returns `NoTextHunks`. Combined merge hunks, invalid UTF-8, overflowing unsigned 32-bit ranges and truncated hunks are errors.
- This is a text review aid. It skips surrounding metadata and does not verify patch applicability or compare against a working tree.

Run the widget tests with `zig test src/diff.zig`. The example test runs with `zig build test-apps`.
