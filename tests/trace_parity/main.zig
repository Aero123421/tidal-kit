const std = @import("std");
const t = @import("tidal");
const nan = std.math.nan(f32);
const inf = std.math.inf(f32);

fn pixel(kind: t.input.MouseKind, x: u16, y: u16) t.input.Event {
    return .{ .mouse = .{
        .kind = kind,
        .button = .left,
        .x = x / 10,
        .y = y / 16,
        .pixel = .{ .x = x, .y = y, .cell_w = 10, .cell_h = 16 },
    } };
}

pub fn main() !void {
    const out = std.io.getStdOut().writer();
    var ui = try t.Renderer.init(std.heap.page_allocator, 12, 6);
    defer ui.deinit();
    const top = ui.canvas().view(.{ .x = 1, .y = 1, .w = 9, .h = 2 });
    const sparse = t.trace.draw(top, &.{ 0, 7, nan, -1, 1 }, .{
        .extent = .{ .min = 0, .max = 7 },
        .highlight = .{ .first = 2, .end = 3 },
    });
    const data = [_]f32{
        0, 1, 7, 2, nan, 4, 4, inf, 3, 6, 7, 3, 1, 2,   -inf, 6,
        5, 4, 2, 0, 7,   4, 5, 2,   1, 1, 3, 6, 7, nan, 4,    0,
    };
    var brush = t.trace.Brush{};
    const lane = ui.canvas().view(.{ .x = 4, .y = 4, .w = 11, .h = 4 });
    const p = brush.draw(lane, &data, .{});
    if (p.area.w != 8 or p.area.h != 2 or p.count != 32 or p.extent.?.min != 0 or p.extent.?.max != 7 or
        p.valueAt(4).? != 5.5 or p.valueAtDot(16).? != 7) return error.BadGeometry;
    const gap = sparse.band(2).?;
    const point = sparse.dot(1, 7).?;
    const cell = p.at(6, 4).?;
    const dot = p.dotAt(13, 16).?;
    const peak = p.dot(10, data[10]).?;
    try out.print("{d},{d},{d},{d},{d},{d},{d},{d},{d},{d}\x00", .{
        gap.x, gap.w, point.x, point.y, cell.first, cell.end, dot.first, dot.end, peak.x, peak.y,
    });

    const steps = [_]t.input.Event{
        pixel(.press, 65, 64),
        pixel(.move, 80, 32),
        pixel(.release, 40, 64),
        .{ .key = .{ .code = .end, .mods = .{ .shift = true } } },
        .{ .mouse = .{ .kind = .press, .button = .left, .x = 5, .y = 4 } },
        .{ .key = .{ .code = .escape } },
    };
    for (steps) |event| {
        const effect = brush.handle(event);
        const plot = brush.draw(lane, &data, .{});
        const r = brush.range().?;
        const band = plot.selection(r).?;
        try out.print("{d},{d},{d},{d},{d},{d},{d}\x00", .{
            @intFromEnum(effect), r.first, r.end, brush.cursor().?, @intFromBool(brush.dragging()), band.x, band.w,
        });
        try t.snapshot.write(&ui.grid, out);
        try out.writeByte(0);
        _ = try ui.present(out);
        try out.writeByte(0);
        _ = brush.draw(lane, &data, .{});
        if ((try ui.present(out)).bytes != 0) return error.UnexpectedRedraw;
    }
}
