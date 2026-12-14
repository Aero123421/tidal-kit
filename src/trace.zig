//! A regularly sampled signal. All hit coordinates are absolute grid cells
//! unless named dots (2 × 4 per cell). Ranges are half-open sample indices.
//! A Plot retains geometry only, never the source slice or a frame pointer.
const std = @import("std");
const core = @import("core.zig");
const bins = @import("trace_bins.zig");
const Word = bins.Word;
const Pixels = @import("graphics.zig").Pixels;
const Rect = core.Rect;
pub const Range = @import("charts.zig").Range;
pub const Point = @import("layout.zig").Point;
pub const Brush = @import("trace_brush.zig");
pub const Stats = @import("trace_stats.zig");

pub const Raster = @import("trace_raster.zig");
test {
    _ = Raster;
    _ = Stats;
}

pub const Extent = struct {
    min: f32,
    max: f32,

    pub fn valid(e: Extent) bool {
        return std.math.isFinite(e.min) and std.math.isFinite(e.max) and e.min <= e.max;
    }

    pub fn fit(values: []const f32) ?Extent {
        var e = Extent{ .min = std.math.inf(f32), .max = -std.math.inf(f32) };
        for (values) |v| {
            if (!std.math.isFinite(v)) continue;
            e.min = @min(e.min, v);
            e.max = @max(e.max, v);
        }
        return if (e.valid()) e else null;
    }

    pub fn contains(e: Extent, v: f32) bool {
        return v >= e.min and v <= e.max;
    }
};

pub const Options = struct {
    /// Omit for the finite data range. Explicit bounds clip the polyline.
    /// Nonfinite or inverted bounds suppress the trace and value readout.
    extent: ?Extent = null,
    style: core.Style = .{ .fg = 0x69e1e5, .bg = 0x0b0e18 },
    highlight: ?Range = null,
    /// Applies to the whole band, including gaps. Reverse works in mono.
    selected: core.Style = .{ .fg = 0x69e1e5, .bg = 0x0b0e18, .attrs = .{ .reverse = true } },
};

pub const OverlayOptions = struct {
    /// Use the same explicit bounds for every layer to share a scale.
    extent: ?Extent = null,
    fg: core.Color = 0xffbf69,
    /// Added to existing attributes in each cell touched by the stroke.
    attrs: core.Attrs = .{},
};

pub const Plot = struct {
    area: Rect = .{},
    count: usize = 0,
    extent: ?Extent = null,

    /// Build geometry without drawing. A missing extent still permits hits.
    pub fn init(area: Rect, count: usize, extent: ?Extent) Plot {
        if (area.x +| area.w > core.Grid.max_axis or area.y +| area.h > core.Grid.max_axis or
            area.w * area.h > core.Grid.max_cells) return .{};
        return .{ .area = area, .count = count, .extent = if (extent != null and extent.?.valid()) extent else null };
    }

    // Round shared boundaries, distributing extra samples over the duration.
    // A cut at dot 2x is exactly the cut at column x. The inverse bucket
    // calculation also has to work for a virtual count of maxInt(usize).
    fn cut(p: Plot, x: usize, width: usize) usize {
        return bins.cut(p.count, x, width);
    }

    fn bucket(p: Plot, i: usize, width: usize) usize {
        return bins.bucket(p.count, i, width);
    }

    fn dotX(p: Plot, i: usize) usize {
        return bins.dot(p.count, i, p.area.w);
    }

    // Sparse cells belong to the sample nearest their midpoint. Solve
    // (4*x + 1) / (4*w - 2) >= (i - 1/2) / (count - 1) for x.
    fn edge(p: Plot, i: usize) usize {
        if (p.count > p.area.w) return p.bucket(i, p.area.w);
        if (i == 0) return 0;
        if (i == p.count) return p.area.w;
        const n = p.count - 1;
        return ((2 * i - 1) * (2 * p.area.w - 1) + 3 * n - 1) / (4 * n);
    }

    /// Fit a pixel overlay to this trace. Position the image over the same
    /// cells using stretch. The returned projection borrows no samples.
    pub fn raster(p: Plot, area: Rect) ?Raster {
        if (p.area.w == 0 or p.area.h == 0) return null;
        return Raster.init(area, p.count, p.extent orelse return null, p.area.w) catch null;
    }

    /// Source samples in this column, including missing measurements.
    pub fn at(p: Plot, x: usize, y: usize) ?Range {
        const a = p.area;
        if (p.count == 0 or x < a.x or y < a.y or x - a.x >= a.w or y - a.y >= a.h) return null;
        const col = x - a.x;
        if (p.count > a.w) return .{ .first = p.cut(col, a.w), .end = p.cut(col + 1, a.w) };
        const i = ((4 * col + 1) * (p.count - 1) + 2 * a.w - 1) / (4 * a.w - 2);
        return .{ .first = i, .end = i + 1 };
    }

    /// Refine a hit to one of the two dot columns. If the cell has one
    /// sample, both halves point at it, even in the sparse case.
    pub fn dotAt(p: Plot, x: usize, y: usize) ?Range {
        const col = p.at(x / 2, y / 4) orelse return null;
        if (col.end - col.first == 1) return col;
        const d = x - 2 * p.area.x;
        return .{ .first = p.cut(d, 2 * p.area.w), .end = p.cut(d + 1, 2 * p.area.w) };
    }

    /// Absolute cell rectangle of a sample's hit target.
    pub fn band(p: Plot, i: usize) ?Rect {
        const a = p.area;
        if (i >= p.count or a.w == 0 or a.h == 0) return null;
        const left = p.edge(i);
        const right = if (p.count > a.w) left + 1 else p.edge(i + 1);
        return .{ .x = a.x + left, .y = a.y, .w = right - left, .h = a.h };
    }

    /// Union of the hit targets touched by a half-open highlight.
    pub fn selection(p: Plot, range: Range) ?Rect {
        const end = @min(p.count, range.end);
        if (range.first >= end) return null;
        var rect = p.band(range.first) orelse return null;
        const last = p.band(end - 1).?;
        rect.w = last.x + last.w - rect.x;
        return rect;
    }

    fn dotY(p: Plot, value: f32) usize {
        const e = p.extent.?;
        const last = 4 * p.area.h - 1;
        if (e.min == e.max) return last / 2;
        const frac = (@as(f64, e.max) - value) / (@as(f64, e.max) - e.min);
        return @intFromFloat(@round(frac * @as(f64, @floatFromInt(last))));
    }

    /// Project a visible sample, in absolute Braille dots.
    pub fn dot(p: Plot, i: usize, value: f32) ?Point {
        const e = p.extent orelse return null;
        if (i >= p.count or p.area.w == 0 or p.area.h == 0 or !e.contains(value)) return null;
        return .{ .x = 2 * p.area.x + p.dotX(i), .y = 4 * p.area.y + p.dotY(value) };
    }

    fn interpolate(p: Plot, row: f64) ?f32 {
        const e = p.extent orelse return null;
        const last: f64 = @floatFromInt(4 * p.area.h - 1);
        return @floatCast(((last - row) * e.max + row * e.min) / last);
    }

    /// Value at the center of an absolute grid row.
    pub fn valueAt(p: Plot, y: usize) ?f32 {
        if (p.area.w == 0 or y < p.area.y or y - p.area.y >= p.area.h) return null;
        return p.interpolate(@as(f64, @floatFromInt(4 * (y - p.area.y))) + 1.5);
    }

    pub fn valueAtDot(p: Plot, y: usize) ?f32 {
        if (p.area.w == 0 or y < 4 * p.area.y or y - 4 * p.area.y >= 4 * p.area.h) return null;
        return p.interpolate(@floatFromInt(y - 4 * p.area.y));
    }
};

const Vertex = struct { x: usize, v: f32 };

fn crossing(a: Vertex, b: Vertex, value: f32) i32 {
    const t = (@as(f64, value) - a.v) / (@as(f64, b.v) - a.v);
    const offset: i32 = @intFromFloat(@round(t * @as(f64, @floatFromInt(b.x - a.x))));
    return @as(i32, @intCast(a.x)) + offset;
}

// Clip in data space before converting to dots. A line passing entirely
// above the window must not leave a horizontal stripe at the top.
fn join(px: Pixels, p: Plot, a: Vertex, b: Vertex, color: core.Color) void {
    const e = p.extent.?;
    if (@max(a.v, b.v) < e.min or @min(a.v, b.v) > e.max) return;
    const va = std.math.clamp(a.v, e.min, e.max);
    const vb = std.math.clamp(b.v, e.min, e.max);
    const x0: i32 = if (va == a.v) @intCast(a.x) else crossing(a, b, va);
    const x1: i32 = if (vb == b.v) @intCast(b.x) else crossing(a, b, vb);
    px.line(x0, @intCast(p.dotY(va)), x1, @intCast(p.dotY(vb)), color);
}

fn render(px: Pixels, p: Plot, values: []const f32, fg: core.Color) void {
    const c = px.canvas;
    const e = p.extent.?;
    var storage: [core.Grid.max_axis * 4 / 64]Word = undefined;
    const words = storage[0 .. (4 * c.h + 63) / 64];
    var prev: ?Vertex = null;
    const buckets = @min(values.len, 2 * c.w);
    var start: usize = 0;
    for (0..buckets) |b| {
        const x = if (buckets == 2 * c.w) b else p.dotX(b);
        const end = if (buckets == values.len) b + 1 else p.cut(b + 1, buckets);
        @memset(words, .{});
        var i = start;
        start = end;
        while (i < end) {
            const run = bins.take(values[0..end], &i) orelse {
                prev = null;
                continue;
            };
            if (prev) |a| join(px, p, a, .{ .x = x, .v = run.first }, fg);
            prev = .{ .x = x, .v = run.last };
            if (run.high >= e.min and run.low <= e.max)
                Word.add(words, p.dotY(@min(e.max, run.high)), p.dotY(@max(e.min, run.low)));
        }
        var until: usize = 0;
        for (words, 0..) |word, j| {
            var mask = word.read(j, &until);
            while (mask != 0) : (mask &= mask - 1)
                px.plot(@intCast(x), @intCast(j * 64 + @ctz(mask)), fg);
        }
    }
}

fn stroke(px: Pixels, values: []const f32, extent: ?Extent, fg: core.Color) Plot {
    const c = px.canvas;
    const a = Rect{ .x = c.ox, .y = c.oy, .w = c.w, .h = c.h };
    if (c.w == 0 or c.h == 0) return Plot.init(a, values.len, extent);
    const p = Plot.init(a, values.len, if (extent) |e| e else Extent.fit(values));
    if (p.extent != null) render(px, p, values, fg);
    return p;
}

/// Add a regular trace without clearing. Geometry, clipping and gaps match
/// draw. Existing Braille dots share the last stroke's foreground. Backgrounds
/// and emphasis (including a selection from draw) survive. Other glyphs are
/// replaced on contact, clearing the partner of a wide glyph as Canvas.put
/// does, even across a view edge. Paint annotations after the final stroke.
pub fn overlay(c: core.Canvas, values: []const f32, options: OverlayOptions) Plot {
    var px = Pixels.braille(c);
    px.braille_add = options.attrs;
    return stroke(px, values, options.extent, options.fg);
}

/// Replace this canvas with one chronological trace. NaN and infinities are
/// gaps. Every contiguous run contributes all of its vertical range and only
/// adjacent finite samples connect across dot columns. O(samples + cells),
/// bounded scratch, no allocation. Empty and all-gap input has no auto extent.
pub fn draw(c: core.Canvas, values: []const f32, options: Options) Plot {
    c.clear(options.style);
    const p = stroke(Pixels.braille(c), values, options.extent, options.style.fg);
    if (c.w == 0 or c.h == 0) return p;
    // Pixels preserves backgrounds but resets attributes on touched cells.
    const marked = if (options.highlight) |range| p.selection(range) else null;
    if (marked == null and @as(u8, @bitCast(options.style.attrs)) == 0) return p;
    for (0..c.w) |x| {
        const active = if (marked) |r| c.ox + x >= r.x and c.ox + x < r.x + r.w else false;
        const style = if (active) options.selected else options.style;
        if (!active and @as(u8, @bitCast(style.attrs)) == 0) continue;
        for (0..c.h) |y| c.put(x, y, c.get(x, y).cp, style);
    }
    return p;
}

test "chronological hit geometry includes endpoints, inverse bands and nested dots" {
    const t = std.testing;
    const a = Rect{ .x = 3, .y = 2, .w = 80, .h = 5 };
    const p = Plot.init(a, 100, .{ .min = 0, .max = 1 });
    try t.expect(p.at(43, 2).?.first == 50 and p.band(40).?.x == 35);
    try t.expect(p.dot(99, 1).?.x == 165 and p.dot(0, 0).?.x == 6);
    try t.expect(p.at(2, 3) == null and p.at(83, 2) == null and p.at(3, 7) == null);
    try t.expect(p.dotAt(5, 8) == null and p.dotAt(6, 7) == null and p.band(100) == null);
    var prng = std.Random.DefaultPrng.init(78132);
    const random = prng.random();
    for (0..300) |iter| {
        const w = random.intRangeAtMost(usize, 1, 97);
        const n: usize = switch (iter % 5) {
            0 => 1,
            1 => w,
            2 => random.intRangeAtMost(usize, 1, 2 * w),
            3 => std.math.maxInt(usize),
            else => random.intRangeAtMost(usize, 1, 1000),
        };
        const q = Plot.init(.{ .x = 3, .y = 2, .w = w, .h = 5 }, n, p.extent);
        var end: usize = 0;
        for (3..3 + w) |x| {
            const col = q.at(x, 5).?;
            try t.expect(col.end > col.first and col.end <= n);
            if (n >= w) try t.expect(col.first == end);
            end = col.end;
            const left = q.dotAt(x * 2, 20).?;
            const right = q.dotAt(x * 2 + 1, 20).?;
            try t.expect(left.first == col.first and right.end == col.end);
            try t.expect(if (col.end - col.first == 1) std.meta.eql(left, right) else left.end == right.first);
            for ([_]usize{ col.first, col.end - 1 }) |i| {
                const rect = q.band(i).?;
                try t.expect(rect.x <= x and rect.x + rect.w > x);
                const pt = q.dot(i, 0.25).?;
                const hit = q.dotAt(pt.x, pt.y).?;
                try t.expect(hit.first <= i and i < hit.end);
            }
        }
        try t.expect(end == n);
    }
}

const nan = std.math.nan(f32);
const inf = std.math.inf(f32);

test "overlay shares a negative scale and preserves selected bands, gaps and existing masks" {
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 9, 3);
    defer grid.deinit();
    const c = grid.canvas().view(.{ .x = 1, .w = 7, .h = 3 }).view(.{ .x = 1, .y = 1, .w = 5, .h = 1 });
    const extent = Extent{ .min = -7, .max = -3 };
    const base = draw(c, &.{ -7, -7, -7 }, .{
        .extent = extent,
        .highlight = .{ .first = 0, .end = 1 },
        .selected = .{ .bg = 0x123456, .attrs = .{ .reverse = true } },
    });
    const gap = c.get(2, 0);
    try t.expect(gap.cp == '⣀');
    const top = overlay(c, &.{ -3, nan, -3 }, .{ .extent = extent, .fg = 11, .attrs = .{ .bold = true } });
    try t.expectEqual(base, top);
    try t.expect(top.dot(0, -3).?.x == 4 and top.dot(0, -3).?.y == 4);
    try t.expect(c.get(0, 0).cp == '⣁' and c.get(4, 0).cp == '⣈');
    try t.expect(c.get(0, 0).style.eql(.{ .bg = 0x123456, .fg = 11, .attrs = .{ .reverse = true, .bold = true } }));
    try t.expect(c.get(4, 0).style.bg == gap.style.bg and !c.get(4, 0).style.attrs.reverse);
    try t.expect(c.get(2, 0).eql(gap));
    _ = overlay(c, &.{ -3, -3 }, .{ .extent = extent, .fg = 22 });
    for (0..5) |x| try t.expect(c.get(x, 0).cp == '⣉' and c.get(x, 0).style.fg == 22);
    try t.expect(c.get(0, 0).style.attrs.bold and c.get(0, 0).style.attrs.reverse);
    try t.expect(grid.canvas().get(1, 1).eql(.{}) and grid.canvas().get(7, 1).eql(.{}));
    _ = draw(c, &.{ -7, -7 }, .{ .extent = extent });
    try t.expect(c.get(0, 0).eql(gap));
}

test "overlay with no visible samples leaves text untouched and a zero extent admits crossings" {
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 3, 1);
    defer grid.deinit();
    const c = grid.canvas();
    _ = c.text(0, 0, "a海", .{ .bg = 8 });
    const before = grid.cells[0..3].*;
    for ([_]Extent{ .{ .min = 1, .max = 0 }, .{ .min = nan, .max = 0 }, .{ .min = 0, .max = inf } }) |bad| {
        try t.expect(overlay(c, &.{ -1, 1 }, .{ .extent = bad }).extent == null);
    }
    try t.expect(overlay(c, &.{}, .{}).count == 0);
    try t.expect(overlay(c, &.{ nan, inf, -inf }, .{}).extent == null);
    try t.expect(overlay(c.view(.{ .w = 0, .h = 1 }), &.{1}, .{}).area.w == 0);
    const zero = Extent{ .min = 0, .max = 0 };
    _ = overlay(c, &.{ 1, 2 }, .{ .extent = zero });
    try t.expectEqualSlices(core.Cell, &before, grid.cells);
    const p = overlay(c, &.{ -1, 1 }, .{ .extent = zero });
    try t.expect(p.valueAt(0).? == 0);
    try t.expect(c.get(0, 0).eql(before[0]) and c.get(1, 0).cp == '⠐' and c.get(2, 0).cp == ' ');
    for (grid.cells) |cell| try t.expect(cell.style.bg == 8);
}

test "overlay repairs wide glyphs straddling both edges while retaining their backgrounds" {
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 6, 1);
    defer grid.deinit();
    const c = grid.canvas();
    _ = c.text(0, 0, "A海山B", .{ .bg = 9 });
    _ = overlay(c.view(.{ .x = 2, .w = 2, .h = 1 }), &.{ 0, 0 }, .{});
    for ("A  B", [_]usize{ 0, 1, 4, 5 }) |cp, x| try t.expect(c.get(x, 0).cp == cp);
    for (2..4) |x| try t.expect(c.get(x, 0).cp == '⠒' and !c.get(x, 0).tail.wide);
    for (grid.cells) |cell| try t.expect(cell.style.bg == 9);
}

test "gaps inside one dot column preserve separate points and never bridge" {
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 1, 2);
    defer grid.deinit();
    const c = grid.canvas();
    _ = draw(c, &.{ 1, nan, 0, inf, 1, -inf }, .{});
    try t.expect(c.get(0, 0).cp == '⠉' and c.get(0, 1).cp == '⡀');
    _ = draw(c, &.{ 1, 0, 1, nan, 0, 1 }, .{});
    try t.expect(c.get(0, 0).cp == '⣿' and c.get(0, 1).cp == '⣿');
    // The crossing itself is visible even when neither endpoint is.
    const opts = Options{ .extent = .{ .min = -1, .max = 1 } };
    _ = draw(c, &.{ -2, 2 }, opts);
    try t.expect(c.get(0, 0).cp == '⢸' and c.get(0, 1).cp == '⡇');
    _ = draw(c, &.{ 2, 3, 4 }, opts);
    try t.expect(c.get(0, 0).cp == ' ' and c.get(0, 1).cp == ' ');
}

test "finite extremes, constant traces, missing rows and empty views" {
    const t = std.testing;
    const bound = std.math.floatMax(f32);
    var grid = try core.Grid.init(t.allocator, 9, 2);
    defer grid.deinit();
    const c = grid.canvas();
    const p = draw(c, &.{ -bound, bound }, .{});
    try t.expect(p.dot(0, -bound).?.y == 7 and p.dot(1, bound).?.y == 0);
    try t.expect(p.valueAtDot(7).? == -bound and p.valueAtDot(0).? == bound);
    try t.expect(p.valueAt(0).? == -p.valueAt(1).? and p.valueAt(0).? > 0);
    try t.expect(p.valueAt(2) == null and p.valueAtDot(8) == null and p.dot(0, nan) == null);
    const one = draw(c, &.{bound}, .{});
    try t.expect(one.valueAt(1).? == bound and one.band(0).?.w == 9);
    try t.expect(c.get(4, 0).cp == '⡀' and c.get(3, 0).cp == ' ');
    _ = draw(c, &.{ 7, 7 }, .{});
    for (0..c.w) |x| try t.expect(c.get(x, 0).cp == '⣀' and c.get(x, 1).cp == ' ');
    const missing = draw(c, &.{ -inf, nan, inf }, .{});
    try t.expect(missing.valueAt(0) == null and missing.at(4, 0).?.first == 1);
    const empty = draw(c, &.{}, .{});
    try t.expect(empty.at(0, 0) == null and empty.extent == null);
    for (grid.cells) |cell| try t.expect(cell.cp == ' ');
    const hidden = draw(c.view(.{ .w = 3, .h = 0 }), &.{ 0, 1 }, .{});
    try t.expect(hidden.at(0, 0) == null and hidden.band(0) == null and hidden.dot(0, 0) == null);
}

test "highlight styles the exact nested hit band and preserves an early peak" {
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 21, 7);
    defer grid.deinit();
    const c = grid.canvas().view(.{ .x = 1, .y = 2, .w = 19, .h = 5 });
    var samples = [_]f32{0} ** 400;
    samples[2] = 1;
    const opts = Options{
        .highlight = .{ .first = 22, .end = 55 },
        .style = .{ .fg = 0x123456, .attrs = .{ .bold = true } },
    };
    const p = draw(c, &samples, opts);
    try t.expect(c.get(0, 0).cp == '⡇' and c.get(1, 0).cp == ' ');
    try t.expectEqual(Rect{ .x = 2, .y = 2, .w = 2, .h = 5 }, p.selection(opts.highlight.?).?);
    try t.expect(p.selection(.{ .first = 10, .end = 10 }) == null);
    try t.expect(p.selection(.{ .first = 399, .end = std.math.maxInt(usize) }).?.w == 1);
    for (0..c.h) |y| {
        for (0..c.w) |x| {
            try t.expect(c.get(x, y).style.eql(if (x == 1 or x == 2) opts.selected else opts.style));
        }
    }
    try t.expect(grid.canvas().get(0, 2).eql(.{}) and grid.canvas().get(20, 4).eql(.{}));
}

test "compressed runs match drawing every consecutive finite segment" {
    const t = std.testing;
    var actual = try core.Grid.init(t.allocator, 24, 64);
    defer actual.deinit();
    var expected = try core.Grid.init(t.allocator, 24, 64);
    defer expected.deinit();
    var prng = std.Random.DefaultPrng.init(0x5cc);
    const random = prng.random();
    var data: [333]f32 = undefined;
    for (0..70) |_| {
        const a = Rect{ .x = 2, .w = random.intRangeAtMost(usize, 1, 20), .h = random.intRangeAtMost(usize, 1, 64) };
        const values = data[0..random.intRangeAtMost(usize, 1, data.len)];
        for (values) |*value| value.* = if (random.int(u2) == 0) nan else random.float(f32);
        const c = actual.canvas().view(a);
        const p = draw(c, values, .{ .extent = .{ .min = 0, .max = 1 } });
        const ref = expected.canvas().view(a);
        ref.clear(.{});
        const pixels = Pixels.braille(ref);
        var previous: ?Point = null;
        for (values, 0..) |value, i| {
            const current = p.dot(i, value);
            if (current) |to| {
                const from = previous orelse to;
                pixels.line(@intCast(from.x - 4), @intCast(from.y), @intCast(to.x - 4), @intCast(to.y), 0);
            }
            previous = current;
        }
        for (0..c.h) |y| {
            for (0..c.w) |x| try t.expectEqual(ref.get(x, y).cp, c.get(x, y).cp);
        }
    }
}

test {
    _ = Brush;
}
