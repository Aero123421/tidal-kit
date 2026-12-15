# Wrap an action bar as the terminal narrows

[日本語](FLOW.ja.md) · [Pane layout](ARRANGE.md) · [Fit a label](READABLE-LABELS.md)

`V.flow` keeps controls in declaration order and moves a whole control to the next line when it runs out of cells. A column reserves the height of the resulting lines. You can translate the labels without recalculating a breakpoint.

This format chooser takes one line for the buttons at 30 columns. At 17 columns, Text and CSV share the first line, then JSON and Markdown fill the second. Tab and Shift+Tab cross the line break. Click a format or press Enter to print its name after the terminal closes. Escape cancels.

Save this as `format.zig` in a checkout and run `zig run --dep tidal -Mroot=format.zig -Mtidal=src/root.zig`. Replace `run` with `test` for a headless resize and click.

```zig
const std = @import("std");
const ui = @import("tidal");
const Format = enum { text, csv, json, markdown };
const V = ui.view.UI(Format);

const Chooser = struct {
    screen: V = .{},
    choice: ?Format = null,

    pub fn draw(self: *Chooser, c: ui.Canvas, _: ui.app.Frame) void {
        const buttons = V.flow(.{ .alignment = .center }, &.{
            V.button(.text, "Text"),
            V.button(.csv, "CSV"),
            V.button(.json, "JSON"),
            V.button(.markdown, "Markdown").shortcut('m'),
        });
        self.screen.draw(self, c, V.column(.{}, &.{
            V.text("Export as").accent().fixed(@intFromBool(c.h >= 3)),
            buttons,
        }));
    }

    pub fn event(self: *Chooser, ev: ui.input.Event) ui.app.Action {
        const result = self.screen.handle(self, ev);
        if (result.cancelled) return .quit;
        if (result.activated) |format| {
            self.choice = format;
            return .quit;
        }
        return result.action;
    }
};

pub fn main() !void {
    var model = Chooser{};
    try ui.run(std.heap.page_allocator, &model, .{
        .terminal = .{ .standalone = true, .mouse = true },
    });
    if (model.choice) |format| try std.io.getStdOut().writer().print("{s}\n", .{@tagName(format)});
}

test "Markdown follows the second line" {
    var model = Chooser{};
    var screen = try ui.testing.init(std.testing.allocator, &model, 30, 3, .{});
    defer screen.deinit();
    _ = screen.step(0);
    try std.testing.expect(model.screen.bounds(.markdown).?.y == 1);
    try screen.resize(17, 3);
    _ = screen.step(0);
    try std.testing.expect(model.screen.bounds(.markdown).?.y == 2);
    try screen.clickId(&model.screen, .markdown);
    try std.testing.expect(model.choice == .markdown);
}
```

## Size and align the items

- **Width** follows `.fit()` for labels, buttons and checkboxes, including padding. `V.button(.save, "保存")` takes six cells. Other children default to a full line. Set `.fixed(12)` to reserve twelve cells or `.width(.{ .fixed = 12 })` to override an existing size. A wider item clips to the available width on its own line.
- **Percentages** use the whole line width, rounded down to at least one cell for a positive request. Two `.percent(50)` items fit side by side with `.gap = 0`. A positive weight like `.flex(1)` takes a full line. For weighted sharing within one line, put a `V.row` inside the flow.
- **Height** defaults to one row plus padding. Paragraphs use their wrapped height. Use [`.fit()` on a row, column or panel](SCROLL-FORMS.md#fit-a-row-that-stacks) to follow its height at the assigned width. Use `.height(.{ .fixed = 3 })` to reserve exactly three rows for a group or list. Direct children accept only fixed height overrides because the flow derives its height from them. Other height overrides return `error.InvalidControl` from `tryDraw`.
- **Spacing** defaults to one cell between items and no blank lines. Set `.gap` and `.row_gap` in the flow options. Items start at the top of each line. The tallest item sets the line height. Vertical gaps shrink before clipping. In a column, a flow with automatic height leaves room for its siblings before adding blank rows. When several flows share the column, the first gets the first chance to restore its row gaps. An explicit height stays fixed. Zero-sized items consume no gap.
- **Alignment** applies to each line independently. Choose `.left` (default), `.center` or `.right` with `.alignment`. Use `.alignText()` for the label inside its own box.

Focus follows the control ID when it moves. A fully clipped button has no pointer target, Tab stop or active shortcut, including Alt+M here. Keep a cancellation path available when height runs out. For a longer form, use [a scrolling column](SCROLL-FORMS.md). A flow inside that column moves as one child.

## Lay out measured controls in any binding

Use `flow` when you already know the sizes and want rectangles for painting and hit testing. The layout call only computes geometry. Keep the last drawn rectangles with their original control IDs, skip hidden items and recompute on resize. The application owns focus and input. In Zig, `plan.hit(x, y)` returns the original index or `null`, including in a gap.

For the same four buttons, put the bar at column 2, row 3. The two lines ask for two blank rows between them. Only one blank row fits in three rows. With the [Python binding](../bindings/python/README.md) and matching native library, run this without opening a terminal.

```python
from tidal import Tidal, flow

labels = ["Text", "CSV", "JSON", "Markdown"]
with Tidal(19, 6) as ui:
    items = [(ui.measure(label) + 2, 1) for label in labels]
    plan = flow((2, 3, 17, 3), items, row_gap=2, align="center")
    assert (plan.height, plan.lines, plan.shown, plan.row_gap) == (3, 2, 4, 1)
    assert plan.rects[3] == (9, 5, 10, 1)
    for label, rect in zip(labels, plan.rects):
        if rect.width:
            ui.button(*rect, label)
    print(ui.snapshot())
```

At the same width, lowering the available height to two rows removes the blank row. At one row, JSON and Markdown both have rectangle `(0, 0, 0, 0)`. The first two buttons stay at their original indices.

### API map

| Client | Centered lines, gap 1, preferred row gap 2 | Item | Rectangles |
| --- | --- | --- | --- |
| Zig | `try ui.layout.flow(area, .{ .row_gap = 2, .alignment = .center }, &items)` | `ui.layout.FlowItem` | `plan.items()` |
| C / C++ | `tidal_flow(&area, 1, 2, TIDAL_CENTER, items, count, rects, &out)` | `tidal_flow_item` | `rects` |
| Rust | `flow(area, 1, 2, Align::Center, &items)?` | `FlowItem::new(w, h)` | `plan.rects` |
| Go | `ui.Flow(area, ui.FlowOptions{Gap: 1, RowGap: 2, Alignment: ui.AlignCenter}, items...)` | `ui.FlowItem{Width: w, Height: h}` | `plan.Rects` |
| Python | `flow(area, items, row_gap=2, align="center")` | `(w, h)` | `plan.rects` |
| JS / TS | `ui.flow(area, items, {rowGap: 2, align: "center"})` | `{width: w, height: h}` | `plan.rects` |

- Supply **1–64** items, even if some are hidden. Coordinates are zero-based cells. Both `x + width` and `y + height` must be at most 8192. Sizes and gaps are integers from 0 to 8192, including for hidden items. An empty area succeeds with no visible items. Invalid arguments are errors. In [C](../include/tidal.h), supply `count` output rectangles and a `tidal_flow_result`. Success returns 1. Invalid input returns 0 and leaves both outputs unchanged.
- Use left, center or right alignment. Centering puts an odd spare cell on the right. Zig, Python and JS/TS default to left alignment, gap 1 and row gap 0. Go's zero options use gap 0. Set `Gap: 1` for standard spacing. Zig and JS/TS default the item height to 1. Set it explicitly elsewhere.
- `rects[i]` includes the bounds origin and clips to those bounds. A zero dimension skips the item and its gap. A hidden item has an all-zero rectangle. `shown` counts visible items and `lines` counts visible lines, including partial ones. `height` includes the actual uniform `row_gap`, which is zero with fewer than two lines. JS/TS use `rowGap` and Go uses `Height`, `Lines`, `Shown` and `RowGap`.

See [the packing code](../src/layout_flow.zig) and [the eight-client tests](../tests/flow_parity.py) for mixed heights, clipping and invalid sizes.
