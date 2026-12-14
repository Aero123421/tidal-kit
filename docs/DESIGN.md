# Share styles and spacing across Zig views

[日本語](DESIGN.ja.md) · [Files](FILES.md) · [Typed views](COMPONENTS.md) · [Canvas](CANVAS.md)

In a file browser, moving focus to the preview should leave the selected file visible. Keep selection on the row and move the focus cue to the active pane. A single `ui.design.System` gives the list painter and the preview controls the same colors and emphasis while your app owns both states.

Use Zig 0.14.1 with this checkout. The system, typed view extensions and workspace components are Zig source APIs introduced after v2.0.0. For the color palette shared across seven languages, see [Palette](PALETTE.md).

## Draw a frame without a terminal

Save this as `design_test.zig` in the repository root. The test switches to Paper and makes titles italic without replacing the title colors. It checks the style that reached the grid and the layout below 80 columns.

```zig
const std = @import("std");
const ui = @import("tidal");
const V = ui.view.UI(enum { open });

test "a list and a typed preview share one design system" {
    const system = ui.design.System{
        .theme = ui.design.preset(.paper),
        .styles = .{ .title = .{ .add = .{ .italic = true } } },
    };
    var grid = try ui.Grid.init(std.testing.allocator, 96, 3);
    defer grid.deinit();
    const c = grid.canvas();
    c.clear(system.style(.body, .{}));

    const panes = ui.workspace.split(c, system, .{});
    const label = ui.workspace.row(panes.list.view(.{ .w = panes.list.w, .h = 1 }), system, .{
        .label = "notes.md",
        .meta = "421 B",
        .state = .{ .selected = true },
    });

    const name = c.get(label.x, label.y);
    try std.testing.expect(name.cp == 'n' and name.style.attrs.underline);

    const preview = panes.detail orelse return error.MissingPreview;
    var screen = V{ .system = &system };
    var model = struct {}{};
    screen.draw(&model, preview, V.column(.{}, &.{
        V.text("Notes").semantic(.title),
        V.button(.open, "Open"),
    }));
    try std.testing.expect(preview.get(0, 0).style.eql(system.style(.title, .{})));
    const narrow = c.view(.{ .w = 79, .h = c.h });
    try std.testing.expect(ui.workspace.split(narrow, system, .{}).detail == null);
}
```

```sh
zig test --dep tidal -Mroot=design_test.zig -Mtidal=src/root.zig
```

## Change one part at a time

- **Palette.** `System{}` starts with Harbor. Assign an existing `ui.widgets.Theme` to `.theme` to keep your app's colors. Existing views with no system keep their own theme.
- **State.** Call `system.style(part, state)` in a custom painter. Use `.row` for the background, `.body` for the name and `.secondary` for metadata. Pass the same selected state to all three so the background continues through the last column. Reserve `.marker` for the focus cue. Give a custom view access to the system through its context when it needs individual parts.
- **Overrides.** A patch such as `.styles.title` runs after state styling. It changes only the specified colors or attributes. Attributes are removed first, then added. A fixed background can hide selection, so check selected and unfocused rows together.
- **Scope.** Set `screen.system = &system` for the whole view or call `.withSystem(&system)` on one node and its descendants. Keep the borrowed system alive through drawing. Use `.themed(theme)` for a subtree that uses the original theme rules. The last of these two modifiers on a node wins. For labels and paragraphs, `.semantic(.warning)` gives a warning its own style. Keep the reason in the text.

| Typed view | Part to customize in [`system.styles`](../src/system.zig) |
| --- | --- |
| Text and paragraphs | `.body`, `.secondary` for muted text, `.accent` for emphasis or the part passed to `.semantic()` |
| Buttons and checkboxes | `.button` |
| Tabs | `.tab` |
| Lists | `.row` for the surface, `.body` for labels and `.marker` for focus |
| Fields and text areas | `.field` patches the cells after the editor draws them |
| Shortcut bars | Use bar options for separate key and label styles. The final `.footer` patch applies to the whole bar |

## Fit the available columns

Density controls horizontal spacing. Regular uses one cell of inset and two cells between panes. Compact uses zero and one, spacious uses two and three. Override either with `.inset_cells` or `.gap_cells`. For typed layouts, set padding and gaps explicitly with `.padding(system.inset(c.w), 0)` and `.gap = system.gap(c.w)`. Pass the local width so spacing can shrink inside a narrow pane.

`ui.workspace.split` uses 40% of the width for the list, bounded by 30 and 52 columns. Adjust `.percent`, `.minimum`, `.maximum` and `.breakpoint` for your data. Below the default breakpoint of 80, show the list or set `.detail_only = true` to show the preview. In this mode the list has zero width. Keep selection and scroll positions in the model across this switch.

Give `ui.workspace.heading` a one-line canvas with `.context`, `.title` and `.meta` for a path, name and count. Draw one `ui.workspace.row` per visible record. Use `.strong = true` for a name that needs emphasis. The returned rectangle covers the label column in absolute grid coordinates. Use it to repaint just the name. For clicks anywhere on the row, use the full pane bounds and the visible row offset. See [Files source](../examples/files.zig) for a complete example.

Try 80 → 79 → 80 columns with a long Japanese filename. Check that the selection survives, the old preview disappears and a click lands on the visible record. Repeat in [monochrome](ACCESSIBILITY.md) to check that keyboard focus is still visible.
