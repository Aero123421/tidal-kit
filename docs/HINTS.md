# Fit keyboard hints on one row

[日本語](HINTS.ja.md) · [Custom shortcut bars](HINT_BARS.md) · [Wrapping buttons](FLOW.md) · [Key handling](ACCESSIBILITY.md) · [Working example](../examples/ease_paint.zig)

A footer inside a split pane may have only ten columns. The last thing someone needs is a clipped shortcut such as `Ctrl+`. Give each action a key, a label and an optional shorter label. Tidal fits complete actions in the available cells.

| Columns | Result for the example below |
| --- | --- |
| 4 | `F2 ?` |
| 10 | ` F2 保存 ?` |
| 14 | `F2 保存 ? help` |
| 28 | `Ctrl+E export F2 保存 ? help` |

```zig
const std = @import("std");
const ui = @import("tidal");

test "keep the save key and its hit area together" {
    const t = std.testing;
    var grid = try ui.Grid.init(t.allocator, 12, 3);
    defer grid.deinit();
    const row = grid.canvas().view(.{ .x = 1, .y = 2, .w = 10, .h = 1 });
    const items = [_]ui.hints.Item{
        .{ .key = "Ctrl+E", .label = "export" },
        .{ .key = "F2", .label = "保存", .compact = "", .priority = 3 },
        .{ .key = "?", .label = "help", .compact = "", .priority = 2 },
    };
    const options = ui.hints.Options{ .gap = 1, .alignment = .right };
    const measured = try ui.hints.layout(row.w, &items, options);
    const bar = try ui.hints.draw(row, &items, options);
    try t.expectEqualDeep(measured.spans(), bar.spans());
    try t.expectEqual(2, bar.shown);
    try t.expect(bar.hit(0) == null);
    try t.expect(bar.hit(1) == 1);
    try t.expect(bar.hit(8) == null);
    try t.expect(bar.hit(9) == 2 and bar.spans()[2].compact);
}
```

## Control what stays visible

1. Give the most important actions the highest priorities, from 0 to 255. Ties favor earlier entries. A long action that cannot fit leaves room for the next one.
2. Omit `compact` to require the full label. Use `.compact = "CSS"` to shorten `Enter export CSS` to `Enter CSS`. Use `.compact = ""` only where the key on its own is meaningful. Empty or blank keys hide their entry without renumbering the others.
3. Tidal reserves the shortest permitted versions first, restores full labels by priority, then increases the one-cell gaps up to `gap`. The default is two cells. The order on screen always matches the source order.

Use `ui.hints.Options.themed(theme)` for bold keys and muted labels. Set `key` and `label` to explicit styles for custom colors. Drawing replaces the first row of a [clipped view](CANVAS.md). Other rows stay intact. Reserve space for persistent status first, as the [multi-select picker](../src/multi_picker.zig) does for checked and hidden counts.

## Handle a click

When a shortcut sits beside a text field, use a [pointer-only target](ACCESSIBILITY.md#keep-typing-after-a-click) for its visible span. Keep the shortcut available from the keyboard even when the footer is too narrow to show it.

The bar reports geometry. Your app handles the keys, validates the current action and owns pointer capture. A hidden hint has width zero. Check the mouse row and bounds first. Subtract the view's absolute origin from the mouse column before calling `hit`. Save the original item ID and span on press. Pass the index as `pressed` for feedback. Commit only after a release over that same action. Cancel on movement of the target, focus loss, a different key or a replaced model. Grouped hints such as `1–6 preset` can remain keyboard-only.

A row accepts up to 64 items. The native and Wasm interfaces accept up to 1 MiB of UTF-8 across all labels and keys. A screen can be at most 8,192 columns wide.

| Host | Measure | Draw |
| --- | --- | --- |
| [Zig](../src/hints.zig) | `ui.hints.layout` | `ui.hints.draw` |
| [C and C++](../tests/interaction_parity/main.c) | `tidal_hints` with a null context | `tidal_hints` with a live context |
| [Rust](../bindings/rust/README.md#fit-shortcuts-to-a-footer) | `layout_hints` | `ui.hints` |
| [Go](../bindings/go/README.md#fit-shortcuts-on-one-row) | `tidal.MeasureHints` | `screen.Hints` |
| [Python](../bindings/python/README.md#fit-keyboard-shortcuts-in-one-row) | `measure_hints` | `ui.hints` |
| [JS and TS](../bindings/js/README.md#fit-shortcuts-on-one-row) | `ui.measureHints` | `ui.hints` |

[The parity test](../tests/interaction_parity.py) compares a held shortcut at this exact width, including the original item indices and the terminal bytes. For a working click handler see [Easing](../examples/ease_model.zig).
