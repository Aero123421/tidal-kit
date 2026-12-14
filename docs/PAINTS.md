# Give a gauge and its legend the same colors

[日本語](PAINTS.ja.md) · [Paths](VECTOR.md) · [Hit testing](VECTOR-QUERIES.md) · [Gradient API](../src/gradient.zig)

Use one `ui.Gradient` when a color has the same meaning in several shapes. Here a reading at the top of a semicircle should match the middle of the legend. The test draws the legend in two passes to check that repainting just part of it keeps every color in place.

Save this as `paints.zig` at the repository root and run it with Zig 0.14.1.

```zig
const std = @import("std");
const ui = @import("tidal");

test "the gauge and legend share one scale" {
    var rgb: [41 * 28 * 3]u8 = undefined;
    const surface = try ui.raster.Surface.init(41, 28, &rgb);
    const c = surface.canvas();
    c.clear(0x101820);

    const paint = try ui.Gradient.init(.linear, .pad, .{ .x = 8.5, .y = 0 }, .{ .x = 32.5, .y = 0 }, &.{
        .{ .offset = 0, .color = 0x38bdf8 },
        .{ .offset = 0.5, .color = 0x4ade80 },
        .{ .offset = 1, .color = 0xfbbf24 },
    });
    const bar = ui.raster.Rect{ .x = 6, .y = 21, .w = 29, .h = 5 };
    c.clip(.{ .x = 0, .y = 0, .w = 20, .h = 28 }).paintRect(bar, 2, &paint, 255);
    c.clip(.{ .x = 20, .y = 0, .w = 21, .h = 28 }).paintRect(bar, 2, &paint, 255);

    var storage: [64]ui.vector.Vertex = undefined;
    var path = ui.vector.Path.init(&storage);
    try path.arc(0, 0, 12, 12, std.math.pi, std.math.pi);
    const stroke = ui.vector.Stroke{
        .transform = (ui.vector.Transform{}).translated(20.5, 16.5),
        .width = 4,
        .gradient = &paint,
    };
    try path.stroke(c, stroke);

    const image = surface.image();
    try std.testing.expectEqual(0x4ade80, image.pixel(20, 4));
    for (8..33) |x| {
        const cx = @as(f32, @floatFromInt(x)) + 0.5;
        try std.testing.expectEqual(paint.sample(cx, 23.5).color, image.pixel(x, 23));
    }
    try std.testing.expect(try path.containsStroke(20.5, 4.5, stroke));
    try std.testing.expect(!try path.containsStroke(20.5, 16.5, stroke));
}
```

```sh
zig test -j1 --dep tidal -Mroot=paints.zig -Mtidal=src/root.zig
```

## Keep the scale in surface coordinates

A transform moves the path. The gradient stays on the surface, even across clips. To move both together, translate both endpoints too. Supply `.gradient = &paint` on `Fill` or `Stroke` to override the solid color. Use `paintRect` for rounded rectangles. The simpler `Canvas.gradient` interpolates two sRGB colors vertically, channel by channel.

`sample(x, y)` gives color and alpha at that exact point. Pixel `(20, 4)` samples `(20.5, 4.5)`. Compare with stored RGB only at full coverage and opacity.

| Kind | How to place the two points |
| --- | --- |
| `.linear` | Set the start and end of the axis. Position is the projected fraction along it. |
| `.radial` | Set the center and a point on the outer circle. Half the radius gives 0.5. |
| `.sweep` | Set the center and a point on the starting ray. Measure clockwise in turns. The center gives 0. |

`.pad` clamps to 0–1. `.repeat` wraps each unit, so −0.25 gives 0.75 and 1 gives 0. `.reflect` reverses on alternate units, so 1.25 gives 0.75. For a smooth join on a sweep or repeating scale, match color and alpha at 0 and 1. For a sharp edge, duplicate an offset. The last stop there wins exactly at the edge.

## Choose stops and opacity

`Gradient.init` copies 2–16 stops. Use nondecreasing offsets in [0, 1] and `0xRRGGBB` colors or expect `InvalidStops`. Beyond the outer stops the nearest end color holds. The two points must be distinct as `f32` with finite coordinates in ±1,048,576 or initialization returns `InvalidAxis`.

Alpha runs from 0 to 255. The gradient interpolates alpha linearly and uses premultiplied OKLab for color, so a fade to transparent black keeps its hue. Drawing combines sample alpha, draw opacity and edge coverage, then blends into opaque RGB24 in sRGB bytes.

Keep the gradient alive while using its pointer. The surface borrows the RGB buffer, and the path borrows the vertex array. Keep both buffers in place while in use and clear the surface before blending into fresh storage.

## Choose the arc and hit area

`arc(cx, cy, rx, ry, start, sweep)` takes positive radii and radians. Zero points right. Positive sweeps run clockwise, negative sweeps counterclockwise, up to one turn. A full turn lands exactly on its start. An arc starts a contour on an empty path or after `close()`. Otherwise it connects to its start with a straight line if needed, even for zero sweep.

Leave the gauge open. Closing adds a chord. Filling closes implicitly, so for a pie slice add `lineTo(cx, cy)` after the arc. Draw adjoining translucent strokes in one `stroke` call to blend their overlap once.

Set `path.tolerance` before adding arcs. The default is 0.2 local units. Lowering it can require more vertices. The limit is the smaller of the buffer length and 1,024. On `PathFull` the arc leaves the path unchanged.

Test the stroke with `containsStroke` and the fill with `contains`. Reuse the drawing style and pass surface coordinates. Stroke width stays in pixels as geometry scales. These tests ignore clipping, alpha and antialiasing. Reject points outside the active clip separately.

## Other SDKs

The linked clients draw the same scene for pixel comparison. Use matching versions of the binding and pixel library. See [path ownership](VECTOR.md#use-the-same-geometry-from-another-language) for cleanup in each SDK.

| Client | Create and sample | Draw | Arc |
| --- | --- | --- | --- |
| [C](../tests/image_parity/main.c) | `tidal_gradient`, `tidal_pixels_sample_gradient` | `tidal_pixels_paint_rect`, `tidal_pixels_fill_gradient`, `tidal_pixels_stroke_gradient` | `TIDAL_PATH_ARC` |
| [Rust](../tests/image_parity/main.rs) | `Gradient::new`, `sample` | `paint_rect`, `fill_gradient`, `stroke_gradient` | `PathCommand::arc` |
| [Go](../tests/image_parity/main.go) | `NewGradient`, `Sample` | `PaintRect`, `FillGradient`, `StrokeGradient` | `Arc` |
| [Python](../tests/image_parity.py) | `Gradient`, `sample` | `paint_rect`, `fill_gradient`, `stroke_gradient` | `PathCommand.arc` |
| [JS and TS](../tests/image_parity/gradient.mts) | `new Gradient`, `sampleGradient` | `paintRect`, `fillPath`, `strokePath` with `{ gradient }` | `["arc", cx, cy, rx, ry, start, sweep]` |

In `tidal-kit/pixels`, use `opacity` from 0 to 1. Keep paths with their creating surface and call `destroy()` when done.
