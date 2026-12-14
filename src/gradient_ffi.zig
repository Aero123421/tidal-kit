//! Borrowed, fixed-size C / Wasm paint descriptor. Packed Wasm input
//! may begin at any byte. Read only the declared prefix of the stops.
const std = @import("std");
const Gradient = @import("gradient.zig");
const Stop = extern struct { offset: f32, rgb: u32, alpha: u32 };
pub const Paint = extern struct {
    kind: u32,
    spread: u32,
    count: u32,
    x0: f32,
    y0: f32,
    x1: f32,
    y1: f32,
    stops: [Gradient.max_stops]Stop,
};

pub fn decode(raw: ?*align(1) const Paint) ?Gradient {
    const p = raw orelse return null;
    const kind = std.meta.intToEnum(Gradient.Kind, p.kind) catch return null;
    const spread = std.meta.intToEnum(Gradient.Spread, p.spread) catch return null;
    if (p.count < 2 or p.count > Gradient.max_stops) return null;
    var stops: [Gradient.max_stops]Gradient.Stop = undefined;
    for (stops[0..p.count], p.stops[0..p.count]) |*out, *s| {
        out.* = .{ .offset = s.offset, .color = s.rgb, .alpha = std.math.cast(u8, s.alpha) orelse return null };
    }
    return Gradient.init(kind, spread, .{ .x = p.x0, .y = p.y0 }, .{ .x = p.x1, .y = p.y1 }, stops[0..p.count]) catch null;
}

export fn tidal_pixels_sample_gradient(raw: ?*align(1) const Paint, x: f32, y: f32, out: ?*align(1) [2]u32) u32 {
    if (!(@abs(x) <= 1048576 and @abs(y) <= 1048576)) return 0;
    const paint = decode(raw) orelse return 0;
    const sample = paint.sample(x, y);
    (out orelse return 0).* = .{ sample.color, sample.alpha };
    return 1;
}

test "gradient C sample accepts packed data and rejects invalid input atomically" {
    const t = std.testing;
    try t.expectEqual(220, @sizeOf(Paint));
    var data: [@sizeOf(Paint) + 1]u8 align(4) = @splat(0xff);
    const paint: *align(1) Paint = @ptrCast(&data[1]);
    paint.kind = 0;
    paint.spread = 0;
    paint.count = 2;
    paint.x0 = 1;
    paint.y0 = 2;
    paint.x1 = 5;
    paint.y1 = 2;
    paint.stops[0] = .{ .offset = 0, .rgb = 0x445566, .alpha = 0 };
    paint.stops[1] = .{ .offset = 1, .rgb = 0x112233, .alpha = 255 };
    var buf: [9]u8 align(4) = undefined;
    const result: *align(1) [2]u32 = @ptrCast(&buf[1]);
    try t.expectEqual(1, tidal_pixels_sample_gradient(paint, 3, 2, result));
    const expected = [_]u32{ 0x112233, 128 };
    try t.expectEqual(expected, result.*);
    try t.expectEqual(0, tidal_pixels_sample_gradient(paint, 4, 2, null));
    try t.expectEqual(0, tidal_pixels_sample_gradient(null, 4, 2, result));
    try t.expectEqual(0, tidal_pixels_sample_gradient(paint, std.math.nan(f32), 2, result));
    try t.expectEqual(0, tidal_pixels_sample_gradient(paint, 4, -1048577, result));
    inline for (.{ "kind", "spread", "count", "count" }, .{ 3, std.math.maxInt(u32), 1, 17 }) |name, bad| {
        const saved = @field(paint, name);
        @field(paint, name) = bad;
        try t.expectEqual(0, tidal_pixels_sample_gradient(paint, 4, 2, result));
        @field(paint, name) = saved;
    }
    paint.stops[1].alpha = 256;
    try t.expectEqual(0, tidal_pixels_sample_gradient(paint, 4, 2, result));
    paint.stops[1].alpha = 0;
    paint.stops[1].rgb = 0x1000000;
    try t.expectEqual(0, tidal_pixels_sample_gradient(paint, 4, 2, result));
    try t.expectEqual(expected, result.*);
}
