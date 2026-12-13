//! A monotone-in-time cubic timing function, compatible with CSS
//! cubic-bezier(). Time is the horizontal coordinate, not the parameter t.
const std = @import("std");

pub const Bezier = extern struct {
    x1: f64,
    y1: f64,
    x2: f64,
    y2: f64,

    pub const linear = Bezier{ .x1 = 0, .y1 = 0, .x2 = 1, .y2 = 1 };
    pub const ease = Bezier{ .x1 = 0.25, .y1 = 0.1, .x2 = 0.25, .y2 = 1 };
    pub const ease_in = Bezier{ .x1 = 0.42, .y1 = 0, .x2 = 1, .y2 = 1 };
    pub const ease_out = Bezier{ .x1 = 0, .y1 = 0, .x2 = 0.58, .y2 = 1 };
    pub const ease_in_out = Bezier{ .x1 = 0.42, .y1 = 0, .x2 = 0.58, .y2 = 1 };

    pub fn init(x1: f64, y1: f64, x2: f64, y2: f64) error{InvalidCurve}!Bezier {
        const b = Bezier{ .x1 = x1, .y1 = y1, .x2 = x2, .y2 = y2 };
        if (!b.valid()) return error.InvalidCurve;
        return b;
    }

    pub fn valid(b: Bezier) bool {
        return b.x1 >= 0 and b.x1 <= 1 and b.x2 >= 0 and b.x2 <= 1 and
            @abs(b.y1) <= 65536 and @abs(b.y2) <= 65536;
    }

    fn cubic(t: f64, a: f64, b: f64) f64 {
        const u = 1 - t;
        return t * (3 * u * (u * a + t * b) + t * t);
    }

    // Near the stationary point of controls (1,0) in x, subtracting two
    // numbers close to 0.5 loses a cube root of the input precision. Keep
    // the perturbations of that exact centered polynomial separate.
    fn residual(b: Bezier, t: f64, x: f64) f64 {
        const u = 1 - t;
        if (t >= 0.25 and t <= 0.75 and b.x1 >= 0.75 and b.x2 <= 0.25) {
            const d = t - 0.5;
            return (0.5 - x) + (4 * d * d * d + 3 * t * u * (t * b.x2 - u * (1 - b.x1)));
        }
        return if (t <= 0.5) cubic(t, b.x1, b.x2) - x else (1 - x) - cubic(u, 1 - b.x2, 1 - b.x1);
    }

    /// Recover the parameter for drawing a marker on the same geometric
    /// curve. Newton steps stay inside an authoritative bisection bracket.
    pub fn parameter(b: Bezier, x: f64) f64 {
        if (!(x > 0)) return 0;
        if (x >= 1) return 1;
        var lo: f64 = 0;
        var hi: f64 = 1;
        var t = x;
        for (0..62) |attempt| {
            const error_x = b.residual(t, x);
            if (error_x == 0) break;
            if (error_x < 0) lo = t else hi = t;
            var next = (lo + hi) * 0.5;
            if (attempt < 8) {
                const u = 1 - t;
                const slope = 3 * (u * u * b.x1 + 2 * u * t * (b.x2 - b.x1) + t * t * (1 - b.x2));
                if (slope > 0) {
                    const candidate = t - error_x / slope;
                    if (candidate == t) break;
                    if (candidate > lo and candidate < hi) next = candidate;
                }
            }
            if (next == t) break;
            t = next;
        }
        return t;
    }

    /// Progress is clamped on input. The result may overshoot either end.
    pub fn at(b: Bezier, progress: f64) f64 {
        if (!(progress > 0)) return 0;
        if (progress >= 1) return 1;
        if (b.x1 == b.y1 and b.x2 == b.y2) return progress;
        return cubic(b.parameter(progress), b.y1, b.y2);
    }

    pub const Range = struct {
        min: f64 = 0,
        max: f64 = 1,

        fn include(r: *Range, t: f64, curve: Bezier) void {
            if (!(t > 0 and t < 1)) return;
            const value = cubic(t, curve.y1, curve.y2);
            r.min = @min(r.min, value);
            r.max = @max(r.max, value);
        }
    };

    /// Output bounds over the full animation. The monotonic x coordinate
    /// visits every parameter, so solve for the extrema of y directly.
    pub fn range(curve: Bezier) Range {
        var r = Range{};
        if (curve.y1 >= 0 and curve.y1 <= 1 and curve.y2 >= 0 and curve.y2 <= 1) return r;
        // y'(t)/3 = a*t*t + 2*b*t + c. Form the roots without subtracting
        // two nearly equal numbers, including nearly quadratic curves.
        const a = 1 + 3 * (curve.y1 - curve.y2);
        const b = curve.y2 - 2 * curve.y1;
        const c = curve.y1;
        if (a == 0) {
            if (b != 0) r.include(-0.5 * c / b, curve);
        } else {
            const discriminant = b * b - a * c;
            if (discriminant > 0) {
                const q = -b - std.math.copysign(@sqrt(discriminant), b);
                r.include(q / a, curve);
                r.include(c / q, curve);
            }
        }
        return r;
    }
};

test "exact bounds include both overshoots even between sample times" {
    const t = std.testing;
    const plain = Bezier.ease_in_out.range();
    try t.expectEqual(Bezier.Range{}, plain);
    // y(t) = 2t² - t has a minimum of -1/8 at t = 1/4.
    const parabola = try Bezier.init(0, -1.0 / 3.0, 0, 0);
    try t.expectApproxEqAbs(-0.125, parabola.range().min, 1e-14);
    try t.expectEqual(@as(f64, 1), parabola.range().max);
    var prng = std.Random.DefaultPrng.init(2244);
    const random = prng.random();
    for (0..128) |_| {
        const b = try Bezier.init(1, 4 * random.float(f64) - 1.5, 0, 4 * random.float(f64) - 1.5);
        const limits = b.range();
        var sampled = Bezier.Range{};
        for (1..1024) |i| sampled.include(@as(f64, @floatFromInt(i)) / 1024, b);
        try t.expect(limits.min <= sampled.min + 1e-14);
        try t.expect(limits.max >= sampled.max - 1e-14);
        try t.expectApproxEqAbs(sampled.min, limits.min, 0.00001);
        try t.expectApproxEqAbs(sampled.max, limits.max, 0.00001);
    }
}

pub const Transition = extern struct {
    from: f64,
    target: f64,
    start: f64 = 0,
    duration: f64 = 0,
    curve: Bezier = .ease,

    pub const Sample = struct { value: f64, active: bool };
    pub const Error = error{ InvalidTime, InvalidValue, InvalidCurve };

    pub fn init(value: f64) Error!Transition {
        if (!(@abs(value) <= 1e100)) return error.InvalidValue;
        return .{ .from = value, .target = value };
    }

    fn time(value: f64) bool {
        return value >= 0 and std.math.isFinite(value);
    }

    pub fn valid(self: Transition) bool {
        return @abs(self.from) <= 1e290 and @abs(self.target) <= 1e100 and
            time(self.start) and time(self.duration) and self.curve.valid();
    }

    fn read(self: Transition, now: f64) Sample {
        const elapsed = @max(0, now - self.start);
        if (elapsed >= self.duration or self.target == self.from)
            return .{ .value = self.target, .active = false };
        const t = self.curve.at(elapsed / self.duration);
        return .{ .value = self.from + (self.target - self.from) * t, .active = true };
    }

    /// Use the same monotonic clock for retarget and sample. Repeating a
    /// request in draw does not restart it. A zero duration jumps to target.
    pub fn retarget(self: *Transition, now: f64, target: f64, duration: f64, curve: Bezier) Error!void {
        if (!time(now) or !time(duration)) return error.InvalidTime;
        if (!curve.valid()) return error.InvalidCurve;
        const rest = try init(target);
        if (duration == 0) {
            self.* = rest;
            return;
        }
        if (self.target == target and self.duration == duration and std.meta.eql(self.curve, curve)) return;
        const current = self.read(now).value;
        if (@abs(current) > 1e290) return error.InvalidValue;
        self.* = if (current == target) rest else .{ .from = current, .target = target, .start = now, .duration = duration, .curve = curve };
    }

    /// Completion and reduced motion both settle once. No replay follows a
    /// clock rewind or a change of preference. Keep drawing only if active.
    pub fn sample(self: *Transition, now: f64, reduced: bool) Error!Sample {
        if (!time(now)) return error.InvalidTime;
        const result = if (reduced) Sample{ .value = self.target, .active = false } else self.read(now);
        if (!result.active) self.* = try init(self.target);
        return result;
    }
};

test "CSS progress solves the time coordinate and preserves overshoot" {
    const t = std.testing;
    try t.expectApproxEqAbs(0.802403387584857, Bezier.ease.at(0.5), 1e-14);
    try t.expectApproxEqAbs(0.5, Bezier.ease_in_out.at(0.5), 1e-15);
    const overshoot = try Bezier.init(0.37, -0.5, 0.53, 1.7);
    try t.expect(overshoot.at(0.1) < 0 and overshoot.at(0.9) > 1);
    try t.expectEqual(0, overshoot.at(-1));
    try t.expectEqual(1, overshoot.at(2));
    try t.expectError(error.InvalidCurve, Bezier.init(-0.01, 0, 0, 1));
    try t.expectError(error.InvalidCurve, Bezier.init(0, 0, 2, 1));
    try t.expectError(error.InvalidCurve, Bezier.init(0, std.math.nan(f64), 1, 1));
    try t.expectError(error.InvalidCurve, Bezier.init(0, 0, 1, 65537));
}

test "inversion handles zero derivatives at the center and endpoints" {
    const t = std.testing;
    const flat = try Bezier.init(1, 1.0 / 3.0, 0, 2.0 / 3.0);
    const slow_start = try Bezier.init(0, 1.0 / 3.0, 0, 2.0 / 3.0);
    const slow_end = try Bezier.init(1, 1.0 / 3.0, 1, 2.0 / 3.0);
    for ([_]f64{ 0, 1e-30, 1e-9, 0.01, 0.499, std.math.nextAfter(f64, 0.5, 0), 0.5, std.math.nextAfter(f64, 0.5, 1), 0.51, 0.99, 1 }) |x| {
        const expected = 0.5 + std.math.cbrt((x - 0.5) / 4);
        try t.expectApproxEqAbs(expected, flat.at(x), 1e-12);
        try t.expectApproxEqAbs(std.math.cbrt(x), slow_start.at(x), 1e-12);
        try t.expectApproxEqAbs(1 - std.math.cbrt(1 - x), slow_end.at(x), 1e-12);
    }
}

test "timing functions agree with a parametrically drawn curve" {
    const t = std.testing;
    for ([_]f64{ 0, 0.01, 0.42, 0.58, 0.97, 1 }) |a| {
        for ([_]f64{ 0, 0.1, 0.38, 0.62, 0.9, 1 }) |b| {
            const curve = try Bezier.init(a, -1, b, 2);
            for (0..1025) |i| {
                const v = @as(f64, @floatFromInt(i)) / 1024;
                const u = 1 - v;
                const x = 3 * u * u * v * a + 3 * u * v * v * b + v * v * v;
                const y = -3 * u * u * v + 6 * u * v * v + v * v * v;
                try t.expectApproxEqAbs(y, curve.at(x), 1e-10);
            }
        }
    }
}

test "retargeting is continuous, repeated draws preserve time, reduced motion settles exactly" {
    const t = std.testing;
    var m = try Transition.init(10);
    try m.retarget(1, 90, 2, .linear);
    try t.expectEqual(10, (try m.sample(0, false)).value);
    try t.expectEqual(30, (try m.sample(1.5, false)).value);
    try m.retarget(1.5, 90, 2, .linear);
    try t.expectEqual(50, (try m.sample(2, false)).value);
    try m.retarget(2, -50, 1, .ease_in_out);
    try t.expectEqual(50, (try m.sample(2, false)).value);
    const middle = try m.sample(2.5, false);
    try t.expect(middle.active);
    try t.expectApproxEqAbs(0, middle.value, 1e-12);
    const snap = try m.sample(2.55, true);
    try t.expect(!snap.active and snap.value == -50);
    try t.expectEqualDeep(snap, try m.sample(2.4, false));
    try m.retarget(3, 42, 0, .ease);
    try t.expectEqual(42, (try m.sample(3, false)).value);
    const before = m;
    try t.expectError(error.InvalidTime, m.retarget(0, 5, -1, .ease));
    try t.expectError(error.InvalidValue, m.retarget(0, std.math.nan(f64), 1, .ease));
    try t.expectError(error.InvalidTime, m.sample(std.math.inf(f64), false));
    try t.expectEqualDeep(before, m);
}
