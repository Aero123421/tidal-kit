# Plot irregular observations

[日本語](SCALES.ja.md) · [Regularly sampled traces](TRACE.md) · [Pixel panes](PANES.md) · [Zig source](../src/scale.zig)

A recording starts at 09:00:00. Its first four observations arrive at 0, 1, 10 and 100 seconds. On a 600-pixel span they belong at **0, 6, 60 and 600**. Give a linear scale the timestamps and the available width. For latency spanning several orders of magnitude, use a second logarithmic scale for height.

## From data to dots

The test below uses two horizontal and four vertical dots per terminal cell. Larger values go up because the vertical range descends. One measurement is zero. The log axis rejects it, so three dots appear.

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
}
```

`project` maps values to positions and `invert` turns positions back into values. Keep both coordinates in the same space. For a click on a terminal cell inside a plot, its horizontal center is `2 * column + 0.5` in Braille dot coordinates. For an RGB plot, convert the pointer into local image coordinates with a [pane map](PANES.md#size-a-drawing-surface) first.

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
