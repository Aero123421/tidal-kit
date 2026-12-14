# Snap to a transformed wire

[日本語](VECTOR-QUERIES.ja.md) · [Vector paths](VECTOR.md) · [Zig API](../src/vector.zig)

Use the same transform as the drawing. This two-pixel wire accepts a pointer up to three extra device pixels beyond its round stroke. Cache the wider bounds until the path, transform or pick width changes. Each query streams the flattened segments without allocating.

```zig
const std = @import("std");
const v = @import("tidal").vector;

test "pick a wire and convert the drag back to local units" {
    var storage: [3]v.Vertex = undefined;
    var wire = v.Path.init(&storage);
    try wire.moveTo(0, 0);
    try wire.lineTo(10, 0);
    try wire.lineTo(10, 10);

    const view = (v.Transform{}).scaled(2, 3).translated(20, 10);
    const stroke = v.Stroke{ .transform = view, .width = 2 };
    var pick = stroke;
    pick.width += 2 * 3;
    const bounds = (try wire.strokeBounds(pick)).?;

    const pointer = v.Point{ .x = 32, .y = 13 };
    try std.testing.expect(bounds.contains(pointer.x, pointer.y));
    const snap = (try wire.nearest(pointer.x, pointer.y, view)).?;
    try std.testing.expect(snap.distance <= pick.width / 2);
    try std.testing.expectEqual(@as(usize, 0), snap.segment);

    const local = try view.inverse();
    const anchor = local.apply(snap.point);
    const drag = local.applyVector(.{ .x = 4, .y = -3 });
    try std.testing.expectApproxEqAbs(@as(f32, 6), anchor.x, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0), anchor.y, 1e-5);
    try std.testing.expectEqual(v.Point{ .x = 2, .y = -1 }, drag);
}
```

Save as `wire.zig` and run from the repository root with Zig 0.14.1.

```sh
zig test -j1 --dep tidal -Mroot=wire.zig -Mtidal=src/root.zig
```

- `bounds(view)` encloses the transformed segments. `strokeBounds` adds half the device width on each side. Both include their edges. Reject points outside the box, then check distance inside it. All three queries return `null` for paths with no segments. The example unwraps because this wire has two.
- `nearest` measures Euclidean distance to the **centerline** before rounding the returned point to f32. Distance to the stroke region is `max(0, distance - width / 2)`. For a yes/no hit use `containsStroke`. Apply any clip separately. These tests ignore alpha and antialiasing.
- The first equally close segment wins. Indices start at zero across contours and count explicit closing edges. Moves and implicit fill closures do not count. `t` runs from 0 to 1 along a flattened segment, with 0 for a collapsed segment. Rebuilding a curve with another tolerance can change these indices.
- Singular transforms still allow device queries. If `inverse()` returns `error.InvalidTransform`, skip local editing. For a successful inverse use `apply` for positions and `applyVector` for deltas. Near-singular transforms can magnify rounding errors.

## Call the same queries from your app

All bindings report the nearest point and the distance in **device pixels**. A transform changes where the centerline is drawn. The stroke width remains in pixels. For a cell-based pointer, first [map the pointer into the pane](PANES.md#size-a-drawing-surface).

| Host | Bound a stroke of width 8 | Find the nearest centerline point | Map a drag back to local units |
| --- | --- | --- | --- |
| [C and C++](../include/tidal_pixels.h) | `tidal_pixels_path_bounds(path, &m, 8, &b)` | `tidal_pixels_path_nearest(path, &m, x, y, &hit)` | Check `tidal_pixels_transform_inverse(&m, &inv)` then `tidal_pixels_transform_vector(&inv, dx, dy, out)` |
| [Rust](../bindings/rust/README.md) | `path.stroke_bounds(m, 8.)?` | `path.nearest(x, y, m)?` | `m.inverse()?.apply_vector(dx, dy)?` |
| [Go](../bindings/go/README.md) | `path.Bounds(m, 8)` | `path.Nearest(m, x, y)` | Check `inv, err := m.Inverse()` then `inv.Vector(dx, dy)` |
| [Python](../bindings/python/README.md) | `path.bounds(transform=m, stroke_width=8)` | `path.nearest(x, y, transform=m)` | `m.inverse().vector(dx, dy)` |
| [JavaScript and TypeScript](../bindings/js/README.md) | `path.bounds({ transform: m, thickness: 8 })` | `path.nearest(x, y, { transform: m })` | `m.inverse().vector(dx, dy)` |

With the optional Pixels module, keep transform inputs, outputs and coefficients within ±1,048,576. A singular transform can collapse a path to a point. You can still pick that point, but cannot invert the mapping. The [parity tests](../tests/image_parity.py) include orientation reversal, fractional positions and the RGB output from the same path.
