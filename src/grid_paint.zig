//! Default grid paint shared by Zig callbacks and packed foreign labels.
//! Every cell is its own clipped view. Empty cells still carry selection.
const core = @import("core.zig");
const widgets = @import("widgets.zig");
const Grid = @import("data_grid.zig");
const Canvas = core.Canvas;

pub const Options = struct {
    theme: widgets.Theme = .{},
    focused: bool = true,
    /// Indexed by absolute source column. Missing entries align left.
    alignments: []const widgets.Align = &.{},
};

fn alignAt(opts: Options, col: usize) widgets.Align {
    return if (col < opts.alignments.len) opts.alignments[col] else .left;
}

fn heading(grid: *const Grid, cell: Canvas, opts: Options, column: usize, text: []const u8) void {
    const t = opts.theme;
    const active = grid.cursor.column == column;
    const sorted = grid.sort != null and grid.sort.?.column == column;
    const style = core.Style{
        .fg = if (active or sorted) t.accent else t.fg,
        .bg = t.selected,
        .attrs = .{ .bold = true, .underline = active and opts.focused },
    };
    cell.clear(style);
    var width = cell.w;
    if (sorted) {
        width -= 1;
        cell.put(width, 0, if (grid.sort.?.descending) '↓' else '↑', style);
        if (width > 2) width -= 1;
    }
    widgets.label(cell.view(.{ .w = width, .h = 1 }), text, alignAt(opts, column), style);
}

pub fn draw(grid: *const Grid, frame: Grid.Frame, c: Canvas, opts: Options, context: anytype, comptime label: fn (@TypeOf(context), ?usize, usize) []const u8) void {
    const t = opts.theme;
    c.clear(t.normal());
    if (c.w == 0 or c.h == 0) return;
    const head = frame.header.h;
    if (head != 0) c.fill(.{ .w = c.w, .h = 1 }, ' ', .{ .bg = t.selected, .fg = t.fg });
    for (frame.spans, 0..) |span, n| {
        if (span.separator) |x| {
            const pinned = n + 1 == frame.frozen;
            const color = if (pinned) t.muted else t.edge;
            c.fill(.{ .x = x - c.ox, .y = head, .w = 1, .h = frame.body.h }, if (pinned) '┃' else '│', .{ .fg = color, .bg = t.bg });
            if (head != 0) c.put(x - c.ox, 0, if (pinned) '╥' else '┬', .{ .fg = t.muted, .bg = t.selected });
        }
        if (head != 0) {
            const cell = c.view(.{ .x = span.x - c.ox, .w = span.width, .h = 1 });
            heading(grid, cell, opts, span.column, label(context, null, span.column));
        }
    }
    const selected = grid.selection();
    for (frame.first..frame.end) |i| {
        const y = head + (i - frame.first);
        for (frame.spans) |span| {
            const col = span.column;
            const cell = c.view(.{ .x = span.x - c.ox, .y = y, .w = span.width, .h = 1 });
            var style = t.normal();
            if (i == grid.cursor.row and col == grid.cursor.column) {
                style = t.selectionStyle(opts.focused);
            } else if (selected.contains(i, col)) {
                style.bg = t.selected;
                style.attrs.underline = true;
            } else if (i == grid.cursor.row and opts.focused) {
                style.bg = core.mix(t.bg, t.selected, 0.48);
            }
            if (style.bg != t.bg or style.attrs.underline or style.attrs.reverse) cell.clear(style);
            widgets.label(cell, label(context, i, col), alignAt(opts, col), style);
        }
    }
    if (frame.track.w != 0)
        widgets.scrollbar(c.view(.{ .y = head, .w = c.w, .h = frame.body.h }), grid.rows, frame.first, t);
}
