const std = @import("std");
const t = @import("tidal");
const ws = t.workspace;
const out = std.io.getStdOut().writer();

fn rect(r: t.Rect) !void {
    try out.print("{d},{d},{d},{d}", .{ r.x, r.y, r.w, r.h });
}

fn page(g: t.hints.GuideLayout) !void {
    for ([_]t.hints.GuidePosition{ g.first, g.previous, g.next, g.page_up, g.page_down, g.last }) |p| {
        try out.print("{d},{d},", .{ p.item, p.line });
    }
    try out.print("{d},{d},{d},{d},{d}\x00", .{ g.end, g.count, g.rows, g.total_rows, g.label_x });
}

pub fn main() !void {
    const system = t.design.System{
        .theme = t.design.preset(.paper),
        .density = .spacious,
        .gap_cells = 4,
        .styles = .{ .title = .{ .fg = 0x123456, .opacity = 128.0 / 255.0, .add = .{ .italic = true }, .remove = .{ .bold = true } } },
    };
    for ([_]usize{ 3, 96 }) |width| {
        try out.print("{d},{d}\x00", .{ system.inset(width), system.gap(width) });
    }
    for ([_]usize{ 79, 80, 96 }) |width| {
        const panes = ws.layout(.{ .x = 3, .y = 2, .w = width, .h = 8 }, system, .{});
        try rect(panes.list);
        try out.writeByte(',');
        try rect(panes.detail orelse .{});
        try out.writeByte(0);
    }
    var ui = try t.Renderer.init(std.heap.page_allocator, 40, 6);
    defer ui.deinit();
    const c = ui.canvas();
    const inner = ws.panel(c.view(.{ .x = 1, .w = 38, .h = 6 }), system, "Files");
    try rect(.{ .x = inner.ox, .y = inner.oy, .w = inner.w, .h = inner.h });
    try out.writeByte(0);
    ws.heading(inner, system, .{ .title = "Docs", .context = "src/", .meta = "1/2", .inset = 0 });
    const row = ws.Row{
        .label = "notes-東京テ\u{3099}モ-file.txt",
        .meta = "4 B",
        .match = .{ .start = 9, .end = 15 },
        .state = .{ .selected = true, .focused = true },
    };
    for ([_]usize{ 36, 13, 7 }, 2..) |width, y| {
        const area = t.Rect{ .x = 2, .y = y, .w = width, .h = 1 };
        for ([_]ws.RowLayout{ ws.measureRow(area, system, row), ws.paintRow(c.view(area), system, row) }) |layout| {
            try rect(layout.label);
            try out.writeByte(',');
            try rect(layout.meta);
            try out.print(",{d},{d}\x00", .{ layout.label_cells, @intFromBool(layout.clipped) });
        }
    }
    for (21..23) |x| {
        const style = system.style(.button, .{ .pressed = true, .focused = true, .disabled = x == 22 });
        _ = c.text(x, 4, "B", style);
    }
    try t.snapshot.writeSvgWithOptions(&ui.grid, out, .{ .mode = ui.mode });
    try out.writeByte(0);
    const keys = [_]t.hints.Item{
        .{ .key = "Ctrl+S", .label = "Review the change" },
        .{ .key = "↑↓", .label = "次の区間を見る" },
        .{ .key = "Space", .label = "Resume the current job" },
        .{ .key = "?", .label = "Show controls" },
    };
    var opts = t.hints.GuideOptions{ .system = &system, .disabled = 1 << 2 };
    try page(try t.hints.measureGuide(8, 2, &keys, opts));
    const normal = try t.hints.measureGuide(24, 4, &keys, opts);
    try page(normal);
    opts.first = normal.next;
    try page(try t.hints.guide(c.view(.{ .x = 2, .y = 1, .w = 24, .h = 4 }), &keys, opts));
    try t.snapshot.writeSvgWithOptions(&ui.grid, out, .{ .mode = ui.mode });
    try out.writeByte(0);

    try ui.resize(84, 7);
    const facts = [_]ws.Fact{
        .{ .text = "4 errors", .short = "E 4", .part = .danger, .priority = 5, .reserve_cells = 12 },
        .{ .text = "Cafe\u{301}", .part = .title, .priority = 6, .trailing = true },
        .{ .text = "6 alerts", .short = "W 6", .part = .warning, .priority = 5 },
        .{ .text = "位置 1/4", .short = "1/4", .priority = 10, .trailing = true, .reserve_cells = 14 },
        .{ .text = "7 skipped", .priority = 5 },
    };
    for ([_]usize{ 1, 6 }) |y| {
        const guard = ui.canvas().view(.{ .x = 1, .y = y, .w = 3, .h = 1 });
        _ = try ws.paintStatus(guard, system, &.{.{ .text = "###" }});
    }
    for ([_]usize{ 1, 20, 36, 45, 80 }, 1..) |width, y| {
        const area = t.Rect{ .x = 2, .y = y, .w = width, .h = 2 };
        for ([_]ws.StatusLayout{ try ws.measureStatus(area, system, &facts), try ws.paintStatus(ui.canvas().view(area), system, &facts) }) |layout| {
            for (layout.placements(), 0..) |slot, i| {
                if (i != 0) try out.writeByte(',');
                try rect(slot.bounds);
                try out.print(",{d}", .{@intFromEnum(slot.form)});
            }
            try out.writeByte(0);
        }
    }
    try t.snapshot.writeSvgWithOptions(&ui.grid, out, .{ .mode = ui.mode });
    try out.writeByte(0);
}
