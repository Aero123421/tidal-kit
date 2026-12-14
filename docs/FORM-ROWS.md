# Label a control and show a validation result

[日本語](FORM-ROWS.ja.md) · [Focus and forms](COMPONENTS.md) · [Scrolling](SCROLL-FORMS.md) · [Workers](WORKERS.md)

A placeholder disappears while you type. Give the field a persistent label and keep space for a result that may arrive after the user moves on.

| Available cells | What fits when checking `名前` with an eight-cell minimum |
| --- | --- |
| 15 × 2 | Label, `~` and input side by side. `検証中` under the input. |
| 14 × 3 | `~ 名前` above a full-width input. `検証中` below. |
| 14 × 2 | `~ 名前  検証中` on the first line. Input on the second. |
| 14 × 1 | Shorten the label, keep the marker and input. Report the missing message. |

```zig
const std = @import("std");
const ui = @import("tidal");
const V = ui.view.UI(enum { username, save });

test "a late availability check cannot approve a different name" {
    const t = std.testing;
    var grid = try ui.Grid.init(t.allocator, 24, 4);
    defer grid.deinit();
    var bytes: [64]u8 = undefined;
    var model = struct { username: ui.Field }{ .username = ui.Field.init(&bytes) };
    var screen = V{};
    const field = &model.username;
    try t.expect(field.set("ada"));

    // Take the token when sending a copy of the text to a worker.
    const pending = field.revision();
    var row = ui.form.Row{
        .label = "名前",
        .min_input = 8,
        .reserve_message = true,
        .status = .pending,
        .message = "検証中",
    };
    const input = V.field(.username, "");
    const narrow = grid.canvas().view(.{ .x = 1, .w = 14, .h = 4 });
    const layout = row.draw(narrow, .{});
    field.draw(narrow.view(layout.input), "", true, .{});
    try t.expect(layout.stacked and layout.height == 3);
    try t.expectEqual(1, grid.text_cursor.?.y);

    // The user edited the value before the worker replied.
    try t.expect(field.set("bob"));
    const approved = field.revision() == pending and field.submission() != null;
    try t.expect(!approved);
    row.message = "";
    row.status = .normal;
    try t.expectEqual(layout.input, row.layout(narrow.w, narrow.h).input);

    // Alternatively let a view own layout, focus and event routing.
    const form = V.column(.{}, &.{
        V.formRow(row, &input),
        V.button(.save, "Save").disabled(!approved),
    });
    screen.draw(&model, narrow, form);
    try t.expect(screen.focused() == .username and !screen.focus(.save));
    try t.expect(screen.bounds(.username).?.x == 1);
    screen.draw(&model, grid.canvas(), form);
    try t.expect(screen.bounds(.username).?.x == 7);
    try t.expectEqualStrings("bob", field.value());
}
```

## Paint only the surroundings

`row.height(width)` gives the desired one, two or three rows. Use `row.layout(width, available_height)` to measure without painting. `row.draw(canvas, theme)` paints the decorations and returns the same geometry. It leaves the input and any unused rows below the form to you. An empty view has no input target.

Each part is **local to the row**. Pass `layout.input` to `canvas.view` for a field, horizontal slider or other single-line control. In C, use `tidal_subrect(area, layout.input)` for both drawing and hit testing. A Zig `V.formRow` takes a borrowed child. That child keeps its own ID, shortcuts and input handlers. A form inside a [scrolling column](SCROLL-FORMS.md) can reveal the entire row on Tab.

- To align a group, use the widest translated label's cell width as `label_width` on every row. The gap costs three cells. Below that width plus `min_input` (default 12), the label moves above the input when there is room.
- Pass a short, localized, single-line `message`. The markers `~`, `+` and `!` mean pending, valid and invalid. The error marker reverses its colors even in monochrome. In the narrowest panes the input takes precedence. Check `label_clipped` and `message_clipped` before relying on either line. Offer a larger detail view for a long error.
- Set `reserve_message` to keep the input still as the status changes. Updating a status only affects presentation. Bind Save to your validation rule and check that rule again at activation.

## Handle a delayed reply

Copy the text on the UI thread and include the field's revision and record identity in the request. Keep access to the UI on that thread. Check both identity and revision when the reply arrives. Movement and selection do not invalidate the text. Even a same-length replacement advances the revision. A pending paste or a rejected edit can block submission with the **same** revision. Check `submission()` or the host's equivalent too. Use separate request IDs when two checks for the same value can finish out of order.

| Host | Measure | Draw | Edit token |
| --- | --- | --- | --- |
| [Zig](../src/form.zig) | `row.layout` | `row.draw` · `V.formRow` | `field.revision()` |
| [C](../tests/interaction_parity/main.c) | `tidal_form_row(NULL, …)` | `tidal_form_row(ctx, …)` | `tidal_field_revision` |
| [Rust](../bindings/rust/README.md#align-labelled-inputs) | `layout_form_row` | `ui.form_row` | `field.revision()` |
| [Go](../bindings/go/README.md#align-labelled-inputs) | `tidal.MeasureFormRow` | `screen.FormRow` | `field.Revision()` |
| [Python](../bindings/python/README.md#align-labelled-inputs) | `measure_form_row` | `ui.form_row` | `field.revision` |
| [JS / TS](../bindings/js/README.md#align-labelled-inputs) | `ui.measureFormRow` | `ui.formRow` | `lineEditor.revision` |

[Cross-language checks](../tests/interaction_parity.py) compare the actual screen and terminal bytes at both sides of a breakpoint.
