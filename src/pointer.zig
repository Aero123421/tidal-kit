//! SGR pixel mouse mode (1016) for opt-in terminal sessions. Cell and pixel
//! reports share a wire format, so never switch units on an unconfirmed reply.
//! State transitions queue output for a regular read, never a partial write.
const std = @import("std");
const input = @import("input.zig");
const ms = std.time.ns_per_ms;
const never = std.math.maxInt(u64);
pub const query = "\x1b[?1016$p";
pub const reset = "\x1b[?1016l";
const enable = "\x1b[?1016h" ++ query;
const rollback = reset ++ "\x1b[?1006h" ++ query;

pub const Mode = enum {
    off,
    /// Recognize only local Kitty sessions with an explicit window ID.
    auto,
    /// The caller knows the terminal counts from (0, 0), as in Kitty 0.41.
    zero_based,
    /// The caller knows the terminal counts from (1, 1), as in xterm 398.
    one_based,
};

pub const Geometry = struct {
    cols: u16,
    rows: u16,
    w: u16,
    h: u16,

    /// Window metrics may include padding or be entirely absent. Never
    /// guess the cell width or truncate a fractional cell edge.
    pub fn init(cols: u16, rows: u16, width: u16, height: u16) ?Geometry {
        if (cols == 0 or rows == 0 or width < cols or height < rows) return null;
        if (width % cols != 0 or height % rows != 0) return null;
        return .{ .cols = cols, .rows = rows, .w = width / cols, .h = height / rows };
    }

    fn translate(g: Geometry, wire: input.SgrMouse, origin: u1) ?input.Event {
        const x = wire.x - origin;
        const y = wire.y - origin;
        const valid_x = x >= 0 and x < @as(i32, g.w) * g.cols;
        const valid_y = y >= 0 and y < @as(i32, g.h) * g.rows;
        if ((!valid_x or !valid_y) and wire.kind != .release) return null;
        // A release in the terminal padding must still end capture. Keep
        // each usable coordinate, but never activate a widget at the edge.
        const col = if (valid_x) @as(u16, @intCast(x)) / g.w else g.cols;
        const row = if (valid_y) @as(u16, @intCast(y)) / g.h else g.rows;
        return wire.at(col, row, if (valid_x and valid_y) .{
            .x = @intCast(x),
            .y = @intCast(y),
            .cell_w = g.w,
            .cell_h = g.h,
        } else null);
    }
};

pub const Tracker = struct {
    const Phase = enum { cells, probing, ready, enabling, pixels, fallback, resetting };
    phase: Phase = .cells,
    deadline: u64 = never,
    origin: u1 = 0,
    touched: bool = false,

    pub fn start(origin: u1, now: u64) Tracker {
        return .{ .phase = .probing, .origin = origin, .deadline = now +| 1000 * ms };
    }

    pub fn listening(self: Tracker) bool {
        return self.phase != .cells;
    }

    pub fn needsGeometry(self: Tracker) bool {
        return self.phase == .pixels;
    }

    /// An out-of-band geometry request expired. Only reset the terminal
    /// if we had actually attempted to switch it into pixel units.
    pub fn geometryLost(self: *Tracker) void {
        switch (self.phase) {
            .probing, .ready => self.settle(.cells),
            .enabling, .pixels => self.settle(.fallback),
            else => {},
        }
    }

    fn settle(self: *Tracker, phase: Phase) void {
        self.phase = phase;
        self.deadline = never;
    }

    /// Report values come from DECRPM. 2 means reset and supported, 1
    /// means set. Replies only count in the matching transaction.
    pub fn response(self: *Tracker, status: u8) void {
        switch (self.phase) {
            .probing => if (status == 2) {
                self.phase = .ready;
            } else self.settle(.cells),
            .enabling => self.settle(if (status == 1) .pixels else .fallback),
            .resetting => if (status == 2) self.settle(.cells),
            else => {},
        }
    }

    pub fn event(self: *Tracker, wire: input.SgrMouse, grid: ?Geometry) ?input.Event {
        return switch (self.phase) {
            .pixels => if (grid) |g| g.translate(wire, self.origin) else blk: {
                // Geometry was lost during resize. A release is meaningful
                // even without coordinates. Reject other ambiguous input.
                self.settle(.fallback);
                break :blk if (wire.kind == .release) wire.at(65535, 65535, null) else null;
            },
            .probing, .ready, .cells => blk: {
                // Never change units during a drag initiated in cell mode.
                if (wire.kind == .press and (wire.button == .left or wire.button == .middle or wire.button == .right))
                    self.settle(.cells);
                break :blk wire.cells();
            },
            .enabling, .fallback, .resetting => if (wire.kind == .release) wire.at(65535, 65535, null) else null,
        };
    }

    /// Called after consuming the current packet, outside any write. Inputs
    /// continue to flow while waiting for an acknowledgement. No retry loop.
    pub fn output(self: *Tracker, now: u64, can_enable: bool) []const u8 {
        if (now >= self.deadline) switch (self.phase) {
            .probing, .ready, .resetting => self.settle(.cells),
            .enabling => self.settle(.fallback),
            else => {},
        };
        switch (self.phase) {
            .ready => {
                if (!can_enable) {
                    self.settle(.cells);
                    return "";
                }
                self.phase = .enabling;
                self.touched = true;
                self.deadline = now +| 250 * ms;
                return enable;
            },
            .fallback => {
                self.phase = .resetting;
                self.deadline = now +| 250 * ms;
                return rollback;
            },
            else => return "",
        }
    }
};

const t = std.testing;
const left = input.SgrMouse{ .x = 10, .y = 21, .button = .left, .kind = .press, .mods = .{} };

test "adjacent pixels keep their actual origin and distinct subcell positions" {
    const g = Geometry.init(96, 24, 960, 504).?;
    var s = Tracker.start(0, 0);
    s.response(2);
    try t.expectEqualStrings(enable, s.output(1, true));
    try t.expect(s.event(left, g) == null);
    s.response(1);
    const a = s.event(left, g).?.mouse;
    try t.expect(a.x == 1 and a.y == 1);
    try t.expectEqual(1.05, a.position().x);
    var moved = left;
    moved.x += 1;
    moved.kind = .move;
    const b = s.event(moved, g).?.mouse;
    try t.expectEqual(1, b.x);
    try t.expectEqual(1.15, b.position().x);
    moved.x = -1;
    try t.expect(s.event(moved, g) == null);
    moved.kind = .release;
    const release = s.event(moved, g).?.mouse;
    try t.expect(release.pixel == null and release.x == 96 and release.y == 1);
    const one = g.translate(left, 1).?.mouse;
    try t.expect(one.x == 0 and one.y == 0);
    try t.expectEqual(9, one.pixel.?.x);
    try t.expectEqual(20, one.pixel.?.y);
    moved.x = 0;
    moved.y = 0;
    try t.expectEqual(0, g.translate(moved, 0).?.mouse.pixel.?.x);
    try t.expect(g.translate(moved, 1).?.mouse.pixel == null);
}

test "lost replies, late reports and changed geometry cannot turn cells into pixels" {
    try t.expect(Geometry.init(0, 1, 10, 20) == null);
    try t.expect(Geometry.init(47, 13, 571, 337) == null);
    try t.expect(Geometry.init(80, 24, 0, 0) == null);
    var s = Tracker.start(1, 0);
    try t.expectEqualStrings("", s.output(1001 * ms, true));
    s.response(2);
    try t.expect(!s.listening());
    try t.expectEqual(9, s.event(left, null).?.mouse.x);
    s = Tracker.start(1, 0);
    s.response(2);
    try t.expectEqualStrings(enable, s.output(0, true));
    try t.expectEqualStrings(rollback, s.output(250 * ms, true));
    s.response(1);
    try t.expect(s.event(left, null) == null);
    try t.expectEqualStrings("", s.output(500 * ms, true));
    try t.expect(!s.listening());
    s = Tracker.start(1, 0);
    s.response(2);
    try t.expectEqualStrings(enable, s.output(1, true));
    s.response(1);
    try t.expect(s.event(left, null) == null);
    try t.expectEqualStrings(rollback, s.output(2, true));
    s.response(2);
    try t.expect(!s.listening());
}

test "a cell drag or unavailable geometry prevents activation" {
    var s = Tracker.start(1, 0);
    s.response(2);
    try t.expectEqual(9, s.event(left, null).?.mouse.x);
    try t.expectEqualStrings("", s.output(0, true));
    try t.expect(!s.listening() and !s.touched);
    s = Tracker.start(1, 0);
    s.response(2);
    try t.expectEqualStrings("", s.output(0, false));
    try t.expect(!s.listening() and !s.touched);
}
