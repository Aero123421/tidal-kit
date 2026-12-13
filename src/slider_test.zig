const std = @import("std");
const t = std.testing;
const Slider = @import("slider.zig");
const input = @import("input.zig");
const R = Slider.Result;

test "slider validates its range before mutating" {
    try t.expectError(error.InvalidRange, Slider.init(0, 0, 0));
    try t.expectError(error.InvalidRange, Slider.init(1, 2, 0));
    try t.expectError(error.InvalidRange, Slider.init(1, 1, 2));
    try t.expectError(error.InvalidRange, Slider.init(2147483648, 0, 1));
    var s = try Slider.init(101, 11, 0);
    try t.expectEqual(11, s.page);
    try t.expectError(error.InvalidRange, s.set(102));
    try t.expectEqual(11, s.value);
}

const core = @import("core.zig");
const Rect = core.Rect;
const track = Rect{ .x = 4, .y = 2, .w = 11, .h = 1 };

fn mouse(kind: input.MouseKind, x: usize, y: usize) input.Event {
    return .{ .mouse = .{ .x = x, .y = y, .kind = kind, .button = if (kind == .release) .none else .left } };
}

fn pixel(kind: input.MouseKind, x: u16, y: u16, w: u16, h: u16) input.Event {
    var ev = mouse(kind, x / w, y / h);
    ev.mouse.pixel = .{ .x = x, .y = y, .cell_w = w, .cell_h = h };
    return ev;
}

fn key(code: input.Code, mods: input.Mods) input.Event {
    return .{ .key = .{ .code = code, .mods = mods } };
}

test "slider keyboard, shift and wheel have bounded travel without wrapping" {
    var s = try Slider.init(101, 13, 0);
    try t.expectEqual(R.changed, s.handle(key(.left, .{})));
    try t.expectEqual(R.changed, s.handle(key(.up, .{ .shift = true })));
    try t.expectEqual(23, s.value);
    try t.expectEqual(R.ignored, s.handle(key(.down, .{ .ctrl = true })));
    try t.expectEqual(R.changed, s.handle(key(.page_down, .{})));
    try t.expectEqual(12, s.value);
    try t.expectEqual(R.changed, s.handle(key(.end, .{})));
    try t.expectEqual(R.ignored, s.handle(key(.right, .{})));
    try t.expectEqual(1, s.fraction());
    try t.expectEqual(R.changed, s.handle(key(.home, .{})));
    try t.expectEqual(R.ignored, s.handle(key(.down, .{})));
    try t.expectEqual(0, s.fraction());
    var wheel = mouse(.press, 4, 2);
    wheel.mouse.button = .wheel_up;
    try t.expectEqual(R.ignored, s.handle(wheel));
    _ = s.sync(track, .horizontal);
    try t.expectEqual(R.changed, s.handle(wheel));
    try t.expectEqual(1, s.value);
    wheel.mouse.x = 3;
    try t.expectEqual(R.ignored, s.handle(wheel));
}

test "slider rolls back a preview on Escape, focus loss or changed layout" {
    var s = try Slider.init(100, 30, 10);
    for (0..5) |i| {
        _ = s.sync(track, .horizontal);
        try t.expectEqual(R.ignored, s.handle(mouse(.press, 2, 2)));
        try t.expectEqual(R.preview, s.handle(mouse(.press, 9, 2)));
        try t.expectEqual(50, s.value);
        try t.expectEqual(R.ignored, s.sync(track, .horizontal));
        try t.expectEqual(R.ignored, s.handle(key(.right, .{})));
        try t.expectEqual(R.preview, s.handle(mouse(.move, std.math.maxInt(usize), 45)));
        try t.expectEqual(100, s.value);
        try t.expectEqual(R.cancelled, switch (i) {
            0 => s.handle(key(.escape, .{})),
            1 => s.handle(.{ .focus = false }),
            2 => s.sync(.{}, .horizontal),
            3 => s.sync(track, .vertical),
            else => s.handle(pixel(.release, 64, 40, 8, 16)),
        });
        try t.expect(!s.dragging() and s.value == 30);
        try t.expectEqual(R.ignored, s.handle(mouse(.release, 0, 0)));
    }
    try t.expectEqual(R.preview, s.handle(mouse(.press, 4, 2)));
    try t.expectEqual(R.changed, s.handle(mouse(.release, 15, 3)));
    try t.expect(!s.dragging() and s.value == 100);
    try t.expectEqual(R.preview, s.handle(mouse(.press, 10, 2)));
    try s.set(44);
    try t.expectEqual(R.ignored, s.cancel());
    try t.expect(!s.dragging() and s.value == 44);
}

test "slider locking one cell still allows precise pixel input and reverses vertically" {
    var s = try Slider.init(100, 0, 0);
    _ = s.sync(.{ .x = 2, .y = 3, .w = 1, .h = 1 }, .vertical);
    try t.expectEqual(R.ignored, s.handle(mouse(.press, 2, 3)));
    try t.expectEqual(R.preview, s.handle(pixel(.press, 26, 63, 10, 21)));
    try t.expectEqual(100, s.value);
    try t.expectEqual(R.preview, s.handle(pixel(.move, 26, 73, 10, 21)));
    try t.expectEqual(50, s.value);
    try t.expectEqual(R.changed, s.handle(pixel(.release, 26, 83, 10, 21)));
    try t.expectEqual(0, s.value);
    _ = s.sync(.{ .x = 1, .y = 1, .w = 2, .h = 5 }, .vertical);
    try t.expectEqual(R.preview, s.handle(mouse(.press, 1, 4)));
    try t.expectEqual(25, s.value);
    try t.expectEqual(R.changed, s.handle(mouse(.release, 2, 1)));
    try t.expectEqual(100, s.value);
}

test "dragging a rounded thumb is reversible and stationary input never rounds the model" {
    var s = try Slider.init(1023, 0, 0);
    for (2..50) |width| {
        _ = s.sync(.{ .w = width, .h = 1 }, .horizontal);
        for (0..1024) |v| {
            try s.set(@intCast(v));
            const thumb = (v * (width - 1) + 511) / 1023;
            try t.expectEqual(R.preview, s.handle(mouse(.press, thumb, 0)));
            try t.expectEqual(v, s.value);
            try t.expectEqual(R.preview, s.handle(mouse(.move, width + 2, 0)));
            try t.expect(s.value >= v);
            try t.expectEqual(R.preview, s.handle(mouse(.move, 0, 0)));
            try t.expect(s.value <= v);
            try t.expectEqual(R.changed, s.handle(mouse(.release, thumb, 0)));
            try t.expectEqual(v, s.value);
        }
    }
}

test "slider paints a clipped rail with distinct shape, drag and mono focus cues" {
    var g = try core.Grid.init(t.allocator, 20, 8);
    defer g.deinit();
    var s = try Slider.init(100, 50, 0);
    const c = g.canvas().view(track);
    try t.expectEqual(R.ignored, s.draw(c, .horizontal, true, .{}));
    try t.expectEqual('━', c.get(4, 0).cp);
    try t.expectEqual('●', c.get(5, 0).cp);
    try t.expect(c.get(5, 0).style.attrs.reverse);
    try t.expectEqual('─', c.get(6, 0).cp);
    try t.expectEqual(R.preview, s.handle(mouse(.press, 6, 2)));
    _ = s.draw(c, .horizontal, true, .{});
    try t.expectEqual('◆', c.get(2, 0).cp);
    const v = g.canvas().view(.{ .x = 18, .y = 3, .w = 3, .h = 19 });
    try t.expectEqual(R.cancelled, s.draw(v, .vertical, false, .{}));
    try t.expectEqual(50, s.value);
    try t.expectEqual('●', v.get(0, 2).cp);
    try t.expect(!v.get(0, 2).style.attrs.reverse);
    try t.expectEqual('│', v.get(0, 0).cp);
    try t.expectEqual('┃', v.get(0, 4).cp);
}
