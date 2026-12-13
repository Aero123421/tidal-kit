# Large datasets in Zig

Use [DataGrid](DATA-GRID.md) for cell navigation, rectangular selections, frozen columns or a custom renderer. [Sheet](SHEET.md) shows how to fetch a window from a CSV file. For searchable ANSI logs with worker threads, see [Logs](LOGS.md).

Use `ui.data.Table` when records live in your application, `ui.data.Tree` for a fixed hierarchy with changing expansion, and `ui.data.LogView` for bounded streaming history. All three accept a clipped `ui.Canvas` and a `ui.widgets.Theme`. Keep the view state between frames. Drawing and handling input use no heap allocations inside these views.

## A complete table, tree and log

Save the following as `data-demo.zig` at the repository root and run it with Zig 0.14.1.

```sh
zig run --dep tidal -Mroot=data-demo.zig -Mtidal=src/root.zig
```

This headless example feeds the same input events a terminal would produce. It sorts by queue length, expands a branch, then pauses a log on a search hit. Each table row is fetched once and cells are consumed left to right.

```zig
const std = @import("std");
const ui = @import("tidal");
const Table = ui.data.Table;
const Job = struct { name: []const u8, queued: u32 };

fn paint(jobs: []const Job, row: *Table.Row, i: usize) void {
    const job = jobs[i];
    row.write(job.name);
    var buf: [10]u8 = undefined;
    row.write(std.fmt.bufPrint(&buf, "{d}", .{job.queued}) catch unreachable);
}

fn before(order: Table.Sort, a: Job, b: Job) bool {
    const cmp = if (order.column == 0)
        std.mem.order(u8, a.name, b.name)
    else
        std.math.order(a.queued, b.queued);
    return if (order.descending) cmp == .gt else cmp == .lt;
}

fn label(names: []const []const u8, id: usize) []const u8 {
    return names[id];
}

pub fn main() !void {
    const a = std.heap.page_allocator;
    var grid = try ui.Grid.init(a, 40, 10);
    defer grid.deinit();
    const c = grid.canvas();
    const top = c.view(.{ .w = 40, .h = 4 });
    const middle = c.view(.{ .w = 40, .y = 4, .h = 3 });
    const bottom = c.view(.{ .w = 40, .y = 7, .h = 3 });

    var jobs = [_]Job{
        .{ .name = "ingest", .queued = 97 },
        .{ .name = "cache", .queued = 4 },
    };
    var table = Table{ .columns = &.{
        .{ .title = "Service" },
        .{ .title = "Queued", .width = 10, .alignment = .right },
    } };
    const rect = ui.data.area(top);
    _ = table.handle(.{ .key = .{ .code = .right } }, rect, jobs.len);
    const sort_key = ui.input.Event{ .key = .{ .code = .char, .cp = 's' } };
    switch (table.handle(sort_key, rect, jobs.len)) {
        .sort => |order| {
            std.mem.sort(Job, &jobs, order, before);
            table.sort = order;
            table.selection = .{};
        },
        .activate => |i| std.debug.print("open {s}\n", .{jobs[i].name}),
        .changed, .ignored => {},
    }
    _ = table.draw(top, jobs.len, .{}, &jobs, paint);

    const names = [_][]const u8{ "Services", "ingest", "cache" };
    var tree = try ui.data.Tree.init(a, &.{
        .{ .depth = 0 }, .{ .depth = 1 }, .{ .depth = 1 },
    });
    defer tree.deinit();
    _ = tree.handle(.{ .key = .{ .code = .right } }, ui.data.area(middle));
    _ = tree.draw(middle, .{}, &names, label);

    var tail = try ui.data.LogView.init(a, 1024, 256);
    defer tail.deinit();
    tail.append("ingest ready");
    tail.append("WARN cache delayed");
    _ = tail.find("warn", .next, bottom.h);
    _ = tail.draw(bottom, .{});
    std.debug.print("first={s} nodes={d} following={}\n", .{
        jobs[0].name, tree.count(), tail.following(),
    });
}
```

Expected output is `first=cache nodes=3 following=false`. For a live app, draw each frame and send events to the focused view. Use the latest screen coordinates from `ui.data.area(canvas)` or pass `routed.event` and `routed.bounds` from `ui.scene.Routed`. Mouse events retain absolute terminal coordinates. Refresh the geometry and data snapshot together when resizing or swapping sources.

## Controls

| Input | Table | Tree | LogView |
| --- | --- | --- | --- |
| Up, Down, Page Up, Page Down, Home, End | Move cursor | Move cursor | Scroll, End follows the tail |
| Wheel | Move three rows | Move three rows | Scroll three rows |
| Left, Right | Choose header | Close or select parent, open or select first child | Pan when `pan_keys` is enabled |
| Enter | Return display index | Return original node ID | Unhandled |
| Left press | Select row or request header sort | Select row, disclosure arrow toggles | Unhandled |
| Space | Unhandled | Toggle branch | Pause or follow |
| `s` | Request sort on chosen header | Unhandled | Unhandled |

Modified keys, pointer releases, paste bytes and out-of-bounds clicks are ignored. Scrollbars are indicators. Table and tree return `.ignored` for unhandled input. `.changed` denotes a consumed interaction, including motion at an edge. LogView returns a boolean.

Row clicks use the last painted viewport. If End, a left press and Enter
arrive before another draw, the table or tree activates the row that was
visible under the pointer. A change to the bounds, record count, applied
sort or tree expansion invalidates the old hit regions. A left press in a
stale region leaves the selection alone and blocks Enter until the next
draw. Schedule a draw after each such change. Keyboard-only navigation
and activation work before the first draw.

## Data ownership and work per frame

**Table.** Keep the column slice and titles alive. Set `width` in cells or leave it zero to share free space. A single cell separates columns. Narrow layouts clip on the right. `row.write` aligns and ellipsizes at glyph boundaries. For a custom cell, `if (row.next()) |cell|` gives a clipped Canvas for `cell.print`, `ui.richtext.spans` or another painter. Finish with the row before returning. Never retain it.

`table.range(count, canvas.h)` fits the selection and returns a half-open vertical range for prefetch. Avoid blocking in paint callbacks. For a 31-line viewport with a header, a draw calls the painter at most 30 times regardless of the dataset size. Empty layouts fetch nothing. Applying a sort is a host decision. Only update `table.sort` once the reordered rows are available. The selection is positional, so restore it by stable record ID or reset it after sorting or filtering.
Call `table.invalidate()` when replacing records, reordering rows without
changing the sort or count, or changing column layout. The table cannot
detect those changes to caller-owned data. Redraw before accepting clicks.

**Tree.** Supply preorder depths beginning at zero. A step down into children may increase depth by one. Multiple roots are valid. `init` copies topology, so the input items may be released immediately. Rebuild the tree to change its structure. Maintain labels separately and return borrowed bytes valid until the next callback. `selected()`, `reveal(id)` and `setExpanded(id, open)` use the original indices even as rows move. `nodeAt(row)` and `rowOf(id)` translate between visible rows and IDs. A hidden node has no visible row.

The index uses O(n) storage. Construction takes O(n + b log n) for b initially closed branches. A toggle or row lookup costs O(log n), independent of the number of descendants. Drawing h rows performs O(h log n) index work and requests at most h labels. Revealing an arbitrary node visits its ancestors. Call `deinit` once on the owning tree.

**LogView.** Initialize once with a record count and maximum bytes per record. Storage is the product of those limits plus per-slot metadata. Append complete lines through `tail.append` and reset with `tail.clear`. If a decoder has already shortened a line, use `tail.appendRecord(line.text(), line.truncated)` to retain that information without inserting an ellipsis into the searchable text. `tail.log.dropped` counts evictions. Overlong lines stop at a glyph boundary. Pausing freezes scrolling while ingestion continues, so old records may still be evicted. Resume with `tail.follow()`.

`find(query, .next, rows)` or `.previous` scans up to one ring of retained bytes, wraps and highlights a matching row. It folds ASCII case and otherwise matches exact bytes. It borrows the query only for the call. Set `tail.match = null` to restart from the visible edge when changing queries. A hit pauses follow mode. Drawing brings the first matching substring on that line into view, adjusting for resizes. Vertical scrolling clears the highlight. Search indices shift as records expire. Treat `tail.log` as read-only so the hit can track rollover. Call `deinit` once on the owner.

Set `tail.pan_keys = true` to enable Left, Right and `0` in `handle`. A horizontal move pauses follow mode and keeps the highlighted row. Press `0` to return to the first column. Read `tail.offset` after drawing to show the number of hidden display columns. Following the tail resets this offset. The view shares one offset across all visible lines and clamps it to the longest visible line. While panned, it measures the visible records, each bounded by the configured byte limit. A wide glyph cut by the left edge leaves one blank cell. An ellipsis marks clipped text on the right when space permits.

## Verify virtualization

```sh
zig build bench-data -Doptimize=ReleaseSafe
zig test src/data.zig
```

[The benchmark](../bench/data.zig) allocates 100,000 jobs and runs 1,000 frames per view at 100 × 31 cells. It checks the index sequence and fetch count each frame, failing on extra, missing or out-of-order reads. The table must fetch 30,000 records total. The tree must fetch 31,000 labels while closing and reopening its entire root on each frame. Timings include navigation, verification and Canvas drawing. Tree construction and [patch search](DIFF.md#jump-to-a-row-or-search-source-text) are reported separately. Terminal diffing, output and I/O are excluded.
