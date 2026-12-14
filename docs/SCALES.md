# Plot irregular observations

[日本語](SCALES.ja.md) · [Regularly sampled traces](TRACE.md) · [Pixel panes](PANES.md) · [Zig source](../src/scale.zig)

A recording starts at 09:00:00. Its first four observations arrive at 0, 1, 10 and 100 seconds. On a 600-pixel span they belong at **0, 6, 60 and 600**. Give a linear scale the timestamps and the available width. For latency spanning several orders of magnitude, use a second logarithmic scale for height.

Run [Plot](PLOT.md) to zoom into a measurement, inspect a missing sample or send original rows down a pipe. This is the cell rendering of its built-in dataset.

[![Three spectra rendered as Braille in a terminal](plot-cells.png)](PLOT.md)

## Draw a scatter plot in Zig

This Zig scatter plot uses two horizontal and four vertical dots per terminal cell. Larger values go up because the vertical range descends. One measurement is zero. The log axis rejects it, so three dots appear.

```zig
const std = @import("std");
const ui = @import("tidal");

test "irregular samples in a Braille plot" {
    var grid = try ui.Grid.init(std.testing.allocator, 51, 6);
    defer grid.deinit();
    const dots = ui.graphics.Pixels.braille(grid.canvas());
    const time = ui.Scale.init(.linear, 0, 100, 0, @floatFromInt(dots.width() - 1)).?;
    const latency = ui.Scale.init(.log, 1, 1000, @floatFromInt(dots.height() - 1), 0).?;
    const samples = [_][2]f64{ .{ 0, 5 }, .{ 1, 40 }, .{ 10, 0 }, .{ 100, 800 } };
    var count: usize = 0;
    for (samples) |sample| {
        const x = time.project(sample[0]) orelse continue;
        const y = latency.project(sample[1]) orelse continue;
        dots.plot(@intFromFloat(@round(x)), @intFromFloat(@round(y)), 0xffc447);
        count += 1;
    }
    try std.testing.expectEqual(3, count);
    try std.testing.expectEqual(@as(f64, 100), time.invert(101).?);
    var labels: [4]f64 = undefined;
    try std.testing.expectEqualSlices(f64, &.{ 1, 10, 100, 1000 }, latency.ticks(&labels));
    const reading = ui.Scale.Label.fit(3.302, 5).?;
    try std.testing.expectEqualStrings("3.302", reading.text());
    try std.testing.expect(!reading.rounded);
}

test "retain column extrema, lift at gaps, pick a hidden sample" {
    var grid = try ui.Grid.init(std.testing.allocator, 32, 6);
    defer grid.deinit();
    const dots = ui.graphics.Pixels.braille(grid.canvas());
    const index = ui.Series.init(&.{ 0, 1, 2, 3, 4, 5, 100, 1000 }).?;
    const ys = [_]f64{ 2, 9, 4, std.math.nan(f64), 1, 8, 6, 2 };
    const x = ui.Scale.init(.linear, 0, 1000, 0, 63).?;
    const y = ui.Scale.init(.linear, 1, 9, 23, 0).?;
    var path = index.points(&ys, x, y).?;
    var prev: ?ui.Series.Point = null;
    var count: usize = 0;
    while (path.next()) |p| : (count += 1) {
        const col: i32 = @intFromFloat(@round(p.x));
        const row: i32 = @intFromFloat(@round(p.y));
        if (p.move) {
            dots.plot(col, row, 0x99ddff);
        } else {
            dots.line(@intFromFloat(@round(prev.?.x)), @intFromFloat(@round(prev.?.y)), col, row, 0x99ddff);
        }
        prev = p;
    }
    try std.testing.expectEqual(6, count);
    try std.testing.expectEqual(2, index.nearest(x, x.project(2).?).?);
}
```

`project` maps values to positions and `invert` turns positions back into values. Keep both coordinates in the same space. For a click on a terminal cell inside a plot, its horizontal center is `2 * column + 0.5` in Braille dot coordinates. For an RGB plot, convert the pointer into local image coordinates with a [pane map](PANES.md#size-a-drawing-surface) first.

**Check the final label.** [`Scale.Label.fit(value, columns)`](../src/scale_label.zig) in Zig returns a small value that owns up to 24 ASCII bytes. Keep it alive while reading `text()`. It tries an exact decimal or exponent first. `rounded` signals a loss of precision. A width of 24 fits all finite `f64` values with either sign. Zero has a single spelling. A non-finite value or insufficient room returns `null`. Suppress adjacent duplicates after rounding and skip overlapping labels. [Plot](../examples/plot_paint.zig) reserves more room for the vertical scale when the data requires it.

## Pick a scale

| Host | Log axis with larger values at the top | Map several samples |
| --- | --- | --- |
| [Zig](../src/scale.zig) | `ui.Scale.init(.log, 1, 1000, 80, 0)` | Call `project` in the drawing loop |
| [C](../include/tidal.h) | `tidal_scale_init(&s, TIDAL_SCALE_LOG, 1, 1000, 80, 0)` | `tidal_scale_map(&s, src, dst, n, 0)` |
| [Rust](../bindings/rust/README.md) | `Scale::log((1., 1000.), (80., 0.))?` | `s.project_into(&src, &mut dst)?` |
| [Go](../bindings/go/README.md) | `tidal.NewScale(tidal.ScaleLog, 1, 1000, 80, 0)` | `s.ProjectInto(src, dst)` |
| [Python](../bindings/python/README.md) | `Scale(1, 1000, 80, 0, kind="log")` | `s.project_many(src)` |
| [JS and TS](../bindings/js/README.md) | `ui.scale(1, 1000, 80, 0, "log")` | `s.projectMany(src)` |

Use finite, distinct endpoints on both intervals. Log domains must be positive. Either interval can descend. Recompute the range after resize or zoom. An empty or one-pixel plot has no invertible span, so skip it or show a label. A constant data series needs a domain chosen by the app, such as a known temperature range.

**Keep gaps.** Scalar projection and inversion return a miss outside their intervals. Batch calls accept up to 1,048,576 numbers and leave a `NaN` at each invalid or out-of-range sample. This preserves indices for selection. Break lines at missing measurements. To draw a continuous curve across the viewport boundary, clip its segments before projecting.

**Leave room for labels.** Pass the number of labels that fit to `ticks`. It returns at most 256 distinct values in domain order. A single slot gives the start. Two or more slots fall back to both endpoints if there are too few useful steps. Format timestamps or units in your app and check the final display widths. A position rounded to a terminal column can represent many source values. Use `invert` to locate nearby observations, then show the original value.

[Parity checks](../tests/scale_parity.py) compare the timestamp positions, NaN gaps, reversed log ticks and inverse mapping across all bindings.

## Keep original rows for selection

In the second test the first six timestamps round to the same dot column. `points` emits the first, minimum, maximum and last observation per rounded column, once each and in source order. The resulting indices are **0, 1, 4, 5, 6, 7**. The gap at 3 lifts the pen before point 4. A short run in a crowded column can disappear entirely. Use the original data for statistics and export.

- Pass finite x values in nondecreasing order. Repeated timestamps are fine. Zig's `Series.init` validates and borrows this slice. Keep it immutable for O(log n) picks and heap-free iteration. C and the bindings validate input on every call and accept up to 1,048,576 rows.
- `nearest` compares projected distances within the visible domain. Ties select the lowest index. The cursor can land on a missing y value. The first point and every point after a gap or an out-of-domain y begin a new stroke.
- See [the chart cache](../examples/plot_graph.zig) and the [eight runnable clients](../tests/scale_parity) for implementation details.

| Host | Path | Original row |
| --- | --- | --- |
| Zig | `index.points(ys, x, y)` | `index.nearest(x, position)` |
| C | `tidal_series_points(&x, &y, xs, ys, n, out, capacity)` | `tidal_series_nearest(&x, xs, n, position)` |
| Rust | `x.points(&y, &xs, &ys)?` | `x.nearest(&xs, position)?` |
| Go | `x.Points(y, xs, ys)` | `x.Nearest(xs, position)` |
| Python | `x.points(y, xs, ys)` | `x.nearest(xs, position)` |
| JS / TS | `x.points(y, xs, ys)` | `x.nearest(xs, position)` |
