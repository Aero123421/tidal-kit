# Pick a color from a zoomable image

[日本語](VIEWPORT.ja.md) · [Image panes](PANES.md) · [Python source](../bindings/python/sample_color.py) · [Geometry](../src/viewport.zig)

![A crosshair on a red koi scale at pixel 610,410 in a 4× view. The terminal shows #E94E29 and RGB 233 78 41](sample-color.png)

The [source PNG](../examples/review/desktop.png) is a screenshot of an image editor. The drawing, its menus and sliders are all part of that file. The crosshair, color readout and keyboard controls belong to the Python picker running in Kitty. Try it from a checkout with Zig 0.14.1 and Python.

```sh
zig build native pixels -Doptimize=ReleaseSafe
python3 bindings/python/sample_color.py examples/review/desktop.png
python3 bindings/python/sample_color.py examples/review/desktop.png --at 610 410
```

- **Select** with a click or drag. Each arrow key moves one original pixel. Hold Shift to move ten when the terminal reports modified arrows.
- **Zoom** with the wheel over a detail, or use `+` and `-` at the selection. Press `0` to fit. The top bar shows zoom relative to fit, followed by RGB values when space allows.
- **Enter** restores the terminal and prints one line. Run `color=$(python3 bindings/python/sample_color.py examples/review/desktop.png)` to capture the answer. This needs an attached terminal. **q** or **Esc** cancels with status 1 and no color.
- **Scripts** can pass `--at X Y` without a terminal. The last command prints `#E94E29`. Coordinates start at zero in the top left. Alpha is composited over white in this example.

The picker works over ordinary cells and honors `NO_COLOR`. Its `+` marker and hex readout still work without color. Local terminals with graphics and measured pointer input can select two different pixels in one cell. The [PTY tests](../tests/python_app.py) exercise both paths, including redirection, a click in the margin and a resize while zoomed.

## Match the pointer to the picture

A viewport holds only dimensions, the center in source coordinates and zoom. Keep the source and a reusable output surface separate. The same geometry drives drawing, hit testing and overlays.

1. **Measure the visible pane.** Allocate the output using the bounded raster dimensions from [image metrics](PANES.md). Resize the viewport to this raster. Clear the output, draw the image and present the result with `stretch`. This applies the aspect fit once.
2. **Convert the event.** Save `ui.image.PaneMap.init(area, raster_size)` for the last displayed frame. `map.pointer(mouse, .inside)` converts a press to local raster pixels, using the center of the reported pixel or cell. Use `.clamp` to keep a captured drag on the edge, or `.free` for an offscreen point. If the viewport starts at a nonzero raster offset, subtract it from this result.
3. **Check for a hit.** `pixelAt(u, v)` gives a source pixel or a miss in the margins and outside the view. A drawing clip or an overlapping control can hide part of the picture. Test those first. Read the color from the original image. A reduced picture may blend several neighbors.
4. **Keep annotations attached.** Use `project(x + 0.5, y + 0.5)` for the center of source pixel `(x, y)`. Drag deltas are in raster pixels. Zoom ranges from 1 to 8,192. It keeps the anchor fixed until an edge prevents further scrolling. Resize preserves relative zoom and clamps the center.

## Check the geometry without a terminal

Save this test as `pick.zig` in the checkout. Run `zig test --dep tidal -Mroot=pick.zig -Mtidal=src/root.zig`. It fits a 2 × 1 image into an 8 × 8 surface, checks an untouched margin and zooms around a pointer.

```zig
const testing = @import("std").testing;
const ui = @import("tidal");

test "the right pixel stays selectable under zoom" {
    const data = [_]u8{ 0x18, 0x39, 0x56, 0xe9, 0x4e, 0x29 };
    const src = try ui.image.Image.init(2, 1, &data);
    var storage: [8 * 8 * 3]u8 = undefined;
    const dest = try ui.raster.Surface.init(8, 8, &storage);
    const c = dest.canvas();
    var view = try ui.image.Viewport.init(.{ .w = 2, .h = 1 }, .{ .w = 8, .h = 8 });
    c.clear(0x101419);
    try c.drawView(src, view, 0, 0, .auto, 255);
    try testing.expect(view.pixelAt(.{ .x = 4.5, .y = 0.5 }) == null);
    try testing.expectEqual(@as(u32, 0x101419), dest.image().pixel(4, 0));

    const pane = try ui.image.PaneMap.init(.{
        .x = 4, .y = 2, .w = 8, .h = 8,
    }, view.target);
    const mouse = pane.pointer(.{
        .x = 9, .y = 5, .kind = .press, .button = .left,
    }, .inside).?;
    view.zoomAt(2, mouse);
    const hit = view.pixelAt(mouse).?;
    try testing.expect(hit.x == 1 and hit.y == 0);
    try c.drawView(src, view, 0, 0, .nearest, 255);
    try testing.expectEqual(src.pixel(hit.x, hit.y), dest.image().pixel(5, 3));
}
```

## Translate the operation

| Language | Create | Hit | Paint | Read RGB | Original-size PNG |
| --- | --- | --- | --- | --- | --- |
| Zig | `image.Viewport.init` | `pixelAt` | `raster.Canvas.drawView` | `Image.pixel` | `png.decodeExact` |
| C | `tidal_image_view` | `view_pixel_at` | `draw_view` | `color_at` | `load_png_status` + `TIDAL_PNG_EXACT` |
| Rust | `ImageViewport::new` | `pixel_at` | `draw_view` | `color_at` | `load_png_exact` |
| Go | `NewImageViewport` | `PixelAt` | `DrawView` | `ColorAt` | `LoadPNGExact` |
| Python | `ImageViewport` | `pixel_at` | `draw_view` | `color_at` | `load_png_exact` |
| JS / TS | `source.viewport` | `pixelAt` | `drawView` | `colorAt` | `loadPNGExact` |

For C, initialize with `tidal_pixels_view_init`. Prefix the remaining function names with `tidal_pixels_`. Pass zero width and height bounds with `TIDAL_PNG_EXACT`. The [header](../include/tidal_pixels.h) lists the success and error returns. In JavaScript, use `source.layer(w, h)` for the output to avoid a copy between Wasm instances. Destroy each surface when done.

**Sampling.** Auto averages covered source pixels on reduction and preserves hard pixel edges on enlargement. Choose nearest for a pixel editor or an indexed mask. Choose linear for bilinear interpolation. Alpha modulates paint coverage. Clear the margins explicitly if the picture changes size.

**Limits.** Original-size decoding accepts static, non-interlaced 8-bit PNGs up to 16 MiB, 8,192 per axis and 8,388,608 pixels. It reports an error before replacing the image if it cannot preserve the dimensions. Transparent pixels are flattened onto the chosen background. Supply the same background across languages. The [screenshot inspector](INSPECT.md) also uses this decoder.
