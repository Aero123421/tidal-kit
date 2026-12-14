# Distinguish a click from a drag

[日本語](GESTURES.ja.md) · [Zig implementation](../src/gesture.zig) · [Binding tests](../tests/gesture_parity.py) · [Try Inspect](INSPECT.md)

In [Inspect](../examples/inspect_view.zig), one click samples the image. A second click zooms at that point. Dragging pans the image. The sample appears on the first release, without a delay to find out whether a second click will arrive.

Keep one `Gesture` per interactive target and publish its **visible, absolute** rectangle when you draw. Route mouse reports to it until the hold ends, even if the pointer leaves the rectangle. Supply keys, focus changes and paste starts too. The classifier has no timer or heap allocations.

```zig
const ui = @import("tidal");
const t = @import("std").testing;

fn mouse(kind: ui.input.MouseKind, x: usize) ui.input.Event {
    return .{ .mouse = .{ .x = x, .y = 3, .kind = kind, .button = .left } };
}

test "zoom on a double click, pan on a drag" {
    var g = ui.Gesture{};
    _ = g.sync(.{ .x = 5, .y = 2, .w = 24, .h = 8 });

    try t.expectEqual(.pressed, g.handle(mouse(.press, 8), 10));
    try t.expectEqual(.clicked, g.handle(mouse(.release, 8), 40));
    try t.expectEqual(1, g.clicks);
    _ = g.handle(mouse(.press, 8), 200);
    try t.expectEqual(.clicked, g.handle(mouse(.release, 8), 230));
    try t.expectEqual(2, g.clicks);

    _ = g.handle(mouse(.press, 9), 900);
    try t.expectEqual(.dragged, g.handle(mouse(.move, 12), 912));
    try t.expectEqual(.released, g.handle(mouse(.release, 40), 940));
    try t.expect(!g.held and g.clicks == 0);
}
```

For actual input, use a monotonic clock in integer milliseconds when each event arrives. For example, start `var clock = try std.time.Timer.start();` once and pass `clock.read() / std.time.ns_per_ms` to `handle`. A frame timestamp can be stale if the application has been idle.

| Result | Action in a custom control |
| --- | --- |
| `pressed` | Save the pointer anchor and a copy of the current model value. `clicks` is provisional. |
| `dragged` | Preview the change relative to the saved anchor. |
| `released` | Finish the drag using the **release coordinates**. A fast drag may deliver no intermediate move. Commit one edit. |
| `clicked` | Read `clicks`. Pick an action that can build on the preceding click, such as selecting a row and then opening its details. |
| `cancelled` | Drop the preview and restore the original value. Check this result from `sync` too. A cancelling key may still be useful to another handler. |
| `ignored` | No update to draw. An unrelated event can continue to another handler. |

The left button starts a gesture. A new cell or a displacement of more than three reported pixels on either axis starts a drag, even if the pointer later returns to the press point. An anonymous release can finish a hold. A **move** with no button cancels it. So do blur, a key, paste start, a change of reporting precision or a new visible rectangle. Use `cancel()` to forget a hold or click series when replacing an item at the same position.

The second or third press must match the cell, modifiers, precision and pixel tolerance of the previous press. The default window from release to next press is 400 ms, inclusive. A fourth press starts over. Set `repeat_ms` to zero to turn off grouping. `slop_px` sets the pixel tolerance. Choose a user preference when available.

## Bindings

| Host | Initialize | Publish bounds | Feed input |
| --- | --- | --- | --- |
| Zig | `var g = ui.Gesture{};` | `g.sync(area)` | `g.handle(ev, now_ms)` |
| C | `tidal_gesture_init(&g, 400, 3)` | `tidal_gesture_sync(&g, &area)` | `tidal_gesture_event(&g, words, pixel, now_ms)` |
| Rust | `Gesture::default()` | `g.sync(area)?` | `g.handle(ev, now_ms)?` |
| Go | `var g tidal.Gesture` | `g.Sync(area)` | `g.Handle(ev, nowMS)` |
| Python | `Gesture()` | `g.sync(x, y, w, h)` | `g.handle(ev, now_ms)` |
| JS / TS | `ui.gesture()` | `g.sync(region)` | `g.handle(ev, nowMs)` |

C uses `tidal_gesture g`. Check for `UINT32_MAX` on an invalid event or rectangle. In Rust use `handle_with_pixels` when you have pixel coordinates. Go accepts an optional pixel argument after the timestamp and returns a result and error. In JavaScript and TypeScript use a nonnegative safe integer such as `Math.floor(performance.now())`. The JS options are `repeatMs` and `slopPx`.

For an ordinary submit button use a [release action](ACCESSIBILITY.md#allow-a-click-to-be-cancelled). For custom RGB graphics use [PaneMap](PANES.md) to convert terminal input to raster coordinates. Provide keyboard equivalents for essential operations. [Inspect](INSPECT.md) supports `+`, `-` and `0` for zoom and fit.
