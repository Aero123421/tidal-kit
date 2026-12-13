//! Clip a regularly sampled polyline in data space before rasterizing it.
//! No source references and no frame-sized temporary image.
const std = @import("std");
const trace = @import("trace.zig");
const bins = @import("trace_bins.zig");
const raster = @import("raster.zig");
const core = @import("core.zig");
const Raster = @This();
const Word = bins.Word;
const edge = core.Grid.max_axis;

pub const Point = struct { x: f32, y: f32 };
pub const Stroke = struct {
    color: u32 = 0x69e1e5,
    thickness: f32 = 1.75,
    alpha: u8 = 255,
};
area: core.Rect,
count: usize,
extent: trace.Extent,
columns: usize,

/// Use columns=0 for a standalone pixel plot. If painting over a cell
/// trace, pass its column count or construct this with Plot.raster().
pub fn init(area: core.Rect, count: usize, extent: trace.Extent, columns: usize) !Raster {
    if (area.w == 0 or area.h == 0 or area.x +| area.w > edge or area.y +| area.h > edge or
        columns > edge or !extent.valid()) return error.InvalidProjection;
    return .{ .area = area, .count = count, .extent = extent, .columns = columns };
}

fn f(v: usize) f32 {
    return @floatFromInt(v);
}

// An odd cell assigns the extra pixel to the right dot, just like Brush.
// Subdivide each dot's samples over its own pixels, using the same cut
// in the renderer and its inverse in point(). This also handles uneven
// image scaling and dots with fewer samples than pixels.
const Band = struct {
    left: usize,
    right: usize,
    first: usize,
    end: usize,
};

fn band(r: Raster, dot: usize) Band {
    const dots = 2 * r.columns;
    return .{
        .left = dot * r.area.w / dots,
        .right = (dot + 1) * r.area.w / dots,
        .first = bins.cut(r.count, dot, dots),
        .end = bins.cut(r.count, dot + 1, dots),
    };
}

fn aligned(r: Raster) bool {
    return r.columns != 0 and r.area.w >= 2 * r.columns;
}

fn cut(r: Raster, end: usize) usize {
    if (!r.aligned() or r.area.w % (2 * r.columns) == 0)
        return bins.cut(r.count, end, r.area.w);
    const b = r.band((end * 2 * r.columns - 1) / r.area.w);
    return b.first + bins.cut(b.end - b.first, end - b.left, b.right - b.left);
}

fn xPos(r: Raster, i: usize) f32 {
    const left = f(r.area.x);
    const width = f(r.area.w);
    if (r.count == 1) return left + width * 0.5;
    if (r.count > r.area.w) {
        if (!r.aligned() or r.area.w % (2 * r.columns) == 0)
            return left + f(bins.bucket(r.count, i, r.area.w)) + 0.5;
        const b = r.band(bins.dot(r.count, i, r.columns));
        return left + f(b.left + bins.bucket(b.end - b.first, i - b.first, b.right - b.left)) + 0.5;
    }
    if (!r.aligned()) return left + 0.5 + (width - 1) * f(i) / f(r.count - 1);
    const b = r.band(bins.dot(r.count, i, r.columns));
    const margin = width / (4 * f(r.columns));
    const x = if (r.count > r.columns)
        (f(i) + 0.5) * width / f(r.count)
    else
        margin + (width - 2 * margin) * f(i) / f(r.count - 1);
    return left + std.math.clamp(x, f(b.left) + 0.5, f(b.right) - 0.5);
}

fn localY(r: Raster, v: f32) f32 {
    const e = r.extent;
    if (e.min == e.max) return f(r.area.h - 1) * 0.5;
    const t = (@as(f64, e.max) - v) / (@as(f64, e.max) - e.min);
    return @floatCast(t * f(r.area.h - 1));
}

fn yPos(r: Raster, v: f32) f32 {
    return f(r.area.y) + 0.5 + r.localY(v);
}

/// Absolute center of a visible measurement. Does not inspect the canvas clip.
pub fn point(r: Raster, i: usize, v: f32) ?Point {
    if (i >= r.count or !r.extent.contains(v)) return null;
    return .{ .x = r.xPos(i), .y = r.yPos(v) };
}

const Vertex = struct {
    x: f32,
    v: f32,

    fn crossing(a: Vertex, b: Vertex, v: f32) f32 {
        const t = (@as(f64, v) - a.v) / (@as(f64, b.v) - a.v);
        return @floatCast(a.x + t * (b.x - a.x));
    }
};

fn join(r: Raster, c: raster.Canvas, style: Stroke, a: Vertex, b: Vertex) void {
    const e = r.extent;
    if (@max(a.v, b.v) < e.min or @min(a.v, b.v) > e.max) return;
    const va = std.math.clamp(a.v, e.min, e.max);
    const vb = std.math.clamp(b.v, e.min, e.max);
    const x0 = if (va == a.v) a.x else a.crossing(b, va);
    const x1 = if (vb == b.v) b.x else a.crossing(b, vb);
    c.line(x0, r.yPos(va), x1, r.yPos(vb), style.thickness, style.color, style.alpha);
}

fn sparse(r: Raster, c: raster.Canvas, samples: []const f32, style: Stroke) void {
    var prev: ?Vertex = null;
    for (samples, 0..) |v, i| {
        if (!std.math.isFinite(v)) {
            prev = null;
            continue;
        }
        const now = Vertex{ .x = r.xPos(i), .v = v };
        if (prev) |a| {
            r.join(c, style, a, now);
        } else if ((i + 1 == samples.len or !std.math.isFinite(samples[i + 1])) and r.extent.contains(v)) {
            c.circle(now.x, r.yPos(v), style.thickness * 0.5, style.color, style.alpha);
        }
        prev = now;
    }
}

// At high density a column may contain thousands of disjoint paths.
// Union at quarter-pixel resolution, then stroke each covered run once.
fn vertical(c: raster.Canvas, style: Stroke, x: f32, y: f32, top: usize, end: usize) void {
    c.line(x, y + f(top) * 0.25, x, y + f(end - 1) * 0.25, style.thickness, style.color, style.alpha);
}

fn paintColumn(c: raster.Canvas, style: Stroke, x: f32, y: f32, words: []const Word) void {
    var until: usize = 0;
    var top: ?usize = null;
    for (words, 0..) |word, j| {
        var mask = word.read(j, &until);
        const base = 64 * j;
        if (top) |start| {
            const n = @ctz(~mask);
            if (n == 64) continue;
            vertical(c, style, x, y, start, base + n);
            top = null;
            mask &= @as(u64, std.math.maxInt(u64)) << @as(u6, @intCast(n));
        }
        while (mask != 0) {
            const start: u6 = @intCast(@ctz(mask));
            const end = @ctz(~(mask | ((@as(u64, 1) << start) - 1)));
            if (end == 64) {
                top = base + start;
                break;
            }
            vertical(c, style, x, y, base + start, base + end);
            mask &= @as(u64, std.math.maxInt(u64)) << @as(u6, @intCast(end));
        }
    }
    if (top) |start| vertical(c, style, x, y, start, 64 * words.len);
}

fn dense(r: Raster, c: raster.Canvas, samples: []const f32, style: Stroke) void {
    var storage: [edge * 4 / 64]Word = undefined;
    const words = storage[0 .. (4 * r.area.h + 63) / 64];
    const e = r.extent;
    var prev: ?Vertex = null;
    var i: usize = 0;
    for (0..r.area.w) |col| {
        const x = f(r.area.x + col) + 0.5;
        const end = r.cut(col + 1);
        @memset(words, .{});
        while (i < end) {
            const run = bins.take(samples[0..end], &i) orelse {
                prev = null;
                continue;
            };
            if (prev) |a| r.join(c, style, a, .{ .x = x, .v = run.first });
            prev = .{ .x = x, .v = run.last };
            if (run.high < e.min or run.low > e.max) continue;
            const high: usize = @intFromFloat(@round(r.localY(@min(e.max, run.high)) * 4));
            const low: usize = @intFromFloat(@round(r.localY(@max(e.min, run.low)) * 4));
            Word.add(words, high, low);
        }
        paintColumn(c, style, x, f(r.area.y) + 0.5, words);
    }
}

/// Stroke only, preserving backgrounds and intersecting the current clip.
/// Thickness in (0,16] pixels. Each segment blends with round caps.
/// Missing samples lift the pen. Sparse samples retain subpixel positions.
pub fn draw(r: Raster, canvas: raster.Canvas, samples: []const f32, style: Stroke) !void {
    _ = try Raster.init(r.area, r.count, r.extent, r.columns);
    if (samples.len != r.count or style.color > 0xffffff or
        !(style.thickness > 0 and style.thickness <= 16)) return error.InvalidStroke;
    if (samples.len == 0 or style.alpha == 0) return;
    const c = canvas.clip(.{ .x = f(r.area.x), .y = f(r.area.y), .w = f(r.area.w), .h = f(r.area.h) });
    if (c.bounds.empty()) return;
    if (r.count <= r.area.w) r.sparse(c, samples, style) else r.dense(c, samples, style);
}

test "a dense column preserves isolated extrema, including a run crossing word boundaries" {
    const t = std.testing;
    var bytes: [80 * 3]u8 = @splat(0);
    const surface = try raster.Surface.init(1, 80, &bytes);
    const nan = std.math.nan(f32);
    const values = [_]f32{ nan, 79, nan, 64, 9, nan, 0 };
    const r = try Raster.init(.{ .w = 1, .h = 80 }, values.len, .{ .min = 0, .max = 79 }, 0);
    try r.draw(surface.canvas(), &values, .{ .color = 0xffffff, .thickness = 1 });
    for (0..80) |y| {
        const on = y == 0 or y == 79 or (y >= 15 and y <= 70);
        try t.expectEqual(@as(u32, if (on) 0xffffff else 0), surface.image().pixel(0, y));
    }
}

test "projected pixel and cell agree for odd and even cell widths at every density" {
    const t = std.testing;
    var prng = std.Random.DefaultPrng.init(0x9034);
    const random = prng.random();
    const e = trace.Extent{ .min = -3, .max = 11 };
    for (0..400) |iteration| {
        const w = random.intRangeAtMost(usize, 1, 103);
        const pitch = random.intRangeAtMost(usize, 2, 18);
        const pixels = w * pitch;
        const count = switch (iteration % 8) {
            0 => 1,
            1 => w,
            2 => 2 * w,
            3 => pixels,
            4 => pixels + 1,
            5 => std.math.maxInt(usize),
            else => random.intRangeAtMost(usize, 1, 5000),
        };
        const plot = trace.Plot.init(.{ .x = 7, .y = 6, .w = w, .h = 9 }, count, e);
        const r = plot.raster(.{ .x = 4, .w = pixels, .h = 101 }).?;
        for (0..40) |j| {
            const i = if (j < 2) j * (count - 1) else random.uintLessThan(usize, count);
            const pt = r.point(i, 7.25).?;
            const x: usize = @intFromFloat(@floor(pt.x - 4));
            try t.expect(x < pixels);
            const dot = 2 * (7 + x / pitch) + @as(usize, @intFromBool(x % pitch >= pitch / 2));
            const hit = plot.dotAt(dot, 24).?;
            try t.expect(hit.first <= i and i < hit.end);
            if (count > pixels) {
                try t.expect(i < r.cut(x + 1));
                if (x > 0) try t.expect(i >= r.cut(x));
            }
        }
    }
}

test "an arbitrary raster scale keeps the dense inverse exact" {
    const t = std.testing;
    var prng = std.Random.DefaultPrng.init(98123);
    const random = prng.random();
    for (0..800) |_| {
        const w = random.intRangeAtMost(usize, 1, 105);
        const n = random.intRangeAtMost(usize, w + 1, 5000);
        const cols = random.intRangeAtMost(usize, 0, 64);
        const r = try Raster.init(.{ .w = w, .h = 5 }, n, .{ .min = 0, .max = 1 }, cols);
        var last: usize = 0;
        for (0..w) |x| {
            const end = r.cut(x + 1);
            try t.expect(last <= end and end <= n);
            if (end > last) {
                for ([_]usize{ last, end - 1 }) |i| {
                    const p = r.point(i, 0).?;
                    try t.expectEqual(f(x) + 0.5, p.x);
                }
            }
            last = end;
        }
        try t.expectEqual(n, last);
    }
}

test "sparse clipping crosses the plot only between adjacent finite samples" {
    const t = std.testing;
    var bytes: [17 * 15 * 3]u8 = @splat(0);
    const s = try raster.Surface.init(17, 15, &bytes);
    const r = try Raster.init(.{ .x = 2, .y = 1, .w = 13, .h = 13 }, 2, .{ .min = -1, .max = 1 }, 0);
    const c = s.canvas().clip(.{ .x = 7, .y = 0, .w = 3, .h = 15 });
    const paint = Stroke{ .color = 0xde7857, .thickness = 2 };
    try r.draw(c, &.{ 2, 3 }, paint);
    try t.expect(std.mem.allEqual(u8, &bytes, 0));
    try r.draw(c, &.{ -2, 2 }, paint);
    try t.expectEqual(paint.color, s.image().pixel(8, 7));
    for (0..15) |y| {
        for (0..17) |x| {
            if (x < 7 or x > 9 or y < 1 or y > 13) try t.expectEqual(@as(u32, 0), s.image().pixel(x, y));
        }
    }
    const gap = std.math.inf(f32);
    const three = try Raster.init(r.area, 3, r.extent, 0);
    s.canvas().clear(0);
    try three.draw(s.canvas(), &.{ 0, gap, 0 }, paint);
    try t.expectEqual(@as(u32, 0), s.image().pixel(8, 7));
    try t.expectEqual(paint.color, s.image().pixel(2, 7));
    try t.expectEqual(paint.color, s.image().pixel(14, 7));
    try t.expect(three.point(1, gap) == null);
}

test "invalid geometry, bad strokes, missing values, extrema and constant projections" {
    const t = std.testing;
    var bytes: [9 * 7 * 3]u8 = @splat(0);
    const s = try raster.Surface.init(9, 7, &bytes);
    const area = core.Rect{ .w = 9, .h = 7 };
    const nan = std.math.nan(f32);
    const bound = std.math.floatMax(f32);
    try t.expectError(error.InvalidProjection, Raster.init(area, 4, .{ .min = 1, .max = nan }, 0));
    try t.expectError(error.InvalidProjection, Raster.init(.{ .x = std.math.maxInt(usize), .w = 1, .h = 1 }, 4, .{ .min = 0, .max = 1 }, 0));
    const r = try Raster.init(area, 1, .{ .min = 12, .max = 12 }, 0);
    try t.expectError(error.InvalidStroke, r.draw(s.canvas(), &.{}, .{}));
    try t.expectError(error.InvalidStroke, r.draw(s.canvas(), &.{12}, .{ .thickness = nan }));
    try t.expectError(error.InvalidStroke, r.draw(s.canvas(), &.{12}, .{ .thickness = 17 }));
    try r.draw(s.canvas(), &.{nan}, .{});
    try r.draw(s.canvas(), &.{12}, .{ .alpha = 0 });
    try t.expect(std.mem.allEqual(u8, &bytes, 0));
    try t.expectEqual(Point{ .x = 4.5, .y = 3.5 }, r.point(0, 12).?);
    try t.expect(r.point(0, 13) == null);
    try r.draw(s.canvas(), &.{12}, .{ .color = 0x55ff00 });
    try t.expectEqual(@as(u32, 0x55ff00), s.image().pixel(4, 3));
    const q = try Raster.init(area, 3, .{ .min = -bound, .max = bound }, 0);
    try q.draw(s.canvas(), &.{ -bound, 0, bound }, .{ .color = 0x2299dd });
    try t.expectEqual(Point{ .x = 0.5, .y = 6.5 }, q.point(0, -bound).?);
    try t.expectEqual(Point{ .x = 8.5, .y = 0.5 }, q.point(2, bound).?);
    try t.expectEqual(@as(u32, 0x2299dd), s.image().pixel(4, 3));
}
