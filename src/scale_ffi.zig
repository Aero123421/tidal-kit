//! Checked, native-endian numeric scales shared by C and WebAssembly.
//! Callers can reuse or copy a scale without a surface or handle.
const std = @import("std");
const Scale = @import("scale.zig");
const failed = std.math.maxInt(u32);

const Axis = extern struct {
    domain_start: f64,
    domain_end: f64,
    range_start: f64,
    range_end: f64,
    kind: u32,
    reserved: u32 = 0,

    fn read(raw: ?*align(1) const Axis) ?Scale {
        const s = raw orelse return null;
        if (s.reserved != 0 or s.kind > @intFromEnum(Scale.Kind.log)) return null;
        return Scale.init(@enumFromInt(s.kind), s.domain_start, s.domain_end, s.range_start, s.range_end);
    }
};

export fn tidal_scale_init(raw: ?*align(1) Axis, kind: u32, d0: f64, d1: f64, r0: f64, r1: f64) u32 {
    const out = raw orelse return 0;
    const axis = Axis{ .kind = kind, .domain_start = d0, .domain_end = d1, .range_start = r0, .range_end = r1 };
    _ = Axis.read(&axis) orelse return 0;
    out.* = axis;
    return 1;
}

export fn tidal_scale_project(raw: ?*align(1) const Axis, value: f64, out: ?*align(1) f64) u32 {
    const s = Axis.read(raw) orelse return 0;
    (out orelse return 0).* = s.project(value) orelse return 0;
    return 1;
}

export fn tidal_scale_invert(raw: ?*align(1) const Axis, position: f64, out: ?*align(1) f64) u32 {
    const s = Axis.read(raw) orelse return 0;
    (out orelse return 0).* = s.invert(position) orelse return 0;
    return 1;
}

export fn tidal_scale_ticks(raw: ?*align(1) const Axis, out: ?[*]align(1) f64, capacity: u32) u32 {
    const s = Axis.read(raw) orelse return failed;
    if (capacity == 0) return 0;
    const dst = out orelse return failed;
    var buf: [Scale.max_ticks]f64 = undefined;
    const ticks = s.ticks(buf[0..@min(capacity, buf.len)]);
    @memcpy(dst[0..ticks.len], ticks);
    return @intCast(ticks.len);
}

export fn tidal_scale_map(raw: ?*align(1) const Axis, values: ?[*]align(1) const f64, out: ?[*]align(1) f64, count: u32, inverse: u32) u32 {
    const s = Axis.read(raw) orelse return 0;
    if (inverse > 1 or count > 1 << 20) return 0;
    if (count == 0) return 1;
    const src = values orelse return 0;
    const dst = out orelse return 0;
    const a = @intFromPtr(src);
    const b = @intFromPtr(dst);
    if (a != b and @max(a, b) - @min(a, b) < count * @sizeOf(f64)) return 0;
    if (inverse == 0) {
        for (0..count) |i| dst[i] = s.project(src[i]) orelse std.math.nan(f64);
    } else {
        for (0..count) |i| dst[i] = s.invert(src[i]) orelse std.math.nan(f64);
    }
    return 1;
}

const t = std.testing;
test "scale value validation and scalar failures never modify outputs" {
    try t.expectEqual(40, @sizeOf(Axis));
    try t.expectEqual(32, @offsetOf(Axis, "kind"));
    var axis: Axis = undefined;
    try t.expectEqual(1, tidal_scale_init(&axis, 1, 1, 100, 20, 0));
    const good = axis;
    try t.expectEqual(0, tidal_scale_init(&axis, 1, 0, 100, 20, 0));
    try t.expectEqual(0, tidal_scale_init(&axis, 0, 1, 1, 20, 0));
    try t.expectEqual(0, tidal_scale_init(&axis, 0, 1, 2, 20, 20));
    try t.expectEqual(0, tidal_scale_init(&axis, 2, 1, 2, 20, 0));
    try t.expectEqual(0, tidal_scale_init(null, 0, 1, 2, 20, 0));
    try t.expectEqualDeep(good, axis);
    var v: f64 = -123;
    try t.expectEqual(0, tidal_scale_project(null, 2, &v));
    try t.expectEqual(0, tidal_scale_project(&axis, 1, null));
    try t.expectEqual(0, tidal_scale_invert(&axis, std.math.nan(f64), &v));
    try t.expectEqual(0, tidal_scale_project(&axis, 0.5, &v));
    try t.expectEqual(0, tidal_scale_invert(&axis, -1, &v));
    axis.reserved = 1;
    try t.expectEqual(0, tidal_scale_project(&axis, 10, &v));
    try t.expectEqual(failed, tidal_scale_ticks(&axis, null, 0));
    axis.reserved = 0;
    axis.kind = 0xffffffff;
    try t.expectEqual(0, tidal_scale_invert(&axis, 10, &v));
    try t.expectEqual(-123, v);
    try t.expectEqual(1, tidal_scale_project(&good, 10, &v));
    try t.expectApproxEqAbs(@as(f64, 10), v, 1e-12);
    try t.expectEqual(1, tidal_scale_invert(&good, 20, &v));
    try t.expectEqual(1, v);
}

test "scale maps unaligned, in-place batches with holes and no partial writes" {
    var axis: Axis = undefined;
    try t.expectEqual(1, tidal_scale_init(&axis, 0, -1, 3, 10, 2));
    var bytes: [49]u8 align(8) = undefined;
    const a: *align(1) [6]f64 = @ptrCast(&bytes[1]);
    a.* = .{ 3, -1, 0, 4, 6, 5 };
    const prior = a.*;
    try t.expectEqual(0, tidal_scale_map(&axis, a, a, 6, 2));
    try t.expectEqual(0, tidal_scale_map(&axis, a, a, (1 << 20) + 1, 1));
    try t.expectEqual(0, tidal_scale_map(&axis, null, a, 6, 0));
    try t.expectEqual(0, tidal_scale_map(&axis, a, null, 6, 0));
    try t.expectEqual(0, tidal_scale_map(&axis, a, a[1..], 5, 0));
    try t.expectEqual(0, tidal_scale_map(&axis, a[1..], a, 5, 0));
    try t.expectEqual(1, tidal_scale_map(&axis, null, null, 0, 0));
    try t.expectEqualDeep(prior, a.*);
    a[4] = std.math.inf(f64);
    a[5] = std.math.nan(f64);
    try t.expectEqual(1, tidal_scale_map(&axis, a, a, 6, 0));
    try t.expect(a[0] == 2 and a[1] == 10 and a[2] == 8);
    for (a[3..]) |x| try t.expect(std.math.isNan(x));
    try t.expectEqual(1, tidal_scale_map(&axis, a, a, 6, 1));
    try t.expect(a[0] == 3 and a[1] == -1 and a[2] == 0);
    for (a[3..]) |x| try t.expect(std.math.isNan(x));
    try t.expectEqual(0, tidal_scale_ticks(&axis, null, 0));
    try t.expectEqual(failed, tidal_scale_ticks(&axis, null, 1));
    a[5] = 99;
    try t.expectEqual(5, tidal_scale_ticks(&axis, a, 5));
    try t.expectEqualDeep([6]f64{ -1, 0, 1, 2, 3, 99 }, a.*);
}
