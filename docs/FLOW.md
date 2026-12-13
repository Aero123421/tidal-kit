# Wrap an action bar as the terminal narrows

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
- **Spacing** defaults to one cell between items and no blank lines. Set `.gap` and `.row_gap` in the flow options. Items start at the top of each line. The tallest item sets the line height. Vertical gaps shrink before clipping. Zero-sized items consume no gap.
- **Alignment** applies to each line independently. Choose `.left` (default), `.center` or `.right` with `.alignment`. Use `.alignText()` for the label inside its own box.

Focus follows the control ID when it moves. A fully clipped button has no pointer target, Tab stop or active shortcut, including Alt+M here. Keep a cancellation path available when height runs out. For a longer form, use [a scrolling column](SCROLL-FORMS.md). A flow inside that column moves as one child.
