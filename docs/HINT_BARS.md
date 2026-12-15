# Design a shortcut bar

[日本語](HINT_BARS.ja.md) · [Inspect source](../examples/inspect_view.zig) · [One-row hints](HINTS.md) · [Keyboard access](ACCESSIBILITY.md)

In [Inspect](INSPECT.md), the arrows beneath the map echo the arrows on its divider. That first phrase gets the accent color. Every other key uses ordinary terminal lettering. Keeping the guide to one row leaves the rest of the window for the map.

Keep **? Help** and **q Quit** at the right edge. As the pane shrinks, remove whole hints in order of importance. Zoom still works when its hint has moved into Help. When Help is open, the row shows only **Esc Close** and **q Quit**.

Try editing the layout before writing code. Open this checkout's [TidalKit.html](../TidalKit.html) locally, choose **Shortcut bar** and focus the preview. Use **Space**, **→** and **0**, or click their labels. Change the width and copy the Node example for that configuration. This guide describes the source checkout. The v2.0.0 download predates these APIs.

## Keep a click attached to its command

This test draws a file picker's last row twice. At 40 columns all three entries fit. At 12, `Enter Open ?` uses the entire row. A click on **Open** must invoke the same command in both layouts.

```zig
const std = @import("std");
const ui = @import("tidal");

const Command = enum { open, help };
const Footer = ui.hints.Controller(Command);
const actions = [_]Footer.Action{
    .{ .key = "↑↓", .label = "Move" },
    .{ .id = .open, .key = "Enter", .label = "Open", .priority = 2 },
    .{ .id = .help, .key = "?", .label = "Help", .compact = "", .priority = 1 },
};
const options = ui.hints.BarOptions{
    .theme = ui.design.preset(.harbor),
    .primary = 1,
    .trailing = 2,
    .padding = 1,
};

test "an action moves with its label" {
    var grid = try ui.Grid.init(std.testing.allocator, 40, 6);
    defer grid.deinit();
    var footer: Footer = .{};
    for ([_]usize{ 40, 12 }) |width| {
        const row = grid.canvas().view(.{ .y = 5, .w = width, .h = 1 });
        const bar = try footer.draw(row, &actions, options);
        const open = bar.slots[1].label;
        const x = row.ox + open.x;
        const y = row.oy + open.y;
        const down = footer.handle(.{ .mouse = .{
            .kind = .press,
            .button = .left,
            .x = x,
            .y = y,
        } });
        try std.testing.expect(down.consumed and down.activated == null);
        const up = footer.handle(.{ .mouse = .{
            .kind = .release,
            .button = .none,
            .x = x,
            .y = y,
        } });
        try std.testing.expect(up.activated == .open);
    }
}
```

Keep `footer` in the application model. Call `draw` each frame. Pass each event to `footer.handle` before routing it to the pane underneath.

- In a [screen test](TEST-SCREEN.md), draw the frame and call `try screen.clickId(&footer, .open);`. For a specific cell, `footer.bounds(.open)` returns the first visible, enabled hit area in screen coordinates. It returns `null` while unfocused, after invalidation or when no such action fits.
- Dispatch `activated` through the same code as the keyboard command. Honor `consumed` to avoid handling a click twice. Request a frame on `redraw`, including when a drag leaves a target.
- In this controller, the displayed key is text. To bind Enter and **?** in the same declaration as their labels, use [scoped shortcuts](SHORTCUTS.md). Omit `id` for a legend like **↑↓ Move**. It has no pointer action.
- Call `invalidate()` when hiding the bar or replacing its commands. Forward resize and focus changes. A press alone never executes a command.
- For a [composed screen](COMPONENTS.md), use `V.hintBar(&options, &actions)` with `V = ui.view.UI(Command)`. With `.mouse = true` and `.hover = true` in the terminal options, pointing at an enabled action underlines its key. The view activates it on release and keeps keyboard focus in the editor.

## Give omitted actions a place in Help

Use the same `actions` array in the footer and the help pane. The bar can compress **? Help** to **?**. The guide keeps the full label and the original order, including actions omitted from the bar. Try **F1** in [Preferences](PREFERENCES.md). While a name is invalid, the **Ctrl+S** key dims and its explanation stays readable.

Add this test to the example above. The pane has room for two of the three actions. Page Down brings back the full **Help** caption.

```zig
test "a two-row guide restores the full help caption" {
    var grid = try ui.Grid.init(std.testing.allocator, 24, 4);
    defer grid.deinit();
    const pane = grid.canvas().view(.{ .x = 2, .y = 1, .w = 20, .h = 2 });
    var help = ui.hints.GuideOptions{};
    const first = try ui.hints.guide(pane, &actions, help);
    try std.testing.expectEqual(2, first.end);
    try std.testing.expectEqual(3, first.total_rows);

    const event = ui.input.Event{ .key = .{ .code = .page_down } };
    if (try ui.hints.scrollGuide(&help, ui.data.area(pane), &actions, event)) {
        const last = try ui.hints.guide(pane, &actions, help);
        try std.testing.expectEqual(actions.len, last.end);
        try std.testing.expectEqual('?', pane.get(0, 1).cp);
        try std.testing.expectEqual('H', pane.get(last.label_x, 1).cp);
    } else return error.UnhandledPageDown;
}
```

Keep `help` in your model. Call `measureGuide(width, 0, &actions, help)` for the height of the full list. After drawing, `first.item..end` is the visible range and `rows` is the number of cells used vertically. A long chord can sit above its own caption while shorter keys stay aligned. `label_x` is the local column for aligned captions. Zero stacks them all.

While help is open, route input to it first. `scrollGuide` handles plain ↑, ↓, Home, End, Page Up, Page Down and vertical wheel presses inside the absolute rectangle. It updates `help.first` on each event, even if several arrive before the next frame. Close the guide separately. Actions listed inside it are read-only.

For a different host, pass the returned `next`, `previous` or page position into another measurement at the current size. Keep the pair of item and line. A single tall action can occupy several pages. Preserve your position while the pane has no width or height.

| Example | Measure and draw |
| --- | --- |
| [C](C.md#show-the-commands-missing-from-the-footer) | `tidal_hint_guide` with NULL or a live context |
| [Rust](../bindings/rust/README.md#show-shortcuts-omitted-from-the-footer) | `measure_hint_guide`, `ui.hint_guide` |
| [Go](../bindings/go/README.md#show-the-shortcuts-that-did-not-fit) | `MeasureHintGuide`, `s.HintGuide` |
| [Python](../bindings/python/README.md#page-through-full-shortcut-labels) | `measure_hint_guide`, `ui.hint_guide` |
| [JS and TS](../bindings/js/README.md#show-all-shortcuts-in-a-help-pane) | `ui.measureHintGuide`, `ui.hintGuide` |

## Pick a layout

Keep a toggle under the pointer. For `P Play` and `P Pause` in the first position, set `.reserve = &.{7}`. Both captions then leave the next command in the same column. The spare cell after Play stays outside its hit area. Give preferred widths in cells, before padding, in item order. Zero and omitted entries use their natural size. The whole group of reservations yields when needed to fit the text.

If the keys and labels run together at narrow widths, set `.keep_gap = true` and `.gap = 2`. This reserves two cells between neighboring commands even if a less important action has to move to another row or disappear. The first test above then shows only **Enter Open** at 12 columns. Give **Help** a higher priority to keep it instead. The setting is `keepGap: true` in JS and TypeScript, `KeepGap: true` in Go, `keep_gap` in Rust and Python, and `options.overrides |= TIDAL_HINT_KEEP_GAP` in C. A gap of zero requests the default two cells.

| `variant` | Useful for | Space to reserve |
| --- | --- | --- |
| `.minimal` (default) | A continuous line beneath a document or map | One row |
| `.keycaps` | Distinguishing keys from translated labels | One row |
| `.segmented` | Separating modes on a shared background | One row, with `│` between commands when it fits |
| `.floating` | A local group inside a larger pane | At least three rows and three columns for a border |
| `.toolbar` | Short labels below their keys | Two rows per line |

Set `.wrap = true` to use more of the supplied rows. A toolbar shorter than two rows or a floating group without room for its border uses keycaps. Read `bar.variant` and `bar.frame.h` for the result. The painter fills the width of those rows. Clear the old area if the bar shrinks or disappears.

- **Order.** `primary` accents one command. `trailing` starts a right-aligned group. Both refer to original zero-based indices. Without `trailing`, use `alignment` for the whole group.
- **Fit.** Higher `priority` wins, then source order. Omit `compact` to require the full caption, supply a shorter one, or use `""` to allow only the key. Whole items disappear when they cannot fit. Leave a way to find hidden commands.
- **Spacing.** `padding` belongs to the clickable item. `gap` and `separator` sit between items and ignore clicks. Spacing shrinks before labels. An empty separator suppresses the divider. For variable-width text measure terminal cells, including wide characters.
- **Appearance.** Start with `ui.design.preset(.harbor)`, `.paper` or a [high-contrast theme](ACCESSIBILITY.md#choose-a-palette). Override `key`, `label`, `surface` and `divider` with complete styles. Use `selected` for a persistent mode, `focused` for keyboard location and `pressed` for the duration of a press. Disable unavailable actions with `.disabled = true`. Test with `NO_COLOR=1`.

## Change the colors without changing input

Add this to the same Zig file. Keep the controller and action IDs. Explicit key and label styles keep their ink even on the primary action, which uses bold type. The same click still works on the caption. See [Inspect](../examples/inspect_view.zig) for one accent on a continuous background.

```zig
test "give keys their own background" {
    var grid = try ui.Grid.init(std.testing.allocator, 48, 1);
    defer grid.deinit();
    var footer: Footer = .{};
    var look = options;
    const paper = ui.design.preset(.paper);
    look.theme = paper;
    look.variant = .keycaps;
    look.key = .{ .fg = paper.bg, .bg = paper.accent, .attrs = .{ .bold = true } };
    look.label = .{ .fg = paper.fg, .bg = paper.bg };
    look.gap = 3;

    const row = grid.canvas();
    const bar = try footer.draw(row, &actions, look);
    const enter = bar.slots[1];
    try std.testing.expect(row.get(enter.key.x, 0).style.bg == paper.accent);
    try std.testing.expect(bar.hit(enter.label.x, 0) == 1);
}
```

## Own the painting or routing

For a custom event loop, call `ui.hints.measureBar(width, height, items, options)` or paint with `ui.hints.bar(canvas, items, options)`. Both take `ui.hints.Item` values. The returned `BarLayout` owns its geometry. `slots[i]` gives the bounds, key, label, keycap and separator for original item `i`. Hidden items have empty bounds. `bar.hit(x, y)` expects **local cells** and skips disabled items. An informational entry has no ID at this level, so the host decides which hits are actionable.

To add antialiased type on a graphics terminal, keep a `ui.hint_pixels.Painter` in your app. In the draw callback call `painter.presentActions(allocator, frame, row, &footer, &actions, options)` instead of `footer.draw`. Plain items use `painter.present`. Call `painter.deinit(allocator)` at shutdown. The painter draws text cells first and uses their geometry for the optional image. A missing glyph, a tiny font, an unavailable image protocol or a failed image allocation leaves the cells usable. For an existing RGB canvas, `ui.hint_pixels.bar` returns a layout with pixel hit testing. See [font fallback](LABELS.md).

Call the painter on every frame, even when only the content above it moves. It reuses the last image of an unchanged bar while updating text cells and hit areas. If you provide a glyph callback, it reads the masks again on each frame so in-place edits appear immediately.

## Port the same layout

| Host | Measure and draw |
| --- | --- |
| [C](../tests/bar_terminal/main.c) | [`tidal_hint_bar`](../include/tidal.h), [`tidal_pixels_hint_bar`](../include/tidal_pixels.h) |
| [Rust](../bindings/rust/README.md#wrap-shortcuts-across-rows) | `measure_hint_bar`, `Tidal::hint_bar` |
| [Go](../bindings/go/README.md#wrap-shortcuts-across-rows) | `MeasureHintBar`, `Canvas.HintBar` |
| [Python](../bindings/python/README.md#style-and-wrap-shortcuts) | `measure_hint_bar`, `ui.hint_bar` |
| [JavaScript and TypeScript](../bindings/js/README.md#wrap-shortcuts-across-rows) | `measureHintBar`, `ui.hintBar` |

Use up to 64 items and 8,192 cells per axis. In C, zero-initialize `tidal_hint_bar_options`. Optional indices and explicit padding are stored as the value **plus one**. Pass a null context to measure. Placements are local to the area. The C interface accepts up to 1 MiB of UTF-8 including the separator and returns `UINT32_MAX` on invalid input. Use bindings and libraries from the same checkout. [Interaction tests](../tests/interaction_parity.py) exercise one layout across all hosts.
