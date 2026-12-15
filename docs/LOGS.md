# Find the first broken reference in a log

[日本語](LOGS.ja.md) · [Run the example](../examples/logs.zig) · [Stream live output](STREAMING.md)

A timetable checker reports a missing stop. Which input row should you check? Run `zig build logs`, press **Ctrl+F**, type **S19** and press **Enter**. Line 20 reports the missing stop. Line 21 points to `stop_times.txt:1282`. Press **N** to see row 1282 on line 19, where Ferry Road still uses S19. Press **n** to follow the matching lines forward.

**This guide covers the current checkout.** The v2.0.0 release also includes Logs. Build from source with Zig 0.14.1 for the updated layout, clickable shortcuts and searches that follow you between files.

<picture>
  <source media="(max-width: 700px)" srcset="logs-narrow.png">
  <img src="logs.png" alt="Line 20 reports missing stop S19. The next line identifies row 1282 in stop_times.txt.">
</picture>

Compare the [wide view](logs.png) and the [narrow view](logs-narrow.png). **Find 2/6** means the second of six matching lines. **Error 1 of 4** means the first error in this file. **All files** includes every input, even when you filter the list. On the chart, errors rise above the axis and warnings fall below it.

At 79 columns or more, the panes sit side by side. The default split leaves at least 60 columns for the document. Narrower screens stack the panes at 18 rows or more. On shorter screens, **Tab** switches views. At 56 × 16 you can read lines 14–26 together. At 36 × 8 press **→** three times to see the end of line 20, then **0** to return to the timestamp.

![The selected row ends after S19. The line above the list shows the missing filename stops.txt.](logs-compact.png)

Shrink to 36 × 8. When the selected match fits but the text after it runs off the right edge, the status line can show more of the message. **L20** identifies the source line. The timestamps stay aligned. Press **n** for the next hit or **Esc** to clear the search and restore the counts.

## Use your own files

```sh
zig build apps
zig-out/bin/logs build.log test.log
zig-out/bin/logs --once build.log test.log
zig-out/bin/logs --tty build.log test.log > selected.txt
```

With stdin or stdout redirected, the default is one summary per file in argument order. `--tty` opens the controlling terminal so a pipe receives only the chosen summary. Files are numbered from 1. Paths and contents stay out of that stream. Esc or Ctrl+C cancels without a result. In a search or another temporary view, Esc backs out first.

```text
file=1 lines=43 error_lines=4 warn_lines=6 first_error=20
file=2 failure=FileNotFound
```

Read each record for per-file failures. The process can exit successfully even when a file could not be read. A usage or application error exits with 2. `first_error=0` means no match. Counts use case-insensitive substrings of visible text. A line with both words counts in both columns and `0 errors` is a hit. Use the build tool's exit status to decide whether a build passed.

Logs reads up to 64 local regular files, 4 MiB each. Put `--` before names starting with a dash.

| Where | Keys | Result |
| --- | --- | --- |
| Files | Type, ↑ ↓, Ctrl+U | Filter names, move through results or clear the name filter. The open file stays selected while it matches. Typing q or ? adds it to the filter |
| Either pane | Ctrl+F, then Enter | Find text in the selected file. You can submit while it loads |
| Lines | /, n, N | Edit the search, jump to the next match or go back. Matches wrap |
| Either pane | Tab, Esc | Tab keeps the search. Esc clears it even from Files. Press Esc again to quit |
| Either pane | F2, F3, Shift+F3 | F2 switches between errors and warnings. F3 goes forward and Shift+F3 goes back |
| Lines | e, w, [, ] | Select errors or warnings. Use [ for the previous issue and ] for the next |
| Lines | ↑ ↓, Page Up, Page Down, ← →, 0 | Move by line or page, pan eight cells or return to column one |
| Divider | F4, arrows, Shift, Enter, Esc | F4 focuses a visible divider. Move with arrows, hold Shift for larger steps, press Enter to reset or Esc to finish |
| Either pane | F5 | Reload the selected file and repeat the current search |
| Either pane | Enter | Restore the terminal and print the selected summary (except in `--pick` mode) |
| Either pane | F1 | Open help. Scroll with ↑ ↓ and close with Esc |

The file filter accepts 256 UTF-8 bytes and the search accepts 512, each on one line. The first hit on each matching line is underlined, with the current hit in reverse video. Press Esc while editing to discard just the edit. Press Esc again to clear an active search. Submitting an empty term also clears it.

### Follow one message across files

Try the sample above. With **S19** active, press **Tab**, **↓**, then **Tab**. The second log reports **No matches**. Return with **Tab**, **↑**, **Tab** and the first log shows the hit again. **F5** repeats the search on a fresh read. If a file failed to open, you can retry after it becomes available.

Only the selected document is searched. Logs starts at the remembered line when possible, then wraps once. With no hits it leaves the cursor at the starting line. The file filter is separate. Even if it hides every file, **Ctrl+U** in Files restores the list and keeps the search term. The [terminal tests](../tests/logs.py) run through a file replacement, a read failure and a narrow pane.

Click a file or line to select it, or a chart column to jump to its group of lines. The wheel moves the selection under the pointer without changing keyboard focus. Drag across the filter to select text for replacement. Drag the divider to resize, or press Esc during the drag to cancel. Logs remembers separate proportions for each orientation. Press and release on the same single-action footer hint to run it.

## Open the selected log line in an editor

With this checkout, run `zig-out/bin/logs --pick build.log test.log > location.json` in a foreground terminal. Start in Lines at the first error, first warning or first line. Use **F3** to jump, or **/** to search and **n** to move between hits. **Tab** opens Files. There, **Enter** opens the selected file in Lines. In Lines, press **Enter** or click **Enter Pick** to confirm the row marked **>**.

```json
{"file":2,"path":"test.log","line":20}
```

After restoring the terminal, Logs writes one JSON object and a newline. File number (argument order) and log line number start at 1. With several files, the heading shows the original argument number, such as `#2`. Two paths ending in the same name stay distinguishable even after filtering. The path is the original UTF-8 argument, so keep the same working directory. The record contains no log text. This example passes the path as a single argument even if it contains spaces or quotes.

```sh
python3 -c '
import json, subprocess, sys

result = subprocess.run(["zig-out/bin/logs", "--pick", "--", *sys.argv[1:]],
                        stdout=subprocess.PIPE, check=True)
if result.stdout:
    row = json.loads(result.stdout)
    subprocess.run(["vim", "+" + str(row["line"]), "--", row["path"]], check=True)
' build.log test.log
```

Supply at least one path. A missing controlling terminal or invalid arguments give exit status 2. Cancel with Ctrl+C for status 0 and empty stdout. Esc backs out of a search or temporary view before quitting. A selection requires at least 24 columns and 4 rows. Wait for **Enter Pick** after moving or reloading. For no matches, clear the search with Esc. For a failed read or empty file, try **F5** or switch files. The line number refers to the displayed version. Reload if the file has changed.

## Export intentionally

```sh
zig-out/bin/logs --snapshot --width 57 --height 16
zig-out/bin/logs --svg --width 96 --height 24 > logs.svg
```

Exports start with focus on Files. The 57 × 16 example shows the list. The 96 × 24 example also shows the document. Check for **filenames and visible contents** before sharing. The example ignores input styles by default. For logs from a source you trust, `--ansi` enables SGR foreground colors and emphasis on ordinary rows. Styled text can disguise content. `--mono` keeps non-color cues.

## Build a search preview

The same scanner measures, searches and paints. Only text cells reach the renderer. Commands such as OSC clipboard and link sequences never run. A tab expands to spaces. Search spans use **display columns**, including both cells of a wide glyph. Use the same tab stop for every operation. The default is 4.

```zig
const std = @import("std");
const ui = @import("tidal");

test "find a word across a style change and highlight it in a narrow pane" {
    const text = "海\tEr\x1b[31mror\x1b[m in row 3";
    const pattern = try ui.ansi.Query.init("ERROR");
    const hit = ui.ansi.find(text, &pattern, 4).?;
    try std.testing.expectEqual(4, hit.start);
    try std.testing.expectEqual(9, hit.end);
    const exact = try ui.ansi.Query.initWithOptions("ERROR", .{ .case_sensitive = true });
    try std.testing.expect(ui.ansi.find(text, &exact, 4) == null);

    var grid = try ui.Grid.init(std.testing.allocator, 8, 1);
    defer grid.deinit();
    const c = grid.canvas();
    const mark = ui.Style{ .fg = 0x111920, .bg = 0x8de2d1 };
    _ = ui.ansi.drawLine(c, text, .{
        .scroll = hit.start,
        .colors = .plain,
        .highlight = .{ .start = hit.start, .end = hit.end, .style = mark },
        .ellipsis = true,
    });
    try std.testing.expectEqual('E', c.get(0, 0).cp);
    try std.testing.expectEqual(mark.bg, c.get(4, 0).style.bg);
    try std.testing.expectEqual('…', c.get(7, 0).cp);
}

test "reuse an index to read the end of a long line" {
    const a = std.testing.allocator;
    const text = "\x1b[33m" ++ "東京\t" ** 4096 ++ "done";
    var line = try ui.ansi.IndexedLine.init(a, text, 4);
    defer line.deinit(a);
    const last = (try line.findWithOptions("東京", .{ .backward = true })).?;
    try std.testing.expectEqual(line.columns - 12, last.start);
    try std.testing.expectEqual(line.columns - 8, last.end);

    var grid = try ui.Grid.init(a, 4, 1);
    defer grid.deinit();
    const c = grid.canvas();
    _ = line.draw(c, .{ .scroll = line.columns -| c.w, .colors = .foreground });
    try std.testing.expectEqual('d', c.get(0, 0).cp);
    try std.testing.expectEqual('e', c.get(3, 0).cp);
}
```

For a repeated field, use `.backward = true` to get its last occurrence. In `ababa ABA`, the last match for `aba` is `[6, 9)`. Add `.case_sensitive = true` and the result is `[2, 5)`, overlapping the first match. Finding the last match scans the whole visible line, so keep the result while panning.

To pan over the same long line repeatedly, build an `IndexedLine` once. Keep the bytes alive and unchanged until `deinit`. It records at most one position and SGR state per 4 KiB. You can change the base style, color policy or highlight on each draw. If you change the tab stop, drawing starts at the beginning and `columns` still describes the original tab stop. Logs prepares these indexes on its worker for lines of 8 KiB or more. Run `zig build bench-data -Doptimize=ReleaseSafe` to compare construction time and repeated pans against a direct draw.

`ui.ansi.widthAtMost(line, 4, limit)` stops measuring at the requested width. `ui.ansi.Query` owns up to 512 UTF-8 bytes of search input after compilation. It uses [simple case folding](TEXT-SEARCH.md). A malformed sequence follows the renderer’s replacement policy. Unterminated control strings consume the rest of the line. SGR payloads longer than 128 bytes are ignored.

In a native binding or in Wasm, the prepared row owns a copy of the first line. Rebuild it when the text changes. The row can be up to 1 MiB and the query up to 512 UTF-8 bytes. `find` returns a half-open range of **terminal columns**. Use those columns directly for the highlight. Slicing UTF-8 at the same numbers would give the wrong text after a tab, a color change or a wide character.

See the runnable examples for [C](C.md#find-and-reveal-a-match-in-an-ansi-log), [Rust](../bindings/rust/README.md#pan-to-a-match-in-a-long-log-line), [Go](../bindings/go/README.md#pan-to-a-match-in-a-long-log-line), [Python](../bindings/python/README.md#scroll-and-search-a-long-log-line), [JS and TS](../bindings/js/README.md#pan-and-search-a-long-log-line) and [Zig 0.17.1](../bindings/zig17/README.md#search-and-pan-a-styled-log-line). The [comparison test](../tests/ansi_parity.py) checks a match across two color changes and the color of a cell 12 KiB into the line.

| Job | Implementation |
| --- | --- |
| Read and index | [One worker](../examples/log_source.zig) reads files and prioritizes the latest request. A search retains the exact snapshot on screen. Discarding a result releases its allocations. A blocked file read can delay shutdown. |
| Locate lines | [LineIndex](../src/line_index.zig) stores a byte offset every 64 rows. [Marks](../src/marks.zig) packs flags into blocks of 256 rows. Rank counts matches before a row. Select finds the row for a match number. |
| Search | [The search worker](../examples/log_search.zig) checks for newer requests between lines. Rows at least 512 bytes long cache their first hit. The foreground never waits for a query. |
| Draw | [The painter](../examples/log_paint.zig) uses a virtual list and aggregates each histogram bucket from two rank queries per series. An [input controller](../examples/log_view.zig) retains focus, selection and divider position. |

Run `zig build test-apps` for the headless interactions and `python3 tests/logs.py --prefix zig-out -v` after `zig build apps` for exports, pipes and POSIX terminal checks.
