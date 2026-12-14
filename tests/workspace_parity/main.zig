const std = @import("std");
const t = @import("tidal");
const ws = t.workspace;
const out = std.io.getStdOut().writer();

fn rect(r: t.Rect) !void {
    try out.print("{d},{d},{d},{d}", .{ r.x, r.y, r.w, r.h });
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
}
