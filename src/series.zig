//! An ordered, irregularly sampled x axis shared by one or more series.
//! Keep the validated x storage immutable. Selection uses the original rows,
//! even when a million measurements share a few hundred display columns.
const std = @import("std");
const Scale = @import("scale.zig");
const Series = @This();

xs: []align(1) const f64,

/// Validate in one pass. Repeated timestamps and empty series are allowed.
pub fn init(xs: []align(1) const f64) ?Series {
    var prev = -std.math.inf(f64);
    for (xs) |v| {
        if (!std.math.isFinite(v) or v < prev) return null;
        prev = v;
    }
    return .{ .xs = xs };
}

pub const Range = struct { first: usize, end: usize };

fn bound(s: Series, value: f64, comptime upper: bool) usize {
    var lo: usize = 0;
    var hi = s.xs.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        if (s.xs[mid] < value or (upper and s.xs[mid] == value)) {
            lo = mid + 1;
        } else hi = mid;
    }
    return lo;
}

/// Half-open indices of all samples in the closed x domain. Descending
/// scales change the drawing direction, never the order of source rows.
pub fn window(s: Series, x: Scale) ?Range {
    if (!x.valid()) return null;
    return .{
        .first = s.bound(@min(x.domain_start, x.domain_end), false),
        .end = s.bound(@max(x.domain_start, x.domain_end), true),
    };
}

fn lowerPixel(s: Series, x: Scale, rows: Range, position: f64) usize {
    const ascending = (x.domain_start < x.domain_end) == (x.range_start < x.range_end);
    var lo = rows.first;
    var hi = rows.end;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        const p = x.project(s.xs[mid]).?;
        if (if (ascending) p < position else p > position) {
            lo = mid + 1;
        } else hi = mid;
    }
    return lo;
}

/// Pick the closest visible source row in display space in O(log n).
/// Ties choose the lowest row index. Missing y values remain inspectable.
/// Returns null outside the scale's range, or for an empty domain window.
pub fn nearest(s: Series, x: Scale, position: f64) ?usize {
    const rows = s.window(x) orelse return null;
    if (rows.end == rows.first or
        !(position >= @min(x.range_start, x.range_end) and position <= @max(x.range_start, x.range_end))) return null;
    const i = s.lowerPixel(x, rows, position);
    if (i == rows.first) return i;
    const before = x.project(s.xs[i - 1]).?;
    if (i < rows.end) {
        const after = x.project(s.xs[i]).?;
        if (@abs(position - after) < @abs(position - before)) return i;
    }
    // A group of repeated timestamps may end at i-1.
    return s.lowerPixel(x, .{ .first = rows.first, .end = i }, before);
}

pub const Point = struct {
    index: usize,
    x: f64,
    y: f64,
    /// Start a new stroke. Always true for the first point.
    move: bool,
};

/// Group samples by projected x rounded to the nearest integer. Each
/// occupied column keeps its first, minimum, maximum and last y samples
/// without duplicates, in input order. This is an envelope for display,
/// not a resampled signal. Other runs within the same column can disappear.
/// Invalid and out-of-domain y values break the line, including inside a
/// column. No synthetic intersections are added at the edges of the plot.
/// The iterator borrows xs and ys without allocating or modifying either.
pub fn points(s: Series, ys: []align(1) const f64, x: Scale, y: Scale) ?Iterator {
    if (s.xs.len != ys.len or !y.valid()) return null;
    const rows = s.window(x) orelse return null;
    return .{ .xs = s.xs, .ys = ys, .x = x, .y = y, .at = rows.first, .end = rows.end };
}

pub const Iterator = struct {
    const Sample = struct { index: usize, run: usize };
    xs: []align(1) const f64,
    ys: []align(1) const f64,
    x: Scale,
    y: Scale,
    at: usize,
    end: usize,
    run: usize = 0,
    previous: ?usize = null,
    keep: [4]Sample = undefined,
    read: usize = 0,
    len: usize = 0,

    pub fn next(it: *Iterator) ?Point {
        while (it.read == it.len) {
            if (it.at == it.end) return null;
            it.fill();
        }
        const sample = it.keep[it.read];
        it.read += 1;
        const move = it.previous != sample.run;
        it.previous = sample.run;
        return .{
            .index = sample.index,
            .x = it.x.project(it.xs[sample.index]).?,
            .y = it.y.project(it.ys[sample.index]).?,
            .move = move,
        };
    }

    fn same(it: *const Iterator, i: usize, column: f64) bool {
        return @round(it.x.project(it.xs[i]).?) == column;
    }

    // Sparse data usually needs one comparison. For dense columns skip
    // repeated logarithms by bracketing the end, then bisecting.
    fn columnEnd(it: *const Iterator) usize {
        const column = @round(it.x.project(it.xs[it.at]).?);
        var lo = it.at + 1;
        var step: usize = 1;
        while (lo < it.end and it.same(lo, column)) {
            lo += 1;
            const probe = @min(it.end, lo +| step);
            if (probe == it.end or !it.same(probe, column)) {
                var hi = probe;
                while (lo < hi) {
                    const mid = lo + (hi - lo) / 2;
                    if (it.same(mid, column)) {
                        lo = mid + 1;
                    } else hi = mid;
                }
                break;
            }
            lo = probe + 1;
            step *|= 2;
        }
        return lo;
    }

    fn push(it: *Iterator, sample: Sample) void {
        if (it.len != 0 and it.keep[it.len - 1].index == sample.index) return;
        it.keep[it.len] = sample;
        it.len += 1;
    }

    fn fill(it: *Iterator) void {
        const stop = it.columnEnd();
        const bottom = @min(it.y.domain_start, it.y.domain_end);
        const top = @max(it.y.domain_start, it.y.domain_end);
        it.read = 0;
        it.len = 0;
        var min: Sample = undefined;
        var max: Sample = undefined;
        var last: Sample = undefined;
        for (it.at..stop) |i| {
            const v = it.ys[i];
            if (!(v >= bottom and v <= top)) {
                it.run = i + 1;
                continue;
            }
            last = .{ .index = i, .run = it.run };
            if (it.len == 0) {
                it.push(last);
                min = last;
                max = last;
            } else {
                if (v < it.ys[min.index]) min = last;
                if (v > it.ys[max.index]) max = last;
            }
        }
        it.at = stop;
        if (it.len == 0) return;
        if (min.index > max.index) std.mem.swap(Sample, &min, &max);
        it.push(min);
        it.push(max);
        it.push(last);
    }
};

const t = std.testing;
const nan = std.math.nan(f64);
const inf = std.math.inf(f64);

test "validate the index once and distinguish a missing measurement from a missing row" {
    const s = Series.init(&.{ 0, 1, 1, 10, 100, 100, 110 }).?;
    const x = Scale.init(.log, 100, 1, 0, 20).?;
    try t.expectEqual(Range{ .first = 1, .end = 6 }, s.window(x));
    try t.expectEqual(1, s.nearest(x, 20));
    try t.expectEqual(1, s.nearest(x, 15));
    try t.expectEqual(3, s.nearest(x, 8));
    try t.expectEqual(4, s.nearest(x, 0));
    try t.expectEqual(null, s.nearest(x, nan));
    try t.expectEqual(null, s.nearest(x, 21));
    const empty = Series.init(&.{}).?;
    try t.expectEqual(null, empty.nearest(x, 10));
    var none = empty.points(&.{}, x, x).?;
    try t.expectEqual(null, none.next());
    try t.expectEqual(null, Series.init(&.{ 1, 0 }));
    try t.expectEqual(null, Series.init(&.{ nan, 1 }));
    try t.expectEqual(null, Series.init(&.{ 1, inf }));
    try t.expectEqual(null, s.points(&.{1}, x, x));
    var bad = x;
    bad.domain_start = -1;
    try t.expectEqual(null, s.window(bad));
    try t.expectEqual(null, s.points(&([_]f64{0} ** 7), x, bad));
}

test "extrema and last observation survive a dense column, gaps always lift the pen" {
    const s = Series.init(&.{ 1, 1, 1, 1, 1, 1, 1, 2, 3, 4, 5, 5 }).?;
    const x = Scale.init(.linear, 1, 5, 10, 6).?;
    const y = Scale.init(.linear, 0, 10, 20, 0).?;
    var it = s.points(&.{ 2, 9, 4, 6, nan, 0, 3, 1, 11, 2, -inf, 2 }, x, y).?;
    for ([_]usize{ 0, 1, 5, 6, 7, 9, 11 }, [_]bool{ true, false, true, false, false, true, true }) |index, move| {
        const p = it.next().?;
        try t.expectEqual(index, p.index);
        try t.expectEqual(move, p.move);
        try t.expectEqual(x.project(s.xs[index]).?, p.x);
        try t.expectEqual(y.project(it.ys[index]).?, p.y);
    }
    try t.expectEqual(null, it.next());
    try t.expectEqual(null, it.next());
}

test "bisection matches exhaustive scan for irregular reversed, dense and gapped series" {
    var rng = std.Random.DefaultPrng.init(0x128432523df1);
    const rnd = rng.random();
    var times: [240]f64 = undefined;
    var values: [240]f64 = undefined;
    for (0..1600) |_| {
        const n = rnd.uintLessThan(usize, times.len + 1);
        const xs = times[0..n];
        const ys = values[0..n];
        var clock: f64 = 0;
        for (xs, ys) |*timestamp, *value| {
            clock += @floatFromInt(rnd.uintLessThan(u8, 5));
            timestamp.* = clock;
            value.* = switch (rnd.uintLessThan(u8, 16)) {
                0 => nan,
                1 => inf,
                2 => -inf,
                else => @floatFromInt(rnd.int(i8)),
            };
        }
        const s = Series.init(xs).?;
        const start: f64 = @floatFromInt(1 + rnd.uintLessThan(u8, 40));
        const end = start + 1 + @as(f64, @floatFromInt(rnd.uintLessThan(u16, 420)));
        const span: f64 = @floatFromInt(1 + rnd.uintLessThan(u8, 48));
        const d = rnd.boolean();
        const r = rnd.boolean();
        const x = Scale.init(if (rnd.boolean()) .log else .linear, if (d) start else end, if (d) end else start, if (r) -span else span, if (r) span else -span).?;
        const y = if (rnd.boolean()) Scale.init(.log, 1, 100, 30, 1).? else Scale.init(.linear, -100, 100, 0, 80).?;
        const seek = rnd.float(f64) * 2 * span - span;
        var distance = inf;
        var best: ?usize = null;
        var it = s.points(ys, x, y).?;
        var i: usize = 0;
        var previous: ?usize = null;
        while (i < n) {
            const column = @round(x.project(xs[i]) orelse {
                i += 1;
                continue;
            });
            var first: ?usize = null;
            var last: usize = undefined;
            var low: usize = undefined;
            var high: usize = undefined;
            const from = i;
            while (i < n) : (i += 1) {
                const px = x.project(xs[i]) orelse break;
                if (column != @round(px)) break;
                if (@abs(px - seek) < distance) {
                    distance = @abs(px - seek);
                    best = i;
                }
                if (y.project(ys[i]) == null) continue;
                if (first == null) {
                    first = i;
                    low = i;
                    high = i;
                }
                if (ys[i] < ys[low]) low = i;
                if (ys[i] > ys[high]) high = i;
                last = i;
            }
            if (first == null) continue;
            for (from..i) |j| {
                if (j != first.? and j != last and j != low and j != high) continue;
                var move = previous == null;
                if (previous) |prev| for (ys[prev + 1 .. j]) |v| {
                    if (y.project(v) == null) move = true;
                };
                const want = Point{ .index = j, .x = x.project(xs[j]).?, .y = y.project(ys[j]).?, .move = move };
                try t.expectEqual(want, it.next().?);
                previous = j;
            }
        }
        try t.expectEqual(null, it.next());
        try t.expectEqual(best, s.nearest(x, seek));
    }
}
