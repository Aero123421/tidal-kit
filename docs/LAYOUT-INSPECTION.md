# Find out which part of a terminal layout clipped a label

[日本語](LAYOUT-INSPECTION.ja.md) · [Files](FILES.md) · [Zig API](../src/inspection.zig) · [JavaScript tests](../bindings/js/recorder.test.js)

A filename disappears in a narrow pane. Does the window need to grow, or can you give the name a few more columns by removing a size label? Freeze the view at the width that fails. You can widen your terminal to study that frame without triggering another layout.

These tools are available in the source tree after v2.0.0. From the root of this checkout with Zig 0.14.1, try the interactive viewer or print one frame.

```sh
zig build files -- --inspect-layout 38 14 --filter target reports
zig build files -- --snapshot 96 19 --inspect-layout 38 14 --filter target reports
```

![Files captured in Kitty at 38 by 14. The selected name needs 31 cells and its label has 27. The list receives clicks and has keyboard focus.](layout-viewer.png)

This [capture](TERMINAL-CAPTURES.md) shows the same file with the filter cleared. The 38-column list spends 11 columns on margins, the size and the gap. **Text clipped** tells you that the label needs four more cells. **Pointer** names the list that handles a click. **Focus** names the control that receives the next key. Run the filtered command above and compare those last two lines. The filter now owns the keyboard while the list still takes clicks.

## Look around a frozen frame

| Input | Effect |
| --- | --- |
| Arrows, click, Page Up/Down | Select a character or move through the original frame. A wide glyph counts as one stop. Coordinates start at zero. |
| `]` or `[` | Visit the next or previous record marked as clipped. |
| `p` | Inspect the parent of the selected record. |
| Tab | Switch between the frame and the full property list. Use Up/Down to scroll through properties. |
| Esc | Leave the properties, then leave the viewer. |
| F12 in Files | Return to the live app, or capture the current selection at the requested size. This shortcut requires `--inspect-layout`. |

A click on a frozen **Choose** action only selects its cells. Return to the live app before choosing a file. The viewer keeps a copy of every captured cell, including paths and visible input. Close it when finished and check the contents before sharing a screen.

## Test a layout without a terminal

Attach a recorder to a typed Zig view to inspect the draw you already perform. In this test the three Japanese characters take six cells. The extra punctuation no longer fits. The test also checks that the button below still receives a click in the inset pane.

```zig
const std = @import("std");
const ui = @import("tidal");

test "a narrow pane still has a usable Save button" {
    const a = std.testing.allocator;
    var grid = try ui.Grid.init(a, 24, 6);
    defer grid.deinit();
    const pane = grid.canvas().view(.{ .x = 2, .y = 1, .w = 6, .h = 2 });

    const V = ui.view.UI(enum { save });
    var recorder = ui.inspection.Recorder(8){};
    const sink = recorder.sink();
    var view = V{ .inspector = sink };
    var model = struct {}{};
    try view.tryDraw(&model, pane, V.column(.{}, &.{
        V.text("青い山!"),
        V.button(.save, "Save"),
    }), null);

    try std.testing.expect(sink.stats.omitted == 0);
    const label = sink.records()[1];
    try std.testing.expect(label.text_cells == 7 and label.reason == .text);
    const save = sink.find("save") orelse return error.MissingControl;
    try std.testing.expect(sink.hit(3, 2) == save);

    var frozen = try ui.inspection.Viewer.capture(a, pane, sink);
    defer frozen.deinit();
    frozen.select(save);
    frozen.draw(grid.canvas());
    try std.testing.expect(frozen.selection().?.focused);
}
```

- Keep the recorder at a stable address while attached. A draw or invalidation replaces its records. `Recorder(8)` reserves space for eight nodes, including containers. Use `Sink.init(storage)` with your own buffer for larger trees. Check `stats.omitted` before drawing conclusions from missing nodes.
- `outer` is the allocation. `content` is the area left for drawing. `clip` is the visible input rectangle when known. Use `hit` for a possible pointer target and `pick` to include non-interactive content. Neither dispatches an event. Disabled controls, modal scope and an active drag can affect routing.
- Check `input_issue` when a control refuses Enter. A picker also records its query and results rectangles, the number of matches, the first visible match and the selected source index. A multi-picker counts checked items even when filtered out. Your application's validation still runs separately.
- To inspect an immediate-mode painter, call `sink.reset(true)` and add `sink.note` records in paint order. Pass static IDs and the rectangles actually used. See [Files](../examples/files_layout.zig) and [its painters](../examples/files_view.zig).

For a live Zig app, capture after the draw and pass all events exclusively to `frozen.event`. A `.quit` result closes the viewer. Redraw the app to restore its input regions before processing another command. A capture with a null sink still exposes glyphs, colors and attributes. A pending image placement needs a cell fallback. Use `deinit` to free the frame and records.

### Measure the selected caption

In the current checkout, a selected tab or list row has its own width. In the frozen view, `Frozen  2/3  10 in 8` means the second of three items needs ten cells and has eight. Press **Tab** to see the absolute slot rectangle. The viewer opens on the selected label when the control has focus.

Append this test to the Zig file above. At 16 columns, a caption can still show a prefix. At 24 columns, the same name fits in full.

```zig
test "a tab reveals its full name as the pane grows" {
    const V = ui.view.UI(enum { page });
    var model = struct { page: ui.widgets.Selection = .{ .index = 1 } }{};
    var grid = try ui.Grid.init(std.testing.allocator, 24, 1);
    defer grid.deinit();
    var recorder = ui.inspection.Recorder(1){};
    const sink = recorder.sink();
    var view = V{ .inspector = sink };
    const tabs = V.tabs(.page, &.{ "請求書作成", "請求書履歴", "設定" });

    const narrow = grid.canvas().view(.{ .w = 16, .h = 1 });
    try view.tryDraw(&model, narrow, tabs, null);
    const before = sink.records()[0];
    try std.testing.expect(before.selection.?.index == 1);
    try std.testing.expect(before.text_cells == 10 and before.textWidth() == 8);
    try std.testing.expect(before.reason == .text and before.input_issue == null);

    try view.tryDraw(&model, grid.canvas(), tabs, null);
    const after = sink.records()[0];
    try std.testing.expect(after.textWidth() == 12 and after.reason == null);
}
```

`selection.index` starts at zero. `selection.slot` excludes a list scrollbar. `textWidth()` also excludes the marker and its spacing. A clipped but legible name can still accept Enter. When no identifying character fits, `input_issue` is `.unreadable`. Use short, distinct names for actions that could be mistaken for each other.

## Check the selected row in 256 colors

Move to the ellipsis in the file name above. **Contrast** shows 8.44 for RGB and 7.66 after mapping both colors to the standard xterm palette. On a narrow screen press **Tab** and scroll to **RGB ratio** and **256 ratio**. The viewer uses the final foreground and background before drawing its cursor. A reversed cell has the same ratio. The estimates exclude dimming, custom terminal palettes and the user's monochrome colors.

A [design system](DESIGN.md) patch can look fine until the user selects a row. Try changing the secondary text on the default theme. Here are the ratios for the `i` in `7 KiB` with a target of 4.5 for normal text.

| Text | Row | RGB | 256 colors |
| --- | --- | ---: | ---: |
| `#B094C0` | Normal | 6.56 | 5.61 |
| `#B094C0` | Selected | 4.70 | 4.34 |
| `#B99CC6` | Selected | 5.18 | 6.25 |

The middle row passes in RGB and misses the target in indexed mode. This test uses the lighter shade and checks the unrounded ratios. Change the color back to `0xb094c0` to reproduce the failure.

```zig
test "check the final color of selected metadata in both terminal modes" {
    var grid = try ui.Grid.init(std.testing.allocator, 32, 2);
    defer grid.deinit();

    const system = ui.design.System{ .styles = .{ .secondary = .{ .fg = 0xb99cc6 } } };
    for (0..2) |y| {
        const line = grid.canvas().view(.{ .y = y, .w = 32, .h = 1 });
        _ = ui.workspace.row(line, system, .{
            .label = "東京.md",
            .meta = "7 KiB",
            .state = .{ .selected = y == 1 },
        });
        const cell = line.get(29, 0);
        try std.testing.expect(cell.cp == 'i');
        const ink = cell.style;
        inline for (.{ .rgb, .indexed }) |mode| {
            const ratio = ui.testing.contrastRatio(ink.fg, ink.bg, mode).?;
            try std.testing.expect(ratio >= 4.5);
        }
    }
}
```

## Record a JavaScript or TypeScript view

The JS recorder returns immutable metadata from one draw. You can use it on a full screen or a region. It uses absolute cell coordinates and keeps IDs, geometry and sampled styles. Give controls stable IDs that contain no user data.

```js
import assert from "node:assert/strict";
import { Tidal, Focus, ViewRecorder, column, text, button } from "tidal-kit";

const ui = await Tidal.create(24, 6);
try {
  const recorder = new ViewRecorder();
  const pane = ui.region({ x: 2, y: 1, width: 6, height: 2 });
  const tree = column({}, text("青い山!"), button("Save", { id: "save" }));
  pane.draw(tree, { recorder, focus: new Focus() });
  const label = recorder.records[1];
  assert.equal(label.textCells, 7);
  assert.equal(label.reason, "text");
  const save = recorder.find("save");
  assert.notEqual(save, undefined);
  assert.equal(recorder.hit(3, 2), save);
} finally {
  ui.destroy();
}
```

Read `recorder.stats.failed` after a draw error. Call `recorder.reset()` to drop the current recording. The interactive cell viewer and picker refusal diagnostics above are Zig APIs.
