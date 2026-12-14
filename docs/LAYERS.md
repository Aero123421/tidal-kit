# Reuse a painted background

[日本語](LAYERS.ja.md) · [Clipped views](CANVAS.md) · [Pixel panes](PANES.md) · [Benchmark source](../bench/layers.zig)

When a pointer moves across a map, only its marker changes. The renderer already skips sending unchanged cells to the terminal. A layer lets you skip the work that produced those cells too, such as resampling a photo or laying out thousands of points.

Draw the map once. Capture it **before** drawing the marker. On every move, restore the map and draw the new marker on top. This also restores the old marker's background exactly.

```zig
const std = @import("std");
const ui = @import("tidal");

fn makeBase(a: std.mem.Allocator) !ui.Layer {
    var grid = try ui.Grid.init(a, 18, 2);
    defer grid.deinit();
    const canvas = grid.canvas();
    _ = canvas.text(0, 0, "海岸  12 km", .{});
    _ = canvas.text(0, 1, "----+----+----+---", .{});
    return ui.Layer.capture(a, canvas);
}

test "moving a marker restores the map beneath it" {
    const a = std.testing.allocator;
    var map = try makeBase(a);
    defer map.deinit();
    var grid = try ui.Grid.init(a, 12, 2);
    defer grid.deinit();
    const pane = grid.canvas();

    for ([_]usize{ 4, 7 }) |column| {
        map.draw(pane, .{});
        pane.put(column, 1, 'X', .{ .fg = 0xff8635 });
    }
    try std.testing.expect(pane.get(4, 1).cp == '+');
    try std.testing.expect(pane.get(7, 1).cp == 'X');

    // Pan by one cell into 海. No half character at the left edge.
    pane.clear(.{});
    map.draw(pane, .{ .source_x = 1 });
    try std.testing.expect(pane.get(0, 0).cp == ' ');
    try std.testing.expect(pane.get(1, 0).cp == '岸');
}
```

## Decide what to store

- A layer owns an immutable copy of the cells in a [clipped view](CANVAS.md), including styles and combining marks. You can release the source data immediately. Focus, click targets, the input cursor and pending pixel placements stay with the live UI.
- Use the actual clipped width and height, data revision, theme, color mode and image fit as cache keys when they affect the rendering. A resize preserves the old copy at its original size. Rebuild to reflow text or fit a new size.
- For a scrollable page, set `source_x` and `source_y` in **cells**. The crop starts at the destination's top left. Nothing stretches. Partial wide glyphs and uncovered space leave the destination intact. Clear first when panning. A write over half of an existing wide glyph clears the other half as usual.
- To use a text stencil, set `skip_spaces`. Plain spaces become transparent even with a colored background. Spaces carrying combining marks still draw. Leave this off for maps, charts and opaque panels.
- For a [high-resolution pane](PANES.md), check `frame.measureImage(pane)`. Skip an empty pane. Cache the cell rendering when `kind == .cells`. On a pixel path keep submitting the image through `frame.image`. Zig reports `error.PendingImage` if the copied rectangle contains a pending placement. An adjacent pane remains safe to capture.

## Budget and lifetime

A 150 × 47 layer on this build holds 7,050 cells or 169,200 bytes, plus allocator overhead. Keep only the layers you need. Drawing a native layer allocates no memory. For short labels and inexpensive panels, direct drawing is simpler. Run `zig build bench-layers -Doptimize=ReleaseSafe` to measure a 2048 × 2048 RGB image, capture cost and unchanged replay on your machine. The benchmark also checks byte-for-byte equivalence before timing.

| Example | Capture | Restore | Release |
| --- | --- | --- | --- |
| [Zig](../tests/interaction_parity/main.zig) | `ui.Layer.capture` | `layer.draw` | `layer.deinit()` |
| [C and C++](../tests/interaction_parity/main.c) | `tidal_layer_capture` | `tidal_layer_draw` | `tidal_layer_destroy` |
| [Rust](../bindings/rust/README.md#reuse-a-static-cell-preview) | `capture_layer` | `draw_layer` | Drop |
| [Go](../bindings/go/README.md#cache-a-pane-as-a-layer) | `CaptureLayer` | `DrawLayer` | `Close()` |
| [Python](../bindings/python/README.md#cache-a-cell-background) | `capture_layer` | `draw_layer` | Context manager or `close()` |
| [JS and TS](../bindings/js/README.md#cache-a-static-background) | `captureLayer` | `drawLayer` | `destroy()` |

Keep a single owner for the Zig value or C pointer. Native layers can outlive their source screen within the same library instance. Use Python layers on their creating thread. In JS and TS each layer belongs to one Wasm screen and its regions. Destroy it when replacing it. The screen frees any remaining layers at shutdown.
