//! Read-only statistics over a regularly sampled signal. A subslice defines
//! its own index origin. NaNs and infinities count as missing measurements.
const std = @import("std");
const Stats = @This();

count: usize = 0,
missing: usize = 0,
/// Extrema, their first indices and the mean are meaningful when count > 0.
min: f32 = 0,
max: f32 = 0,
min_index: usize = 0,
max_index: usize = 0,
mean: f64 = 0,

/// One pass with a compensated f64 sum. Extrema retain their original
/// indices across gaps and treat both signs of zero as equal.
pub fn init(values: []const f32) Stats {
    var stats = Stats{ .min = std.math.inf(f32), .max = -std.math.inf(f32) };
    var sum: f64 = 0;
    var correction: f64 = 0;
    for (values, 0..) |value, i| {
        if (!std.math.isFinite(value)) continue;
        if (value < stats.min) {
            stats.min = value;
            stats.min_index = i;
        }
        if (value > stats.max) {
            stats.max = value;
            stats.max_index = i;
        }
        stats.count += 1;
        // Neumaier compensation keeps small measurements when a large
        // sample is later cancelled by an opposite one.
        const v: f64 = value;
        const next = sum + v;
        correction += if (@abs(sum) >= @abs(v)) (sum - next) + v else (v - next) + sum;
        sum = next;
    }
    if (stats.count == 0) return .{ .missing = values.len };
    stats.missing = values.len - stats.count;
    stats.mean = (sum + correction) / @as(f64, @floatFromInt(stats.count));
    return stats;
}

const sign: u32 = 1 << 31;

// IEEE 754 finite floats are sign-magnitude. Invert negative encodings
// and flip the positive sign bit to get ascending unsigned keys.
fn key(value: f32) u32 {
    const bits: u32 = @bitCast(value);
    return bits ^ (if (bits & sign == 0) sign else std.math.maxInt(u32));
}

fn fromKey(k: u32) f32 {
    return @bitCast(k ^ (if (k & sign != 0) sign else std.math.maxInt(u32)));
}

// One-based ceil(n * percent / 100), even when the product would overflow.
fn rank(n: usize, percent: u8) usize {
    return n / 100 * percent + (n % 100 * percent + 99) / 100;
}

/// Exact nearest-rank percentile for 1..100, excluding missing samples.
/// Returns null for an invalid percentage or no finite data. In the
/// sorted order -0 precedes +0. At most five scans, 256 counters, no allocation.
pub fn percentile(values: []const f32, percent: u8) ?f32 {
    if (percent == 0 or percent > 100) return null;
    var low: u32 = std.math.maxInt(u32);
    var high: u32 = 0;
    var count: usize = 0;
    for (values) |value| {
        if (!std.math.isFinite(value)) continue;
        const k = key(value);
        low = @min(low, k);
        high = @max(high, k);
        count += 1;
    }
    if (count == 0) return null;
    var target = rank(count, percent);
    if (target == 1) return fromKey(low);
    if (target == count or low == high) return fromKey(high);

    // Start at the highest differing bit. Mask all bits already fixed
    // by the endpoints, then choose eight more bits on each pass.
    var shift: u5 = @intCast(24 -| @clz(low ^ high));
    var mask = @as(u32, 0xffffff00) << shift;
    var prefix = low & mask;
    while (true) {
        var bins = [_]usize{0} ** 256;
        for (values) |value| {
            const k = key(value);
            if (k & mask == prefix and std.math.isFinite(value)) bins[@as(u8, @truncate(k >> shift))] += 1;
        }
        // Rebase the one-based target on the selected bucket.
        for (bins, 0..) |n, digit| {
            if (target <= n) {
                prefix |= @as(u32, @intCast(digit)) << shift;
                break;
            }
            target -= n;
        } else unreachable;
        if (shift == 0) return fromKey(prefix);
        mask |= @as(u32, 255) << shift;
        shift -|= 8; // The last digit may overlap the fixed prefix.
    }
}

test "finite counts and first extrema retain source indices through gaps" {
    const t = std.testing;
    const nan = std.math.nan(f32);
    const inf = std.math.inf(f32);
    try t.expectEqual(Stats{}, init(&.{}));
    try t.expectEqual(Stats{ .missing = 3 }, init(&.{ nan, -inf, inf }));
    const values = [_]f32{ nan, 4, inf, -3, -inf, -3, 4, 3 };
    try t.expectEqual(Stats{
        .count = 5,
        .missing = 3,
        .min = -3,
        .min_index = 3,
        .max = 4,
        .max_index = 1,
        .mean = 1,
    }, init(&values));
    try t.expectEqual(Stats{ .count = 2 }, init(&.{ 0.0, -0.0 }));
    try t.expectEqual(@as(usize, 3), init(values[3..]).max_index);
    const max = std.math.floatMax(f32);
    try t.expectEqual(@as(f64, 0.25), init(&.{ max, 1, -max, 0 }).mean);
    try t.expectEqual(@as(f64, -max), init(&.{ -max, -max, -max }).mean);
}

test "nearest rank skips missing, rejects invalid percent and preserves signed zero" {
    const t = std.testing;
    const nan = std.math.nan(f32);
    const inf = std.math.inf(f32);
    try t.expect(percentile(&.{}, 50) == null);
    try t.expect(percentile(&.{ nan, -inf, inf }, 100) == null);
    try t.expect(percentile(&.{42}, 0) == null);
    try t.expect(percentile(&.{42}, 101) == null);
    try t.expectEqual(std.math.maxInt(usize), rank(std.math.maxInt(usize), 100));
    const values = [_]f32{ inf, 0.0, 8, -0.0, nan, -4, -inf };
    try t.expectEqual(@as(f32, -4), percentile(&values, 25).?);
    try t.expectEqual(sign, @as(u32, @bitCast(percentile(&values, 50).?)));
    try t.expectEqual(@as(u32, 0), @as(u32, @bitCast(percentile(&values, 51).?)));
    try t.expectEqual(@as(f32, 8), percentile(&values, 100).?);
    // The nonfinite values share leading exponent bits with the maximum.
    const max = std.math.floatMax(f32);
    const extremes = [_]f32{ nan, inf, max, max, -max, -inf };
    try t.expectEqual(max, percentile(&extremes, 50).?);
}

fn less(_: void, a: f32, b: f32) bool {
    if (a == 0 and b == 0) return std.math.signbit(a) and !std.math.signbit(b);
    return a < b;
}

test "radix selection agrees bit-for-bit with sorting even for shared prefixes" {
    const t = std.testing;
    var prng = std.Random.DefaultPrng.init(0x7a91);
    const random = prng.random();
    var source: [257]f32 = undefined;
    var sorted: [source.len]f32 = undefined;
    for (0..50) |round| {
        const values = source[0 .. 1 + random.uintLessThan(usize, source.len)];
        var n: usize = 0;
        for (values) |*sample| {
            sample.* = switch (round % 5) {
                0 => @bitCast(random.int(u32)),
                1 => @bitCast(@as(u32, 0xbfc00000) + random.int(u8)),
                2 => @floatFromInt(random.int(i3)),
                3 => @bitCast(random.int(u32) & 0x807fffff),
                else => if (random.boolean()) std.math.nan(f32) else 42,
            };
            if (!std.math.isFinite(sample.*)) continue;
            sorted[n] = sample.*;
            n += 1;
        }
        const stats = init(values);
        try t.expectEqual(n, stats.count);
        try t.expectEqual(values.len - n, stats.missing);
        if (n == 0) continue;
        std.mem.sort(f32, sorted[0..n], {}, less);
        try t.expectEqual(sorted[0], stats.min);
        try t.expectEqual(sorted[n - 1], stats.max);
        for (1..101) |p| {
            const expected = sorted[(n * p - 1) / 100];
            const actual = percentile(values, @intCast(p)).?;
            try t.expectEqual(@as(u32, @bitCast(expected)), @as(u32, @bitCast(actual)));
        }
    }
}
