# Share styles and spacing across views

[日本語](DESIGN.ja.md) · [Files](FILES.md) · [Typed views](COMPONENTS.md) · [Canvas](CANVAS.md)

In a file browser, moving focus to the preview should leave the selected file visible. Keep selection on the row and move the focus cue to the active pane. A single `ui.design.System` gives the list painter and the preview controls the same colors and emphasis while your app owns both states.

The layout and style functions below share one Zig implementation. They arrived after v2.0.0. Build the headers, libraries and language bindings from the same checkout. The Zig example uses 0.14.1. See [Palette](PALETTE.md) to choose your six base colors.

## Choose a language

| Example | Create or configure | Split an area | Measure and paint a row |
| --- | --- | --- | --- |
| [Zig 0.14.1](../tests/workspace_parity/main.zig) | `ui.design.System` | `ui.workspace.layout` | `measureRow`, `paintRow` |
| [C](C.md#fit-a-list-and-preview-to-the-screen) | `tidal_system` | `tidal_workspace_split` | `tidal_workspace_row` |
| [Rust](../bindings/rust/README.md#keep-retry-and-quit-visible-on-a-small-screen) | `DesignSystem` | `system.split` | `system.measure_row`, `ui.workspace_row` |
| [Go](../bindings/go/README.md#keep-retry-and-quit-visible-on-a-small-screen) | `DesignSystem` | `system.Split` | `system.MeasureRow`, `s.WorkspaceRow` |
| [Python](../bindings/python/README.md#split-a-list-and-preview) | `DesignSystem` | `system.split` | `system.measure_row`, `ui.workspace_row` |
| [JS and TS](../bindings/js/README.md#split-a-list-and-preview) | `ui.designSystem()` | `system.split` | `system.measureRow`, `ui.workspaceRow` |

In Zig, call `ui.workspace.split` when you want clipped canvases instead of rectangles. In C, pass a null context to measure a row. [Zig 0.17 Jobs](../bindings/zig17/README.md#show-a-preview-when-the-terminal-is-wide-enough) uses the C interface. The [cross-language test](../tests/workspace_parity.py) compares the actual cell geometry, wrapped help and styled SVG, including a title with mixed opacity.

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

test "measure an absolute row before choosing the detail view" {
    const system = ui.design.System{};
    const area = ui.Rect{ .x = 3, .y = 2, .w = 80, .h = 8 };
    const panes = ui.workspace.layout(area, system, .{});
    try std.testing.expectEqual(32, panes.list.w);
    try std.testing.expectEqual(37, panes.detail.?.x);
    const item = ui.workspace.Row{ .label = "東京の議事録.md", .meta = "421 B" };
    const row = ui.workspace.measureRow(panes.list, system, item);
    try std.testing.expectEqual(4, row.label.x);
    try std.testing.expectEqual(2, row.label.y);
    try std.testing.expectEqual(5, row.meta.w);
    try std.testing.expect(!row.clipped);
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

### Style a title and its draft

Append this test to `design_test.zig`. The single-line field owns row zero even when given the full canvas. The disabled draft draws below it. The input method still points to the end of 東京 in the title.

```zig
test "title and draft keep a single input cursor" {
    const system = ui.design.System{
        .theme = ui.design.preset(.paper),
        .styles = .{ .field = .{ .add = .{ .underline = true } } },
    };
    var grid = try ui.Grid.init(std.testing.allocator, 24, 6);
    defer grid.deinit();
    var bytes: [64]u8 = undefined;
    var title = ui.Field.init(&bytes);
    try std.testing.expect(title.set("東京"));
    var draft = try ui.TextArea.init(std.testing.allocator, "Platform 4", 512);
    defer draft.deinit();

    const c = grid.canvas();
    title.drawStyled(c, "Station", &system, .{ .focused = true });
    const cursor = grid.text_cursor.?;
    try std.testing.expectEqual(4, cursor.x);
    try std.testing.expect(!c.get(0, 1).style.attrs.underline);

    const body = c.view(.{ .y = 1, .w = c.w, .h = c.h - 1 });
    draft.drawStyled(body, &system, .{ .disabled = true });
    try std.testing.expect(c.get(0, 1).style.attrs.underline);
    try std.testing.expectEqual(cursor, grid.text_cursor.?);
}
```

A disabled draw takes precedence over focus and interrupts a paste. Stop routing events to the disabled control in your app. The editor paints the selection, caret and placeholder first. Disabled cues follow, then the explicit `.field` patch. Avoid a background override if you want the palette to distinguish selected text.

The same order applies in [C](C.md#connect-save-to-the-editor), [Rust](../bindings/rust/README.md#share-a-style-across-editors), [Go](../bindings/go/README.md#share-a-style-across-editors), [Python](../bindings/python/README.md#share-a-picker-style-with-a-panel) and [JS or TS](../bindings/js/README.md#share-a-design-system-across-editors). The [editor comparison](../tests/editor_parity.py) checks the ANSI output through disable and refocus with a translucent background. These optional calls need a matching SDK from this checkout. Existing theme-based calls keep their colors.

### Keep a value visible while saving

Disable a control while a save is in progress. A selected tab or list label keeps its underline even in monochrome. The focus cue moves to the next enabled control. Pass both `.selected` and `.disabled` when drawing this state yourself. You can remove the underline with `.styles.tab.remove.underline` if you supply another selection cue.

For **請求書作成**, **請求書履歴** and **設定**, a 24-column `V.tabs` strip shows two 12-cell targets. Move right to reveal the third. At 33 columns each name fits with at least one spare cell, so all three appear. The same rectangles drive clicks. The [layout recorder](LAYOUT-INSPECTION.md#measure-the-selected-caption) reports which tab is selected and how much of its name fits.

## Fit the available columns

Density controls horizontal spacing. Regular uses one cell of inset and two cells between panes. Compact uses zero and one, spacious uses two and three. Override either with `.inset_cells` or `.gap_cells`. For typed layouts, set padding and gaps explicitly with `.padding(system.inset(c.w), 0)` and `.gap = system.gap(c.w)`. Pass the local width so spacing can shrink inside a narrow pane.

`ui.workspace.split` uses 40% of the width for the list, bounded by 30 and 52 columns. Adjust `.percent`, `.minimum`, `.maximum` and `.breakpoint` for your data. Below the default breakpoint of 80, show the list or set `.detail_only = true` to show the preview. In this mode the list has zero width. Keep selection and scroll positions in the model across this switch.

Give `ui.workspace.heading` a one-line canvas with `.context`, `.title` and `.meta` for a path, name and count. Draw one `ui.workspace.row` per visible record. Use `.strong = true` for a name that needs emphasis. The returned rectangle covers the label column in absolute grid coordinates. Use it to repaint just the name. For clicks anywhere on the row, use the full pane bounds and the visible row offset. See [Files source](../examples/files.zig) for a complete example.

Try 80 → 79 → 80 columns with a long Japanese filename. Check that the selection survives, the old preview disappears and a click lands on the visible record. Repeat in [monochrome](ACCESSIBILITY.md) to check that keyboard focus is still visible.

## Keep status phrases whole

In the [Logs sample](LOGS.md), press **Ctrl+F**, type **S19** and press **Enter**. At 12 rows, resize from 36 to 20 columns. The [status line](../examples/log_paint.zig) keeps the current error on the right and leaves one cell free at each edge.

```text
 4 errors  6 warnings  Error 1 of 4
 4 errors W 6 E 1/4
```

Append this test to `design_test.zig`. Pass the inner area explicitly. The painter replaces only its first row and adds no inset.

```zig
test "keep the current error at the right edge" {
    const ws = ui.workspace;
    const facts = [_]ws.Fact{
        .{ .text = "4 errors", .short = "E 4", .part = .danger, .priority = 2 },
        .{ .text = "6 warnings", .short = "W 6", .part = .warning, .priority = 1 },
        .{ .text = "Error 1 of 4", .short = "E 1/4", .trailing = true, .priority = 3 },
    };
    var grid = try ui.Grid.init(std.testing.allocator, 36, 1);
    defer grid.deinit();
    for ([_]usize{ 20, 36 }) |width| {
        const area = ui.Rect{ .x = 1, .w = width - 2, .h = 1 };
        const plan = try ws.measureStatus(area, .{}, &facts);
        const line = try ws.paintStatus(grid.canvas().view(area), .{}, &facts);
        try std.testing.expectEqualSlices(ws.StatusSlot, plan.placements(), line.placements());
        const position = line.slots[2];
        try std.testing.expect(if (width == 20) position.form == .short else position.form == .full);
        try std.testing.expectEqual(width - 1, position.bounds.x + position.bounds.w);
    }
}
```

- **Fit.** Higher priorities (0–255) go first, with earlier entries winning ties. Fit the shorter forms with at least one cell between phrases. Restore full text in priority order, then all requested widths (`reserve_cells`, 0–8192) together if they fit, then the system gap.
- **Place.** Each edge keeps input order. Set `trailing` for the right edge. Slots follow input order too. Bounds cover only the text in absolute cells. A phrase that cannot fit has form `.hidden` and zero bounds.
- **Validate.** Supply up to 64 phrases and 1 MiB of single-line UTF-8 in total, including alternatives. Each supplied form needs a visible glyph. Omit `short` to use only the full text. Invalid input leaves the grid unchanged.

| Example | Measure | Paint |
| --- | --- | --- |
| [Zig](../tests/workspace_parity/main.zig) | `ui.workspace.measureStatus` | `ui.workspace.paintStatus` |
| [C / C++](../tests/workspace_parity/main.c) | `tidal_workspace_status(NULL, …)` | `tidal_workspace_status(ctx, …)` |
| [Rust](../tests/workspace_parity/main.rs), [Python](../tests/workspace_parity.py) | `system.measure_status` | `ui.workspace_status` |
| [Go](../tests/workspace_parity/main.go) | `system.MeasureStatus` | `ui.WorkspaceStatus` |
| [JavaScript / TypeScript](../tests/workspace_parity/main.mts) | `system.measureStatus` | `ui.workspaceStatus` |

## Keep focus distinct from selection

At 80 columns the default split gives the list 32 columns, a gap of 2 and the preview 46. The test above starts at column 3, so the preview starts at column 37. Measurements are absolute. Pass local coordinates to a clipped canvas when painting. `ui.workspace.paintRow` returns the same layout as `measureRow`, including the label, metadata, full label width and clipping flag. `ui.workspace.row` returns just the label rectangle.

With a regular inset, a marker at the left edge identifies keyboard focus. With no inset, the focused label reverses and the matching text gains an underline. Move focus to the preview and the selection remains visible. Even if a search highlights every character, the underline changes. Explicit style overrides still apply last.

Draw the [shortcut bar](HINT_BARS.md) and its full labels from the same actions. [Preferences](PREFERENCES.md) shows how to keep the reason for a disabled action readable.
