//! Linear, radial and sweep paint in absolute device coordinates. The
//! value owns all its stops. Prepare once and share across shapes.
const std = @import("std");
const RampStop = @import("color.zig").RampStop;
const Gradient = @This();
test {
    _ = @import("gradient_test.zig");
}

pub const max_stops = 16;
pub const Kind = enum { linear, radial, sweep };
pub const Spread = enum { pad, repeat, reflect };
pub const Point = struct {
    x: f32,
    y: f32,

    fn valid(self: Point) bool {
        return @abs(self.x) <= 1048576 and @abs(self.y) <= 1048576;
    }
};
pub const Stop = struct { offset: f32, color: u32, alpha: u8 = 255 };
pub const Sample = struct {
    color: u32,
    alpha: u8,

    /// Overall opacity and stop opacity are independent.
    pub fn opacity(s: Sample, amount: u8) u8 {
        return @intCast((@as(u16, s.alpha) * amount + 127) / 255);
    }
};
pub const Error = error{ InvalidAxis, InvalidStops };
const Prepared = struct {
    offset: f32,
    color: RampStop,
    alpha: u8,

    fn exact(self: Prepared) Sample {
        return .{ .color = self.color.rgb, .alpha = self.alpha };
    }

    fn at(a: Prepared, b: Prepared, value: f32) Sample {
        if (value == a.offset) return a.exact();
        const t = (@as(f64, value) - a.offset) / (@as(f64, b.offset) - a.offset);
        if (a.alpha == b.alpha) return .{ .color = a.color.mix(b.color, t), .alpha = a.alpha };
        // Weight the colors by their contribution to the visible sample.
        // A fully transparent endpoint cannot darken a fade.
        const second = t * @as(f64, @floatFromInt(b.alpha));
        const alpha = (1 - t) * @as(f64, @floatFromInt(a.alpha)) + second;
        return .{ .color = a.color.mix(b.color, second / alpha), .alpha = @intFromFloat(alpha + 0.5) };
    }
};

kind: Kind,
spread: Spread,
origin: Point,
dx: f64,
dy: f64,
norm2: f64,
stops: [max_stops]Prepared = undefined,
count: usize,

/// The points define a linear axis, a radius or the start ray of one
/// clockwise turn. Equal offsets create a hard edge. At the edge the
/// last stop at that offset wins.
pub fn init(kind: Kind, spread: Spread, from: Point, to: Point, stops: []const Stop) Error!Gradient {
    if (!from.valid() or !to.valid() or (from.x == to.x and from.y == to.y)) return error.InvalidAxis;
    if (stops.len < 2 or stops.len > max_stops) return error.InvalidStops;
    // Even differences between adjacent subnormal f32s square safely in f64.
    const dx = @as(f64, to.x) - from.x;
    const dy = @as(f64, to.y) - from.y;
    var result = Gradient{
        .kind = kind,
        .spread = spread,
        .origin = from,
        .dx = dx,
        .dy = dy,
        .norm2 = dx * dx + dy * dy,
        .count = stops.len,
    };
    var previous: f32 = 0;
    for (stops, result.stops[0..stops.len]) |s, *entry| {
        if (!(s.offset >= previous and s.offset <= 1) or s.color > 0xffffff) return error.InvalidStops;
        previous = s.offset;
        entry.* = .{ .offset = s.offset, .color = RampStop.init(s.color), .alpha = s.alpha };
    }
    return result;
}

/// Sample an exact device point. The rasterizer passes pixel centers.
/// An invalid sample location returns transparent black.
pub fn sample(self: *const Gradient, x: f32, y: f32) Sample {
    if (!std.math.isFinite(x) or !std.math.isFinite(y)) return .{ .color = 0, .alpha = 0 };
    const rx = @as(f64, x) - self.origin.x;
    const ry = @as(f64, y) - self.origin.y;
    const t = switch (self.kind) {
        .linear => (rx * self.dx + ry * self.dy) / self.norm2,
        .radial => @sqrt((rx * rx + ry * ry) / self.norm2),
        .sweep => blk: {
            if (rx == 0 and ry == 0) break :blk 0;
            const angle = std.math.atan2(self.dx * ry - self.dy * rx, self.dx * rx + self.dy * ry);
            const turns = angle / std.math.tau;
            break :blk if (turns < 0) 1 + turns else turns;
        },
    };
    const value: f32 = @floatCast(switch (self.spread) {
        .pad => std.math.clamp(t, 0, 1),
        .repeat => t - @floor(t),
        .reflect => blk: {
            const u = @abs(t) - 2 * @floor(@abs(t) * 0.5);
            break :blk if (u > 1) 2 - u else u;
        },
    });
    const stops = self.stops[0..self.count];
    if (value < stops[0].offset) return stops[0].exact();
    if (value >= stops[stops.len - 1].offset) return stops[stops.len - 1].exact();
    var lo: usize = 0;
    var hi = stops.len - 1;
    while (hi > lo + 1) {
        const mid = (lo + hi) / 2;
        if (stops[mid].offset <= value) lo = mid else hi = mid;
    }
    return Prepared.at(stops[lo], stops[hi], value);
}
