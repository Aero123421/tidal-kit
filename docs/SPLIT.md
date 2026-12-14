# Resize two panes

A list of results needs room for filenames. A preview needs room for the content. Give each pane a minimum, decide which one matters on a small screen and let the person using the app move the divider.

Use [`ui.layout.split`](../src/layout.zig) for a fixed arrangement, including more than two tracks. Use [`ui.Split`](../src/split.zig) for a pair that remembers the user's adjustments. Each divider owns a small value. It holds no pointers to the canvas, and there is nothing to free.

## Check the behavior without a terminal

In this example the first pane needs 8 columns and the second needs 12. The divider takes one column. At 20 columns the preview gets the entire area. At 41 columns both panes come back with the user's preference intact.

```zig
const std = @import("std");
const ui = @import("tidal");

test "keep the preview on narrow screens" {
    const t = std.testing;
    var grid = try ui.Grid.init(t.allocator, 50, 12);
    defer grid.deinit();

    var split = ui.Split{};
    const options = ui.Split.Options{
        .min_first = 8,
        .min_second = 12,
        .initial_percent = 40,
        .narrow = .second,
    };
    const body = grid.canvas().view(.{ .x = 5, .y = 2, .w = 41, .h = 10 });
    const panes = split.views(body, options);
    ui.widgets.label(panes.first, "Files", .left, .{});
    panes.divider.fill(panes.divider.bounds(), '│', .{ .fg = 0x62cebd });
    ui.widgets.label(panes.second, "Preview", .left, .{});
    try t.expectEqual(16, panes.first.w);
    try t.expectEqual(21, panes.divider.ox);

    const step = ui.input.Event{ .key = .{
        .code = .right, .mods = .{ .shift = true },
    } };
    try t.expect(split.handle(step, true));
    try t.expectEqual(21, split.views(body, options).first.w);
    const small = body.view(.{ .w = 20, .h = body.h });
    const single = split.views(small, options);
    try t.expectEqual(0, single.divider.w);
    try t.expectEqual(20, single.second.w);
    try t.expectEqual(21, split.views(body, options).first.w);
}
```

Keep `split` in the model. Call `views` in every draw, even when the area shrinks to zero. Each returned canvas is clipped to its pane. Paint the divider with a line, a color or a grab handle. For rectangle-only layout, call `split.layout(absolute_rect, options)`. Set `.axis = .vertical` to stack the panes with a one-row divider. A change in area or constraints cancels an active drag.

## Route input

Enable `.terminal.mouse = true` in the app loop for pointer input. Give the divider a keyboard focus stop or an explicit resize command. Show which keys move it and paint the focused divider distinctly. If it disappears, move focus to the remaining pane. Keep the original model for a hidden pane so selection and edits survive.

Call `split.handle(event, divider_focused)` before handling the event in the content. A true result consumes the event and requests a redraw. Forward pointer events in **absolute grid coordinates**, including motion and release after a drag leaves the divider. With nested splits, route captured input to the divider that started the drag first. On opening a modal call `split.cancel()` to abandon the drag.

| Input | Effect |
| --- | --- |
| Left press and drag | Move the divider, respecting both minima. Release commits. |
| Esc during a drag | Restore the previous position. |
| Movement with no button held | Restore the previous position if a release went missing. An explicit release without a button name still commits. |
| Focus loss or start of paste | Roll back the drag. The event continues to other controls. Redraw if the indicator was active. |
| Left and Right, or Up and Down | With focus, move one cell along the split axis. Hold Shift to move five. |
| Home or End | With focus, jump to the nearest permitted edge in that direction. |
| Enter with focus, or middle click on the divider | Reset to the initial percentage. |

To save a preference, read `split.position` after the drag ends. A value of 5250 represents 52.5% of the usable width or height, excluding the divider. Zero follows the initial percentage. Call `split.setPosition(saved)` before drawing the new session. Only the preference belongs in the settings file.

## Use the same controller from another language

| Language | Layout and input |
| --- | --- |
| [C11](../tests/split.c) | Zero-initialize `tidal_split`, call `tidal_split_layout` and `tidal_split_event`. The output order is first, divider, second. |
| [Go](../bindings/go/README.md#resize-two-panes) | `var split tidal.Split`, then `split.Layout(area, options)` and `split.Handle(event, focused)`. |
| [Rust](../bindings/rust/README.md#resize-two-panes) | `Split::default()`, then `split.layout(area, options)?` and `split.handle(event, focused)`. |
| [Python](../bindings/python/README.md#resize-a-pair-of-panes) | `Split()`, then `split.layout(area, min_first=8, min_second=12)` and `split.handle(event, focused=True)`. |
| [JavaScript and TypeScript](../bindings/js/README.md#resize-two-panes) | `new Split()`, then `split.layout(region, options)` and `split.handle(event, focused)`. The three results are drawable regions. |

All bindings use the same Zig controller. The C and WebAssembly entry points validate the rectangle and options before changing the previous layout. Match the bindings, header and runtime from the same SDK build.
