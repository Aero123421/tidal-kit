# Plot changes around a shared axis

Use a diverging bar chart to compare two nonnegative counts per item. The [Git reviewer](GIT-REVIEW.md) plots additions above a baseline and deletions below it. Click a bar to focus the corresponding files. For other tools the counts could be jobs entering and leaving a queue, or bytes sent and received during each interval.

![The reviewer shows file counts, directory labels and the exact totals for the selected bar.](git-review-map.svg)

## Draw and select

Pass a clipped canvas to `ui.charts.divergingBars`. Save the returned `Plot` in the model and replace it on every draw. Both `at` and `band` use **absolute, zero-based terminal coordinates**. The rectangle for a bar includes its share of the axis, surrounding space and trailing gap. A click just outside the chart returns `null`.

This test draws five samples in three columns. A click on the first column covers the first two samples.

```zig
const std = @import("std");
const ui = @import("tidal");

test "a chart inside a pane maps clicks back to source records" {
    const bars = [_]ui.charts.Bar{
        .{ .up = 10, .down = 1 },
        .{ .up = 2, .down = 5 },
        .{ .up = 8, .muted = true },
        .{ .up = 3, .down = 2 },
        .{ .down = 1 },
    };
    var grid = try ui.Grid.init(std.testing.allocator, 20, 10);
    defer grid.deinit();
    const pane = grid.canvas().view(.{ .x = 4, .y = 1, .w = 3, .h = 8 });
    const plot = ui.charts.divergingBars(pane, &bars, .{
        .selected = 1,
        .scale = .logarithmic,
    });
    const hit = plot.at(4, plot.axis).?;
    try std.testing.expectEqual(0, hit.first);
    try std.testing.expectEqual(2, hit.end);
    try std.testing.expectEqual(12, plot.peak_up);
    try std.testing.expectEqual(6, plot.peak_down);
    try std.testing.expectEqual(4, plot.band(1).?.x);
    try std.testing.expect(plot.at(3, plot.axis) == null);
}
```

A hit covers `bars[hit.first..hit.end]`. To zoom, save the current range and draw the subslice next time. Keep selection as a source index. A resize can change every bar’s position. Clear the saved plot when hiding the chart. For keyboard users, move by index and use `plot.band(index)` to align a label or move between groups.

## Read the plot

- Both sides share one scale. Linear is the default. Logarithmic uses `log₂(1 + count)` after summing each group. Show exact counts beside the chart and name the scale when it changes.
- When there are more records than columns, neighbors share a bar. Group sizes differ by at most one. Extra records go into the first groups. A group is muted only if all its records are muted.
- `◆` marks the selection, `x` a muted group and `·` a zero. A one-row chart keeps the axis and hit targets. Use at least three rows to give both directions room.
- Set `.monochrome = frame.mode == .mono` in a Zig app. This chooses glyphs that still point in the right direction without background colors. The renderer controls whether color escapes are emitted. Pair the chart with labels and values for readers who cannot distinguish its colors.
- The [drawing functions](../src/charts.zig) clear their canvas and allocate no memory. `divergingBarsFrom(canvas, records, options, read)` accepts a slice of your records and a function mapping one record to a `Bar`. Keep the function deterministic because it runs on two passes.

For a full example, the [file map](../examples/review/map.zig) groups adjacent paths before drawing. This leaves room for labels and supports drilling into a large branch. It also distinguishes binary changes from zero line counts.

## Native bindings

| Host | Draw | Resolve a click | Locate an item |
| --- | --- | --- | --- |
| [Rust](../bindings/rust/README.md) | `ui.diverging_bars(area, &bars, options)?` | `plot.at(x, y)` | `plot.band(i)` |
| [Go](../bindings/go/README.md) | `s.DivergingBars(area, bars, options)` | `plot.At(x, y)` | `plot.Band(i)` |
| [C](../include/tidal.h) | `tidal_diverging_bars` | `tidal_plot_at` | `tidal_plot_band` |

The native binding accepts up to 131,072 samples per call. Rust borrows the slice and Go copies the records into C layout. In C only, pass zero for no selection or `index + 1` for the selected sample. Returned indices are zero-based in every language. Try the same weekly activity pane in the [Rust](../bindings/rust/examples/projects.rs) and [Go](../bindings/go/cmd/projects/main.go) Projects examples. Both choose monochrome mode for plain text snapshots so partial downward bars stay attached to the axis. The [three consumers](../tests/review_widgets) exercise the same grouped and selected charts with shared and static libraries.
