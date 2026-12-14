//! Immediate primary clicks, multi-clicks and drags for one target.
//! Sync the painted area, then route events even outside it. Keep the
//! press anchor if needed and use the final coordinates on both clicked
//! and released. A release alone can cross the drag threshold.
const std = @import("std");
const input = @import("input.zig");
const Rect = @import("core.zig").Rect;
const Gesture = @This();

pub const Result = enum(u32) { ignored, pressed, dragged, clicked, released, cancelled };

/// Maximum gap from release to next press. Zero disables grouping.
repeat_ms: u32 = 400,
/// Allowed displacement per axis within one cell for pixel reports.
slop_px: u16 = 3,
area: Rect = .{},
held: bool = false,
dragging: bool = false,
/// Prospective on press, confirmed on click, cleared when dragging.
clicks: u32 = 0,
origin: input.Mouse = .{ .x = 0, .y = 0, .button = .left, .kind = .press },
released_ms: u64 = 0,

/// Absolute clipped bounds. An empty area disables presses.
pub fn sync(self: *Gesture, area: Rect) Result {
    if (std.meta.eql(self.area, area)) return .ignored;
    self.area = area;
    return self.cancel();
}

/// Forget the current hold and any completed click sequence.
pub fn cancel(self: *Gesture) Result {
    const result: Result = if (self.held) .cancelled else .ignored;
    self.* = .{ .area = self.area, .repeat_ms = self.repeat_ms, .slop_px = self.slop_px };
    return result;
}

fn sameScale(self: *const Gesture, m: input.Mouse) bool {
    const a = self.origin.pixel orelse return m.pixel == null;
    const b = m.pixel orelse return false;
    return a.cell_w == b.cell_w and a.cell_h == b.cell_h;
}

// Compare against the original press, never the most recent move.
fn near(self: *const Gesture, m: input.Mouse) bool {
    if (m.x != self.origin.x or m.y != self.origin.y) return false;
    const a = self.origin.pixel orelse return true;
    const b = m.pixel.?;
    return @max(a.x, b.x) - @min(a.x, b.x) <= self.slop_px and
        @max(a.y, b.y) - @min(a.y, b.y) <= self.slop_px;
}

/// Supply monotonic milliseconds per event. Holds never time out.
/// Continue routing unrelated events (e.g. keys) even if they cancel a hold.
pub fn handle(self: *Gesture, ev: input.Event, now_ms: u64) Result {
    const m = switch (ev) {
        .mouse => |m| m,
        .key, .paste_begin => return self.cancel(),
        .focus => |focused| return if (focused) .ignored else self.cancel(),
        else => return .ignored,
    };
    if (m.pixel) |p| {
        if (p.cell_w == 0 or p.cell_h == 0 or p.x / p.cell_w != m.x or p.y / p.cell_h != m.y) return .ignored;
    }
    if (m.kind == .press) {
        if (m.button != .left) {
            if (!self.held and m.button != .none) return self.cancel();
            return .ignored;
        }
        if (self.held) return self.cancel();
        const r = self.area;
        if (m.x < r.x or m.x - r.x >= r.w or m.y < r.y or m.y - r.y >= r.h) return self.cancel();
        const repeat = self.clicks > 0 and self.clicks < 3 and self.repeat_ms != 0 and
            now_ms >= self.released_ms and now_ms - self.released_ms <= self.repeat_ms and
            std.meta.eql(m.mods, self.origin.mods) and self.sameScale(m) and self.near(m);
        self.clicks = if (repeat) self.clicks + 1 else 1;
        self.origin = m;
        self.released_ms = 0;
        self.held = true;
        return .pressed;
    }

    if (!self.held or (m.button != .left and m.button != .none)) return .ignored;
    if ((m.button == .none and m.kind == .move) or !self.sameScale(m)) return self.cancel();
    if (self.dragging or !self.near(m)) {
        if (m.kind == .release) {
            _ = self.cancel();
            return .released;
        }
        self.dragging = true;
        self.clicks = 0;
        return .dragged;
    }
    if (m.kind == .move) return .ignored;
    self.held = false;
    self.released_ms = now_ms;
    return .clicked;
}

const target = Rect{ .x = 5, .y = 2, .w = 4, .h = 1 };

fn mouse(kind: input.MouseKind, x: usize) input.Event {
    return .{ .mouse = .{ .button = .left, .kind = kind, .x = x, .y = 2 } };
}

fn pixel(kind: input.MouseKind, x: u16, y: u16) input.Event {
    var ev = mouse(kind, x / 10);
    ev.mouse.y = y / 20;
    ev.mouse.pixel = .{ .x = x, .y = y, .cell_w = 10, .cell_h = 20 };
    return ev;
}

test "gesture groups immediate clicks from release time, never from press time" {
    const t = std.testing;
    var g = Gesture{};
    const down = mouse(.press, 5);
    const up = mouse(.release, 5);
    try t.expectEqual(.ignored, g.handle(down, 0));
    try t.expectEqual(.ignored, g.sync(target));
    for ([_]u64{ 0, 400, 0, 1, 401 }, [_]u32{ 1, 2, 3, 1, 1 }) |gap, count| {
        const now = g.released_ms + gap;
        try t.expectEqual(.pressed, g.handle(down, now));
        try t.expect(g.held and !g.dragging and g.clicks == count);
        try t.expectEqual(.ignored, g.sync(target));
        try t.expectEqual(.ignored, g.handle(.{ .focus = true }, now));
        try t.expectEqual(.clicked, g.handle(up, now + 60000));
        try t.expect(!g.held and !g.dragging and g.clicks == count);
    }
    const last = g.released_ms;
    try t.expectEqual(.pressed, g.handle(down, last - 1));
    try t.expectEqual(1, g.clicks);
    try t.expectEqual(.clicked, g.handle(up, last));
    g.repeat_ms = 0;
    try t.expectEqual(.pressed, g.handle(down, last));
    try t.expectEqual(1, g.clicks);
}

test "gesture pixel slop is per axis from the press, cell changes always drag" {
    const t = std.testing;
    var g = Gesture{ .area = target };
    try t.expectEqual(.pressed, g.handle(pixel(.press, 55, 50), 0));
    try t.expectEqual(.ignored, g.handle(pixel(.move, 52, 53), 1));
    try t.expectEqual(.clicked, g.handle(pixel(.release, 58, 47), 2));
    try t.expectEqual(.pressed, g.handle(pixel(.press, 52, 53), 3));
    try t.expectEqual(2, g.clicks);
    try t.expectEqual(.ignored, g.handle(pixel(.move, 53, 51), 4));
    try t.expectEqual(.dragged, g.handle(pixel(.move, 53, 49), 5));
    try t.expect(g.dragging and g.held and g.clicks == 0);
    try t.expectEqual(.dragged, g.handle(pixel(.move, 52, 53), 6));
    try t.expectEqual(.released, g.handle(pixel(.release, 52, 53), 7));
    try t.expect(!g.held and !g.dragging and g.clicks == 0);
    try t.expectEqual(.pressed, g.handle(pixel(.press, 59, 50), 8));
    try t.expectEqual(.released, g.handle(pixel(.release, 60, 50), 9));
    try t.expectEqual(.pressed, g.handle(pixel(.press, 59, 50), 10));
    try t.expectEqual(.released, g.handle(pixel(.release, 55, 50), 11));
    try t.expectEqual(.pressed, g.handle(mouse(.press, 5), 12));
    try t.expectEqual(.released, g.handle(mouse(.release, std.math.maxInt(usize)), 13));
}

test "gesture sequence requires matching press modifiers, position and precision" {
    const t = std.testing;
    var shifted = pixel(.press, 55, 50);
    shifted.mouse.mods.shift = true;
    var scaled = pixel(.press, 55, 50);
    scaled.mouse.pixel.?.cell_h = 21;
    for ([_]input.Event{ shifted, scaled, pixel(.press, 59, 50), pixel(.press, 65, 50), mouse(.press, 5) }) |next| {
        var g = Gesture{ .area = target };
        try t.expectEqual(.pressed, g.handle(pixel(.press, 55, 50), 0));
        try t.expectEqual(.clicked, g.handle(pixel(.release, 55, 50), 1));
        try t.expectEqual(.pressed, g.handle(next, 2));
        try t.expectEqual(1, g.clicks);
        var release = next;
        release.mouse.mods = .{};
        release.mouse.kind = .release;
        release.mouse.button = .none;
        try t.expectEqual(.clicked, g.handle(release, 3));
        try t.expectEqual(.pressed, g.handle(next, 4));
        try t.expectEqual(2, g.clicks);
    }
}

test "gesture interruption resets capture, late releases and completed sequences" {
    const t = std.testing;
    const down = pixel(.press, 55, 50);
    const up = pixel(.release, 55, 50);
    var hover = mouse(.move, 9);
    hover.mouse.button = .none;
    var scaled = up;
    scaled.mouse.pixel.?.cell_w = 11;
    const interruptions = [_]input.Event{ .paste_begin, .{ .key = .{ .code = .enter } }, .{ .focus = false } };
    for (interruptions ++ [_]input.Event{ hover, scaled, mouse(.move, 5), down }) |ev| {
        var g = Gesture{ .area = target };
        try t.expectEqual(.pressed, g.handle(down, 0));
        try t.expectEqual(.dragged, g.handle(pixel(.move, 48, 50), 1));
        try t.expectEqual(.cancelled, g.handle(ev, 2));
        try t.expectEqual(.ignored, g.handle(up, 3));
        try t.expectEqualDeep(Gesture{ .area = target }, g);
    }
    for (interruptions ++ [_]input.Event{ mouse(.press, 4), mouse(.press, 9) }) |ev| {
        var g = Gesture{ .area = target };
        try t.expectEqual(.pressed, g.handle(down, 0));
        try t.expectEqual(.clicked, g.handle(up, 1));
        try t.expectEqual(.ignored, g.handle(ev, 2));
        try t.expectEqual(0, g.clicks);
    }
}

test "gesture ignores other buttons during capture and clears on geometry change" {
    const t = std.testing;
    var g = Gesture{ .area = target };
    for ([_]input.MouseButton{ .right, .middle, .wheel_down }) |button| {
        try t.expectEqual(.pressed, g.handle(mouse(.press, 5), 0));
        var other = pixel(.press, 61, 45);
        other.mouse.button = button;
        for ([_]input.MouseKind{ .press, .move, .release, .press }) |kind| {
            other.mouse.kind = kind;
            try t.expectEqual(.ignored, g.handle(other, 0));
        }
        try t.expectEqual(.clicked, g.handle(mouse(.release, 5), 0));
        try t.expectEqual(.ignored, g.handle(other, 0));
        try t.expectEqual(0, g.clicks);
    }
    try t.expectEqual(.pressed, g.handle(mouse(.press, 5), 1));
    try t.expectEqual(.clicked, g.handle(mouse(.release, 5), 2));
    try t.expectEqual(.ignored, g.sync(.{ .x = 5, .y = 2, .w = 1, .h = 1 }));
    try t.expectEqual(0, g.clicks);
    try t.expectEqual(.pressed, g.handle(mouse(.press, 5), 3));
    try t.expectEqual(.cancelled, g.sync(.{}));
    try t.expectEqual(.ignored, g.handle(mouse(.release, 5), 4));
}
