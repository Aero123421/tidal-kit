//! One immutable source. Positions include missing frames. The CLI uses
//! one-based frame numbers and closed bounds. The model uses slice bounds.
const std = @import("std");
const ui = @import("tidal");
const Data = @This();
const Allocator = std.mem.Allocator;
const Slice = []const u8;
const Range = ui.trace.Range;
pub const max_bytes = 16 * 1024 * 1024;
pub const max_frames = 1 << 20;
pub const default_budget: f32 = 1000.0 / 30.0;
pub const Scale = enum {
    linear,
    log,

    pub fn project(scale: Scale, ms: f32) f32 {
        if (scale == .linear or !std.math.isFinite(ms)) return ms;
        return @floatCast(std.math.log1p(@as(f64, ms)) / std.math.ln2);
    }
};

values: []const f32,
logs: []const f32,
budget: f32,

pub fn milliseconds(s: Slice) !f32 {
    if (s.len == 0 or s.len > 64 or std.mem.indexOfNone(u8, s, "0123456789.eE+-") != null)
        return error.InvalidMilliseconds;
    const v = std.fmt.parseFloat(f64, s) catch return error.InvalidMilliseconds;
    if (!(v >= 0 and v <= 86_400_000)) return error.InvalidMilliseconds;
    const result: f32 = @floatCast(v);
    // A nonzero decimal can already have underflowed during f64 parsing.
    if (result == 0) {
        const mantissa = s[0 .. std.mem.indexOfAny(u8, s, "eE") orelse s.len];
        if (std.mem.indexOfAny(u8, mantissa, "123456789") != null) return error.InvalidMilliseconds;
    }
    return if (result == 0) 0 else result;
}

pub fn parseRange(s: Slice) !Range {
    const colon = std.mem.indexOfScalar(u8, s, ':') orelse return error.ExpectedFirstAndLast;
    if (std.mem.indexOfNone(u8, s, "0123456789:") != null) return error.InvalidRange;
    const a = std.fmt.parseUnsigned(usize, s[0..colon], 10) catch return error.InvalidRange;
    const b = std.fmt.parseUnsigned(usize, s[colon + 1 ..], 10) catch return error.InvalidRange;
    if (a == 0 or a > b or b > max_frames) return error.InvalidRange;
    return .{ .first = a - 1, .end = b };
}

pub fn parse(a: Allocator, source: Slice, budget: f32, line: *usize) !Data {
    if (source.len > max_bytes) return error.FileTooBig;
    var lines = std.mem.splitScalar(u8, source, '\n');
    var count: usize = 0;
    while (lines.next()) |raw| {
        const s = std.mem.trim(u8, raw, " \t\r");
        if (s.len == 0 or s[0] == '#') continue;
        if (count == max_frames) return error.TooManyFrames;
        count += 1;
    }
    if (count == 0) return error.NoFrames;
    const values = try a.alloc(f32, count);
    errdefer a.free(values);
    const logs = try a.alloc(f32, count);
    errdefer a.free(logs);
    lines.reset();
    var index: usize = 0;
    var current: usize = 0;
    while (lines.next()) |raw| {
        current += 1;
        const s = std.mem.trim(u8, raw, " \t\r");
        if (s.len == 0 or s[0] == '#') continue;
        const v = if (std.mem.eql(u8, s, "-")) std.math.nan(f32) else milliseconds(s) catch |err| {
            line.* = current;
            return err;
        };
        values[index] = v;
        logs[index] = Scale.log.project(v);
        index += 1;
    }
    return .{ .values = values, .logs = logs, .budget = budget };
}

pub fn deinit(d: *Data, a: Allocator) void {
    a.free(d.values);
    a.free(d.logs);
    d.* = undefined;
}

pub fn full(d: Data) Range {
    return .{ .first = 0, .end = d.values.len };
}

pub fn samples(d: Data, window: Range, scale: Scale) []const f32 {
    return (if (scale == .linear) d.values else d.logs)[window.first..window.end];
}

pub const Summary = struct {
    first: usize,
    last: usize,
    count: usize,
    missing: usize,
    min_ms: ?f32,
    mean_ms: ?f64,
    p95_ms: ?f32,
    max_ms: ?f32,
    peak: ?usize,
    over: usize,
    budget_ms: f32,

    pub fn write(s: Summary, out: anytype) !void {
        var buf: [768]u8 = undefined;
        var stream = std.io.fixedBufferStream(&buf);
        try std.json.stringify(s, .{}, stream.writer());
        try stream.writer().writeByte('\n');
        try out.writeAll(stream.getWritten());
    }
};

pub fn summarize(d: Data, range: Range, percentiles: bool) Summary {
    const vals = d.values[range.first..range.end];
    const stats = ui.trace.Stats.init(vals);
    var over: usize = 0;
    for (vals) |v| over += @intFromBool(v > d.budget);
    return .{
        .first = range.first + 1,
        .last = range.end,
        .count = stats.count,
        .missing = stats.missing,
        .min_ms = if (stats.count > 0) stats.min else null,
        .mean_ms = if (stats.count > 0) stats.mean else null,
        .p95_ms = if (percentiles) ui.trace.Stats.percentile(vals, 95) else null,
        .max_ms = if (stats.count > 0) stats.max else null,
        .peak = if (stats.count > 0) range.first + stats.max_index + 1 else null,
        .over = over,
        .budget_ms = d.budget,
    };
}

/// Stable in source order for equal times. Keep the original frame
/// numbers and spend no memory on a sorted copy of a million samples.
pub const Slowest = struct {
    indices: [9]usize = undefined,
    len: usize = 0,

    pub fn scan(d: Data, window: Range) Slowest {
        var result = Slowest{};
        for (window.first..window.end) |i| {
            const v = d.values[i];
            if (!std.math.isFinite(v)) continue;
            var pos = result.len;
            while (pos > 0 and d.values[result.indices[pos - 1]] < v) : (pos -= 1) {
                if (pos < result.indices.len) result.indices[pos] = result.indices[pos - 1];
            }
            if (pos < result.indices.len) {
                result.indices[pos] = i;
                result.len = @min(result.indices.len, result.len + 1);
            }
        }
        return result;
    }
};

test "rank and summarize selected source records without collapsing gaps" {
    const t = std.testing;
    var line: usize = 0;
    var d = try parse(t.allocator, "# ms\n - \r\n2\n 3.5\n5e-1\n3.5\n0\n1\n-\n1\n1\n1\n2\n1", 2, &line);
    defer d.deinit(t.allocator);
    const window = try parseRange("2:8");
    const s = d.summarize(window, true);
    try t.expectEqual(@as(usize, 6), s.count);
    try t.expectEqual(@as(usize, 1), s.missing);
    try t.expectEqual(@as(usize, 2), s.over);
    try t.expectEqual(@as(?f32, 3.5), s.p95_ms);
    try t.expectEqual(@as(?usize, 3), s.peak);
    try t.expectEqual(@as(?f64, 1.75), s.mean_ms);
    const ranked = Slowest.scan(d, d.full());
    try t.expectEqualSlices(usize, &.{ 2, 4, 1, 11, 6, 8, 9, 10, 12 }, &ranked.indices);
    try t.expectEqual(@as(usize, 9), ranked.len);
    try t.expect(std.math.isNan(d.logs[0]));
    try t.expectEqual(@as(f32, 1), d.logs[6]);
    try t.expectError(error.InvalidMilliseconds, parse(t.allocator, "0\n# note\nbad", 10, &line));
    try t.expectEqual(@as(usize, 3), line);
    try t.expectError(error.NoFrames, parse(t.allocator, "\t\n # none\n", 10, &line));
    try t.expectError(error.InvalidRange, parseRange("0:1"));
    try t.expectError(error.InvalidRange, parseRange("2:1"));
    try t.expectError(error.InvalidRange, parseRange("1:1_1"));
    try t.expectEqual(0, try milliseconds("-0.000e-999"));
    try t.expectError(error.InvalidMilliseconds, milliseconds("1e-999"));
    try t.expectError(error.InvalidMilliseconds, milliseconds("1e-80"));
}
