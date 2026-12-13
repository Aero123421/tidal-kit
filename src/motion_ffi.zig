//! Scalar math shared by native and Wasm. Wasm scratch storage can be
//! unaligned. Validate a local copy before mutating any output.
const std = @import("std");
const Bezier = @import("bezier.zig").Bezier;
const Transition = @import("bezier.zig").Transition;
const State = ?*align(1) Transition;
const Curve = ?*align(1) const Bezier;

fn timing(raw: Curve) Bezier {
    return if (raw) |p| p.* else .ease;
}

export fn tidal_ease(raw: Curve, progress: f64, out: ?*align(1) f64) u32 {
    const b = timing(raw);
    if (!b.valid() or !std.math.isFinite(progress)) return 0;
    (out orelse return 0).* = b.at(progress);
    return 1;
}

export fn tidal_transition_init(state: State, value: f64) u32 {
    (state orelse return 0).* = Transition.init(value) catch return 0;
    return 1;
}

export fn tidal_transition_retarget(state: State, now: f64, target: f64, duration: f64, raw: Curve) u32 {
    var value = (state orelse return 0).*;
    if (!value.valid()) return 0;
    value.retarget(now, target, duration, timing(raw)) catch return 0;
    state.?.* = value;
    return 1;
}

export fn tidal_transition_sample(state: State, now: f64, reduced: u32, out: ?*align(1) f64) u32 {
    const failed = std.math.maxInt(u32);
    var value = (state orelse return failed).*;
    if (!value.valid() or reduced > 1) return failed;
    const s = value.sample(now, reduced == 1) catch return failed;
    (out orelse return failed).* = s.value;
    state.?.* = value;
    return @intFromBool(s.active);
}

test "ABI math uses unaligned scratch and rejects invalid state without partial updates" {
    const t = std.testing;
    const failed = std.math.maxInt(u32);
    var bytes: [65]u8 align(8) = undefined;
    var s: State = @ptrCast(&bytes[1]);
    var out: f64 = 901;
    var curve = Bezier.ease;
    try t.expectEqual(1, tidal_transition_init(s, 5));
    try t.expectEqual(1, tidal_transition_retarget(s, 0, 50, 1, null));
    const before = s.?.*;
    try t.expectEqual(failed, tidal_transition_sample(s, 0, 2, &out));
    try t.expectEqual(failed, tidal_transition_sample(s, 2, 0, null));
    curve.x2 = -0.1;
    try t.expectEqual(0, tidal_transition_retarget(s, 0, 99, 1, &curve));
    try t.expectEqual(0, tidal_ease(&curve, 0.5, &out));
    try t.expectEqual(0, tidal_ease(null, std.math.nan(f64), &out));
    try t.expectEqual(901, out);
    try t.expectEqualDeep(before, s.?.*);
    try t.expectEqual(1, tidal_transition_sample(s, 0.5, 0, &out));
    try t.expectApproxEqAbs(5 + 45 * Bezier.ease.at(0.5), out, 1e-12);
    try t.expectEqual(0, tidal_transition_sample(s, 1, 0, &out));
    try t.expectEqual(50, out);
    s.?.duration = -1;
    try t.expectEqual(failed, tidal_transition_sample(s, 2, 0, &out));
    s = null;
    try t.expectEqual(0, tidal_transition_init(s, 0));
}
