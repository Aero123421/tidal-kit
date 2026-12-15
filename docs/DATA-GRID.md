# Select a range in a large table

[日本語](DATA-GRID.ja.md) · [Run Sheet](SHEET.md) · [Zig source](../src/data_grid.zig) · [C header](../include/tidal.h)

A `DataGrid` holds a cursor, selection, column widths and a viewport. The records live in your application. Use it for a query result, a spreadsheet or a feature matrix. For a row picker with flexible column widths, see [`ui.data.Table`](DATA.md).

![Sheet showing a selection of four cells and the corresponding statistics](sheet-cells.png)

## Fetch only the visible cells

Here the last three records fit below a header. A four-row screen needs six values from a million-row source. The same buffer can serve every ID. A null row requests a heading. Save as `grid.zig` and run `zig test --dep tidal -Mroot=grid.zig -Mtidal=src/root.zig` in a checkout with Zig 0.14.1.

```zig
const std = @import("std");
const ui = @import("tidal");

const Labels = struct {
    calls: usize = 0,
    buf: [24]u8 = undefined,

    fn get(self: *@This(), row: ?usize, column: usize) []const u8 {
        const i = row orelse return if (column == 0) "ID" else "Region";
        self.calls += 1;
        if (column == 1) return if (i % 2 == 0) "北" else "南";
        return std.fmt.bufPrint(&self.buf, "{d}", .{i + 1}) catch unreachable;
    }
};

test "scroll to the last record" {
    var grid = try ui.DataGrid.init(1_000_000, &.{ 8, 12 }, 1);
    var screen = try ui.Grid.init(std.testing.allocator, 24, 4);
    defer screen.deinit();
    var labels = Labels{};

    _ = grid.handle(.{ .key = .{ .code = .end } });
    const frame = grid.draw(screen.canvas(), .{}, &labels, Labels.get);
    try std.testing.expectEqual(999_997, frame.first);
    try std.testing.expectEqual(6, labels.calls);
    try std.testing.expect(frame.cell(999_999, 1) != null);
    try std.testing.expectEqual(999_999, grid.selected().?.row);
    try std.testing.expectEqual(frame.cell(999_999, 0), grid.cursorBounds());
    _ = grid.handle(.{ .key = .{ .code = .home } });
    try std.testing.expect(grid.cursorBounds() == null);
}
```

Use the same controller on every draw. Keep slow I/O outside the label callback. Use the displayed range to prefetch pages on a [worker](WORKERS.md), paint a placeholder for a missing record and request a redraw when the page arrives. A controller allocates no records and does no I/O.

## Choose a binding

| Language | Entry point | Executable example |
| --- | --- | --- |
| Zig | `ui.DataGrid.init`, `draw` or `begin` and `commit` | [Sheet painter](../examples/sheet_paint.zig) |
| C11 | `tidal_grid_create`, `tidal_grid_begin` and `tidal_grid_paint` | [Packed labels and events](../tests/grid/main.c) |
| Rust | `DataGrid::new`, `draw` or `with_layout` | [Select a record](../bindings/rust/README.md#navigate-a-data-grid) |
| Go | `NewDataGrid`, `Draw` or `WithLayout` | [Select a job](../bindings/go/README.md#select-cells-in-a-data-grid) |
| Python | `DataGrid`, `draw` or `with grid.layout(...)` | [Browse records](../bindings/python/README.md#draw-and-select-cells-in-a-large-table) |
| JavaScript and TypeScript | `ui.dataGrid`, `draw` or `withLayout` | [Order counts](../bindings/js/README.md#browse-and-sort-a-table) |

The host bindings pack headings and values into one paint call. The [parity suite](../tests/grid_parity.py) uses the same explicit palette and alignment in all seven languages. It compares label requests, text and ANSI output, including the last row in a 4,294,967,295-row grid.

## Route events

Pass keys to the focused grid. Send pointer events inside its area and keep forwarding an active drag until release, even outside the area. Deliver focus loss and paste boundaries so the controller can roll back interrupted gestures.

| Input | Effect |
| --- | --- |
| Arrows, Page Up / Down | Move one cell or one viewport |
| Home / End | First / last row in the current column |
| Ctrl + Left / Right | First / last column |
| Ctrl + Home / End | Top left / bottom right |
| Shift + navigation, Shift + click, drag | Extend a rectangular selection from the anchor |
| Vertical / horizontal wheel | Move three rows / one column |
| Drag the scroll thumb, click its track | Scroll, or move a page |
| **s** or click a heading | Request a sort |
| Alt + Left / Right or drag a header divider | Resize a column |
| Esc | Cancel a drag or collapse a range |
| Enter | Activate the current cell if a row exists |

An ignored event belongs to the surrounding app. A handled event can mean the cursor is already at an edge. Redraw on change, sort and resize. A resize previews the width while dragging and reports the final width on release. Activation carries the active cell. Read the selection to export a rectangle.

## Preserve record identity

The selection uses zero-based half-open row and column ranges. Unsorted data has no sort marker. **The host sorts the records.** Save the active record's stable ID, apply the requested order, call `setRows` even when only the order changed, publish the marker with `setSort`, then select the ID's new position. Sheet [keeps a permutation](../examples/sheet_order.zig) and [rejects late results](../examples/sheet_view.zig). For remote work, keep the previous order visible until the new page is ready.

## Paint each cell your own way

1. Start a layout with the clipped, absolute screen rectangle. In Zig use `grid.begin(ui.data.area(canvas))`. The visible rows are `frame.first..frame.end`. Each visible column has its own absolute `x`, width and optional separator. A frozen prefix can be followed by nonconsecutive columns.
2. Look up a cell with `frame.cell(row, column)`. Subtract the canvas origin when drawing into a nested Zig view. Its coordinates are local. A null row requests the header. At height one, data takes priority.
3. Call `grid.commit(frame.ticket)` only after a successful custom paint. Grid mutation or another begin expires the ticket. The spans borrow the controller until the next begin. In C, `tidal_grid_paint` commits on success. Use `tidal_grid_commit` for your own renderer.

Widths are **terminal cells**, excluding separators. Supply 1–256 columns of 1–8,192 cells each and up to 4,294,967,295 rows. The grid relaxes frozen columns when needed to keep the active cell visible. Empty data still supports heading navigation. Packed visible labels across a foreign call have a shared 16 MiB limit. Choose explicit colors and alignment when matching screens across languages.

## Open a menu at the active cell

In builds from this checkout after v2.0.0, `grid.cursorBounds()` returns the absolute rectangle of the current cell in the last committed layout. Pass it to an [anchored menu](POPOVERS.md). A cropped cell uses only its visible columns. There is no rectangle for an empty table, a cell outside the viewport or an unfinished paint.

The cursor and the screen can advance at different times. A user can press **End** and **Enter** before the last record comes into view. If Enter sends a record to another process, check the bounds again when you receive the activation. When the rectangle is missing, draw the new selection and wait for another Enter. [Sheet](../examples/sheet_view.zig) does this before writing to a pipe.

| Host | Read the current rectangle |
| --- | --- |
| Zig | `grid.cursorBounds()` |
| C | `tidal_grid_cursor_bounds(grid, &rect)` |
| Rust | `grid.cursor_bounds()` |
| Go | `rect, visible, err := grid.CursorBounds()` |
| Python | `grid.cursor_bounds` |
| JavaScript and TypeScript | `grid.cursorBounds()` |

When a native or Wasm surface changes size or closes, the controller cancels a drag and retires the old layout, even if the dimensions later match. Start another frame on the new surface. A pending ticket cannot be painted on a different surface. If you pass a null context to `tidal_grid_begin`, you can still commit custom geometry or supply the first surface at paint time.

In Zig, call `grid.invalidateView()` when retiring a canvas. Redraw before accepting another activation. The rectangle describes the layout committed by your painter. Your app still handles output failures and checks that the record ID has not changed.

### When Enter takes effect

- Before the first layout you can drive a grid entirely by keyboard. In a working grid, movement and activation can share one batch of events.
- After replacing painted rows, even with the same count, repaint or move to a different cell with the keyboard before activating. Programmatic selection alone cannot confirm a replacement.
- Starting a layout suspends activation. A failed paint, an empty viewport or a click on stale geometry keeps it suspended until a visible frame commits. Clear or discard any partially drawn frame.
