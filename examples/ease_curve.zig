//! A CSS timing curve at thousandth precision. Keep edits integral so
//! nudging left then right and exporting the value are exact.
const std = @import("std");
const ui = @import("tidal");
const Curve = @This();

a: Point,
b: Point,

pub const Point = struct {
    x: i16,
    y: i16,

    pub fn move(p: Point, dx: i16, dy: i16) Point {
        return .{ .x = std.math.clamp(p.x +| dx, 0, 1000), .y = std.math.clamp(p.y +| dy, -500, 1500) };
    }
};

pub const Preset = struct { key: []const u8, name: []const u8, curve: Curve };
pub const presets = [_]Preset{
    .{ .key = "linear", .name = "Linear", .curve = make(0, 0, 1000, 1000) },
    .{ .key = "ease-in", .name = "Ease in", .curve = make(420, 0, 1000, 1000) },
    .{ .key = "ease-out", .name = "Ease out", .curve = make(0, 0, 580, 1000) },
    .{ .key = "ease-in-out", .name = "Ease in out", .curve = make(420, 0, 580, 1000) },
    .{ .key = "ease", .name = "Ease", .curve = make(250, 100, 250, 1000) },
    .{ .key = "back", .name = "Back", .curve = make(330, -370, 670, 1370) },
};

fn make(x1: i16, y1: i16, x2: i16, y2: i16) Curve {
    return .{ .a = .{ .x = x1, .y = y1 }, .b = .{ .x = x2, .y = y2 } };
}

pub fn unit(n: anytype) f64 {
    return @as(f64, @floatFromInt(n)) / 1000;
}

pub fn timing(curve: Curve) ui.motion.Bezier {
    return .{ .x1 = unit(curve.a.x), .y1 = unit(curve.a.y), .x2 = unit(curve.b.x), .y2 = unit(curve.b.y) };
}

fn coordinate(raw: []const u8, x: bool) !i16 {
    const text = std.mem.trim(u8, raw, " \t");
    if (text.len == 0 or text.len > 12) return error.InvalidCurve;
    const negative = text[0] == '-';
    const unsigned = text[@intFromBool(negative)..];
    var it = std.mem.splitScalar(u8, unsigned, '.');
    const whole = it.next().?;
    const fract = it.next() orelse "";
    if (whole.len + fract.len == 0 or fract.len > 3 or it.next() != null or std.mem.endsWith(u8, unsigned, ".")) return error.InvalidCurve;
    for (whole) |byte| if (!std.ascii.isDigit(byte)) return error.InvalidCurve;
    for (fract) |byte| if (!std.ascii.isDigit(byte)) return error.InvalidCurve;
    const integer = if (whole.len == 0) 0 else std.fmt.parseInt(u8, whole, 10) catch return error.InvalidCurve;
    if (integer > 1) return error.InvalidCurve;
    var n: i16 = integer;
    for (0..3) |i| n = n * 10 + if (i < fract.len) @as(i16, fract[i] - '0') else 0;
    if (negative) n = -n;
    if ((x and (n < 0 or n > 1000)) or n < -500 or n > 1500) return error.InvalidCurve;
    return n;
}

pub fn parse(value: []const u8) !Curve {
    for (presets) |p| if (std.mem.eql(u8, value, p.key)) return p.curve;
    const prefix = "cubic-bezier(";
    const list = if (std.mem.startsWith(u8, value, prefix) and std.mem.endsWith(u8, value, ")"))
        value[prefix.len .. value.len - 1]
    else
        value;
    var parts = std.mem.splitScalar(u8, list, ',');
    var n: [4]i16 = undefined;
    for (&n, 0..) |*v, i| v.* = try coordinate(parts.next() orelse return error.InvalidCurve, i % 2 == 0);
    if (parts.next() != null) return error.InvalidCurve;
    return make(n[0], n[1], n[2], n[3]);
}

pub fn number(buf: *[8]u8, n: i16) []const u8 {
    const s = std.fmt.bufPrint(buf, "{d:.3}", .{unit(n)}) catch unreachable;
    return std.mem.trimRight(u8, std.mem.trimRight(u8, s, "0"), ".");
}

pub fn css(curve: Curve, buf: *[64]u8) []const u8 {
    var temp: [4][8]u8 = undefined;
    return std.fmt.bufPrint(buf, "cubic-bezier({s}, {s}, {s}, {s})", .{
        number(&temp[0], curve.a.x), number(&temp[1], curve.a.y),
        number(&temp[2], curve.b.x), number(&temp[3], curve.b.y),
    }) catch unreachable;
}

pub const Settings = struct {
    curve: Curve = presets[5].curve,
    duration: u32 = 480,

    pub fn write(self: Settings, writer: anytype) !void {
        var buf: [64]u8 = undefined;
        try writer.print("{d}ms {s}\n", .{ self.duration, self.curve.css(&buf) });
    }

    pub fn samples(self: Settings, writer: anytype, count: usize) !void {
        try writer.writeAll("time_ms,progress,value\n");
        for (0..count) |i| {
            const progress = @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(count - 1));
            try writer.print("{d:.3},{d:.6},{d:.6}\n", .{
                @as(f64, @floatFromInt(self.duration)) * progress, progress, self.curve.timing().at(progress),
            });
        }
    }
};

test "preset and edited CSS values round trip at the step precision" {
    const t = std.testing;
    var b: [64]u8 = undefined;
    for (presets) |p| {
        try t.expectEqualDeep(p.curve, try parse(p.curve.css(&b)));
        try t.expectEqualDeep(p.curve, try parse(p.key));
    }
    var i: i16 = -500;
    while (i <= 1500) : (i += 1) {
        const curve = make(std.math.clamp(i, 0, 1000), i, std.math.clamp(1000 - i, 0, 1000), 1000 - i);
        try t.expectEqualDeep(curve, try parse(curve.css(&b)));
    }
    try t.expectEqualStrings("cubic-bezier(0.3, -0.25, 0.123, 1)", (try parse(".3,-.25,0.123, 1")).css(&b));
    for ([_][]const u8{ "0,1,1", "0,0,1,1,2", "2,0,0,1", "1,-.501,0,1", "1,0,0,1.501", "1,0,.0001,1", "1,0,NaN,1", "1,,0,1" }) |bad|
        try t.expectError(error.InvalidCurve, parse(bad));
}
