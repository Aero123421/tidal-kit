# Find a slow frame

[日本語](TRACE.ja.md) · [Guide index](README.md) · [Example](../examples/timings.zig) · [Input](../examples/session.ms) · [Irregular samples](SCALES.md)

A session replay alternates text edits with PNG loads. In this recording the first frame took 209 ms. With a 30 fps budget, six later frames also ran long. Press **2** to inspect the second slowest frame, then **+** three times to see its neighbors.

```sh
zig build timings
zig build timings -- --images=cells
zig build timings -- --range 120:140 --summary
```

![A terminal plot of 434 measured frames, with seven peaks above the 33.33 ms line and a ranked list of frames](timings.png)

The horizontal axis is **frame number**. The vertical axis starts at zero and uses log₂(1 + milliseconds) to keep short frames visible. The labels are in milliseconds. Press `l` or click the scale name for a linear view. The numbers come from the untransformed measurements in both views.

![Frame 129 selected in a 57-column terminal. The plot spans frames 114 through 168 and reports 41.82 ms over budget](timings-narrow.png)

These captures are from Kitty. Only the plot uses pixels. The title, axes and readout remain terminal text. Below 88 columns or 14 rows, the ranking yields its space to the plot. Its keys still work. The smallest interactive view is 24 × 6. The cell renderer uses two by four dots per character, with bold strokes above budget and reverse video for the selected band in monochrome.

## Investigate a range

| Intent | Input |
| --- | --- |
| Select | Drag across the plot or move with ← and →. Hold Shift to extend. Release outside the plot to include the endpoint. |
| Move farther | Home and End go to the limits. Page Up and Page Down move roughly 10% of the visible interval. |
| Find an outlier | `[` and `]` cycle through frames strictly above budget. `1`–`9` or a click in the ranking selects a slow frame in this window. Ties keep source order. |
| Zoom | `z` fits a multi-frame selection. `+` and `-` zoom around its center. The wheel zooms around the pointer. `0` restores the full view. |
| Clear | `a` clears the selection. The readout now describes the window. Esc cancels a drag, clears a selection, resets zoom, then exits, one step per press. |
| Finish | Enter sends the selection or window to stdout as JSON. `q` leaves stdout empty. `?` shows the keys. |

The recorded sample is one Linux x64 run with Node.js 24. It measures work in [the session benchmark](../bench/session.mjs), including a cold first frame and a PNG load every 32 frames. It excludes terminal display time. Use the following commands to collect your own sample from a checkout with Node.js 20+ and Zig 0.14.1.

```sh
zig build apps -Doptimize=ReleaseSafe
node bench/session.mjs --seconds 15 --timings > frames.ms
zig-out/bin/timings --budget 16.67 frames.ms
printf '2\n-\n5\n11\n' | zig-out/bin/timings --range 2:4 --budget 5 -
cat frames.ms | zig-out/bin/timings --tty - > selection.json
```

With a pipe on either side, the default output is one JSON record. `--tty` sends the UI to the controlling terminal. The command reads the source to completion before opening it. `--snapshot` exports text and `--svg` exports a vector drawing made from the cell renderer. Both support `--width` and `--height`.

- Write one duration per line, in milliseconds from 0 through 86,400,000. A line containing `-` preserves a missing frame. Blank lines and lines beginning with `#` after trimming take no frame numbers. The limits are 16 MiB and 1,048,576 frames. Values are stored as 32-bit floats.
- **CLI ranges are one-based and inclusive.** The four-line example selects positions 2 through 4. It reports two measurements, one gap, a mean of 8 ms, a p95 of 11 ms and one frame over budget. `peak` is the original frame number of the first maximum. All-gap ranges have null statistics and a null peak.
- p95 uses the nearest rank among finite measurements. A drag previews inexpensive statistics. The full readout updates on release. Zooming clips the selection to the visible interval.

## Use a brush in your own app

Keep one `Brush` per independent timeline. The source is a slice of evenly spaced samples. For irregular timestamps, resample first or draw the explicit positions with [raster paths](RASTER.md). NaN and infinities break the line while keeping their positions. A dense column includes a run's low and high values so a single slow frame survives compression.

Save as `trace.zig` in the checkout. Run `zig test --dep tidal -Mroot=trace.zig -Mtidal=src/root.zig`.

```zig
const std = @import("std");
const ui = @import("tidal");

test "a missing frame keeps its place when selecting a spike" {
    var grid = try ui.Grid.init(std.testing.allocator, 36, 6);
    defer grid.deinit();
    const ms = [_]f32{ 1, std.math.nan(f32), 72, 3, 1 };
    var brush = ui.trace.Brush{};
    const plot = brush.draw(grid.canvas(), &ms, .{});

    const active = plot.band(2).?;
    const press = ui.input.Mouse{
        .kind = .press, .button = .left, .x = active.x, .y = active.y,
    };
    try std.testing.expect(brush.handle(.{ .mouse = press }) == .preview);
    var release = press;
    release.kind = .release;
    try std.testing.expect(brush.handle(.{ .mouse = release }) == .changed);
    _ = brush.handle(.{ .key = .{ .code = .left, .mods = .{ .shift = true } } });
    const range = brush.range().?;
    const selected = ms[range.first..range.end];
    const stats = ui.trace.Stats.init(selected);
    try std.testing.expect(stats.missing == 1 and stats.count == 1);
    try std.testing.expect(range.first + stats.max_index == 2);
    try std.testing.expect(ui.trace.Stats.percentile(selected, 95).? == 72);
}
```

- **API ranges are zero-based and exclude the end.** `plot.at(x, y)` accepts absolute cell coordinates and returns the whole source interval at that position. A single click can select several frames. `plot.dotAt` uses absolute dot coordinates. `brush.handle` can use pixel reports to distinguish the halves of a cell.
- Pass captured pointer events outside the lane and focus changes to `brush.handle`. A blur or resize cancels an active preview. Treat `.preview` as temporary and `.changed` as committed. When replacing the source, clear the brush. For a zoom, sync the new geometry and rebase the indices. [The controller](../examples/timing_view.zig) keeps the active end of a reverse drag.
- For a custom plot call `brush.sync(plot)` and `plot.raster(area)`. Use `frame.measureImage` for the actual raster dimensions. Draw to an RGB surface and place it through `frame.image`. `raster.point(i, value)` gives the absolute pixel center for an annotation. The [painter](../examples/timing_paint.zig) shares one selection between both renderers.
- [Stats](../src/trace_stats.zig) computes a compensated 64-bit mean, extrema and their first indices. Check `count` before reading them. Exact rank selection uses up to five passes and 256 counters. Neither operation allocates or reorders samples. The statistics helper is currently a Zig API.

## Add a reference line in Zig

Start each frame with `draw`. Add one or more series with `overlay` using the same canvas and explicit extent. Equal sample counts keep indices aligned. Append this test to the example above.

```zig
test "compare frame times with a 16 ms budget" {
    var grid = try ui.Grid.init(std.testing.allocator, 36, 6);
    defer grid.deinit();
    const c = grid.canvas();
    const scale = ui.trace.Extent{ .min = 0, .max = 32 };
    _ = ui.trace.draw(c, &.{ 8, 24, 12, 10 }, .{
        .extent = scale, .highlight = .{ .first = 1, .end = 2 },
    });
    _ = ui.trace.overlay(c, &.{ 16, 16, 16, 16 }, .{
        .extent = scale, .fg = 0xffbf69, .attrs = .{ .bold = true },
    });
}
```

Each call returns its own `Plot`. Gaps leave earlier marks visible. A cell combines all Braille dots and uses the last stroke’s foreground. It keeps its background and emphasis, including the reversed selection. Here bold marks the budget in monochrome. For exact comparisons provide a numeric readout as well.

Draw labels last. A stroke replaces text it touches. Hitting either half of a wide glyph blanks the other half, even across a subview edge, preserving its background.

## Working clients

Each link opens code exercised by the [cell](../tests/trace_parity.py) or [pixel](../tests/image_parity.py) comparison. The pixel surface is optional. When drawing over a cell plot, pass the cell width in columns as well as the pixel dimensions so that marks and selections line up.

| Language | Cells and selection | RGB plot |
| --- | --- | --- |
| Zig | [`ui.trace.Brush`](../tests/trace_parity/main.zig) | [`ui.trace.Raster`](../tests/image_parity/main.zig) |
| C / C++ | [`tidal_trace_draw`](../tests/trace_parity/main.c) | [`tidal_pixels_trace`](../tests/image_parity/main.c) |
| Rust | [`trace` + `Brush`](../tests/trace_parity/main.rs) | [`PixelCanvas::trace`](../tests/image_parity/main.rs) |
| Go | [`Trace` + `Brush`](../tests/trace_parity/main.go) | [`PixelSurface.Trace`](../tests/image_parity/main.go) |
| Python | [`Tidal.trace` + `Brush`](../tests/trace_parity.py) | [`PixelSurface.trace`](../tests/image_parity.py) |
| JavaScript / TypeScript | [`ui.trace` + `Brush`](../tests/trace_parity/main.mts) | [`PixelSurface.trace`](../tests/image_parity/trace.mts) |
