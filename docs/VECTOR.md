# Draw and select overlapping map pins

[日本語](VECTOR.ja.md) · [Image panes](PANES.md) · [Snap to a wire](VECTOR-QUERIES.md) · [Zig API](../src/vector.zig) · [C API](../include/tidal_pixels.h)

<img src="vector-pins.png" width="96" height="104" alt="Orange pin overlapping a larger teal pin">

Two map pins share one outline. The smaller orange pin sits in front of the larger teal pin. Click the orange body to select it. Click through its square hole to select the teal pin underneath.

Build one `ui.vector.Path` in local coordinates. Give each pin its own transform and color. **Draw back to front and test front to back.** Use the same fill and stroke for both operations so the selectable area follows the drawing as it moves.

## Run the example

Save this as `pins.zig` at the repository root. Run the commands below with Zig 0.14.1 in a POSIX shell. The test runs without a terminal. The second command writes a 48 × 52 RGB image to `pins.png`.

```zig
const std = @import("std");
const ui = @import("tidal");
const v = ui.vector;

fn makePin(storage: []v.Vertex) !v.Path {
    var p = v.Path.init(storage);
    p.tolerance = 0.125;
    try p.moveTo(0, 18);
    try p.quadraticTo(-10, 6, -10, 0);
    try p.cubicTo(-10, -13, 10, -13, 10, 0);
    try p.quadraticTo(10, 6, 0, 18);
    try p.close();

    try p.moveTo(-3, -3);
    try p.lineTo(3, -3);
    try p.lineTo(3, 3);
    try p.lineTo(-3, 3);
    try p.close();
    return p;
}

const pins = [_]v.Fill{
    .{ .transform = (v.Transform{}).scaled(1.5, 1.5).translated(20, 20), .color = 0x64ced3 },
    .{ .transform = (v.Transform{}).translated(32, 20), .color = 0xffb56b },
};

fn outline(pin: v.Fill) v.Stroke {
    return .{ .transform = pin.transform, .width = 1.5, .color = 0xfff3dc };
}

fn draw(c: ui.raster.Canvas, path: *const v.Path) !void {
    c.clear(0x172330);
    for (pins) |pin| {
        try path.fill(c, pin);
        try path.stroke(c, outline(pin));
    }
}

fn pick(path: *const v.Path, x: f32, y: f32) !?usize {
    var i: usize = pins.len;
    while (i > 0) {
        i -= 1;
        const pin = pins[i];
        if (try path.contains(x, y, pin)) return i;
        if (try path.containsStroke(x, y, outline(pin))) return i;
    }
    return null;
}

pub fn main() !void {
    var storage: [128]v.Vertex = undefined;
    const path = try makePin(&storage);
    var rgb: [48 * 52 * 3]u8 = undefined;
    const surface = try ui.raster.Surface.init(48, 52, &rgb);
    try draw(surface.canvas(), &path);
    try ui.png.encode(std.io.getStdOut().writer(), surface.image());
}

test "pick the visible pin" {
    var storage: [128]v.Vertex = undefined;
    const path = try makePin(&storage);
    var rgb: [48 * 52 * 3]u8 = undefined;
    const surface = try ui.raster.Surface.init(48, 52, &rgb);
    try draw(surface.canvas(), &path);

    try std.testing.expectEqual(pins[0].color, surface.image().pixel(32, 20));
    try std.testing.expectEqual(@as(?usize, 0), try pick(&path, 32.5, 20.5));
    try std.testing.expectEqual(@as(?usize, 1), try pick(&path, 27.5, 20.5));
    try std.testing.expectEqual(@as(?usize, 1), try pick(&path, 42.5, 20));
    try std.testing.expect(try pick(&path, 0, 0) == null);
}
```

```sh
zig test -j1 --dep tidal -Mroot=pins.zig -Mtidal=src/root.zig
zig run -j1 --dep tidal -Mroot=pins.zig -Mtidal=src/root.zig > pins.png
```

| Point in the image | Expected selection | Reason |
| --- | --- | --- |
| (32.5, 20.5) | Teal, index 0 | The square hole exposes the rear pin. The test also checks the RGB value here. |
| (27.5, 20.5) | Orange, index 1 | Both fills contain the point. The front pin wins. |
| (42.5, 20) | Orange, index 1 | Half a pixel outside the fill, still within the 1.5-pixel stroke. |
| (0, 0) | `null` | Background. |

## Keep drawing and input aligned

- **Contours.** Start each contour with `moveTo`. Use `lineTo` for a straight edge. Pass one control point to `quadraticTo` or two to `cubicTo`, followed by the endpoint. Fills close open contours. Use `close()` to join the ends of a stroke, then begin the next contour with `moveTo`.
- **Holes.** The default `.even_odd` rule leaves the square empty regardless of its direction. With `.non_zero`, trace the square in the opposite direction to the outer contour. Keep the rule on the `Fill` passed to `contains`.
- **Transforms.** The hole is centered at the local origin. The first pin scales about that point, then moves it to (20, 20). Operations apply in written order. Positive angles in `rotated` turn clockwise in radians, with x increasing rightward and y downward. Strokes have round caps and joins. Width stays constant in surface pixels when the path scales.
- **Visibility.** `contains` tests the fill. `containsStroke` tests the stroke, including its boundary. Both ignore clips, alpha and antialiasing. Skip hidden objects and reject clicks outside the visible clip before calling `pick`. For translucent objects, decide whether a click should pass through.

In a [terminal pane](PANES.md), convert the pointer to **RGB surface coordinates** first. Subtract the pane origin and account for the displayed image's fit. For example, if the 48 × 52 image exactly fills a 96 × 104 display, divide both pane-local coordinates by two. For a centered image with padding, reject the margins first. If you use [`ui.image.Viewport`](../src/viewport.zig) for zoom and pan, use its `pixelAt` to reject out-of-bounds points and `unproject` for continuous coordinates. The path already applies the pin transform.

Pixel (32, 20) has center (32.5, 20.5). If the terminal reports only a cell, its center gives an estimate. Offer keyboard selection for targets smaller than a cell.

## Reuse the buffers

`Path.init` borrows the vertex array. Keep it alive at a stable address and avoid writing to it while the path is in use. Returning a path backed by a local array would leave a dangling slice. Here the caller owns the storage. In an app, keep the path between frames and update the transforms. Use `reset()` to rebuild in the same array with the same tolerance.

`Surface.init` borrows tightly packed, row-major RGB24 bytes. Clear the whole surface before blending into uninitialized storage. Keep the bytes alive while using `surface.image()`. To draw directly into terminal cells, use `surface.image().draw(cell_canvas, .contain, 0x172330)`.

- Curves become line segments **when added**. Set `path.tolerance` first. The default is 0.2 local units, with a range of 0.001–4,096. For a maximum zoom of 4×, try 0.05 to target about 0.2 pixels. Changing tolerance later affects only new curves.
- `path.len` counts flattened vertices. The limit is the smaller of the array length and 1,024. `error.PathFull` means the array filled up. `error.CurveTooComplex` means subdivision reached depth 12. A failed curve leaves the earlier geometry intact. Increase capacity within the limit or simplify the curve before retrying.
- Use finite coordinates within ±1,048,576 before and after transformation. Stroke width must be positive and at most 16,384. Zig colors are `0xRRGGBB`, with a separate `alpha` from 0 to 255.

The Zig path renderer uses caller storage and stack scratch space. It samples eight times vertically per row and accumulates horizontal coverage in 1/256-pixel units. Very thin horizontal strokes can fall between samples. For a larger click target, pass a wider stroke to `containsStroke` without changing the drawing.

## Use the same geometry from another language

The pixel bindings accept 1–1,024 commands per path and up to 1,024 flattened vertices. Use matching pixel binaries from the SDK. The [cross-language test](../tests/image_parity.py) compares the RGB bytes and hit results for the same transformed shape.

| Example | Ownership |
| --- | --- |
| [C](../tests/image_parity/main.c) | `tidal_pixels_path_create` copies the geometry. Check for `NULL` and call `tidal_pixels_path_destroy` once on success. |
| [Rust](../bindings/rust/README.md#reuse-a-vector-path) | Enable `pixels`. `VectorPath` owns the compiled geometry and releases it on drop. |
| [Go](../bindings/go/README.md#draw-and-hit-test-a-vector-path) | Build with `tidal_pixels`. After successful creation, `defer pin.Close()` in the owning scope. |
| [Python](../bindings/python/README.md#draw-and-hit-test-reusable-paths) | Use `with VectorPath(commands) as path:` on the creating thread. Use the same pixel library for the path and surface. |
| [JavaScript](../bindings/js/README.md#draw-and-hit-test-a-reusable-path) | `surface.path(commands)` belongs to that surface's Wasm instance. Call `path.destroy()` to release it early. Destroying the surface frees its paths. |
| [TypeScript](../tests/image_parity/path.mts) | Check the command array with `satisfies readonly PathCommand[]`. The JavaScript lifetime rules apply. |
