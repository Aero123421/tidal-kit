const std = @import("std");
const t = std.testing;
const Gradient = @import("gradient.zig");
const Point = Gradient.Point;
const Sample = Gradient.Sample;
const colors = @import("color.zig");
const raster = @import("raster.zig");
const vector = @import("vector.zig");
const origin = Point{ .x = 0, .y = 0 };
const east = Point{ .x = 10, .y = 0 };
const stops = [_]Gradient.Stop{
    .{ .offset = 0, .color = 0x14397d },
    .{ .offset = 1, .color = 0xf4cb31 },
};

test "gradient projection and radius follow an arbitrary axis including negative positions" {
    const from = Point{ .x = 2, .y = -1 };
    const to = Point{ .x = 8, .y = 7 };
    const linear = try Gradient.init(.linear, .pad, from, to, &stops);
    const radial = try Gradient.init(.radial, .pad, from, to, &stops);
    const mid = colors.ramp(&.{ stops[0].color, stops[1].color }, 0.5);
    try t.expectEqual(stops[0].color, linear.sample(-1, -5).color);
    try t.expectEqual(stops[1].color, linear.sample(8, 7).color);
    try t.expectEqual(mid, linear.sample(5, 3).color);
    try t.expectEqual(mid, linear.sample(1, 6).color);
    try t.expectEqual(mid, radial.sample(-1, -5).color);
    try t.expectEqual(mid, radial.sample(2, 4).color);
    try t.expectEqual(stops[1].color, radial.sample(12, -1).color);
    const repeat = try Gradient.init(.linear, .repeat, origin, east, &stops);
    const mirror = try Gradient.init(.linear, .reflect, origin, east, &stops);
    for ([_]f32{ -3, 0, 10, 22.5, 31, 45 }) |x| {
        try t.expectEqualDeep(repeat.sample(x, 0), repeat.sample(x - 20, 0));
        try t.expectEqualDeep(mirror.sample(x, 0), mirror.sample(-x, 0));
        try t.expectEqualDeep(mirror.sample(x, 0), mirror.sample(20 - x, 0));
    }
    try t.expectEqual(stops[0].color, repeat.sample(10, 0).color);
    try t.expectEqual(stops[1].color, mirror.sample(10, 0).color);
}

test "gradient sweep advances clockwise with a stable seam and center" {
    const g = try Gradient.init(.sweep, .pad, origin, .{ .x = 0, .y = -3 }, &.{
        .{ .offset = 0, .color = 0 },
        .{ .offset = 0.25, .color = 1 },
        .{ .offset = 0.5, .color = 2 },
        .{ .offset = 0.75, .color = 3 },
        .{ .offset = 1, .color = 4 },
    });
    try t.expectEqual(0, g.sample(0, 0).color);
    try t.expectEqual(0, g.sample(0, -2).color);
    try t.expectEqual(1, g.sample(2, 0).color);
    try t.expectEqual(2, g.sample(0, 2).color);
    try t.expectEqual(3, g.sample(-2, 0).color);
    try t.expectEqual(4, g.sample(-0.00001, -2).color);
}

test "gradient stops keep exact edges, retain input by value and fade without darkening" {
    var ramp = [_]Gradient.Stop{
        .{ .offset = 0.1, .color = 0x1133cc },
        .{ .offset = 0.3, .color = 0x22ddff },
        .{ .offset = 0.3, .color = 0x003300 },
        .{ .offset = 0.3, .color = 0xdc5100 },
        .{ .offset = 0.8, .color = 0x000000, .alpha = 0 },
    };
    const g = try Gradient.init(.linear, .pad, origin, east, &ramp);
    @memset(&ramp, .{ .offset = 0, .color = 0 });
    try t.expectEqual(0x1133cc, g.sample(0, 1).color);
    try t.expectEqual(0x22ddff, g.sample(2.9999, 1).color);
    try t.expectEqual(0xdc5100, g.sample(3, 1).color);
    try t.expectEqual(Sample{ .color = 0xdc5100, .alpha = 128 }, g.sample(5.5, 1));
    try t.expectEqual(64, g.sample(5.5, 1).opacity(128));
    try t.expectEqual(0, g.sample(9, 1).alpha);
    const mirrored = try Gradient.init(.linear, .reflect, origin, east, &.{
        .{ .offset = 0, .color = 0xffffff, .alpha = 0 },
        .{ .offset = 0.5, .color = 0x112233, .alpha = 128 },
    });
    try t.expectEqual(Sample{ .color = 0x112233, .alpha = 64 }, mirrored.sample(-2.5, 0));
}

test "gradient rejects malformed axes and stops and covers subnormal radii" {
    const nan = std.math.nan(f32);
    const inf = std.math.inf(f32);
    for ([_]Point{ origin, .{ .x = nan, .y = 2 }, .{ .x = 3, .y = inf }, .{ .x = 1048577, .y = -1 } }) |end| {
        try t.expectError(error.InvalidAxis, Gradient.init(.linear, .pad, origin, end, &stops));
        try t.expectError(error.InvalidAxis, Gradient.init(.linear, .pad, end, origin, &stops));
    }
    const subnormal: f32 = @bitCast(@as(u32, 1));
    const tiny = try Gradient.init(.radial, .pad, origin, .{ .x = subnormal, .y = 0 }, &stops);
    try t.expectEqual(stops[1].color, tiny.sample(0, subnormal).color);
    try t.expectEqual(Sample{ .color = 0, .alpha = 0 }, tiny.sample(inf, 0));
    const tiny_edge = try Gradient.init(.linear, .reflect, origin, east, &.{
        .{ .offset = 0, .color = 0 },
        .{ .offset = 1.0e-20, .color = 0xffeedd },
    });
    try t.expectEqual(0xffeedd, tiny_edge.sample(-1.0e-18, 0).color);
    var invalid = stops;
    for ([_]f32{ nan, inf, -1, 1.01 }) |bad| {
        invalid[1].offset = bad;
        try t.expectError(error.InvalidStops, Gradient.init(.radial, .pad, origin, east, &invalid));
    }
    invalid[0].offset = 1;
    invalid[1].offset = 0.9;
    try t.expectError(error.InvalidStops, Gradient.init(.radial, .pad, origin, east, &invalid));
    invalid[1].offset = 1;
    invalid[1].color = 0x1000000;
    try t.expectError(error.InvalidStops, Gradient.init(.radial, .pad, origin, east, &invalid));
    try t.expectError(error.InvalidStops, Gradient.init(.linear, .repeat, origin, east, stops[0..1]));
    try t.expectError(error.InvalidStops, Gradient.init(.linear, .repeat, origin, east, &(stops ** 9)));
}

test "the same gradient sampled as a path and a rectangle agrees through transforms and clips" {
    var a: [71 * 32 * 3]u8 = undefined;
    var b: [a.len]u8 = undefined;
    const ca = (try raster.Surface.init(71, 32, &a)).canvas();
    const cb = (try raster.Surface.init(71, 32, &b)).canvas();
    const clip = raster.Rect{ .x = 3, .y = 5, .w = 61, .h = 22 };
    const rect = raster.Rect{ .x = 1, .y = 3, .w = 58, .h = 28 };
    var storage: [4]vector.Vertex = undefined;
    var path = vector.Path.init(&storage);
    try path.moveTo(0, 0);
    try path.lineTo(29, 0);
    try path.lineTo(29, 14);
    try path.lineTo(0, 14);
    try path.close();
    const m = (vector.Transform{}).scaled(2, 2).translated(1, 3);
    for (std.enums.values(Gradient.Kind)) |kind| {
        for (std.enums.values(Gradient.Spread)) |spread| {
            for ([_]f32{ 28, 43 }) |x1| {
                const g = try Gradient.init(kind, spread, .{ .x = 28, .y = 11 }, .{ .x = x1, .y = 18 }, &.{
                    .{ .offset = 0, .color = 0xbbeeff, .alpha = 5 },
                    .{ .offset = 0.4, .color = 0xff3300, .alpha = 201 },
                    .{ .offset = 0.4, .color = 0xffde4f, .alpha = 128 },
                    .{ .offset = 1, .color = 0xfffcf1 },
                });
                ca.clear(0x0b0302);
                cb.clear(0x0b0302);
                ca.clip(clip).paintRect(rect, 0, &g, 173);
                try path.fill(cb.clip(clip), .{ .alpha = 173, .transform = m, .gradient = &g });
                try t.expectEqualSlices(u8, &a, &b);
            }
        }
    }
}

test "gradient coverage equals solid coverage at round corners, overlaps and clips" {
    var a: [31 * 19 * 3]u8 = undefined;
    var b: [a.len]u8 = undefined;
    const ca = (try raster.Surface.init(31, 19, &a)).canvas();
    const cb = (try raster.Surface.init(31, 19, &b)).canvas();
    const clip = raster.Rect{ .x = 4, .y = 1, .w = 25.5, .h = 18 };
    const rect = raster.Rect{ .x = 1.25, .y = 1.2, .w = 28, .h = 17 };
    const rgb = 0x00c8bb;
    const g = try Gradient.init(.sweep, .reflect, origin, east, &.{
        .{ .offset = 0, .color = rgb }, .{ .offset = 1, .color = rgb },
    });
    ca.clear(0xefb87a);
    cb.clear(0xefb87a);
    var points: [32]vector.Vertex = undefined;
    var path = vector.Path.init(&points);
    try path.moveTo(-2, 12);
    try path.cubicTo(12, -10, 29, 28, 33, 4);
    try path.lineTo(1, 9);
    for ([_]u8{ 0, 1, 47, 128, 255 }) |alpha| {
        ca.clip(clip).paintRect(rect, 7.4, &g, alpha);
        cb.clip(clip).rect(rect, 7.4, rgb, alpha);
        try t.expectEqualSlices(u8, &a, &b);
        try path.stroke(ca.clip(clip), .{ .width = 3.73, .alpha = alpha, .gradient = &g });
        try path.stroke(cb.clip(clip), .{ .width = 3.73, .alpha = alpha, .color = rgb });
        try t.expectEqualSlices(u8, &a, &b);
    }
}
