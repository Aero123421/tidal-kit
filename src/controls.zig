//! Immediate pixel controls. Rebuild bounds on each draw, route input against
//! the last painted frame. IDs survive reordering and drag capture.
const std = @import("std");
const raster = @import("raster.zig");
const Rect = raster.Rect;
const Canvas = raster.Canvas;
pub fn box(x: f32, y: f32, w: f32, h: f32) Rect {
    return .{ .x = x, .y = y, .w = w, .h = h };
}
pub fn inset(r: Rect, k: f32) Rect {
    return box(r.x + k, r.y + k, r.w - 2 * k, r.h - 2 * k);
}
pub fn inside(r: Rect, x: f32, y: f32) bool {
    return x >= r.x and y >= r.y and x < r.x + r.w and y < r.y + r.h;
}
pub const Phase = enum { move, down, up, cancel };
pub const Kind = enum { button, slider };

// Map the first and last cell centers inside the half-open track to 0 and
// 1. A single addressable cell gets the midpoint. Drag beyond it to reach
// either endpoint. Fractional bounds use the same center test as hit().
fn cellFraction(r: Rect, x: f32) f32 {
    const first = @ceil(r.x - 0.5) + 0.5;
    const last = @ceil(r.x + r.w - 0.5) - 0.5;
    if (x < first) return 0;
    if (x > last) return 1;
    if (last <= first) return 0.5;
    return (x - first) / (last - first);
}

pub const Style = struct {
    accent: u32 = 0x85f8ea,
    ink: u32 = 0xf8fcff,
    base: u32 = 0x101627,
    pub fn glass(s: Style, c: Canvas, r: Rect, round: f32, blur: usize, tint: u8, scratch: []u8) !void {
        c.shadow(box(r.x, r.y + round * 0.24, r.w, r.h), round, round * 0.94, 0, 84);
        try c.glass(r, round, blur, s.base, tint, scratch);
        c.gradient(r, round, 0xffffff, 0x343954, 19);
        c.border(r, round, 1, s.ink, 45);
    }
    pub fn slider(s: Style, c: Canvas, r: Rect, fraction: f32, active: bool) void {
        const k = std.math.clamp(fraction, 0, 1);
        const cy = r.y + r.h * 0.5;
        const u = r.h / 30;
        c.rect(box(r.x, cy - 2 * u, r.w, 4 * u), 2 * u, s.ink, 43);
        c.rect(box(r.x, cy - 2 * u, r.w * k, 4 * u), 2 * u, s.accent, 248);
        const x = r.x + r.w * k;
        if (active) c.circle(x, cy, 12 * u, s.accent, 48);
        c.circle(x, cy, 6 * u, s.ink, 255);
    }
};
pub fn Group(comptime Id: type, comptime capacity: usize) type {
    return struct {
        const Self = @This();
        const Target = struct { id: Id, r: Rect, kind: Kind };
        pub const Change = struct { id: Id, value: ?f32 = null };
        targets: [capacity]Target = undefined,
        len: usize = 0,
        focus: ?Id = null,
        hover: ?Id = null,
        held: ?Id = null,
        slider_origin: ?Rect = null,
        pub fn begin(self: *Self) void {
            self.len = 0;
        }
        pub fn end(self: *Self) void {
            if (self.find(self.focus) == null) self.focus = null;
            if (self.find(self.hover) == null) self.hover = null;
            // A layout change can move a different value under a stationary
            // pointer. Keep a grab through reordering, but never remap it.
            if (self.find(self.held)) |i| {
                const t = self.targets[i];
                const track: ?Rect = if (t.kind == .slider) t.r else null;
                if (std.meta.eql(track, self.slider_origin)) return;
                if (self.hover == self.held) self.hover = null;
            }
            self.release();
        }
        fn release(self: *Self) void {
            self.held = null;
            self.slider_origin = null;
        }
        fn find(self: *const Self, id: ?Id) ?usize {
            const key = id orelse return null;
            for (self.targets[0..self.len], 0..) |v, i| if (v.id == key) return i;
            return null;
        }
        pub fn add(self: *Self, id: Id, r: Rect, kind: Kind) !void {
            if (self.find(id) != null) return error.DuplicateId;
            if (self.len == capacity) return error.ControlsFull;
            if (!r.valid()) return error.InvalidBounds;
            self.targets[self.len] = .{ .id = id, .r = r, .kind = kind };
            self.len += 1;
        }
        pub fn active(self: *const Self, id: Id) bool {
            return self.held == id or self.hover == id or self.focus == id;
        }
        pub fn next(self: *Self, back: bool) void {
            if (self.len == 0) {
                self.focus = null;
                return;
            }
            const i = self.find(self.focus) orelse {
                self.focus = self.targets[if (back) self.len - 1 else 0].id;
                return;
            };
            self.focus = self.targets[(if (back) i + self.len - 1 else i + 1) % self.len].id;
        }
        pub fn hit(self: *const Self, x: f32, y: f32) ?Id {
            var i = self.len;
            while (i != 0) {
                i -= 1;
                const v = self.targets[i];
                if (inside(v.r, x, y)) return v.id;
            }
            return null;
        }
        /// Continuous coordinates in the same units as the registered boxes.
        pub fn pointer(self: *Self, phase: Phase, x: f32, y: f32) ?Change {
            return self.pointerAt(phase, x, y, false);
        }
        /// Zero-based terminal cells. Slider endpoints align with the first
        /// and last cells. A one-cell slider reports 0.5 until dragged out.
        pub fn pointerCell(self: *Self, phase: Phase, x: usize, y: usize) ?Change {
            return self.pointerAt(phase, @as(f32, @floatFromInt(x)) + 0.5, @as(f32, @floatFromInt(y)) + 0.5, true);
        }
        fn pointerAt(self: *Self, phase: Phase, x: f32, y: f32, cells: bool) ?Change {
            if (phase == .cancel or !std.math.isFinite(x) or !std.math.isFinite(y)) {
                self.release();
                self.hover = null;
                return null;
            }
            self.hover = self.hit(x, y);
            if (phase == .down) {
                self.release();
                self.held = self.hover;
                self.focus = null;
            }
            const id = self.held orelse return null;
            if (phase == .up) self.release();
            const t = self.targets[self.find(id) orelse return null];
            if (t.kind == .slider) {
                if (phase == .down) self.slider_origin = t.r;
                return .{ .id = id, .value = if (cells) cellFraction(t.r, x) else std.math.clamp((x - t.r.x) / t.r.w, 0, 1) };
            }
            if (phase == .up and self.hover == id) return .{ .id = id };
            return null;
        }
    };
}
test "layer priority, stable focus and drag capture" {
    const expect = std.testing.expect;
    var group = Group(u8, 2){};
    const r = box(12, 20, 100, 30);
    try group.add(1, r, .button);
    try group.add(2, r, .slider);
    try std.testing.expectError(error.ControlsFull, group.add(3, r, .button));
    try std.testing.expectError(error.DuplicateId, group.add(1, r, .button));
    try expect(group.pointer(.down, 62, 36).?.value.? == 0.5);
    try expect(group.pointer(.move, 142, 100).?.value.? == 1);
    try expect(group.pointer(.up, 0, 0).?.value.? == 0);
    try expect(group.held == null);
    group.next(true);
    try expect(group.focus == 2);
    group.begin();
    try group.add(1, r, .button);
    group.end();
    try expect(group.focus == null);
    try expect(group.pointer(.down, 63, 25) == null);
    try expect(group.pointer(.up, 63, 25).?.id == 1);
    try expect(group.pointer(.down, 63, 25) == null);
    try expect(group.pointer(.up, 1, 1) == null);
}

test "cell sliders include endpoints and preserve continuous pixel precision" {
    const t = std.testing;
    var group = Group(u8, 1){};
    for ([_]usize{ 1, 2, 3, 15, 80, 1024 }) |width| {
        group.begin();
        try group.add(1, box(4, 3, @floatFromInt(width), 1), .slider);
        group.end();
        try t.expect(group.pointerCell(.down, 3, 3) == null);
        for (0..width) |x| {
            const value = group.pointerCell(.down, x + 4, 3).?.value.?;
            const expected = if (width == 1) 0.5 else @as(f32, @floatFromInt(x)) / @as(f32, @floatFromInt(width - 1));
            try t.expectEqual(expected, value);
        }
        try t.expectEqual(0, group.pointerCell(.move, 3, 7).?.value.?);
        try t.expectEqual(1, group.pointerCell(.up, width + 4, 7).?.value.?);
        try t.expect(group.held == null);
    }
    group.begin();
    try group.add(1, box(3.5, 1, 2, 2), .slider);
    group.end();
    try t.expectEqual(0, group.pointerCell(.down, 3, 1).?.value.?);
    try t.expectEqual(1, group.pointerCell(.up, 4, 1).?.value.?);
    try t.expect(group.pointerCell(.down, 5, 1) == null);
    try t.expectEqual(0.125, group.pointer(.down, 3.75, 1.25).?.value.?);
    try t.expectEqual(0.875, group.pointer(.up, 5.25, 1.25).?.value.?);
}

test "reordered sliders stay captured until their track or kind changes" {
    const t = std.testing;
    var group = Group(u8, 2){};
    const track = box(10, 0, 20, 1);
    try group.add(1, track, .slider);
    try t.expectEqual(0.5, group.pointer(.down, 20, 0).?.value.?);
    group.begin();
    try group.add(2, box(0, 0, 5, 1), .button);
    try group.add(1, track, .slider);
    group.end();
    try t.expectEqual(1, group.pointer(.move, 31, 0).?.value.?);
    for ([_]Rect{ box(10, 0, 40, 1), box(15, 0, 40, 1), box(15, 0, 40, 1) }, [_]Kind{ .slider, .slider, .button }) |r, kind| {
        _ = group.pointer(.down, 20, 0);
        group.begin();
        try group.add(1, r, kind);
        group.end();
        try t.expect(group.held == null);
        try t.expect(group.pointer(.up, 20, 0) == null);
    }
}
