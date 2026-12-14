//! A bounded chart axis. Pair one scale per dimension and use invert for
//! picking. For a y-up plot map the domain to a descending screen range.
//!
//!     const y = Scale.init(.log, 1, 100, 60, 0).?;
//!     const pixel = y.project(10).?;
//!     const reading = y.invert(pixel).?;
//!     var labels: [5]f64 = undefined;
//!     for (y.ticks(&labels)) |value| drawLabel(y.project(value).?, value);
//!
//! No allocation. Finite precision can map distinct values to the same
//! position, particularly when the output interval spans very few floats.
const std = @import("std");
const math = std.math;
const Scale = @This();

pub const Kind = enum(u32) { linear, log };
pub const Label = @import("scale_label.zig");
pub const max_ticks = 256;

test {
    _ = Label;
}

kind: Kind,
domain_start: f64,
domain_end: f64,
range_start: f64,
range_end: f64,

/// Both intervals must have distinct finite endpoints. Either can descend.
/// A logarithmic domain must be strictly positive. Its range can cross zero.
pub fn init(kind: Kind, domain_start: f64, domain_end: f64, range_start: f64, range_end: f64) ?Scale {
    const s = Scale{
        .kind = kind,
        .domain_start = domain_start,
        .domain_end = domain_end,
        .range_start = range_start,
        .range_end = range_end,
    };
    return if (s.valid()) s else null;
}

pub fn valid(s: Scale) bool {
    return math.isFinite(s.domain_start) and math.isFinite(s.domain_end) and
        math.isFinite(s.range_start) and math.isFinite(s.range_end) and
        s.domain_start != s.domain_end and s.range_start != s.range_end and
        (s.kind != .log or (s.domain_start > 0 and s.domain_end > 0));
}

/// Map a domain value to a position. Out-of-domain and non-finite inputs
/// return null. Endpoints map exactly, including on reversed axes.
pub fn project(s: Scale, value: f64) ?f64 {
    return s.map(value, false);
}

/// Map a position back to a domain value. Returns null outside the range.
pub fn invert(s: Scale, position: f64) ?f64 {
    return s.map(position, true);
}

fn map(s: Scale, x: f64, comptime inverse: bool) ?f64 {
    if (!s.valid()) return null;
    const a = if (inverse) s.range_start else s.domain_start;
    const b = if (inverse) s.range_end else s.domain_end;
    const c = if (inverse) s.domain_start else s.range_start;
    const d = if (inverse) s.domain_end else s.range_end;
    if (x == a) return c;
    if (x == b) return d;
    if (!(x > @min(a, b) and x < @max(a, b))) return null;
    if (s.kind == .linear and a == c and b == d) return x;

    const t = if (!inverse and s.kind == .log)
        logFraction(a, b, x)
    else
        fraction(a, b, x);
    const result = if (inverse and s.kind == .log)
        logMix(c, d, t)
    else
        mix(c, d, t);
    // Clamp only rounding at an endpoint. Input bounds were checked above.
    return math.clamp(result, @min(c, d), @max(c, d));
}

fn fraction(a: f64, b: f64, x: f64) f64 {
    const span = b - a;
    if (math.isFinite(span)) return (x - a) / span;
    return (x * 0.5 - a * 0.5) / (b * 0.5 - a * 0.5);
}

fn mix(a: f64, b: f64, t: f64) f64 {
    // A difference preserves small offsets. Opposite signs can overflow it.
    if ((a < 0) != (b < 0)) return a * (1 - t) + b * t;
    return a + (b - a) * t;
}

fn naturalLog(x: f64) f64 {
    // Normalize subnormals before Zig 0.14 compiler-rt log.
    if (x < math.floatMin(f64)) return @log(x * 0x1p54) - 54 * math.ln2;
    return @log(x);
}

// For close endpoints the two logarithms can round to the same number.
// Use displacements relative to the start, keeping the ratio away from -1.
// For wide spans use the logs directly so even max/min cannot overflow.
fn logFraction(a: f64, b: f64, x: f64) f64 {
    if (@abs(b - a) <= a * 0.5)
        return math.log1p((x - a) / a) / math.log1p((b - a) / a);
    return fraction(naturalLog(a), naturalLog(b), naturalLog(x));
}

fn logMix(a: f64, b: f64, t: f64) f64 {
    if (@abs(b - a) <= a * 0.5)
        return a + a * math.expm1(t * math.log1p((b - a) / a));
    return @exp(mix(naturalLog(a), naturalLog(b), t));
}

/// Distinct domain values in axis order, in the first min(dest.len, 256)
/// slots. Use 1/2/5 decimal steps for linear and sub-decade log windows.
/// Wider log axes use powers of ten with 2/5 subdivisions when space permits.
/// One slot returns the start. If fewer than two useful ticks fit in a
/// larger buffer, return both endpoints. Invalid scales return no ticks.
pub fn ticks(s: Scale, dest: []f64) []const f64 {
    if (dest.len == 0 or !s.valid()) return dest[0..0];
    if (dest.len == 1) {
        dest[0] = s.domain_start;
        return dest[0..1];
    }
    const out = dest[0..@min(dest.len, max_ticks)];
    const lo = @min(s.domain_start, s.domain_end);
    const hi = @max(s.domain_start, s.domain_end);
    const n = if (s.kind == .log and hi / lo >= 10)
        logTicks(lo, hi, out)
    else
        linearTicks(lo, hi, out);
    if (n < 2) {
        out[0] = s.domain_start;
        out[1] = s.domain_end;
        return out[0..2];
    }
    if (s.domain_start > s.domain_end) std.mem.reverse(f64, out[0..n]);
    return out[0..n];
}

// The tick code alone uses this ~5 KiB read-only table. Generate in extended
// precision to avoid accumulating rounding errors over hundreds of decades.
// The sentinel at -324 rounds to zero.
fn power(e: i32) f64 {
    const table = comptime blk: {
        var values: [633]f64 = undefined;
        var p: comptime_float = 1;
        for (0..325) |i| {
            values[324 - i] = 1.0 / p;
            if (i <= 308) values[324 + i] = p;
            p *= 10;
        }
        break :blk values;
    };
    return table[@intCast(e + 324)];
}

// Find the last representable decade boundary at or below x. Using the
// table directly also handles rounded log10 results next to a power of ten.
fn decade(x: f64) i32 {
    var lo: i32 = -324;
    var hi: i32 = 309;
    while (hi - lo > 1) {
        const mid = @divFloor(lo + hi, 2);
        if (power(mid) <= x) lo = mid else hi = mid;
    }
    return lo;
}

fn linearTicks(lo: f64, hi: f64, out: []f64) usize {
    const intervals: f64 = @floatFromInt(out.len - 1);
    const span = hi - lo;
    const raw = if (math.isFinite(span)) span / intervals else hi / intervals - lo / intervals;
    if (!math.isFinite(raw)) return 0;
    const e = decade(raw);
    const unit = @max(math.floatTrueMin(f64), power(e));
    // Allow a few rounding bits in the span, e.g. (0.4 - 0.1) / 3.
    const threshold = raw * (1 - 4 * math.floatEps(f64));
    const factor: f64 = if (unit >= threshold) 1 else if (unit * 2 >= threshold) 2 else if (unit * 5 >= threshold) 5 else 10;
    const step = factor * unit;
    if (!math.isFinite(step)) return 0;
    // For fractional labels divide by an integer where possible, e.g. 3/5
    // lands on the expected 0.6 endpoint even though 3*0.2 rounds above it.
    const divisor = if (e < 0 and e >= -308) power(-e) / factor else 0;
    const first = @floor(lo / step);
    var n: usize = 0;
    // Derive each multiple independently. Adding step repeatedly can stall
    // when the interval spans fewer representable values than label slots.
    for (0..out.len + 2) |i| {
        const k = first + @as(f64, @floatFromInt(i));
        const v = if (divisor > 0) k / divisor else k * step;
        if (v < lo or (n > 0 and v <= out[n - 1])) continue;
        if (v > hi or n == out.len) break;
        out[n] = v;
        n += 1;
    }
    return n;
}

fn logTicks(lo: f64, hi: f64, out: []f64) usize {
    const first = decade(lo);
    const last = decade(hi);
    var n: usize = 0;
    var e = first;
    while (e <= last) : (e += 1) {
        for ([_]f64{ 1, 2, 5 }) |factor| {
            const v = power(e) * factor;
            if (v < lo or v > hi) continue;
            if (n == out.len) break;
            out[n] = v;
            n += 1;
        } else continue;
        break;
    } else return n;

    // Too many subdivisions. Select uniformly spaced whole decades.
    e = if (power(first) < lo) first + 1 else first;
    const intervals: i32 = @intCast(out.len - 1);
    const stride = @max(1, @divFloor(last - e + intervals - 1, intervals));
    n = 0;
    while (e <= last) : (e += stride) {
        out[n] = power(e);
        n += 1;
    }
    return n;
}

const testing = std.testing;

test "bounded scale accepts descending axes and rejects invalid data" {
    const y = init(.linear, -5, 5, 90, 10).?;
    try testing.expectEqual(@as(f64, 30), y.project(2.5).?);
    try testing.expectEqual(@as(f64, 2.5), y.invert(30).?);
    try testing.expectEqual(@as(f64, 70), init(.linear, 5, -5, 90, 10).?.project(2.5).?);
    try testing.expect(init(.linear, -0.0, 0, 0, 1) == null);
    try testing.expect(init(.linear, 1, 2, 1, 1) == null);
    try testing.expect(init(.log, 1, 0, 1, 2) == null);
    try testing.expect(init(.log, -1, 1, 1, 2) == null);
    for ([_]f64{ math.nan(f64), math.inf(f64), -math.inf(f64) }) |v| {
        try testing.expect(init(.linear, 0, v, 0, 1) == null);
        try testing.expect(init(.log, 1, 2, v, 1) == null);
        try testing.expect(y.project(v) == null and y.invert(v) == null);
    }
    try testing.expect(y.project(5.01) == null and y.project(-5.01) == null);
    try testing.expect(y.invert(91) == null and y.invert(9) == null);
    var invalid = y;
    invalid.domain_start = 5;
    var buf: [8]f64 = undefined;
    try testing.expect(invalid.project(5) == null and invalid.ticks(&buf).len == 0);
}

test "scale preserves large offsets, close logarithms and extreme endpoints" {
    const start: f64 = 1e18;
    const max = math.floatMax(f64);
    const tiny = math.floatTrueMin(f64);
    for ([_]Kind{ .log, .linear }) |kind| {
        const s = init(kind, start + 512, start, 0, 4).?;
        try testing.expectApproxEqAbs(@as(f64, 3), s.project(start + 128).?, 1e-14);
        try testing.expectEqual(start + 128, s.invert(3).?);
        const adjacent = init(kind, max, math.nextAfter(f64, max, 0), 0, 1).?;
        try testing.expectEqual(max, adjacent.invert(0).?);
        try testing.expectEqual(@as(f64, 1), adjacent.project(adjacent.domain_end).?);
        try testing.expect(math.isFinite(adjacent.invert(0.5).?));
    }
    const length = init(.linear, -max, max, max, -max).?;
    try testing.expectEqual(tiny, init(.linear, -max, max, -max, max).?.project(tiny).?);
    try testing.expectEqual(@as(f64, 0), length.project(0).?);
    try testing.expectApproxEqRel(-max / 2, length.invert(max / 2).?, 1e-15);
    const log = init(.log, tiny, max, 100, 0).?;
    try testing.expectEqual(tiny, log.invert(100).?);
    try testing.expectEqual(max, log.invert(0).?);
    try testing.expectApproxEqRel(@sqrt(tiny * max), log.invert(50).?, 1e-12);
    try testing.expectApproxEqAbs(@as(f64, 0.25), init(.log, 1, 10000, 0, 1).?.project(10).?, 1e-15);
}

test "scale ticks use stable decimal multiples, decades and bounded fallback" {
    var storage: [max_ticks + 1]f64 = undefined;
    const s = init(.linear, 0, 0.6, 10, 20).?;
    try testing.expectEqual(@as(usize, 0), s.ticks(storage[0..0]).len);
    try testing.expectEqualSlices(f64, &.{0}, s.ticks(storage[0..1]));
    try testing.expectEqualSlices(f64, &.{ 0, 0.6 }, s.ticks(storage[0..2]));
    try testing.expectEqualSlices(f64, &.{ 0, 0.2, 0.4, 0.6 }, s.ticks(storage[0..4]));
    try testing.expectEqualSlices(f64, &.{ 0.1, 0.2, 0.3, 0.4 }, init(.linear, 0.1, 0.4, 0, 1).?.ticks(storage[0..4]));
    try testing.expectEqual(@as(f64, 1e-323), power(-323));
    try testing.expectEqual(@as(f64, 1e308), power(308));
    const reverse = init(.linear, 95, -12, 0, 1).?;
    try testing.expectEqualSlices(f64, &.{ 80, 60, 40, 20, 0 }, reverse.ticks(storage[0..7]));
    const log = init(.log, 100, 1, 0, 60).?;
    try testing.expectEqualSlices(f64, &.{ 100, 10, 1 }, log.ticks(storage[0..3]));
    try testing.expectEqualSlices(f64, &.{ 100, 50, 20, 10, 5, 2, 1 }, log.ticks(storage[0..7]));
    try testing.expectEqualSlices(f64, &.{ 10, 11, 12 }, init(.log, 10, 12, 0, 1).?.ticks(storage[0..3]));
    storage[max_ticks] = -1;
    const wide = init(.log, math.floatTrueMin(f64), math.floatMax(f64), 0, 1).?;
    try testing.expect(wide.ticks(&storage).len <= max_ticks);
    try testing.expectEqual(@as(f64, -1), storage[max_ticks]);
}

test "scale projects, inverts and labels random full-range axes monotonically" {
    var prng = std.Random.DefaultPrng.init(98725);
    const r = prng.random();
    var storage: [max_ticks]f64 = undefined;
    for (0..2000) |_| {
        const kind: Kind = if (r.boolean()) .log else .linear;
        var ends: [4]f64 = undefined;
        for (&ends, 0..) |*end, i| {
            const x: f64 = @bitCast(r.int(u64));
            end.* = if (kind == .log and i < 2) @abs(x) else x;
        }
        const s = init(kind, ends[0], ends[1], ends[2], ends[3]) orelse continue;
        try testing.expectEqual(ends[2], s.project(ends[0]).?);
        try testing.expectEqual(ends[3], s.project(ends[1]).?);
        try testing.expectEqual(ends[0], s.invert(ends[2]).?);
        try testing.expectEqual(ends[1], s.invert(ends[3]).?);
        const capacity = r.intRangeAtMost(usize, 2, max_ticks);
        const labels = s.ticks(storage[0..capacity]);
        try testing.expect(labels.len >= 2 and labels.len <= capacity);
        var prev = ends[2];
        for (labels, 0..) |value, i| {
            if (i > 0) try testing.expect(if (ends[0] < ends[1]) value > labels[i - 1] else value < labels[i - 1]);
            const pos = s.project(value).?;
            try testing.expect(if (ends[2] < ends[3]) pos >= prev else pos <= prev);
            prev = pos;
        }
        prev = ends[0];
        for (1..16) |i| {
            const pos = mix(ends[2], ends[3], @as(f64, @floatFromInt(i)) / 16);
            const value = s.invert(pos).?;
            try testing.expect(if (ends[0] < ends[1]) value >= prev else value <= prev);
            try testing.expectApproxEqAbs(@as(f64, @floatFromInt(i)) / 16, fraction(ends[2], ends[3], s.project(value).?), 1e-10);
            prev = value;
        }
    }
}
