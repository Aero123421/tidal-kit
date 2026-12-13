//! Source-space RGB24 sampling. The caller tests the display pixel's center
//! against the viewport with the same inverse projection used for picking.
const std = @import("std");
const image = @import("image.zig");
const Image = image.Image;
const Point = image.Viewport.Position;
const Color = [3]u8;

pub const Sampling = enum(u32) { auto, nearest, linear };

pub fn sample(source: Image, p: Point, magnification: f64, mode: Sampling) Color {
    if (mode == .linear) return bilinear(source, p);
    if (mode == .auto and magnification < 1) return average(source, p, 0.5 / magnification);
    return texel(source, @intFromFloat(p.x), @intFromFloat(p.y));
}

inline fn texel(source: Image, x: usize, y: usize) Color {
    return source.bytes[3 * (y * source.w + x) ..][0..3].*;
}

fn float(n: usize) f64 {
    return @floatFromInt(n);
}

const Taps = struct {
    first: usize,
    second: usize,
    weight: u32,

    fn at(pos: f64, size: usize) Taps {
        const u = std.math.clamp(pos - 0.5, 0, float(size - 1));
        const first: usize = @intFromFloat(u);
        return .{ .first = first, .second = @min(first + 1, size - 1), .weight = @intFromFloat((u - float(first)) * 256 + 0.5) };
    }
};

fn bilinear(source: Image, p: Point) Color {
    const x = Taps.at(p.x, source.w);
    const y = Taps.at(p.y, source.h);
    const tl = texel(source, x.first, y.first);
    const tr = texel(source, x.second, y.first);
    const bl = texel(source, x.first, y.second);
    const br = texel(source, x.second, y.second);
    var out: Color = undefined;
    inline for (0..3) |i| {
        const top = tl[i] * (256 - x.weight) + tr[i] * x.weight;
        const bottom = bl[i] * (256 - x.weight) + br[i] * x.weight;
        out[i] = @intCast((top * (256 - y.weight) + bottom * y.weight + 32768) >> 16);
    }
    return out;
}

// Quantize just the covered edges, never the projection itself. With 12
// fractional bits a weighted byte fits u32. The whole sum over the largest
// legal image (2^24 pixels) fits u64. Crop the footprint at source edges.
const Coverage = struct {
    start: u32,
    end: u32,
    const unit = 1 << 12;

    fn init(center: f64, half: f64, size: usize) Coverage {
        return .{
            .start = @intFromFloat(@max(0, center - half) * unit + 0.5),
            .end = @intFromFloat(@min(float(size), center + half) * unit + 0.5),
        };
    }

    fn weight(c: Coverage, i: usize) u32 {
        const low = @as(u32, @intCast(i)) * unit;
        return @min(c.end, low + unit) - @max(c.start, low);
    }
};

fn average(source: Image, p: Point, half: f64) Color {
    const h = Coverage.init(p.x, half, source.w);
    const v = Coverage.init(p.y, half, source.h);
    const unit = Coverage.unit;
    const area = @as(u64, h.end - h.start) * (v.end - v.start);
    var sum = [_]u64{0} ** 3;
    for (v.start / unit..(v.end + unit - 1) / unit) |y| {
        const height = v.weight(y);
        for (h.start / unit..(h.end + unit - 1) / unit) |x| {
            const weight = height * h.weight(x);
            const rgb = texel(source, x, y);
            inline for (0..3) |i| sum[i] += weight * rgb[i];
        }
    }
    var out: Color = undefined;
    inline for (0..3) |i| out[i] = @intCast((sum[i] + area / 2) / area);
    return out;
}

test "a one-pixel detail contributes its fractional area when reduced" {
    const t = std.testing;
    const source = try Image.init(4, 1, &.{
        255, 0, 0, 0, 255, 0, 0, 0, 255, 255, 255, 255,
    });
    const middle = Point{ .x = 2, .y = 0.5 };
    try t.expectEqual(Color{ 128, 128, 128 }, sample(source, middle, 0.25, .auto));
    try t.expectEqual(Color{ 0, 128, 128 }, sample(source, middle, 0.25, .linear));
    try t.expectEqual(Color{ 0, 0, 255 }, sample(source, middle, 0.25, .nearest));
    try t.expectEqual(Color{ 0, 0, 255 }, sample(source, middle, 2, .auto));
    // [0, 1.5) covers one red pixel and half of a green one.
    try t.expectEqual(Color{ 170, 85, 0 }, sample(source, .{ .x = 0.75, .y = 0.5 }, 2.0 / 3.0, .auto));
}

test "clipped weighted averages agree with independent continuous integration" {
    const t = std.testing;
    var random = std.Random.DefaultPrng.init(701832);
    const rng = random.random();
    var data: [11 * 9 * 3]u8 = undefined;
    rng.bytes(&data);
    const source = try Image.init(11, 9, &data);
    for (0..1500) |_| {
        const p = Point{ .x = rng.float(f64) * 11, .y = rng.float(f64) * 9 };
        const s = 0.001 + 0.998 * rng.float(f64);
        const half = 0.5 / s;
        const actual = sample(source, p, s, .auto);
        var coverage: f64 = 0;
        var rgb: [3]f64 = @splat(0);
        // Sum the overlap of every source pixel with the target footprint.
        for (0..source.h) |y| {
            const dy = @min(float(y + 1), p.y + half) - @max(float(y), p.y - half);
            for (0..source.w) |x| {
                const dx = @min(float(x + 1), p.x + half) - @max(float(x), p.x - half);
                if (dx <= 0 or dy <= 0) continue;
                coverage += dx * dy;
                for (0..3) |i| rgb[i] += float(data[3 * (x + y * 11) + i]) * dx * dy;
            }
        }
        for (actual, rgb) |byte, sum| try t.expectApproxEqAbs(sum / coverage, float(byte), 0.6);
    }
}
