# Find the first broken reference in a log

[日本語](LOGS.ja.md) · [Run the example](../examples/logs.zig) · [Stream live output](STREAMING.md)

A timetable checker reports a missing stop. Which trips still use it? Run `zig build logs`, press **Ctrl+F**, type **S19** and press **Enter**. The current error is the second of six matching lines. **N** takes you to the original row in the input. **n** walks through every affected trip.

<picture>
  <source media="(max-width: 700px)" srcset="logs-narrow.png">
  <img src="logs.png" alt="Logs with Ferry Road stop S19 highlighted on line 20. The histogram shows four errors above the axis and six warnings below.">
</picture>

Both captures show the same search running in kitty at [96 × 24](logs.png) and [57 × 16](logs-narrow.png). The file list moves above the document, then gives way to the focused pane when space gets tight. Press **Tab** to switch panes even if only one is visible.

## Use your own files

```sh
zig build apps
zig-out/bin/logs build.log test.log
zig-out/bin/logs --once build.log test.log
zig-out/bin/logs --tty build.log test.log > selected.txt
```

With either standard stream redirected, the default is one summary per file in argument order. `--tty` opens the controlling terminal so a pipe receives only the chosen summary. Files are numbered from 1. Paths and contents stay out of that stream. Esc or Ctrl+C cancels without a result. In a search or another temporary view, Esc backs out first.

```text
file=1 lines=43 error_lines=4 warn_lines=6 first_error=20
file=2 failure=FileNotFound
```

Read each record for per-file failures. The process can exit successfully even when a file could not be read. A usage or application error exits with 2. `first_error=0` means no match. Counts use case-insensitive substrings of visible text. A line with both words counts in both columns and `0 errors` is a hit. Use the build tool's exit status to decide whether a build passed.

- Read up to 64 local regular files, 4 MiB each. Use `--` before filenames that begin with a dash. **F5** reloads the selected file. Returning to a file reads it again and restores the line number when possible.
- **Enter** prints the selected file summary after restoring the terminal. **F1** shows keys. Use arrows to scroll short help panels.
- Type in the file pane to filter names. Drag across the filter to select text for replacement. **Ctrl+U** clears the filter.
- **Ctrl+F** searches the selected document from either pane. In the document, **/** edits the search. The first match on each matching line is highlighted. Search wraps. After you return to the file pane with **Tab**, **Esc** still clears the search. Press it again to quit.
- **F2** switches errors and warnings. **F3** and **Shift+F3** visit them. Click a histogram column to go to the corresponding group of lines. In the document use **e** or **w** to choose a level, **[** and **]** to jump, **←** and **→** to pan and **0** to return to column one.
- Drag the divider or press **F4** and use the arrows. Hold **Shift** for larger steps. Enter resets the split while the divider has focus.

## Export intentionally

```sh
zig-out/bin/logs --snapshot --width 57 --height 16
zig-out/bin/logs --svg --width 96 --height 24 > logs.svg
```

Exports include **filenames and visible contents** from the first view. Review them before sharing. The example ignores input styles by default. For logs from a source you trust, `--ansi` enables SGR foreground colors and emphasis on ordinary rows. Styled text can disguise content. `--mono` keeps non-color cues.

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
```

`ui.ansi.widthAtMost(line, 4, limit)` stops measuring at the requested width. `ui.ansi.Query` owns up to 512 UTF-8 bytes of search input after compilation. It uses [simple case folding](TEXT-SEARCH.md). A malformed sequence follows the renderer’s replacement policy. Unterminated control strings consume the rest of the line. SGR payloads longer than 128 bytes are ignored.

| Job | Implementation |
| --- | --- |
| Read and index | [One worker](../examples/log_source.zig) reads files and prioritizes the latest request. A search retains the exact snapshot on screen. Discarding a result releases its allocations. A blocked file read can delay shutdown. |
| Locate lines | [LineIndex](../src/line_index.zig) stores a byte offset every 64 rows. [Marks](../src/marks.zig) packs flags into blocks of 256 rows. Rank counts matches before a row. Select finds the row for a match number. |
| Search | [The search worker](../examples/log_search.zig) checks for newer requests between lines. Rows at least 512 bytes long cache their first hit. The foreground never waits for a query. |
| Draw | [The painter](../examples/log_paint.zig) uses a virtual list and aggregates each histogram bucket from two rank queries per series. An [input controller](../examples/log_view.zig) retains focus, selection and divider position. |

Run `zig build test-apps` for the headless interactions and `python3 tests/logs.py --prefix zig-out -v` after `zig build apps` for exports, pipes and POSIX terminal checks.
