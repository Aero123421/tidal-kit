# Keep the editor usable as the terminal narrows

[日本語](ARRANGE.ja.md) · [Form example](../examples/scroll_form.zig) · [Resizable split](SPLIT.md) · [Focus](NAVIGATION.md)

A file browser can spare its sidebar before it gives up its editor. Give the editor 24 required columns and make each neighbor optional. The outline gets first claim on extra space. The file list can grow from 12 to 16 columns. No width checks inside the paint or mouse handlers are needed.

| Available columns | Files | Editor | Outline | Gap between visible panes |
| ---: | ---: | ---: | ---: | ---: |
| 66 | 16 | 36 | 10 | 2 |
| 46 | 12 | 24 | 10 | 0 |
| 35 | — | 24 | 10 | 1 |
| 33 | — | 33 | — | 0 |
| 23 | — | — | — | 0 |

At 23 columns, `fits` is false. Draw a compact alternative such as a full-width draft or a request to resize. Keep selection and undo history in the model. If you always want to show the editor, give it a smaller required minimum.

`arrange` accepts a rectangle in cells and returns rectangles in the same coordinate system. It never touches the screen. Pass `canvas.bounds()` to get local coordinates for `canvas.view()`, or a screen-relative rectangle for hit testing. The Zig view tree also accepts these tracks directly.

```zig
const std = @import("std");
const ui = @import("tidal");

test "the editor keeps its identity when the sidebar disappears" {
    const columns = [_]ui.layout.TrackSpec{
        .{ .min = 12, .max = 16, .priority = 1 },
        .{ .min = 24 },
        .{ .min = 10, .max = 10, .priority = 2 },
    };
    const plan = try ui.layout.arrange(.{ .w = 35, .h = 8 }, .horizontal, 2, &columns);
    try std.testing.expect(plan.fits);
    try std.testing.expectEqual(0, plan.rects[0].w);
    try std.testing.expectEqual(24, plan.rects[1].w);
    try std.testing.expectEqual(null, plan.hit(24, 0));
    try std.testing.expectEqual(2, plan.hit(25, 0));

    const V = ui.view.UI(enum { files, editor, outline });
    var view = V{};
    var grid = try ui.Grid.init(std.testing.allocator, 66, 8);
    defer grid.deinit();
    var model = struct { editor: ui.TextArea }{
        .editor = try ui.TextArea.init(std.testing.allocator, "Draft", 4096),
    };
    defer model.editor.deinit();
    try model.editor.setWrap(.word);
    const body = V.row(.{ .gap = 2, .tracks = &columns }, &.{
        V.button(.files, "Files"),
        V.textArea(.editor),
        V.button(.outline, "Outline"),
    });
    view.draw(&model, grid.canvas(), body);
    try std.testing.expect(view.focus(.editor));
    view.draw(&model, grid.canvas().view(.{ .w = 35, .h = 8 }), body);
    try std.testing.expect(view.focused() == .editor);
    try std.testing.expectEqual(plan.rects[1], view.bounds(.editor).?);
}
```

## Decide what yields space

1. Each required track gets its minimum. Priority zero is required. If those minima will not fit, the layout shows nothing.
2. Optional tracks use priorities 1 to 255. Higher numbers go first. An earlier child wins a tie. Skip a minimum that is too large and keep trying smaller ones. Painting always follows input order.
3. Restore the largest **uniform** gap up to the requested size. Hidden tracks have no gaps.
4. Share extra cells by weight, respecting maxima. A track receives the next cell when its weight divided by one plus the extra cells it has already received is highest. Earlier tracks win exact ties. With unchanged gaps and visible tracks, a wider terminal cannot shrink a pane. The [implementation](../src/arrange.zig) computes the guaranteed shares in batches.

A zero minimum or weight means one. A zero maximum means no cap. Set equal positive minimum and maximum for a fixed size. Use 1–64 tracks, cell coordinates ending at or before 8,192, gap and sizes up to 8,192, and weights up to 65,535.

## Read the result

- `rects[i]` keeps the original index even when hidden. A hidden track has the all-zero rectangle. Do not register a pointer target in that case.
- `fits` requires at least one visible track and all required minima. `shown` counts visible tracks. `gap` is zero with fewer than two visible tracks. `spare` counts unused cells at the end after all caps, or the entire axis if nothing fits.
- A malformed request is an error. A valid request in an empty or undersized area is a successful result with `fits` false. C returns zero **without writing either output** on invalid requests.

In Zig, `V.row` and `V.column` borrow one track per child for a draw. The list governs sizing along that group's axis. When `stack_below` turns a row into a column, the children's usual height settings take over. A fitted column reserves the admitted minima and gaps. A control that disappears while focused suspends focus. Pressing Enter cannot activate a different button after a resize. Tab can move to a visible control.

## Use the same geometry from another language

| Host | Call for columns | Working example |
| --- | --- | --- |
| Zig | `try ui.layout.arrange(area, .horizontal, 2, &tracks)` | [Settings footer](../examples/scroll_form.zig) |
| Rust | `arrange(area, Axis::Columns, 2, &tracks)?` | [Rust](../bindings/rust/README.md) |
| Go | `tidal.Arrange(area, tidal.SplitColumns, 2, tracks...)` | [Go](../bindings/go/README.md) |
| Python | `arrange(area, "columns", 2, tracks)` | [Python](../bindings/python/README.md) |
| JS and TypeScript | `ui.arrange(area, "columns", 2, tracks)` | [JavaScript](../bindings/js/README.md) |
| C | `tidal_arrange(&area, TIDAL_COLUMNS, 2, tracks, count, rects, &out)` | [C header](../include/tidal.h) |

Use rows to pin a footer or reserve the [measured height of a draft](TEXTAREA.md#grow-a-draft-as-you-type). Use [tiles](TILES.md) for repeated cards, [flow](FLOW.md) to wrap controls and a [split](SPLIT.md) for a draggable divider. The [parity suite](../tests/arrange_parity.py) exercises identical layouts across eight clients.

## Keep the active field when space runs out

Run `zig build scroll-form`, press **Tab** five times and press **Space**.
At 44×5 the [settings form](../examples/scroll_form.zig) shows the last
three settings. The footer reports which settings are in view.

```text
Notifications   Tab move   Space toggle
[x] Failed builds
[ ] New releases
[x] Weekly digest
4-6/6    Save  Ctrl+S        Cancel  Esc
```

Shrink the window to 16×4. The shortcuts move to the top. Dropping the total
count leaves a space between the range and **Save**. The check mark stays
visible even when the label needs an ellipsis.

```text
Ctrl+S save  Esc
[ ] New releases
[x] Weekly dige…
5-6 Save  Cancel
```

At 24×1 the whole screen reads `[x] Weekly digest`. **Ctrl+S** still writes
the settings as JSON and **Esc** exits without writing. The form keeps the
field ID and setting in its model. It positions the scroll window around
that field before drawing the range. The [resize test](VTERM.md) checks
these frames and restores the original window without another keypress.
