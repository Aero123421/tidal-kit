# Add graphics to a terminal app

Use ordinary cells for the controls and information people need in every terminal. A local terminal with the Kitty graphics protocol can also display an RGB image. In a Zig hybrid app both presentations use the same model, keyboard events, clock and cleanup path.

![Paper Tide with a sailboat, waves and wind controls rendered by Tidal Kit](hybrid.jpg)

Try [Paper Tide](../examples/hybrid.zig) or [Studio](../examples/studio.zig) with Zig 0.14.1. Use **Space** to pause, then **M** to switch presentations if the app started in pixel mode. Studio also accepts **1**, **2** and **3** for the three scenes. Press **Q** to quit.

```sh
zig build hybrid
zig build studio -- --cells
zig build studio -- --auto --eco
```

For a local browser preview, open [TidalStudio.html](../TidalStudio.html) from disk. The browser renders through WebAssembly. To export the visible frame as a PNG, press **S** or tap **Help → Save PNG**. A browser preview cannot check terminal protocol support.

## Horizon

`zig build demo` starts a terminal app with three views. All three views fit in 36 × 12 cells. At 21 rows the wave probe adds a time trace. A 100 × 30 terminal shows the full controls and palette. For the clearest colors use an RGB terminal with a font that covers Braille and block elements. No image protocol or icon font is required.

Open [TidalDemo.html](../TidalDemo.html) from disk for an offline preview. The [Wasm bridge](../examples/demo_web.zig) delivers terminal events to the same model through [a test screen](TEST-SCREEN.md). The browser paints the resulting grid with local fonts. **SVG** exports the current grid through the Zig snapshot writer. The terminal and browser can use different fonts, so try your target terminal before shipping. [Build and verify the preview](../playground/README.md#terminal-demo).

[Horizon](horizon.svg) samples a moving surface twice per column. Each cell holds a two-by-four pattern of Braille dots. The white diamond tracks the ninth of fifteen strands at the left dot of the selected column. The readout measures upward displacement from the resting line in dots. Both the [water](../examples/ocean.zig) and the [trace](../examples/demo.zig) evaluate the same function. The right half of the trace can show the future because the wave is simulated.

Click or drag across the sea, or use **A** and **D** to move the probe. **Space** pauses and resumes. **[** and **]** pause and step by a quarter of a second. With `TIDAL_REDUCED_MOTION=1`, Space advances one step. **T** cycles Sundown, Glacier and Orchid. **Tab**, **Shift+Tab** or a click on a tab changes scenes. **Esc** returns to Horizon or quits from there. **Ctrl+C** exits from any scene.

```sh
zig build demo -- --svg > horizon.svg
zig build demo -- --svg 60 24 > horizon-narrow.svg
```

The exporter uses a [test screen](TEST-SCREEN.md) and steps to 2.00 seconds. It writes one standalone SVG to standard output without opening a terminal.

## Orbit

![A rotating trefoil in colored Braille dots. Gaps show which strand is in front at each crossing. The axes on the right follow the knot.](orbit.svg)

Run `zig build demo -- --scene orbit`. Drag the knot to rotate it, or use **A** and **D** to turn and **W** and **S** to tilt in ten-degree steps. Manual rotation freezes time. **R** resets the viewpoint without changing the clock. **Space** resumes from the current angle, or advances one step with reduced motion. Use **[** and **]** to watch a strand pass behind another, one step at a time. The [renderer](../examples/orbit_lab.zig) projects 480 overlapping spheres. It keeps the nearest surface at each dot and leaves a gap around a crossing. The depth buffer spans four dot rows at a time. The axes and angle readouts use the same projection. Try `NO_COLOR=1` to see the silhouette.

## Type

![A glyph map shows 海 occupying columns seven and eight. Its UTF-8 bytes E6 B5 B7 are broken down into prefix and payload bits.](type.svg)

Run `zig build demo -- --scene type`. Click a glyph on the strip or move with **←** and **→**. The [inspector](../examples/type_lab.zig) uses the same [width rules](TEXT-WIDTH.md) as the editor. The ruler counts terminal columns from one. A dot represents a space. Arrows at either end of the strip indicate more text.

The sample includes `海`, which spans two cells and three bytes, and `e` followed by a combining acute accent. Select the accented letter and press **Ctrl+N** to cycle between U+0065 and U+0301. The totals describe the entire glyph. The hex and binary rows describe one scalar at a time. At the end of the line the inspector shows the last glyph.

**Ctrl+U** clears the line. Type or paste a single line of up to 512 UTF-8 bytes. **Ctrl+T** changes the palette while the editor has focus.

```sh
zig build demo -- --scene orbit --svg > orbit.svg
zig build demo -- --scene type --svg > type.svg
```

## Choose a presentation

| Situation | Suggested setup |
| --- | --- |
| Inline question inside an existing CLI | Use `ui.run` and an [inline cell view](TERMINAL.md). |
| Full-screen tool with optional graphics | Use `ui.hybrid.run` in the default `.auto` mode. Supply both drawing methods. |
| Known cell-only environment, SSH or a multiplexer | Use `.cells`. Keep progress, selection and status visible in text. |
| Local terminal known to support the protocol | `.kitty` explicitly opts into direct RGB transfer. For automatic behavior prefer `.auto`. |
| A coding session with images and search | The [Node session guide](AGENT-UI.md) covers file loading, notes and image support. |

Auto mode reads environment hints without sending a query. With a local TTY it recognizes hints from Kitty and Ghostty. SSH, multiplexers, inline output, monochrome and unknown environments normally use cells. The host's terminal configuration can disagree with those hints. Keep a way to force cells.

## Draw the same state twice

From the repository root run `zig build new -- stages`. Replace `stages/main.zig` with the program below and run `zig build test` and `zig build run` in `stages`. Each press of Enter advances a sample build. Esc exits. M switches presentation when available. Nothing invokes a build tool from inside the example.

```zig
const std = @import("std");
const ui = @import("tidal");
const steps = [_][]const u8{
    "1 / 4  Compile", "2 / 4  Test", "3 / 4  Package", "4 / 4  Verify",
};
const hint = "Enter  Next     Esc  Quit";

const Build = struct {
    active: usize = 0,

    pub fn event(self: *Build, ev: ui.input.Event) ui.app.Action {
        if (ev != .key) return .ignore;
        switch (ev.key.code) {
            .escape => return .quit,
            .enter => self.active = (self.active + 1) % steps.len,
            else => return .ignore,
        }
        return .redraw;
    }

    pub fn draw(self: *Build, c: ui.Canvas, _: ui.app.Frame) void {
        c.clear(.{});
        _ = c.text(0, 0, steps[self.active], .{ .fg = 0x73ebcf });
        _ = c.text(0, 2, hint, .{});
    }

    pub fn drawPixels(self: *Build, c: ui.raster.Canvas, _: ui.hybrid.Frame) !void {
        c.clear(0x101723);
        const width: f32 = @floatFromInt(c.surface.w);
        const track = ui.raster.Rect{ .x = 16, .y = 52, .w = @max(0, width - 32), .h = 8 };
        var bar = track;
        const filled: f32 = @floatFromInt(self.active + 1);
        bar.w *= filled / steps.len;
        c.rect(track, 4, 0x384661, 255);
        c.rect(bar, 4, 0x73ebcf, 255);
        _ = ui.typeface.text(c, 16, 12, steps[self.active], .{ .size = 24, .bold = true });
        _ = ui.typeface.text(c, 16, 76, hint, .{ .size = 15 });
    }
};

pub fn main() !void {
    var build = Build{};
    try ui.hybrid.run(std.heap.page_allocator, &build, .{
        .toggle_key = 'm',
        .app = .{ .terminal = .{ .standalone = true, .focus = true } },
    });
}

test "both presentations show the second step" {
    var build = Build{};
    var screen = try ui.testing.init(std.testing.allocator, &build, 36, 5, .{});
    defer screen.deinit();
    _ = screen.step(0);
    _ = screen.press(.enter);
    _ = screen.step(0);
    try screen.expectContains("2 / 4  Test");

    var buffers = ui.hybrid.Buffers{};
    defer buffers.deinit(std.testing.allocator);
    _ = try buffers.resize(std.testing.allocator, 320, 112);
    const surface = buffers.surface();
    try build.drawPixels(surface.canvas(), .{
        .clock = .{ .seconds = 0, .focused = true, .last = .{} },
        .cells = .{ .w = 36, .h = 5 },
        .scratch = buffers.scratch(),
    });
    const image = surface.image();
    try std.testing.expectEqual(@as(u32, 0x73ebcf), image.pixel(120, 55));
    try std.testing.expectEqual(@as(u32, 0x384661), image.pixel(200, 55));
}
```

The screen test uses the app’s real event handler. The RGB check draws that same state into a caller-owned buffer. One sample is inside the filled half of the track, the other in the remaining half. [The terminal tests](../tests/studio.py) cover resizing, cleanup and switching on a live byte stream.

## Keep the two views consistent

- Use one source of truth for the active item, timers and work queue. Changing mode can invalidate geometry. Clear transient pointer captures in an optional `modeChanged(mode: ui.hybrid.Mode) void` method. [Paper Tide](../examples/hybrid.zig) demonstrates this pattern.
- Cell positions start at the top left. Raster coordinates use pixels. A pointer callback receives a cell event and an approximate pixel position at the cell’s center. Keep hit areas comfortably larger than a cell.
- The [built-in font](../src/typeface.zig) covers a small Latin repertoire. Use a font that covers the scripts you need or let the terminal render the text. Keep the [license and notices](../NOTICE) when redistributing.
- Use `frame.clock.reduced_motion` in pixel mode and `frame.reduced_motion` in cell mode. For streams and background work, use [worker notifications](WORKERS.md). Time-based animation can remain off while data still arrives.

## Budget memory and output

A surface uses three bytes per pixel. The [hybrid backend](../src/hybrid.zig) keeps a second buffer for scratch work. At its default 960 × 640 limit that pair needs at most 3,686,400 bytes. The app, renderer and terminal use additional memory. Treat the canvas and scratch slice as borrowed only during the current draw.

At native pixel resolution the presenter can send changed tiles only. If the terminal has to enlarge a capped raster, interpolating independent images can darken the edges between tiles. The hybrid backend sends a single placement in that case and when the pixel metrics are unknown. A changed picture then requires resending the entire image. An unchanged frame still produces no pixel data. A change in display density can switch between these paths even when the grid stays the same size.

For frequent updates try `.compress = true` or set `.bytes_per_second` as a soft budget. A single frame can exceed it. Lower `.limit` and `.max_pixel_fps` to reduce bandwidth further. Studio exposes `--compress`, `--budget`, `--fps` and `--eco`. Use `zig build studio -- --help` for the exact options.

To build a custom control, try [drawing and selecting paths](VECTOR.md) or [sharing a gradient across a gauge and legend](PAINTS.md).

For lower-level control see the [presenter implementation](../src/presenter.zig), [C pixel header](../include/tidal_pixels.h) and the Japanese guides to [raster drawing](RASTER.md), [fonts](TYPEFACE.md) and [placement](PRESENTER.md).
