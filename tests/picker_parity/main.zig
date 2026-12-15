const std = @import("std");
const t = @import("tidal");

pub fn main() !void {
    const out = std.io.getStdOut().writer();
    var ui = try t.Renderer.init(std.heap.page_allocator, 46, 7);
    defer ui.deinit();
    const area = ui.canvas().view(.{ .x = 3, .y = 1, .w = 55, .h = 8 });
    const labels = [_][]const u8{ "east", "東京", "west", "東京", "京橋", "north" };
    var storage: t.MultiPicker.Storage(labels.len, 1024) = .{};
    var p = try storage.init(&labels);
    if (!p.setChecked(5, true)) return error.BadIndex;
    const steps = [_]t.input.Key{
        .{ .code = .char, .cp = '京' },
        .{ .code = .f2 },
        .{ .code = .down, .mods = .{ .shift = true } },
        .{ .code = .down, .mods = .{ .shift = true } },
        .{ .code = .up, .mods = .{ .shift = true } },
        .{ .code = .char, .cp = '橋' },
        .{ .code = .f3 },
        .{ .code = .f2 },
        .{ .code = .down },
        .{ .code = .escape },
        .{ .code = .enter },
    };
    for (steps) |key| {
        if (key.code == .f3) p.setReviewEnabled(true);
        const expected: t.MultiPicker.Result = if (key.code == .enter) .confirmed else .changed;
        if (p.handle(.{ .key = key }) != expected) return error.BadResult;
        p.draw(area, .{});
        if (p.confirmation() != .checked) return error.MissingChecks;
        try out.print("{d},{d}", .{ p.picker.count, p.picker.selected().? });
        var it = p.checked();
        while (it.next()) |index| try out.print(",{d}", .{index});
        try out.writeByte(0);
        try t.snapshot.write(&ui.grid, out);
        try out.writeByte(0);
        _ = try ui.present(out);
        try out.writeByte(0);
    }
    p.reset();
    const compact = ui.canvas().view(.{ .x = 3, .y = 1, .w = 32, .h = 1 });
    _ = p.handle(.{ .key = .{ .code = .char, .cp = '東' } });
    p.draw(compact, .{});
    _ = p.handle(.{ .key = .{ .code = .down } });
    if (p.confirmation() != .stale or p.picker.selected() != 3) return error.StalePreview;
    p.draw(compact, .{});
    if (p.confirmation() != .current or p.total != 0) return error.MissingPreview;
}
