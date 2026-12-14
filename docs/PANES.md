# Text and pixels in the same window

[日本語](PANES.ja.md) · [Screenshot inspector](INSPECT.md) · [Zoom and color picking](VIEWPORT.md) · [Raster drawing](RASTER.md) · [Terminal transport](PRESENTER.md)

Keep a filename, an editable command and its shortcuts in terminal cells. Give the rectangle between them to an RGB picture. The same draw function can produce a portable block preview in a log viewer, a high-resolution chart on a local Kitty terminal or a text snapshot in a test.

![A sample walking map with a movable divider between two route revisions, surrounded by ordinary terminal text](inspect.png)

For a pane with proportional type, see [Label proof](LABELS.md). It maps pointer coordinates to source pixels, shows a text ruler in a cell terminal and exports a clean PNG without the guides.

## Start with a borrowed image

This complete Zig app reads a local PNG once. Its dimensions stay independent of the window. Resizing changes only the destination. Use the [Zig starter](STARTERS.md) and replace its main file. Put a static 8-bit PNG named `preview.png` in the app directory.

```zig
const std = @import("std");
const ui = @import("tidal");

const Preview = struct {
    photo: ui.image.Image,

    pub fn event(_: *Preview, ev: ui.input.Event) ui.app.Action {
        if (ev == .key and (ev.key.code == .escape or
            (ev.key.code == .char and ev.key.cp == 'q'))) return .quit;
        return .ignore;
    }

    pub fn draw(self: *Preview, c: ui.Canvas, frame: ui.app.Frame) void {
        const bg = 0x10242e;
        c.clear(.{ .bg = bg });
        _ = c.text(1, c.h -| 1, "Preview    q quit", .{ .fg = 0xffd075, .bg = bg });
        const pane = c.view(.{ .w = c.w, .h = c.h -| 1 });
        frame.image(pane, self.photo, .{ .background = bg });
    }
};

pub fn main() !void {
    const a = std.heap.page_allocator;
    const file = try std.fs.cwd().readFileAlloc(a, "preview.png", 16 * 1024 * 1024);
    defer a.free(file);
    var bitmap = try ui.png.decode(a, file, .{ .background = 0x10242e });
    defer bitmap.deinit(a);
    var model = Preview{ .photo = bitmap.image() };
    try ui.panes.run(a, &model, .{ .app = .{ .terminal = .{ .standalone = true } } });
}
```

Use `ui.run` for a cell-only app, or set `.protocol = .cells` in the last call. Standalone mode opts a single foreground CLI into POSIX signal handling. Omit it in an application that already owns its signals.

## Size a drawing surface

Call `frame.measureImage(pane)` during draw, after layout and before painting. An empty view returns `null`. Allocate a working surface of **raster_w × raster_h** and reuse it until these dimensions change. Draw in those coordinates and pass `.fit = .stretch` to `frame.image`. The recommended raster tracks the shape of the pane so the terminal scales both axes together. Use contain or cover for an existing image with a different aspect ratio.

| Target kind | Display size in pixels (`w`, `h`) | Raster size before limits |
| --- | --- | --- |
| `.measured` | A share of the reported terminal pixels | Display size |
| `.estimated` | 8 × 16 per cell | Display size |
| `.cells` | Nominal 8 × 16 per cell | 4 × 8 samples per cell |

Each raster stays within 4,096 per axis and 1,048,576 pixels. The display dimensions may be much larger. On a 10 × 3 cell-only pane, draw to a 40 × 24 raster. On a measured pane with 10 × 21 pixel cells, draw to 100 × 63. Recheck each frame even when the **cell** dimensions stay the same. A change in font size can affect the pixel dimensions. Measurement never reserves a slot, sends a terminal query or guarantees a placement.

See the [Zig inspector](../examples/inspect_view.zig), [Rust chart](../bindings/rust/examples/pixels.rs) and [Go chart](../bindings/go/cmd/pixels/main.go). The shorter `frame.pixelSize(pane)` query gives only the unbounded display dimensions and returns `null` on cell screens. The C method is `tidal_measure_image`. Rust and Python use `measure_image`, Go uses `MeasureImage`, and JS and TypeScript use `measureImage` on the screen or region.

![Go chart in a 57-column Kitty window with a round selection marker and a time scale](go-chart.png)

## Pick a host

All paths accept tightly packed, top-to-bottom RGB24. There are three bytes per pixel, in red, green, blue order. Keep the bytes valid through the draw call. A raster library is optional when your app already has pixels.

| Application | Request automatic graphics | Draw in the frame |
| --- | --- | --- |
| [Zig](../examples/inspect_view.zig) | `ui.panes.run(a, &model, .{})` | `frame.image(pane, photo, .{})` |
| [C11](../include/tidal.h) | After resizing on each DRAW, call `tidal_app_images(app, ctx, TIDAL_IMAGES_AUTO)` | `tidal_draw_rgb` |
| [Rust](../bindings/rust/examples/pixels.rs) | Return `ImageProtocol::Auto` from `App::image_protocol` | `ui.draw_rgb(area, &rgb, w, h, ImageOptions::default())?` |
| [Go](../bindings/go/cmd/pixels/main.go) | Return `tidal.ImagesAuto` from `ImageProtocol()` | `ui.DrawRGB(area, rgb, w, h, tidal.ImageOptions{})` |
| [Python](../bindings/python/preview.py) | `App(images="auto")` | `ui.draw_rgb(data, w, h, x, y, cols, rows)` |
| [JavaScript and TypeScript](../bindings/js/README.md) | Pass `images: "auto"` to `runApp` | `ui.drawRGB(w, h, bytes, { x, y, width, height })` |

The usual app loops default to cells. The separate Zig entry point `ui.panes.run` defaults to automatic selection. Use the pixel package for gradients, antialiased paths, proportional type and alpha compositing. A PNG decoded to RGB is already flattened against its chosen background.

## What happens on each draw

1. **Lay out in cells.** The destination is clipped to the grid before fitting. Contain preserves the entire source with padding. Cover crops to fill. Stretch fills both axes independently.
2. **Draw back to front.** Reissue every visible image on each draw. Paint menus, labels and tooltips last. The runtime keeps the image visible around them and restores it when the overlay closes.
3. **Let the app present.** The runtime retires stale placements, reuses unchanged image IDs and restores the text cursor. The native backend can update just the dirty tiles when exact cell edges and device pixels align. No image changes and no cell changes produce no output. Keep image draw order stable to minimize retransmission.
4. **Test portable output.** Headless screens use cells. In the bindings, [plain and SVG snapshots](SNAPSHOTS.md) during a queued draw preview panes as cells. The presenter can still send the original graphics. A direct render commits the cell version. After a graphics present the grid has only the text layer. Use the original RGB buffer or `ui.png.encode` for pixel assertions.

Sources accept up to 8,192 pixels per axis and 16,777,216 pixels total. A frame can promote up to eight pictures. Each transfer is bounded to 4,096 per axis and 1,048,576 pixels. An image may be resampled or scaled by the terminal. Scaled placements keep an exact cell fallback for at most 65,536 cells per pane. Larger previews, over-budget placements and failed staging allocations use cells. Staging memory is retained per slot until the surface is destroyed. The limit applies to transferred pixels, independent of how much memory the application allocates.

## Text over an image

![Inspect shows keyboard help while the trail and contour lines stay sharp outside the panel](inspect-help.png)

Press **?** in [Inspect](INSPECT.md). The panel covers a rectangle of terminal cells. Four pieces of the map remain visible. On Kitty the panel changes which parts of a stored image the terminal displays. [SIXEL](SIXEL-PANES.md) sends each visible crop with the same palette as the full map. Changing just the text inside a fixed opaque panel normally requires no graphics commands.

The runtime merges matching horizontal runs in adjacent rows. It can place up to 16 visible rectangles per picture when the **transferred bitmap** has a whole number of pixels per cell on both axes. This can differ from your original image after fitting. If the cuts would split a source pixel or need more rectangles, that picture uses cells for the current frame. Completely hidden pictures are retired. A Zig dialog's dim layer tints ordinary text cells and leaves reserved pictures alone. To tint an image, change the RGB before drawing it.

## When to use a protocol

| Choice | Behavior |
| --- | --- |
| Cells | Area-filtered quadrant blocks by default. Half blocks prioritize fast updates. Mono uses a brightness ramp. The result participates in the ordinary terminal diff. |
| Auto | Checks local TTY and environment hints for Kitty and Ghostty. SSH, multiplexers, unknown terminals and nonempty `NO_COLOR` select cells. It sends no capability queries. |
| Kitty | Explicitly select a known-compatible terminal. Forced graphics require a full-screen session on standard input and output. Monochrome still uses cells. |
| [SIXEL](SIXEL-PANES.md) | Explicit full-screen selection on a compatible terminal. Requires the actual cell dimensions and six pixels below the image. The example above reserves one row for its label. |

An application can override the color mode. Set it **before drawing images**. Without measured screen pixels the Kitty backend estimates an 8 × 16 cell. Pixel aspect can differ with terminal fonts. Check [supported terminals](PLATFORMS.md) before forcing graphics. For an explicit full-screen RGB presenter, see [graphics](GRAPHICS.md).

## Try both paths

```sh
zig build inspect -Doptimize=ReleaseSafe
zig build inspect -Doptimize=ReleaseSafe -- --images=cells
```

The sample draws its place names in terminal cells when fine lettering would otherwise disappear. File comparisons display your pixels unchanged apart from fitting and the inspection cursor.

![Portable cell version of the same walking map with text labels](inspect-cells.png)
