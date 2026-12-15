//! Bounded numeric labels for chart axes and value readouts.
//! One ASCII byte per terminal cell. This is presentation only. Use the
//! original number to select or export a record.
const std = @import("std");
const math = std.math;
const Label = @This();

/// "-1.2345678901234567e-123" fits every finite f64 in scientific form.
pub const capacity = 24;
storage: [capacity]u8 = undefined,
len: u8 = 0,
rounded: bool = false,

pub fn text(self: *const Label) []const u8 {
    return self.storage[0..self.len];
}

fn copy(s: []const u8, rounded: bool) Label {
    var result: Label = .{ .len = @intCast(s.len), .rounded = rounded };
    @memcpy(result.storage[0..s.len], s);
    return result;
}

/// Prefer a round-tripping decimal, then a round-tripping exponent. Use
/// the remaining columns to keep as many fractional digits as possible.
/// Returns null for non-finite values or if a signed, nonzero reading
/// cannot fit. Negative zero has the same label as positive zero.
pub fn fit(value: f64, columns: usize) ?Label {
    const width = @min(columns, capacity);
    if (width == 0 or !math.isFinite(value)) return null;
    if (value == 0) return copy("0", false);
    const mag = @abs(value);
    var buf: [std.fmt.format_float.min_buffer_size]u8 = undefined;
    var whole: ?usize = null;
    var first: usize = 0;
    if (mag >= 1e-4 and mag < 1e24) {
        const decimal = std.fmt.formatFloat(&buf, value, .{ .mode = .decimal }) catch unreachable;
        if (decimal.len <= width) return copy(decimal, false);
        whole = std.mem.indexOfScalar(u8, decimal, '.');
        first = std.mem.indexOfNone(u8, decimal, "-.0").?;
    }

    const sci = std.fmt.formatFloat(&buf, value, .{}) catch unreachable;
    if (sci.len <= width) return copy(sci, false);
    const suffix = sci.len - std.mem.indexOfScalar(u8, sci, 'e').?;
    const sign: usize = @intFromBool(value < 0);
    // One digit and an exponent are the smallest possible scientific form.
    const available = width -| (sign + suffix + 2);
    if (whole) |n| {
        // Below 1 the sign, point and leading zeros all take space before
        // the first significant digit. Keep the better of the two forms.
        const fixed = width -| (n + 1);
        if (n <= width and (mag >= 1 or width > first + available)) {
            const decimal = std.fmt.formatFloat(&buf, value, .{ .mode = .decimal, .precision = fixed }) catch unreachable;
            const s = if (fixed == 0) decimal else std.mem.trimRight(u8, std.mem.trimRight(u8, decimal, "0"), ".");
            if (s.len <= width) return copy(s, true);
        }
    }
    if (width < sign + suffix + 1) return null;
    // Rounding through a power of ten may add an exponent digit.
    var precision = available;
    while (true) : (precision -= 1) {
        const out = std.fmt.formatFloat(&buf, value, .{ .precision = precision }) catch unreachable;
        if (out.len <= width) {
            // A larger budget can round an otherwise finite label up
            // past floatMax. Try a shorter finite exponent before giving
            // up so that widening a column never loses a readable value.
            if (mag >= 1e308 and !math.isFinite(std.fmt.parseFloat(f64, out) catch return null)) {
                if (precision == 0) return null;
                continue;
            }
            // Make a collapsed tick indistinguishable from its exact
            // neighbor. For example, keep "1e9" and "1.00e9" together.
            if (precision == 0) return copy(out, true);
            const e = std.mem.indexOfScalar(u8, out, 'e').?;
            const mantissa = std.mem.trimRight(u8, std.mem.trimRight(u8, out[0..e], "0"), ".");
            std.mem.copyForwards(u8, buf[mantissa.len..], out[e..]);
            return copy(buf[0 .. mantissa.len + out.len - e], true);
        }
        if (precision == 0) return null;
    }
}

test "a budget that rounds past floatMax keeps the best shorter finite label" {
    for ([_]f64{ std.math.floatMax(f64), -std.math.floatMax(f64) }) |value| {
        var previous: f64 = 0;
        for (12..capacity + 1) |width| {
            const n = fit(value, width) orelse return error.NoLabel;
            const parsed = try std.fmt.parseFloat(f64, n.text());
            try std.testing.expect(math.isFinite(parsed));
            try std.testing.expectEqual(value < 0, parsed < 0);
            try std.testing.expect(@abs(parsed) >= previous);
            try std.testing.expectEqual(parsed != value, n.rounded);
            previous = @abs(parsed);
        }
        try std.testing.expectEqual(@abs(value), previous);
    }
}

test "measurement labels use the available columns before rounding" {
    const t = std.testing;
    try t.expectEqualStrings("3.302", fit(3.302, 5).?.text());
    try t.expectEqualStrings("1700000004000", fit(1700000004000, 13).?.text());
    try t.expectEqualStrings("1e9", fit(1000000000, 3).?.text());
    try t.expectEqualStrings("1e9", fit(1000000001, 7).?.text());
    try t.expect(fit(1000000001, 7).?.rounded);
    try t.expectEqualStrings("0", fit(-0.0, 1).?.text());
    try t.expectEqualStrings("12.346", fit(12.34567, 6).?.text());
    try t.expectEqualStrings("-3.3", fit(-3.301, 5).?.text());
    try t.expect(fit(-3.301, 5).?.rounded);
    try t.expect(fit(9.99, 1) == null);
    try t.expect(fit(math.floatMax(f64), 5) == null);
    try t.expect(fit(math.nan(f64), 8) == null and fit(math.inf(f64), 8) == null);
}

test "numeric labels are bounded, parseable, signed correctly and exact at full width" {
    const t = std.testing;
    var prng = std.Random.DefaultPrng.init(7823);
    for (0..3000) |i| {
        const x: f64 = switch (i) {
            0 => math.floatTrueMin(f64),
            1 => -math.floatMax(f64),
            2 => 9.9999e99,
            3 => -0.00049999,
            else => @bitCast(prng.random().int(u64)),
        };
        if (!math.isFinite(x)) continue;
        for ([_]usize{ 0, 1, 3, 5, 7, 10, 13, 18, 24, 200 }) |w| {
            const label = fit(x, w) orelse {
                try t.expect(w < capacity);
                continue;
            };
            try t.expect(label.len <= w);
            const parsed = try std.fmt.parseFloat(f64, label.text());
            try t.expect(math.isFinite(parsed));
            try t.expectEqual(x < 0, parsed < 0);
            try t.expectEqual(x == 0, parsed == 0);
            if (!label.rounded or w >= capacity) try t.expectEqual(x, parsed);
        }
    }
}
