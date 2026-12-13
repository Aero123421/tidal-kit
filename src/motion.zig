//! Time is supplied by the host. No hidden timers or per-frame allocations.
const std = @import("std");
const g = @import("graphics.zig");
pub const Bezier = @import("bezier.zig").Bezier;
pub const Transition = @import("bezier.zig").Transition;
test {
    _ = @import("bezier.zig");
}
pub const Repeat = enum { once, loop, ping_pong };

pub const Tween = struct {
    from: f32 = 0,
    to: f32 = 1,
    duration: f64 = 0.25,
    start: f64 = 0,
    curve: g.Curve = .smooth,
    repeat: Repeat = .once,
    pub fn value(self: Tween, seconds: f64) f32 {
        if (!(self.duration > 0) or !std.math.isFinite(self.duration)) return self.to;
        if (!(seconds > self.start)) return self.from;
        const u = (seconds - self.start) / self.duration;
        if (!std.math.isFinite(u)) return self.to;
        const t = switch (self.repeat) {
            .once => @min(1, u),
            .loop => @mod(u, 1),
            .ping_pong => 1 - @abs(1 - @mod(u, 2)),
        };
        return self.from + (self.to - self.from) * g.ease(self.curve, @floatCast(t));
    }
    pub fn done(self: Tween, seconds: f64) bool {
        return !(self.duration > 0) or !std.math.isFinite(self.duration) or (self.repeat == .once and seconds - self.start >= self.duration);
    }
    /// Reverse or redirect a transition without jumping. Use duration=0 for reduced motion.
    pub fn retarget(self: *Tween, seconds: f64, target: f32, duration: f64) void {
        self.from = self.value(seconds);
        self.to = target;
        self.start = seconds;
        self.duration = duration;
        self.repeat = .once;
    }
};

/// Critically damped spring. Target changes retain velocity. Use normalized units
/// or cells. Settle time is approximately 6 / frequency seconds from rest.
pub const Spring = struct {
    position: f32 = 0,
    velocity: f32 = 0,
    target: f32 = 0,
    frequency: f32 = 20,
    epsilon: f32 = 0.001,
    pub fn snap(self: *Spring, target: f32) void {
        self.target = target;
        self.position = target;
        self.velocity = 0;
    }
    pub fn moving(self: Spring) bool {
        return self.position != self.target or self.velocity != 0;
    }
    pub fn advance(self: *Spring, dt: f32) f32 {
        if (!self.moving() or !(dt > 0)) return self.position;
        const k = self.frequency;
        if (!(k > 0) or !(dt * k < 48)) {
            self.snap(self.target);
            return self.position;
        }
        const x = self.position - self.target;
        const slope = self.velocity + k * x;
        const decay = @exp(-k * dt);
        self.position = self.target + (x + slope * dt) * decay;
        self.velocity = (self.velocity - k * slope * dt) * decay;
        if (@abs(self.position - self.target) <= self.epsilon and @abs(self.velocity) <= k * self.epsilon) self.snap(self.target);
        return self.position;
    }
};
test "delayed tween reverses continuously and finishes" {
    var tw = Tween{ .start = 2, .duration = 1, .repeat = .ping_pong };
    try std.testing.expectEqual(@as(f32, 0.5), tw.value(3.5));
    tw.retarget(3.5, 2, 1);
    try std.testing.expectEqual(@as(f32, 0.5), tw.value(3.5));
    try std.testing.expect(tw.done(5) and tw.value(5) == 2);
    tw.retarget(5, 42, 0);
    try std.testing.expect(tw.done(5) and tw.value(5) == 42);
}
test "spring response is independent of frame rate for a fixed target" {
    var a = Spring{ .target = 12 };
    var b = a;
    for (0..12) |_| _ = a.advance(1.0 / 120.0);
    try std.testing.expectApproxEqAbs(a.position, b.advance(0.1), 0.0001);
    b.target = 0;
    _ = b.advance(3);
    try std.testing.expect(!b.moving());
}
