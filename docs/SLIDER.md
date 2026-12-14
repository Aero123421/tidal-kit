# Preview a change before committing it

[日本語](SLIDER.ja.md) · [Timing editor](MOTION.md) · [Slider implementation](../src/slider.zig) · [Tests](../src/slider_test.zig)

When adjusting an opacity or a time range, the displayed result should follow the pointer. A slow background export, a settings write or an undo record can wait for release. Keep the live value in a slider and handle the commit separately.

| Result | What to do |
| --- | --- |
| `preview` | Repaint using the live value. Keep routing motion and release to this slider outside the track. |
| `changed` | Commit after a release, wheel step or key. If the final value matches the last saved value, skip the write. |
| `cancelled` | The starting value has already been restored. Repaint the preview. |
| `ignored` | Leave the control alone. |

## Bind a slider in Zig

The view matches the control ID to the model field. It manages focus, capture, cancellation and drawing. `adjustment` reports intermediate steps. `changed` identifies the control to commit. Save as `opacity.zig`, then run `zig test --dep tidal -Mroot=opacity.zig -Mtidal=src/root.zig` from a checkout.

```zig
const ui = @import("tidal");
const t = @import("std").testing;

test "preview an opacity change and commit one value" {
    const V = ui.view.UI(enum { opacity });
    var view = V{};
    var model = struct { opacity: ui.Slider }{
        .opacity = try ui.Slider.init(100, 35, 10),
    };
    var grid = try ui.Grid.init(t.allocator, 32, 1);
    defer grid.deinit();
    try view.tryDraw(&model, grid.canvas(), V.slider(.opacity, .horizontal), null);

    var saved = model.opacity.value;
    const rail = view.bounds(.opacity).?;
    const press = view.handle(&model, .{ .mouse = .{
        .x = rail.x + rail.w - 1,
        .y = rail.y,
        .kind = .press,
        .button = .left,
    } });
    try t.expect(press.adjustment == .preview and press.changed == null);
    try t.expectEqual(100, model.opacity.value);
    const cancel = view.handle(&model, .{ .key = .{ .code = .escape } });
    try t.expect(cancel.adjustment == .cancelled);
    try t.expectEqual(saved, model.opacity.value);

    const edit = view.handle(&model, .{ .key = .{ .code = .page_up } });
    if (edit.changed == .opacity) saved = model.opacity.value;
    try t.expectEqual(45, saved);
}
```

The three arguments are the maximum step, initial value and page size. Values include both endpoints. For 50 to 2,500 ms, use a maximum of 2,450 and add 50 when reading the value. A page size of zero uses a tenth of the range, rounded up. For a fraction use `slider.fraction()`.

- Left and Down decrement by one. Right and Up increment by one. Shift with an arrow, Page Up and Page Down use a page. Home and End jump to the limits.
- On a track at least two cells long, grab anywhere in the thumb cell. Releasing without moving preserves the exact value. With pixel reporting, the drag starts at the pressed pixel, so even movement within the same cell can change the value. A one-cell track uses the full pixel span for seeking. Without pixel reporting, use the keys or wheel on that track.
- Esc during a drag restores the starting value before a dialog handles Escape. Focus loss, a changed track or a motion report with no button held also cancels the drag. Read the current value after layout to keep adjacent labels in sync.

## Draw a custom track

With `ui.Slider` alone, call `sync(absolute_rect, axis)` before painting the label and custom thumb. For the standard track, `draw(canvas, axis, focused, theme)` synchronizes the clipped rectangle too. Either operation can return `cancelled`. Dispatch keys only to the focused control. After a left press, route subsequent pointer events while `dragging()` is true. Pass focus changes through and call `cancel()` before removing the control or covering it with a dialog.

Use `slider.thumbCell()` to match the standard thumb. It returns a zero-based column from the left or row from the top, relative to the synced track, or `null` for an empty or invalid track. The slider rounds halfway positions toward the maximum before reversing the vertical direction. For example, the midpoint of a four-row vertical track is row 1.

For a two-dimensional control like a curve handle, use [PaneMap](VIEWPORT.md) to place the pointer on the drawing. The [timing editor](../examples/ease_model.zig) retains the starting point and the pointer offset until release. It restores both on cancellation.

| Language | Start here |
| --- | --- |
| [C](../include/tidal.h) | `tidal_slider` and `tidal_slider_event` |
| [Rust](../bindings/rust/README.md#adjust-a-value-with-a-slider) | `Slider::new(100, 35)?` |
| [Go](../bindings/go/README.md#add-a-slider) | `tidal.NewSlider(100, 35)` |
| [Python](../bindings/python/README.md#preview-and-commit-a-slider) | `Slider(100, 35, page=10)` |
| [JavaScript and TypeScript](../bindings/js/README.md#map-pointer-input-and-adjust-a-value) | `ui.slider(100, 35)` and `view(gain, { id: "gain", height: 1 })` |
